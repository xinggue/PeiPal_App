import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:peipal/presentation/widgets/common/app_sheet.dart';
import 'package:peipal/presentation/widgets/common/app_toast.dart';

import '../../../domain/models/catalog_definition.dart';
import '../../../domain/models/content_template.dart';
import '../../../domain/models/pipeline_graph.dart';
import '../../../domain/models/structure_field_summary.dart';
import '../../../domain/models/template.dart';
import '../../../domain/models/typing_profile.dart';
import '../../../data/services/structure_field_assistant.dart';
import '../../../providers/providers.dart';
import '../../../providers/storefront_compliance_provider.dart';
import '../../widgets/common/unsaved_changes_guard.dart';
import '../../widgets/templates/pipeline_grid.dart';
import 'ai_assistant_hero_card.dart';
import 'pipeline_editor_page.dart';
import 'slot_editor_sheet.dart';
import 'structure_ai_chat_sheet.dart';
import 'structure_ai_session_controller.dart';
import 'template_actions_sheet.dart';
import 'typing_flow_page.dart';
import 'typing_flow_tab.dart';

/// Modernized single-page structure template (文书类型) editor aligned with
/// [ContentTemplateEditorPage]:
/// - Top AI Field Assistant hero card + bottom persistent bar (add-only field extraction)
/// - Unified aligned info/actions card linking to: 下属内容模板 / 解析流程 / 输入流程
/// - Clean name card (version kept quietly in model)
/// - Noise-free reorderable field list with inline quick-add & compact half-screen editor
/// - Dedicated full-screen subpages for ComfyUI-style 解析流程 and low-code 输入流程
class TemplateEditorPage extends ConsumerStatefulWidget {
  final String? templateId;
  final Template? previewTemplate;
  final int initialTabIndex;
  final String? initialProfileId;

  const TemplateEditorPage({
    super.key,
    this.templateId,
    this.previewTemplate,
    this.initialTabIndex = 0,
    this.initialProfileId,
  });

  bool get isReadOnly => previewTemplate != null;

  @override
  ConsumerState<TemplateEditorPage> createState() => _TemplateEditorPageState();
}

class _TemplateEditorPageState extends ConsumerState<TemplateEditorPage> {
  late TextEditingController _nameCtrl;
  late TextEditingController _quickAddCtrl;
  String _version = '1.0';

  List<TemplateSlot> _slots = [];
  PipelineGraph? _pipeline;
  List<TypingProfile> _typingProfiles = [TypingProfile(name: '默认')];
  DateTime? _createdAt;

  bool _isSaving = false;
  bool _isNew = true;
  bool _loaded = false;
  String? _initialSnapshot;
  bool _lastDirty = false;
  bool _selectMode = false;
  final Set<int> _selectedSlots = {};

  /// Only used in read-only preview mode (e.g. Hub preview) to honor `initialTabIndex`.
  late int _previewTab;

  StructureAiSessionController? _aiSession;

  static dynamic _stripIds(dynamic value) {
    if (value is Map) {
      return {
        for (final entry in value.entries)
          if (entry.key != 'id') entry.key: _stripIds(entry.value),
      };
    }
    if (value is List) {
      return value.map(_stripIds).toList();
    }
    return value;
  }

  String _computeSnapshot() {
    final normalizedProfiles = _typingProfiles.map((p) {
      final blocks = (p.blocks.isEmpty && _slots.isNotEmpty)
          ? p.effectiveBlocks(_slots)
          : p.blocks;
      return {
        'name': p.name,
        'postKeySettleMs': p.postKeySettleMs,
        'keyComboHoldMs': p.keyComboHoldMs,
        'blocks': blocks.map((b) => _stripIds(b.toJson())).toList(),
      };
    }).toList();
    return jsonEncode({
      'name': _nameCtrl.text,
      'version': _version,
      'slots': _slots.map((s) => s.toJson()).toList(),
      'pipeline': (_pipeline ?? PipelineGraph()).toJsonString(),
      'typingProfiles': normalizedProfiles,
    });
  }

  bool get _hasUnsavedChanges {
    if (widget.isReadOnly || !_loaded || _initialSnapshot == null) return false;
    return _computeSnapshot() != _initialSnapshot;
  }

  void _onTextChanged() {
    final dirty = _hasUnsavedChanges;
    if (dirty != _lastDirty && mounted) {
      _lastDirty = dirty;
      setState(() {});
    }
  }

