import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:peipal/presentation/widgets/common/app_toast.dart';

import '../../../data/services/content_template_extractor.dart';
import '../../../data/services/media/app_image_picker.dart';
import '../../../domain/models/content_template.dart';
import '../../../domain/models/template.dart';
import '../../../providers/providers.dart';

/// Multi-turn conversational AI composer for creating, refining, adapting,
/// and updating a [ContentTemplate] directly on the editor canvas.
class TemplateAiComposerSheet extends ConsumerStatefulWidget {
  final Template targetStructure;
  final String? editingContentTemplateId;
  final String Function() getTemplateName;
  final String Function() getGlobalGuidance;
  final Map<String, TemplateSlotDraft> Function() getCurrentFields;
  final bool Function() getHasAnyContent;
  final List<TemplateChatTurn> history;
  final List<TemplateAiAttachment> initialAttachments;
  final String? initialPrompt;
  final String? initialFocusSlotKey;
  final bool autoOpenTextPicker;
  final bool autoOpenTemplatePicker;
  final void Function(TemplateAiResult result) onApplyResult;
  final void Function(List<TemplateChatTurn> history) onHistoryChanged;

  const TemplateAiComposerSheet({
    super.key,
    required this.targetStructure,
    required this.editingContentTemplateId,
    required this.getTemplateName,
    required this.getGlobalGuidance,
    required this.getCurrentFields,
    required this.getHasAnyContent,
    required this.history,
    this.initialAttachments = const [],
    this.initialPrompt,
    this.initialFocusSlotKey,
    this.autoOpenTextPicker = false,
    this.autoOpenTemplatePicker = false,
    required this.onApplyResult,
    required this.onHistoryChanged,
  });

  @override
  ConsumerState<TemplateAiComposerSheet> createState() =>
      _TemplateAiComposerSheetState();
}

