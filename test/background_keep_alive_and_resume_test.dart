import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:peipal/data/services/api/api_service.dart';
import 'package:peipal/data/services/api/llm_prompt_config.dart';
import 'package:peipal/data/services/generation/llm_error_mapper.dart';
import 'package:peipal/data/services/generation/pipeline_executor.dart';
import 'package:peipal/data/services/task/app_lifecycle_gate.dart';
import 'package:peipal/data/services/task/task_center.dart';
import 'package:peipal/domain/generation/generation_plan.dart';
import 'package:peipal/domain/models/patient.dart';
import 'package:peipal/domain/models/pipeline_graph.dart';
import 'package:peipal/domain/models/template.dart';
import 'package:peipal/presentation/pages/chat/generation_run_page.dart';
import 'package:peipal/providers/background_task_settings_provider.dart';
import 'package:peipal/providers/providers.dart';

import 'tutorial_test.dart' show MockSettingsRepo;

class _ScriptedApiService extends Fake implements ApiService {
  final List<Future<String> Function()> handlers;
  int callCount = 0;

  _ScriptedApiService(this.handlers);

  @override
  Future<String> chatCompletion({
    required String systemPrompt,
    required String userPrompt,
    List<Map<String, String>>? historyMessages,
    bool jsonMode = true,
    Map<String, dynamic>? jsonSchema,
    String? reasoningEffortOverride,
    CancelToken? cancelToken,
    void Function(String chunk, String accumulated)? onChunk,
    void Function(String reasoning, String content)? onStreamDetail,
  }) async {
    final idx = callCount++;
    return handlers[idx]();
  }
}

