import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../data/services/task/task_center.dart';
import '../../../domain/models/catalog_mention.dart';
import '../../../domain/models/content_template.dart';
import '../../../domain/models/llm_reasoning_effort.dart';
import '../../../domain/models/message.dart';
import '../../../domain/models/template.dart';
import '../../../providers/llm_providers_provider.dart';
import '../../../providers/providers.dart';
import '../../../providers/quick_generation_presets_provider.dart';
import '../../../providers/storefront_compliance_provider.dart';
import '../../../providers/tutorial_provider.dart';
import '../../pages/hub/template_hub_page.dart';
import '../../pages/settings/quick_generation_settings_page.dart';
import '../../pages/templates/content_template_editor_page.dart';
import '../../pages/templates/template_editor_page.dart';
import '../common/app_toast.dart';
import '../common/history_record_picker_sheet.dart';
import 'quick_generation_bar.dart';

/// 一体化病历生成向导返回结果
class GenerationWizardResult {
  final Template template;
  final ContentTemplate? contentTemplate;
  final bool allMaterials;
  final Set<String> selectedSlotKeys;
  final String extraInstructions;
  final String? reasoningEffort;

  const GenerationWizardResult({
    required this.template,
    required this.contentTemplate,
    required this.allMaterials,
    required this.selectedSlotKeys,
    required this.extraInstructions,
    this.reasoningEffort,
  });
}

/// 三步病历生成向导弹窗：
/// 1. 类型与字段（顶部含「最近生成」直达第 3 步 + 单选就地展开字段勾选）
/// 2. 内容模板
/// 3. 生成要求（素材范围 + 补充要求 + 生成总览）
class RecordGenerationWizardSheet extends ConsumerStatefulWidget {
  final String patientId;
  final bool isDryRun;
  final QuickGenerationPreset? initialQuickPreset;

  const RecordGenerationWizardSheet({
    super.key,
    required this.patientId,
    this.isDryRun = false,
    this.initialQuickPreset,
  });

  @override
  ConsumerState<RecordGenerationWizardSheet> createState() =>
      _RecordGenerationWizardSheetState();
}

