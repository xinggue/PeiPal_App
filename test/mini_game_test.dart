import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:peipal/data/services/ble/ble_service.dart';
import 'package:peipal/presentation/pages/settings/humanization_lab_page.dart';
import 'package:peipal/presentation/pages/settings/notification_settings_page.dart';
import 'package:peipal/presentation/pages/settings/settings_page.dart';
import 'package:peipal/presentation/widgets/ble/draggable_typing_overlay.dart';
import 'package:peipal/presentation/widgets/mini_games/mini_game_dock.dart';
import 'package:peipal/presentation/widgets/mini_games/pull_to_game_floor.dart';
import 'package:peipal/providers/mini_game_provider.dart';
import 'package:peipal/providers/providers.dart';

import 'tutorial_test.dart' show MockSettingsRepo;

class _FakeBle extends BleService {
  @override
  bool get isConnected => true;

  @override
  Future<bool> sendTextDone(
    String text, {
    Duration timeout = const Duration(minutes: 10),
  }) =>
      Completer<bool>().future;

  @override
  Future<void> emergencyStop() async {}
}

void main() {
  test('MiniGameNotifier persists scores, saved snapshots, and clears cleanly',
      () async {
    final repo = MockSettingsRepo();
    final notifier = MiniGameNotifier(repo);
    await Future<void>.delayed(Duration.zero);

    expect(notifier.state.enabled, isTrue);
    expect(notifier.state.isGameOpen, isFalse);

    await notifier.reportFlappyScore(12);
    await notifier.reportFlappyScore(7); // 不覆盖更高分
    expect(notifier.state.flappyBestScore, 12);

    await notifier.reportJumpScore(28, centerStreak: 4);
    expect(notifier.state.jumpBestScore, 28);
    expect(notifier.state.jumpBestStreak, 4);

    await notifier.saveFlappyState(
      const FlappySavedState(
        birdY: 0.42,
        birdVelocity: -0.1,
        score: 5,
        pipes: [FlappyPipeSnapshot(x: 0.7, gapCenterY: 0.5, scored: false)],
      ),
    );
    await notifier.saveJumpState(
      const JumpSavedState(
        score: 16,
        centerStreak: 2,
        playerX: 0,
        playerZ: 0,
        currentIndex: 0,
        nextAlongX: true,
        platforms: [
          JumpPlatformSnapshot(
              x: 0, z: 0, size: 80, height: 40, colorIndex: 0, isRound: false),
          JumpPlatformSnapshot(
              x: 130, z: 0, size: 70, height: 42, colorIndex: 1, isRound: true),
        ],
      ),
    );

    // 重新构造 notifier 验证持久化回读
    final reloaded = MiniGameNotifier(repo);
    await Future<void>.delayed(Duration.zero);
    expect(reloaded.state.flappyBestScore, 12);
    expect(reloaded.state.jumpBestScore, 28);
    expect(reloaded.state.jumpBestStreak, 4);
    expect(reloaded.state.flappySaved?.score, 5);
    expect(reloaded.state.flappySaved?.pipes.length, 1);
    expect(reloaded.state.jumpSaved?.score, 16);
    expect(reloaded.state.jumpSaved?.platforms.length, 2);

    // 打开游戏后关闭总开关会自动收起游戏
    reloaded.openGame(MiniGameType.jumpJump);
    expect(reloaded.state.isGameOpen, isTrue);
    expect(reloaded.state.activeGame, MiniGameType.jumpJump);

    await reloaded.setEnabled(false);
    expect(reloaded.state.enabled, isFalse);
    expect(reloaded.state.isGameOpen, isFalse);

    await reloaded.clearAllRecords();
    expect(reloaded.state.flappyBestScore, 0);
    expect(reloaded.state.jumpBestScore, 0);
    expect(reloaded.state.flappySaved, isNull);
    expect(reloaded.state.jumpSaved, isNull);

    notifier.dispose();
    reloaded.dispose();
  });

  testWidgets(
      'opening mini game maximizes overlay, keeps all typing controls, switches games with zero overflow',
      (tester) async {
    tester.view.physicalSize = const Size(375, 667);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final settings = MockSettingsRepo()
      ..data['floating_overlay_enabled'] = 'false';
    final container = ProviderContainer(
      overrides: [
        settingsRepositoryProvider.overrideWithValue(settings),
        bleServiceProvider.overrideWith((ref) => _FakeBle()),
      ],
    );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          home: DraggableTypingOverlay(child: Scaffold()),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    // 常驻关闭时默认不显示面板
    expect(find.byKey(const ValueKey('typing-workbench')), findsNothing);

    // 模拟在流式生成页或任务中心下拉呼出二楼：默认先进入游戏中心选择大厅
    container.read(miniGameProvider.notifier).openGame();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));

    // 大悬浮窗打开，保留了顶部速度、Tab、输入框，下方先展示「解压中心」APP图标网格而非直接开局
    expect(find.byKey(const ValueKey('typing-workbench')), findsOneWidget);
    expect(find.byType(MiniGameDock), findsOneWidget);
    expect(find.byKey(const ValueKey('mini-game-lobby')), findsOneWidget);
    expect(find.text('解压中心'), findsOneWidget);
    expect(find.text('点击收起'), findsOneWidget);
    expect(find.textContaining('最高'), findsNothing);
    expect(find.byKey(const ValueKey('mini-game-flappy')), findsNothing);
    expect(find.text('发送文字'), findsOneWidget);
    expect(find.text('快捷动作'), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);
    expect(tester.takeException(), isNull);

    // 点击卡片进入 Flappy Bird：左上角显示「点击退出」（无游戏名），右上角显示「点击收起」（无最高分）
    await tester.tap(find.text('Flappy Bird'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byKey(const ValueKey('mini-game-flappy')), findsOneWidget);
    expect(find.text('点击退出'), findsOneWidget);
    expect(find.text('点击收起'), findsOneWidget);
    expect(find.text('Flappy Bird'), findsNothing);
    expect(tester.takeException(), isNull);

    // 即使打字进行中出现急停条，也不溢出
    container
        .read(typingProgressControllerProvider)
        .startTyping(title: '测试录入', text: '这是一段很长的测试文书');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('紧急停止'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // 点「点击退出」回到解压中心大厅，再进入跳一跳
    await tester.tap(find.text('点击退出'));
    await tester.pump();
    expect(find.byKey(const ValueKey('mini-game-lobby')), findsOneWidget);

    await tester.tap(find.text('跳一跳'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byKey(const ValueKey('mini-game-jump')), findsOneWidget);
    expect(find.text('点击退出'), findsOneWidget);
    expect(find.text('点击收起'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // 切换到快捷动作 Tab 同样不溢出
    await tester.tap(find.text('快捷动作'));
    await tester.pump();
    expect(tester.takeException(), isNull);

    container.read(typingProgressControllerProvider).finishTyping();
    container.read(miniGameProvider.notifier).closeGame();
    await tester.pumpWidget(const SizedBox.shrink());
    container.dispose();
  });

  testWidgets('PullToGameFloor triggers game when pulled down past threshold',
      (tester) async {
    final settings = MockSettingsRepo();
    final container = ProviderContainer(
      overrides: [
        settingsRepositoryProvider.overrideWithValue(settings),
      ],
    );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Scaffold(
            body: PullToGameFloor(
              child: ListView(
                physics: PullToGameFloor.physics,
                children: const [
                  SizedBox(height: 120, child: Center(child: Text('内容'))),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(container.read(miniGameProvider).isGameOpen, isFalse);

    // 模拟在顶部继续往下拉
    final gesture = await tester.startGesture(const Offset(200, 120));
    for (int i = 0; i < 12; i++) {
      await gesture.moveBy(const Offset(0, 16));
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(find.text('松手进入'), findsOneWidget);

    await gesture.up();
    await tester.pump();
    expect(container.read(miniGameProvider).isGameOpen, isTrue);

    await tester.pumpWidget(const SizedBox.shrink());
    container.dispose();
  });

  testWidgets(
      'SettingsPage general section has clean subtitle-free display/notifications & humanization lab entries',
      (tester) async {
    final settings = MockSettingsRepo();
    final container = ProviderContainer(
      overrides: [
        settingsRepositoryProvider.overrideWithValue(settings),
        bleServiceProvider.overrideWith((ref) => _FakeBle()),
      ],
    );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: SettingsPage()),
      ),
    );
    await tester.pump();

    final displayTile = tester.widget<ListTile>(
      find.ancestor(
        of: find.text('显示、个性化与通知'),
        matching: find.byType(ListTile),
      ),
    );
    expect(displayTile.subtitle, isNull);

    final labTile = tester.widget<ListTile>(
      find.ancestor(
        of: find.text('人性化与实验室'),
        matching: find.byType(ListTile),
      ),
    );
    expect(labTile.subtitle, isNull);

    // 单独渲染两个子页面确认无异常
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: NotificationSettingsPage()),
      ),
    );
    await tester.pump();
    expect(find.text('显示、个性化与通知'), findsOneWidget);
    expect(find.text('字号'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: HumanizationLabPage()),
      ),
    );
    await tester.pump();
    expect(find.text('人性化与实验室'), findsOneWidget);
    expect(find.text('下拉二楼解压中心'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    container.dispose();
  });
}
