import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:peipal/presentation/widgets/common/app_toast.dart';

import '../../../data/services/content_template_extractor.dart';
import '../../../domain/models/catalog_definition.dart';
import '../../../domain/models/catalog_mention.dart';
import '../../../domain/models/content_template.dart';
import '../../../domain/models/template.dart';
import '../../../providers/providers.dart';
import '../../../providers/storefront_compliance_provider.dart';
import '../../widgets/common/catalog_mention_picker_overlay.dart';
import '../../widgets/common/inline_diff_box.dart';
import '../../widgets/common/mention_text_editing_controller.dart';
import '../../widgets/common/unsaved_changes_guard.dart';
import 'template_actions_sheet.dart';
import 'template_ai_composer_sheet.dart';
import 'template_dry_run_sheet.dart';

enum _SlotFilterMode { all, unfilled, changes }

class ContentTemplateEditorPage extends ConsumerStatefulWidget {
  final String structureTemplateId;
  final String? contentTemplateId;
  final String? initialMigrateFromId;
  final Template? previewStructure;
  final ContentTemplate? previewContentTemplate;
  final Template? initialMigrateStructure;
  final ContentTemplate? initialMigrateContent;
  final String? initialFeedbackMessageId;
  final String? initialFromRecordMessageId;

  const ContentTemplateEditorPage({
    super.key,
    required this.structureTemplateId,
    this.contentTemplateId,
    this.initialMigrateFromId,
    this.previewStructure,
    this.previewContentTemplate,
    this.initialMigrateStructure,
    this.initialMigrateContent,
    this.initialFeedbackMessageId,
    this.initialFromRecordMessageId,
  });

  bool get isReadOnly => previewContentTemplate != null;

  @override
  ConsumerState<ContentTemplateEditorPage> createState() =>
      _ContentTemplateEditorPageState();
}

class _FieldControllers {
  final List<TextEditingController> exampleCtrls;
  final MentionTextEditingController guidance;
  final VoidCallback onChanged;
  bool showGuidance;

  /// Snapshots before AI operation for inline diffing.
  List<String>? beforeExamples;
  String? beforeGuidance;

  _FieldControllers({
    required List<String> initialExamples,
    required this.guidance,
    required this.onChanged,
    this.showGuidance = false,
  }) : exampleCtrls = [
          for (final ex in initialExamples)
            TextEditingController(text: ex)..addListener(onChanged),
        ] {
    guidance.addListener(onChanged);
  }

  List<String> get currentExamples => exampleCtrls
      .map((c) => c.text.trim())
      .where((s) => s.isNotEmpty)
      .toList();

  List<String> get rawExamples => [for (final c in exampleCtrls) c.text];

  bool get isFilled =>
      currentExamples.isNotEmpty || guidance.text.trim().isNotEmpty;

  PendingListDiff? get examplesDiff => beforeExamples == null
      ? null
      : PendingListDiff(
          beforeItems: beforeExamples!,
          afterItems: currentExamples,
        );

  PendingTextDiff? get guidanceDiff => beforeGuidance == null
      ? null
      : PendingTextDiff(
          beforeText: beforeGuidance!,
          afterText: guidance.text,
        );

  DiffChangeKind get overallDiffKind {
    final ed = examplesDiff;
    final gd = guidanceDiff;
    final hasE = ed != null && ed.hasChange;
    final hasG = gd != null && gd.hasChange;
    if (!hasE && !hasG) return DiffChangeKind.none;

    final wasEmpty = (beforeExamples == null ||
            beforeExamples!.every((e) => e.trim().isEmpty)) &&
        (beforeGuidance?.trim().isEmpty ?? true);
    final nowEmpty = !isFilled;
    if (wasEmpty && !nowEmpty) return DiffChangeKind.added;
    if (!wasEmpty && nowEmpty) return DiffChangeKind.cleared;
    return DiffChangeKind.modified;
  }

  bool get hasPendingDiff => overallDiffKind != DiffChangeKind.none;

  void addExample([String initial = '']) {
    final ctrl = TextEditingController(text: initial)..addListener(onChanged);
    exampleCtrls.add(ctrl);
  }

  void removeExampleAt(int index) {
    if (index < 0 || index >= exampleCtrls.length) return;
    final ctrl = exampleCtrls.removeAt(index);
    ctrl.removeListener(onChanged);
    ctrl.dispose();
  }

  void replaceExamples(List<String> next) {
    for (final c in exampleCtrls) {
      c.removeListener(onChanged);
      c.dispose();
    }
    exampleCtrls.clear();
    for (final text in next) {
      exampleCtrls.add(TextEditingController(text: text)..addListener(onChanged));
    }
  }

  void acceptDiff() {
    beforeExamples = null;
    beforeGuidance = null;
  }

  void revertDiff() {
    if (beforeExamples != null) {
      replaceExamples(beforeExamples!);
    }
    if (beforeGuidance != null) {
      guidance.text = beforeGuidance!;
      showGuidance = guidance.text.trim().isNotEmpty;
    }
    beforeExamples = null;
    beforeGuidance = null;
  }

  void dispose() {
    for (final c in exampleCtrls) {
      c.removeListener(onChanged);
      c.dispose();
    }
    guidance.removeListener(onChanged);
    guidance.dispose();
  }
}

