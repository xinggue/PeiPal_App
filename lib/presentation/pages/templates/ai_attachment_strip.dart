import 'dart:io';

import 'package:dio/dio.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:peipal/presentation/widgets/common/app_toast.dart';

import '../../../data/services/document_processing_service.dart';
import '../../../data/services/media/document_parser_service.dart';
import '../../../data/services/task/app_lifecycle_gate.dart';
import '../../../domain/models/document_parser_provider.dart';
import '../../../providers/document_parser_provider.dart';

/// Represents an in-progress (or failed) OCR or document-parsing job displayed
/// live inside the AI chat input composer box.
class PendingOcrJob {
  final String id;
  final String title;
  final List<String> imagePaths;
  int currentPage;
  final int totalPages;
  String? customStatus;
  final IconData fallbackIcon;
  final CancelToken? cancelToken;
  String? error;

  PendingOcrJob({
    required this.id,
    required this.title,
    this.imagePaths = const [],
    this.currentPage = 1,
    this.totalPages = 1,
    this.customStatus,
    this.fallbackIcon = Icons.description_outlined,
    this.cancelToken,
    this.error,
  });

  bool get isFailed => error != null;
  bool get isRunning => error == null;

  String get statusLabel {
    if (isFailed) return imagePaths.isNotEmpty ? '识别失败' : '解析失败';
    if (customStatus != null && customStatus!.isNotEmpty) return customStatus!;
    if (totalPages > 1) return '识别中 $currentPage/$totalPages';
    return '识别中…';
  }
}

/// Shared file picker + document parser bridge reusing the app's existing
/// [DocumentParserService] (local text) and [DocumentParserApi] (PDF/Word/Office).
class AiDocumentPickerHelper {
  static Future<List<String>> pickDocumentPaths() async {
    final typeGroup = XTypeGroup(
      label: '文档',
      extensions: const <String>[
        'pdf',
        'docx',
        'doc',
        'ppt',
        'pptx',
        'xls',
        'xlsx',
        'wps',
        'html',
        'htm',
        'txt',
        'text',
        'md',
        'markdown',
        'csv',
        'json',
      ],
      uniformTypeIdentifiers: defaultTargetPlatform == TargetPlatform.iOS
          ? const <String>[
              'com.adobe.pdf',
              'org.openxmlformats.wordprocessingml.document',
              'com.microsoft.word.doc',
              'org.openxmlformats.presentationml.presentation',
              'com.microsoft.powerpoint.ppt',
              'org.openxmlformats.spreadsheetml.sheet',
              'com.microsoft.excel.xls',
              'public.data',
              'public.text',
              'public.json',
            ]
          : null,
    );
    final files = await openFiles(acceptedTypeGroups: <XTypeGroup>[typeGroup]);
    return files.map((f) => f.path).where((p) => p.isNotEmpty).toList();
  }

  static String fileNameOf(String path) {
    final normalized = path.replaceAll('\\', '/');
    final idx = normalized.lastIndexOf('/');
    final name = idx >= 0 ? normalized.substring(idx + 1) : normalized;
    return name.trim().isEmpty ? '文档' : name.trim();
  }

  static IconData iconForPath(String path) {
    final ext = DocumentParserProviderConfig.extension(path);
    return switch (ext) {
      'pdf' => Icons.picture_as_pdf_outlined,
      'doc' || 'docx' || 'wps' => Icons.description_outlined,
      'xls' || 'xlsx' || 'csv' => Icons.table_chart_outlined,
      'ppt' || 'pptx' => Icons.slideshow_outlined,
      _ => Icons.article_outlined,
    };
  }

