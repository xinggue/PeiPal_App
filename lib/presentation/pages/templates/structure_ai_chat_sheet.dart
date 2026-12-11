import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:peipal/presentation/widgets/common/app_toast.dart';

import '../../../data/services/media/app_image_picker.dart';
import '../../../data/services/structure_field_assistant.dart';
import '../../../domain/models/template.dart';
import '../../../providers/providers.dart';
import '../../widgets/chat/document_collate_sheet.dart';
import 'ai_attachment_strip.dart';
import 'structure_ai_session_controller.dart';

/// Add-only AI field assistant drawer for [TemplateEditorPage]:
/// - Defaults to 75% screen height; swipe handle up for full screen, down to collapse
///   WITHOUT cancelling in-flight streaming requests;
/// - No `@` reference button — focuses solely on `+` (拍照/相册整理 OCR & 粘贴表单文本)
///   and free-form chat;
/// - Displays an inline checkbox list of suggested new fields right inside AI's reply
///   for one-tap addition to the document type.
class StructureAiChatSheet extends ConsumerStatefulWidget {
  final StructureAiSessionController controller;
  final bool autoOpenExternalMenu;

  const StructureAiChatSheet({
    super.key,
    required this.controller,
    this.autoOpenExternalMenu = false,
  });

  @override
  ConsumerState<StructureAiChatSheet> createState() =>
      _StructureAiChatSheetState();
}

class _StructureAiChatSheetState extends ConsumerState<StructureAiChatSheet> {
  final _scrollCtrl = ScrollController();
  bool _isFullScreen = false;
  double _dragDeltaY = 0;
  int _lastTurnCount = 0;

  static const _starterPrompts = [
    '根据拍照或粘贴的表单提取字段',
    '按科室场景从零生成字段清单',
    '对照参考材料补充遗漏的字段',
  ];

