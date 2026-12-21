import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../data/services/api/api_service.dart';
import '../../../data/services/content_template_extractor.dart';
import '../../../domain/models/template.dart';
import '../../../providers/privacy_redaction_provider.dart';
import '../../../providers/providers.dart';
import '../../widgets/chat/document_collate_sheet.dart';
import 'ai_attachment_strip.dart';

/// Holds the multi-turn AI chat session state for one [ContentTemplateEditorPage]
/// lifetime so minimizing/closing the chat UI NEVER cancels in-flight streaming
/// requests or loses conversation history, attachments, or drafts.
class TemplateAiSessionController extends ChangeNotifier {
  final WidgetRef ref;
  final Template Function() getTargetStructure;
  final String Function() getTemplateName;
  final String Function() getGlobalGuidance;
  final Map<String, TemplateSlotDraft> Function() getCurrentFields;
  final void Function(TemplateAiResult result) onApplyResult;
  final void Function(String message)? onToast;

  final TextEditingController inputCtrl = TextEditingController();

  final List<TemplateChatTurn> _history = [];
  final List<TemplateAiAttachment> _attachments = [];
  final List<PendingOcrJob> _pendingOcrs = [];
  final Set<String> _dismissedOcrIds = {};
  String? _focusSlotKey;

  bool _isSending = false;
  String _streamingReasoning = '';
  String _streamingReply = '';
  bool _isWritingFields = false;
  int _sessionEditTurns = 0;
  CancelToken? _cancelToken;
  bool _disposed = false;

  TemplateAiSessionController({
    required this.ref,
    required this.getTargetStructure,
    required this.getTemplateName,
    required this.getGlobalGuidance,
    required this.getCurrentFields,
    required this.onApplyResult,
    this.onToast,
  });

  List<TemplateChatTurn> get history => List.unmodifiable(_history);
  List<TemplateAiAttachment> get attachments => List.unmodifiable(_attachments);
  List<PendingOcrJob> get pendingOcrs => List.unmodifiable(_pendingOcrs);
  bool get hasRunningOcr => _pendingOcrs.any((j) => j.isRunning);
  String? get focusSlotKey => _focusSlotKey;
  bool get isSending => _isSending;
  String get streamingReasoning => _streamingReasoning;
  String get streamingReply => _streamingReply;
  bool get isWritingFields => _isWritingFields;
  int get userTurnCount => _history.where((t) => t.role == 'user').length;
  int get sessionEditTurns => _sessionEditTurns;

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  void setFocusSlotKey(String? key) {
    if (_focusSlotKey == key) return;
    _focusSlotKey = key;
    _safeNotify();
  }

  void addAttachment(TemplateAiAttachment att) {
    _attachments.removeWhere((a) => a.id == att.id);
    _attachments.add(att);
    _safeNotify();
  }

  void replaceStarredAttachments(List<StarredRecordAttachment> next) {
    _attachments.removeWhere((a) => a is StarredRecordAttachment);
    _attachments.addAll(next);
    _safeNotify();
  }

  void removeAttachment(String id) {
    _attachments.removeWhere((a) => a.id == id);
    _safeNotify();
  }

  void updateTextAttachment(String id, String newText) {
    final idx = _attachments.indexWhere((a) => a.id == id);
    if (idx < 0) return;
    final current = _attachments[idx];
    if (current is TextSampleAttachment) {
      _attachments[idx] = current.copyWith(text: newText);
      _safeNotify();
    }
  }

  void dismissPendingOcr(String id) {
    _dismissedOcrIds.add(id);
    for (final j in _pendingOcrs) {
      if (j.id == id) j.cancelToken?.cancel('已取消解析');
    }
    _pendingOcrs.removeWhere((j) => j.id == id);
    _safeNotify();
  }

