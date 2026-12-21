/// Pure-Dart Chinese BERT WordPiece tokenizer with exact UTF-16 character
/// offset tracking and sliding-window chunking for long texts.
///
/// Compatible with standard 21,128-token Chinese BERT / RoBERTa / MiniRBT
/// vocabularies (`vocab.txt`). Zero native dependencies.
class BertTokenChunk {
  final List<int> inputIds;
  final List<int> attentionMask;
  final List<int> tokenTypeIds;

  /// UTF-16 `(start, end)` offsets into the original text for each token.
  /// Special tokens (`[CLS]`, `[SEP]`) have `(0, 0)`.
  final List<(int, int)> offsets;

  const BertTokenChunk({
    required this.inputIds,
    required this.attentionMask,
    required this.tokenTypeIds,
    required this.offsets,
  });
}

class BertWordPieceTokenizer {
  final Map<String, int> _vocab;
  final int clsId;
  final int sepId;
  final int unkId;
  final int padId;
  static const int maxInputCharsPerWord = 100;

  BertWordPieceTokenizer._(
    this._vocab, {
    required this.clsId,
    required this.sepId,
    required this.unkId,
    required this.padId,
  });

  factory BertWordPieceTokenizer.fromVocabText(String vocabText) {
    final vocab = <String, int>{};
    final lines = vocabText.split('\n');
    for (var i = 0; i < lines.length; i++) {
      var token = lines[i];
      if (token.endsWith('\r')) {
        token = token.substring(0, token.length - 1);
      }
      if (token.isEmpty && i == lines.length - 1) continue;
      vocab[token] = i;
    }
    return BertWordPieceTokenizer._(
      vocab,
      clsId: vocab['[CLS]'] ?? 101,
      sepId: vocab['[SEP]'] ?? 102,
      unkId: vocab['[UNK]'] ?? 100,
      padId: vocab['[PAD]'] ?? 0,
    );
  }

  int get vocabSize => _vocab.length;

  /// Tokenizes [text] into one or more sliding-window chunks fitting within
  /// [maxSeqLen] (including `[CLS]` and `[SEP]`).
  List<BertTokenChunk> encodeChunked(
    String text, {
    int maxSeqLen = 512,
    int overlapTokens = 64,
  }) {
    if (text.isEmpty) return const [];

    final allIds = <int>[];
    final allOffsets = <(int, int)>[];

    // Step 1: Basic tokenization with UTF-16 offset preservation.
    // Mirrors HuggingFace BertTokenizer(do_lower_case=True, tokenize_chinese_chars=True).
    final basicTokens = _basicTokenizeWithOffsets(text);

    // Step 2: WordPiece subword splitting per basic token.
    for (final (tokenStr, start, end) in basicTokens) {
      if (tokenStr.length > maxInputCharsPerWord) {
        allIds.add(unkId);
        allOffsets.add((start, end));
        continue;
      }

      // Fast path for single-char CJK / punctuation tokens.
      if (tokenStr.length == 1) {
        final lower = tokenStr.toLowerCase();
        final id = _vocab[lower] ?? _vocab[tokenStr] ?? unkId;
        allIds.add(id);
        allOffsets.add((start, end));
        continue;
      }

      final lowered = _stripAccentsAndLower(tokenStr);
      var subStart = 0;
      var isBad = false;
      final pieceIds = <int>[];
      final pieceOffsets = <(int, int)>[];

      while (subStart < lowered.length) {
        var subEnd = lowered.length;
        int? matchedId;
        while (subStart < subEnd) {
          var substr = lowered.substring(subStart, subEnd);
          if (subStart > 0) {
            substr = '##$substr';
          }
          final id = _vocab[substr];
          if (id != null) {
            matchedId = id;
            break;
          }
          subEnd--;
        }

        if (matchedId == null) {
          isBad = true;
          break;
        }
        pieceIds.add(matchedId);
        // Map back proportionally if normalization didn't change length (true for ASCII/CJK).
        final origStart = lowered.length == tokenStr.length
            ? start + subStart
            : start;
        final origEnd = lowered.length == tokenStr.length
            ? start + subEnd
            : end;
        pieceOffsets.add((origStart, origEnd));
        subStart = subEnd;
      }

      if (isBad) {
        allIds.add(unkId);
        allOffsets.add((start, end));
      } else {
        allIds.addAll(pieceIds);
        allOffsets.addAll(pieceOffsets);
      }
    }

    if (allIds.isEmpty) return const [];

    final maxBody = maxSeqLen - 2; // reserve [CLS] and [SEP]
    if (allIds.length <= maxBody) {
      return [_buildChunk(allIds, allOffsets, 0, allIds.length)];
    }

    final chunks = <BertTokenChunk>[];
    final step = (maxBody - overlapTokens).clamp(1, maxBody);
    var offset = 0;
    while (offset < allIds.length) {
      final end = (offset + maxBody).clamp(0, allIds.length);
      chunks.add(_buildChunk(allIds, allOffsets, offset, end));
      if (end >= allIds.length) break;
      offset += step;
    }
    return chunks;
  }

