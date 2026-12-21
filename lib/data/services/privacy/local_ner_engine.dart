import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:onnxruntime_plus/onnxruntime_plus.dart';

import '../logging/app_log_service.dart';
import 'bert_wordpiece_tokenizer.dart';
import 'ner_model_loader.dart';

/// A single entity span predicted by a local NER engine.
class NerSpan {
  /// Normalized entity type: `'PER'`, `'LOC'`, `'ORG'`, `'MISC'`.
  final String type;
  final int start;
  final int end;
  final String text;
  final double score;

  const NerSpan({
    required this.type,
    required this.start,
    required this.end,
    required this.text,
    required this.score,
  });

  @override
  String toString() => 'NerSpan($type, "$text", [$start,$end), ${score.toStringAsFixed(2)})';
}

class PrivacyNerStatus {
  final PrivacyNerModelSource source;
  final String? version;
  final bool isReady;
  final String? error;

  const PrivacyNerStatus({
    required this.source,
    this.version,
    required this.isReady,
    this.error,
  });

  static const PrivacyNerStatus unavailable = PrivacyNerStatus(
    source: PrivacyNerModelSource.unavailable,
    isReady: false,
  );
}

/// Abstract interface so unit tests can inject deterministic mock NER engines.
abstract class PrivacyNerEngine {
  Future<List<NerSpan>> predict(String text);
  Future<PrivacyNerStatus> getStatus();
}

/// On-device INT8 ONNX BERT-NER engine backed by `onnxruntime_plus`.
///
/// Lazy-initialized on first call, serializes async isolate runs safely, and
/// gracefully degrades to returning `[]` if native ONNX Runtime is unavailable.
class OnnxPrivacyNerEngine implements PrivacyNerEngine {
  OnnxPrivacyNerEngine._();
  static final OnnxPrivacyNerEngine instance = OnnxPrivacyNerEngine._();

  static bool _ortEnvInitialized = false;

  OrtSession? _session;
  BertWordPieceTokenizer? _tokenizer;
  Map<int, String> _id2label = PrivacyNerModelLoader.defaultId2Label;
  int _maxSeqLen = 512;
  PrivacyNerStatus _status = PrivacyNerStatus.unavailable;

  Future<bool>? _initFuture;
  Future<void> _inferenceChain = Future<void>.value();

  @override
  Future<PrivacyNerStatus> getStatus() async {
    await ensureInitialized();
    return _status;
  }

  /// Ensures model assets are resolved and the ONNX session is created.
  Future<bool> ensureInitialized() {
    if (_session != null && _tokenizer != null) {
      return Future<bool>.value(true);
    }
    return _initFuture ??= _initInternal();
  }

  /// Reloads the model (e.g. after installing or clearing an external override).
  Future<bool> reload() async {
    await dispose();
    return ensureInitialized();
  }

  Future<void> dispose() async {
    _initFuture = null;
    try {
      _session?.release();
    } catch (_) {}
    _session = null;
    _tokenizer = null;
    _status = PrivacyNerStatus.unavailable;
  }

  Future<bool> _initInternal() async {
    if (kIsWeb) {
      _status = PrivacyNerStatus.unavailable;
      return false;
    }

    try {
      final resolved = await PrivacyNerModelLoader.resolve();
      if (resolved == null) {
        _status = PrivacyNerStatus.unavailable;
        return false;
      }

      if (!_ortEnvInitialized) {
        OrtEnv.instance.init();
        _ortEnvInitialized = true;
      }

      final options = OrtSessionOptions()
        ..setIntraOpNumThreads(2)
        ..setSessionGraphOptimizationLevel(
          GraphOptimizationLevel.ortEnableAll,
        );

      try {
        _session = OrtSession.fromFile(File(resolved.onnxPath), options);
      } finally {
        options.release();
      }

      _tokenizer = BertWordPieceTokenizer.fromVocabText(resolved.vocabText);
      _id2label = resolved.id2label;
      _maxSeqLen = resolved.maxSeqLen;
      _status = PrivacyNerStatus(
        source: resolved.source,
        version: resolved.version,
        isReady: true,
      );
      AppLogService.instance.info(
        'PrivacyNER',
        '本地脱敏模型就绪 source=${resolved.source.name} version=${resolved.version}',
      );
      return true;
    } catch (e) {
      _status = PrivacyNerStatus(
        source: PrivacyNerModelSource.unavailable,
        isReady: false,
        error: e.toString(),
      );
      AppLogService.instance.warn('PrivacyNER', '本地脱敏模型初始化失败，回退规则模式: $e');
      _initFuture = null;
      return false;
    }
  }

  @override
  Future<List<NerSpan>> predict(String text) async {
    if (text.trim().isEmpty) return const [];
    final ok = await ensureInitialized();
    if (!ok || _session == null || _tokenizer == null) return const [];

    final chunks = _tokenizer!.encodeChunked(
      text,
      maxSeqLen: _maxSeqLen,
      overlapTokens: 64,
    );
    if (chunks.isEmpty) return const [];

    // Serialize access to OrtIsolateSession so overlapping calls never mix streams.
    final completer = Completer<List<NerSpan>>();
    final prev = _inferenceChain;
    _inferenceChain = completer.future.then((_) {}, onError: (_) {});

    await prev;
    try {
      final allSpans = <NerSpan>[];
      for (final chunk in chunks) {
        final chunkSpans = await _runChunk(text, chunk);
        allSpans.addAll(chunkSpans);
      }
      completer.complete(_dedupeOverlappingSpans(allSpans));
    } catch (e) {
      AppLogService.instance.warn('PrivacyNER', '本地脱敏推理异常，跳过本段 NER: $e');
      completer.complete(const []);
    }
    return completer.future;
  }

