import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../logging/app_log_service.dart';

enum PrivacyNerModelSource {
  external,
  bundled,
  unavailable,
}

class ResolvedPrivacyNerModel {
  final PrivacyNerModelSource source;
  final String version;
  final String onnxPath;
  final String vocabText;
  final Map<int, String> id2label;
  final int maxSeqLen;

  const ResolvedPrivacyNerModel({
    required this.source,
    required this.version,
    required this.onnxPath,
    required this.vocabText,
    required this.id2label,
    required this.maxSeqLen,
  });
}

/// Resolves the on-device privacy NER ONNX model with external-override priority:
/// 1. External downloaded/side-loaded model in `<appSupport>/privacy_ner/external/`
/// 2. Bundled compressed asset `assets/models/privacy_ner/model.int8.onnx.gz`
///    (decompressed once into `<appSupport>/privacy_ner/bundled/<version>/`)
/// 3. Falls back cleanly to `null` (rules-only mode) on unsupported platforms
///    or if assets are absent.
class PrivacyNerModelLoader {
  static const String bundledAssetDir = 'assets/models/privacy_ner';
  static const String bundledMetaAsset = '$bundledAssetDir/model_meta.json';
  static const String bundledVocabAsset = '$bundledAssetDir/vocab.txt';
  static const String bundledOnnxGzAsset = '$bundledAssetDir/model.int8.onnx.gz';

  static const Map<int, String> defaultId2Label = {
    0: 'O',
    1: 'B-PER',
    2: 'I-PER',
    3: 'B-ORG',
    4: 'I-ORG',
    5: 'B-LOC',
    6: 'I-LOC',
    7: 'B-MISC',
    8: 'I-MISC',
  };

  /// Returns the external model override directory path, ready for future
  /// remote download / plugin updates without modifying inference code.
  static Future<Directory?> externalModelDir() async {
    if (kIsWeb) return null;
    final support = await getApplicationSupportDirectory();
    return Directory(p.join(support.path, 'privacy_ner', 'external'));
  }

  /// Resolves the active model (external first, then bundled asset).
  static Future<ResolvedPrivacyNerModel?> resolve() async {
    if (kIsWeb) return null;

    // 1. External override directory (for future downloadable / updated models)
    try {
      final extDir = await externalModelDir();
      if (extDir != null && await extDir.exists()) {
        final resolved = await _tryLoadExternal(extDir);
        if (resolved != null) return resolved;
      }
    } catch (e) {
      AppLogService.instance.warn('PrivacyNER', '外部脱敏模型检查失败，回退内置模型: $e');
    }

    // 2. Bundled asset
    try {
      return await _loadBundled();
    } catch (e) {
      AppLogService.instance.warn('PrivacyNER', '内置脱敏模型加载失败，将仅使用规则脱敏: $e');
      return null;
    }
  }

  /// Installs an external ONNX model + vocab into the external override folder.
  /// Useful for future remote download or user-supplied model updates.
  static Future<void> installExternalModel({
    required Uint8List onnxBytes,
    required String vocabText,
    Map<String, dynamic>? metaJson,
    bool isGzipped = false,
  }) async {
    final extDir = await externalModelDir();
    if (extDir == null) return;
    await extDir.create(recursive: true);

    final rawBytes = isGzipped ? gzip.decode(onnxBytes) : onnxBytes;
    final tmpModel = File(p.join(extDir.path, 'model.int8.onnx.tmp'));
    final finalModel = File(p.join(extDir.path, 'model.int8.onnx'));
    await tmpModel.writeAsBytes(rawBytes, flush: true);
    await tmpModel.rename(finalModel.path);

    await File(p.join(extDir.path, 'vocab.txt'))
        .writeAsString(vocabText, flush: true);
    if (metaJson != null) {
      await File(p.join(extDir.path, 'model_meta.json'))
          .writeAsString(jsonEncode(metaJson), flush: true);
    }
  }

  /// Removes any external override so the bundled model is used again.
  static Future<void> clearExternalModel() async {
    final extDir = await externalModelDir();
    if (extDir != null && await extDir.exists()) {
      await extDir.delete(recursive: true);
    }
  }

