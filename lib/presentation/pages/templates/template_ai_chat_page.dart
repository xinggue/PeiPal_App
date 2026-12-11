import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:peipal/presentation/widgets/common/app_toast.dart';

import '../../../data/services/content_template_extractor.dart';
import '../../../data/services/media/app_image_picker.dart';
import '../../../domain/models/content_template.dart';
import '../../../domain/models/template.dart';
import '../../../providers/providers.dart';
import '../../widgets/chat/document_collate_sheet.dart';
import '../../widgets/common/history_record_picker_sheet.dart';
import 'ai_attachment_strip.dart';
import 'template_ai_session_controller.dart';

/// Doubao/DeepSeek-style conversational AI assistant sheet bound to a persistent
/// [TemplateAiSessionController]:
/// - Defaults to 75% screen height so the canvas remains visible above;
/// - Supports smooth 1-tap toggle to full screen and collapse back to canvas
///   WITHOUT ever cancelling in-flight streaming generation;
/// - Renders grey collapsible reasoning blocks + typewriter-streamed replies;
/// - Separates in-app `@` references (收藏文书 / 其他模板) from input-bar `+`
///   external capture (拍照 OCR / 相册 OCR / 粘贴文本).
class TemplateAiChatSheet extends ConsumerStatefulWidget {
  final TemplateAiSessionController controller;
  final Template targetStructure;
  final String? editingContentTemplateId;
  final bool Function() getHasAnyContent;
  final bool autoOpenTextPicker;
  final bool autoOpenTemplatePicker;

  const TemplateAiChatSheet({
    super.key,
    required this.controller,
    required this.targetStructure,
    required this.editingContentTemplateId,
    required this.getHasAnyContent,
    this.autoOpenTextPicker = false,
    this.autoOpenTemplatePicker = false,
  });

  @override
  ConsumerState<TemplateAiChatSheet> createState() =>
      _TemplateAiChatSheetState();
}

class _TemplateAiChatSheetState extends ConsumerState<TemplateAiChatSheet> {
  final _scrollCtrl = ScrollController();
  bool _isFullScreen = false;
  double _dragDeltaY = 0;
  int _lastTurnCount = 0;

  static const _starterPrompts = [
    '从参考文书提炼撰写要求和范例',
    '将其他模板按当前字段原样迁移',
    '根据历史文书优化当前模板写法',
  ];