  @override
  void initState() {
    super.initState();
    _previewTab = widget.initialTabIndex.clamp(0, 2);
    _quickAddCtrl = TextEditingController();

    final preview = widget.previewTemplate;
    if (preview != null) {
      _nameCtrl = TextEditingController(text: preview.name);
      _version = preview.version;
      _slots = List.from(preview.slots);
      _pipeline = PipelineGraph.fromJsonString(preview.pipeline.toJsonString());
      _typingProfiles = List.from(preview.typingProfiles);
      _createdAt = preview.createdAt;
      _isNew = false;
      _loaded = true;
    } else {
      _nameCtrl = TextEditingController()..addListener(_onTextChanged);
      _isNew = widget.templateId == null;
      _aiSession = StructureAiSessionController(
        ref: ref,
        getDocName: () => _nameCtrl.text.trim(),
        getExistingSlots: () => List.unmodifiable(_slots),
        onAddFields: _onAiAddFields,
        onToast: (msg) {
          if (mounted) showAppToast(context, msg);
        },
      )..addListener(_onAiSessionChanged);

      if (_isNew) {
        _loaded = true;
        _initialSnapshot = _computeSnapshot();
      } else {
        _loadTemplate();
      }
    }
  }

  void _onAiSessionChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _loadTemplate() async {
    final t =
        await ref.read(templateRepositoryProvider).getById(widget.templateId!);
    if (t != null && mounted) {
      setState(() {
        _nameCtrl.text = t.name;
        _version = t.version;
        _slots = List.from(t.slots);
        _pipeline = t.pipeline.deepCopy();
        _typingProfiles = List.from(t.typingProfiles);
        _createdAt = t.createdAt;
        _loaded = true;
        _initialSnapshot = _computeSnapshot();
        _lastDirty = false;
      });
    }
  }

  @override
  void dispose() {
    _aiSession?.removeListener(_onAiSessionChanged);
    _aiSession?.dispose();
    _nameCtrl.removeListener(_onTextChanged);
    _nameCtrl.dispose();
    _quickAddCtrl.dispose();
    super.dispose();
  }

  void _onAiAddFields(
    List<SuggestedField> fields,
    String suggestedDocName,
  ) {
    if (fields.isEmpty) return;
    setState(() {
      final existingKeys = _slots.map((s) => s.key).toSet();
      for (final f in fields) {
        final slot = f.toTemplateSlot(
          existingKeys: existingKeys,
          order: _slots.length,
        );
        existingKeys.add(slot.key);
        _slots.add(slot);
      }
      if (_nameCtrl.text.trim().isEmpty &&
          suggestedDocName.trim().isNotEmpty) {
        _nameCtrl.text = suggestedDocName.trim();
      }
    });
  }

  Future<bool> _save({bool popOnSuccess = true}) async {
    if (_isSaving) return false;
    if (_nameCtrl.text.trim().isEmpty) {
      showAppToast(context, '请输入文书名称');
      return false;
    }
    setState(() => _isSaving = true);

    try {
      final cleanGraph = (_pipeline ?? PipelineGraph()).deepCopy()
        ..pruneDeletedSlots({for (final s in _slots) s.key});
      final template = Template(
        id: _isNew ? null : widget.templateId,
        name: _nameCtrl.text.trim(),
        version: _version,
        slots: List.from(_slots),
        pipeline: cleanGraph,
        typingProfiles: List.from(_typingProfiles),
        createdAt: _createdAt,
      );

      final repo = ref.read(templateRepositoryProvider);
      if (_isNew) {
        await repo.insert(template);
      } else {
        await repo.update(template);
      }

      ref.invalidate(templatesProvider);
      if (mounted) {
        _pipeline = cleanGraph;
        _initialSnapshot = _computeSnapshot();
        _lastDirty = false;
        if (popOnSuccess && context.canPop()) {
          context.pop();
        }
      }
      return true;
    } finally {
      if (mounted) {
        setState(() => _isSaving = false);
      }
    }
  }

  void _quickAddSlot() {
    final name = _quickAddCtrl.text.trim();
    if (name.isEmpty) return;
    final existing = _slots.map((s) => s.key).toSet();
    var key = name;
    var n = 2;
    while (existing.contains(key)) {
      key = '${name}_$n';
      n++;
    }
    setState(() {
      _slots.add(
        TemplateSlot(
          key: key,
          label: name,
          type: SlotType.text,
          order: _slots.length,
        ),
      );
      _quickAddCtrl.clear();
    });
  }

