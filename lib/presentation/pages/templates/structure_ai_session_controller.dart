import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../data/services/api/api_service.dart';
import '../../../data/services/structure_field_assistant.dart';
import '../../../domain/models/catalog_definition.dart';
import '../../../domain/models/template.dart';
import '../../../providers/providers.dart';
import '../../widgets/chat/document_collate_sheet.dart';
import 'ai_attachment_strip.dart';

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
  final List<PendingOcrJob> _pendingOcrs = [];
  final Set<String> _dismissedOcrIds = {};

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
  List<PendingOcrJob> get pendingOcrs => List.unmodifiable(_pendingOcrs);
  bool get hasRunningOcr => _pendingOcrs.any((j) => j.isRunning);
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

  void updateTextAttachment(String id, String newText) {
    final idx = _attachments.indexWhere((a) => a.id == id);
    if (idx < 0) return;
    _attachments[idx] = _attachments[idx].copyWith(text: newText);
    _safeNotify();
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
            StructureFieldAttachment(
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

  /// Runs OCR for collated documents inside the session lifecycle so live
  /// progress (`1/N`) shows inside the composer and survives collapsing.
  Future<void> runCollatedOcr(List<CollateDocument> documents) async {
    final jobs = <PendingOcrJob>[];
    for (final doc in documents) {
      if (doc.imagePaths.isEmpty) continue;
      final title = doc.title.trim().isNotEmpty ? doc.title.trim() : '表单识别';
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
            StructureFieldAttachment(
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
    for (final j in _pendingOcrs) {
      j.cancelToken?.cancel();
    }
    inputCtrl.dispose();
    super.dispose();
  }
}