  static Future<ResolvedPrivacyNerModel?> _tryLoadExternal(
      Directory extDir) async {
    final vocabFile = File(p.join(extDir.path, 'vocab.txt'));
    if (!await vocabFile.exists()) return null;

    File? modelFile;
    for (final name in const ['model.int8.onnx', 'model.onnx']) {
      final candidate = File(p.join(extDir.path, name));
      if (await candidate.exists() && await candidate.length() > 0) {
        modelFile = candidate;
        break;
      }
    }
    if (modelFile == null) return null;

    var version = 'external';
    var maxSeqLen = 512;
    var id2label = defaultId2Label;

    final metaFile = File(p.join(extDir.path, 'model_meta.json'));
    if (await metaFile.exists()) {
      try {
        final meta = jsonDecode(await metaFile.readAsString())
            as Map<String, dynamic>;
        version = (meta['version'] as String?)?.trim().isNotEmpty == true
            ? meta['version'] as String
            : version;
        maxSeqLen = (meta['max_seq_len'] as num?)?.toInt() ?? maxSeqLen;
        id2label = _parseId2Label(meta['id2label']) ?? id2label;
      } catch (_) {}
    }

    final vocabText = await vocabFile.readAsString();
    return ResolvedPrivacyNerModel(
      source: PrivacyNerModelSource.external,
      version: version,
      onnxPath: modelFile.path,
      vocabText: vocabText,
      id2label: id2label,
      maxSeqLen: maxSeqLen,
    );
  }

  static Future<ResolvedPrivacyNerModel?> _loadBundled() async {
    final metaStr = await rootBundle.loadString(bundledMetaAsset);
    final meta = jsonDecode(metaStr) as Map<String, dynamic>;
    final version = (meta['version'] as String?) ?? 'bundled-v1';
    final onnxFilename = (meta['onnx_filename'] as String?) ?? 'model.int8.onnx';
    final expectedBytes = (meta['onnx_raw_bytes'] as num?)?.toInt();
    final maxSeqLen = (meta['max_seq_len'] as num?)?.toInt() ?? 512;
    final id2label = _parseId2Label(meta['id2label']) ?? defaultId2Label;

    final support = await getApplicationSupportDirectory();
    final bundledRoot = Directory(p.join(support.path, 'privacy_ner', 'bundled'));
    final versionDir = Directory(p.join(bundledRoot.path, version));
    final targetFile = File(p.join(versionDir.path, onnxFilename));

    final needsExtract = !await targetFile.exists() ||
        (expectedBytes != null && await targetFile.length() != expectedBytes);

    if (needsExtract) {
      await versionDir.create(recursive: true);
      final gzByteData = await rootBundle.load(bundledOnnxGzAsset);
      final gzBytes = gzByteData.buffer.asUint8List(
        gzByteData.offsetInBytes,
        gzByteData.lengthInBytes,
      );
      final rawBytes = gzip.decode(gzBytes);
      final tmpFile = File('${targetFile.path}.tmp');
      await tmpFile.writeAsBytes(rawBytes, flush: true);
      await tmpFile.rename(targetFile.path);

      // Clean up older bundled versions quietly.
      try {
        await for (final entity in bundledRoot.list()) {
          if (entity is Directory && p.basename(entity.path) != version) {
            await entity.delete(recursive: true);
          }
        }
      } catch (_) {}
    }

    final vocabText = await rootBundle.loadString(bundledVocabAsset);
    return ResolvedPrivacyNerModel(
      source: PrivacyNerModelSource.bundled,
      version: version,
      onnxPath: targetFile.path,
      vocabText: vocabText,
      id2label: id2label,
      maxSeqLen: maxSeqLen,
    );
  }

  static Map<int, String>? _parseId2Label(dynamic raw) {
    if (raw is! Map) return null;
    final map = <int, String>{};
    for (final entry in raw.entries) {
      final k = int.tryParse(entry.key.toString());
      final v = entry.value?.toString();
      if (k != null && v != null) {
        map[k] = v;
      }
    }
    return map.isEmpty ? null : map;
  }
}