  void _addSlotWithSheet() {
    final prefill = _quickAddCtrl.text.trim();
    SlotEditorSheet.show(
      context: context,
      initialSlot: prefill.isEmpty
          ? null
          : TemplateSlot(
              key: '',
              label: prefill,
              type: SlotType.text,
              order: _slots.length,
            ),
      existingSlots: _slots,
      onSave: (newSlot) {
        setState(() {
          _slots.add(newSlot.copyWith(order: _slots.length));
          _quickAddCtrl.clear();
        });
      },
    );
  }

  void _editSlot(int index) {
    final slot = _slots[index];
    SlotEditorSheet.show(
      context: context,
      initialSlot: slot,
      existingSlots: _slots,
      onSave: (updated) {
        setState(() {
          _slots[index] = updated.copyWith(order: index);
        });
      },
      onDelete: () {
        setState(() {
          _slots.removeAt(index);
          _reindexSlots();
          _pipeline?.pruneDeletedSlots({for (final s in _slots) s.key});
        });
      },
    );
  }

  void _reindexSlots() {
    for (int i = 0; i < _slots.length; i++) {
      _slots[i] = _slots[i].copyWith(order: i);
    }
  }

  String _uniqueKey(String baseKey) {
    var candidate = '${baseKey}_copy';
    int counter = 2;
    final existing = _slots.map((s) => s.key).toSet();
    while (existing.contains(candidate)) {
      candidate = '${baseKey}_copy$counter';
      counter++;
    }
    return candidate;
  }

  Template _buildCurrentTemplate() {
    return Template(
      id: widget.templateId,
      name: _nameCtrl.text.trim().isEmpty ? '未命名' : _nameCtrl.text.trim(),
      version: _version,
      slots: List.from(_slots),
      pipeline: _pipeline ?? PipelineGraph(),
      typingProfiles: List.from(_typingProfiles),
      createdAt: _createdAt,
    );
  }

  void _openMoreActions() {
    final currentTemplate = _buildCurrentTemplate();
    showTemplateActionsSheet(
      context,
      ref,
      currentTemplate,
      onDuplicate: () async {
        final ok =
            await duplicateStructureTemplate(context, ref, currentTemplate);
        if (ok && mounted && context.canPop()) {
          context.pop();
        }
      },
      onDeleted: () {
        if (mounted && context.canPop()) context.pop();
      },
    );
  }

  Future<void> _openPipelineSubpage() async {
    final seedGraph = (_pipeline ?? PipelineGraph()).deepCopy();
    if (seedGraph.nodes.isEmpty && _slots.isNotEmpty) {
      seedGraph.nodes.add(PipelineNode(label: '起点', col: 0, row: 0));
      for (var i = 0; i < _slots.length; i++) {
        seedGraph.nodes.add(
          PipelineNode(
            label: _slots[i].label,
            slotKeys: [_slots[i].key],
            col: 1,
            row: i,
          ),
        );
      }
    }
    final result = await Navigator.push<PipelineGraph>(
      context,
      MaterialPageRoute(
        builder: (_) => PipelineEditorPage(
          templateName: _nameCtrl.text.trim(),
          initialGraph: seedGraph,
          slots: List.unmodifiable(_slots),
          readOnly: widget.isReadOnly,
        ),
      ),
    );
    if (result != null && mounted) {
      setState(() => _pipeline = result);
    }
  }

  Future<void> _openTypingFlowSubpage() async {
    final result = await Navigator.push<List<TypingProfile>>(
      context,
      MaterialPageRoute(
        builder: (_) => TypingFlowPage(
          templateName: _nameCtrl.text.trim(),
          slots: List.unmodifiable(_slots),
          initialProfiles: _typingProfiles,
          readOnly: widget.isReadOnly,
          initialProfileId: widget.initialProfileId,
        ),
      ),
    );
    if (result != null && mounted) {
      setState(() => _typingProfiles = result);
    }
  }