  /// Parses selected document files (PDF / Word / Office / TXT / MD) inside
  /// the session lifecycle with live status inside the composer.
  Future<void> runDocumentFiles(List<String> filePaths) async {
    final jobs = <({PendingOcrJob job, String path})>[];
    for (var i = 0; i < filePaths.length; i++) {
      final path = filePaths[i];
      if (path.trim().isEmpty) continue;
      final token = CancelToken();
      final job = PendingOcrJob(
        id: 'doc_${DateTime.now().microsecondsSinceEpoch}_$i',
        title: AiDocumentPickerHelper.fileNameOf(path),
        customStatus: '准备解析…',
        fallbackIcon: AiDocumentPickerHelper.iconForPath(path),
        cancelToken: token,
      );
      jobs.add((job: job, path: path));
      _pendingOcrs.add(job);
    }
    if (jobs.isEmpty) return;
    _safeNotify();

    for (final entry in jobs) {
      final job = entry.job;
      if (_disposed || _dismissedOcrIds.contains(job.id)) continue;
      try {
        final text = await AiDocumentPickerHelper.parseDocumentFile(
          ref,
          entry.path,
          cancelToken: job.cancelToken!,
          onStatus: (status) {
            if (_disposed || _dismissedOcrIds.contains(job.id)) return;
            job.customStatus = status;
            _safeNotify();
          },
        );
        if (_disposed || _dismissedOcrIds.contains(job.id)) continue;
        _pendingOcrs.removeWhere((j) => j.id == job.id);
        if (text.isEmpty) {
          onToast?.call('「${job.title}」未提取到文字');
        } else {
          addAttachment(
            TextSampleAttachment(
              id: job.id,
              title: job.title,
              text: text,
            ),
          );
        }
        _safeNotify();
      } on DioException catch (e) {
        if (_disposed ||
            _dismissedOcrIds.contains(job.id) ||
            e.type == DioExceptionType.cancel) {
          continue;
        }
        job.error = e.message ?? '$e';
        _safeNotify();
        onToast?.call('「${job.title}」解析失败: ${job.error}');
      } on FormatException catch (e) {
        if (_disposed || _dismissedOcrIds.contains(job.id)) continue;
        job.error = e.message;
        _safeNotify();
        onToast?.call(e.message);
      } catch (e) {
        if (_disposed || _dismissedOcrIds.contains(job.id)) continue;
        job.error = '$e';
        _safeNotify();
        onToast?.call('「${job.title}」解析失败: $e');
      }
    }
  }

  /// Runs OCR for collated multi-page documents inside the session lifecycle so
  /// live page progress (`1/N`) displays inside the composer and never drops
  /// if the user collapses the chat sheet.
  Future<void> runCollatedOcr(List<CollateDocument> documents) async {
    final jobs = <PendingOcrJob>[];
    for (final doc in documents) {
      if (doc.imagePaths.isEmpty) continue;
      final title = doc.title.trim().isNotEmpty ? doc.title.trim() : '识别文书';
      final job = PendingOcrJob(
        id: 'ocr_${doc.id}_${DateTime.now().microsecondsSinceEpoch}',
        title: title,
        imagePaths: List<String>.from(doc.imagePaths),
        currentPage: 1,
        totalPages: doc.imagePaths.length,
      );
      jobs.add(job);
      _pendingOcrs.add(job);
    }
    if (jobs.isEmpty) return;
    _safeNotify();

    for (final job in jobs) {
      if (_disposed || _dismissedOcrIds.contains(job.id)) continue;
      try {
        final raw = await ref.read(apiServiceProvider).extractTextFromImages(
              job.imagePaths,
              onPageProgress: (cur, total) {
                if (_disposed || _dismissedOcrIds.contains(job.id)) return;
                job.currentPage = cur;
                _safeNotify();
              },
            );
        if (_disposed || _dismissedOcrIds.contains(job.id)) continue;
        final clean = ApiService.stripOcrProviderHeader(raw);
        _pendingOcrs.removeWhere((j) => j.id == job.id);
        if (clean.isEmpty) {
          onToast?.call('「${job.title}」未识别到文字');
        } else {
          addAttachment(
            TextSampleAttachment(
              id: job.id,
              title: job.title,
              text: clean,
              imagePaths: job.imagePaths,
            ),
          );
        }
        _safeNotify();
      } catch (e) {
        if (_disposed || _dismissedOcrIds.contains(job.id)) continue;
        job.error = '$e';
        _safeNotify();
        onToast?.call('「${job.title}」识别失败: $e');
      }
    }
  }

  void prime({
    List<TemplateAiAttachment> attachments = const [],
    String? prompt,
    String? focusSlotKey,
  }) {
    if (focusSlotKey != null) {
      _focusSlotKey = focusSlotKey;
    }
    for (final att in attachments) {
      _attachments.removeWhere((a) => a.id == att.id);
      _attachments.add(att);
    }
    if (prompt != null && prompt.trim().isNotEmpty && inputCtrl.text.trim().isEmpty) {
      inputCtrl.text = prompt.trim();
    }
    _safeNotify();
  }

  void clearHistory() {
    if (_isSending) return;
    _history.clear();
    _sessionEditTurns = 0;
    _safeNotify();
  }

  void cancelCurrent() {
    _cancelToken?.cancel();
  }