  @override
  void initState() {
    super.initState();
    _lastTurnCount = widget.controller.history.length;
    widget.controller.addListener(_onControllerChanged);

    if (widget.autoOpenTextPicker || widget.autoOpenTemplatePicker) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (widget.autoOpenTextPicker) {
          _addTextOrOcrAttachment();
        } else if (widget.autoOpenTemplatePicker) {
          _pickOtherTemplateAttachment();
        }
      });
    }
  }

  @override
  void dispose() {
    // CRITICAL: Never cancel controller's in-flight request when sheet closes!
    widget.controller.removeListener(_onControllerChanged);
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _onControllerChanged() {
    if (!mounted) return;
    final newCount = widget.controller.history.length;
    final shouldScroll =
        newCount != _lastTurnCount || widget.controller.isSending;
    _lastTurnCount = newCount;
    setState(() {});
    if (shouldScroll) {
      _scrollToBottom();
    }
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollCtrl.hasClients) {
        _scrollCtrl.animateTo(
          _scrollCtrl.position.maxScrollExtent,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _pickStarredRecordAttachments() async {
    final records =
        await ref.read(messageRepositoryProvider).getAllGeneratedRecords();
    final patients = await ref.read(patientRepositoryProvider).getAll();
    if (!mounted) return;

    if (records.isEmpty) {
      showAppToast(context, '暂无历史已生成文书可引用');
      return;
    }

    final patientNameById = {for (final p in patients) p.id: p.name};
    final existingIds = widget.controller.attachments
        .whereType<StarredRecordAttachment>()
        .map((a) => a.record.id)
        .toSet();

    final picked = await showHistoryRecordPickerSheet(
      context: context,
      records: records,
      initialSelectedIds: existingIds,
      patientNameById: patientNameById,
      title: '选择历史文书',
    );

    if (picked == null || !mounted) return;
    final byId = {for (final m in records) m.id: m};
    final next = <StarredRecordAttachment>[];
    for (final id in picked) {
      final m = byId[id];
      if (m == null) continue;
      final meta = m.recordMeta;
      final title = (meta?.starNote?.trim().isNotEmpty == true)
          ? meta!.starNote!.trim()
          : (meta?.templateName ?? '已生成文书');
      next.add(
        StarredRecordAttachment(
          id: 'star_${m.id}',
          record: m,
          displayTitle: title,
          patientName: patientNameById[m.patientId],
        ),
      );
    }
    widget.controller.replaceStarredAttachments(next);
  }

  Future<void> _pickOtherTemplateAttachment() async {
    final structures = await ref.read(templateRepositoryProvider).getAll();
    final contents = await ref.read(contentTemplateRepositoryProvider).getAll();
    if (!mounted) return;

    final candidates = contents
        .where((c) => c.id != widget.editingContentTemplateId)
        .toList();
    if (candidates.isEmpty) {
      showAppToast(context, '暂无其他内容模板可引用');
      return;
    }

    final stMap = {for (final s in structures) s.id: s};
    final grouped = <String, List<ContentTemplate>>{};
    for (final c in candidates) {
      grouped.putIfAbsent(c.structureTemplateId, () => []).add(c);
    }

    final picked = await showModalBottomSheet<ContentTemplate>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) {
        final cs = Theme.of(ctx).colorScheme;
        return ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(ctx).height * 0.7,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(18, 14, 18, 10),
                child: Text(
                  '选择要引用的内容模板',
                  style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600),
                ),
              ),
              const Divider(height: 1),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    for (final entry in grouped.entries) ...[
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 6,
                        ),
                        color: cs.surfaceContainerHighest.withValues(alpha: 0.45),
                        child: Text(
                          stMap[entry.key]?.name ?? '未知文书类型',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: cs.primary,
                          ),
                        ),
                      ),
                      for (final ct in entry.value)
                        ListTile(
                          dense: true,
                          title: Text(
                            ct.name,
                            style: const TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          subtitle: Text(
                            '已填 ${ct.filledSlotCount} 个字段',
                            style: const TextStyle(fontSize: 11.5),
                          ),
                          onTap: () => Navigator.pop(ctx, ct),
                        ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );

    if (picked == null || !mounted) return;
    final st = stMap[picked.structureTemplateId] ?? widget.targetStructure;
    widget.controller.addAttachment(
      TemplateRefAttachment(
        id: 'tpl_${picked.id}',
        structure: st,
        content: picked,
      ),
    );
  }

  Future<void> _showExternalInputMenu() async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.camera_alt_outlined),
              title: const Text('拍照识别 (OCR)'),
              onTap: () => Navigator.pop(ctx, 'camera'),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('相册选图 (OCR)'),
              onTap: () => Navigator.pop(ctx, 'gallery'),
            ),
            ListTile(
              leading: const Icon(Icons.upload_file_outlined),
              title: const Text('导入文档 (PDF / Word / TXT)'),
              onTap: () => Navigator.pop(ctx, 'document'),
            ),
            ListTile(
              leading: const Icon(Icons.content_paste_outlined),
              title: const Text('粘贴参考文本'),
              onTap: () => Navigator.pop(ctx, 'paste'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || choice == null) return;
    if (choice == 'paste') {
      await _addTextOrOcrAttachment();
    } else if (choice == 'camera') {
      await _captureCameraOcrAndAttach();
    } else if (choice == 'gallery') {
      await _pickGalleryOcrAndAttach();
    } else if (choice == 'document') {
      await _pickDocumentFilesAndParse();
    }
  }

  Future<void> _pickDocumentFilesAndParse() async {
    final paths = await AiDocumentPickerHelper.pickDocumentPaths();
    if (paths.isNotEmpty) {
      widget.controller.runDocumentFiles(paths);
    }
  }

  Future<void> _openCollateAndOcr(List<String> paths) async {
    if (paths.isEmpty || !mounted) return;
    final ocrConfig = ref.read(ocrConfigProvider);
    if (!ocrConfig.isConfigured) {
      showAppToast(context, '请先在设置中配置 OCR 接口');
      return;
    }

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      isDismissible: false,
      enableDrag: false,
      backgroundColor: Colors.transparent,
      builder: (ctx) => DocumentCollateSheet(
        initialImagePaths: paths,
        onConfirm: (documents) {
          if (documents.isEmpty) return;
          widget.controller.runCollatedOcr(documents);
        },
      ),
    );
  }

  Future<void> _captureCameraOcrAndAttach() async {
    final pages = <String>[];
    var more = true;
    while (more) {
      final p = await AppImagePicker.pickSingleImage(source: ImageSource.camera);
      if (p == null) break;
      pages.add(p);
      if (!mounted) break;
      more = await showModalBottomSheet<bool>(
            context: context,
            builder: (c2) => SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => Navigator.pop(c2, true),
                        child: Text('继续拍（已拍 ${pages.length} 页）'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: FilledButton(
                        onPressed: () => Navigator.pop(c2, false),
                        child: const Text('去整理并识别'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ) ??
          false;
    }
    if (pages.isNotEmpty && mounted) {
      await _openCollateAndOcr(pages);
    }
  }

  Future<void> _pickGalleryOcrAndAttach() async {
    final paths = await AppImagePicker.pickMultiImages();
    if (paths.isNotEmpty && mounted) {
      await _openCollateAndOcr(paths);
    }
  }

  String _formatTemplateAttachmentPreview(TemplateAiAttachment att) {
    switch (att) {
      case TextSampleAttachment():
        return att.text;
      case TemplateRefAttachment():
        final buf = StringBuffer();
        if (att.content.globalGuidance.trim().isNotEmpty) {
          buf
            ..writeln('【全文撰写要求】')
            ..writeln(att.content.globalGuidance.trim())
            ..writeln();
        }
        for (final s in att.structure.sortedSlots) {
          final sc = att.content.slots[s.key];
          if (sc == null || sc.isEmpty) continue;
          buf.writeln('【${s.label}】');
          if (sc.guidance.trim().isNotEmpty) {
            buf.writeln('要求：${sc.guidance.trim()}');
          }
          for (var i = 0; i < sc.examples.length; i++) {
            final ex = sc.examples[i].trim();
            if (ex.isNotEmpty) {
              buf.writeln('范例 ${i + 1}：$ex');
            }
          }
          buf.writeln();
        }
        return buf.toString().trim();
      case StarredRecordAttachment():
      case ReviewFeedbackAttachment():
        final record = att is StarredRecordAttachment
            ? att.record
            : (att as ReviewFeedbackAttachment).record;
        final raw = record.recordJson;
        if (raw == null || raw.trim().isEmpty) return '（无文书内容）';
        try {
          final map = jsonDecode(raw) as Map<String, dynamic>;
          final labelMap = <String, String>{};
          for (final s in record.recordMeta?.slotSnapshots ?? const []) {
            final k = s['key']?.toString();
            final l = s['label']?.toString();
            if (k != null && k.isNotEmpty) {
              labelMap[k] = (l != null && l.isNotEmpty) ? l : k;
            }
          }
          final buf = StringBuffer();
          for (final e in map.entries) {
            final v = e.value?.toString().trim() ?? '';
            if (v.isEmpty) continue;
            buf
              ..writeln('【${labelMap[e.key] ?? e.key}】')
              ..writeln(v)
              ..writeln();
          }
          return buf.toString().trim();
        } catch (_) {
          return raw;
        }
    }
  }

  List<AiComposerAttachmentItem> _buildComposerAttachmentItems(
    TemplateAiSessionController ctrl,
  ) {
    final items = <AiComposerAttachmentItem>[];

    for (final job in ctrl.pendingOcrs) {
      items.add(
        AiComposerAttachmentItem(
          id: job.id,
          title: job.title,
          subtitle: job.statusLabel,
          imagePaths: job.imagePaths,
          fallbackIcon: job.fallbackIcon,
          isPending: job.isRunning,
          isFailed: job.isFailed,
          onTap: () => showAiAttachmentPreviewSheet(
            context: context,
            title: job.title,
            text: '',
            imagePaths: job.imagePaths,
            isPending: job.isRunning,
            pendingStatusText: job.statusLabel,
            errorText: job.error,
            onRemove: () => ctrl.dismissPendingOcr(job.id),
          ),
          onRemove: () => ctrl.dismissPendingOcr(job.id),
        ),
      );
    }

    for (final att in ctrl.attachments) {
      final isTextSample = att is TextSampleAttachment;
      final imagePaths =
          isTextSample ? att.imagePaths : const <String>[];
      final icon = switch (att) {
        TextSampleAttachment() => Icons.article_outlined,
        TemplateRefAttachment() => Icons.file_copy_outlined,
        StarredRecordAttachment() => Icons.description_outlined,
        ReviewFeedbackAttachment() => Icons.rate_review_outlined,
      };
      final subtitle = switch (att) {
        TextSampleAttachment() => imagePaths.isNotEmpty
            ? '${imagePaths.length} 页 · 查看文字/原图'
            : '${att.text.trim().length} 字 · 点此查看',
        TemplateRefAttachment() => '${att.structure.name} · 模板参考',
        StarredRecordAttachment() => '历史文书 · 点此查看',
        ReviewFeedbackAttachment() => '改稿记录 · 点此查看',
      };

      items.add(
        AiComposerAttachmentItem(
          id: att.id,
          title: att.chipLabel,
          subtitle: subtitle,
          imagePaths: imagePaths,
          fallbackIcon: icon,
          onTap: () => showAiAttachmentPreviewSheet(
            context: context,
            title: att.chipLabel,
            text: _formatTemplateAttachmentPreview(att),
            imagePaths: imagePaths,
            onSaveText: isTextSample && !ctrl.isSending
                ? (updated) => ctrl.updateTextAttachment(att.id, updated)
                : null,
            onRemove:
                ctrl.isSending ? null : () => ctrl.removeAttachment(att.id),
          ),
          onRemove:
              ctrl.isSending ? null : () => ctrl.removeAttachment(att.id),
        ),
      );
    }

    return items;
  }

  Future<void> _addTextOrOcrAttachment() async {
    final textCtrl = TextEditingController();
    final result = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) {
        final bottomInset = MediaQuery.of(ctx).viewInsets.bottom;
        return Padding(
          padding: EdgeInsets.fromLTRB(18, 14, 18, 16 + bottomInset),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Text(
                    '粘贴参考文本',
                    style:
                        TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600),
                  ),
                  const Spacer(),
                  IconButton(
                    icon: const Icon(Icons.close, size: 20),
                    visualDensity: VisualDensity.compact,
                    onPressed: () => Navigator.pop(ctx),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              TextField(
                controller: textCtrl,
                autofocus: true,
                maxLines: 8,
                minLines: 4,
                style: const TextStyle(fontSize: 13),
                decoration: InputDecoration(
                  hintText: '粘贴范文或写作规范（建议先去除隐私信息）',
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: () {
                    final txt = textCtrl.text.trim();
                    if (txt.isEmpty) {
                      showAppToast(ctx, '请先粘贴参考文本');
                      return;
                    }
                    Navigator.pop(ctx, txt);
                  },
                  child: const Text('添加为参考'),
                ),
              ),
            ],
          ),
        );
      },
    );

    WidgetsBinding.instance.addPostFrameCallback((_) => textCtrl.dispose());
    if (result == null || !mounted) return;
    final idx = widget.controller.attachments
            .whereType<TextSampleAttachment>()
            .length +
        1;
    widget.controller.addAttachment(
      TextSampleAttachment(
        id: 'txt_${DateTime.now().microsecondsSinceEpoch}',
        title: idx == 1 ? '参考文本' : '参考文本 $idx',
        text: result,
      ),
    );
  }

  Future<void> _showMentionPicker() async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.description_outlined),
              title: const Text('引用历史文书'),
              onTap: () => Navigator.pop(ctx, 'star'),
            ),
            ListTile(
              leading: const Icon(Icons.file_copy_outlined),
              title: const Text('引用其他模板'),
              onTap: () => Navigator.pop(ctx, 'tpl'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || choice == null) return;
    if (choice == 'star') {
      await _pickStarredRecordAttachments();
    } else if (choice == 'tpl') {
      await _pickOtherTemplateAttachment();
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final mq = MediaQuery.of(context);
    final screenH = mq.size.height - mq.padding.top;
    final targetHeight = _isFullScreen ? screenH : (screenH * 0.75);
    final ctrl = widget.controller;
    final focusKey = ctrl.focusSlotKey;
    final focusSlotLabel = focusKey == null
        ? null
        : widget.targetStructure.slots
                .where((s) => s.key == focusKey)
                .firstOrNull
                ?.label ??
            focusKey;

    return Padding(
      padding: EdgeInsets.only(bottom: mq.viewInsets.bottom),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
        height: targetHeight.clamp(320.0, screenH),
        decoration: BoxDecoration(
          color: cs.surface,
          borderRadius: _isFullScreen
              ? BorderRadius.zero
              : const BorderRadius.vertical(top: Radius.circular(20)),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.12),
              blurRadius: 16,
              offset: const Offset(0, -3),
            ),
          ],
        ),
        child: SafeArea(
          top: _isFullScreen,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Draggable top handle + header bar:
              // swipe UP -> full screen; swipe DOWN -> 75% or collapse to canvas
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onVerticalDragStart: (_) => _dragDeltaY = 0,
                onVerticalDragUpdate: (d) => _dragDeltaY += d.delta.dy,
                onVerticalDragEnd: (d) {
                  final v = d.primaryVelocity ?? 0;
                  if (_dragDeltaY < -28 || v < -280) {
                    if (!_isFullScreen) {
                      setState(() => _isFullScreen = true);
                    }
                  } else if (_dragDeltaY > 36 || v > 280) {
                    if (_isFullScreen) {
                      setState(() => _isFullScreen = false);
                    } else {
                      Navigator.pop(context);
                    }
                  }
                  _dragDeltaY = 0;
                },
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Center(
                      child: Container(
                        width: 40,
                        height: 4,
                        margin: const EdgeInsets.only(top: 8, bottom: 2),
                        decoration: BoxDecoration(
                          color: cs.outlineVariant.withValues(alpha: 0.75),
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
                      child: Row(
                        children: [
                          Icon(Icons.auto_awesome, size: 18, color: cs.primary),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'AI 模板助手 · ${widget.targetStructure.name}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          if (ctrl.history.isNotEmpty && !ctrl.isSending)
                            IconButton(
                              tooltip: '清空对话',
                              icon: const Icon(Icons.delete_sweep_outlined,
                                  size: 19),
                              visualDensity: VisualDensity.compact,
                              onPressed: ctrl.clearHistory,
                            ),
                          IconButton(
                            tooltip: _isFullScreen ? '退出全屏' : '全屏显示',
                            icon: Icon(
                              _isFullScreen
                                  ? Icons.close_fullscreen_rounded
                                  : Icons.open_in_full_rounded,
                              size: 18,
                            ),
                            visualDensity: VisualDensity.compact,
                            onPressed: () =>
                                setState(() => _isFullScreen = !_isFullScreen),
                          ),
                          IconButton(
                            tooltip: '收起回画布',
                            icon: const Icon(Icons.keyboard_arrow_down_rounded,
                                size: 24),
                            visualDensity: VisualDensity.compact,
                            onPressed: () => Navigator.pop(context),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),

              // Main conversation feed (or clean centered starters when empty)
              Expanded(
                child: ctrl.history.isEmpty && !ctrl.isSending
                    ? _buildEmptyStarterFeed(cs)
                    : ListView.builder(
                        controller: _scrollCtrl,
                        padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
                        itemCount:
                            ctrl.history.length + (ctrl.isSending ? 1 : 0),
                        itemBuilder: (_, idx) {
                          if (ctrl.isSending && idx == ctrl.history.length) {
                            return _buildStreamingAssistantMessage(cs, ctrl);
                          }
                          return _buildTurnItem(ctrl.history[idx], cs);
                        },
                      ),
              ),

              // In-app reference quick-pick bar (@ 历史文书 / 其他模板 + optional focus slot)
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 4, 14, 4),
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      _refPill(
                        cs,
                        icon: Icons.description_outlined,
                        label: '历史文书',
                        onTap: ctrl.isSending
                            ? null
                            : _pickStarredRecordAttachments,
                      ),
                      const SizedBox(width: 6),
                      _refPill(
                        cs,
                        icon: Icons.file_copy_outlined,
                        label: '其他模板',
                        onTap: ctrl.isSending
                            ? null
                            : _pickOtherTemplateAttachment,
                      ),
                      if (focusSlotLabel != null) ...[
                        const SizedBox(width: 6),
                        InputChip(
                          visualDensity: VisualDensity.compact,
                          materialTapTargetSize:
                              MaterialTapTargetSize.shrinkWrap,
                          label: Text(
                            '仅改：$focusSlotLabel',
                            style: const TextStyle(fontSize: 12),
                          ),
                          onDeleted: ctrl.isSending
                              ? null
                              : () => ctrl.setFocusSlotKey(null),
                        ),
                      ],
                    ],
                  ),
                ),
              ),

              // Modern Doubao/DeepSeek-style rounded composer box (attachments & live OCR INSIDE!)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 2, 12, 10),
                child: Container(
                  decoration: BoxDecoration(
                    color: cs.surfaceContainerLow,
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(
                      color: cs.outlineVariant.withValues(alpha: 0.6),
                    ),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      AiInComposerAttachmentStrip(
                        items: _buildComposerAttachmentItems(ctrl),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(6, 4, 6, 4),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            IconButton(
                              tooltip: '添加文本或拍照识别',
                              icon: Icon(
                                Icons.add_circle_outline_rounded,
                                size: 22,
                                color: cs.onSurfaceVariant,
                              ),
                              visualDensity: VisualDensity.compact,
                              onPressed: ctrl.isSending
                                  ? null
                                  : _showExternalInputMenu,
                            ),
                            Expanded(
                              child: TextField(
                                controller: ctrl.inputCtrl,
                                enabled: !ctrl.isSending,
                                maxLines: 4,
                                minLines: 1,
                                style:
                                    const TextStyle(fontSize: 14, height: 1.4),
                                onChanged: (val) {
                                  final sel = ctrl.inputCtrl.selection;
                                  if (sel.start > 0 &&
                                      val.isNotEmpty &&
                                      val[sel.start - 1] == '@') {
                                    _showMentionPicker();
                                  }
                                },
                                decoration: InputDecoration(
                                  hintText: '输入要求，或输入 @ 引用历史文书/模板',
                                  hintStyle: TextStyle(
                                    fontSize: 13.5,
                                    color: cs.onSurfaceVariant
                                        .withValues(alpha: 0.55),
                                  ),
                                  border: InputBorder.none,
                                  isDense: true,
                                  contentPadding: const EdgeInsets.symmetric(
                                    horizontal: 4,
                                    vertical: 9,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 4),
                            if (ctrl.isSending)
                              IconButton.filled(
                                tooltip: '停止生成',
                                style: IconButton.styleFrom(
                                  backgroundColor: Colors.red.shade600,
                                  foregroundColor: Colors.white,
                                  visualDensity: VisualDensity.compact,
                                ),
                                onPressed: ctrl.cancelCurrent,
                                icon: const Icon(Icons.stop_rounded, size: 18),
                              )
                            else
                              IconButton.filled(
                                tooltip: '发送',
                                style: IconButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                ),
                                onPressed: ctrl.hasRunningOcr
                                    ? null
                                    : () => ctrl.send(),
                                icon: const Icon(
                                  Icons.arrow_upward_rounded,
                                  size: 18,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildEmptyStarterFeed(ColorScheme cs) {
    const starters = _starterPrompts;
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 28, 20, 16),
      children: [
        Center(
          child: Icon(
            Icons.auto_awesome,
            size: 28,
            color: cs.primary.withValues(alpha: 0.7),
          ),
        ),
        const SizedBox(height: 10),
        Center(
          child: Text(
            '告诉我你要怎么生成或调整模板',
            style: TextStyle(
              fontSize: 14.5,
              fontWeight: FontWeight.w500,
              color: cs.onSurface,
            ),
          ),
        ),
        const SizedBox(height: 18),
        for (final s in starters) ...[
          InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () {
              widget.controller.inputCtrl.text = s;
              widget.controller.inputCtrl.selection =
                  TextSelection.collapsed(offset: s.length);
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
              decoration: BoxDecoration(
                color: cs.surfaceContainerLow,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: cs.outlineVariant.withValues(alpha: 0.45),
                ),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      s,
                      style: TextStyle(
                        fontSize: 13,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ),
                  Icon(
                    Icons.north_west_rounded,
                    size: 15,
                    color: cs.onSurfaceVariant.withValues(alpha: 0.6),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),
        ],
      ],
    );
  }

  Widget _buildTurnItem(TemplateChatTurn turn, ColorScheme cs) {
    final isUser = turn.role == 'user';
    if (isUser) {
      return Align(
        alignment: Alignment.centerRight,
        child: Container(
          constraints: BoxConstraints(
            maxWidth: MediaQuery.sizeOf(context).width * 0.82,
          ),
          margin: const EdgeInsets.only(bottom: 14),
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
          decoration: BoxDecoration(
            color: cs.primaryContainer.withValues(alpha: 0.72),
            borderRadius: const BorderRadius.only(
              topLeft: Radius.circular(16),
              topRight: Radius.circular(16),
              bottomLeft: Radius.circular(16),
              bottomRight: Radius.circular(4),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (turn.attachmentLabels.isNotEmpty) ...[
                Wrap(
                  spacing: 4,
                  runSpacing: 4,
                  children: [
                    for (final label in turn.attachmentLabels)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: cs.surface.withValues(alpha: 0.85),
                          borderRadius: BorderRadius.circular(5),
                        ),
                        child: Text(
                          label,
                          style: TextStyle(
                            fontSize: 11,
                            color: cs.primary,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 5),
              ],
              Text(
                turn.displayText,
                style: const TextStyle(fontSize: 14, height: 1.45),
              ),
            ],
          ),
        ),
      );
    }

    // Assistant message (clean full-width Doubao/DeepSeek look)
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (turn.reasoning.trim().isNotEmpty) ...[
            _CollapsibleReasoningBox(
              reasoning: turn.reasoning.trim(),
              isStreaming: false,
            ),
            const SizedBox(height: 8),
          ],
          SelectableText(
            turn.displayText,
            style: const TextStyle(fontSize: 14, height: 1.5),
          ),
          if (turn.touchedKeys.isNotEmpty) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.fromLTRB(12, 9, 10, 9),
              decoration: BoxDecoration(
                color: cs.surfaceContainerLow,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: cs.primary.withValues(alpha: 0.25),
                ),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '已生成 ${turn.touchedKeys.length} 项模板改动',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: cs.onSurface,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${turn.touchedKeys.take(4).join("、")}${turn.touchedKeys.length > 4 ? " 等" : ""}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                    ),
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.fact_check_outlined, size: 16),
                    label: const Text(
                      '查看改动',
                      style: TextStyle(fontSize: 12.5),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildStreamingAssistantMessage(
    ColorScheme cs,
    TemplateAiSessionController ctrl,
  ) {
    final hasReasoning = ctrl.streamingReasoning.trim().isNotEmpty;
    final hasReply = ctrl.streamingReply.trim().isNotEmpty;

    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (hasReasoning) ...[
            _CollapsibleReasoningBox(
              reasoning: ctrl.streamingReasoning.trim(),
              isStreaming: !hasReply && !ctrl.isWritingFields,
            ),
            const SizedBox(height: 8),
          ],
          if (hasReply)
            Text(
              ctrl.streamingReply,
              style: const TextStyle(fontSize: 14, height: 1.5),
            ),
          const SizedBox(height: 6),
          Row(
            children: [
              SizedBox(
                width: 13,
                height: 13,
                child: CircularProgressIndicator(
                  strokeWidth: 1.8,
                  color: cs.primary,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                ctrl.isWritingFields
                    ? '正在整理字段修改…'
                    : (hasReply
                        ? '正在回复…'
                        : (hasReasoning ? '正在思考…' : '正在连接模型…')),
                style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _refPill(
    ColorScheme cs, {
    required IconData icon,
    required String label,
    required VoidCallback? onTap,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: cs.surfaceContainerHighest.withValues(alpha: 0.5),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 14, color: cs.primary),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: cs.onSurface,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CollapsibleReasoningBox extends StatefulWidget {
  final String reasoning;
  final bool isStreaming;

  const _CollapsibleReasoningBox({
    required this.reasoning,
    required this.isStreaming,
  });

  @override
  State<_CollapsibleReasoningBox> createState() =>
      _CollapsibleReasoningBoxState();
}

class _CollapsibleReasoningBoxState extends State<_CollapsibleReasoningBox> {
  static const int _maxCollapsedLines = 5;
  static const double _collapsedMaxHeight = 88;
  bool _expanded = false;
  final _streamingScrollCtrl = ScrollController();

  @override
  void didUpdateWidget(covariant _CollapsibleReasoningBox oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isStreaming &&
        !_expanded &&
        widget.reasoning != oldWidget.reasoning) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_streamingScrollCtrl.hasClients) {
          _streamingScrollCtrl.jumpTo(
            _streamingScrollCtrl.position.maxScrollExtent,
          );
        }
      });
    }
  }

  @override
  void dispose() {
    _streamingScrollCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final textStyle = TextStyle(
      fontSize: 12,
      height: 1.45,
      color: cs.onSurfaceVariant.withValues(alpha: 0.85),
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final contentWidth = (constraints.maxWidth - 20).clamp(80.0, 2000.0);
        final painter = TextPainter(
          text: TextSpan(text: widget.reasoning, style: textStyle),
          textDirection: Directionality.of(context),
          maxLines: _maxCollapsedLines,
        )..layout(maxWidth: contentWidth);
        final exceedsLimit = painter.didExceedMaxLines;

        return Container(
          decoration: BoxDecoration(
            color: cs.surfaceContainerHighest.withValues(alpha: 0.42),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: cs.outlineVariant.withValues(alpha: 0.45),
            ),
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: exceedsLimit
                ? () => setState(() => _expanded = !_expanded)
                : null,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(10, 7, 10, 5),
                  child: Row(
                    children: [
                      Icon(
                        Icons.psychology_outlined,
                        size: 14,
                        color: cs.onSurfaceVariant,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        widget.isStreaming ? '思考中…' : '已深度思考',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                      const Spacer(),
                      if (exceedsLimit) ...[
                        Text(
                          _expanded ? '收起' : '展开',
                          style: TextStyle(
                            fontSize: 11,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                        Icon(
                          _expanded
                              ? Icons.keyboard_arrow_up_rounded
                              : Icons.keyboard_arrow_down_rounded,
                          size: 16,
                          color: cs.onSurfaceVariant,
                        ),
                      ],
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
                  child: _expanded || !exceedsLimit
                      ? Text(widget.reasoning, style: textStyle)
                      : widget.isStreaming
                          ? ConstrainedBox(
                              constraints: const BoxConstraints(
                                maxHeight: _collapsedMaxHeight,
                              ),
                              child: SingleChildScrollView(
                                controller: _streamingScrollCtrl,
                                physics: const NeverScrollableScrollPhysics(),
                                child: Text(widget.reasoning, style: textStyle),
                              ),
                            )
                          : Text(
                              widget.reasoning,
                              maxLines: _maxCollapsedLines,
                              overflow: TextOverflow.ellipsis,
                              style: textStyle,
                            ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