class _RecordGenerationWizardSheetState
    extends ConsumerState<RecordGenerationWizardSheet> {
  int _currentStep = 0; // 0: 类型与字段, 1: 内容模板, 2: 生成要求
  bool _isLoading = true;

  List<Template> _templates = [];
  final Map<String, List<ContentTemplate>> _contentTemplatesCache = {};
  int _pendingMediaCount = 0;
  bool _hasPastRecords = false;

  Template? _selectedTemplate;
  ContentTemplate? _selectedContentTemplate;
  bool _useNoContentTemplate = false;
  bool _allMaterials = true;
  Set<String> _selectedSlotKeys = {};
  String? _selectedReasoningEffort;
  String? _activeQuickPresetId;
  final TextEditingController _instructionsController = TextEditingController();
  final List<Message> _referencedStarredRecords = [];
  final Set<String> _newlyAddedTemplateIds = {};
  final Set<String> _newlyAddedContentTemplateIds = {};
  final Map<String, GlobalKey> _templateCardKeys = {};
  final Map<String, GlobalKey> _contentTemplateCardKeys = {};

  ({List<String> options, String defaultEffort}) _activeEffortCapabilities() {
    if (ref.read(isChinaAiRestrictedProvider)) {
      return (options: const <String>[], defaultEffort: '');
    }
    final llmState = ref.read(llmProvidersProvider);
    final active = llmState.activeProvider;
    final providerId = active?.id ?? '';
    final model = active?.selectedModel ?? ref.read(llmConfigProvider).model;
    final options = LlmReasoningEffort.options(providerId, model);
    if (options.isEmpty) {
      return (options: const <String>[], defaultEffort: '');
    }
    final fallback =
        active?.reasoningEffort ?? ref.read(llmConfigProvider).reasoningEffort;
    final resolvedDefault =
        options.contains(fallback) ? fallback : options.first;
    return (options: options, defaultEffort: resolvedDefault);
  }

  @override
  void initState() {
    super.initState();
    _loadInitialData();
  }

  @override
  void dispose() {
    _instructionsController.dispose();
    super.dispose();
  }

  Future<void> _loadInitialData() async {
    final templateRepo = ref.read(templateRepositoryProvider);
    final msgRepo = ref.read(messageRepositoryProvider);

    final tmpls = await templateRepo.getAll();
    final msgs = await msgRepo.getAllChronological(widget.patientId);
    if (!mounted) return;
    final llmState = ref.read(llmProvidersProvider);
    final effortCap = _activeEffortCapabilities();

    final activeTasks = ref.read(taskCenterProvider).activeTasks.where((t) {
      return t.patientId == widget.patientId &&
          (t.type == TaskType.asr ||
              t.type == TaskType.ocr ||
              t.type == TaskType.document);
    }).length;

    final placeholderCount = msgs.where((m) {
      final isPlaceholder = (m.type == MessageType.asrResult &&
              (m.transcribedText?.isEmpty ?? true)) ||
          (m.type == MessageType.ocrResult && (m.extractedText?.isEmpty ?? true));
      final isRecent = DateTime.now().difference(m.createdAt).inSeconds < 180;
      return isPlaceholder && isRecent;
    }).length;

    final pendingCount =
        activeTasks > placeholderCount ? activeTasks : placeholderCount;
    final hasPast = msgs.any((m) => m.type == MessageType.generatedRecord);

    _templates = tmpls;
    _pendingMediaCount = pendingCount;
    _hasPastRecords = hasPast;

    final quick = widget.initialQuickPreset;
    if (quick != null && tmpls.isNotEmpty) {
      final matchedTmpl =
          tmpls.where((t) => t.id == quick.templateId).firstOrNull;
      if (matchedTmpl != null) {
        await _ensureContentTemplatesLoaded(matchedTmpl.id);
        final resolved = quick.resolve(
          templates: tmpls,
          contentTemplatesByStructure: _contentTemplatesCache,
          hasPastRecords: hasPast,
          supportedReasoningEfforts: effortCap.options,
          defaultReasoningEffort: effortCap.defaultEffort,
        );
        if (resolved != null && mounted) {
          setState(() {
            _selectedTemplate = resolved.template;
            _selectedContentTemplate = resolved.contentTemplate;
            _useNoContentTemplate = resolved.contentTemplate == null;
            _allMaterials = resolved.allMaterials;
            _selectedSlotKeys = resolved.selectedSlotKeys;
            _selectedReasoningEffort = resolved.reasoningEffort ??
                (llmState.isLoading ? quick.reasoningEffort : null);
            _activeQuickPresetId = quick.id;
            _currentStep = 2;
            _isLoading = false;
          });
          return;
        }
      }
    }

    if (mounted) {
      setState(() {
        _allMaterials = true;
        _selectedReasoningEffort =
            effortCap.options.isEmpty ? null : effortCap.defaultEffort;
        _isLoading = false;
      });
    }
  }

  void _deselectTemplate() {
    setState(() {
      _selectedTemplate = null;
      _selectedSlotKeys = {};
      _selectedContentTemplate = null;
      _useNoContentTemplate = false;
      _activeQuickPresetId = null;
    });
  }

  Future<List<ContentTemplate>> _ensureContentTemplatesLoaded(
      String templateId) async {
    if (_contentTemplatesCache.containsKey(templateId)) {
      return _contentTemplatesCache[templateId] ?? const [];
    }
    final contentTmpls = await ref
        .read(contentTemplateRepositoryProvider)
        .getByStructure(templateId);
    _contentTemplatesCache[templateId] = contentTmpls;
    return contentTmpls;
  }

  Future<void> _onSelectTemplate(Template template) async {
    if (mounted) {
      setState(() {
        _selectedTemplate = template;
        _selectedSlotKeys = template.sortedSlots.map((s) => s.key).toSet();
        _activeQuickPresetId = null;
      });
    } else {
      _selectedTemplate = template;
      _selectedSlotKeys = template.sortedSlots.map((s) => s.key).toSet();
    }

    final cached = await _ensureContentTemplatesLoaded(template.id);
    if (!mounted || _selectedTemplate?.id != template.id) return;
    setState(() {
      if (cached.isNotEmpty) {
        _selectedContentTemplate = cached.first;
        _useNoContentTemplate = false;
      } else {
        _selectedContentTemplate = null;
        _useNoContentTemplate = true;
      }
    });
  }

  Future<void> _applyQuickPresetAndJump(QuickGenerationPreset preset) async {
    final targetTmpl =
        _templates.where((t) => t.id == preset.templateId).firstOrNull;
    if (targetTmpl == null) {
      showAppToast(context, '对应文书类型已不存在');
      return;
    }

    await _ensureContentTemplatesLoaded(targetTmpl.id);
    final effortCap = _activeEffortCapabilities();
    final resolved = preset.resolve(
      templates: _templates,
      contentTemplatesByStructure: _contentTemplatesCache,
      hasPastRecords: _hasPastRecords,
      supportedReasoningEfforts: effortCap.options,
      defaultReasoningEffort: effortCap.defaultEffort,
    );
    if (resolved == null || !mounted) return;

    setState(() {
      _selectedTemplate = resolved.template;
      _selectedContentTemplate = resolved.contentTemplate;
      _useNoContentTemplate = resolved.contentTemplate == null;
      _allMaterials = resolved.allMaterials;
      _selectedSlotKeys = resolved.selectedSlotKeys;
      _selectedReasoningEffort = resolved.reasoningEffort;
      _activeQuickPresetId = preset.id;
      _currentStep = 2;
    });
  }

  Future<void> _openQuickSettings() async {
    await Navigator.of(context, rootNavigator: true).push(
      MaterialPageRoute(builder: (_) => const QuickGenerationSettingsPage()),
    );
  }

  Future<String?> _showAddOrBrowseDialog({required String title}) {
    return showDialog<String>(
      context: context,
      builder: (ctx) {
        final cs = Theme.of(ctx).colorScheme;
        Widget buildOption({
          required IconData icon,
          required String label,
          required String value,
          required bool primary,
        }) {
          final bg = primary
              ? cs.primaryContainer.withValues(alpha: 0.55)
              : cs.surfaceContainerLow;
          final fg = primary ? cs.primary : cs.onSurface;
          final border = primary
              ? cs.primary.withValues(alpha: 0.35)
              : cs.outlineVariant.withValues(alpha: 0.55);
          return Expanded(
            child: Material(
              color: bg,
              clipBehavior: Clip.antiAlias,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
                side: BorderSide(color: border),
              ),
              child: InkWell(
                onTap: () => Navigator.pop(ctx, value),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 22,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(icon, size: 28, color: fg),
                      const SizedBox(height: 8),
                      Text(
                        label,
                        style: TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w500,
                          color: fg,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        }

        return Dialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 340),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          title,
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.close, size: 20),
                        visualDensity: VisualDensity.compact,
                        onPressed: () => Navigator.pop(ctx),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      buildOption(
                        icon: Icons.add_rounded,
                        label: '新建',
                        value: 'create',
                        primary: true,
                      ),
                      const SizedBox(width: 12),
                      buildOption(
                        icon: Icons.cloud_outlined,
                        label: '浏览广场',
                        value: 'hub',
                        primary: false,
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  void _scrollToKey(GlobalKey? key) {
    if (key == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = key.currentContext;
      if (ctx != null && ctx.mounted) {
        Scrollable.ensureVisible(
          ctx,
          duration: const Duration(milliseconds: 260),
          curve: Curves.easeOutCubic,
          alignment: 0.25,
        );
      }
    });
  }

  Future<void> _onTapAddStructure() async {
    final choice = await _showAddOrBrowseDialog(title: '新建 / 导入文书类型');
    if (choice == null || !mounted) return;

    final beforeIds = _templates.map((t) => t.id).toSet();
    final nav = Navigator.of(context, rootNavigator: true);
    final result = await nav.push<Object?>(
      MaterialPageRoute(
        builder: (_) => choice == 'create'
            ? const TemplateEditorPage()
            : const TemplateHubPage(
                initialKind: 'structure',
                lockKind: true,
                popOnImport: true,
              ),
      ),
    );
    if (!mounted) return;

    final fresh = await ref.read(templateRepositoryProvider).getAll();
    if (!mounted) return;

    final added = fresh.where((t) => !beforeIds.contains(t.id)).toList();
    setState(() {
      _templates = fresh;
      for (final t in added) {
        _newlyAddedTemplateIds.add(t.id);
        _contentTemplatesCache.remove(t.id);
      }
    });

    Template? newest;
    if (result is String) {
      newest = fresh.where((t) => t.id == result).firstOrNull;
    }
    if (newest == null && added.isNotEmpty) {
      added.sort((a, b) => b.createdAt.compareTo(a.createdAt));
      newest = added.first;
    }

    if (newest != null) {
      await _onSelectTemplate(newest);
      if (mounted) {
        _scrollToKey(_templateCardKeys[newest.id]);
      }
    }
  }

  Future<void> _onTapAddContentTemplate() async {
    final target = _selectedTemplate;
    if (target == null) return;

    final choice = await _showAddOrBrowseDialog(title: '新建 / 导入内容模板');
    if (choice == null || !mounted) return;

    final beforeTmplIds = _templates.map((t) => t.id).toSet();
    final beforeCtIds =
        (_contentTemplatesCache[target.id] ?? const <ContentTemplate>[])
            .map((c) => c.id)
            .toSet();
    final nav = Navigator.of(context, rootNavigator: true);
    final result = await nav.push<Object?>(
      MaterialPageRoute(
        builder: (_) => choice == 'create'
            ? ContentTemplateEditorPage(structureTemplateId: target.id)
            : TemplateHubPage(
                initialKind: 'content',
                targetTemplate: target,
                lockKind: true,
                popOnImport: true,
              ),
      ),
    );
    if (!mounted) return;

    final freshTemplates = await ref.read(templateRepositoryProvider).getAll();
    final freshCts = await ref
        .read(contentTemplateRepositoryProvider)
        .getByStructure(target.id);
    if (!mounted) return;

    final addedCts =
        freshCts.where((c) => !beforeCtIds.contains(c.id)).toList();
    final addedTemplates =
        freshTemplates.where((t) => !beforeTmplIds.contains(t.id)).toList();

    ContentTemplate? newestCt;
    if (result is String) {
      newestCt = freshCts.where((c) => c.id == result).firstOrNull;
    }
    if (newestCt == null && addedCts.isNotEmpty) {
      addedCts.sort((a, b) => b.createdAt.compareTo(a.createdAt));
      newestCt = addedCts.first;
    }

    setState(() {
      _templates = freshTemplates;
      _contentTemplatesCache[target.id] = freshCts;
      for (final c in addedCts) {
        _newlyAddedContentTemplateIds.add(c.id);
      }
      for (final t in addedTemplates) {
        _newlyAddedTemplateIds.add(t.id);
        _contentTemplatesCache.remove(t.id);
      }
      if (newestCt != null) {
        _selectedContentTemplate = newestCt;
        _useNoContentTemplate = false;
        _activeQuickPresetId = null;
      }
    });

    if (newestCt != null) {
      _scrollToKey(_contentTemplateCardKeys[newestCt.id]);
    }
  }

  Widget _buildNewCornerBadge(ColorScheme scheme) {
    return Positioned(
      top: 0,
      left: 0,
      child: IgnorePointer(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
          decoration: BoxDecoration(
            color: scheme.primary,
            borderRadius: const BorderRadius.only(
              bottomRight: Radius.circular(8),
            ),
          ),
          child: Text(
            '新增',
            style: TextStyle(
              fontSize: 9.5,
              fontWeight: FontWeight.w600,
              color: scheme.onPrimary,
              height: 1.2,
            ),
          ),
        ),
      ),
    );
  }

  void _nextStep() {
    if (_currentStep == 0) {
      if (_selectedTemplate == null) {
        showAppToast(context, '请先选择一个文书类型');
        return;
      }
      if (_selectedSlotKeys.isEmpty) {
        showAppToast(context, '请至少勾选一个生成字段');
        return;
      }
    }
    if (_currentStep < 2) {
      setState(() => _currentStep++);
    } else {
      _finishWizard();
    }
  }

  void _prevStep() {
    if (_currentStep > 0) {
      setState(() => _currentStep--);
    } else {
      Navigator.pop(context);
    }
  }

  void _finishWizard() {
    if (_selectedTemplate == null) return;
    if (_selectedSlotKeys.isEmpty) {
      showAppToast(context, '请至少勾选一个生成字段');
      return;
    }

    final effortCap = _activeEffortCapabilities();
    final finalEffort = effortCap.options.isEmpty
        ? null
        : (effortCap.options.contains(_selectedReasoningEffort)
            ? _selectedReasoningEffort
            : effortCap.defaultEffort);

    final typedExtra = _instructionsController.text.trim();
    final combinedExtra = _buildCombinedExtraInstructions(typedExtra);

    Navigator.pop(
      context,
      GenerationWizardResult(
        template: _selectedTemplate!,
        contentTemplate: _selectedContentTemplate,
        allMaterials: _allMaterials,
        selectedSlotKeys: _selectedSlotKeys,
        extraInstructions: combinedExtra,
        reasoningEffort: finalEffort,
      ),
    );
  }

  String _buildCombinedExtraInstructions(String typedExtra) {
    if (_referencedStarredRecords.isEmpty) return typedExtra;
    final buf = StringBuffer();
    if (typedExtra.isNotEmpty) {
      buf.writeln(typedExtra);
      buf.writeln();
    }
    buf.writeln('【参考历史文书（仅参考句式习惯、行文风格与详略结构，具体事实严格以当前会话素材为准）】：');
    for (var i = 0; i < _referencedStarredRecords.length; i++) {
      final m = _referencedStarredRecords[i];
      final meta = m.recordMeta;
      final title = (meta?.starNote?.trim().isNotEmpty == true)
          ? meta!.starNote!.trim()
          : (meta?.templateName ?? '参考文书 ${i + 1}');
      buf.writeln('--- 参考文书 ${i + 1}：$title ---');
      final labels = <String, String>{
        for (final s in meta?.slotSnapshots ?? const [])
          if (s['key'] != null)
            s['key'].toString():
                (s['label']?.toString().isNotEmpty == true
                    ? s['label'].toString()
                    : s['key'].toString()),
      };
      try {
        final decoded = jsonDecode(m.recordJson ?? '{}');
        if (decoded is Map) {
          for (final e in decoded.entries) {
            final v = e.value?.toString().trim() ?? '';
            if (v.isEmpty) continue;
            final label = labels[e.key.toString()] ?? e.key.toString();
            buf.writeln('$label：$v');
          }
        }
      } catch (_) {}
    }
    return buf.toString().trim();
  }

  Future<void> _pickStarredRecords(List<Message> records) async {
    final patients = await ref.read(patientRepositoryProvider).getAll();
    if (!mounted) return;
    final patientNameById = {for (final p in patients) p.id: p.name};
    final selectedIds = {for (final m in _referencedStarredRecords) m.id};
    final picked = await showHistoryRecordPickerSheet(
      context: context,
      records: records,
      initialSelectedIds: selectedIds,
      patientNameById: patientNameById,
      title: '引用历史文书',
    );
    if (picked == null || !mounted) return;
    final byId = {for (final m in records) m.id: m};
    setState(() {
      _referencedStarredRecords
        ..clear()
        ..addAll(picked.map((id) => byId[id]).whereType<Message>());
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 24),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      clipBehavior: Clip.antiAlias,
      backgroundColor: theme.colorScheme.surface,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 620,
          maxHeight: MediaQuery.of(context).size.height * 0.84,
        ),
        child: Column(
          children: [
            _buildStepIndicator(theme),
            const Divider(height: 1),
            Expanded(
              child: Column(
                children: [
                  _buildTutorialHint(theme),
                  Expanded(
                    child: _isLoading
                        ? const Center(child: CircularProgressIndicator())
                        : _buildStepContent(theme),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            _buildBottomBar(theme),
          ],
        ),
      ),
    );
  }

  /// 三站式地铁线路图（支持点击站点在已选文书时跳转）
  Widget _buildStepIndicator(ThemeData theme) {
    const steps = ['类型与字段', '内容模板', '生成要求'];

    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
      color: theme.colorScheme.surface,
      child: Column(
        children: [
          Stack(
            alignment: Alignment.center,
            children: [
              Align(
                alignment: Alignment.center,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '第 ${_currentStep + 1} / 3 步',
                      style: TextStyle(
                        fontSize: 21,
                        fontWeight: FontWeight.w700,
                        color: theme.colorScheme.primary,
                        letterSpacing: 0.5,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      steps[_currentStep],
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              Align(
                alignment: Alignment.topRight,
                child: IconButton(
                  icon: const Icon(Icons.close, size: 20),
                  visualDensity: VisualDensity.compact,
                  tooltip: '关闭',
                  onPressed: () => Navigator.pop(context),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Stack(
            children: [
              Positioned(
                top: 12,
                left: 0,
                right: 0,
                child: Row(
                  children: [
                    const Spacer(flex: 1),
                    for (var lineIndex = 0; lineIndex < 2; lineIndex++)
                      Expanded(
                        flex: 2,
                        child: Container(
                          height: 3.5,
                          decoration: BoxDecoration(
                            color: lineIndex < _currentStep
                                ? Colors.teal
                                : Colors.grey.withValues(alpha: 0.25),
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ),
                    const Spacer(flex: 1),
                  ],
                ),
              ),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: List.generate(3, (stepIndex) {
                  final isDone = stepIndex < _currentStep;
                  final isCurrent = stepIndex == _currentStep;

                  Widget stationNode;
                  if (isDone) {
                    stationNode = Container(
                      width: 26,
                      height: 26,
                      decoration: const BoxDecoration(
                        color: Colors.teal,
                        shape: BoxShape.circle,
                      ),
                      child:
                          const Icon(Icons.check, size: 15, color: Colors.white),
                    );
                  } else if (isCurrent) {
                    stationNode = Container(
                      width: 28,
                      height: 28,
                      decoration: BoxDecoration(
                        color: theme.colorScheme.primary,
                        shape: BoxShape.circle,
                        boxShadow: [
                          BoxShadow(
                            color:
                                theme.colorScheme.primary.withValues(alpha: 0.3),
                            blurRadius: 6,
                            spreadRadius: 1.5,
                          ),
                        ],
                      ),
                      child: Center(
                        child: Text(
                          '${stepIndex + 1}',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 13,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    );
                  } else {
                    stationNode = Container(
                      width: 24,
                      height: 24,
                      decoration: BoxDecoration(
                        color: theme.colorScheme.surface,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: Colors.grey.withValues(alpha: 0.4),
                          width: 2,
                        ),
                      ),
                      child: Center(
                        child: Text(
                          '${stepIndex + 1}',
                          style: TextStyle(
                            color: Colors.grey.shade500,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    );
                  }

                  return Expanded(
                    child: InkWell(
                      borderRadius: BorderRadius.circular(10),
                      onTap: () {
                        if (_selectedTemplate == null) return;
                        if (stepIndex > 0 && _selectedSlotKeys.isEmpty) {
                          showAppToast(context, '请至少勾选一个生成字段');
                          return;
                        }
                        setState(() => _currentStep = stepIndex);
                      },
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            SizedBox(
                              height: 28,
                              child: Center(
                                child: Container(
                                  color: theme.colorScheme.surface,
                                  padding:
                                      const EdgeInsets.symmetric(horizontal: 3),
                                  child: stationNode,
                                ),
                              ),
                            ),
                            const SizedBox(height: 5),
                            FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                steps[stepIndex],
                                textAlign: TextAlign.center,
                                maxLines: 1,
                                softWrap: false,
                                style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: isCurrent
                                      ? FontWeight.bold
                                      : FontWeight.normal,
                                  color: isCurrent
                                      ? theme.colorScheme.primary
                                      : (isDone
                                          ? Colors.teal
                                          : Colors.grey.shade500),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                }),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildTutorialHint(ThemeData theme) {
    final state = ref.watch(tutorialProvider);
    if (!state.isActive ||
        state.activeTutorial != TutorialType.basicFlow ||
        state.currentStep != 4) {
      return const SizedBox.shrink();
    }
    const hints = [
      '① 类型与字段：选择文书类型并勾选要生成的字段。',
      '② 内容模板：可选已配置的写作范例，没有也可以直接下一步。',
      '③ 生成要求：选择素材范围、填写额外要求并核对总览。',
    ];
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(14, 10, 14, 2),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      decoration: BoxDecoration(
        color: theme.colorScheme.primaryContainer.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(
        hints[_currentStep],
        style: TextStyle(
          fontSize: 12.5,
          height: 1.4,
          color: theme.colorScheme.onPrimaryContainer,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  Widget _buildStepContent(ThemeData theme) {
    switch (_currentStep) {
      case 0:
        return _buildStep1TemplateAndFields(theme);
      case 1:
        return _buildStep2ContentTemplate(theme);
      case 2:
        return _buildStep3RequirementsAndOverview(theme);
      default:
        return const SizedBox.shrink();
    }
  }

  /// 第 1 步：最近生成快捷条 + 单选文书类型并就地展开字段勾选
  Widget _buildStep1TemplateAndFields(ThemeData theme) {
    final scheme = theme.colorScheme;
    if (_templates.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.assignment_late_outlined,
                size: 48, color: Colors.grey),
            const SizedBox(height: 12),
            const Text('暂无文书类型，请先在菜单中创建'),
            const SizedBox(height: 12),
            OutlinedButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('返回'),
            ),
          ],
        ),
      );
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
      children: [
        QuickGenerationBar(
          onSelectPreset: _applyQuickPresetAndJump,
          onOpenSettings: _openQuickSettings,
          selectedPresetId: _activeQuickPresetId,
          showWhenEmpty: true,
          twoRowLayout: true,
          padding: const EdgeInsets.only(bottom: 10),
        ),
        const Divider(height: 1),
        const SizedBox(height: 10),
        for (final t in _templates) _buildTemplateRadioCard(t, scheme),
        _buildAddEntryCard(
          scheme: scheme,
          label: '新建 / 导入文书类型',
          onTap: _onTapAddStructure,
        ),
      ],
    );
  }

  Widget _buildAddEntryCard({
    required ColorScheme scheme,
    required String label,
    required VoidCallback onTap,
    EdgeInsetsGeometry margin = const EdgeInsets.only(bottom: 10),
  }) {
    return Card(
      elevation: 0,
      margin: margin,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(
          color: scheme.primary.withValues(alpha: 0.32),
        ),
      ),
      color: scheme.primaryContainer.withValues(alpha: 0.14),
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
          child: Row(
            children: [
              Icon(
                Icons.add_circle_outline_rounded,
                size: 20,
                color: scheme.primary,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w500,
                    color: scheme.primary,
                  ),
                ),
              ),
              Icon(
                Icons.chevron_right_rounded,
                size: 20,
                color: scheme.primary.withValues(alpha: 0.75),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTemplateRadioCard(Template t, ColorScheme scheme) {
    final isSelected = _selectedTemplate?.id == t.id;
    final isNew = _newlyAddedTemplateIds.contains(t.id);
    final slots = t.sortedSlots;
    final allKeys = slots.map((s) => s.key).toSet();
    final cardKey = _templateCardKeys.putIfAbsent(t.id, () => GlobalKey());

    return Card(
      key: cardKey,
      elevation: 0,
      margin: const EdgeInsets.only(bottom: 10),
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(
          color: isSelected
              ? scheme.primary
              : scheme.outlineVariant.withValues(alpha: 0.45),
          width: isSelected ? 1.6 : 1,
        ),
      ),
      child: Stack(
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              InkWell(
                onTap: () {
                  if (isSelected) {
                    _deselectTemplate();
                  } else {
                    _onSelectTemplate(t);
                  }
                },
                child: Container(
                  color: isSelected
                      ? scheme.primaryContainer.withValues(alpha: 0.28)
                      : scheme.surface,
                  padding: EdgeInsets.fromLTRB(
                    14,
                    isNew ? 16 : 11,
                    14,
                    11,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.description_outlined,
                        size: 20,
                        color:
                            isSelected ? scheme.primary : scheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              t.name,
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: isSelected
                                    ? FontWeight.w600
                                    : FontWeight.w500,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              isSelected
                                  ? '${slots.length} 个字段（已选 ${_selectedSlotKeys.length}/${slots.length}）'
                                  : '${slots.length} 个字段',
                              style: TextStyle(
                                fontSize: 12,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Icon(
                        isSelected
                            ? Icons.check_circle_rounded
                            : Icons.radio_button_unchecked,
                        color: isSelected ? scheme.primary : scheme.outline,
                      ),
                    ],
                  ),
                ),
              ),
              if (isSelected) ...[
                const Divider(height: 1),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text(
                            '生成字段',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                          const Spacer(),
                          TextButton(
                            style: TextButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 2),
                              minimumSize: Size.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            onPressed: () =>
                                setState(() => _selectedSlotKeys = allKeys),
                            child:
                                const Text('全选', style: TextStyle(fontSize: 12)),
                          ),
                          const SizedBox(width: 4),
                          TextButton(
                            style: TextButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 2),
                              minimumSize: Size.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            onPressed: () =>
                                setState(() => _selectedSlotKeys = <String>{}),
                            child: const Text('全不选',
                                style: TextStyle(fontSize: 12)),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final s in slots)
                            FilterChip(
                              label: Text(
                                s.label.isNotEmpty ? s.label : s.key,
                                style: const TextStyle(fontSize: 12.5),
                              ),
                              selected: _selectedSlotKeys.contains(s.key),
                              visualDensity: VisualDensity.compact,
                              onSelected: (checked) {
                                setState(() {
                                  final next =
                                      Set<String>.from(_selectedSlotKeys);
                                  if (checked) {
                                    next.add(s.key);
                                  } else {
                                    next.remove(s.key);
                                  }
                                  _selectedSlotKeys = next;
                                  _activeQuickPresetId = null;
                                });
                              },
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
          if (isNew) _buildNewCornerBadge(scheme),
        ],
      ),
    );
  }

  /// 第 2 步：选内容模板
  Widget _buildStep2ContentTemplate(ThemeData theme) {
    if (_selectedTemplate == null) return const SizedBox.shrink();

    final tmplId = _selectedTemplate!.id;
    final contentTmpls = _contentTemplatesCache[tmplId] ?? [];

    return ListView(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      children: [
        Card(
          elevation: 0,
          margin: const EdgeInsets.only(bottom: 10),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(
              color: _useNoContentTemplate
                  ? theme.colorScheme.primary
                  : Colors.grey.withValues(alpha: 0.25),
              width: _useNoContentTemplate ? 1.6 : 1,
            ),
          ),
          color: _useNoContentTemplate
              ? theme.colorScheme.primaryContainer.withValues(alpha: 0.25)
              : theme.colorScheme.surface,
          child: ListTile(
            dense: true,
            leading: Icon(
              Icons.not_interested_outlined,
              size: 18,
              color: _useNoContentTemplate
                  ? theme.colorScheme.primary
                  : Colors.grey.shade500,
            ),
            title: Text(
              '不使用内容模板',
              style: TextStyle(
                fontSize: 13.5,
                fontWeight:
                    _useNoContentTemplate ? FontWeight.w600 : FontWeight.w500,
              ),
            ),
            trailing: _useNoContentTemplate
                ? Icon(Icons.check_circle_rounded,
                    color: theme.colorScheme.primary)
                : const Icon(Icons.radio_button_unchecked, color: Colors.grey),
            onTap: () {
              setState(() {
                _useNoContentTemplate = true;
                _selectedContentTemplate = null;
                _activeQuickPresetId = null;
              });
            },
          ),
        ),
        if (contentTmpls.isEmpty)
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: Colors.blueGrey.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Colors.blueGrey.withValues(alpha: 0.18)),
            ),
            child: Text(
              '「${_selectedTemplate!.name}」暂无内容模板，可直接下一步。',
              style: const TextStyle(fontSize: 12.5, color: Colors.blueGrey),
            ),
          )
        else
          ...contentTmpls.map((ct) {
            final isSelected =
                !_useNoContentTemplate && _selectedContentTemplate?.id == ct.id;
            final isNew = _newlyAddedContentTemplateIds.contains(ct.id);
            final sections = isSelected
                ? _collectContentTemplateSections(ct, _selectedTemplate!)
                : const <_TemplatePreviewSection>[];
            final scheme = theme.colorScheme;
            final cardKey =
                _contentTemplateCardKeys.putIfAbsent(ct.id, () => GlobalKey());

            return Card(
              key: cardKey,
              elevation: 0,
              margin: const EdgeInsets.only(bottom: 8),
              clipBehavior: Clip.antiAlias,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: BorderSide(
                  color: isSelected
                      ? scheme.primary
                      : Colors.grey.withValues(alpha: 0.25),
                  width: isSelected ? 1.6 : 1,
                ),
              ),
              color: isSelected
                  ? scheme.primaryContainer.withValues(alpha: 0.22)
                  : scheme.surface,
              child: Stack(
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: EdgeInsets.only(top: isNew ? 6 : 0),
                        child: ListTile(
                          leading: Icon(
                            Icons.description_outlined,
                            color: isSelected ? scheme.primary : Colors.teal,
                          ),
                          title: Text(
                            ct.name,
                            style: TextStyle(
                              fontWeight: isSelected
                                  ? FontWeight.w600
                                  : FontWeight.w500,
                            ),
                          ),
                          trailing: isSelected
                              ? Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    if (sections.isNotEmpty) ...[
                                      TextButton.icon(
                                        style: TextButton.styleFrom(
                                          visualDensity: VisualDensity.compact,
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 6,
                                            vertical: 2,
                                          ),
                                          minimumSize: Size.zero,
                                          tapTargetSize:
                                              MaterialTapTargetSize.shrinkWrap,
                                        ),
                                        onPressed: () =>
                                            _showContentTemplateDetailDialog(
                                          ct,
                                          sections,
                                        ),
                                        icon: const Icon(
                                          Icons.open_in_new_rounded,
                                          size: 13,
                                        ),
                                        label: const Text(
                                          '查看全文',
                                          style: TextStyle(fontSize: 12),
                                        ),
                                      ),
                                      const SizedBox(width: 4),
                                    ],
                                    Icon(
                                      Icons.check_circle_rounded,
                                      color: scheme.primary,
                                    ),
                                  ],
                                )
                              : const Icon(
                                  Icons.radio_button_unchecked,
                                  color: Colors.grey,
                                ),
                          onTap: () {
                            setState(() {
                              if (isSelected) {
                                _selectedContentTemplate = null;
                                _useNoContentTemplate = false;
                              } else {
                                _useNoContentTemplate = false;
                                _selectedContentTemplate = ct;
                              }
                              _activeQuickPresetId = null;
                            });
                          },
                        ),
                      ),
                      if (isSelected) ...[
                        const Divider(height: 1),
                        if (sections.isEmpty)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(14, 9, 14, 10),
                            child: Text(
                              '该模板暂未填写规范或范例',
                              style: TextStyle(
                                fontSize: 12,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          )
                        else
                          _ContentTemplatePreviewBox(sections: sections),
                      ],
                    ],
                  ),
                  if (isNew) _buildNewCornerBadge(scheme),
                ],
              ),
            );
          }),
        _buildAddEntryCard(
          scheme: theme.colorScheme,
          label: '新建 / 导入内容模板',
          margin: EdgeInsets.only(
            top: contentTmpls.isEmpty ? 10 : 0,
            bottom: 8,
          ),
          onTap: _onTapAddContentTemplate,
        ),
      ],
    );
  }

  List<_TemplatePreviewSection> _collectContentTemplateSections(
    ContentTemplate ct,
    Template structure,
  ) {
    final sections = <_TemplatePreviewSection>[];

    final sortedSlots = structure.sortedSlots;
    final orderedSlots = [
      ...sortedSlots.where((s) => _selectedSlotKeys.contains(s.key)),
      ...sortedSlots.where((s) => !_selectedSlotKeys.contains(s.key)),
    ];

    for (final slot in orderedSlots) {
      final content = ct.slots[slot.key];
      if (content == null || content.isEmpty) continue;
      final guidance = CatalogMentionHelper.toDisplayText(content.guidance).trim();
      final examples = content.examples
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList();
      final legacyTags = content.catalogTags
          .map((t) => t.trim())
          .where((t) => t.isNotEmpty && !guidance.contains('@$t'))
          .map((t) => '@$t')
          .toList();
      final resolvedGuidance = [
        if (guidance.isNotEmpty) guidance,
        if (legacyTags.isNotEmpty) legacyTags.join(' '),
      ].join(' ');

      if (resolvedGuidance.isEmpty && examples.isEmpty) continue;
      sections.add(_TemplatePreviewSection(
        title: slot.label.isNotEmpty ? slot.label : slot.key,
        guidance: resolvedGuidance,
        examples: examples,
      ));
    }

    final global = CatalogMentionHelper.toDisplayText(ct.globalGuidance).trim();
    if (global.isNotEmpty) {
      sections.add(_TemplatePreviewSection(
        title: '整体规范',
        guidance: global,
      ));
    }

    final fullEx = ct.fullExample.trim();
    if (fullEx.isNotEmpty) {
      sections.add(_TemplatePreviewSection(
        title: '整份示范',
        examples: [fullEx],
      ));
    }

    return sections;
  }

  void _showContentTemplateDetailDialog(
    ContentTemplate ct,
    List<_TemplatePreviewSection> sections,
  ) {
    final scheme = Theme.of(context).colorScheme;
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          ct.name,
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        content: SizedBox(
          width: double.maxFinite,
          height: MediaQuery.of(context).size.height * 0.62,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var i = 0; i < sections.length; i++) ...[
                  if (i > 0) const Divider(height: 18),
                  Text(
                    sections[i].title,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: scheme.primary,
                    ),
                  ),
                  for (var eIdx = 0;
                      eIdx < sections[i].examples.length;
                      eIdx++) ...[
                    const SizedBox(height: 6),
                    _IndentedTemplateLine(
                      text: sections[i].examples.length > 1
                          ? '示例文本 ${eIdx + 1}：${sections[i].examples[eIdx]}'
                          : '示例文本：${sections[i].examples[eIdx]}',
                      isExample: true,
                      selectable: true,
                      fontSize: 12.5,
                    ),
                  ],
                  if (sections[i].guidance.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    _IndentedTemplateLine(
                      text: '撰写要求：${sections[i].guidance}',
                      isExample: false,
                      selectable: true,
                      fontSize: 12.5,
                    ),
                  ],
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  /// 第 3 步：素材范围 + 补充要求 + 推理强度（若支持）+ 生成总览
  Widget _buildStep3RequirementsAndOverview(ThemeData theme) {
    final scheme = theme.colorScheme;
    final tmpl = _selectedTemplate;
    if (tmpl == null) return const SizedBox.shrink();

    final isRestricted = ref.watch(isChinaAiRestrictedProvider);
    final llmState = ref.watch(llmProvidersProvider);
    final activeProvider = llmState.activeProvider;
    final effortOptions = isRestricted
        ? const <String>[]
        : LlmReasoningEffort.options(
            activeProvider?.id ?? '',
            activeProvider?.selectedModel ?? ref.watch(llmConfigProvider).model,
          );
    final defaultEffort = activeProvider != null &&
            effortOptions.contains(activeProvider.reasoningEffort)
        ? activeProvider.reasoningEffort
        : (effortOptions.isNotEmpty ? effortOptions.first : '');
    final currentEffort = _selectedReasoningEffort != null &&
            effortOptions.contains(_selectedReasoningEffort)
        ? _selectedReasoningEffort!
        : defaultEffort;

    return ListView(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      children: [
        if (_pendingMediaCount > 0)
          Container(
            padding: const EdgeInsets.all(11),
            margin: const EdgeInsets.only(bottom: 10),
            decoration: BoxDecoration(
              color: Colors.amber.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: Colors.amber.withValues(alpha: 0.3)),
            ),
            child: Row(
              children: [
                const Icon(Icons.hourglass_top_rounded,
                    color: Colors.orange, size: 18),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '当前仍有 $_pendingMediaCount 项语音或照片正在识别中，未完成前不会纳入本次生成。',
                    style: const TextStyle(fontSize: 12, height: 1.35),
                  ),
                ),
              ],
            ),
          ),

        // 上方：所有材料 vs 新材料 二选一
        Row(
          children: [
            Expanded(
              child: _ScopeChoiceCard(
                title: '全部材料',
                subtitle: '建档至今所有内容',
                selected: _allMaterials,
                enabled: true,
                onTap: () => setState(() => _allMaterials = true),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _ScopeChoiceCard(
                title: '仅新增内容',
                subtitle: _hasPastRecords ? '末次生成之后记录' : '暂无既往生成',
                selected: !_allMaterials,
                enabled: _hasPastRecords,
                onTap: _hasPastRecords
                    ? () => setState(() => _allMaterials = false)
                    : null,
              ),
            ),
          ],
        ),

        const SizedBox(height: 12),

        // 引用历史文书（收藏优先，若存在）
        Builder(
          builder: (context) {
            final allRecords =
                ref.watch(allGeneratedRecordsProvider).valueOrNull ?? const [];
            if (allRecords.isEmpty && _referencedStarredRecords.isEmpty) {
              return const SizedBox.shrink();
            }
            return Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  ActionChip(
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    avatar: const Icon(Icons.description_outlined, size: 15),
                    label: const Text(
                      '引用历史文书',
                      style: TextStyle(fontSize: 12),
                    ),
                    onPressed: () => _pickStarredRecords(allRecords),
                  ),
                  for (final m in _referencedStarredRecords)
                    InputChip(
                      visualDensity: VisualDensity.compact,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      label: Text(
                        m.recordMeta?.starNote?.trim().isNotEmpty == true
                            ? m.recordMeta!.starNote!.trim()
                            : (m.recordMeta?.templateName ?? '历史文书'),
                        style: const TextStyle(fontSize: 12),
                      ),
                      onDeleted: () => setState(() {
                        _referencedStarredRecords
                            .removeWhere((r) => r.id == m.id);
                      }),
                    ),
                ],
              ),
            );
          },
        ),

        // 中间：额外要求输入框
        TextField(
          controller: _instructionsController,
          maxLines: 3,
          minLines: 2,
          style: const TextStyle(fontSize: 13),
          decoration: InputDecoration(
            hintText: '补充指示 / 额外要求（选填）',
            hintStyle: TextStyle(fontSize: 12.5, color: Colors.grey.shade500),
            prefixIcon: const Icon(Icons.edit_note, size: 20),
            filled: true,
            fillColor: scheme.surfaceContainerLow,
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide:
                  BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.5)),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide:
                  BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.5)),
            ),
          ),
        ),

        const SizedBox(height: 12),

        if (effortOptions.isNotEmpty) ...[
          Row(
            children: [
              Text(
                '推理强度',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const Spacer(),
              Text(
                '默认：${LlmReasoningEffort.shortLabel(defaultEffort)}',
                style: TextStyle(
                  fontSize: 11.5,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final opt in effortOptions)
                ChoiceChip(
                  label: Text(
                    LlmReasoningEffort.shortLabel(opt),
                    style: const TextStyle(fontSize: 12),
                  ),
                  selected: currentEffort == opt,
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  onSelected: (selected) {
                    if (!selected) return;
                    setState(() {
                      _selectedReasoningEffort = opt;
                      _activeQuickPresetId = null;
                    });
                  },
                ),
            ],
          ),
          const SizedBox(height: 12),
        ],

        // 最下面：生成总览
        Card(
          elevation: 0,
          margin: EdgeInsets.zero,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.55)),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '生成总览',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: scheme.primary,
                  ),
                ),
                const SizedBox(height: 8),
                _OverviewRow(
                  label: '生成文书',
                  value:
                      '${tmpl.name}（${_selectedSlotKeys.length}/${tmpl.sortedSlots.length} 个字段）',
                ),
                const SizedBox(height: 5),
                _OverviewRow(
                  label: '内容模板',
                  value: _selectedContentTemplate?.name ?? '不使用内容模板',
                ),
                const SizedBox(height: 5),
                _OverviewRow(
                  label: '素材范围',
                  value: _allMaterials ? '全部会话与材料' : '自上次生成后的新增内容',
                ),
                if (effortOptions.isNotEmpty) ...[
                  const SizedBox(height: 5),
                  _OverviewRow(
                    label: '推理强度',
                    value: LlmReasoningEffort.shortLabel(currentEffort),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildBottomBar(ThemeData theme) {
    final isFirstStep = _currentStep == 0;
    final isLastStep = _currentStep == 2;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
      child: Row(
        children: [
          OutlinedButton.icon(
            icon: Icon(isFirstStep ? Icons.close : Icons.arrow_back, size: 16),
            label: Text(isFirstStep ? '取消' : '上一步'),
            onPressed: _prevStep,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: FilledButton.icon(
              icon: Icon(
                isLastStep ? Icons.auto_awesome : Icons.arrow_forward,
                size: 18,
              ),
              label: Text(
                isLastStep
                    ? '开始生成 (${_selectedSlotKeys.length})'
                    : '下一步',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              onPressed: (_selectedTemplate == null ||
                      (_currentStep == 2 && _selectedSlotKeys.isEmpty))
                  ? null
                  : _nextStep,
            ),
          ),
        ],
      ),
    );
  }
}

class _ScopeChoiceCard extends StatelessWidget {
  final String title;
  final String subtitle;
  final bool selected;
  final bool enabled;
  final VoidCallback? onTap;

  const _ScopeChoiceCard({
    required this.title,
    required this.subtitle,
    required this.selected,
    required this.enabled,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final borderColor = !enabled
        ? scheme.outlineVariant.withValues(alpha: 0.35)
        : (selected
            ? scheme.primary
            : scheme.outlineVariant.withValues(alpha: 0.55));
    final bgColor = !enabled
        ? scheme.surfaceContainerHighest.withValues(alpha: 0.25)
        : (selected
            ? scheme.primaryContainer.withValues(alpha: 0.28)
            : scheme.surface);

    return Material(
      color: bgColor,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(11),
        side: BorderSide(color: borderColor, width: selected && enabled ? 1.5 : 1),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: enabled ? onTap : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      title,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: enabled
                            ? (selected ? scheme.primary : scheme.onSurface)
                            : scheme.onSurfaceVariant.withValues(alpha: 0.5),
                      ),
                    ),
                  ),
                  if (selected && enabled)
                    Icon(Icons.check_circle_rounded,
                        size: 16, color: scheme.primary),
                ],
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                style: TextStyle(
                  fontSize: 11.5,
                  color: enabled
                      ? scheme.onSurfaceVariant
                      : scheme.onSurfaceVariant.withValues(alpha: 0.45),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _OverviewRow extends StatelessWidget {
  final String label;
  final String value;

  const _OverviewRow({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            value,
            textAlign: TextAlign.right,
            style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500),
          ),
        ),
      ],
    );
  }
}

class _TemplatePreviewSection {
  final String title;
  final String guidance;
  final List<String> examples;

  const _TemplatePreviewSection({
    required this.title,
    this.guidance = '',
    this.examples = const [],
  });
}

class _ContentTemplatePreviewBox extends StatefulWidget {
  final List<_TemplatePreviewSection> sections;

  const _ContentTemplatePreviewBox({
    required this.sections,
  });

  @override
  State<_ContentTemplatePreviewBox> createState() =>
      _ContentTemplatePreviewBoxState();
}

class _ContentTemplatePreviewBoxState
    extends State<_ContentTemplatePreviewBox> {
  final ScrollController _scrollController = ScrollController();

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final sections = widget.sections;
    final previewMaxHeight =
        (MediaQuery.sizeOf(context).height * 0.32).clamp(210.0, 290.0);

    return Container(
      color: scheme.surface.withValues(alpha: 0.65),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: previewMaxHeight),
        child: Scrollbar(
          controller: _scrollController,
          thumbVisibility: sections.length > 2,
          child: ListView.separated(
            controller: _scrollController,
            shrinkWrap: true,
            primary: false,
            physics: const ClampingScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(13, 10, 13, 11),
            itemCount: sections.length,
            separatorBuilder: (_, _) => Divider(
              height: 14,
              color: scheme.outlineVariant.withValues(alpha: 0.35),
            ),
            itemBuilder: (_, idx) {
              final sec = sections[idx];
              final firstExample =
                  sec.examples.isNotEmpty ? sec.examples.first : '';
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    sec.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.25,
                      fontWeight: FontWeight.w600,
                      color: scheme.primary,
                    ),
                  ),
                  if (firstExample.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    _IndentedTemplateLine(
                      text: '示例文本：$firstExample',
                      isExample: true,
                      maxLines: 3,
                    ),
                  ],
                  if (sec.guidance.isNotEmpty) ...[
                    const SizedBox(height: 3.5),
                    _IndentedTemplateLine(
                      text: '撰写要求：${sec.guidance}',
                      isExample: false,
                      maxLines: 3,
                    ),
                  ],
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

class _IndentedTemplateLine extends StatelessWidget {
  final String text;
  final bool isExample;
  final int? maxLines;
  final bool selectable;
  final double fontSize;

  const _IndentedTemplateLine({
    required this.text,
    required this.isExample,
    this.maxLines,
    this.selectable = false,
    this.fontSize = 11,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final lineColor = isExample
        ? Colors.teal.withValues(alpha: 0.55)
        : scheme.outlineVariant.withValues(alpha: 0.9);
    final style = TextStyle(
      fontSize: fontSize,
      height: 1.42,
      color: scheme.onSurfaceVariant,
    );

    return Container(
      margin: const EdgeInsets.only(left: 8),
      padding: const EdgeInsets.only(left: 8),
      decoration: BoxDecoration(
        border: Border(left: BorderSide(color: lineColor, width: 2)),
      ),
      child: selectable
          ? SelectableText(text, style: style)
          : Text(
              text,
              maxLines: maxLines,
              overflow: maxLines == null ? null : TextOverflow.ellipsis,
              style: style,
            ),
    );
  }
}
