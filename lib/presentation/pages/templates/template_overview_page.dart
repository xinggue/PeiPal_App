import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../../domain/models/content_template.dart';
import '../../../domain/models/pipeline_graph.dart';
import '../../../domain/models/template.dart';
import '../../../domain/models/typing_action_block.dart';
import '../../../domain/models/typing_profile.dart';
import '../../../providers/providers.dart';
import 'pipeline_editor_page.dart';
import 'template_actions_sheet.dart';
import 'typing_flow_page.dart';

/// Hub-inspired preview/overview page for a local document type (文书类型).
///
/// Intentionally distinct from [TemplateEditorPage]:
/// - Flowing paragraph block of all fields (matching HubDetailSheet)
/// - Prominent side-by-side 「新建内容模板」 + 「编辑文书类型」 buttons right below
/// - Three collapsible preview sections:
///   1. 解析流程 (collapsed by default)
///   2. 输入方案 (collapsed by default)
///   3. 内容模板 (expanded by default)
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
  static const _structureAccent = Color(0xff4167ad);
  static const _pipelineAccent = Color(0xff8a5a87);
  static const _typingAccent = Color(0xff6264a6);
  static const _contentAccent = Color(0xff267d77);

  bool _pipelineExpanded = false;
  bool _typingExpanded = false;
  bool _contentExpanded = true;

  String _pipelineSummary(Template template) {
    final g = template.pipeline;
    if (g.nodes.isEmpty) return '单阶段';
    final steps = g.computeTopologicalSteps(template.slots);
    if (steps.isEmpty) return '单阶段';
    if (steps.length == 1 && g.edges.isEmpty) return '单阶段';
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

  void _openTypingFlowPreview(
    BuildContext context,
    Template template, {
    String? initialProfileId,
  }) {
    Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => TypingFlowPage(
          templateName: template.name,
          slots: List.unmodifiable(template.sortedSlots),
          initialProfiles: template.typingProfiles,
          readOnly: true,
          initialProfileId: initialProfileId,
        ),
      ),
    );
  }

  List<String> _summarizeProfileSteps(
    TypingProfile profile,
    List<TemplateSlot> slots,
    Map<String, String> labelsByKey,
  ) {
    final out = <String>[];
    void collect(List<TypingActionBlock> blocks) {
      for (final b in blocks) {
        if (out.length >= 6) return;
        final title = switch (b) {
          FieldInputBlock() => '录入${labelsByKey[b.fieldKey] ?? b.fieldKey}',
          KeyComboBlock() => b.combo,
          LiteralTextBlock() => b.text,
          DelayBlock() => '等待 ${b.durationMs}ms',
          RhythmActionBlock() => b.presetName,
          CurrentItemBlock() => '当前条目',
          ForEachBlock() => '逐项录入${labelsByKey[b.fieldKey] ?? b.fieldKey}',
          GroupBlock() => b.name,
          _ => '步骤',
        };
        if (title.trim().isNotEmpty) out.add(title.trim());
        if (b is GroupBlock) collect(b.blocks);
        if (b is ForEachBlock) collect(b.subBlocks);
      }
    }

    collect(profile.effectiveBlocks(slots));
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final templatesAsync = ref.watch(templatesProvider);
    final ctsAsync = ref.watch(contentTemplatesProvider(widget.templateId));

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
        final labelsByKey = {for (final s in slots) s.key: s.label};
        final steps = template.pipeline.computeTopologicalSteps(slots);

        return Scaffold(
          appBar: AppBar(
            title: const Text('文书详情'),
            actions: [
              IconButton(
                icon: const Icon(Icons.more_horiz),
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
            padding: const EdgeInsets.fromLTRB(18, 12, 18, 32),
            children: [
              // 1. Heading & timestamp (HubDetailSheet style)
              Text(
                template.name,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontSize: 22,
                  fontWeight: FontWeight.w500,
                  height: 1.35,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                DateFormat('yyyy-MM-dd HH:mm')
                    .format(template.updatedAt.toLocal()),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: cs.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 20),

              // 2. Flowing fields block (HubContentPreview style)
              Text(
                '字段 (${slots.length})',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w500,
                  color: _structureAccent,
                ),
              ),
              const SizedBox(height: 9),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: _structureAccent.withValues(alpha: 0.045),
                  border: Border.all(
                    color: theme.dividerColor.withValues(alpha: 0.14),
                  ),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: slots.isEmpty
                    ? Text(
                        '暂无字段',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                      )
                    : SelectableText(
                        slots.map((s) => s.label).join('、'),
                        style: theme.textTheme.bodyMedium?.copyWith(
                          height: 1.75,
                        ),
                      ),
              ),
              const SizedBox(height: 14),

              // 3. Action pair directly under fields (replaces "查看完整内容")
              Row(
                children: [
                  Expanded(
                    child: FilledButton.tonalIcon(
                      onPressed: () => context.push(
                        '/templates/${template.id}/content/new',
                      ),
                      style: FilledButton.styleFrom(
                        minimumSize: const Size.fromHeight(46),
                        backgroundColor:
                            _structureAccent.withValues(alpha: 0.11),
                        foregroundColor: _structureAccent,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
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
                      style: FilledButton.styleFrom(
                        minimumSize: const Size.fromHeight(46),
                        backgroundColor: _structureAccent,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                      icon: const Icon(Icons.edit_outlined, size: 18),
                      label: const Text('编辑文书类型'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 22),

              // 4. Collapsible section 1: 解析流程 (default collapsed)
              _CollapsiblePreviewSection(
                title: '解析流程',
                summary: _pipelineSummary(template),
                accent: _pipelineAccent,
                expanded: _pipelineExpanded,
                onToggle: () =>
                    setState(() => _pipelineExpanded = !_pipelineExpanded),
                child: _buildPipelinePreviewBody(
                  context,
                  template,
                  steps,
                  labelsByKey,
                ),
              ),
              const SizedBox(height: 12),

              // 5. Collapsible section 2: 输入方案 (default collapsed)
              _CollapsiblePreviewSection(
                title: '输入方案',
                summary: '${template.typingProfiles.length} 套',
                accent: _typingAccent,
                expanded: _typingExpanded,
                onToggle: () =>
                    setState(() => _typingExpanded = !_typingExpanded),
                child: _buildTypingPreviewBody(
                  context,
                  template,
                  slots,
                  labelsByKey,
                ),
              ),
              const SizedBox(height: 12),

              // 6. Collapsible section 3: 内容模板 (default expanded)
              _CollapsiblePreviewSection(
                title: '内容模板',
                summary: '${cts.length} 份',
                accent: _contentAccent,
                expanded: _contentExpanded,
                onToggle: () =>
                    setState(() => _contentExpanded = !_contentExpanded),
                child: _buildContentTemplatesBody(
                  context,
                  template,
                  ctsAsync,
                  cts,
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildPipelinePreviewBody(
    BuildContext context,
    Template template,
    List<PipelineTopoStep> steps,
    Map<String, String> labelsByKey,
  ) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final hasCustomSteps =
        steps.length > 1 || template.pipeline.edges.isNotEmpty;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!hasCustomSteps)
          Text(
            '单阶段，按字段顺序统一解析',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: cs.onSurfaceVariant,
              height: 1.55,
            ),
          )
        else
          for (var i = 0; i < steps.length; i++) ...[
            if (i > 0) const SizedBox(height: 10),
            Text(
              '阶段 ${steps[i].stepIndex} · ${steps[i].title}',
              style: theme.textTheme.bodyMedium?.copyWith(
                fontWeight: FontWeight.w500,
              ),
            ),
            if (steps[i].slotKeys.isNotEmpty) ...[
              const SizedBox(height: 2),
              Text(
                steps[i]
                    .slotKeys
                    .map((k) => labelsByKey[k] ?? k)
                    .join('、'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: cs.onSurfaceVariant,
                  height: 1.55,
                ),
              ),
            ],
          ],
        const SizedBox(height: 10),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton.icon(
            style: TextButton.styleFrom(
              foregroundColor: _pipelineAccent,
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            onPressed: () => _openPipelinePreview(context, template),
            icon: const Icon(Icons.account_tree_outlined, size: 16),
            label: const Text('查看流程图', style: TextStyle(fontSize: 13)),
          ),
        ),
      ],
    );
  }

  Widget _buildTypingPreviewBody(
    BuildContext context,
    Template template,
    List<TemplateSlot> slots,
    Map<String, String> labelsByKey,
  ) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final profiles = template.typingProfiles;

    if (profiles.isEmpty) {
      return Text(
        '暂无输入方案',
        style: theme.textTheme.bodyMedium?.copyWith(
          color: cs.onSurfaceVariant,
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < profiles.length; i++) ...[
          if (i > 0)
            Divider(
              height: 16,
              color: theme.dividerColor.withValues(alpha: 0.14),
            ),
          InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () => _openTypingFlowPreview(
              context,
              template,
              initialProfileId: profiles[i].id,
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                profiles[i].name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              '${profiles[i].effectiveBlocks(slots).length} 步',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 3),
                        Text(
                          _summarizeProfileSteps(
                            profiles[i],
                            slots,
                            labelsByKey,
                          ).join(' → '),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: cs.onSurfaceVariant,
                            height: 1.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 6),
                  Icon(
                    Icons.chevron_right_rounded,
                    size: 18,
                    color: cs.onSurfaceVariant.withValues(alpha: 0.7),
                  ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildContentTemplatesBody(
    BuildContext context,
    Template template,
    AsyncValue<List<ContentTemplate>> ctsAsync,
    List<ContentTemplate> cts,
  ) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    if (ctsAsync.isLoading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 12),
        child: Center(
          child: SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }

    if (cts.isEmpty) {
      return Text(
        '暂无内容模板',
        style: theme.textTheme.bodyMedium?.copyWith(
          color: cs.onSurfaceVariant,
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < cts.length; i++) ...[
          if (i > 0)
            Divider(
              height: 1,
              color: theme.dividerColor.withValues(alpha: 0.14),
            ),
          InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () => context.push(
              '/templates/${template.id}/content/${cts[i].id}/edit',
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(
                children: [
                  const Icon(
                    Icons.article_outlined,
                    size: 18,
                    color: _contentAccent,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      cts[i].name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                  IconButton(
                    padding: EdgeInsets.zero,
                    constraints:
                        const BoxConstraints.tightFor(width: 34, height: 34),
                    icon: const Icon(Icons.more_vert, size: 18),
                    tooltip: '更多操作',
                    onPressed: () => showContentTemplateActionsSheet(
                      context,
                      ref,
                      structureTemplate: template,
                      contentTemplate: cts[i],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class _CollapsiblePreviewSection extends StatelessWidget {
  final String title;
  final String summary;
  final Color accent;
  final bool expanded;
  final VoidCallback onToggle;
  final Widget child;

  const _CollapsiblePreviewSection({
    required this.title,
    required this.summary,
    required this.accent,
    required this.expanded,
    required this.onToggle,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return Material(
      color: accent.withValues(alpha: 0.045),
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(
          color: theme.dividerColor.withValues(alpha: 0.14),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: onToggle,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              child: Row(
                children: [
                  Text(
                    title,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w500,
                      color: accent,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      summary,
                      textAlign: TextAlign.end,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  Icon(
                    expanded
                        ? Icons.keyboard_arrow_up_rounded
                        : Icons.keyboard_arrow_down_rounded,
                    size: 20,
                    color: cs.onSurfaceVariant,
                  ),
                ],
              ),
            ),
          ),
          if (expanded) ...[
            Divider(
              height: 1,
              color: theme.dividerColor.withValues(alpha: 0.14),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
              child: child,
            ),
          ],
        ],
      ),
    );
  }
}
