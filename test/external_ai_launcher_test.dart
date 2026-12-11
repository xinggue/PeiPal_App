import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:peipal/data/services/external_ai_launcher.dart';
import 'package:peipal/data/services/task/task_center.dart';
import 'package:peipal/presentation/widgets/chat/copy_and_launch_ai_button.dart';
import 'package:peipal/presentation/widgets/chat/generation_pending_bubble.dart';
import 'package:peipal/presentation/widgets/chat/manual_prompt_preview_dialog.dart';
import 'package:peipal/providers/providers.dart';
import 'package:url_launcher/url_launcher.dart';

import 'tutorial_test.dart' show MockSettingsRepo;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ExternalAiLauncher', () {
    test('仅保留豆包与 DeepSeek 两个目标', () {
      expect(kExternalAiApps.map((e) => e.id).toList(), ['doubao', 'deepseek']);
    });

    test('Android 按包名拉起，装了哪个开哪个，均未安装时绝不回落浏览器', () async {
      final triedPackages = <String>[];

      // 只装了 DeepSeek，偏好是豆包 -> 自动拉起 DeepSeek
      final res1 = await ExternalAiLauncher.launchBestAvailable(
        preferred: findExternalAiApp('doubao'),
        platform: TargetPlatform.android,
        androidPackageLauncher: (pkg) async {
          triedPackages.add(pkg);
          return pkg == 'com.deepseek.chat';
        },
      );
      expect(res1.launched, isTrue);
      expect(res1.openedApp?.id, 'deepseek');
      expect(triedPackages, ['com.larus.nova', 'com.deepseek.chat']);

      // 两个都没装 -> 返回未拉起，不触发任何 URI/浏览器
      triedPackages.clear();
      final res2 = await ExternalAiLauncher.launchBestAvailable(
        preferred: findExternalAiApp('doubao'),
        platform: TargetPlatform.android,
        androidPackageLauncher: (pkg) async {
          triedPackages.add(pkg);
          return false;
        },
      );
      expect(res2.launched, isFalse);
      expect(res2.openedApp, isNull);
      expect(triedPackages, ['com.larus.nova', 'com.deepseek.chat']);
    });

    test('iOS 仅走 URL Scheme 或 universalLinksOnly，绝不回落网页版', () async {
      final calls = <(Uri, LaunchMode)>[];

      // 豆包：doubao:// 未命中时，仅走 externalNonBrowserApplication
      final res1 = await ExternalAiLauncher.launchBestAvailable(
        preferred: findExternalAiApp('doubao'),
        platform: TargetPlatform.iOS,
        canLaunch: (uri) async => false,
        uriLauncher: (uri, {required mode}) async {
          calls.add((uri, mode));
          return mode == LaunchMode.externalNonBrowserApplication &&
              uri.toString() == 'https://www.doubao.com/chat/';
        },
      );
      expect(res1.openedApp?.id, 'doubao');
      expect(calls, [
        (
          Uri.parse('https://www.doubao.com/chat/'),
          LaunchMode.externalNonBrowserApplication,
        ),
      ]);

      // 豆包与 DeepSeek 均未安装 -> 绝不调用 LaunchMode.externalApplication 打开 https
      calls.clear();
      final res2 = await ExternalAiLauncher.launchBestAvailable(
        preferred: findExternalAiApp('doubao'),
        platform: TargetPlatform.iOS,
        canLaunch: (uri) async => false,
        uriLauncher: (uri, {required mode}) async {
          calls.add((uri, mode));
          return false;
        },
      );
      expect(res2.launched, isFalse);
      expect(
        calls.any((c) =>
            c.$1.scheme == 'https' && c.$2 == LaunchMode.externalApplication),
        isFalse,
      );
    });
  });

  group('Android / iOS 统一交互与装了哪个开哪个 UI', () {
    final copiedTexts = <String>[];

    setUp(() {
      copiedTexts.clear();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copiedTexts.add((call.arguments as Map)['text'] as String);
        } else if (call.method == 'Clipboard.getData') {
          return {'text': copiedTexts.isEmpty ? '' : copiedTexts.last};
        }
        return null;
      });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });

    testWidgets('桌面端不展示外部 AI 直达按钮，弹窗保留「复制全部内容」', (tester) async {
      final repo = MockSettingsRepo();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            settingsRepositoryProvider.overrideWithValue(repo),
            externalAiLauncherSupportedProvider.overrideWithValue(false),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Column(
                children: [
                  const CopyAndLaunchAiButton(promptText: '测试内容'),
                  Builder(
                    builder: (ctx) => ElevatedButton(
                      onPressed: () => showManualPromptPreviewDialog(
                        context: ctx,
                        title: '病历内容',
                        promptText: '完整测试 Prompt',
                      ),
                      child: const Text('OPEN_DIALOG'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('复制并打开'), findsNothing);

      await tester.tap(find.text('OPEN_DIALOG'));
      await tester.pumpAndSettle();

      expect(find.text('复制全部内容'), findsOneWidget);
      expect(find.textContaining('复制并打开'), findsNothing);
    });

    testWidgets(
      '移动端统一：默认豆包（未装豆包自动拉起 DeepSeek），下拉可选 DeepSeek 且不覆盖默认豆包',
      (tester) async {
        final repo = MockSettingsRepo();
        final launchedPackages = <String>[];

        final container1 = ProviderContainer(
          overrides: [
            settingsRepositoryProvider.overrideWithValue(repo),
            externalAiLauncherSupportedProvider.overrideWithValue(true),
            externalLauncherPlatformProvider
                .overrideWithValue(TargetPlatform.android),
            androidPackageLauncherProvider.overrideWithValue((pkg) async {
              launchedPackages.add(pkg);
              // 模拟手机里只装了 DeepSeek，没装豆包
              return pkg == 'com.deepseek.chat';
            }),
          ],
        );
        addTearDown(container1.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container1,
            child: MaterialApp(
              home: Scaffold(
                body: Builder(
                  builder: (ctx) => ElevatedButton(
                    onPressed: () => showManualPromptPreviewDialog(
                      context: ctx,
                      title: '已整理对话内容',
                      promptText: '请生成门诊病历，主诉：头痛3天。',
                    ),
                    child: const Text('OPEN_DIALOG'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('OPEN_DIALOG'));
        await tester.pumpAndSettle();

        // 默认按钮始终为豆包；点击后检测到没装豆包 -> 自动拉起 DeepSeek，且默认按钮仍保持豆包
        expect(find.text('复制并打开 豆包'), findsOneWidget);
        expect(find.text('仅复制'), findsOneWidget);

        await tester.tap(find.text('复制并打开 豆包'));
        await tester.pumpAndSettle();

        expect(copiedTexts.last, '请生成门诊病历，主诉：头痛3天。');
        expect(launchedPackages, ['com.larus.nova', 'com.deepseek.chat']);
        expect(find.text('复制并打开 豆包'), findsOneWidget);

        await tester.pump(const Duration(seconds: 3));
        await tester.pumpAndSettle();

        // 展开右侧菜单：豆包（默认）和 DeepSeek（可选）；手动点 DeepSeek 仅尝试拉起 DeepSeek
        launchedPackages.clear();
        await tester.tap(find.byIcon(Icons.arrow_drop_down_rounded));
        await tester.pumpAndSettle();
        expect(find.text('豆包（默认）'), findsOneWidget);
        expect(find.text('DeepSeek'), findsOneWidget);
        expect(find.text('Kimi'), findsNothing);

        await tester.tap(find.text('DeepSeek'));
        await tester.pumpAndSettle();
        expect(launchedPackages, ['com.deepseek.chat']);
        expect(find.text('复制并打开 豆包'), findsOneWidget);

        await tester.pump(const Duration(seconds: 3));
        await tester.pumpAndSettle();

        await tester.tap(find.text('关闭'));
        await tester.pumpAndSettle();

        // 气泡页同样默认豆包，未装豆包时自动拉起 DeepSeek
        final task = BackgroundTask(
          id: 't1',
          type: TaskType.generation,
          patientId: 'p1',
          patientName: '张三',
          title: '门诊病历',
          status: TaskStatus.running,
          isManual: true,
          createdAt: DateTime.now(),
          manualPrompt: '气泡内完整 Prompt',
        );

        launchedPackages.clear();
        final container2 = ProviderContainer(
          overrides: [
            settingsRepositoryProvider.overrideWithValue(repo),
            externalAiLauncherSupportedProvider.overrideWithValue(true),
            externalLauncherPlatformProvider
                .overrideWithValue(TargetPlatform.android),
            androidPackageLauncherProvider.overrideWithValue((pkg) async {
              launchedPackages.add(pkg);
              return pkg == 'com.deepseek.chat';
            }),
          ],
        );
        addTearDown(container2.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container2,
            child: MaterialApp(
              home: Scaffold(
                body: GenerationPendingBubble(task: task),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('复制并打开 豆包'), findsOneWidget);
        await tester.tap(find.text('复制并打开 豆包'));
        await tester.pumpAndSettle();
        expect(copiedTexts.last, '气泡内完整 Prompt');
        expect(launchedPackages, ['com.larus.nova', 'com.deepseek.chat']);

        await tester.pump(const Duration(seconds: 3));
        await tester.pumpAndSettle();
      },
    );
  });
}