void main() {
  group('AppLifecycleGate & LlmErrorMapper', () {
    test('classifies socket/connection interrupts while excluding auth/cancel', () {
      expect(
        AppLifecycleGate.isBackgroundDisconnectError(
          const SocketException('Software caused connection abort'),
        ),
        isTrue,
      );
      expect(
        AppLifecycleGate.isBackgroundDisconnectError(
          const HttpException('Connection closed while receiving data'),
        ),
        isTrue,
      );
      expect(
        AppLifecycleGate.isBackgroundDisconnectError(
          DioException(
            requestOptions: RequestOptions(path: '/chat'),
            type: DioExceptionType.unknown,
            error: const SocketException('Connection reset by peer'),
          ),
        ),
        isTrue,
      );
      expect(
        LlmErrorMapper.isTransient(
          const HttpException('Connection closed while receiving data'),
        ),
        isTrue,
      );

      // 取消、401 鉴权错误、FormatException 均不可判为后台断连
      expect(
        AppLifecycleGate.isBackgroundDisconnectError(
          DioException(
            requestOptions: RequestOptions(path: '/chat'),
            type: DioExceptionType.cancel,
          ),
        ),
        isFalse,
      );
      expect(
        AppLifecycleGate.isBackgroundDisconnectError(
          DioException(
            requestOptions: RequestOptions(path: '/chat'),
            type: DioExceptionType.badResponse,
            response: Response(
              requestOptions: RequestOptions(path: '/chat'),
              statusCode: 401,
            ),
          ),
        ),
        isFalse,
      );
      expect(
        AppLifecycleGate.isBackgroundDisconnectError(
          const FormatException('bad json'),
        ),
        isFalse,
      );
    });

    test('waitUntilForeground suspends while paused and releases on resumed', () async {
      final gate = AppLifecycleGate.forTest(
        initialState: AppLifecycleState.resumed,
      );
      final genBefore = gate.backgroundGeneration;
      gate.updateLifecycleState(AppLifecycleState.paused);
      expect(gate.isForeground, isFalse);
      expect(gate.backgroundGeneration, greaterThan(genBefore));

      var released = false;
      final waitFuture = gate.waitUntilForeground().then((_) {
        released = true;
      });

      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(released, isFalse);

      gate.updateLifecycleState(AppLifecycleState.resumed);
      await waitFuture;
      expect(released, isTrue);
    });

    test('waitUntilForeground aborts immediately when cancelled', () async {
      final gate = AppLifecycleGate.forTest(
        initialState: AppLifecycleState.paused,
      );
      final cancelToken = CancelToken();

      final waitFuture = gate.waitUntilForeground(cancelToken: cancelToken);
      cancelToken.cancel('user cancelled');

      await expectLater(waitFuture, throwsA(isA<DioException>()));
    });

    test('desktop platform never triggers background auto-resume', () {
      final desktopGate = AppLifecycleGate.forTest(
        initialState: AppLifecycleState.paused,
        mobilePlatformOverride: false,
      );
      expect(desktopGate.isForeground, isTrue);
      expect(
        desktopGate.shouldAutoResume(
          const SocketException('Connection reset'),
          0,
        ),
        isFalse,
      );
    });
  });

  group('PipelineExecutor background auto-resume', () {
    GenerationPlan buildTwoStagePlan() {
      const slot1 = TemplateSlot(
        key: 'hpi',
        label: '现病史',
        type: SlotType.multiline,
        required: true,
      );
      const slot2 = TemplateSlot(
        key: 'diag',
        label: '初步诊断',
        type: SlotType.text,
        required: true,
      );
      final template = Template(
        name: '两阶段测试模板',
        slots: const [slot1, slot2],
        pipeline: PipelineGraph(
          nodes: [
            PipelineNode(id: 'n1', label: '阶段一', col: 0, row: 0, slotKeys: ['hpi']),
            PipelineNode(id: 'n2', label: '阶段二', col: 1, row: 0, slotKeys: ['diag']),
          ],
          edges: [PipelineEdge(from: 'n1', to: 'n2')],
        ),
      );
      return GenerationPlan(
        template: template,
        patient: Patient(name: '李四', gender: Gender.male, age: 40),
        rawChatStream: const [],
        historicalRecords: const [],
        promptConfig: const LlmPromptConfig(),
      );
    }

    test('preserves stage 1 and automatically resumes stage 2 when returning to foreground', () async {
      final gate = AppLifecycleGate.forTest(
        initialState: AppLifecycleState.resumed,
      );
      final pausedEventSeen = Completer<void>();

      final api = _ScriptedApiService([
        // 第 1 阶段正常成功
        () async => '{"hpi": "咳嗽3天"}',
        // 第 2 阶段执行过程中切后台并触发系统断连
        () async {
          gate.updateLifecycleState(AppLifecycleState.paused);
          throw const SocketException('Software caused connection abort');
        },
        // 回到前台后仅重跑第 2 阶段并成功
        () async => '{"diag": "急性支气管炎"}',
      ]);

      final executor = PipelineExecutor(
        api,
        sleepOverride: (_) async {},
        lifecycleGate: gate,
      );

      final events = <StageProgressEvent>[];
      final runFuture = executor.execute(
        plan: buildTwoStagePlan(),
        onEvent: (event) {
          events.add(event);
          if (event.status == StageExecutionStatus.retrying &&
              (event.message?.contains('切回应用') ?? false) &&
              !pausedEventSeen.isCompleted) {
            pausedEventSeen.complete();
          }
        },
      );

      // 等待第 2 阶段进入后台挂起态
      await pausedEventSeen.future;
      expect(api.callCount, 2);

      // 模拟用户切回前台
      gate.updateLifecycleState(AppLifecycleState.resumed);

      final result = await runFuture;
      expect(result.isSuccess, isTrue);
      // 总共只调用了 3 次（第 1 阶段 1 次 + 第 2 阶段断连 1 次 + 第 2 阶段续跑 1 次），第 1 阶段未重跑
      expect(api.callCount, 3);
      expect(result.fieldValues['hpi'], '咳嗽3天');
      expect(result.fieldValues['diag'], '急性支气管炎');
      expect(result.completedStages, 2);
    });

    test('does not wait for foreground on 401 auth error during background', () async {
      final gate = AppLifecycleGate.forTest(
        initialState: AppLifecycleState.resumed,
      );

      final api = _ScriptedApiService([
        () async => '{"hpi": "咳嗽3天"}',
        () async {
          gate.updateLifecycleState(AppLifecycleState.paused);
          throw DioException(
            requestOptions: RequestOptions(path: '/chat/completions'),
            type: DioExceptionType.badResponse,
            response: Response(
              requestOptions: RequestOptions(path: '/chat/completions'),
              statusCode: 401,
            ),
          );
        },
      ]);

      final executor = PipelineExecutor(
        api,
        sleepOverride: (_) async {},
        lifecycleGate: gate,
      );

      final result = await executor.execute(plan: buildTwoStagePlan());
      expect(result.isSuccess, isFalse);
      expect(result.completedStages, 1);
      expect(result.fieldValues['hpi'], '咳嗽3天');
      expect(api.callCount, 2);
    });
  });

  group('BackgroundTaskSettingsNotifier', () {
    test('persists flags and syncs autoResumeOnForeground to AppLifecycleGate', () async {
      final repo = MockSettingsRepo();
      final notifier = BackgroundTaskSettingsNotifier(repo);
      await Future<void>.delayed(Duration.zero);

      expect(notifier.state.keepAliveEnabled, isTrue);
      expect(notifier.state.completionNotificationEnabled, isTrue);
      expect(notifier.state.autoResumeOnForeground, isTrue);

      await notifier.setKeepAliveEnabled(false);
      await notifier.setCompletionNotificationEnabled(false);
      await notifier.setAutoResumeOnForeground(false);

      expect(repo.data[kBgKeepAliveEnabledKey], 'false');
      expect(repo.data[kBgCompletionNotificationEnabledKey], 'false');
      expect(repo.data[kBgAutoResumeOnForegroundKey], 'false');
      expect(AppLifecycleGate.instance.autoResumeEnabled, isFalse);

      // 恢复默认值避免影响同进程其他测试
      await notifier.setAutoResumeOnForeground(true);
      expect(AppLifecycleGate.instance.autoResumeEnabled, isTrue);
    });
  });

  group('Task duration accuracy & GenerationRunPage re-entry', () {
    test('cancelTask freezes durationMs so finished task stops ticking', () async {
      final repo = MockSettingsRepo();
      final container = ProviderContainer(
        overrides: [
          settingsRepositoryProvider.overrideWithValue(repo),
        ],
      );
      addTearDown(container.dispose);

      final center = container.read(taskCenterProvider);
      final task = BackgroundTask(
        id: 't-freeze',
        type: TaskType.document,
        patientId: 'p1',
        patientName: '王五',
        title: '测试解析',
        createdAt: DateTime.now().subtract(const Duration(seconds: 15)),
      );
      center.registerTask(task);
      center.cancelTask('t-freeze');

      expect(task.status, TaskStatus.cancelled);
      expect(task.durationMs, greaterThanOrEqualTo(14500));
      final frozen = task.effectiveDurationMs;
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(task.effectiveDurationMs, frozen);
    });

    testWidgets('re-entering GenerationRunPage continues from task createdAt instead of 0s', (tester) async {
      final repo = MockSettingsRepo();
      final container = ProviderContainer(
        overrides: [
          settingsRepositoryProvider.overrideWithValue(repo),
        ],
      );
      addTearDown(container.dispose);

      final patient = Patient(name: '赵六', gender: Gender.female, age: 30);
      final plan = GenerationPlan(
        template: Template(
          name: '门诊模板',
          slots: const [
            TemplateSlot(
              key: 'hpi',
              label: '现病史',
              type: SlotType.multiline,
            ),
          ],
        ),
        patient: patient,
        rawChatStream: const [],
        historicalRecords: const [],
      );

      final center = container.read(taskCenterProvider);
      final existingTask = BackgroundTask(
        id: 'existing-gen-1',
        type: TaskType.generation,
        patientId: patient.id,
        patientName: patient.name,
        title: '文书生成 · 门诊模板',
        stageDescription: '阶段 1/1 · 完整文书生成',
        createdAt: DateTime.now().subtract(const Duration(seconds: 25)),
        generationPlan: plan,
      );
      center.registerTask(existingTask);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            home: GenerationRunPage(
              plan: plan,
              patientId: patient.id,
              existingTaskId: existingTask.id,
            ),
          ),
        ),
      );

      // 刚进入详情页，显示的耗时应立刻 >= 25.0s，而不是从 0s 起步
      final finder = find.textContaining('耗时 25.');
      expect(finder, findsOneWidget);
      expect(find.textContaining('耗时 0.'), findsNothing);
    });
  });
}
