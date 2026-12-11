import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../../domain/models/catalog_definition.dart';
import '../../../domain/models/content_template.dart';
import '../../../domain/models/pipeline_graph.dart';
import '../../../domain/models/structure_field_summary.dart';
import '../../../domain/models/template.dart';
import '../../../providers/providers.dart';
import '../../widgets/common/app_sheet.dart';
import 'pipeline_editor_page.dart';
import 'template_actions_sheet.dart';
import 'typing_flow_page.dart';

/// Hub-style preview/overview page for a local document type (文书类型).
///
/// Opened from `DocsHubPage` (`文书一览`) before entering the full editor so
/// users can inspect fields, pipeline, typing flows, and linked content
/// templates, or jump straight into editing / creating a content template.
class TemplateOverviewPage extends ConsumerStatefulWidget {
  final String templateId;

  const TemplateOverviewPage({
    super.key,
    required this.templateId,
  });

  @override
  ConsumerState<TemplateOverviewPage> createState() =>
      _TemplateOverviewPageState();
}

class _TemplateOverviewPageState extends ConsumerState<TemplateOverviewPage> {
  static const int _initialFieldLimit = 12;
  bool _showAllFields = false;

  String _pipelineSummary(Template template) {
    final g = template.pipeline;
    if (g.nodes.isEmpty) return '单阶段 (默认)';
    final steps = g.computeTopologicalSteps(template.slots);
    if (steps.isEmpty) return '单阶段 (默认)';
    if (steps.length == 1 && g.edges.isEmpty) return '单阶段 (默认)';
    return '${steps.length} 阶段 · ${g.edges.length} 连线';
  }

