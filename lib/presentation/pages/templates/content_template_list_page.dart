import 'package:peipal/presentation/widgets/common/app_toast.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/app_theme.dart';
import '../../../domain/models/template.dart';
import '../../../providers/providers.dart';
import '../../widgets/common/app_sheet.dart';
import 'template_actions_sheet.dart';

class ContentTemplateListPage extends ConsumerWidget {
  const ContentTemplateListPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final templatesAsync = ref.watch(templatesProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('内容模板'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 2),
            child: FilledButton.tonal(
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
              ),
              onPressed: () => _pickStructureAndCreate(context, ref),
              child: const Text(
                '新建',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.more_vert),
            tooltip: '更多操作',
            onPressed: () => showTemplatesPageMenu(
              context,
              importTitle: '导入内容模板',
            ),
          ),
        ],
      ),
      body: templatesAsync.when(
        data: (templates) {
          if (templates.isEmpty) {
            return Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.article_outlined,
                      size: 64, color: Colors.grey),
                  const SizedBox(height: 16),
                  const Text('暂无文书类型，请先创建或导入模板',
                      style: TextStyle(color: Colors.grey)),
                  const SizedBox(height: 12),
                  FilledButton(
                    onPressed: () => context.push('/templates/new'),
                    child: const Text('创建文书类型'),
                  ),
                ],
              ),
            );
          }

          return ListView.builder(
            padding: const EdgeInsets.symmetric(vertical: 8),
            itemCount: templates.length,
            itemBuilder: (context, index) {
              final t = templates[index];
              return _StructureSection(template: t);
            },
          );
        },
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, _) => Center(child: Text('加载失败: $err')),
      ),
    );
  }

  Future<void> _pickStructureAndCreate(
      BuildContext context, WidgetRef ref) async {
    final templates = ref.read(templatesProvider).valueOrNull ?? [];
    if (templates.isEmpty) {
      showAppToast(context, '暂无文书类型，请先创建');
      return;
    }

    final picked = await showAppSheet<Template>(
      context: context,
      builder: (ctx) => ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(ctx).height * 0.72,
        ),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(20, 2, 20, 12),
                child: Text(
                  '选择基于哪个文书类型创建',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                ),
              ),
              const Divider(height: 1),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    for (final t in templates)
                      ListTile(
                        leading: const Icon(Icons.schema_outlined),
                        title: Text(t.name),
                        subtitle: Text('${t.slots.length} 个字段'),
                        onTap: () => Navigator.pop(ctx, t),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );

    if (picked != null && context.mounted) {
      context.push('/templates/${picked.id}/content/new');
    }
  }
}

class _StructureSection extends ConsumerWidget {
  final Template template;

  const _StructureSection({required this.template});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ctsAsync = ref.watch(contentTemplatesProvider(template.id));

    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final slotNames = template.slots.map((s) => s.label).join('、');

    return Container(
      margin: AppTheme.cardListMargin,
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerLow,
        borderRadius: const BorderRadius.only(
          topLeft: Radius.circular(8),
          topRight: Radius.circular(18),
          bottomLeft: Radius.circular(16),
          bottomRight: Radius.circular(16),
        ),
        border: Border.all(
          color: colorScheme.outlineVariant.withValues(alpha: 0.5),
          width: 1.2,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.03),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Material(
        type: MaterialType.transparency,
        child: Theme(
          data: theme.copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          initiallyExpanded: true,
          tilePadding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
          leading: Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: Colors.amber.shade50,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(
              Icons.folder_rounded,
              color: Colors.amber.shade700,
              size: 26,
            ),
          ),
          title: Text(
            template.name,
            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15.5),
          ),
          subtitle: Padding(
            padding: const EdgeInsets.only(top: 3),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  slotNames.isEmpty ? '暂无字段' : slotNames,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 2),
                ctsAsync.maybeWhen(
                  data: (cts) => Text(
                    '${template.slots.length} 个字段 · ${cts.length} 个内容模板',
                    style: TextStyle(
                      fontSize: 11,
                      color: colorScheme.onSurfaceVariant.withValues(alpha: 0.75),
                    ),
                  ),
                  orElse: () => Text(
                    '${template.slots.length} 个字段',
                    style: TextStyle(
                      fontSize: 11,
                      color: colorScheme.onSurfaceVariant.withValues(alpha: 0.75),
                    ),
                  ),
                ),
              ],
            ),
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                visualDensity: VisualDensity.compact,
                icon: Icon(Icons.add_circle,
                    color: colorScheme.primary, size: 22),
                tooltip: '新建内容模板',
                onPressed: () =>
                    context.push('/templates/${template.id}/content/new'),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.more_vert, size: 20),
                tooltip: '更多操作',
                onPressed: () => showTemplateActionsSheet(
                  context,
                  ref,
                  template,
                  showViewStructure: true,
                ),
              ),
            ],
          ),
          children: [
            ctsAsync.when(
              data: (cts) {
                if (cts.isEmpty) {
                  return Container(
                    margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: colorScheme.surface,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: colorScheme.outlineVariant.withValues(alpha: 0.3),
                      ),
                    ),
                    child: Text(
                      '文件夹为空，点击右上方 ＋ 放入新模板',
                      style: TextStyle(
                        color: colorScheme.onSurfaceVariant.withValues(alpha: 0.7),
                        fontSize: 12.5,
                      ),
                    ),
                  );
                }
                return Padding(
                  padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
                  child: Column(
                    children: [
                      for (final ct in cts)
                        Container(
                          margin: const EdgeInsets.only(bottom: 6),
                          decoration: BoxDecoration(
                            color: colorScheme.surface,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: colorScheme.outlineVariant.withValues(alpha: 0.4),
                              width: 1,
                            ),
                          ),
                          child: Material(
                            type: MaterialType.transparency,
                            child: ListTile(
                            dense: true,
                            contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
                            leading: Container(
                              width: 32,
                              height: 32,
                              decoration: BoxDecoration(
                                color: colorScheme.primaryContainer.withValues(alpha: 0.5),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Icon(
                                Icons.description_outlined,
                                color: colorScheme.primary,
                                size: 18,
                              ),
                            ),
                            title: Text(
                              ct.name,
                              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
                            ),
                            trailing: IconButton(
                              icon: const Icon(Icons.more_vert),
                              tooltip: '更多操作',
                              onPressed: () => showContentTemplateActionsSheet(
                                context,
                                ref,
                                structureTemplate: template,
                                contentTemplate: ct,
                              ),
                            ),
                            onTap: () => context.push(
                                '/templates/${template.id}/content/${ct.id}/edit'),
                            ),
                          ),
                        ),
                    ],
                  ),
                );
              },
              loading: () => const Padding(
                padding: EdgeInsets.all(16),
                child: Center(child: CircularProgressIndicator()),
              ),
              error: (err, _) => Padding(
                padding: EdgeInsets.all(16),
                child: Text('加载失败: $err'),
              ),
            ),
          ],
        ),
        ),
      ),
    );
  }
}