  BertTokenChunk _buildChunk(
    List<int> allIds,
    List<(int, int)> allOffsets,
    int start,
    int end,
  ) {
    final len = end - start + 2;
    final ids = List<int>.filled(len, 0);
    final mask = List<int>.filled(len, 1);
    final types = List<int>.filled(len, 0);
    final offsets = List<(int, int)>.filled(len, (0, 0));

    ids[0] = clsId;
    for (var i = 0; i < end - start; i++) {
      ids[i + 1] = allIds[start + i];
      offsets[i + 1] = allOffsets[start + i];
    }
    ids[len - 1] = sepId;

    return BertTokenChunk(
      inputIds: ids,
      attentionMask: mask,
      tokenTypeIds: types,
      offsets: offsets,
    );
  }

  List<(String, int, int)> _basicTokenizeWithOffsets(String text) {
    final tokens = <(String, int, int)>[];
    final len = text.length;
    var i = 0;

    while (i < len) {
      final cu = text.codeUnitAt(i);
      final isSurrogate = (cu & 0xFC00) == 0xD800 && i + 1 < len;
      final cp = isSurrogate
          ? 0x10000 + ((cu - 0xD800) << 10) + (text.codeUnitAt(i + 1) - 0xDC00)
          : cu;
      final step = isSurrogate ? 2 : 1;

      if (_isWhitespace(cp) || _isControl(cp)) {
        i += step;
        continue;
      }

      if (_isChineseChar(cp) || _isPunctuation(cp)) {
        tokens.add((text.substring(i, i + step), i, i + step));
        i += step;
        continue;
      }

      // Accumulate contiguous non-CJK, non-punctuation, non-whitespace word (e.g. English/digits).
      final wordStart = i;
      i += step;
      while (i < len) {
        final ncu = text.codeUnitAt(i);
        final nSurrogate = (ncu & 0xFC00) == 0xD800 && i + 1 < len;
        final ncp = nSurrogate
            ? 0x10000 +
                ((ncu - 0xD800) << 10) +
                (text.codeUnitAt(i + 1) - 0xDC00)
            : ncu;
        final nStep = nSurrogate ? 2 : 1;
        if (_isWhitespace(ncp) ||
            _isControl(ncp) ||
            _isChineseChar(ncp) ||
            _isPunctuation(ncp)) {
          break;
        }
        i += nStep;
      }
      tokens.add((text.substring(wordStart, i), wordStart, i));
    }

    return tokens;
  }

  static String _stripAccentsAndLower(String s) {
    // Fast ASCII lowercase path (covers >99% of multi-char tokens).
    return s.toLowerCase();
  }

  static bool _isWhitespace(int cp) {
    return cp == 0x20 ||
        cp == 0x09 ||
        cp == 0x0A ||
        cp == 0x0D ||
        cp == 0x00A0 ||
        cp == 0x3000 ||
        cp == 0x200B ||
        cp == 0xFEFF;
  }

  static bool _isControl(int cp) {
    if (cp == 0x09 || cp == 0x0A || cp == 0x0D) return false;
    return (cp >= 0x00 && cp <= 0x1F) || (cp >= 0x7F && cp <= 0x9F);
  }

  /// Matches BERT's `_is_chinese_char` CJK Unicode ranges.
  static bool _isChineseChar(int cp) {
    return (cp >= 0x4E00 && cp <= 0x9FFF) ||
        (cp >= 0x3400 && cp <= 0x4DBF) ||
        (cp >= 0x20000 && cp <= 0x2A6DF) ||
        (cp >= 0x2A700 && cp <= 0x2B73F) ||
        (cp >= 0x2B740 && cp <= 0x2B81F) ||
        (cp >= 0x2B820 && cp <= 0x2CEAF) ||
        (cp >= 0xF900 && cp <= 0xFAFF) ||
        (cp >= 0x2F800 && cp <= 0x2FA1F);
  }

  /// Matches BERT's `_is_punctuation` (ASCII punctuation + common CJK/fullwidth punctuation).
  static bool _isPunctuation(int cp) {
    if ((cp >= 33 && cp <= 47) ||
        (cp >= 58 && cp <= 64) ||
        (cp >= 91 && cp <= 96) ||
        (cp >= 123 && cp <= 126)) {
      return true;
    }
    // Common CJK & fullwidth punctuation blocks.
    if ((cp >= 0x2000 && cp <= 0x206F) ||
        (cp >= 0x3000 && cp <= 0x303F) ||
        (cp >= 0xFF01 && cp <= 0xFF0F) ||
        (cp >= 0xFF1A && cp <= 0xFF20) ||
        (cp >= 0xFF3B && cp <= 0xFF40) ||
        (cp >= 0xFF5B && cp <= 0xFF65) ||
        cp == 0x00B7) {
      return true;
    }
    return false;
  }
}