  void _openPipelinePreview(BuildContext context, Template template) {
    final slots = template.sortedSlots;
    final seedGraph = template.pipeline.deepCopy();
    seedGraph.pruneDeletedSlots({for (final s in slots) s.key});
    if (seedGraph.nodes.isEmpty && slots.isNotEmpty) {
      seedGraph.nodes.add(PipelineNode(label: '起点', col: 0, row: 0));
      for (var i = 0; i < slots.length; i++) {
        seedGraph.nodes.add(
          PipelineNode(
            label: slots[i].label,
            slotKeys: [slots[i].key],
            col: 0,
            row: i + 1,
          ),
        );
      }
    }
    Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => PipelineEditorPage(
          templateName: template.name,
          initialGraph: seedGraph,
          slots: List.unmodifiable(slots),
          readOnly: true,
        ),
      ),
    );
  }

  void _openTypingFlowPreview(BuildContext context, Template template) {
    Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => TypingFlowPage(
          templateName: template.name,
          slots: List.unmodifiable(template.sortedSlots),
          initialProfiles: template.typingProfiles,
          readOnly: true,
        ),
      ),
    );
  }

  void _showSlotDetailSheet(
    BuildContext context,
    TemplateSlot slot,
    List<TemplateSlot> allSlots,
    Map<String, String> catalogNameById,
  ) {
    final typeLabel = switch (slot.type) {
      SlotType.dropdown || SlotType.typedChoice => '单选',
      SlotType.checkbox => '多选',
      SlotType.date => '日期',
      SlotType.text || SlotType.multiline => '文本',
    };
    final rows = <(String, String)>[
      ('题型', typeLabel),
      if (slot.defaultValue != null && slot.defaultValue!.trim().isNotEmpty)
        ('默认值', slot.defaultValue!.trim()),
      if (slot.options != null && slot.options!.isNotEmpty)
        ('选项', slot.options!.join('、')),
      if (slot.catalogType != null && slot.catalogType!.trim().isNotEmpty)
        ('关联词库', catalogNameById[slot.catalogType] ?? slot.catalogType!),
      if (slot.preKeys.isNotEmpty) ('输入前按键', slot.preKeys.join(' ')),
      if (slot.postKeys.isNotEmpty) ('输入后按键', slot.postKeys.join(' ')),
      if (slot.condition != null) ...[
        (
          '依赖条件',
          () {
            final c = slot.condition!;
            final fieldLabel = allSlots
                    .where((s) => s.key == c.field)
                    .map((s) => s.label)
                    .firstOrNull ??
                c.field;
            final opLabel = switch (c.operator) {
              ConditionOperator.equals => '等于',
              ConditionOperator.notEquals => '不等于',
              ConditionOperator.contains => '包含',
              ConditionOperator.notEmpty => '非空',
              ConditionOperator.isEmpty => '为空',
              ConditionOperator.greaterThan => '大于',
              ConditionOperator.lessThan => '小于',
              ConditionOperator.inList => '属于',
            };
            final rhs = c.valueList?.isNotEmpty == true
                ? c.valueList!.join('、')
                : (c.value ?? '');
            return '$fieldLabel $opLabel $rhs'.trim();
          }(),
        ),
      ],
    ];

    showAppSheet<void>(
      context: context,
      builder: (ctx) {
        final cs = Theme.of(ctx).colorScheme;
        return SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  slot.label,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 12),
                for (final (k, v) in rows)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(
                          width: 78,
                          child: Text(
                            k,
                            style: TextStyle(
                              fontSize: 13,
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                        ),
                        Expanded(
                          child: SelectableText(
                            v,
                            style: const TextStyle(fontSize: 13.5, height: 1.45),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final templatesAsync = ref.watch(templatesProvider);
    final ctsAsync = ref.watch(contentTemplatesProvider(widget.templateId));
    final catalogs = (ref.watch(catalogsProvider).valueOrNull ??
            const <CatalogDefinition>[])
        .toList();
    final catalogNameById = {for (final c in catalogs) c.id: c.name};

    return templatesAsync.when(
      loading: () => Scaffold(
        appBar: AppBar(title: const Text('文书详情')),
        body: const Center(child: CircularProgressIndicator()),
      ),
      error: (err, _) => Scaffold(
        appBar: AppBar(title: const Text('文书详情')),
        body: Center(child: Text('加载失败: $err')),
      ),
      data: (list) {
        final template =
            list.where((t) => t.id == widget.templateId).firstOrNull;
        if (template == null) {
          return Scaffold(
            appBar: AppBar(title: const Text('文书详情')),
            body: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '未找到该文书类型',
                    style: TextStyle(color: cs.onSurfaceVariant),
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton(
                    onPressed: () {
                      if (context.canPop()) context.pop();
                    },
                    child: const Text('返回'),
                  ),
                ],
              ),
            ),
          );
        }

        final cts = ctsAsync.valueOrNull ?? const <ContentTemplate>[];
        final slots = template.sortedSlots;
        final isLight = Theme.of(context).brightness == Brightness.light;
        final pureCardBg = isLight ? Colors.white : cs.surfaceContainerLowest;
        final borderColor = cs.outlineVariant.withValues(alpha: 0.45);
        final visibleSlots = _showAllFields
            ? slots
            : slots.take(_initialFieldLimit).toList();
        final hiddenCount = slots.length - visibleSlots.length;

        return Scaffold(
          appBar: AppBar(
            title: const Text('文书详情'),
            actions: [
              IconButton(
                icon: const Icon(Icons.more_vert),
                tooltip: '更多操作',
                onPressed: () => showTemplateActionsSheet(
                  context,
                  ref,
                  template,
                  onDeleted: () {
                    if (context.mounted && context.canPop()) {
                      context.pop();
                    }
                  },
                ),
              ),
            ],
          ),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
            children: [
              // 1. Heading & restrained meta line (HubDetailSheet style)
              Text(
                template.name,
                style: Theme.of(context).textTheme.titleLarge?.copyWith(
                  fontSize: 21,
                  fontWeight: FontWeight.w500,
                  height: 1.35,
                ),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 10,
                runSpacing: 4,
                children: [
                  Text(
                    '${slots.length} 个字段 · ${cts.length} 份内容模板',
                    style: TextStyle(
                      fontSize: 12.5,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                  Text(
                    DateFormat('yyyy-MM-dd HH:mm')
                        .format(template.updatedAt.toLocal()),
                    style: TextStyle(
                      fontSize: 12.5,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),

              // 2. Aligned flow preview card (grey surfaceContainerLow)
              Material(
                color: cs.surfaceContainerLow,
                clipBehavior: Clip.antiAlias,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                  side: BorderSide(color: borderColor),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _buildSummaryRow(
                      cs,
                      icon: Icons.account_tree_outlined,
                      label: '解析流程',
                      trailing: _pipelineSummary(template),
                      onTap: () => _openPipelinePreview(context, template),
                    ),
                    Divider(
                      height: 1,
                      indent: 42,
                      color: cs.outlineVariant.withValues(alpha: 0.35),
                    ),
                    _buildSummaryRow(
                      cs,
                      icon: Icons.keyboard_outlined,
                      label: '输入流程',
                      trailing: '${template.typingProfiles.length} 套方案',
                      onTap: () => _openTypingFlowPreview(context, template),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 18),

              // 3. Fields preview section
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: Row(
                  children: [
                    Text(
                      '字段 (${slots.length})',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              if (slots.isEmpty)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 20,
                  ),
                  decoration: BoxDecoration(
                    color: pureCardBg,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: borderColor),
                  ),
                  child: Text(
                    '暂无字段',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 13.5,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                )
              else
                Material(
                  color: pureCardBg,
                  clipBehavior: Clip.antiAlias,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                    side: BorderSide(color: borderColor),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (var i = 0; i < visibleSlots.length; i++) ...[
                        if (i > 0)
                          Divider(
                            height: 1,
                            indent: 40,
                            color: cs.outlineVariant.withValues(alpha: 0.3),
                          ),
                        _buildFieldPreviewRow(
                          context,
                          cs,
                          i,
                          visibleSlots[i],
                          slots,
                          catalogNameById,
                        ),
                      ],
                      if (hiddenCount > 0) ...[
                        Divider(
                          height: 1,
                          color: cs.outlineVariant.withValues(alpha: 0.35),
                        ),
                        InkWell(
                          onTap: () => setState(() => _showAllFields = true),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 11),
                            child: Center(
                              child: Text(
                                '展开剩余 $hiddenCount 个字段',
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w500,
                                  color: cs.primary,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ] else if (_showAllFields &&
                          slots.length > _initialFieldLimit) ...[
                        Divider(
                          height: 1,
                          color: cs.outlineVariant.withValues(alpha: 0.35),
                        ),
                        InkWell(
                          onTap: () => setState(() => _showAllFields = false),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 11),
                            child: Center(
                              child: Text(
                                '收起字段列表',
                                style: TextStyle(
                                  fontSize: 13,
                                  color: cs.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              const SizedBox(height: 18),

              // 4. Linked content templates section
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: Row(
                  children: [
                    Text(
                      '下属内容模板 (${cts.length})',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                    const Spacer(),
                    TextButton(
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      onPressed: () =>
                          context.push('/templates/${template.id}/content/new'),
                      child: const Text('新建', style: TextStyle(fontSize: 12.5)),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              if (ctsAsync.isLoading)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 16),
                  child: Center(
                    child: SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  ),
                )
              else if (cts.isEmpty)
                Material(
                  color: cs.surfaceContainerLow,
                  clipBehavior: Clip.antiAlias,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                    side: BorderSide(color: borderColor),
                  ),
                  child: InkWell(
                    onTap: () =>
                        context.push('/templates/${template.id}/content/new'),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 16,
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(Icons.add_rounded, size: 18, color: cs.primary),
                          const SizedBox(width: 6),
                          Text(
                            '新建内容模板',
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w500,
                              color: cs.primary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                )
              else
                Material(
                  color: cs.surfaceContainerLow,
                  clipBehavior: Clip.antiAlias,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                    side: BorderSide(color: borderColor),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (var i = 0; i < cts.length; i++) ...[
                        if (i > 0)
                          Divider(
                            height: 1,
                            indent: 42,
                            color: cs.outlineVariant.withValues(alpha: 0.35),
                          ),
                        _buildContentTemplateRow(
                          context,
                          cs,
                          template,
                          cts[i],
                        ),
                      ],
                    ],
                  ),
                ),
            ],
          ),
          bottomNavigationBar: SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => context.push(
                        '/templates/${template.id}/content/new',
                      ),
                      icon: const Icon(Icons.add, size: 18),
                      label: const Text('新建内容模板'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: () =>
                          context.push('/templates/${template.id}/edit'),
                      icon: const Icon(Icons.edit_outlined, size: 18),
                      label: const Text('编辑文书类型'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildSummaryRow(
    ColorScheme cs, {
    required IconData icon,
    required String label,
    required String trailing,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
        child: Row(
          children: [
            Icon(icon, size: 18, color: cs.onSurfaceVariant),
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
                trailing,
                textAlign: TextAlign.end,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  color: cs.onSurfaceVariant,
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

  Widget _buildFieldPreviewRow(
    BuildContext context,
    ColorScheme cs,
    int index,
    TemplateSlot slot,
    List<TemplateSlot> allSlots,
    Map<String, String> catalogNameById,
  ) {
    final tags = buildSlotDisplayTags(
      slot: slot,
      allSlots: allSlots,
      catalogNameById: catalogNameById,
    );

    return InkWell(
      onTap: () =>
          _showSlotDetailSheet(context, slot, allSlots, catalogNameById),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 9, 12, 9),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Container(
              width: 22,
              height: 22,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: cs.surfaceContainerHighest.withValues(alpha: 0.75),
                borderRadius: BorderRadius.circular(6),
              ),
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
                  for (final tag in tags) _buildMicroTag(cs, tag),
                ],
              ),
            ),
          ],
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
        cs.primaryContainer.withValues(alpha: 0.65),
        cs.primary,
      ),
      SlotTagTone.warning => (
        Colors.amber.withValues(alpha: 0.18),
        Colors.amber.shade900,
      ),
      SlotTagTone.danger => (
        cs.errorContainer.withValues(alpha: 0.8),
        cs.error,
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

  Widget _buildContentTemplateRow(
    BuildContext context,
    ColorScheme cs,
    Template template,
    ContentTemplate ct,
  ) {
    return InkWell(
      onTap: () =>
          context.push('/templates/${template.id}/content/${ct.id}/edit'),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 8, 6, 8),
        child: Row(
          children: [
            Icon(Icons.article_outlined, size: 18, color: cs.primary),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                ct.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            IconButton(
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints.tightFor(width: 36, height: 36),
              icon: const Icon(Icons.more_vert, size: 19),
              tooltip: '更多操作',
              onPressed: () => showContentTemplateActionsSheet(
                context,
                ref,
                structureTemplate: template,
                contentTemplate: ct,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
