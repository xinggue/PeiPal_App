import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_theme.dart';
import '../../../domain/models/typing_action_block.dart';
import '../../../providers/providers.dart';
import '../../widgets/ble/typing_preset_block_editor_page.dart';
import '../../widgets/common/app_sheet.dart';
import '../../widgets/common/app_toast.dart';

/// 独立的快捷动作预设管理页面 (/typing-presets)
class TypingPresetsPage extends ConsumerStatefulWidget {
  const TypingPresetsPage({super.key});

  @override
  ConsumerState<TypingPresetsPage> createState() => _TypingPresetsPageState();
}

class _TypingPresetsPageState extends ConsumerState<TypingPresetsPage> {
  final _searchCtrl = TextEditingController();

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _openEditor({TypingBlockPreset? existing}) async {
    final saved = await TypingPresetBlockEditorPage.show(
      context,
      existing: existing,
    );
    if (saved != null && mounted) {
      await ref.read(typingBlockPresetsProvider.notifier).savePreset(saved);
      if (mounted) {
        showAppToast(context, '已保存预设「${saved.name}」');
      }
    }
  }

  Future<void> _duplicate(TypingBlockPreset preset) async {
    final copy = preset.duplicate();
    await ref.read(typingBlockPresetsProvider.notifier).savePreset(copy);
    if (mounted) {
      showAppToast(context, '已创建副本「${copy.name}」');
    }
  }

