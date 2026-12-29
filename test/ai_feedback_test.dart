import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:peipal/data/services/api/api_service.dart';
import 'package:peipal/data/services/generation/output_sanitizer.dart';
import 'package:peipal/data/services/generation/output_schema_builder.dart';
import 'package:peipal/data/services/generation/pipeline_executor.dart';
import 'package:peipal/data/services/generation/stage_prompt_compiler.dart';
import 'package:peipal/data/services/privacy/privacy_redaction_config.dart';
import 'package:peipal/domain/generation/generation_plan.dart';
import 'package:peipal/domain/models/message.dart';
import 'package:peipal/domain/models/patient.dart';
import 'package:peipal/domain/models/pipeline_graph.dart';
import 'package:peipal/domain/models/record_meta.dart';
import 'package:peipal/domain/models/template.dart';
import 'package:peipal/presentation/pages/settings/session_settings_page.dart';
import 'package:peipal/presentation/widgets/chat/message_bubble.dart';
import 'package:peipal/providers/providers.dart';

import 'tutorial_test.dart' show MockPatientRepo, MockSettingsRepo;

class _ScriptedApiService extends Fake implements ApiService {
  final List<dynamic> script;
  int callIndex = 0;
  final List<String> sentSystemPrompts = [];
  final List<String> sentUserPrompts = [];
  final List<Map<String, dynamic>?> sentSchemas = [];

  _ScriptedApiService(this.script);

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
    sentSystemPrompts.add(systemPrompt);
    sentUserPrompts.add(userPrompt);
    sentSchemas.add(jsonSchema);

    if (callIndex >= script.length) {
      throw StateError('No more scripted responses');
    }
    final next = script[callIndex++];
    if (next is Exception) throw next;
    if (next is Error) throw next;
    return next as String;
  }
}

