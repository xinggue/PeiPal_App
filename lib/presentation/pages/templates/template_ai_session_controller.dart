import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../data/services/content_template_extractor.dart';
import '../../../domain/models/template.dart';
import '../../../providers/providers.dart';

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
    inputCtrl.dispose();
    super.dispose();
  }
}
