import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../providers/mini_game_provider.dart';
import 'flappy_bird_game.dart';
import 'jump_jump_game.dart';
import 'pixel_art_icon.dart';

/// 嵌入大悬浮窗下方的解压中心：默认展示 APP 图标风格的像素风选择抽屉，点选后进入对应项目。
class MiniGameDock extends ConsumerWidget {
  final VoidCallback onClose;

  const MiniGameDock({super.key, required this.onClose});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final gameState = ref.watch(miniGameProvider);
    final notifier = ref.read(miniGameProvider.notifier);
    final activeGame = gameState.activeGame;
    final cs = Theme.of(context).colorScheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 顶部栏：大厅显示「解压中心 + 点击收起」，项目内显示「< 点击退出 + 点击收起 ^」
        Container(
          height: 32,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          decoration: BoxDecoration(
            color: cs.surfaceContainerHighest.withValues(alpha: 0.32),
            border: Border(
              top: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.45)),
              bottom:
                  BorderSide(color: cs.outlineVariant.withValues(alpha: 0.45)),
            ),
          ),
          child: Row(
            children: [
              if (activeGame == null) ...[
                Icon(
                  Icons.bubble_chart_outlined,
                  size: 14,
                  color: cs.primary,
                ),
                const SizedBox(width: 5),
                Text(
                  '解压中心',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: cs.onSurface,
                  ),
                ),
              ] else ...[
                InkWell(
                  borderRadius: BorderRadius.circular(6),
                  onTap: notifier.returnToLobby,
                  child: Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.arrow_back_ios_new_rounded,
                          size: 12,
                          color: cs.onSurfaceVariant,
                        ),
                        const SizedBox(width: 3),
                        Text(
                          '点击退出',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w500,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
              const Spacer(),
              InkWell(
                borderRadius: BorderRadius.circular(6),
                onTap: onClose,
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        '点击收起',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w500,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(width: 2),
                      Icon(
                        Icons.keyboard_arrow_up_rounded,
                        size: 16,
                        color: cs.onSurfaceVariant,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),

        // 主体：未选项目时展示 APP 风格像素图标网格，选中后挂载对应画布
        Expanded(
          child: ClipRRect(
            borderRadius: const BorderRadius.only(
              bottomLeft: Radius.circular(14),
              bottomRight: Radius.circular(14),
            ),
            child: activeGame == null
                ? _DecompressionGrid(
                    gameState: gameState,
                    onSelect: notifier.selectGame,
                  )
                : RepaintBoundary(
                    child: switch (activeGame) {
                      MiniGameType.flappyBird => const FlappyBirdGame(
                          key: ValueKey('mini-game-flappy'),
                        ),
                      MiniGameType.jumpJump => const JumpJumpGame(
                          key: ValueKey('mini-game-jump'),
                        ),
                    },
                  ),
          ),
        ),
      ],
    );
  }
}

class _DecompressionGrid extends StatelessWidget {
  final MiniGameState gameState;
  final ValueChanged<MiniGameType> onSelect;

  const _DecompressionGrid({
    required this.gameState,
    required this.onSelect,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final items = [
      _AppTileMeta(
        type: MiniGameType.flappyBird,
        icon: PixelArtIcon.flappyBird(size: 52),
        hasSaved: gameState.flappySaved != null,
      ),
      _AppTileMeta(
        type: MiniGameType.jumpJump,
        icon: PixelArtIcon.jumpJump(size: 52),
        hasSaved: gameState.jumpSaved != null,
      ),
    ];

    return Container(
      key: const ValueKey('mini-game-lobby'),
      color: cs.surfaceContainerLowest,
      child: GridView.builder(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 100,
          mainAxisSpacing: 12,
          crossAxisSpacing: 10,
          childAspectRatio: 0.88,
        ),
        itemCount: items.length,
        itemBuilder: (context, index) {
          final item = items[index];
          return _AppIconTile(
            meta: item,
            onTap: () => onSelect(item.type),
          );
        },
      ),
    );
  }
}

class _AppTileMeta {
  final MiniGameType type;
  final Widget icon;
  final bool hasSaved;

  const _AppTileMeta({
    required this.type,
    required this.icon,
    required this.hasSaved,
  });
}

class _AppIconTile extends StatelessWidget {
  final _AppTileMeta meta;
  final VoidCallback onTap;

  const _AppIconTile({required this.meta, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 2),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Stack(
              clipBehavior: Clip.none,
              children: [
                DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(13),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.10),
                        blurRadius: 6,
                        offset: const Offset(0, 2),
                      ),
                    ],
                  ),
                  child: meta.icon,
                ),
                if (meta.hasSaved)
                  Positioned(
                    top: -2,
                    right: -2,
                    child: Container(
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                        color: cs.primary,
                        shape: BoxShape.circle,
                        border: Border.all(color: cs.surface, width: 1.6),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              meta.type.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w500,
                color: cs.onSurface,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