  /// Validates and parses one document file (local text or cloud PDF/Office),
  /// reporting live stage labels via [onStatus].
  static Future<String> parseDocumentFile(
    WidgetRef ref,
    String path, {
    required CancelToken cancelToken,
    required void Function(String status) onStatus,
  }) async {
    final local = DocumentParserProviderConfig.isLocalFile(path);
    if (local) {
      onStatus('读取文件中…');
      await DocumentProcessingService.validateFile(path, null);
      return (await DocumentParserService.parseFileText(path)).trim();
    }

    await ref.read(documentParserProvider.notifier).ready;
    final settings = ref.read(documentParserProvider).valueOrNull;
    final config = settings?.activeProvider;
    await DocumentProcessingService.validateFile(path, config);

    onStatus('上传文件中…');
    final api = ref.read(documentParserApiProvider);
    String? remoteTaskId;
    var bgResumeCount = 0;
    const maxBgResumes = 3;

    while (true) {
      if (cancelToken.isCancelled) throw cancelToken.cancelError!;
      final requestStartGen = AppLifecycleGate.instance.backgroundGeneration;
      try {
        final result = await api.parse(
          config!,
          path,
          cancelToken: cancelToken,
          remoteTaskId: remoteTaskId,
          onTaskCreated: (id) async {
            remoteTaskId = id;
            onStatus('解析文档中…');
          },
        );
        return result.text.trim();
      } catch (e) {
        if (!cancelToken.isCancelled &&
            AppLifecycleGate.instance.shouldAutoResume(e, requestStartGen) &&
            bgResumeCount < maxBgResumes) {
          bgResumeCount++;
          onStatus('切回前台继续…');
          await AppLifecycleGate.instance
              .waitUntilForeground(cancelToken: cancelToken);
          onStatus(remoteTaskId != null ? '解析文档中…' : '上传文件中…');
          await Future<void>.delayed(const Duration(milliseconds: 350));
          continue;
        }
        rethrow;
      }
    }
  }
}

/// View-model for one rich attachment card rendered inside the AI composer box.
class AiComposerAttachmentItem {
  final String id;
  final String title;
  final String? subtitle;
  final List<String> imagePaths;
  final IconData fallbackIcon;
  final bool isPending;
  final bool isFailed;
  final VoidCallback? onTap;
  final VoidCallback? onRemove;

  const AiComposerAttachmentItem({
    required this.id,
    required this.title,
    this.subtitle,
    this.imagePaths = const [],
    this.fallbackIcon = Icons.description_outlined,
    this.isPending = false,
    this.isFailed = false,
    this.onTap,
    this.onRemove,
  });
}

/// Horizontal rich attachment strip placed INSIDE the rounded AI composer box
/// (above the TextField row), supporting live OCR progress thumbnails and
/// tap-to-inspect detail previews.
class AiInComposerAttachmentStrip extends StatelessWidget {
  final List<AiComposerAttachmentItem> items;

  const AiInComposerAttachmentStrip({
    super.key,
    required this.items,
  });

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();
    final cs = Theme.of(context).colorScheme;

    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
      child: SizedBox(
        height: 54,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          itemCount: items.length,
          separatorBuilder: (_, _) => const SizedBox(width: 8),
          itemBuilder: (_, idx) => _AttachmentCard(item: items[idx], cs: cs),
        ),
      ),
    );
  }
}

class _AttachmentCard extends StatelessWidget {
  final AiComposerAttachmentItem item;
  final ColorScheme cs;

  const _AttachmentCard({required this.item, required this.cs});