  void _openLinkedContentTemplatesSheet(List<ContentTemplate> linked) {
    final sid = widget.templateId;
    if (sid == null) return;
    showAppSheet<void>(
      context: context,
      builder: (ctx) {
        final cs = Theme.of(ctx).colorScheme;
        return ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(ctx).height * 0.72,
          ),
          child: SafeArea(
            top: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 6, 12, 10),
                  child: Row(
                    children: [
                      Text(
                        '下属内容模板 (${linked.length})',
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const Spacer(),
                      FilledButton.tonalIcon(
                        style: FilledButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                        ),
                        icon: const Icon(Icons.add, size: 16),
                        label: const Text('新建'),
                        onPressed: () {
                          Navigator.pop(ctx);
                          context.push('/templates/$sid/content/new');
                        },
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                if (linked.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 28,
                    ),
                    child: Center(
                      child: Text(
                        '暂无内容模板，点击右上角「新建」添加',
                        style: TextStyle(
                          fontSize: 13.5,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ),
                  )
                else
                  Flexible(
                    child: ListView.separated(
                      shrinkWrap: true,
                      itemCount: linked.length,
                      separatorBuilder: (_, _) => Divider(
                        height: 1,
                        indent: 16,
                        endIndent: 16,
                        color: cs.outlineVariant.withValues(alpha: 0.35),
                      ),
                      itemBuilder: (_, idx) {
                        final ct = linked[idx];
                        return ListTile(
                          leading: Icon(
                            Icons.article_outlined,
                            color: cs.primary,
                            size: 20,
                          ),
                          title: Text(
                            ct.name,
                            style: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          trailing: const Icon(
                            Icons.chevron_right_rounded,
                            size: 20,
                          ),
                          onTap: () {
                            Navigator.pop(ctx);
                            context.push('/templates/$sid/content/${ct.id}/edit');
                          },
                        );
                      },
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _openAiChatSheet({bool autoOpenExternalMenu = false}) {
    final session = _aiSession;
    if (session == null) return;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => StructureAiChatSheet(
        controller: session,
        autoOpenExternalMenu: autoOpenExternalMenu,
      ),
    );
  }

  String _liveAiStatusText() {
    final s = _aiSession;
    if (s == null || !s.isSending) return '';
    if (s.isWritingFields) return '正在后台整理字段列表…';
    if (s.streamingReply.trim().isNotEmpty) return 'AI 正在回复…';
    if (s.streamingReasoning.trim().isNotEmpty) return 'AI 正在思考…';
    return '正在连接模型…';
  }

  String _pipelineSummaryText() {
    final g = _pipeline;
    if (g == null || g.nodes.isEmpty) return '单阶段 (默认)';
    final steps = g.computeTopologicalSteps(_slots);
    if (steps.isEmpty) return '单阶段 (默认)';
    if (steps.length == 1 && g.edges.isEmpty) return '单阶段 (默认)';
    return '${steps.length} 阶段 · ${g.edges.length} 连线';
  }

  @override
  Widget build(BuildContext context) {
    final isAiRestricted = ref.watch(isChinaAiRestrictedProvider);
    final cs = Theme.of(context).colorScheme;
    final catalogs = (ref.watch(catalogsProvider).valueOrNull ??
            const <CatalogDefinition>[])
        .toList();
    final catalogNameById = {for (final c in catalogs) c.id: c.name};
    final linkedContentTemplates = (!widget.isReadOnly &&
            !_isNew &&
            widget.templateId != null)
        ? (ref
                .watch(contentTemplatesProvider(widget.templateId!))
                .valueOrNull ??
            const <ContentTemplate>[])
        : const <ContentTemplate>[];

    final titleText = widget.isReadOnly
        ? '预览文书类型 · ${_nameCtrl.text}'
        : (_isNew ? '新建文书类型' : '编辑文书类型');

    final dirty = _hasUnsavedChanges;
    _lastDirty = dirty;

    if (widget.isReadOnly) {
      return _buildReadOnlyPreview(context, cs, titleText, catalogNameById);
    }

    return UnsavedChangesGuard(
      hasUnsavedChanges: dirty,
      isBusy: _isSaving,
      content: '当前文书类型修改尚未保存，离开将会丢失修改。',
      onSave: () => _save(popOnSuccess: false),
      child: Scaffold(
        appBar: AppBar(
          title: Text(titleText),
          actions: [
            Padding(
              padding: EdgeInsets.only(right: _isNew ? 8 : 2),
              child: FilledButton.tonal(
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
                onPressed: _isSaving ? null : () => _save(),
                child: _isSaving
                    ? const SizedBox(
                        width: 15,
                        height: 15,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Text(
                        '保存',
                        style: TextStyle(fontWeight: FontWeight.w600),
                      ),
              ),
            ),
            if (!_isNew)
              IconButton(
                tooltip: '更多操作',
                icon: const Icon(Icons.more_vert),
                onPressed: _isSaving ? null : _openMoreActions,
              ),
          ],
        ),
        bottomNavigationBar: _selectMode
            ? _buildSelectModeBottomBar(cs)
            : (!isAiRestricted ? _buildBottomAiBar(cs) : null),
        body: !_loaded
            ? const Center(child: CircularProgressIndicator())
            : ListView(
                padding: const EdgeInsets.fromLTRB(14, 10, 14, 28),
                children: [
                  // 1. AI Field Assistant Hero Card
                  if (!isAiRestricted && _aiSession != null) ...[
                    AiAssistantHeroCard(
                      title: 'AI 字段助手',
                      defaultSubtitle: '拍表单、贴文本或对话提取字段',
                      isSending: _aiSession!.isSending,
                      statusText: _liveAiStatusText(),
                      turnCount: _aiSession!.userTurnCount,
                      onTap: () => _openAiChatSheet(),
                    ),
                    const SizedBox(height: 10),
                  ],

                  // 2. Unified Aligned Info & Subpages Card
                  Material(
                    color: cs.surfaceContainerLow,
                    clipBehavior: Clip.antiAlias,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                      side: BorderSide(
                        color: cs.outlineVariant.withValues(alpha: 0.45),
                      ),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (!_isNew) ...[
                          _buildAlignedRow(
                            cs,
                            icon: Icons.article_outlined,
                            iconColor: cs.primary,
                            label: '下属内容模板',
                            trailingText: '${linkedContentTemplates.length} 份',
                            trailingColor: cs.primary,
                            trailingBold: true,
                            onTap: () => _openLinkedContentTemplatesSheet(
                              linkedContentTemplates,
                            ),
                          ),
                          Divider(
                            height: 1,
                            indent: 42,
                            color: cs.outlineVariant.withValues(alpha: 0.35),
                          ),
                        ],
                        _buildAlignedRow(
                          cs,
                          icon: Icons.account_tree_outlined,
                          iconColor: cs.onSurfaceVariant,
                          label: '解析流程',
                          trailingText: _pipelineSummaryText(),
                          trailingColor: cs.onSurfaceVariant,
                          onTap: _openPipelineSubpage,
                        ),
                        Divider(
                          height: 1,
                          indent: 42,
                          color: cs.outlineVariant.withValues(alpha: 0.35),
                        ),
                        _buildAlignedRow(
                          cs,
                          icon: Icons.keyboard_outlined,
                          iconColor: cs.onSurfaceVariant,
                          label: '输入流程',
                          trailingText: '${_typingProfiles.length} 套方案',
                          trailingColor: cs.onSurfaceVariant,
                          onTap: _openTypingFlowSubpage,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),

                  // 3. Clean Document Name Card
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: cs.surfaceContainerLow,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: cs.outlineVariant.withValues(alpha: 0.45),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Text(
                              '文书名称',
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                            const Text(
                              ' *',
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.bold,
                                color: Colors.red,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        TextField(
                          controller: _nameCtrl,
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                          ),
                          decoration: InputDecoration(
                            hintText: '如：入院记录、门诊病历、出院小结…',
                            hintStyle: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.normal,
                              color:
                                  cs.onSurfaceVariant.withValues(alpha: 0.5),
                            ),
                            filled: true,
                            fillColor: cs.surface,
                            isDense: true,
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 10,
                            ),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(9),
                              borderSide: BorderSide(
                                color: cs.outlineVariant.withValues(alpha: 0.6),
                              ),
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(9),
                              borderSide: BorderSide(
                                color: cs.outlineVariant.withValues(alpha: 0.6),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),

                  // 4. Field List Header
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 2),
                    child: Row(
                      children: [
                        Text(
                          '字段列表 (${_slots.length})',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                        const Spacer(),
                        if (_slots.isNotEmpty)
                          TextButton(
                            style: TextButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 8),
                              minimumSize: Size.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            onPressed: () => setState(() {
                              _selectMode = !_selectMode;
                              _selectedSlots.clear();
                            }),
                            child: Text(
                              _selectMode ? '取消多选' : '多选复制',
                              style: const TextStyle(fontSize: 12),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 6),

                  // 5. Noise-Free Reorderable Field List + Inline Quick-Add Bar
                  Material(
                    color: cs.surfaceContainerLow,
                    clipBehavior: Clip.antiAlias,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                      side: BorderSide(
                        color: cs.outlineVariant.withValues(alpha: 0.45),
                      ),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (_slots.isEmpty)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(16, 22, 16, 18),
                            child: Text(
                              '暂无字段，可在下方直接输入添加，或点击上方 AI 字段助手批量提取',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 12.5,
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                          )
                        else
                          ReorderableListView.builder(
                            shrinkWrap: true,
                            physics: const NeverScrollableScrollPhysics(),
                            buildDefaultDragHandles: false,
                            itemCount: _slots.length,
                            onReorderItem: (oldIndex, newIndex) {
                              setState(() {
                                final item = _slots.removeAt(oldIndex);
                                _slots.insert(newIndex, item);
                                _reindexSlots();
                              });
                            },
                            itemBuilder: (_, index) => _buildSlotRow(
                              cs,
                              index,
                              catalogNameById,
                            ),
                          ),
                        // Inline Quick-Add Row
                        Container(
                          padding: const EdgeInsets.fromLTRB(10, 8, 8, 8),
                          decoration: BoxDecoration(
                            color: cs.surfaceContainerHighest
                                .withValues(alpha: 0.35),
                            border: Border(
                              top: BorderSide(
                                color:
                                    cs.outlineVariant.withValues(alpha: 0.4),
                              ),
                            ),
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: _quickAddCtrl,
                                  textInputAction: TextInputAction.done,
                                  onSubmitted: (_) => _quickAddSlot(),
                                  style: const TextStyle(fontSize: 13.5),
                                  decoration: InputDecoration(
                                    hintText: '输入字段名，一键添加文本字段…',
                                    hintStyle: TextStyle(
                                      fontSize: 13,
                                      color: cs.onSurfaceVariant
                                          .withValues(alpha: 0.6),
                                    ),
                                    filled: true,
                                    fillColor: cs.surface,
                                    isDense: true,
                                    contentPadding: const EdgeInsets.symmetric(
                                      horizontal: 11,
                                      vertical: 9,
                                    ),
                                    border: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(9),
                                      borderSide: BorderSide(
                                        color: cs.outlineVariant
                                            .withValues(alpha: 0.55),
                                      ),
                                    ),
                                    enabledBorder: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(9),
                                      borderSide: BorderSide(
                                        color: cs.outlineVariant
                                            .withValues(alpha: 0.55),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 6),
                              IconButton(
                                tooltip: '详细配置新字段',
                                icon: Icon(
                                  Icons.tune_rounded,
                                  size: 20,
                                  color: cs.onSurfaceVariant,
                                ),
                                visualDensity: VisualDensity.compact,
                                onPressed: _addSlotWithSheet,
                              ),
                              FilledButton(
                                style: FilledButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 10,
                                  ),
                                ),
                                onPressed: _quickAddSlot,
                                child: const Text(
                                  '添加',
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
      ),
    );
  }

  Widget _buildAlignedRow(
    ColorScheme cs, {
    required IconData icon,
    required Color iconColor,
    required String label,
    required String trailingText,
    required Color trailingColor,
    bool trailingBold = false,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
        child: Row(
          children: [
            Icon(icon, size: 18, color: iconColor),
            const SizedBox(width: 10),
            Text(
              label,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w500,
                color: cs.onSurface,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                trailingText,
                textAlign: TextAlign.end,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight:
                      trailingBold ? FontWeight.w600 : FontWeight.normal,
                  color: trailingColor,
                ),
              ),
            ),
            const SizedBox(width: 2),
            Icon(
              Icons.chevron_right_rounded,
              size: 18,
              color: cs.onSurfaceVariant.withValues(alpha: 0.7),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSlotRow(
    ColorScheme cs,
    int index,
    Map<String, String> catalogNameById,
  ) {
    final slot = _slots[index];
    final isSelected = _selectedSlots.contains(index);
    final tags = buildSlotDisplayTags(
      slot: slot,
      allSlots: _slots,
      catalogNameById: catalogNameById,
    );

    return Container(
      key: ValueKey(slot.key),
      decoration: BoxDecoration(
        color: isSelected
            ? cs.primaryContainer.withValues(alpha: 0.3)
            : Colors.transparent,
        border: index > 0
            ? Border(
                top: BorderSide(
                  color: cs.outlineVariant.withValues(alpha: 0.32),
                ),
              )
            : null,
      ),
      child: InkWell(
        onTap: () {
          if (_selectMode) {
            setState(() {
              if (!_selectedSlots.remove(index)) {
                _selectedSlots.add(index);
              }
            });
          } else {
            _editSlot(index);
          }
        },
        onLongPress: () {
          setState(() {
            _selectMode = true;
            _selectedSlots.add(index);
          });
        },
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 6, 10),
          child: Row(
            children: [
              if (_selectMode)
                SizedBox(
                  width: 28,
                  height: 24,
                  child: Checkbox(
                    value: isSelected,
                    visualDensity: VisualDensity.compact,
                    onChanged: (_) {
                      setState(() {
                        if (!_selectedSlots.remove(index)) {
                          _selectedSlots.add(index);
                        }
                      });
                    },
                  ),
                )
              else
                Container(
                  width: 24,
                  height: 24,
                  decoration: BoxDecoration(
                    color: cs.surfaceContainerHighest.withValues(alpha: 0.7),
                    shape: BoxShape.circle,
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    '${index + 1}',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ),
              const SizedBox(width: 10),
              Expanded(
                child: Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      slot.label,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    for (final t in tags) _buildMicroTag(cs, t),
                  ],
                ),
              ),
              ReorderableDragStartListener(
                index: index,
                child: Padding(
                  padding: const EdgeInsets.all(6),
                  child: Icon(
                    Icons.drag_handle_rounded,
                    size: 19,
                    color: cs.onSurfaceVariant.withValues(alpha: 0.55),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildMicroTag(ColorScheme cs, SlotDisplayTag tag) {
    final (bg, fg) = switch (tag.tone) {
      SlotTagTone.neutral => (
          cs.surfaceContainerHighest.withValues(alpha: 0.75),
          cs.onSurfaceVariant,
        ),
      SlotTagTone.accent => (
          cs.primaryContainer.withValues(alpha: 0.6),
          cs.primary,
        ),
      SlotTagTone.warning => (
          Colors.amber.withValues(alpha: 0.18),
          Colors.amber.shade900,
        ),
      SlotTagTone.danger => (
          Colors.red.withValues(alpha: 0.14),
          Colors.red.shade700,
        ),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(5),
      ),
      child: Text(
        tag.label,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w500,
          color: fg,
        ),
      ),
    );
  }

  Widget _buildSelectModeBottomBar(ColorScheme cs) {
    return SafeArea(
      top: false,
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 8, 14, 10),
        decoration: BoxDecoration(
          color: cs.surface,
          border: Border(
            top: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.45)),
          ),
        ),
        child: Row(
          children: [
            OutlinedButton.icon(
              icon: const Icon(Icons.close, size: 18),
              label: const Text('取消'),
              onPressed: () => setState(() {
                _selectMode = false;
                _selectedSlots.clear();
              }),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: FilledButton.icon(
                icon: const Icon(Icons.copy_outlined, size: 18),
                label: Text('复制选中 (${_selectedSlots.length})'),
                onPressed: _selectedSlots.isEmpty
                    ? null
                    : () {
                        setState(() {
                          final copies = <TemplateSlot>[];
                          final sortedIndices = _selectedSlots.toList()..sort();
                          for (final idx in sortedIndices) {
                            final src = _slots[idx];
                            copies.add(
                              src.copyWith(
                                key: _uniqueKey(src.key),
                                label: '${src.label} (副本)',
                                order: _slots.length + copies.length,
                              ),
                            );
                          }
                          _slots.addAll(copies);
                          _selectMode = false;
                          _selectedSlots.clear();
                        });
                      },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBottomAiBar(ColorScheme cs) {
    final session = _aiSession;
    final isSending = session?.isSending ?? false;

    return SafeArea(
      top: false,
      child: Container(
        padding: const EdgeInsets.fromLTRB(10, 7, 10, 8),
        decoration: BoxDecoration(
          color: cs.surface,
          border: Border(
            top: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.45)),
          ),
        ),
        child: Row(
          children: [
            IconButton(
              tooltip: '拍表单 / 贴文本提取字段',
              icon: Icon(
                Icons.add_circle_outline_rounded,
                color: cs.primary,
                size: 23,
              ),
              visualDensity: VisualDensity.compact,
              onPressed: () => _openAiChatSheet(autoOpenExternalMenu: true),
            ),
            const SizedBox(width: 4),
            Expanded(
              child: InkWell(
                borderRadius: BorderRadius.circular(20),
                onTap: () => _openAiChatSheet(),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 13,
                    vertical: 9,
                  ),
                  decoration: BoxDecoration(
                    color: cs.surfaceContainerHighest.withValues(alpha: 0.5),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Row(
                    children: [
                      if (isSending) ...[
                        SizedBox(
                          width: 13,
                          height: 13,
                          child: CircularProgressIndicator(
                            strokeWidth: 1.8,
                            color: cs.primary,
                          ),
                        ),
                        const SizedBox(width: 8),
                      ],
                      Expanded(
                        child: Text(
                          isSending
                              ? _liveAiStatusText()
                              : '拍表单、贴文本或对话提取字段…',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13,
                            color: isSending
                                ? cs.primary
                                : cs.onSurfaceVariant.withValues(alpha: 0.7),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(width: 6),
            IconButton.filledTonal(
              tooltip: '打开 AI 字段助手',
              icon: const Icon(Icons.auto_awesome, size: 18),
              visualDensity: VisualDensity.compact,
              onPressed: () => _openAiChatSheet(),
            ),
          ],
        ),
      ),
    );
  }

  /// Read-only preview shell used by Template Hub & Publish Wizard.
  Widget _buildReadOnlyPreview(
    BuildContext context,
    ColorScheme cs,
    String titleText,
    Map<String, String> catalogNameById,
  ) {
    final assigned = <String>{
      for (final n in (_pipeline ?? PipelineGraph()).nodes) ...n.slotKeys,
    };
    return Scaffold(
      appBar: AppBar(title: Text(titleText)),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 8, 14, 8),
            child: SegmentedButton<int>(
              segments: const [
                ButtonSegment(value: 0, label: Text('字段列表')),
                ButtonSegment(value: 1, label: Text('解析流程')),
                ButtonSegment(value: 2, label: Text('输入流程')),
              ],
              selected: {_previewTab},
              onSelectionChanged: (s) => setState(() => _previewTab = s.first),
            ),
          ),
          Expanded(
            child: switch (_previewTab) {
              1 => PipelineGrid(
                  readOnly: true,
                  graph: _pipeline ?? PipelineGraph(),
                  allSlots: _slots,
                  assignedSlots: assigned,
                  onChanged: () {},
                ),
              2 => TypingFlowTab(
                  readOnly: true,
                  initialProfileId: widget.initialProfileId,
                  slots: _slots,
                  profiles: _typingProfiles,
                  onChanged: (_) {},
                ),
              _ => ListView.builder(
                  padding: const EdgeInsets.fromLTRB(14, 4, 14, 24),
                  itemCount: _slots.length,
                  itemBuilder: (_, i) {
                    final s = _slots[i];
                    final tags = buildSlotDisplayTags(
                      slot: s,
                      allSlots: _slots,
                      catalogNameById: catalogNameById,
                    );
                    return Card(
                      elevation: 0,
                      margin: const EdgeInsets.only(bottom: 8),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                        side: BorderSide(
                          color: cs.outlineVariant.withValues(alpha: 0.45),
                        ),
                      ),
                      child: ExpansionTile(
                        title: Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              '${i + 1}. ${s.label}',
                              style: const TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            for (final t in tags) _buildMicroTag(cs, t),
                          ],
                        ),
                        children: [
                          ListTile(
                            title: SelectableText([
                              if (s.defaultValue != null)
                                '默认值：${s.defaultValue}',
                              if (s.options?.isNotEmpty == true)
                                '选项：${s.options!.join('、')}',
                              if (s.catalogType != null)
                                '词库：${catalogNameById[s.catalogType] ?? s.catalogType}',
                              if (s.preKeys.isNotEmpty)
                                '输入前：${s.preKeys.join(' ')}',
                              if (s.postKeys.isNotEmpty)
                                '输入后：${s.postKeys.join(' ')}',
                              if (s.condition != null)
                                '条件：依赖 ${s.condition!.field}',
                            ].where((e) => e.isNotEmpty).join('\n')),
                          ),
                        ],
                      ),
                    );
                  },
                ),
            },
          ),
        ],
      ),
    );
  }
}