void main() {
  final patient = Patient(
    name: '张三',
    gender: Gender.male,
    age: 58,
    medicalRecordNumber: 'MRN888',
  );

  const slotChief = TemplateSlot(
    key: 'chief_complaint',
    label: '主诉',
    type: SlotType.text,
    required: true,
  );
  const slotPast = TemplateSlot(
    key: 'past_history',
    label: '既往史',
    type: SlotType.multiline,
  );
  const slotDiag = TemplateSlot(
    key: 'diagnosis',
    label: '诊断',
    type: SlotType.text,
  );

  group('OutputSchemaBuilder & OutputSanitizer (_ai_feedback)', () {
    test('schema includes _ai_feedback only when requested', () {
      final withoutFeedback = OutputSchemaBuilder.build(
        stageTitle: 's1',
        slots: const [slotChief],
      );
      final propsWithout =
          (withoutFeedback['schema'] as Map)['properties'] as Map;
      expect(propsWithout.containsKey(OutputSchemaBuilder.aiFeedbackKey), isFalse);

      final withFeedback = OutputSchemaBuilder.build(
        stageTitle: 's1',
        slots: const [slotChief],
        includeAiFeedback: true,
      );
      final schema = withFeedback['schema'] as Map;
      final props = schema['properties'] as Map;
      final req = schema['required'] as List;
      expect(props.containsKey(OutputSchemaBuilder.aiFeedbackKey), isTrue);
      expect(req, contains(OutputSchemaBuilder.aiFeedbackKey));
    });

    test('sanitizeWithFeedback separates feedback from slot values and normalizes empty replies', () {
      final res = OutputSanitizer.sanitizeWithFeedback(
        rawResponse: jsonEncode({
          'chief_complaint': '右肺结节2周',
          '_ai_feedback': '语音说左肺，CT写右肺下叶，请核对。',
        }),
        batchSlots: const [slotChief],
      );

      expect(res.fieldValues, {'chief_complaint': '右肺结节2周'});
      expect(res.fieldValues.containsKey('_ai_feedback'), isFalse);
      expect(res.aiFeedback, '语音说左肺，CT写右肺下叶，请核对。');

      for (final trivial in ['', '   ', '无', '无。', '暂无', 'none', 'N/A', '无重要发现。']) {
        final emptyRes = OutputSanitizer.sanitizeWithFeedback(
          rawResponse: jsonEncode({
            'chief_complaint': '咳嗽3天',
            '_ai_feedback': trivial,
          }),
          batchSlots: const [slotChief],
        );
        expect(emptyRes.aiFeedback, isNull, reason: 'trivial="$trivial" should normalize to null');
      }
    });

    test('sanitizeWithFeedback still throws FormatException if only _ai_feedback is returned', () {
      expect(
        () => OutputSanitizer.sanitizeWithFeedback(
          rawResponse: jsonEncode({'_ai_feedback': '只有附言没有字段'}),
          batchSlots: const [slotChief],
        ),
        throwsFormatException,
      );
    });
  });

  group('StagePromptCompiler timeline & relay', () {
    final template = Template(name: '入院记录', slots: const [slotChief, slotPast]);

    test('interleaves historical AI feedback chronologically and redacts PII', () {
      final t1 = DateTime(2026, 12, 26, 9, 58);
      final t2 = DateTime(2026, 12, 26, 10, 0);
      final t3 = DateTime(2026, 12, 26, 10, 3);

      final userMsg1 = Message(
        patientId: patient.id,
        sender: MessageSender.user,
        type: MessageType.text,
        content: '语音说张三左肺结节',
        createdAt: t1,
      );
      final histRecord = Message.generatedRecord(
        patientId: patient.id,
        recordJson: jsonEncode({'chief_complaint': '右肺结节'}),
        templateId: template.id,
        recordMeta: RecordMeta(
          generatedAt: t2,
          aiFeedback: '张三语音说左肺结节，CT写右肺下叶，请核对。',
        ),
        createdAt: t2,
      );
      final userMsg2 = Message(
        patientId: patient.id,
        sender: MessageSender.user,
        type: MessageType.text,
        content: '嗯以CT为准，平时吃氨氯地平',
        createdAt: t3,
      );

      final plan = GenerationPlan(
        template: template,
        patient: patient,
        rawChatStream: [userMsg1, userMsg2],
        historicalRecords: [histRecord],
        allMaterials: true,
        aiFeedbackEnabled: true,
      );

      final compiled = StagePromptCompiler.compile(
        plan: plan,
        batchSlots: const [slotChief],
        accumulatedOutputs: const {},
      );

      expect(compiled.systemPrompt, contains('【历史消息角色说明】'));
      expect(compiled.systemPrompt, contains('【AI 留言字段 (_ai_feedback)】'));
      expect(compiled.userPrompt, isNot(contains('张三')));

      final idx1 = compiled.userPrompt.indexOf('[2026-12-26 09:58] [用户消息][文字]');
      final idxAi = compiled.userPrompt.indexOf('[2026-12-26 10:00] [AI留言]');
      final idx2 = compiled.userPrompt.indexOf('[2026-12-26 10:03] [用户消息][文字]');
      expect(idx1, greaterThanOrEqualTo(0));
      expect(idxAi, greaterThan(idx1));
      expect(idx2, greaterThan(idxAi));
      expect(compiled.userPrompt, contains('[AI留言] [姓名1]语音说左肺结节'));
    });

    test('uses custom aiFeedbackPrompt inside system prompt protocol wrapper', () {
      final plan = GenerationPlan(
        template: template,
        patient: patient,
        rawChatStream: const [],
        historicalRecords: const [],
        aiFeedbackEnabled: true,
        aiFeedbackPrompt: '每次重点提醒药物相互作用与剂量异常。',
      );
      final compiled = StagePromptCompiler.compile(
        plan: plan,
        batchSlots: const [slotChief],
        accumulatedOutputs: const {},
      );
      expect(compiled.systemPrompt, contains('【AI 留言字段 (_ai_feedback)】'));
      expect(compiled.systemPrompt, contains('每次重点提醒药物相互作用与剂量异常。'));
      expect(compiled.systemPrompt, contains('前置阶段已记录的 AI 留言'));
    });

    test('incremental mode prepends only the latest record AI feedback before new replies', () {
      final t0 = DateTime(2026, 12, 26, 9, 0);
      final t1 = DateTime(2026, 12, 26, 10, 0);
      final t2 = DateTime(2026, 12, 26, 10, 5);

      final oldRecord = Message.generatedRecord(
        patientId: patient.id,
        recordJson: jsonEncode({'chief_complaint': '旧文书'}),
        templateId: template.id,
        recordMeta: RecordMeta(generatedAt: t0, aiFeedback: '更早以前的旧提醒'),
        createdAt: t0,
      );
      final latestRecord = Message.generatedRecord(
        patientId: patient.id,
        recordJson: jsonEncode({'chief_complaint': '上一份文书'}),
        templateId: template.id,
        recordMeta: RecordMeta(generatedAt: t1, aiFeedback: '请核对血压用药'),
        createdAt: t1,
      );
      final reply = Message(
        patientId: patient.id,
        sender: MessageSender.user,
        type: MessageType.text,
        content: '吃氨氯地平',
        createdAt: t2,
      );

      final plan = GenerationPlan(
        template: template,
        patient: patient,
        rawChatStream: [reply],
        historicalRecords: [oldRecord, latestRecord],
        allMaterials: false,
        privacyConfig: PrivacyRedactionConfig.disabled,
      );

      final compiled = StagePromptCompiler.compile(
        plan: plan,
        batchSlots: const [slotChief],
        accumulatedOutputs: const {},
      );

      expect(compiled.userPrompt, isNot(contains('更早以前的旧提醒')));
      final idxAi = compiled.userPrompt.indexOf('[2026-12-26 10:00] [AI留言] 请核对血压用药');
      final idxReply = compiled.userPrompt.indexOf('[2026-12-26 10:05] [用户消息][文字] 吃氨氯地平');
      expect(idxAi, greaterThanOrEqualTo(0));
      expect(idxReply, greaterThan(idxAi));
    });

    test('manual prompt reflects aiFeedbackEnabled flag', () {
      final enabledPlan = GenerationPlan(
        template: template,
        patient: patient,
        rawChatStream: const [],
        historicalRecords: const [],
        aiFeedbackEnabled: true,
      );
      final disabledPlan = GenerationPlan(
        template: template,
        patient: patient,
        rawChatStream: const [],
        historicalRecords: const [],
        aiFeedbackEnabled: false,
      );

      expect(
        StagePromptCompiler.compileFlatManualPrompt(enabledPlan),
        contains('"_ai_feedback": ""'),
      );
      expect(
        StagePromptCompiler.compileFlatManualPrompt(disabledPlan),
        isNot(contains('_ai_feedback')),
      );
    });
  });

  group('PipelineExecutor multi-stage relay, privacy restore & resume', () {
    final multiStageTemplate = Template(
      name: '多阶段入院记录',
      slots: const [slotChief, slotPast, slotDiag],
      pipeline: PipelineGraph(
        nodes: [
          PipelineNode(id: 'n1', col: 0, row: 0, label: '阶段1', slotKeys: ['chief_complaint']),
          PipelineNode(id: 'n2', col: 1, row: 0, label: '阶段2', slotKeys: ['past_history']),
          PipelineNode(id: 'n3', col: 2, row: 0, label: '阶段3', slotKeys: ['diagnosis']),
        ],
        edges: const [
          PipelineEdge(from: 'n1', to: 'n2'),
          PipelineEdge(from: 'n2', to: 'n3'),
        ],
      ),
    );

    test('relays prior stage feedbacks without duplication and restores redacted placeholders', () async {
      final api = _ScriptedApiService([
        jsonEncode({
          'chief_complaint': '[姓名1]右肺结节2周',
          '_ai_feedback': '[姓名1]语音说左肺，CT写右肺下叶，请核对。',
        }),
        jsonEncode({
          'past_history': '高血压5年',
          '_ai_feedback': '未提供目前降压药方案。',
        }),
        jsonEncode({
          'diagnosis': '右肺下叶结节',
          '_ai_feedback': '',
        }),
      ]);

      final executor = PipelineExecutor(api);
      final plan = GenerationPlan(
        template: multiStageTemplate,
        patient: patient,
        rawChatStream: [Message.text(patientId: patient.id, content: '张三左肺结节')],
        historicalRecords: const [],
        aiFeedbackEnabled: true,
      );

      final result = await executor.execute(plan: plan);
      expect(result.isSuccess, isTrue);
      expect(result.fieldValues.containsKey('_ai_feedback'), isFalse);
      expect(result.fieldValues['chief_complaint'], '张三右肺结节2周');
      expect(
        result.aiFeedback,
        '张三语音说左肺，CT写右肺下叶，请核对。\n未提供目前降压药方案。',
      );

      // System prompt stays identical across stages (preserves KV cache)
      expect(api.sentSystemPrompts[0], api.sentSystemPrompts[1]);
      expect(api.sentSystemPrompts[1], api.sentSystemPrompts[2]);

      // Stage 2 receives Stage 1 feedback (still redacted so no PII leaks mid-pipeline)
      expect(api.sentUserPrompts[1], contains('【前置阶段已记录的 AI 留言'));
      expect(api.sentUserPrompts[1], contains('[姓名1]语音说左肺，CT写右肺下叶，请核对。'));
      expect(api.sentUserPrompts[1], isNot(contains('张三')));

      // Stage 3 receives both Stage 1 and Stage 2 feedbacks
      expect(api.sentUserPrompts[2], contains('1. [姓名1]语音说左肺'));
      expect(api.sentUserPrompts[2], contains('2. 未提供目前降压药方案。'));
    });

    test('disables schema field and drops feedback when aiFeedbackEnabled is false', () async {
      final api = _ScriptedApiService([
        jsonEncode({'chief_complaint': '主诉1', '_ai_feedback': '不该被读取'}),
        jsonEncode({'past_history': '既往史1'}),
        jsonEncode({'diagnosis': '诊断1'}),
      ]);

      final executor = PipelineExecutor(api);
      final plan = GenerationPlan(
        template: multiStageTemplate,
        patient: patient,
        rawChatStream: const [],
        historicalRecords: const [],
        aiFeedbackEnabled: false,
      );

      final result = await executor.execute(plan: plan);
      expect(result.isSuccess, isTrue);
      expect(result.aiFeedback, isNull);
      for (final schema in api.sentSchemas) {
        final props = (schema!['schema'] as Map)['properties'] as Map;
        expect(props.containsKey('_ai_feedback'), isFalse);
      }
      expect(api.sentSystemPrompts[0], isNot(contains('_ai_feedback')));
    });

    test('preserves prior stage feedback across failure and resume', () async {
      final api = _ScriptedApiService([
        jsonEncode({'chief_complaint': '咳嗽', '_ai_feedback': '阶段1提醒'}),
        DioException(
          requestOptions: RequestOptions(path: '/chat'),
          response: Response(
            requestOptions: RequestOptions(path: '/chat'),
            statusCode: 401,
          ),
          type: DioExceptionType.badResponse,
        ),
        // Resume run: Stage 2 + Stage 3
        jsonEncode({'past_history': '无特殊', '_ai_feedback': '阶段2提醒'}),
        jsonEncode({'diagnosis': '急性支气管炎', '_ai_feedback': ''}),
      ]);

      final executor = PipelineExecutor(api);
      final plan = GenerationPlan(
        template: multiStageTemplate,
        patient: patient,
        rawChatStream: const [],
        historicalRecords: const [],
        privacyConfig: PrivacyRedactionConfig.disabled,
        aiFeedbackEnabled: true,
      );

      final partial = await executor.execute(plan: plan);
      expect(partial.isSuccess, isFalse);
      expect(partial.completedStages, 1);
      expect(partial.aiFeedback, '阶段1提醒');
      expect(partial.stageFeedbacks, ['阶段1提醒']);

      final resumed = await executor.execute(plan: plan, resumeFrom: partial);
      expect(resumed.isSuccess, isTrue);
      expect(resumed.aiFeedback, '阶段1提醒\n阶段2提醒');
      expect(api.sentUserPrompts[2], contains('1. 阶段1提醒'));
    });
  });

  group('RecordMeta persistence', () {
    test('serializes, deserializes and clears aiFeedback cleanly', () {
      final meta = RecordMeta(
        generatedAt: DateTime(2026, 12, 26, 10, 0),
        templateName: '入院记录',
        aiFeedback: '  核对左右侧  ',
      );
      final roundTrip = RecordMeta.fromJson(meta.toJson());
      expect(roundTrip.aiFeedback, '核对左右侧');

      final cleared = roundTrip.copyWith(clearAiFeedback: true);
      expect(cleared.aiFeedback, isNull);
      expect(cleared.toJson().containsKey('ai_feedback'), isFalse);
    });
  });

  group('UI: SessionSettingsPage & MessageBubble', () {
    testWidgets('SessionSettingsPage defaults AI feedback OFF and auto-archive ON (5 days), and supports editing', (tester) async {
      final repo = MockSettingsRepo();
      final patientRepo = MockPatientRepo();
      final oldAt = DateTime.now().subtract(const Duration(days: 6));
      final recentAt = DateTime.now().subtract(const Duration(days: 2));
      await patientRepo.insert(Patient(
        id: 'p_old',
        name: '老会话',
        status: PatientStatus.active,
        createdAt: oldAt,
        updatedAt: oldAt,
      ));
      await patientRepo.insert(Patient(
        id: 'p_recent',
        name: '近期会话',
        status: PatientStatus.active,
        createdAt: recentAt,
        updatedAt: recentAt,
      ));

      final container = ProviderContainer(
        overrides: [
          settingsRepositoryProvider.overrideWithValue(repo),
          patientRepositoryProvider.overrideWithValue(patientRepo),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: SessionSettingsPage()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('会话设置'), findsOneWidget);
      expect(find.text('生成后附带 AI 建议与提醒'), findsOneWidget);
      expect(find.text('AI 留言提示词'), findsOneWidget);
      expect(find.text('自动归档不活跃会话'), findsOneWidget);
      expect(find.text('超过 5 天未活跃自动归档'), findsOneWidget);
      expect(find.text('5 天'), findsOneWidget);

      final aiSwitchFinder = find.widgetWithText(SwitchListTile, '生成后附带 AI 建议与提醒');
      final archiveSwitchFinder = find.widgetWithText(SwitchListTile, '自动归档不活跃会话');
      expect(tester.widget<SwitchListTile>(aiSwitchFinder).value, isFalse);
      expect(tester.widget<SwitchListTile>(archiveSwitchFinder).value, isTrue);

      // Turn AI feedback ON to edit custom prompt
      await tester.tap(aiSwitchFinder);
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(aiSwitchFinder).value, isTrue);
      expect(repo.data[kAiFeedbackEnabledSettingKey], 'true');

      // Edit custom prompt
      await tester.tap(find.text('AI 留言提示词'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '请重点提示临床用药风险');
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();

      expect(repo.data[kAiFeedbackPromptSettingKey], '请重点提示临床用药风险');
      expect(find.text('已自定义'), findsOneWidget);

      // Reset to default
      await tester.tap(find.text('AI 留言提示词'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('恢复默认'));
      await tester.pumpAndSettle();

      expect(repo.data.containsKey(kAiFeedbackPromptSettingKey), isFalse);
      expect(find.text('已自定义'), findsNothing);

      // Change auto-archive days to 3 days -> archives p_old, keeps p_recent & preserves oldAt
      await tester.tap(find.text('不活跃时长'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('3 天'));
      await tester.tap(find.text('确定'));
      await tester.pumpAndSettle();

      expect(find.text('超过 3 天未活跃自动归档'), findsOneWidget);
      expect((await patientRepo.getById('p_old'))!.status, PatientStatus.discharged);
      expect((await patientRepo.getById('p_old'))!.updatedAt, oldAt);
      expect((await patientRepo.getById('p_recent'))!.status, PatientStatus.active);

      // Toggle both switches off
      await tester.tap(aiSwitchFinder);
      await tester.tap(archiveSwitchFinder);
      await tester.pumpAndSettle();

      expect(tester.widget<SwitchListTile>(aiSwitchFinder).value, isFalse);
      expect(tester.widget<SwitchListTile>(archiveSwitchFinder).value, isFalse);
      expect(repo.data[kAiFeedbackEnabledSettingKey], 'false');
      expect(
        SessionAutoArchiveConfig.fromJson(
          jsonDecode(repo.data[kSessionAutoArchiveConfigKey]!)
              as Map<String, dynamic>,
        ).enabled,
        isFalse,
      );

      // Drain AppToast auto-dismiss timer cleanly.
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
    });

    testWidgets('MessageBubble renders understated ASR-style AI留言：footer inside record card with icon-only toggle', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const longNote =
          '语音里提到左侧肺结节，但上传的胸部CT报告写的是右肺下叶8mm磨玻璃结节，这里暂按CT报告写入右肺；另外材料里提了高血压病史5年但未说明目前降压药方案及近期血压控制情况，建议补充确认。';

      final withLongFeedback = Message.generatedRecord(
        patientId: 'p1',
        recordJson: jsonEncode({'主诉': '咳嗽3天'}),
        templateId: 't1',
        recordMeta: RecordMeta(
          templateName: '门诊病历',
          generatedAt: DateTime(2026, 12, 26, 10, 0),
          aiFeedback: longNote,
        ),
      );
      final withShortFeedback = Message.generatedRecord(
        patientId: 'p1',
        recordJson: jsonEncode({'主诉': '咳嗽3天'}),
        templateId: 't1',
        recordMeta: RecordMeta(
          templateName: '门诊病历',
          generatedAt: DateTime(2026, 12, 26, 10, 0),
          aiFeedback: '请核对过敏史。',
        ),
      );
      final withoutFeedback = Message.generatedRecord(
        patientId: 'p1',
        recordJson: jsonEncode({'主诉': '咳嗽3天'}),
        templateId: 't1',
        recordMeta: RecordMeta(
          templateName: '门诊病历',
          generatedAt: DateTime(2026, 12, 26, 10, 0),
        ),
      );

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: Consumer(
                  builder: (context, ref, _) => Column(
                    children: [
                      MessageBubble(message: withLongFeedback, ref: ref),
                      MessageBubble(message: withShortFeedback, ref: ref),
                      MessageBubble(message: withoutFeedback, ref: ref),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Uses AI留言：prefix (no · dot, no 点击展开/收起 text)
      expect(find.textContaining('AI留言：', findRichText: true), findsNWidgets(2));
      expect(find.textContaining('AI 留言 ·', findRichText: true), findsNothing);
      expect(find.text('点击展开'), findsNothing);
      expect(find.text('收起'), findsNothing);

      // Only the overflowing long note shows the subtle expand_more arrow
      expect(find.byIcon(Icons.expand_more), findsOneWidget);
      expect(find.byIcon(Icons.expand_less), findsNothing);
      final longFooterFinder = find.byType(AnimatedSize).first;
      final collapsedHeight = tester.getSize(longFooterFinder).height;

      // Tap arrow/footer to expand -> grows taller and flips to expand_less
      await tester.tap(find.byIcon(Icons.expand_more));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.expand_less), findsOneWidget);
      expect(find.byIcon(Icons.expand_more), findsNothing);
      final expandedHeight = tester.getSize(longFooterFinder).height;
      expect(expandedHeight, greaterThan(collapsedHeight));

      // Tap to collapse back
      await tester.tap(find.byIcon(Icons.expand_less));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.expand_more), findsOneWidget);
    });
  });

  group('Session auto-archive logic', () {
    test('defaults to 5 days and archives only inactive active sessions while preserving updatedAt', () async {
      final settingsRepo = MockSettingsRepo();
      final patientRepo = MockPatientRepo();
      final now = DateTime(2026, 12, 26, 12, 0);

      final stale = Patient(
        id: 'stale',
        name: '超过5天',
        status: PatientStatus.active,
        createdAt: now.subtract(const Duration(days: 10)),
        updatedAt: now.subtract(const Duration(days: 5, minutes: 1)),
      );
      final borderline = Patient(
        id: 'borderline',
        name: '未满5天',
        status: PatientStatus.active,
        createdAt: now.subtract(const Duration(days: 10)),
        updatedAt: now.subtract(const Duration(days: 4, hours: 23)),
      );
      await patientRepo.insert(stale);
      await patientRepo.insert(borderline);

      final container = ProviderContainer(
        overrides: [
          settingsRepositoryProvider.overrideWithValue(settingsRepo),
          patientRepositoryProvider.overrideWithValue(patientRepo),
        ],
      );
      addTearDown(container.dispose);

      final notifier = container.read(sessionAutoArchiveConfigProvider.notifier);
      await notifier.ready;
      expect(container.read(sessionAutoArchiveConfigProvider).enabled, isTrue);
      expect(container.read(sessionAutoArchiveConfigProvider).inactiveDays, 5);

      final archivedCount = await notifier.applyNow(now: now);
      expect(archivedCount, 1);

      final staleAfter = (await patientRepo.getById('stale'))!;
      final borderlineAfter = (await patientRepo.getById('borderline'))!;
      expect(staleAfter.status, PatientStatus.discharged);
      expect(staleAfter.updatedAt, stale.updatedAt);
      expect(borderlineAfter.status, PatientStatus.active);
    });
  });
}
