import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../data/services/structure_field_assistant.dart';
import '../../../domain/models/catalog_definition.dart';
import '../../../domain/models/template.dart';
import '../../../providers/providers.dart';

/// Persistent session controller for the add-only AI field assistant on
/// [TemplateEditorPage]. Survives collapsing/closing the chat sheet without
/// cancelling in-flight streaming requests.
class StructureAiSessionController extends ChangeNotifier {
  final WidgetRef ref;
  final String Function() getDocName;
  final List<TemplateSlot> Function() getExistingSlots;
  final void Function(List<SuggestedField> fields, String suggestedDocName)
      onAddFields;
  final void Function(String message)? onToast;

  final TextEditingController inputCtrl = TextEditingController();

  final List<StructureChatTurn> _history = [];
  final List<StructureFieldAttachment> _attachments = [];

  /// Per assistant-turn index (index in [_history]): currently checked suggestion indices.
  final Map<int, Set<int>> _selectedByTurn = {};

  /// Per assistant-turn index: suggestion indices already added to the editor.
  final Map<int, Set<int>> _addedByTurn = {};

  bool _isSending = false;
  String _streamingReasoning = '';
  String _streamingReply = '';
  bool _isWritingFields = false;
  CancelToken? _cancelToken;
  bool _disposed = false;

  StructureAiSessionController({
    required this.ref,
    required this.getDocName,
    required this.getExistingSlots,
    required this.onAddFields,
    this.onToast,
  });

  List<StructureChatTurn> get history => List.unmodifiable(_history);
  List<StructureFieldAttachment> get attachments =>
      List.unmodifiable(_attachments);
  bool get isSending => _isSending;
  String get streamingReasoning => _streamingReasoning;
  String get streamingReply => _streamingReply;
  bool get isWritingFields => _isWritingFields;
  int get userTurnCount => _history.where((t) => t.role == 'user').length;

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  void addAttachment(StructureFieldAttachment att) {
    _attachments.removeWhere((a) => a.id == att.id);
    _attachments.add(att);
    _safeNotify();
  }

  void removeAttachment(String id) {
    _attachments.removeWhere((a) => a.id == id);
    _safeNotify();
  }

  void clearHistory() {
    if (_isSending) return;
    _history.clear();
    _selectedByTurn.clear();
    _addedByTurn.clear();
    _safeNotify();
  }

  void cancelCurrent() {
    _cancelToken?.cancel();
  }

  Set<int> selectedIndicesForTurn(int turnIndex) =>
      _selectedByTurn[turnIndex] ?? const <int>{};

  Set<int> addedIndicesForTurn(int turnIndex) =>
      _addedByTurn[turnIndex] ?? const <int>{};

  void toggleSelection(int turnIndex, int fieldIndex) {
    final added = _addedByTurn[turnIndex] ?? const <int>{};
    if (added.contains(fieldIndex)) return;
    final sel = _selectedByTurn.putIfAbsent(turnIndex, () => <int>{});
    if (!sel.remove(fieldIndex)) {
      sel.add(fieldIndex);
    }
    _safeNotify();
  }

  void toggleSelectAllForTurn(int turnIndex) {
    if (turnIndex < 0 || turnIndex >= _history.length) return;
    final total = _history[turnIndex].suggestedFields.length;
    final added = _addedByTurn[turnIndex] ?? const <int>{};
    final selectable = {
      for (var i = 0; i < total; i++)
        if (!added.contains(i)) i,
    };
    if (selectable.isEmpty) return;
    final sel = _selectedByTurn.putIfAbsent(turnIndex, () => <int>{});
    if (sel.length == selectable.length) {
      sel.clear();
    } else {
      sel
        ..clear()
        ..addAll(selectable);
    }
    _safeNotify();
  }

  /// Adds all currently checked (and not-yet-added) fields of [turnIndex] to
  /// the document type editor, marking them as added. Returns count added.
  int commitSelectedFields(int turnIndex) {
    if (turnIndex < 0 || turnIndex >= _history.length) return 0;
    final turn = _history[turnIndex];
    final sel = _selectedByTurn[turnIndex] ?? const <int>{};
    final added = _addedByTurn.putIfAbsent(turnIndex, () => <int>{});

    final chosenIndices = sel
        .where((i) =>
            i >= 0 && i < turn.suggestedFields.length && !added.contains(i))
        .toList()
      ..sort();
    if (chosenIndices.isEmpty) return 0;

    final chosenFields = [
      for (final i in chosenIndices) turn.suggestedFields[i],
    ];
    onAddFields(chosenFields, turn.suggestedDocName);
    added.addAll(chosenIndices);
    _selectedByTurn[turnIndex]?.removeAll(chosenIndices);
    _safeNotify();
    return chosenFields.length;
  }

  Future<void> send({String? overrideMessage}) async {
    if (_isSending || _disposed) return;
    if (!ref.read(llmConfigProvider).isConfigured) {
      onToast?.call('请先在设置中配置 API 密钥');
      return;
    }

    final text = (overrideMessage ?? inputCtrl.text).trim();
    if (text.isEmpty && _attachments.isEmpty) {
      onToast?.call('请输入要求或添加表单参考材料');
      return;
    }

    final sentAttachments = List<StructureFieldAttachment>.from(_attachments);
    final attachmentLabels = sentAttachments.map((a) => a.title).toList();
    final userDisplay =
        text.isNotEmpty ? text : '根据所附表单材料提取字段列表';
    final fullUserMemory = StructureFieldAssistant.buildUserTurnMemory(
      userMessage: text,
      attachments: sentAttachments,
    );

    final priorHistory = List<StructureChatTurn>.from(_history);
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
      StructureChatTurn(
        role: 'user',
        displayText: userDisplay,
        promptText: fullUserMemory,
        attachmentLabels: attachmentLabels,
      ),
    );
    _safeNotify();

    try {
      final catalogs = (ref.read(catalogsProvider).valueOrNull ??
              const <CatalogDefinition>[])
          .where((c) => c.isEnabled)
          .toList();

      final result =
          await ref.read(structureFieldAssistantProvider).suggestFields(
                docName: getDocName(),
                existingSlots: getExistingSlots(),
                userMessage: text,
                attachments: sentAttachments,
                history: priorHistory,
                availableCatalogs: catalogs,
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

      final replyText = result.reply.trim().isNotEmpty
          ? result.reply.trim()
          : (result.suggestedFields.isNotEmpty
              ? '已提取 ${result.suggestedFields.length} 个新字段，勾选后可直接加入列表。'
              : '当前已有字段已覆盖需求，未发现需要新增的字段。');

      final assistantMemory = result.rawJson.trim().isNotEmpty
          ? result.rawJson.trim()
          : jsonEncode({
              'reply': replyText,
              'fields': [
                for (final f in result.suggestedFields) {'label': f.label},
              ],
            });

      final turnIndex = _history.length;
      _history.add(
        StructureChatTurn(
          role: 'assistant',
          displayText: replyText,
          promptText: assistantMemory,
          reasoning: result.reasoning.isNotEmpty
              ? result.reasoning
              : _streamingReasoning.trim(),
          suggestedDocName: result.suggestedDocName,
          suggestedFields: result.suggestedFields,
        ),
      );
      if (result.suggestedFields.isNotEmpty) {
        _selectedByTurn[turnIndex] = {
          for (var i = 0; i < result.suggestedFields.length; i++) i,
        };
      }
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
    List<StructureFieldAttachment> sentAttachments,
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
