import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../domain/models/content_template.dart';
import '../../../domain/models/template.dart';
import '../../../providers/providers.dart';
import '../../../providers/storefront_compliance_provider.dart';
import '../../widgets/common/app_sheet.dart';
import '../../widgets/common/app_toast.dart';
import '../../widgets/engine_c/engine_c_sheets.dart';

/// 统一的实体操作底部弹窗外壳（可滚动，防止小屏裁切）
Future<void> _showEntityActionSheet({
  required BuildContext context,
  required String title,
  String? subtitle,
  required List<Widget> Function(BuildContext sheetContext) itemsBuilder,
}) {
  return showAppSheet<void>(
    context: context,
    builder: (ctx) {
      final cs = Theme.of(ctx).colorScheme;
      final maxHeight = MediaQuery.sizeOf(ctx).height * 0.78;
      return ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.only(bottom: 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 2, 20, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (subtitle != null && subtitle.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const Divider(height: 1),
                ...itemsBuilder(ctx),
              ],
            ),
          ),
        ),
      );
    },
  );
}

/// 弹出文书管理主页 / 文书类型列表 / 内容模板列表右上角的通用更多菜单。
void showTemplatesPageMenu(
  BuildContext context, {
  String importTitle = '导入模板',
}) {
  _showEntityActionSheet(
    context: context,
    title: '更多操作',
    itemsBuilder: (sheetCtx) => [
      ListTile(
        leading: const Icon(Icons.file_download_outlined),
        title: Text(importTitle),
        onTap: () {
          Navigator.pop(sheetCtx);
          EngineCImportSheet.show(context, title: importTitle);
        },
      ),
      ListTile(
        leading: const Icon(Icons.cloud_outlined),
        title: const Text('在线模板广场'),
        onTap: () {
          Navigator.pop(sheetCtx);
          context.push('/hub');
        },
      ),
      ListTile(
        leading: const Icon(Icons.import_export_rounded),
        title: const Text('导入与导出中心'),
        onTap: () {
          Navigator.pop(sheetCtx);
          context.push('/settings/backup');
        },
      ),
    ],
  );
}

/// 弹出文书类型操作菜单（复用于首页卡片、文书类型列表、内容模板分组头与文书类型编辑页）。
void showTemplateActionsSheet(
  BuildContext context,
  WidgetRef ref,
  Template template, {
  bool showViewStructure = false,
  Future<void> Function()? onDuplicate,
  VoidCallback? onDeleted,
}) {
  final ctsCount = ref.read(contentTemplatesProvider(template.id)).valueOrNull?.length;
  final subtitle = ctsCount == null
      ? '${template.slots.length} 个字段'
      : '${template.slots.length} 个字段 · $ctsCount 份内容模板';

  _showEntityActionSheet(
    context: context,
    title: template.name,
    subtitle: subtitle,
    itemsBuilder: (sheetCtx) => [
      if (showViewStructure)
        ListTile(
          leading: const Icon(Icons.schema_outlined),
          title: const Text('查看文书类型'),
          onTap: () {
            Navigator.pop(sheetCtx);
            context.push('/templates/${template.id}/edit');
          },
        ),
      ListTile(
        leading: const Icon(Icons.add_box_outlined),
        title: const Text('新建内容模板'),
        onTap: () {
          Navigator.pop(sheetCtx);
          context.push('/templates/${template.id}/content/new');
        },
      ),
      const Divider(height: 1, indent: 16, endIndent: 16),
      ListTile(
        leading: const Icon(Icons.copy_all_outlined),
        title: const Text('另存副本'),
        onTap: () {
          Navigator.pop(sheetCtx);
          if (onDuplicate != null) {
            onDuplicate();
          } else {
            duplicateStructureTemplate(context, ref, template);
          }
        },
      ),
      ListTile(
        leading: const Icon(Icons.share_outlined),
        title: const Text('分享模板'),
        onTap: () {
          Navigator.pop(sheetCtx);
          EngineCExportSheet.showForTemplate(context, template);
        },
      ),
      ListTile(
        leading: const Icon(Icons.cloud_upload_outlined),
        title: const Text('发布到广场'),
        onTap: () {
          Navigator.pop(sheetCtx);
          EngineCExportSheet.showForTemplate(
            context,
            template,
            publishKind: 'structure',
          );
        },
      ),
      const Divider(height: 1, indent: 16, endIndent: 16),
      ListTile(
        leading: const Icon(Icons.delete_outline, color: Colors.red),
        title: const Text('删除文书类型', style: TextStyle(color: Colors.red)),
        onTap: () async {
          Navigator.pop(sheetCtx);
          await confirmDeleteStructureTemplate(
            context,
            ref,
            template,
            onDeleted: onDeleted,
          );
        },
      ),
    ],
  );
}