class _TemplateAiComposerSheetState
    extends ConsumerState<TemplateAiComposerSheet> {
  final _inputCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();

  late List<TemplateChatTurn> _history;
  late List<TemplateAiAttachment> _attachments;
  String? _focusSlotKey;

  bool _isSending = false;
  int _streamChars = 0;
  CancelToken? _cancelToken;
  int _appliedCountInDrawer = 0;

  static const _emptyPrompts = [
    '根据参考材料拆解生成内容模板',
    '仅提炼通用撰写要求，不保留具体病例范例',
    '参照所选模板改编适配当前文书',
  ];

  static const _editPrompts = [
    '补齐尚未填写的空白字段',
    '精简撰写要求并检查范例是否冲突',
    '根据参考内容优化表达习惯和撰写要求',
  ];

  @override
  void initState() {
    super.initState();
    _history = List<TemplateChatTurn>.from(widget.history);
    _attachments = List<TemplateAiAttachment>.from(widget.initialAttachments);
    _focusSlotKey = widget.initialFocusSlotKey;
    if (widget.initialPrompt != null && widget.initialPrompt!.trim().isNotEmpty) {
      _inputCtrl.text = widget.initialPrompt!.trim();
    }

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
    _cancelToken?.cancel();
    _inputCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollCtrl.hasClients) {
        _scrollCtrl.animateTo(
          _scrollCtrl.position.maxScrollExtent,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _pickStarredRecordAttachments() async {
    final starred = await ref.read(messageRepositoryProvider).getStarredRecords();
    final patients = await ref.read(patientRepositoryProvider).getAll();
    if (!mounted) return;

    if (starred.isEmpty) {
      showAppToast(context, '暂无收藏文书，可在文书审阅页点击星标收藏');
      return;
    }

    final patientNameById = {for (final p in patients) p.id: p.name};
    final existingIds = _attachments
        .whereType<StarredRecordAttachment>()
        .map((a) => a.record.id)
        .toSet();
    final selected = Set<String>.from(existingIds);

    final picked = await showModalBottomSheet<Set<String>>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final df = DateFormat('MM-dd HH:mm');
          return ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(ctx).height * 0.72,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 14, 12, 8),
                  child: Row(
                    children: [
                      const Text(
                        '选择收藏文书',
                        style: TextStyle(
                          fontSize: 15.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const Spacer(),
                      FilledButton.tonal(
                        style: FilledButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                        ),
                        onPressed: () => Navigator.pop(ctx, selected),
                        child: Text('确定 (${selected.length})'),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Flexible(
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: starred.length,
                    itemBuilder: (_, i) {
                      final m = starred[i];
                      final meta = m.recordMeta;
                      final title = (meta?.starNote?.trim().isNotEmpty == true)
                          ? meta!.starNote!.trim()
                          : (meta?.templateName ?? '已生成文书');
                      final pName = patientNameById[m.patientId] ?? '';
                      final subParts = [
                        if (meta?.templateName != null &&
                            meta!.templateName != title)
                          meta.templateName!,
                        if (pName.isNotEmpty) pName,
                        df.format(m.createdAt.toLocal()),
                      ];
                      final isChecked = selected.contains(m.id);
                      return CheckboxListTile(
                        dense: true,
                        value: isChecked,
                        title: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        subtitle: Text(
                          subParts.join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 11.5),
                        ),
                        onChanged: (v) {
                          setSheetState(() {
                            if (v == true) {
                              selected.add(m.id);
                            } else {
                              selected.remove(m.id);
                            }
                          });
                        },
                      );
                    },
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );

    if (picked == null || !mounted) return;
    final byId = {for (final m in starred) m.id: m};
    setState(() {
      _attachments.removeWhere((a) => a is StarredRecordAttachment);
      for (final id in picked) {
        final m = byId[id];
        if (m == null) continue;
        final meta = m.recordMeta;
        final title = (meta?.starNote?.trim().isNotEmpty == true)
            ? meta!.starNote!.trim()
            : (meta?.templateName ?? '已生成文书');
        _attachments.add(
          StarredRecordAttachment(
            id: 'star_${m.id}',
            record: m,
            displayTitle: title,
            patientName: patientNameById[m.patientId],
          ),
        );
      }
    });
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
            maxHeight: MediaQuery.sizeOf(ctx).height * 0.72,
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
    final attId = 'tpl_${picked.id}';
    setState(() {
      _attachments.removeWhere((a) => a.id == attId);
      _attachments.add(
        TemplateRefAttachment(
          id: attId,
          structure: st,
          content: picked,
        ),
      );
    });
  }

  Future<void> _addTextOrOcrAttachment() async {
    final textCtrl = TextEditingController();
    final titleCtrl = TextEditingController(text: '参考文本');
    var isOcr = false;
    var ocrStatus = '';

    Future<void> runOcr(
      List<String> paths,
      StateSetter setModalState,
      BuildContext modalCtx,
    ) async {
      if (paths.isEmpty) return;
      final ocrConfig = ref.read(ocrConfigProvider);
      if (!ocrConfig.isConfigured) {
        if (modalCtx.mounted) {
          showAppToast(modalCtx, '请先在设置中配置 OCR 接口');
        }
        return;
      }
      setModalState(() {
        isOcr = true;
        ocrStatus = '正在识别 ${paths.length} 页文字…';
      });
      try {
        var clean = await ref.read(apiServiceProvider).extractTextFromImages(paths);
        const headers = [
          '结果来自 PaddleOCR-VL\n\n',
          '结果来自 智谱 GLM-OCR\n\n',
          '结果来自 面壁智能文档解析\n\n',
          '结果来自 MinerU\n\n',
          '结果来自 Apple Vision\n\n',
          '结果来自 PaddleOCR 本地\n\n',
        ];
        for (final h in headers) {
          if (clean.startsWith(h)) {
            clean = clean.substring(h.length);
            break;
          }
        }
        if (!modalCtx.mounted) return;
        final existing = textCtrl.text.trim();
        setModalState(() {
          textCtrl.text = existing.isEmpty ? clean : '$existing\n\n$clean';
        });
      } catch (e) {
        if (modalCtx.mounted) {
          showAppToast(modalCtx, 'OCR 识别失败: $e');
        }
      } finally {
        if (modalCtx.mounted) {
          setModalState(() {
            isOcr = false;
            ocrStatus = '';
          });
        }
      }
    }

    final result = await showModalBottomSheet<({String title, String text})>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) {
          final bottomInset = MediaQuery.of(ctx).viewInsets.bottom;
          return Padding(
            padding: EdgeInsets.fromLTRB(18, 14, 18, 16 + bottomInset),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Text(
                        '粘贴参考文本 / 拍照识别',
                        style: TextStyle(
                          fontSize: 15.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const Spacer(),
                      IconButton(
                        icon: const Icon(Icons.close, size: 20),
                        visualDensity: VisualDensity.compact,
                        onPressed: () => Navigator.pop(ctx),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      ActionChip(
                        avatar: const Icon(Icons.camera_alt_outlined, size: 14),
                        label: const Text('拍照 OCR', style: TextStyle(fontSize: 12)),
                        onPressed: isOcr
                            ? null
                            : () async {
                                final pages = <String>[];
                                var more = true;
                                while (more) {
                                  final p = await AppImagePicker.pickSingleImage(
                                    source: ImageSource.camera,
                                  );
                                  if (p == null) break;
                                  pages.add(p);
                                  if (!ctx.mounted) break;
                                  more = await showModalBottomSheet<bool>(
                                        context: ctx,
                                        builder: (c2) => SafeArea(
                                          child: Padding(
                                            padding: const EdgeInsets.all(16),
                                            child: Row(
                                              children: [
                                                Expanded(
                                                  child: OutlinedButton(
                                                    onPressed: () =>
                                                        Navigator.pop(c2, true),
                                                    child: Text(
                                                        '继续拍（已拍 ${pages.length} 页）'),
                                                  ),
                                                ),
                                                const SizedBox(width: 12),
                                                Expanded(
                                                  child: FilledButton(
                                                    onPressed: () =>
                                                        Navigator.pop(c2, false),
                                                    child: const Text('完成并识别'),
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                      ) ??
                                      false;
                                }
                                if (pages.isNotEmpty && ctx.mounted) {
                                  await runOcr(pages, setModalState, ctx);
                                }
                              },
                      ),
                      const SizedBox(width: 8),
                      ActionChip(
                        avatar: const Icon(Icons.photo_library_outlined, size: 14),
                        label: const Text('相册 OCR', style: TextStyle(fontSize: 12)),
                        onPressed: isOcr
                            ? null
                            : () async {
                                final paths = await AppImagePicker.pickMultiImages();
                                if (paths.isNotEmpty && ctx.mounted) {
                                  await runOcr(paths, setModalState, ctx);
                                }
                              },
                      ),
                    ],
                  ),
                  if (isOcr) ...[
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                        const SizedBox(width: 8),
                        Text(ocrStatus, style: const TextStyle(fontSize: 12)),
                      ],
                    ),
                  ],
                  const SizedBox(height: 8),
                  TextField(
                    controller: textCtrl,
                    maxLines: 7,
                    minLines: 4,
                    style: const TextStyle(fontSize: 13),
                    decoration: InputDecoration(
                      hintText: '粘贴范文、科室规范或 OCR 文本（建议去除隐私信息）',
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
                      onPressed: isOcr
                          ? null
                          : () {
                              final txt = textCtrl.text.trim();
                              if (txt.isEmpty) {
                                showAppToast(ctx, '请先输入或识别参考文本');
                                return;
                              }
                              Navigator.pop(ctx, (
                                title: titleCtrl.text.trim().isEmpty
                                    ? '参考文本'
                                    : titleCtrl.text.trim(),
                                text: txt,
                              ));
                            },
                      child: const Text('添加为参考'),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );

    WidgetsBinding.instance.addPostFrameCallback((_) {
      textCtrl.dispose();
      titleCtrl.dispose();
    });

    if (result == null || !mounted) return;
    final idx = _attachments.whereType<TextSampleAttachment>().length + 1;
    final label = idx == 1 ? result.title : '${result.title} $idx';
    setState(() {
      _attachments.add(
        TextSampleAttachment(
          id: 'txt_${DateTime.now().microsecondsSinceEpoch}',
          title: label,
          text: result.text,
        ),
      );
    });
  }

  Future<void> _showQuickMentionMenu() async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.star_outline_rounded),
              title: const Text('引用收藏文书'),
              onTap: () => Navigator.pop(ctx, 'star'),
            ),
            ListTile(
              leading: const Icon(Icons.file_copy_outlined),
              title: const Text('引用其他模板'),
              onTap: () => Navigator.pop(ctx, 'tpl'),
            ),
            ListTile(
              leading: const Icon(Icons.document_scanner_outlined),
              title: const Text('粘贴文本 / 拍照 OCR'),
              onTap: () => Navigator.pop(ctx, 'text'),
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
    } else if (choice == 'text') {
      await _addTextOrOcrAttachment();
    }
  }

  Future<void> _send() async {
    if (_isSending) return;
    if (!ref.read(llmConfigProvider).isConfigured) {
      showAppToast(context, '请先在设置中配置 API 密钥');
      return;
    }

    final text = _inputCtrl.text.trim();
    if (text.isEmpty && _attachments.isEmpty) {
      showAppToast(context, '请输入要求或添加参考材料');
      return;
    }

    final sentAttachments = List<TemplateAiAttachment>.from(_attachments);
    final attachmentLabels = sentAttachments.map((a) => a.chipLabel).toList();
    final focusKey = _focusSlotKey;
    final userDisplay = text.isNotEmpty
        ? text
        : '根据所附参考材料生成或更新模板';

    final userPromptSummary = [
      if (focusKey != null) '[聚焦字段:$focusKey]',
      if (attachmentLabels.isNotEmpty) '[参考:${attachmentLabels.join("、")}]',
      userDisplay,
    ].join(' ');

    final cancelToken = CancelToken();
    setState(() {
      _isSending = true;
      _streamChars = 0;
      _cancelToken = cancelToken;
      _inputCtrl.clear();
      _attachments.clear();
      _history.add(
        TemplateChatTurn(
          role: 'user',
          displayText: userDisplay,
          promptText: userPromptSummary,
          attachmentLabels: attachmentLabels,
        ),
      );
    });
    widget.onHistoryChanged(List.unmodifiable(_history));
    _scrollToBottom();

    try {
      await ref.read(extractorConfigProvider.notifier).ready;
      if (!mounted) return;

      final priorHistory = _history.length > 1
          ? _history.sublist(0, _history.length - 1)
          : const <TemplateChatTurn>[];

      final result = await ref.read(contentTemplateExtractorProvider).assist(
            targetStructure: widget.targetStructure,
            templateName: widget.getTemplateName(),
            currentGlobalGuidance: widget.getGlobalGuidance(),
            currentFields: widget.getCurrentFields(),
            userMessage: text,
            attachments: sentAttachments,
            history: priorHistory,
            focusSlotKey: focusKey,
            config: ref.read(extractorConfigProvider),
            cancelToken: cancelToken,
            onChunk: (_, acc) {
              if (mounted) {
                setState(() => _streamChars = acc.length);
              }
            },
          );

      if (!mounted) return;

      final touchedKeys = <String>[
        if (result.hasGlobalGuidanceChange) '全文要求',
        ...result.fields.keys,
      ];

      if (result.hasEdits) {
        widget.onApplyResult(result);
        _appliedCountInDrawer += touchedKeys.length;
      }

      final replyText = result.reply.trim().isNotEmpty
          ? result.reply.trim()
          : (result.hasEdits
              ? '已更新 ${touchedKeys.length} 项内容，可在画布上核对变更。'
              : '未产生字段变更。');

      final assistantPromptMemory = touchedKeys.isEmpty
          ? replyText
          : '$replyText（已修改字段：${touchedKeys.join("、")}）';

      setState(() {
        _history.add(
          TemplateChatTurn(
            role: 'assistant',
            displayText: replyText,
            promptText: assistantPromptMemory,
            touchedKeys: touchedKeys,
          ),
        );
      });
      widget.onHistoryChanged(List.unmodifiable(_history));
      _scrollToBottom();
    } on DioException catch (e) {
      if (e.type == DioExceptionType.cancel) {
        if (mounted) {
          setState(() {
            if (_history.isNotEmpty && _history.last.role == 'user') {
              _history.removeLast();
            }
            _inputCtrl.text = text;
            _attachments = sentAttachments;
          });
          widget.onHistoryChanged(List.unmodifiable(_history));
          showAppToast(context, '已取消生成');
        }
      } else if (mounted) {
        _handleSendError(e, text, sentAttachments);
      }
    } catch (e) {
      if (mounted) {
        _handleSendError(e, text, sentAttachments);
      }
    } finally {
      if (mounted) {
        setState(() {
          _isSending = false;
          _cancelToken = null;
          _streamChars = 0;
        });
      }
    }
  }

  void _handleSendError(
    Object e,
    String text,
    List<TemplateAiAttachment> sentAttachments,
  ) {
    setState(() {
      if (_history.isNotEmpty && _history.last.role == 'user') {
        _history.removeLast();
      }
      _inputCtrl.text = text;
      _attachments = sentAttachments;
    });
    widget.onHistoryChanged(List.unmodifiable(_history));
    showAppToast(context, 'AI 处理失败: $e');
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    final maxH = MediaQuery.sizeOf(context).height * 0.82;
    final prompts = widget.getHasAnyContent() ? _editPrompts : _emptyPrompts;
    final focusSlotLabel = _focusSlotKey == null
        ? null
        : widget.targetStructure.slots
                .where((s) => s.key == _focusSlotKey)
                .firstOrNull
                ?.label ??
            _focusSlotKey;

    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxH),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Header
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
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
                    if (_appliedCountInDrawer > 0)
                      TextButton(
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                        ),
                        onPressed: () => Navigator.pop(context),
                        child: const Text('查看变更'),
                      ),
                    IconButton(
                      icon: const Icon(Icons.close, size: 20),
                      visualDensity: VisualDensity.compact,
                      onPressed: () {
                        _cancelToken?.cancel();
                        Navigator.pop(context);
                      },
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),

              // Conversation History
              if (_history.isNotEmpty || _isSending)
                Flexible(
                  child: ListView.builder(
                    controller: _scrollCtrl,
                    shrinkWrap: true,
                    padding: const EdgeInsets.fromLTRB(14, 10, 14, 6),
                    itemCount: _history.length + (_isSending ? 1 : 0),
                    itemBuilder: (_, idx) {
                      if (_isSending && idx == _history.length) {
                        return _buildStreamingBubble(cs);
                      }
                      return _buildTurnBubble(_history[idx], cs);
                    },
                  ),
                ),

              // Quick example prompt chips
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 8, 14, 4),
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final p in prompts) ...[
                        ActionChip(
                          visualDensity: VisualDensity.compact,
                          materialTapTargetSize:
                              MaterialTapTargetSize.shrinkWrap,
                          label: Text(p, style: const TextStyle(fontSize: 12)),
                          onPressed: _isSending
                              ? null
                              : () {
                                  _inputCtrl.text = p;
                                  _inputCtrl.selection =
                                      TextSelection.collapsed(offset: p.length);
                                },
                        ),
                        const SizedBox(width: 6),
                      ],
                    ],
                  ),
                ),
              ),

              // Reference buttons row
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 4, 14, 4),
                child: Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    _attachActionBtn(
                      cs,
                      icon: Icons.star_outline_rounded,
                      label: '收藏文书',
                      onTap: _isSending ? null : _pickStarredRecordAttachments,
                    ),
                    _attachActionBtn(
                      cs,
                      icon: Icons.file_copy_outlined,
                      label: '其他模板',
                      onTap: _isSending ? null : _pickOtherTemplateAttachment,
                    ),
                    _attachActionBtn(
                      cs,
                      icon: Icons.document_scanner_outlined,
                      label: '粘贴 / OCR',
                      onTap: _isSending ? null : _addTextOrOcrAttachment,
                    ),
                  ],
                ),
              ),

              // Active attachments & single-field focus chips
              if (_focusSlotKey != null || _attachments.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 4, 14, 4),
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      if (focusSlotLabel != null)
                        InputChip(
                          visualDensity: VisualDensity.compact,
                          avatar: Icon(
                            Icons.center_focus_strong_outlined,
                            size: 15,
                            color: cs.primary,
                          ),
                          label: Text(
                            '仅改：$focusSlotLabel',
                            style: const TextStyle(fontSize: 12),
                          ),
                          onDeleted: _isSending
                              ? null
                              : () => setState(() => _focusSlotKey = null),
                        ),
                      for (final att in _attachments)
                        InputChip(
                          visualDensity: VisualDensity.compact,
                          label: Text(
                            att.chipLabel,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 12),
                          ),
                          onDeleted: _isSending
                              ? null
                              : () => setState(() {
                                    _attachments
                                        .removeWhere((a) => a.id == att.id);
                                  }),
                        ),
                    ],
                  ),
                ),

              // Input bar
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 6, 14, 12),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _inputCtrl,
                        enabled: !_isSending,
                        maxLines: 4,
                        minLines: 1,
                        style: const TextStyle(fontSize: 13.5),
                        onChanged: (val) {
                          final sel = _inputCtrl.selection;
                          if (sel.start > 0 &&
                              val.isNotEmpty &&
                              val[sel.start - 1] == '@') {
                            _showQuickMentionMenu();
                          }
                        },
                        decoration: InputDecoration(
                          hintText: '输入要求，或输入 @ 引用收藏文书 / 其他模板',
                          hintStyle: TextStyle(
                            fontSize: 13,
                            color: cs.onSurfaceVariant.withValues(alpha: 0.6),
                          ),
                          filled: true,
                          fillColor: cs.surfaceContainerLow,
                          isDense: true,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 10,
                          ),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                            borderSide: BorderSide(
                              color: cs.outlineVariant.withValues(alpha: 0.5),
                            ),
                          ),
                          enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                            borderSide: BorderSide(
                              color: cs.outlineVariant.withValues(alpha: 0.5),
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    if (_isSending)
                      FilledButton.tonal(
                        style: FilledButton.styleFrom(
                          foregroundColor: Colors.red.shade700,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 11,
                          ),
                        ),
                        onPressed: () => _cancelToken?.cancel(),
                        child: const Text('取消'),
                      )
                    else
                      FilledButton(
                        style: FilledButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 11,
                          ),
                        ),
                        onPressed: _send,
                        child: const Text('发送'),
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

  Widget _attachActionBtn(
    ColorScheme cs, {
    required IconData icon,
    required String label,
    required VoidCallback? onTap,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
        decoration: BoxDecoration(
          color: cs.surfaceContainerHighest.withValues(alpha: 0.5),
          borderRadius: BorderRadius.circular(8),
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

  Widget _buildTurnBubble(TemplateChatTurn turn, ColorScheme cs) {
    final isUser = turn.role == 'user';
    return Align(
      alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        constraints: BoxConstraints(
          maxWidth: MediaQuery.sizeOf(context).width * 0.82,
        ),
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: isUser
              ? cs.primaryContainer.withValues(alpha: 0.7)
              : cs.surfaceContainerLow,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: isUser
                ? cs.primary.withValues(alpha: 0.2)
                : cs.outlineVariant.withValues(alpha: 0.45),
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
                        color: cs.surface.withValues(alpha: 0.8),
                        borderRadius: BorderRadius.circular(4),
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
              const SizedBox(height: 4),
            ],
            Text(
              turn.displayText,
              style: const TextStyle(fontSize: 13, height: 1.4),
            ),
            if (!isUser && turn.touchedKeys.isNotEmpty) ...[
              const SizedBox(height: 5),
              Text(
                '已更新 ${turn.touchedKeys.length} 项：${turn.touchedKeys.take(4).join("、")}${turn.touchedKeys.length > 4 ? " 等" : ""}',
                style: TextStyle(
                  fontSize: 11.5,
                  color: cs.primary,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildStreamingBubble(ColorScheme cs) {
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        decoration: BoxDecoration(
          color: cs.surfaceContainerLow,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: cs.primary.withValues(alpha: 0.25)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: cs.primary,
              ),
            ),
            const SizedBox(width: 8),
            Text(
              _streamChars > 0 ? 'AI 正在生成（已接收 $_streamChars 字）…' : 'AI 正在处理…',
              style: TextStyle(fontSize: 12.5, color: cs.primary),
            ),
          ],
        ),
      ),
    );
  }
}