  @override
  Widget build(BuildContext context) {
    final hasImage = item.imagePaths.isNotEmpty;
    final borderColor = item.isFailed
        ? Colors.red.withValues(alpha: 0.55)
        : item.isPending
            ? cs.primary.withValues(alpha: 0.45)
            : cs.outlineVariant.withValues(alpha: 0.65);

    return Material(
      color: cs.surface,
      borderRadius: BorderRadius.circular(11),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: item.onTap,
        child: Container(
          constraints: const BoxConstraints(maxWidth: 204),
          padding: const EdgeInsets.fromLTRB(6, 5, 4, 5),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(11),
            border: Border.all(color: borderColor),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Thumbnail or icon box
              SizedBox(
                width: 40,
                height: 40,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(7),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      if (hasImage)
                        Image.file(
                          File(item.imagePaths.first),
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) => Container(
                            color: cs.surfaceContainerHighest,
                            child: Icon(
                              Icons.image_outlined,
                              size: 18,
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                        )
                      else
                        Container(
                          color: cs.primaryContainer.withValues(alpha: 0.5),
                          alignment: Alignment.center,
                          child: Icon(
                            item.fallbackIcon,
                            size: 19,
                            color: cs.primary,
                          ),
                        ),
                      if (item.isPending)
                        Container(
                          color: Colors.black.withValues(alpha: 0.42),
                          alignment: Alignment.center,
                          child: const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          ),
                        )
                      else if (item.isFailed)
                        Container(
                          color: Colors.red.withValues(alpha: 0.55),
                          alignment: Alignment.center,
                          child: const Icon(
                            Icons.error_outline,
                            size: 18,
                            color: Colors.white,
                          ),
                        )
                      else if (item.imagePaths.length > 1)
                        Positioned(
                          right: 2,
                          bottom: 2,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 4,
                              vertical: 0.5,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.65),
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text(
                              '${item.imagePaths.length}',
                              style: const TextStyle(
                                fontSize: 9.5,
                                fontWeight: FontWeight.w600,
                                color: Colors.white,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      item.subtitle ?? (hasImage ? '点此查看' : '点此预览'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: item.isPending || item.isFailed
                            ? FontWeight.w600
                            : FontWeight.normal,
                        color: item.isFailed
                            ? Colors.red.shade700
                            : item.isPending
                                ? cs.primary
                                : cs.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              if (item.onRemove != null) ...[
                const SizedBox(width: 2),
                InkWell(
                  borderRadius: BorderRadius.circular(999),
                  onTap: item.onRemove,
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: Icon(
                      Icons.close_rounded,
                      size: 15,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Interactive detail preview sheet for any staged AI attachment:
/// - Shows recognized text (editable when [onSaveText] is provided)
/// - Shows zoomable original photo gallery when [imagePaths] is non-empty
/// - Handles live in-progress or failed OCR states gracefully
Future<void> showAiAttachmentPreviewSheet({
  required BuildContext context,
  required String title,
  required String text,
  List<String> imagePaths = const [],
  bool isPending = false,
  String? pendingStatusText,
  String? errorText,
  ValueChanged<String>? onSaveText,
  VoidCallback? onRemove,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => _AiAttachmentPreviewBody(
      title: title,
      initialText: text,
      imagePaths: imagePaths,
      isPending: isPending,
      pendingStatusText: pendingStatusText,
      errorText: errorText,
      onSaveText: onSaveText,
      onRemove: onRemove,
    ),
  );
}

class _AiAttachmentPreviewBody extends StatefulWidget {
  final String title;
  final String initialText;
  final List<String> imagePaths;
  final bool isPending;
  final String? pendingStatusText;
  final String? errorText;
  final ValueChanged<String>? onSaveText;
  final VoidCallback? onRemove;

  const _AiAttachmentPreviewBody({
    required this.title,
    required this.initialText,
    required this.imagePaths,
    required this.isPending,
    this.pendingStatusText,
    this.errorText,
    this.onSaveText,
    this.onRemove,
  });

  @override
  State<_AiAttachmentPreviewBody> createState() =>
      _AiAttachmentPreviewBodyState();
}

class _AiAttachmentPreviewBodyState extends State<_AiAttachmentPreviewBody> {
  late int _tabIndex; // 0 = 文字, 1 = 原图
  late TextEditingController _textCtrl;
  late PageController _pageCtrl;
  int _currentImageIdx = 0;
  bool _textDirty = false;

  bool get _hasImages => widget.imagePaths.isNotEmpty;
  bool get _canEditText =>
      widget.onSaveText != null && !widget.isPending && widget.errorText == null;

  @override
  void initState() {
    super.initState();
    // While OCR is running and images exist, default directly to 原图 tab.
    _tabIndex = (widget.isPending && _hasImages) ? 1 : 0;
    _textCtrl = TextEditingController(text: widget.initialText)
      ..addListener(() {
        final dirty = _textCtrl.text.trim() != widget.initialText.trim();
        if (dirty != _textDirty && mounted) {
          setState(() => _textDirty = dirty);
        }
      });
    _pageCtrl = PageController();
  }

  @override
  void dispose() {
    _textCtrl.dispose();
    _pageCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final media = MediaQuery.of(context);

    return Container(
      height: media.size.height * 0.82,
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: EdgeInsets.only(bottom: media.viewInsets.bottom),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Handle
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  margin: const EdgeInsets.only(top: 10, bottom: 4),
                  decoration: BoxDecoration(
                    color: cs.outlineVariant.withValues(alpha: 0.7),
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
              ),
              // Header
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 8, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            widget.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          if (widget.isPending &&
                              widget.pendingStatusText != null)
                            Text(
                              widget.pendingStatusText!,
                              style: TextStyle(
                                fontSize: 12,
                                color: cs.primary,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                        ],
                      ),
                    ),
                    if (widget.onRemove != null)
                      IconButton(
                        tooltip: '移除附件',
                        icon: Icon(
                          Icons.delete_outline,
                          size: 20,
                          color: Colors.red.shade600,
                        ),
                        visualDensity: VisualDensity.compact,
                        onPressed: () {
                          widget.onRemove!();
                          Navigator.pop(context);
                        },
                      ),
                    IconButton(
                      icon: const Icon(Icons.close, size: 20),
                      visualDensity: VisualDensity.compact,
                      onPressed: () => Navigator.pop(context),
                    ),
                  ],
                ),
              ),
              if (_hasImages)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                  child: SegmentedButton<int>(
                    segments: [
                      const ButtonSegment(value: 0, label: Text('识别文字')),
                      ButtonSegment(
                        value: 1,
                        label: Text('原图 (${widget.imagePaths.length} 页)'),
                      ),
                    ],
                    selected: {_tabIndex},
                    onSelectionChanged: (s) =>
                        setState(() => _tabIndex = s.first),
                  ),
                ),
              Divider(
                height: 1,
                color: cs.outlineVariant.withValues(alpha: 0.45),
              ),
              Expanded(
                child: _tabIndex == 1 && _hasImages
                    ? _buildImageGallery(cs)
                    : _buildTextPreview(cs),
              ),
              if (_tabIndex == 0 && !widget.isPending && widget.errorText == null)
                Container(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
                  decoration: BoxDecoration(
                    color: cs.surface,
                    border: Border(
                      top: BorderSide(
                        color: cs.outlineVariant.withValues(alpha: 0.45),
                      ),
                    ),
                  ),
                  child: Row(
                    children: [
                      OutlinedButton.icon(
                        icon: const Icon(Icons.copy_outlined, size: 16),
                        label: const Text('复制文字'),
                        onPressed: () {
                          Clipboard.setData(
                            ClipboardData(text: _textCtrl.text),
                          );
                          showAppToast(context, '已复制文字');
                        },
                      ),
                      const Spacer(),
                      if (_canEditText && _textDirty)
                        FilledButton.icon(
                          icon: const Icon(Icons.check, size: 17),
                          label: const Text('保存修改'),
                          onPressed: () {
                            widget.onSaveText!(_textCtrl.text.trim());
                            showAppToast(context, '已更新附件文本');
                            Navigator.pop(context);
                          },
                        ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTextPreview(ColorScheme cs) {
    if (widget.isPending) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(strokeWidth: 2.4),
            const SizedBox(height: 12),
            Text(
              widget.pendingStatusText ?? '正在识别中…',
              style: TextStyle(fontSize: 13.5, color: cs.onSurfaceVariant),
            ),
          ],
        ),
      );
    }

    if (widget.errorText != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.error_outline, size: 40, color: Colors.red.shade600),
              const SizedBox(height: 10),
              Text(
                widget.errorText!,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13.5, color: Colors.red.shade700),
              ),
            ],
          ),
        ),
      );
    }

    if (_canEditText) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        child: TextField(
          controller: _textCtrl,
          expands: true,
          maxLines: null,
          minLines: null,
          textAlignVertical: TextAlignVertical.top,
          style: const TextStyle(fontSize: 13.5, height: 1.55),
          decoration: InputDecoration(
            filled: true,
            fillColor: cs.surfaceContainerLowest,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(
                color: cs.outlineVariant.withValues(alpha: 0.5),
              ),
            ),
            contentPadding: const EdgeInsets.all(14),
          ),
        ),
      );
    }

    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: SelectableText(
        widget.initialText.isEmpty ? '（无文本内容）' : widget.initialText,
        style: const TextStyle(fontSize: 13.5, height: 1.55),
      ),
    );
  }

  Widget _buildImageGallery(ColorScheme cs) {
    final total = widget.imagePaths.length;
    return Column(
      children: [
        Expanded(
          child: PageView.builder(
            controller: _pageCtrl,
            itemCount: total,
            onPageChanged: (i) => setState(() => _currentImageIdx = i),
            itemBuilder: (_, idx) {
              final path = widget.imagePaths[idx];
              return InteractiveViewer(
                minScale: 0.8,
                maxScale: 4.0,
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Center(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: Image.file(
                        File(path),
                        fit: BoxFit.contain,
                        errorBuilder: (_, _, _) => Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.broken_image_outlined,
                              size: 44,
                              color: cs.onSurfaceVariant,
                            ),
                            const SizedBox(height: 8),
                            Text(
                              '原图文件不可用',
                              style: TextStyle(color: cs.onSurfaceVariant),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        if (total > 1)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                IconButton(
                  icon: const Icon(Icons.chevron_left_rounded),
                  onPressed: _currentImageIdx > 0
                      ? () => _pageCtrl.previousPage(
                            duration: const Duration(milliseconds: 200),
                            curve: Curves.easeOut,
                          )
                      : null,
                ),
                Text(
                  '第 ${_currentImageIdx + 1} / $total 页',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                    color: cs.onSurfaceVariant,
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.chevron_right_rounded),
                  onPressed: _currentImageIdx < total - 1
                      ? () => _pageCtrl.nextPage(
                            duration: const Duration(milliseconds: 200),
                            curve: Curves.easeOut,
                          )
                      : null,
                ),
              ],
            ),
          ),
      ],
    );
  }
}