/// 弹出内容模板操作菜单（复用于首页子行、内容模板列表与内容模板编辑页）。
void showContentTemplateActionsSheet(
  BuildContext context,
  WidgetRef ref, {
  required Template structureTemplate,
  required ContentTemplate contentTemplate,
  Future<void> Function()? onDuplicate,
  VoidCallback? onDeleted,
}) {
  final isAiRestricted = ref.read(isChinaAiRestrictedProvider);

  _showEntityActionSheet(
    context: context,
    title: contentTemplate.name,
    subtitle: '所属：${structureTemplate.name}',
    itemsBuilder: (sheetCtx) => [
      ListTile(
        leading: const Icon(Icons.schema_outlined),
        title: const Text('查看文书类型'),
        onTap: () {
          Navigator.pop(sheetCtx);
          context.push('/templates/${structureTemplate.id}/edit');
        },
      ),
      if (!isAiRestricted)
        ListTile(
          leading: const Icon(Icons.swap_horiz_rounded),
          title: const Text('迁移到其他文书'),
          onTap: () {
            Navigator.pop(sheetCtx);
            pickTargetStructureAndMigrateContentTemplate(
              context,
              ref,
              sourceStructure: structureTemplate,
              sourceContentTemplate: contentTemplate,
            );
          },
        ),
      const Divider(height: 1, indent: 16, endIndent: 16),
      ListTile(
        leading: const Icon(Icons.copy_all_outlined),
        title: const Text('另存副本'),
        onTap: () {
          Navigator.pop(sheetCtx);
          if (onDuplicate != null) {
            onDuplicate();
          } else {
            duplicateContentTemplate(
              context,
              ref,
              structureTemplate: structureTemplate,
              contentTemplate: contentTemplate,
            );
          }
        },
      ),
      ListTile(
        leading: const Icon(Icons.share_outlined),
        title: const Text('分享模板'),
        onTap: () {
          Navigator.pop(sheetCtx);
          EngineCExportSheet.showForTemplate(
            context,
            structureTemplate,
            focusContentTemplate: contentTemplate,
          );
        },
      ),
      ListTile(
        leading: const Icon(Icons.cloud_upload_outlined),
        title: const Text('发布到广场'),
        onTap: () {
          Navigator.pop(sheetCtx);
          EngineCExportSheet.showForTemplate(
            context,
            structureTemplate,
            focusContentTemplate: contentTemplate,
            publishKind: 'content',
          );
        },
      ),
      const Divider(height: 1, indent: 16, endIndent: 16),
      ListTile(
        leading: const Icon(Icons.delete_outline, color: Colors.red),
        title: const Text('删除内容模板', style: TextStyle(color: Colors.red)),
        onTap: () async {
          Navigator.pop(sheetCtx);
          await confirmDeleteContentTemplate(
            context,
            ref,
            structureTemplateId: structureTemplate.id,
            contentTemplate: contentTemplate,
            onDeleted: onDeleted,
          );
        },
      ),
    ],
  );
}

/// 确认并删除文书类型（含级联内容模板提示）。
Future<bool> confirmDeleteStructureTemplate(
  BuildContext context,
  WidgetRef ref,
  Template template, {
  VoidCallback? onDeleted,
}) async {
  final cts = await ref
      .read(contentTemplateRepositoryProvider)
      .getByStructure(template.id);
  if (!context.mounted) return false;

  final warning = cts.isEmpty
      ? '确定要删除文书类型「${template.name}」吗？'
      : '确定要删除文书类型「${template.name}」吗？\n\n'
          '该文书类型下的 ${cts.length} 份内容模板也将被一并永久删除。';

  final confirm = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: const Text('确认删除'),
      content: Text(warning),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(c, false),
          child: const Text('取消'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: Colors.red),
          onPressed: () => Navigator.pop(c, true),
          child: const Text('删除'),
        ),
      ],
    ),
  );
  if (confirm != true) return false;

  await ref.read(templateRepositoryProvider).delete(template.id);
  ref.invalidate(templatesProvider);
  ref.invalidate(contentTemplatesProvider(template.id));
  if (context.mounted) {
    showAppToast(context, '已删除「${template.name}」');
  }
  onDeleted?.call();
  return true;
}