  Future<List<NerSpan>> _runChunk(String text, BertTokenChunk chunk) async {
    final session = _session;
    if (session == null) return const [];

    final seqLen = chunk.inputIds.length;
    final inputIdsTensor = OrtValueTensor.createTensorWithDataList(
      Int64List.fromList(chunk.inputIds),
      [1, seqLen],
    );
    final maskTensor = OrtValueTensor.createTensorWithDataList(
      Int64List.fromList(chunk.attentionMask),
      [1, seqLen],
    );
    final typeIdsTensor = OrtValueTensor.createTensorWithDataList(
      Int64List.fromList(chunk.tokenTypeIds),
      [1, seqLen],
    );
    final runOptions = OrtRunOptions();
    List<OrtValue?>? outputs;

    try {
      final inputs = <String, OrtValue>{
        'input_ids': inputIdsTensor,
        'attention_mask': maskTensor,
        if (session.inputNames.contains('token_type_ids'))
          'token_type_ids': typeIdsTensor,
      };
      outputs = await session.runAsync(runOptions, inputs);
      if (outputs == null || outputs.isEmpty || outputs.first == null) {
        return const [];
      }

      final rawValue = outputs.first!.value;
      if (rawValue is! List || rawValue.isEmpty) return const [];
      final seqLogits = rawValue.first;
      if (seqLogits is! List) return const [];

      return decodeBioFromLogits(
        text: text,
        offsets: chunk.offsets,
        seqLogits: seqLogits,
        id2label: _id2label,
      );
    } finally {
      inputIdsTensor.release();
      maskTensor.release();
      typeIdsTensor.release();
      runOptions.release();
      if (outputs != null) {
        for (final o in outputs) {
          o?.release();
        }
      }
    }
  }

  /// Decodes BIO token logits into character-aligned [NerSpan]s.
  /// Exposed as static for direct unit testing.
  @visibleForTesting
  static List<NerSpan> decodeBioFromLogits({
    required String text,
    required List<(int, int)> offsets,
    required List<dynamic> seqLogits,
    required Map<int, String> id2label,
  }) {
    final count = math.min(offsets.length, seqLogits.length);
    final spans = <NerSpan>[];

    String? curType;
    int curStart = 0;
    int curEnd = 0;
    double scoreSum = 0;
    int scoreCount = 0;

    void flush() {
      if (curType != null && curEnd > curStart && curEnd <= text.length) {
        spans.add(NerSpan(
          type: curType!,
          start: curStart,
          end: curEnd,
          text: text.substring(curStart, curEnd),
          score: scoreSum / scoreCount,
        ));
      }
      curType = null;
      scoreSum = 0;
      scoreCount = 0;
    }

    for (var i = 0; i < count; i++) {
      final (start, end) = offsets[i];
      if (start == 0 && end == 0) {
        flush();
        continue;
      }

      final row = seqLogits[i];
      if (row is! List || row.isEmpty) {
        flush();
        continue;
      }

      // Numerically stable argmax + softmax max probability.
      var bestIdx = 0;
      var maxLogit = (row[0] as num).toDouble();
      for (var j = 1; j < row.length; j++) {
        final v = (row[j] as num).toDouble();
        if (v > maxLogit) {
          maxLogit = v;
          bestIdx = j;
        }
      }
      var sumExp = 0.0;
      for (var j = 0; j < row.length; j++) {
        sumExp += math.exp((row[j] as num).toDouble() - maxLogit);
      }
      final prob = 1.0 / sumExp;

      final label = id2label[bestIdx] ?? 'O';
      if (label == 'O' || label == '[PAD]') {
        flush();
        continue;
      }

      String prefix;
      String entityType;
      final dash = label.indexOf('-');
      if (dash > 0) {
        prefix = label.substring(0, dash);
        entityType = label.substring(dash + 1);
      } else {
        prefix = 'B';
        entityType = label;
      }

      if (prefix == 'B' || prefix == 'S') {
        flush();
        curType = entityType;
        curStart = start;
        curEnd = end;
        scoreSum = prob;
        scoreCount = 1;
        if (prefix == 'S') flush();
      } else if (prefix == 'I' || prefix == 'E') {
        if (curType == entityType && start <= curEnd + 2) {
          // Allow up to 2 whitespace chars inside a split OCR name like "李 雷".
          curEnd = end;
          scoreSum += prob;
          scoreCount++;
          if (prefix == 'E') flush();
        } else {
          flush();
          curType = entityType;
          curStart = start;
          curEnd = end;
          scoreSum = prob;
          scoreCount = 1;
          if (prefix == 'E') flush();
        }
      } else {
        flush();
      }
    }

    flush();
    return spans;
  }

  /// Deduplicates overlapping spans produced across sliding-window boundaries,
  /// keeping the higher-confidence (or longer) span.
  static List<NerSpan> _dedupeOverlappingSpans(List<NerSpan> spans) {
    if (spans.length <= 1) return spans;
    final sorted = List<NerSpan>.from(spans)
      ..sort((a, b) {
        final c = a.start.compareTo(b.start);
        if (c != 0) return c;
        return b.score.compareTo(a.score);
      });

    final result = <NerSpan>[];
    for (final s in sorted) {
      if (result.isEmpty) {
        result.add(s);
        continue;
      }
      final prev = result.last;
      if (s.start < prev.end) {
        // Overlap: keep the one with higher confidence (tie-break: longer span).
        final replace = s.score > prev.score + 0.02 ||
            ((s.score - prev.score).abs() <= 0.02 &&
                (s.end - s.start) > (prev.end - prev.start));
        if (replace) {
          result[result.length - 1] = s;
        }
      } else {
        result.add(s);
      }
    }
    return result;
  }
}