class _ContentTemplateEditorPageState
    extends ConsumerState<ContentTemplateEditorPage> {
  late final TextEditingController _nameCtrl;
  late final TextEditingController _globalGuidanceCtrl;
  String? _beforeGlobalGuidance;

  final Map<String, _FieldControllers> _fieldCtrls = {};
  List<TemplateChatTurn> _chatHistory = const [];
  Template? _structure;
  ContentTemplate? _existing;
  bool _isSaving = false;

  _SlotFilterMode _filterMode = _SlotFilterMode.all;
  String? _initialSnapshot;
  bool _lastDirty = false;

  bool get _isEditing => widget.contentTemplateId != null;

  String _computeSnapshot() {
    final sortedKeys = _fieldCtrls.keys.toList()..sort();
    final validKeys =
        _structure?.slots.map((s) => s.key).toSet() ?? const <String>{};
    final staleKeys = (_existing?.slots.keys
                .where((k) => !validKeys.contains(k))
                .toList() ??
            <String>[])
      ..sort();
    return jsonEncode({
      'name': _nameCtrl.text,
      'globalGuidance': _globalGuidanceCtrl.text,
      'fields': {
        for (final k in sortedKeys)
          k: [
            _fieldCtrls[k]!.guidance.text,
            _fieldCtrls[k]!.currentExamples,
          ],
      },
      'staleKeys': staleKeys,
    });
  }

  bool get _hasUnsavedChanges {
    if (widget.isReadOnly || _structure == null || _initialSnapshot == null) {
      return false;
    }
    return _computeSnapshot() != _initialSnapshot;
  }

  void _onMetaTextChanged() {
    final dirty = _hasUnsavedChanges;
    if (dirty != _lastDirty && mounted) {
      _lastDirty = dirty;
      setState(() {});
    }
  }

  @override
  void initState() {
    super.initState();
    _nameCtrl = TextEditingController()..addListener(_onMetaTextChanged);
    _globalGuidanceCtrl = TextEditingController()
      ..addListener(_onMetaTextChanged);
    Future.microtask(_load);
  }

  Future<void> _load() async {
    if (widget.isReadOnly) {
      final st = widget.previewStructure!;
      final ct = widget.previewContentTemplate!;
      _nameCtrl.text = ct.name;
      _globalGuidanceCtrl.text = ct.globalGuidance;
      _structure = st;
      _existing = ct;
      _initSlotControllers(st, ct);
      if (mounted) setState(() {});
      return;
    }

    final st = await ref
        .read(templateRepositoryProvider)
        .getById(widget.structureTemplateId);
    ContentTemplate? ct;
    if (_isEditing) {
      ct = await ref
          .read(contentTemplateRepositoryProvider)
          .getById(widget.contentTemplateId!);
      if (ct != null) {
        _nameCtrl.text = ct.name;
        _globalGuidanceCtrl.text = ct.globalGuidance;
      }
    }

    if (st != null && mounted) {
      setState(() {
        _structure = st;
        _existing = ct;
        _initSlotControllers(st, ct);
        _initialSnapshot = _computeSnapshot();
        _lastDirty = false;
      });

      if (!ref.read(isChinaAiRestrictedProvider)) {
        await _handleInitialAiTriggers(st);
      }
    } else if (mounted) {
      showAppToast(context, '未找到关联的文书类型');
      context.pop();
    }
  }

  Future<void> _handleInitialAiTriggers(Template st) async {
    // 1. Hub / ActionSheet template adaptation trigger
    if ((widget.initialMigrateContent != null ||
            widget.initialMigrateFromId != null) &&
        !_isEditing) {
      Template? srcSt = widget.initialMigrateStructure;
      ContentTemplate? srcCt = widget.initialMigrateContent;

      if (srcCt == null && widget.initialMigrateFromId != null) {
        srcCt = await ref
            .read(contentTemplateRepositoryProvider)
            .getById(widget.initialMigrateFromId!);
        if (srcCt != null) {
          srcSt = await ref
              .read(templateRepositoryProvider)
              .getById(srcCt.structureTemplateId);
        }
      }

      if (!mounted || srcCt == null) return;
      final effectiveSrcSt = srcSt ?? st;
      final isSame = effectiveSrcSt.id == st.id;
      final att = TemplateRefAttachment(
        id: 'init_tpl_${srcCt.id}',
        structure: effectiveSrcSt,
        content: srcCt,
        isExternal: widget.initialMigrateContent != null,
      );
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _openAiComposer(
          initialAttachments: [att],
          initialPrompt: isSame
              ? '参照「${srcCt!.name}」生成新内容模板'
              : '参照「${srcCt!.name}」改编适配到「${st.name}」',
        );
      });
      return;
    }

    // 2. Review page -> Update existing template using AI draft vs edited diff
    if (widget.initialFeedbackMessageId != null &&
        widget.initialFeedbackMessageId!.isNotEmpty) {
      final msg = await ref
          .read(messageRepositoryProvider)
          .getById(widget.initialFeedbackMessageId!);
      if (!mounted || msg == null) return;
      final patient =
          await ref.read(patientRepositoryProvider).getById(msg.patientId);
      if (!mounted) return;
      final title = msg.recordMeta?.starNote?.trim().isNotEmpty == true
          ? msg.recordMeta!.starNote!.trim()
          : (patient?.name ?? msg.recordMeta?.templateName ?? '已审阅文书');
      final att = ReviewFeedbackAttachment(
        id: 'fb_${msg.id}',
        record: msg,
        displayTitle: title,
        patientName: patient?.name,
      );
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _openAiComposer(
          initialAttachments: [att],
          initialPrompt: '根据这份改稿记录中的修改差异，优化对应字段的撰写要求，并按需补充或更新示范文本',
        );
      });
      return;
    }

    // 3. Review page -> Save reviewed record as a new content template
    if (widget.initialFromRecordMessageId != null &&
        widget.initialFromRecordMessageId!.isNotEmpty &&
        !_isEditing) {
      final msg = await ref
          .read(messageRepositoryProvider)
          .getById(widget.initialFromRecordMessageId!);
      if (!mounted || msg == null) return;
      final patient =
          await ref.read(patientRepositoryProvider).getById(msg.patientId);
      if (!mounted) return;
      final title = msg.recordMeta?.starNote?.trim().isNotEmpty == true
          ? msg.recordMeta!.starNote!.trim()
          : (patient?.name ?? msg.recordMeta?.templateName ?? '已生成文书');
      final att = StarredRecordAttachment(
        id: 'rec_${msg.id}',
        record: msg,
        displayTitle: title,
        patientName: patient?.name,
      );
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _openAiComposer(
          initialAttachments: [att],
          initialPrompt: '根据这篇文书拆解脱敏生成内容模板（保留地道示范文本并归纳撰写要求）',
        );
      });
    }
  }

  void _initSlotControllers(Template st, ContentTemplate? ct) {
    for (final slot in st.sortedSlots) {
      final slotData = ct?.slots[slot.key];
      final examples = (slotData?.examples ?? const <String>[])
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList();
      var guidance = slotData?.guidance ?? '';

      final refs = slotData?.catalogRefs ?? const <CatalogMentionRef>[];
      if (refs.isNotEmpty) {
        final fallbackType = slot.catalogType ?? 'diagnosis';
        for (final ref in refs) {
          final type = ref.catalogType.trim().isEmpty
              ? fallbackType
              : ref.catalogType;
          final token = '\uFFFC[CATALOG:$type:${ref.tag}]\uFFFC';
          if (!guidance.contains(token)) {
            guidance = guidance.isEmpty ? token : '$guidance $token';
          }
        }
      }

      _fieldCtrls[slot.key] = _FieldControllers(
        initialExamples: examples,
        guidance: MentionTextEditingController(
          text: guidance,
          catalogsGetter: _catalogMap,
        ),
        onChanged: _onFieldChanged,
        showGuidance: guidance.trim().isNotEmpty,
      );
    }
  }

  void _onFieldChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _nameCtrl.removeListener(_onMetaTextChanged);
    _globalGuidanceCtrl.removeListener(_onMetaTextChanged);
    _nameCtrl.dispose();
    _globalGuidanceCtrl.dispose();
    for (final c in _fieldCtrls.values) {
      c.dispose();
    }
    super.dispose();
  }

  PendingTextDiff? get _globalGuidanceDiff => _beforeGlobalGuidance == null
      ? null
      : PendingTextDiff(
          beforeText: _beforeGlobalGuidance!,
          afterText: _globalGuidanceCtrl.text,
        );

  int _countByKind(DiffChangeKind target) {
    var count = 0;
    final gd = _globalGuidanceDiff;
    if (gd != null && gd.kind == target) count++;
    for (final c in _fieldCtrls.values) {
      if (c.overallDiffKind == target) count++;
    }
    return count;
  }

  int get _addedDiffCount => _countByKind(DiffChangeKind.added);
  int get _modifiedDiffCount => _countByKind(DiffChangeKind.modified);
  int get _clearedDiffCount => _countByKind(DiffChangeKind.cleared);
  int get _totalDiffCount =>
      _addedDiffCount + _modifiedDiffCount + _clearedDiffCount;

  int get _filledFieldCount =>
      _fieldCtrls.values.where((c) => c.isFilled).length;

  bool get _hasAnyContent =>
      _globalGuidanceCtrl.text.trim().isNotEmpty ||
      _fieldCtrls.values.any((c) => c.isFilled);

  void _acceptAllDiffs() {
    setState(() {
      _beforeGlobalGuidance = null;
      for (final c in _fieldCtrls.values) {
        c.acceptDiff();
      }
      if (_filterMode == _SlotFilterMode.changes) {
        _filterMode = _SlotFilterMode.all;
      }
    });
    showAppToast(context, '已采纳全部变更');
  }

  void _revertAllDiffs() {
    setState(() {
      if (_beforeGlobalGuidance != null) {
        _globalGuidanceCtrl.text = _beforeGlobalGuidance!;
        _beforeGlobalGuidance = null;
      }
      for (final c in _fieldCtrls.values) {
        c.revertDiff();
      }
      if (_filterMode == _SlotFilterMode.changes) {
        _filterMode = _SlotFilterMode.all;
      }
    });
    showAppToast(context, '已撤回全部变更');
  }

  Map<String, TemplateSlotDraft> _collectCurrentDrafts() {
    final map = <String, TemplateSlotDraft>{};
    for (final entry in _fieldCtrls.entries) {
      final ex = entry.value.currentExamples;
      final g = entry.value.guidance.text.trim();
      if (ex.isNotEmpty || g.isNotEmpty) {
        map[entry.key] = TemplateSlotDraft(examples: ex, guidance: g);
      }
    }
    return map;
  }

  void _applyAiResult(TemplateAiResult result) {
    setState(() {
      if (result.suggestedName.trim().isNotEmpty &&
          _nameCtrl.text.trim().isEmpty) {
        _nameCtrl.text = result.suggestedName.trim();
      }

      if (result.clearGlobalGuidance) {
        final oldGlobal = _globalGuidanceCtrl.text;
        if (oldGlobal.trim().isNotEmpty) {
          _beforeGlobalGuidance ??= oldGlobal;
          _globalGuidanceCtrl.text = '';
        }
      } else if (result.globalGuidance != null) {
        final newGlobal = result.globalGuidance!.trim();
        final oldGlobal = _globalGuidanceCtrl.text;
        if (newGlobal.isNotEmpty && newGlobal != oldGlobal.trim()) {
          _beforeGlobalGuidance ??= oldGlobal;
          _globalGuidanceCtrl.text = newGlobal;
        }
      }

      for (final entry in result.fields.entries) {
        final ctrl = _fieldCtrls[entry.key];
        if (ctrl == null) continue;
        final patch = entry.value;

        final oldG = ctrl.guidance.text;
        final oldEx = List<String>.from(ctrl.currentExamples);

        if (patch.clearGuidance) {
          if (oldG.trim().isNotEmpty) {
            ctrl.beforeGuidance ??= oldG;
            ctrl.beforeExamples ??= oldEx;
            ctrl.guidance.text = '';
            ctrl.showGuidance = true;
          }
        } else if (patch.guidance != null) {
          final newG = patch.guidance!.trim();
          if (newG != oldG.trim()) {
            ctrl.beforeGuidance ??= oldG;
            ctrl.beforeExamples ??= oldEx;
            ctrl.guidance.text = newG;
            ctrl.showGuidance = true;
          }
        }

        if (patch.clearExamples) {
          if (oldEx.isNotEmpty) {
            ctrl.beforeGuidance ??= oldG;
            ctrl.beforeExamples ??= oldEx;
            ctrl.replaceExamples(const []);
          }
        } else if (patch.examples != null) {
          final newEx = patch.examples!
              .map((e) => e.trim())
              .where((e) => e.isNotEmpty)
              .toList();
          final same = newEx.length == oldEx.length &&
              List.generate(newEx.length, (i) => newEx[i] == oldEx[i])
                  .every((v) => v);
          if (!same) {
            ctrl.beforeGuidance ??= oldG;
            ctrl.beforeExamples ??= oldEx;
            ctrl.replaceExamples(newEx);
          }
        }
      }
    });
  }

  Future<void> _openAiComposer({
    List<TemplateAiAttachment> initialAttachments = const [],
    String? initialPrompt,
    String? focusSlotKey,
    bool autoOpenTextPicker = false,
    bool autoOpenTemplatePicker = false,
  }) async {
    if (ref.read(isChinaAiRestrictedProvider) || _structure == null) return;
    if (!ref.read(llmConfigProvider).isConfigured) {
      showAppToast(context, '请先在设置中配置 API 密钥');
      return;
    }

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => TemplateAiComposerSheet(
        targetStructure: _structure!,
        editingContentTemplateId: widget.contentTemplateId,
        getTemplateName: () => _nameCtrl.text,
        getGlobalGuidance: () => _globalGuidanceCtrl.text,
        getCurrentFields: _collectCurrentDrafts,
        getHasAnyContent: () => _hasAnyContent,
        history: _chatHistory,
        initialAttachments: initialAttachments,
        initialPrompt: initialPrompt,
        initialFocusSlotKey: focusSlotKey,
        autoOpenTextPicker: autoOpenTextPicker,
        autoOpenTemplatePicker: autoOpenTemplatePicker,
        onApplyResult: _applyAiResult,
        onHistoryChanged: (next) {
          if (mounted) {
            setState(() => _chatHistory = next);
          }
        },
      ),
    );
  }

  ContentTemplate _buildDraftContentTemplate() {
    return ContentTemplate(
      id: _existing?.id,
      structureTemplateId: widget.structureTemplateId,
      name: _nameCtrl.text.trim().isEmpty ? '未命名草稿' : _nameCtrl.text.trim(),
      globalGuidance: _globalGuidanceCtrl.text.trim(),
      fullExample: '',
      slots: _buildSlotContentMap(),
      createdAt: _existing?.createdAt,
    );
  }

  Future<void> _openDryRunSheet({int initialTab = 0}) async {
    if (_structure == null) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => TemplateDryRunSheet(
        structureTemplate: _structure!,
        draftContentTemplate: _buildDraftContentTemplate(),
        savedContentTemplateId: _isEditing ? widget.contentTemplateId : null,
        initialTab: initialTab,
      ),
    );
  }

  Map<String, SlotContent> _buildSlotContentMap() {
    final slots = <String, SlotContent>{};
    for (final entry in _fieldCtrls.entries) {
      final examples = entry.value.currentExamples;
      final g = entry.value.guidance.text.trim();
      final mentions = CatalogMentionHelper.parseMentions(g);
      final tags = mentions.map((m) => m.tag).toList();

      if (examples.isNotEmpty || g.isNotEmpty) {
        slots[entry.key] = SlotContent(
          examples: examples,
          guidance: g,
          catalogRefs: mentions,
          catalogTags: tags,
        );
      }
    }

    if (_existing != null && _structure != null) {
      final currentKeys = _structure!.slots.map((s) => s.key).toSet();
      for (final e in _existing!.slots.entries) {
        if (!currentKeys.contains(e.key) && !_fieldCtrls.containsKey(e.key)) {
          slots[e.key] = e.value;
        }
      }
    }
    return slots;
  }

  Future<bool> _save({bool popOnSuccess = true}) async {
    if (_isSaving || _structure == null) return false;
    final name = _nameCtrl.text.trim();
    if (name.isEmpty) {
      showAppToast(context, '请输入内容模板名称');
      return false;
    }

    setState(() => _isSaving = true);
    try {
      final slots = _buildSlotContentMap();
      final ct = ContentTemplate(
        id: _existing?.id,
        structureTemplateId: widget.structureTemplateId,
        name: name,
        globalGuidance: _globalGuidanceCtrl.text.trim(),
        fullExample: '',
        slots: slots,
        createdAt: _existing?.createdAt,
      );

      final repo = ref.read(contentTemplateRepositoryProvider);
      if (_isEditing) {
        await repo.update(ct);
      } else {
        await repo.insert(ct);
      }

      ref.invalidate(contentTemplatesProvider(widget.structureTemplateId));
      if (mounted) {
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

  Future<void> _saveAsCopy() async {
    if (_isSaving || _structure == null) return;
    final baseName = _nameCtrl.text.trim();
    final nameCtrl = TextEditingController(
      text: baseName.isEmpty ? '新模板副本' : '$baseName（副本）',
    );

    final newName = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('另存副本'),
        content: TextField(
          controller: nameCtrl,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: '新模板名称',
            border: OutlineInputBorder(),
            isDense: true,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              final v = nameCtrl.text.trim();
              if (v.isEmpty) return;
              Navigator.pop(ctx, v);
            },
            child: const Text('另存'),
          ),
        ],
      ),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) => nameCtrl.dispose());

    if (newName == null || newName.isEmpty || !mounted) return;

    setState(() => _isSaving = true);
    try {
      final ct = ContentTemplate(
        structureTemplateId: widget.structureTemplateId,
        name: newName,
        globalGuidance: _globalGuidanceCtrl.text.trim(),
        fullExample: '',
        slots: _buildSlotContentMap(),
      );

      await ref.read(contentTemplateRepositoryProvider).insert(ct);
      ref.invalidate(contentTemplatesProvider(widget.structureTemplateId));
      if (mounted) {
        showAppToast(context, '已另存为「$newName」');
        context.pop();
      }
    } finally {
      if (mounted) {
        setState(() => _isSaving = false);
      }
    }
  }

  void _pruneStaleSlots() {
    if (_existing == null || _structure == null) return;
    final validKeys = _structure!.slots.map((s) => s.key).toSet();
    final pruned = Map<String, SlotContent>.from(_existing!.slots)
      ..removeWhere((k, _) => !validKeys.contains(k));
    setState(() {
      _existing = _existing!.copyWith(slots: pruned);
    });
    showAppToast(context, '已清理失效字段，点击右上角保存生效');
  }

  Map<String, CatalogDefinition> _catalogMap() {
    final list =
        ref.read(catalogsProvider).valueOrNull ?? const <CatalogDefinition>[];
    return {for (final c in list) c.id: c};
  }

  @override
  Widget build(BuildContext context) {
    if (_structure == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    ref.watch(catalogsProvider);
    final isAiRestricted = ref.watch(isChinaAiRestrictedProvider);
    final linkedRecords = _isEditing
        ? ref
                .watch(recordsByContentTemplateProvider(
                    widget.contentTemplateId!))
                .valueOrNull ??
            const []
        : const [];

    final st = _structure!;
    final cs = Theme.of(context).colorScheme;
    final validKeys = st.slots.map((s) => s.key).toSet();
    final staleKeys =
        _existing?.slots.keys.where((k) => !validKeys.contains(k)).toList() ??
            const [];

    final titleText = widget.isReadOnly
        ? '预览内容模板 · ${_nameCtrl.text}'
        : (_isEditing ? '编辑内容模板' : '新建内容模板');

    final visibleSlots = st.sortedSlots.where((slot) {
      final ctrl = _fieldCtrls[slot.key];
      if (ctrl == null) return false;
      return switch (_filterMode) {
        _SlotFilterMode.all => true,
        _SlotFilterMode.unfilled => !ctrl.isFilled,
        _SlotFilterMode.changes => ctrl.hasPendingDiff,
      };
    }).toList();

    final globalDiff = _globalGuidanceDiff;
    final dirty = _hasUnsavedChanges;
    _lastDirty = dirty;

    return UnsavedChangesGuard(
      hasUnsavedChanges: dirty,
      isBusy: _isSaving,
      content: '当前内容模板修改尚未保存，离开将会丢失修改。',
      onSave: () => _save(popOnSuccess: false),
      child: Scaffold(
        appBar: AppBar(
          title: Text(titleText),
          actions: [
            if (!widget.isReadOnly)
              Padding(
                padding: EdgeInsets.only(right: _isEditing ? 2 : 8),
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
            if (!widget.isReadOnly &&
                _isEditing &&
                _structure != null &&
                _existing != null)
              IconButton(
                tooltip: '更多操作',
                icon: const Icon(Icons.more_vert),
                onPressed: _isSaving
                    ? null
                    : () => showContentTemplateActionsSheet(
                          context,
                          ref,
                          structureTemplate: _structure!,
                          contentTemplate: _existing!,
                          onDuplicate: _saveAsCopy,
                          onDeleted: () {
                            if (mounted && context.canPop()) context.pop();
                          },
                        ),
              ),
          ],
        ),
        bottomNavigationBar: (!widget.isReadOnly && !isAiRestricted)
            ? _buildBottomAiBar(cs)
            : null,
        body: ListView(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 28),
          children: [
            // Overview Card
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: cs.surfaceContainerLow,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: globalDiff != null && globalDiff.hasChange
                      ? Colors.amber.shade700.withValues(alpha: 0.6)
                      : cs.outlineVariant.withValues(alpha: 0.5),
                  width: globalDiff != null && globalDiff.hasChange ? 1.4 : 1,
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Top info bar: Structure badge + usage + dry-run + filled count
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      InkWell(
                        onTap: widget.isReadOnly
                            ? null
                            : () => context.push('/templates/${st.id}/edit'),
                        borderRadius: BorderRadius.circular(6),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: cs.primaryContainer.withValues(alpha: 0.5),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.schema_outlined,
                                  size: 14, color: cs.primary),
                              const SizedBox(width: 5),
                              Text(
                                st.name,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: cs.primary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: _filledFieldCount == st.slots.length &&
                                  st.slots.isNotEmpty
                              ? Colors.green.withValues(alpha: 0.12)
                              : cs.surfaceContainerHighest
                                  .withValues(alpha: 0.6),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Text(
                          '已填 $_filledFieldCount / ${st.slots.length}',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w500,
                            color: _filledFieldCount == st.slots.length &&
                                    st.slots.isNotEmpty
                                ? Colors.green.shade700
                                : cs.onSurfaceVariant,
                          ),
                        ),
                      ),
                      if (_isEditing && !widget.isReadOnly)
                        InkWell(
                          borderRadius: BorderRadius.circular(12),
                          onTap: () => _openDryRunSheet(initialTab: 1),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: cs.surface,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: cs.outlineVariant.withValues(alpha: 0.6),
                              ),
                            ),
                            child: Text(
                              '已生成 ${linkedRecords.length} 份 ›',
                              style: TextStyle(
                                fontSize: 11.5,
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ),
                      if (!widget.isReadOnly && !isAiRestricted)
                        InkWell(
                          borderRadius: BorderRadius.circular(12),
                          onTap: () => _openDryRunSheet(initialTab: 0),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: cs.primary.withValues(alpha: 0.1),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.play_arrow_rounded,
                                  size: 14,
                                  color: cs.primary,
                                ),
                                const SizedBox(width: 2),
                                Text(
                                  '试跑',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w600,
                                    color: cs.primary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),

                  // Template Name
                  Row(
                    children: [
                      Text(
                        '模板名称',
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
                  const SizedBox(height: 5),
                  TextField(
                    controller: _nameCtrl,
                    readOnly: widget.isReadOnly,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                    decoration: InputDecoration(
                      hintText: '例如：通用模板、冠心病、结肠息肉…',
                      hintStyle: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.normal,
                        color: cs.onSurfaceVariant.withValues(alpha: 0.5),
                      ),
                      filled: true,
                      fillColor: cs.surface,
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
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),

                  // Global Guidance
                  Row(
                    children: [
                      Icon(
                        Icons.tune_rounded,
                        size: 14,
                        color: cs.onSurfaceVariant,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        '全文撰写要求（可选）',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                      const Spacer(),
                      if (globalDiff != null && globalDiff.hasChange)
                        DiffActionBadge(
                          kind: globalDiff.kind,
                          onAccept: () => setState(() {
                            _beforeGlobalGuidance = null;
                          }),
                          onRevert: () => setState(() {
                            _globalGuidanceCtrl.text = _beforeGlobalGuidance!;
                            _beforeGlobalGuidance = null;
                          }),
                        ),
                    ],
                  ),
                  const SizedBox(height: 5),
                  if (globalDiff != null &&
                      (globalDiff.kind == DiffChangeKind.modified ||
                          globalDiff.kind == DiffChangeKind.cleared))
                    InlineBeforePreviewBox(
                      beforeText: globalDiff.beforeText,
                      label: '原全文要求',
                      onRestoreThis: () => setState(() {
                        _globalGuidanceCtrl.text = _beforeGlobalGuidance!;
                        _beforeGlobalGuidance = null;
                      }),
                    ),
                  TextField(
                    controller: _globalGuidanceCtrl,
                    readOnly: widget.isReadOnly,
                    maxLines: 3,
                    minLines: 1,
                    style: const TextStyle(fontSize: 13.5),
                    decoration: InputDecoration(
                      hintText: '整体口吻、格式规范、注意事项等…',
                      hintStyle: TextStyle(
                        fontSize: 13,
                        color: cs.onSurfaceVariant.withValues(alpha: 0.5),
                      ),
                      filled: true,
                      fillColor: cs.surface,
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
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),

            // Quick starter pills when template is empty
            if (!widget.isReadOnly && !isAiRestricted && !_hasAnyContent)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Row(
                  children: [
                    Expanded(
                      child: FilledButton.tonalIcon(
                        onPressed: () =>
                            _openAiComposer(autoOpenTextPicker: true),
                        icon: const Icon(Icons.document_scanner_outlined,
                            size: 16),
                        label: const Text('粘贴 / OCR',
                            style: TextStyle(fontSize: 12.5)),
                        style: FilledButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 10),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () =>
                            _openAiComposer(autoOpenTemplatePicker: true),
                        icon: const Icon(Icons.file_copy_outlined, size: 16),
                        label:
                            const Text('参照模板', style: TextStyle(fontSize: 12.5)),
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 10),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () => _openAiComposer(),
                        icon: const Icon(Icons.auto_awesome, size: 16),
                        label:
                            const Text('AI 对话', style: TextStyle(fontSize: 12.5)),
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 10),
                        ),
                      ),
                    ),
                  ],
                ),
              ),

            // Pending Diff Summary Banner
            if (_totalDiffCount > 0)
              DiffSummaryBanner(
                addedCount: _addedDiffCount,
                modifiedCount: _modifiedDiffCount,
                clearedCount: _clearedDiffCount,
                onAcceptAll: _acceptAllDiffs,
                onRevertAll: _revertAllDiffs,
                filterChangesOnly: _filterMode == _SlotFilterMode.changes,
                onToggleFilterChanges: (onlyChanges) {
                  setState(() {
                    _filterMode = onlyChanges
                        ? _SlotFilterMode.changes
                        : _SlotFilterMode.all;
                  });
                },
              ),

            // Stale fields alert
            if (staleKeys.isNotEmpty)
              Container(
                padding: const EdgeInsets.all(12),
                margin: const EdgeInsets.only(bottom: 14),
                decoration: BoxDecoration(
                  color: Colors.red.withValues(alpha: 0.08),
                  border: Border.all(color: Colors.red.withValues(alpha: 0.3)),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.warning_amber_rounded,
                        color: Colors.red, size: 20),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '文书类型已删除了 ${staleKeys.length} 个旧字段：${staleKeys.join(", ")}',
                        style:
                            const TextStyle(fontSize: 12, color: Colors.red),
                      ),
                    ),
                    TextButton(
                      onPressed: _pruneStaleSlots,
                      child: const Text(
                        '一键清理',
                        style: TextStyle(color: Colors.red, fontSize: 12.5),
                      ),
                    ),
                  ],
                ),
              ),

            // Field list header & filter chips
            Padding(
              padding: const EdgeInsets.only(left: 2, right: 2, bottom: 8),
              child: Row(
                children: [
                  Text(
                    '字段配置 (${visibleSlots.length}/${st.slots.length})',
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const Spacer(),
                  _buildFilterChip(
                    label: '全部',
                    selected: _filterMode == _SlotFilterMode.all,
                    onTap: () =>
                        setState(() => _filterMode = _SlotFilterMode.all),
                  ),
                  const SizedBox(width: 6),
                  _buildFilterChip(
                    label: '未填 (${st.slots.length - _filledFieldCount})',
                    selected: _filterMode == _SlotFilterMode.unfilled,
                    onTap: () => setState(() {
                      _filterMode = _filterMode == _SlotFilterMode.unfilled
                          ? _SlotFilterMode.all
                          : _SlotFilterMode.unfilled;
                    }),
                  ),
                  if (_totalDiffCount > 0) ...[
                    const SizedBox(width: 6),
                    _buildFilterChip(
                      label: '变更 ($_totalDiffCount)',
                      selected: _filterMode == _SlotFilterMode.changes,
                      highlightColor: cs.primary,
                      onTap: () => setState(() {
                        _filterMode = _filterMode == _SlotFilterMode.changes
                            ? _SlotFilterMode.all
                            : _SlotFilterMode.changes;
                      }),
                    ),
                  ],
                ],
              ),
            ),

            if (visibleSlots.isEmpty)
              Container(
                padding: const EdgeInsets.symmetric(vertical: 32),
                alignment: Alignment.center,
                child: Text(
                  _filterMode == _SlotFilterMode.unfilled
                      ? '所有字段均已填写内容'
                      : '当前筛选条件下没有字段',
                  style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant),
                ),
              )
            else
              for (final slot in visibleSlots)
                _buildFieldCard(slot, isAiRestricted: isAiRestricted),
          ],
        ),
      ),
    );
  }

  Widget _buildBottomAiBar(ColorScheme cs) {
    final turnCount = _chatHistory.where((t) => t.role == 'user').length;
    return SafeArea(
      top: false,
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 8, 14, 10),
        decoration: BoxDecoration(
          color: cs.surface,
          border: Border(
            top: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.5)),
          ),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => _openAiComposer(),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: cs.surfaceContainerLow,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: cs.primary.withValues(alpha: 0.25),
              ),
            ),
            child: Row(
              children: [
                Icon(Icons.auto_awesome, size: 17, color: cs.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    turnCount > 0
                        ? '继续与 AI 对话调整模板（已对话 $turnCount 轮）'
                        : 'AI 助手：输入要求或 @ 引用收藏文书 / 其他模板',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ),
                Icon(Icons.expand_less_rounded, size: 19, color: cs.primary),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildFilterChip({
    required String label,
    required bool selected,
    required VoidCallback onTap,
    Color? highlightColor,
  }) {
    final cs = Theme.of(context).colorScheme;
    final activeColor = highlightColor ?? cs.primary;
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3.5),
        decoration: BoxDecoration(
          color: selected
              ? activeColor.withValues(alpha: 0.14)
              : cs.surfaceContainerHighest.withValues(alpha: 0.45),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: selected
                ? activeColor.withValues(alpha: 0.45)
                : Colors.transparent,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
            color: selected ? activeColor : cs.onSurfaceVariant,
          ),
        ),
      ),
    );
  }

  Widget _buildFieldCard(
    TemplateSlot slot, {
    required bool isAiRestricted,
  }) {
    final ctrl = _fieldCtrls[slot.key];
    if (ctrl == null) return const SizedBox.shrink();

    final cs = Theme.of(context).colorScheme;
    final diffKind = ctrl.overallDiffKind;
    final exDiff = ctrl.examplesDiff;
    final gDiff = ctrl.guidanceDiff;

    final isGuidanceVisible = ctrl.showGuidance ||
        ctrl.guidance.text.trim().isNotEmpty ||
        (gDiff != null && gDiff.hasChange);
    final isExamplesVisible = ctrl.exampleCtrls.isNotEmpty ||
        (exDiff != null && exDiff.hasChange);

    final borderColor = switch (diffKind) {
      DiffChangeKind.added => Colors.teal.withValues(alpha: 0.55),
      DiffChangeKind.modified => Colors.amber.shade700.withValues(alpha: 0.65),
      DiffChangeKind.cleared => Colors.red.shade600.withValues(alpha: 0.6),
      DiffChangeKind.none => cs.outlineVariant.withValues(alpha: 0.45),
    };

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: cs.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: borderColor,
          width: diffKind == DiffChangeKind.none ? 1 : 1.4,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(13, 10, 13, 11),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Header row
            Row(
              children: [
                _fieldTypeChip(slot.type),
                const SizedBox(width: 7),
                Expanded(
                  child: Row(
                    children: [
                      Flexible(
                        child: Text(
                          slot.label,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      if (slot.required)
                        const Text(
                          ' *',
                          style: TextStyle(
                            color: Colors.red,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                    ],
                  ),
                ),
                if (diffKind != DiffChangeKind.none)
                  DiffActionBadge(
                    kind: diffKind,
                    onAccept: () => setState(ctrl.acceptDiff),
                    onRevert: () => setState(ctrl.revertDiff),
                  )
                else if (!widget.isReadOnly && !isAiRestricted)
                  IconButton(
                    icon: Icon(
                      Icons.auto_awesome_outlined,
                      size: 16,
                      color: cs.primary,
                    ),
                    tooltip: 'AI 调整此字段',
                    visualDensity: VisualDensity.compact,
                    constraints:
                        const BoxConstraints(minWidth: 28, minHeight: 28),
                    padding: EdgeInsets.zero,
                    onPressed: () => _openAiComposer(focusSlotKey: slot.key),
                  ),
              ],
            ),

            if (slot.options != null && slot.options!.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  '可选值：${slot.options!.join(" / ")}',
                  style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
                ),
              ),

            // Section 1: Guidance (equal citizen with Examples)
            if (isGuidanceVisible) ...[
              const SizedBox(height: 8),
              Row(
                children: [
                  Icon(
                    Icons.rule_rounded,
                    size: 13,
                    color: cs.primary.withValues(alpha: 0.85),
                  ),
                  const SizedBox(width: 4),
                  Text(
                    '撰写要求',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: cs.primary.withValues(alpha: 0.9),
                    ),
                  ),
                  const Spacer(),
                  if (!widget.isReadOnly)
                    InkWell(
                      borderRadius: BorderRadius.circular(4),
                      onTap: () {
                        setState(() {
                          ctrl.guidance.clear();
                          ctrl.showGuidance = false;
                        });
                      },
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 4,
                          vertical: 1,
                        ),
                        child: Text(
                          '移除',
                          style: TextStyle(
                            fontSize: 11,
                            color: cs.onSurfaceVariant.withValues(alpha: 0.7),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 4),
              if (gDiff != null &&
                  (gDiff.kind == DiffChangeKind.modified ||
                      gDiff.kind == DiffChangeKind.cleared))
                InlineBeforePreviewBox(
                  beforeText: gDiff.beforeText,
                  label: '原要求',
                  onRestoreThis: () => setState(() {
                    ctrl.guidance.text = ctrl.beforeGuidance!;
                    ctrl.beforeGuidance = null;
                  }),
                ),
              Builder(
                builder: (fieldContext) {
                  return TextField(
                    controller: ctrl.guidance,
                    readOnly: widget.isReadOnly,
                    maxLines: null,
                    minLines: 1,
                    style: const TextStyle(fontSize: 13, height: 1.4),
                    decoration: InputDecoration(
                      hintText: '写作规则与格式要求，输入 @ 可引用标准词条库…',
                      hintStyle: TextStyle(
                        fontSize: 12,
                        color: cs.onSurfaceVariant.withValues(alpha: 0.45),
                      ),
                      filled: true,
                      fillColor: cs.primaryContainer.withValues(alpha: 0.12),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(8),
                        borderSide: BorderSide(
                          color: cs.primary.withValues(alpha: 0.25),
                        ),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(8),
                        borderSide: BorderSide(
                          color: cs.primary.withValues(alpha: 0.22),
                        ),
                      ),
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 11,
                        vertical: 8,
                      ),
                    ),
                    onChanged: (text) {
                      final sel = ctrl.guidance.selection;
                      if (sel.start > 0 &&
                          text.isNotEmpty &&
                          text[sel.start - 1] == '@') {
                        final renderBox =
                            fieldContext.findRenderObject() as RenderBox?;
                        final offset = renderBox != null
                            ? renderBox.localToGlobal(
                                Offset(0, renderBox.size.height + 4),
                              )
                            : const Offset(40, 200);
                        CatalogMentionPickerOverlay.show(
                          context: context,
                          ref: ref,
                          position: offset,
                          onSelected: (mentions) {
                            ctrl.guidance.insertMentions(mentions);
                            setState(() {});
                          },
                        );
                      }
                    },
                  );
                },
              ),
            ],

            // Section 2: Examples (supports 1..N examples)
            if (isExamplesVisible) ...[
              const SizedBox(height: 9),
              Row(
                children: [
                  Text(
                    ctrl.exampleCtrls.length > 1
                        ? '示范文本 (${ctrl.exampleCtrls.length} 条)'
                        : '示范文本',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                  const Spacer(),
                  if (!widget.isReadOnly)
                    InkWell(
                      borderRadius: BorderRadius.circular(4),
                      onTap: () => setState(ctrl.addExample),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 4,
                          vertical: 1,
                        ),
                        child: Text(
                          '+ 添加范例',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: cs.primary,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 4),
              if (exDiff != null &&
                  (exDiff.kind == DiffChangeKind.modified ||
                      exDiff.kind == DiffChangeKind.cleared))
                InlineBeforePreviewBox(
                  beforeText: exDiff.beforePreviewText,
                  label: '原范文',
                  onRestoreThis: () => setState(() {
                    ctrl.replaceExamples(ctrl.beforeExamples!);
                    ctrl.beforeExamples = null;
                  }),
                ),
              for (var i = 0; i < ctrl.exampleCtrls.length; i++) ...[
                if (i > 0) const SizedBox(height: 6),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: TextField(
                        controller: ctrl.exampleCtrls[i],
                        readOnly: widget.isReadOnly,
                        maxLines: null,
                        minLines: 1,
                        style: const TextStyle(fontSize: 13.5, height: 1.4),
                        decoration: InputDecoration(
                          hintText: ctrl.exampleCtrls.length > 1
                              ? '范例 ${i + 1}…'
                              : '该字段的示范文本…',
                          hintStyle: TextStyle(
                            fontSize: 12.5,
                            color: cs.onSurfaceVariant.withValues(alpha: 0.45),
                          ),
                          filled: true,
                          fillColor: cs.surface,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8),
                            borderSide: BorderSide(
                              color: cs.outlineVariant.withValues(alpha: 0.5),
                            ),
                          ),
                          enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8),
                            borderSide: BorderSide(
                              color: cs.outlineVariant.withValues(alpha: 0.5),
                            ),
                          ),
                          isDense: true,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 11,
                            vertical: 9,
                          ),
                        ),
                      ),
                    ),
                    if (!widget.isReadOnly) ...[
                      const SizedBox(width: 4),
                      IconButton(
                        icon: Icon(
                          Icons.close_rounded,
                          size: 16,
                          color: cs.onSurfaceVariant.withValues(alpha: 0.7),
                        ),
                        tooltip: '移除此条范例',
                        visualDensity: VisualDensity.compact,
                        constraints:
                            const BoxConstraints(minWidth: 28, minHeight: 34),
                        padding: EdgeInsets.zero,
                        onPressed: () => setState(() => ctrl.removeExampleAt(i)),
                      ),
                    ],
                  ],
                ),
              ],
            ],

            // Compact one-tap chips for collapsed unfilled sections
            if (!widget.isReadOnly && (!isGuidanceVisible || !isExamplesVisible))
              Padding(
                padding: const EdgeInsets.only(top: 7),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    if (!isGuidanceVisible)
                      _miniAddChip(
                        cs,
                        label: '+ 撰写要求',
                        onTap: () => setState(() => ctrl.showGuidance = true),
                      ),
                    if (!isExamplesVisible)
                      _miniAddChip(
                        cs,
                        label: '+ 示范文本',
                        onTap: () => setState(ctrl.addExample),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _miniAddChip(
    ColorScheme cs, {
    required String label,
    required VoidCallback onTap,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(6),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
        decoration: BoxDecoration(
          color: cs.surfaceContainerHighest.withValues(alpha: 0.45),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w500,
            color: cs.primary,
          ),
        ),
      ),
    );
  }

  Widget _fieldTypeChip(SlotType type) {
    final label = {
      SlotType.text: '文本',
      SlotType.multiline: '多行',
      SlotType.dropdown: '下拉',
      SlotType.checkbox: '多选',
      SlotType.typedChoice: '键入',
      SlotType.date: '日期',
    }[type]!;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
      decoration: BoxDecoration(
        color: Colors.blue.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        label,
        style: const TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w600,
          color: Colors.blue,
        ),
      ),
    );
  }
}