  Future<void> _exportJsonDialog({
    required String title,
    required String jsonStr,
  }) async {
    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              constraints: const BoxConstraints(maxHeight: 220),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Colors.grey.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: Colors.grey.withValues(alpha: 0.2)),
              ),
              child: SingleChildScrollView(
                child: SelectableText(
                  jsonStr,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 11.5),
                ),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('关闭'),
          ),
          FilledButton.icon(
            icon: const Icon(Icons.copy, size: 16),
            label: const Text('复制配置文本'),
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: jsonStr));
              if (ctx.mounted) {
                Navigator.pop(ctx);
              }
              if (mounted) {
                showAppToast(context, '配置已复制到剪贴板');
              }
            },
          ),
        ],
      ),
    );
  }

  Future<void> _exportPreset(TypingBlockPreset preset) async {
    final jsonStr = const JsonEncoder.withIndent('  ').convert(preset.toJson());
    await _exportJsonDialog(
      title: '分享动作预设 · ${preset.name}',
      jsonStr: jsonStr,
    );
  }

  Future<void> _exportAllPresets(List<TypingBlockPreset> presets) async {
    final jsonStr = const JsonEncoder.withIndent('  ')
        .convert(presets.map((p) => p.toJson()).toList());
    await _exportJsonDialog(
      title: '分享全部预设（${presets.length} 套）',
      jsonStr: jsonStr,
    );
  }

  Future<void> _importPreset() async {
    final ctrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('导入快捷动作预设'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              '将他人分享的动作预设 JSON 配置文本粘贴在下方完成导入：',
              style: TextStyle(fontSize: 12.5, color: Colors.grey),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: ctrl,
              maxLines: 8,
              minLines: 4,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
              decoration: const InputDecoration(
                hintText: '在此粘贴动作预设配置文本...',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('导入'),
          ),
        ],
      ),
    );

    if (ok == true && ctrl.text.trim().isNotEmpty && mounted) {
      try {
        final decoded = jsonDecode(ctrl.text.trim());
        if (decoded is Map<String, dynamic>) {
          final preset = TypingBlockPreset.fromJson(decoded);
          await ref.read(typingBlockPresetsProvider.notifier).savePreset(preset);
          if (mounted) {
            showAppToast(context, '已成功导入动作「${preset.name}」');
          }
        } else if (decoded is List) {
          int count = 0;
          for (final item in decoded) {
            if (item is Map) {
              final preset =
                  TypingBlockPreset.fromJson(item.cast<String, dynamic>());
              await ref
                  .read(typingBlockPresetsProvider.notifier)
                  .savePreset(preset);
              count++;
            }
          }
          if (mounted) {
            showAppToast(context, '已批量导入 $count 个动作预设');
          }
        }
      } catch (e) {
        if (mounted) {
          showAppToast(context, '导入失败：配置格式无效');
        }
      }
    }
  }

  void _showPresetActions(TypingBlockPreset preset) {
    showAppSheet<void>(
      context: context,
      builder: (ctx) => ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(ctx).height * 0.78,
        ),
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
                        preset.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${preset.blocks.length} 个步骤',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.copy_all_outlined),
                  title: const Text('另存副本'),
                  onTap: () {
                    Navigator.pop(ctx);
                    _duplicate(preset);
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.share_outlined),
                  title: const Text('分享配置'),
                  onTap: () {
                    Navigator.pop(ctx);
                    _exportPreset(preset);
                  },
                ),
                const Divider(height: 1, indent: 16, endIndent: 16),
                ListTile(
                  leading: const Icon(Icons.delete_outline, color: Colors.red),
                  title:
                      const Text('删除动作', style: TextStyle(color: Colors.red)),
                  onTap: () async {
                    Navigator.pop(ctx);
                    final confirm = await showDialog<bool>(
                      context: context,
                      builder: (dCtx) => AlertDialog(
                        title: const Text('确认删除'),
                        content: Text('确定删除动作预设「${preset.name}」吗？'),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(dCtx, false),
                            child: const Text('取消'),
                          ),
                          FilledButton(
                            style: FilledButton.styleFrom(
                                backgroundColor: Colors.red),
                            onPressed: () => Navigator.pop(dCtx, true),
                            child: const Text('删除'),
                          ),
                        ],
                      ),
                    );
                    if (confirm == true && mounted) {
                      await ref
                          .read(typingBlockPresetsProvider.notifier)
                          .deletePreset(preset.id);
                      if (mounted) {
                        showAppToast(context, '已删除「${preset.name}」');
                      }
                    }
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _showPageMoreMenu(List<TypingBlockPreset> allPresets) {
    showAppSheet<void>(
      context: context,
      builder: (ctx) => ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(ctx).height * 0.78,
        ),
        child: SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.only(bottom: 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Padding(
                  padding: EdgeInsets.fromLTRB(20, 2, 20, 12),
                  child: Text(
                    '更多操作',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                  ),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.file_download_outlined),
                  title: const Text('导入预设'),
                  onTap: () {
                    Navigator.pop(ctx);
                    _importPreset();
                  },
                ),
                if (allPresets.isNotEmpty)
                  ListTile(
                    leading: const Icon(Icons.share_outlined),
                    title: const Text('分享全部预设'),
                    onTap: () {
                      Navigator.pop(ctx);
                      _exportAllPresets(allPresets);
                    },
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final allPresets = ref.watch(typingBlockPresetsProvider);
    final query = _searchCtrl.text.trim().toLowerCase();
    final filtered = query.isEmpty
        ? allPresets
        : allPresets.where((p) {
            return p.name.toLowerCase().contains(query) ||
                p.description.toLowerCase().contains(query) ||
                p.stepsPreview.toLowerCase().contains(query);
          }).toList();

    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final showAddCard = query.isEmpty;

    return Scaffold(
      appBar: AppBar(
        title: const Text('快捷动作预设'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 2),
            child: FilledButton.tonal(
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
              ),
              onPressed: () => _openEditor(),
              child: const Text(
                '新建',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.more_vert),
            tooltip: '更多操作',
            onPressed: () => _showPageMoreMenu(allPresets),
          ),
        ],
      ),
      body: Column(
        children: [
          // 顶置搜索栏
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
            child: TextField(
              controller: _searchCtrl,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                hintText: '搜索动作名称、说明或按键...',
                prefixIcon: const Icon(Icons.search, size: 20),
                suffixIcon: _searchCtrl.text.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.clear, size: 18),
                        onPressed: () {
                          _searchCtrl.clear();
                          setState(() {});
                        },
                      )
                    : null,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
                isDense: true,
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              ),
            ),
          ),
          Expanded(
            child: filtered.isEmpty
                ? Center(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Icon(Icons.auto_fix_high,
                            size: 64, color: Colors.grey),
                        const SizedBox(height: 16),
                        Text(
                          query.isEmpty ? '暂无快捷动作预设' : '未找到匹配的动作预设',
                          style: const TextStyle(
                              color: Colors.grey, fontSize: 16),
                        ),
                        if (query.isEmpty) ...[
                          const SizedBox(height: 20),
                          FilledButton.icon(
                            icon: const Icon(Icons.add),
                            label: const Text('新建动作预设'),
                            onPressed: () => _openEditor(),
                          ),
                        ] else ...[
                          const SizedBox(height: 8),
                          const Text(
                            '尝试更换搜索词',
                            style: TextStyle(color: Colors.grey, fontSize: 13),
                          ),
                        ],
                      ],
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(0, 6, 0, 24),
                    itemCount: filtered.length + (showAddCard ? 1 : 0),
                    itemBuilder: (context, index) {
                      if (showAddCard && index == filtered.length) {
                        return Card(
                          margin: AppTheme.cardListMargin,
                          color: colorScheme.primaryContainer
                              .withValues(alpha: 0.16),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                            side: BorderSide(
                              color: colorScheme.primary.withValues(alpha: 0.3),
                            ),
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                            onTap: () => _openEditor(),
                            child: SizedBox(
                              height: 72,
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Icon(
                                    Icons.add_rounded,
                                    size: 20,
                                    color: colorScheme.primary,
                                  ),
                                  const SizedBox(width: 6),
                                  Text(
                                    '新建动作预设',
                                    style: TextStyle(
                                      fontSize: 14.5,
                                      fontWeight: FontWeight.w500,
                                      color: colorScheme.primary,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        );
                      }
                      final p = filtered[index];
                      return Card(
                        margin: AppTheme.cardListMargin,
                        child: ListTile(
                          leading: CircleAvatar(
                            backgroundColor:
                                colorScheme.primary.withValues(alpha: 0.12),
                            foregroundColor: colorScheme.primary,
                            child: const Icon(Icons.auto_fix_high, size: 20),
                          ),
                          title: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  p.name,
                                  style: const TextStyle(
                                      fontWeight: FontWeight.bold),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 6, vertical: 1.5),
                                decoration: BoxDecoration(
                                  color: colorScheme.primaryContainer
                                      .withValues(alpha: 0.5),
                                  borderRadius: BorderRadius.circular(4),
                                ),
                                child: Text(
                                  '${p.blocks.length} 步',
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.bold,
                                    color: colorScheme.primary,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          subtitle: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (p.description.isNotEmpty) ...[
                                const SizedBox(height: 3),
                                Text(
                                  p.description,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    color: colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                              const SizedBox(height: 4),
                              Text(
                                p.stepsPreview,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 11,
                                  fontFamily: 'monospace',
                                  color: Colors.blueGrey,
                                ),
                              ),
                            ],
                          ),
                          trailing: IconButton(
                            icon: const Icon(Icons.more_vert),
                            tooltip: '更多操作',
                            onPressed: () => _showPresetActions(p),
                          ),
                          onTap: () => _openEditor(existing: p),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
