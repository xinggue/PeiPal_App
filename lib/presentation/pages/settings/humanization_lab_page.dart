import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../providers/mini_game_provider.dart';
import '../../widgets/common/app_toast.dart';
import '../../widgets/mini_games/pixel_art_icon.dart';

class HumanizationLabPage extends ConsumerWidget {
  const HumanizationLabPage({super.key});

  static const _title = TextStyle(fontWeight: FontWeight.w600);

  Future<void> _confirmClear(BuildContext context, WidgetRef ref) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清除记录'),
        content: const Text('将清空解压中心各项记录及暂存进度。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('确认清除'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await ref.read(miniGameProvider.notifier).clearAllRecords();
      if (context.mounted) {
        showAppToast(context, '已清除记录');
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final gameState = ref.watch(miniGameProvider);
    final notifier = ref.read(miniGameProvider.notifier);
    final cs = Theme.of(context).colorScheme;

    final hasRecords = gameState.flappyBestScore > 0 ||
        gameState.jumpBestScore > 0 ||
        gameState.flappySaved != null ||
        gameState.jumpSaved != null;

    return Scaffold(
      appBar: AppBar(title: const Text('人性化与实验室')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          _groupLabel(context, '解压中心'),
          _groupCard(context, [
            SwitchListTile(
              secondary: const Icon(Icons.bubble_chart_outlined),
              title: const Text('下拉二楼解压中心', style: _title),
              subtitle: const Text('在流式生成页、任务中心或悬浮窗内下拉呼出'),
              value: gameState.enabled,
              onChanged: (v) => notifier.setEnabled(v),
            ),
            if (gameState.enabled) ...[
              const Divider(height: 1),
              ListTile(
                leading: PixelArtIcon.flappyBird(size: 34),
                title: const Text('Flappy Bird', style: _title),
                subtitle: Text(
                  gameState.flappySaved != null
                      ? '最高 ${gameState.flappyBestScore} · 有暂停残局'
                      : '最高 ${gameState.flappyBestScore}',
                ),
                trailing: FilledButton.tonal(
                  onPressed: () => notifier.openGame(MiniGameType.flappyBird),
                  child: const Text('打开'),
                ),
              ),
              const Divider(height: 1),
              ListTile(
                leading: PixelArtIcon.jumpJump(size: 34),
                title: const Text('跳一跳', style: _title),
                subtitle: Text(
                  [
                    '最高 ${gameState.jumpBestScore}',
                    if (gameState.jumpBestStreak > 1)
                      '最高连击 ×${gameState.jumpBestStreak}',
                    if (gameState.jumpSaved != null) '有暂停残局',
                  ].join(' · '),
                ),
                trailing: FilledButton.tonal(
                  onPressed: () => notifier.openGame(MiniGameType.jumpJump),
                  child: const Text('打开'),
                ),
              ),
              const Divider(height: 1),
              ListTile(
                leading: Icon(
                  Icons.delete_outline_rounded,
                  color: hasRecords ? cs.error : cs.onSurfaceVariant,
                ),
                title: Text(
                  '清除记录',
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    color: hasRecords ? cs.error : cs.onSurfaceVariant,
                  ),
                ),
                enabled: hasRecords,
                onTap: hasRecords ? () => _confirmClear(context, ref) : null,
              ),
            ],
          ]),
        ],
      ),
    );
  }

  Widget _groupLabel(BuildContext context, String text) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 16, 4, 8),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w600,
          color: Theme.of(context).colorScheme.primary,
        ),
      ),
    );
  }

  Widget _groupCard(BuildContext context, List<Widget> children) {
    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(
          color: Theme.of(context).dividerColor.withValues(alpha: 0.15),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(children: children),
    );
  }
}