  /// Sends the current input & attachments to the AI assistant.
  /// Continues running even if the chat overlay is collapsed/minimized.
  Future<void> send({String? overrideMessage}) async {
    if (_isSending || _disposed) return;
    if (hasRunningOcr) {
      onToast?.call('图片正在识别中，请稍候完成后再发送');
      return;
    }
    if (!ref.read(llmConfigProvider).isConfigured) {
      onToast?.call('请先在设置中配置 API 密钥');
      return;
    }

    final text = (overrideMessage ?? inputCtrl.text).trim();
    if (text.isEmpty && _attachments.isEmpty) {
      onToast?.call('请输入要求或添加参考材料');
      return;
    }

    final targetStructure = getTargetStructure();
    final sentAttachments = List<TemplateAiAttachment>.from(_attachments);
    final attachmentLabels = sentAttachments.map((a) => a.chipLabel).toList();
    final focusKey = _focusSlotKey;
    final userDisplay =
        text.isNotEmpty ? text : '根据所附参考材料生成或更新模板';

    // Preserve FULL serialized reference material in history so subsequent
    // turns always retain exact original source template / document text.
    final fullUserMemory = ContentTemplateExtractor.buildUserTurnMemoryContent(
      targetStructure: targetStructure,
      userMessage: text,
      attachments: sentAttachments,
      focusSlotKey: focusKey,
    );

    final priorHistory = List<TemplateChatTurn>.from(_history);
    final cancelToken = CancelToken();

    _isSending = true;
    _streamingReasoning = '';
    _streamingReply = '';
    _isWritingFields = false;
    _cancelToken = cancelToken;
    if (overrideMessage == null) {
      inputCtrl.clear();
    }
    _attachments.clear();
    _history.add(
      TemplateChatTurn(
        role: 'user',
        displayText: userDisplay,
        promptText: fullUserMemory,
        attachmentLabels: attachmentLabels,
      ),
    );
    _safeNotify();

    try {
      await ref.read(extractorConfigProvider.notifier).ready;
      await ref.read(privacyRedactionConfigProvider.notifier).ready;
      if (_disposed) return;

      final result = await ref.read(contentTemplateExtractorProvider).assist(
            targetStructure: targetStructure,
            templateName: getTemplateName(),
            currentGlobalGuidance: getGlobalGuidance(),
            currentFields: getCurrentFields(),
            userMessage: text,
            attachments: sentAttachments,
            history: priorHistory,
            focusSlotKey: focusKey,
            config: ref.read(extractorConfigProvider),
            privacyConfig: ref.read(privacyRedactionConfigProvider),
            cancelToken: cancelToken,
            onStreamState: (reasoning, partialReply, writingFields) {
              if (_disposed) return;
              _streamingReasoning = reasoning;
              _streamingReply = partialReply;
              _isWritingFields = writingFields;
              _safeNotify();
            },
          );

      if (_disposed) return;

      final touchedKeys = <String>[
        if (result.hasGlobalGuidanceChange) '全文要求',
        ...result.fields.keys,
      ];

      if (result.hasEdits) {
        _sessionEditTurns++;
        onApplyResult(result);
      }

      final replyText = result.reply.trim().isNotEmpty
          ? result.reply.trim()
          : (result.hasEdits
              ? '已更新 ${touchedKeys.length} 项内容，可回画布核对并勾选保留。'
              : '未产生字段变更。');

      final assistantMemory = result.rawJson.trim().isNotEmpty
          ? result.rawJson.trim()
          : jsonEncode({
              'reply': replyText,
              'touched_keys': touchedKeys,
            });

      _history.add(
        TemplateChatTurn(
          role: 'assistant',
          displayText: replyText,
          promptText: assistantMemory,
          reasoning: result.reasoning.isNotEmpty
              ? result.reasoning
              : _streamingReasoning.trim(),
          touchedKeys: touchedKeys,
        ),
      );
      _safeNotify();
    } on DioException catch (e) {
      if (_disposed) return;
      _rollbackFailedTurn(text, sentAttachments);
      if (e.type == DioExceptionType.cancel) {
        onToast?.call('已停止生成');
      } else {
        onToast?.call('AI 处理失败: ${e.message ?? e}');
      }
    } catch (e) {
      if (_disposed) return;
      _rollbackFailedTurn(text, sentAttachments);
      onToast?.call('AI 处理失败: $e');
    } finally {
      if (!_disposed) {
        _isSending = false;
        _streamingReasoning = '';
        _streamingReply = '';
        _isWritingFields = false;
        _cancelToken = null;
        _safeNotify();
      }
    }
  }

  void _rollbackFailedTurn(
    String text,
    List<TemplateAiAttachment> sentAttachments,
  ) {
    if (_history.isNotEmpty && _history.last.role == 'user') {
      _history.removeLast();
    }
    if (inputCtrl.text.trim().isEmpty && text.isNotEmpty) {
      inputCtrl.text = text;
    }
    if (_attachments.isEmpty && sentAttachments.isNotEmpty) {
      _attachments.addAll(sentAttachments);
    }
    _safeNotify();
  }

  @override
  void dispose() {
    _disposed = true;
    _cancelToken?.cancel();
    for (final j in _pendingOcrs) {
      j.cancelToken?.cancel();
    }
    inputCtrl.dispose();
    super.dispose();
  }
}