/// 确认并删除内容模板。
Future<bool> confirmDeleteContentTemplate(
  BuildContext context,
  WidgetRef ref, {
  required String structureTemplateId,
  required ContentTemplate contentTemplate,
  VoidCallback? onDeleted,
}) async {
  final confirm = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('确认删除'),
      content: Text('确定要删除内容模板「${contentTemplate.name}」吗？'),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('取消'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: Colors.red),
          onPressed: () => Navigator.pop(ctx, true),
          child: const Text('删除'),
        ),
      ],
    ),
  );
  if (confirm != true) return false;

  await ref.read(contentTemplateRepositoryProvider).delete(contentTemplate.id);
  ref.invalidate(contentTemplatesProvider(structureTemplateId));
  if (context.mounted) {
    showAppToast(context, '已删除「${contentTemplate.name}」');
  }
  onDeleted?.call();
  return true;
}

/// 将指定文书类型深拷贝并另存为一个新的独立文书类型。
Future<bool> duplicateStructureTemplate(
  BuildContext context,
  WidgetRef ref,
  Template template,
) async {
  final baseName = template.name.trim();
  final nameCtrl = TextEditingController(
    text: baseName.isEmpty ? '新文书类型（副本）' : '$baseName（副本）',
  );
  final newName = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('另存副本'),
      content: TextField(
        controller: nameCtrl,
        autofocus: true,
        decoration: const InputDecoration(
          labelText: '新文书类型名称',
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

  if (newName == null || newName.isEmpty) return false;

  final cloned = Template.fromMap(template.toMap());
  final copy = Template(
    name: newName,
    version: cloned.version,
    slots: cloned.slots,
    pipeline: cloned.pipeline,
    typingProfiles: cloned.typingProfiles,
  );
  await ref.read(templateRepositoryProvider).insert(copy);
  ref.invalidate(templatesProvider);
  if (context.mounted) {
    showAppToast(context, '已另存为「$newName」');
  }
  return true;
}

/// 将指定内容模板拷贝并另存为同文书类型下的新内容模板。
Future<bool> duplicateContentTemplate(
  BuildContext context,
  WidgetRef ref, {
  required Template structureTemplate,
  required ContentTemplate contentTemplate,
}) async {
  final baseName = contentTemplate.name.trim();
  final nameCtrl = TextEditingController(
    text: baseName.isEmpty ? '新模板（副本）' : '$baseName（副本）',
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

  if (newName == null || newName.isEmpty) return false;

  final copy = ContentTemplate(
    structureTemplateId: contentTemplate.structureTemplateId,
    name: newName,
    globalGuidance: contentTemplate.globalGuidance,
    fullExample: contentTemplate.fullExample,
    slots: Map<String, SlotContent>.from(contentTemplate.slots),
  );
  await ref.read(contentTemplateRepositoryProvider).insert(copy);
  ref.invalidate(contentTemplatesProvider(structureTemplate.id));
  if (context.mounted) {
    showAppToast(context, '已另存为「$newName」');
  }
  return true;
}

/// 选择目标文书类型并跳转到内容模板迁移页。
Future<void> pickTargetStructureAndMigrateContentTemplate(
  BuildContext context,
  WidgetRef ref, {
  required Template sourceStructure,
  required ContentTemplate sourceContentTemplate,
}) async {
  final allTemplates = ref.read(templatesProvider).valueOrNull ??
      await ref.read(templateRepositoryProvider).getAll();
  if (!context.mounted || allTemplates.isEmpty) return;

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
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 2, 20, 12),
              child: Text(
                '将「${sourceContentTemplate.name}」迁移到哪个文书类型？',
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            const Divider(height: 1),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final t in allTemplates)
                    ListTile(
                      leading: const Icon(Icons.schema_outlined),
                      title: Text(t.name),
                      subtitle: Text(
                        '${t.slots.length} 个字段${t.id == sourceStructure.id ? "（当前文书类型）" : ""}',
                      ),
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
    context.push(
      '/templates/${picked.id}/content/new?migrateFrom=${sourceContentTemplate.id}',
    );
  }
}