  @override
  void initState() {
    super.initState();
    _lastTurnCount = widget.controller.history.length;
    widget.controller.addListener(_onControllerChanged);

    if (widget.autoOpenExternalMenu) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _showExternalInputMenu();
      });
    }
  }

  @override
  void dispose() {
    // Never cancel controller's in-flight streaming request on collapse.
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
              title: const Text('拍照识别表单 (OCR)'),
              onTap: () => Navigator.pop(ctx, 'camera'),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('相册选图识别 (OCR)'),
              onTap: () => Navigator.pop(ctx, 'gallery'),
            ),
            ListTile(
              leading: const Icon(Icons.upload_file_outlined),
              title: const Text('导入文档 (PDF / Word / TXT)'),
              onTap: () => Navigator.pop(ctx, 'document'),
            ),
            ListTile(
              leading: const Icon(Icons.content_paste_outlined),
              title: const Text('粘贴表单或文书文本'),
              onTap: () => Navigator.pop(ctx, 'paste'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || choice == null) return;
    if (choice == 'paste') {
      await _addPastedTextAttachment();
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

  List<AiComposerAttachmentItem> _buildComposerAttachmentItems(
    StructureAiSessionController ctrl,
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
      items.add(
        AiComposerAttachmentItem(
          id: att.id,
          title: att.title,
          subtitle: att.imagePaths.isNotEmpty
              ? '${att.imagePaths.length} 页 · 查看文字/原图'
              : '${att.text.trim().length} 字 · 点此查看',
          imagePaths: att.imagePaths,
          fallbackIcon: Icons.article_outlined,
          onTap: () => showAiAttachmentPreviewSheet(
            context: context,
            title: att.title,
            text: att.text,
            imagePaths: att.imagePaths,
            onSaveText: ctrl.isSending
                ? null
                : (updated) => ctrl.updateTextAttachment(att.id, updated),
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

  Future<void> _addPastedTextAttachment() async {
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
                    '粘贴表单或文书文本',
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
                  hintText: '粘贴空白表单栏目、病历结构或文书样例…',
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  const Spacer(),
                  FilledButton(
                    onPressed: () {
                      final txt = textCtrl.text.trim();
                      if (txt.isEmpty) return;
                      Navigator.pop(ctx, txt);
                    },
                    child: const Text('添加到参考'),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
    textCtrl.dispose();

    if (result != null && result.isNotEmpty && mounted) {
      final firstLine = result
          .split('\n')
          .map((e) => e.trim())
          .firstWhere((e) => e.isNotEmpty, orElse: () => '粘贴表单');
      final shortTitle =
          firstLine.length > 10 ? '${firstLine.substring(0, 10)}…' : firstLine;
      widget.controller.addAttachment(
        StructureFieldAttachment(
          id: 'txt_${DateTime.now().microsecondsSinceEpoch}',
          title: '文本：$shortTitle',
          text: result,
        ),
      );
    }
  }

  String _typeBadgeLabel(SlotType t) => switch (t) {
        SlotType.dropdown || SlotType.typedChoice => '单选',
        SlotType.checkbox => '多选',
        SlotType.date => '日期',
        _ => '',
      };

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final ctrl = widget.controller;
    final media = MediaQuery.of(context);
    final screenH = media.size.height;
    final sheetHeight = _isFullScreen ? screenH : (screenH * 0.76);

    return AnimatedContainer(
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      height: sheetHeight,
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: _isFullScreen
            ? BorderRadius.zero
            : const BorderRadius.vertical(top: Radius.circular(20)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.14),
            blurRadius: 16,
            offset: const Offset(0, -2),
          ),
        ],
      ),
      child: SafeArea(
        top: _isFullScreen,
        bottom: true,
        child: Padding(
          padding: EdgeInsets.only(bottom: media.viewInsets.bottom),
          child: Column(
            children: [
              // Draggable handle: swipe up -> fullscreen; swipe down -> 75% -> collapse
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onVerticalDragStart: (_) => _dragDeltaY = 0,
                onVerticalDragUpdate: (d) => _dragDeltaY += d.delta.dy,
                onVerticalDragEnd: (d) {
                  final vy = d.primaryVelocity ?? 0;
                  if (_dragDeltaY < -36 || vy < -320) {
                    if (!_isFullScreen) setState(() => _isFullScreen = true);
                  } else if (_dragDeltaY > 44 || vy > 360) {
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
                    Padding(
                      padding: const EdgeInsets.only(top: 10, bottom: 4),
                      child: Container(
                        width: 38,
                        height: 4,
                        decoration: BoxDecoration(
                          color: cs.outlineVariant.withValues(alpha: 0.7),
                          borderRadius: BorderRadius.circular(999),
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 8, 8),
                      child: Row(
                        children: [
                          Icon(Icons.auto_awesome, size: 19, color: cs.primary),
                          const SizedBox(width: 7),
                          const Text(
                            'AI 字段助手',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const Spacer(),
                          if (ctrl.history.isNotEmpty && !ctrl.isSending)
                            IconButton(
                              tooltip: '新建对话',
                              icon: const Icon(Icons.refresh_rounded, size: 20),
                              visualDensity: VisualDensity.compact,
                              onPressed: ctrl.clearHistory,
                            ),
                          IconButton(
                            tooltip: _isFullScreen ? '恢复半屏' : '全屏展开',
                            icon: Icon(
                              _isFullScreen
                                  ? Icons.close_fullscreen_rounded
                                  : Icons.open_in_full_rounded,
                              size: 19,
                            ),
                            visualDensity: VisualDensity.compact,
                            onPressed: () =>
                                setState(() => _isFullScreen = !_isFullScreen),
                          ),
                          IconButton(
                            tooltip: '收起回画布（后台继续生成）',
                            icon: const Icon(
                              Icons.keyboard_arrow_down_rounded,
                              size: 24,
                            ),
                            visualDensity: VisualDensity.compact,
                            onPressed: () => Navigator.pop(context),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              Divider(
                height: 1,
                color: cs.outlineVariant.withValues(alpha: 0.45),
              ),

              // Message stream
              Expanded(
                child: ctrl.history.isEmpty && !ctrl.isSending
                    ? _buildEmptyState(cs)
                    : ListView.builder(
                        controller: _scrollCtrl,
                        padding: const EdgeInsets.fromLTRB(16, 14, 16, 18),
                        itemCount:
                            ctrl.history.length + (ctrl.isSending ? 1 : 0),
                        itemBuilder: (_, idx) {
                          if (idx < ctrl.history.length) {
                            return _buildTurnBubble(cs, ctrl, idx);
                          }
                          return _buildStreamingBubble(cs, ctrl);
                        },
                      ),
              ),

              // Unified rounded composer box with attachments & live OCR progress INSIDE!
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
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
                              tooltip: '拍照 / 相册识别 / 粘贴文本',
                              icon: Icon(
                                Icons.add_circle_outline_rounded,
                                color: cs.onSurfaceVariant,
                                size: 22,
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
                                minLines: 1,
                                maxLines: 4,
                                style:
                                    const TextStyle(fontSize: 14, height: 1.4),
                                textInputAction: TextInputAction.send,
                                onSubmitted: (_) => ctrl.send(),
                                decoration: InputDecoration(
                                  hintText: '输入要求，或点 + 拍表单 / 贴文本…',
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
                                icon: const Icon(Icons.stop_rounded, size: 18),
                                onPressed: ctrl.cancelCurrent,
                              )
                            else
                              IconButton.filled(
                                tooltip: '发送',
                                style: IconButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                ),
                                icon: const Icon(
                                  Icons.arrow_upward_rounded,
                                  size: 18,
                                ),
                                onPressed: ctrl.hasRunningOcr
                                    ? null
                                    : () => ctrl.send(),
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

  Widget _buildEmptyState(ColorScheme cs) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 28, 20, 20),
      children: [
        Center(
          child: Container(
            width: 52,
            height: 52,
            decoration: BoxDecoration(
              color: cs.primaryContainer.withValues(alpha: 0.75),
              borderRadius: BorderRadius.circular(16),
            ),
            child: Icon(Icons.auto_awesome, color: cs.primary, size: 26),
          ),
        ),
        const SizedBox(height: 14),
        const Center(
          child: Text(
            'AI 字段助手',
            style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
          ),
        ),
        const SizedBox(height: 18),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
                ),
                icon: const Icon(Icons.camera_alt_outlined, size: 16),
                label: const Text('拍表单', style: TextStyle(fontSize: 12.5)),
                onPressed: _captureCameraOcrAndAttach,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
                ),
                icon: const Icon(Icons.upload_file_outlined, size: 16),
                label: const Text('导文档', style: TextStyle(fontSize: 12.5)),
                onPressed: _pickDocumentFilesAndParse,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
                ),
                icon: const Icon(Icons.content_paste_outlined, size: 16),
                label: const Text('贴文本', style: TextStyle(fontSize: 12.5)),
                onPressed: _addPastedTextAttachment,
              ),
            ),
          ],
        ),
        const SizedBox(height: 18),
        for (final prompt in _starterPrompts) ...[
          InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => widget.controller.send(overrideMessage: prompt),
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
              decoration: BoxDecoration(
                color: cs.surfaceContainerLow,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: cs.outlineVariant.withValues(alpha: 0.5),
                ),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      prompt,
                      style: TextStyle(
                        fontSize: 13.5,
                        color: cs.onSurface,
                      ),
                    ),
                  ),
                  Icon(
                    Icons.arrow_forward_ios_rounded,
                    size: 13,
                    color: cs.onSurfaceVariant,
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

  Widget _buildTurnBubble(
    ColorScheme cs,
    StructureAiSessionController ctrl,
    int turnIndex,
  ) {
    final turn = ctrl.history[turnIndex];
    if (turn.role == 'user') {
      return Align(
        alignment: Alignment.centerRight,
        child: Container(
          margin: const EdgeInsets.only(bottom: 14, left: 40),
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 10),
          decoration: BoxDecoration(
            color: cs.primaryContainer,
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
                    for (final lbl in turn.attachmentLabels)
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
                          lbl,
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

    final suggestions = turn.suggestedFields;
    final selected = ctrl.selectedIndicesForTurn(turnIndex);
    final added = ctrl.addedIndicesForTurn(turnIndex);
    final pendingSelectedCount =
        selected.where((i) => !added.contains(i)).length;
    final remainingSelectable = suggestions.length - added.length;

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
          if (suggestions.isNotEmpty) ...[
            const SizedBox(height: 10),
            Container(
              decoration: BoxDecoration(
                color: cs.surfaceContainerLow,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: cs.outlineVariant.withValues(alpha: 0.55),
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 9, 8, 7),
                    child: Row(
                      children: [
                        Text(
                          '建议新增字段 (${suggestions.length})',
                          style: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const Spacer(),
                        if (remainingSelectable > 0)
                          TextButton(
                            style: TextButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 8),
                              minimumSize: Size.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            onPressed: () =>
                                ctrl.toggleSelectAllForTurn(turnIndex),
                            child: Text(
                              pendingSelectedCount == remainingSelectable
                                  ? '取消全选'
                                  : '全选',
                              style: const TextStyle(fontSize: 12),
                            ),
                          ),
                      ],
                    ),
                  ),
                  Divider(
                    height: 1,
                    color: cs.outlineVariant.withValues(alpha: 0.4),
                  ),
                  for (var i = 0; i < suggestions.length; i++) ...[
                    if (i > 0)
                      Divider(
                        height: 1,
                        indent: 42,
                        color: cs.outlineVariant.withValues(alpha: 0.3),
                      ),
                    _buildSuggestedFieldRow(
                      cs,
                      field: suggestions[i],
                      isAdded: added.contains(i),
                      isSelected: selected.contains(i),
                      onTap: () => ctrl.toggleSelection(turnIndex, i),
                    ),
                  ],
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
                    child: remainingSelectable == 0
                        ? Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(
                                Icons.check_circle_outline,
                                size: 16,
                                color: Colors.green.shade700,
                              ),
                              const SizedBox(width: 5),
                              Text(
                                '本批建议字段已全部添加',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w500,
                                  color: Colors.green.shade700,
                                ),
                              ),
                            ],
                          )
                        : FilledButton.icon(
                            icon: const Icon(Icons.add_rounded, size: 18),
                            label: Text(
                              pendingSelectedCount > 0
                                  ? '添加到字段列表 ($pendingSelectedCount)'
                                  : '请先勾选要添加的字段',
                            ),
                            onPressed: pendingSelectedCount == 0
                                ? null
                                : () {
                                    final count =
                                        ctrl.commitSelectedFields(turnIndex);
                                    if (count > 0 && mounted) {
                                      showAppToast(context, '已添加 $count 个字段');
                                    }
                                  },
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

  Widget _buildSuggestedFieldRow(
    ColorScheme cs, {
    required SuggestedField field,
    required bool isAdded,
    required bool isSelected,
    required VoidCallback onTap,
  }) {
    final typeLbl = _typeBadgeLabel(field.type);
    final metaParts = <String>[
      if (field.options?.isNotEmpty == true)
        '选项：${field.options!.join(" / ")}',
      if (field.defaultValue?.isNotEmpty == true)
        '默认：${field.defaultValue}',
      if (field.catalogType?.isNotEmpty == true) '关联词库',
    ];

    return InkWell(
      onTap: isAdded ? null : onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 7, 12, 7),
        child: Row(
          children: [
            SizedBox(
              width: 30,
              height: 28,
              child: isAdded
                  ? Icon(
                      Icons.check_circle,
                      size: 18,
                      color: Colors.green.shade600,
                    )
                  : Checkbox(
                      value: isSelected,
                      visualDensity: VisualDensity.compact,
                      onChanged: (_) => onTap(),
                    ),
            ),
            const SizedBox(width: 4),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          field.label,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w500,
                            color: isAdded
                                ? cs.onSurfaceVariant
                                : cs.onSurface,
                          ),
                        ),
                      ),
                      if (typeLbl.isNotEmpty) ...[
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: cs.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            typeLbl,
                            style: TextStyle(
                              fontSize: 10.5,
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  if (metaParts.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        metaParts.join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            if (isAdded)
              Text(
                '已添加',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w500,
                  color: Colors.green.shade700,
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildStreamingBubble(
    ColorScheme cs,
    StructureAiSessionController ctrl,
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
                    ? '正在整理建议字段…'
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
