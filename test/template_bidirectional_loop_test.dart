import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:peipal/data/repositories/content_template_repository.dart';
import 'package:peipal/data/repositories/generation_log_repository.dart';
import 'package:peipal/data/repositories/message_repository.dart';
import 'package:peipal/data/repositories/patient_repository.dart';
import 'package:peipal/data/repositories/settings_repository.dart';
import 'package:peipal/data/repositories/template_repository.dart';
import 'package:peipal/data/services/api/api_config.dart';
import 'package:peipal/data/services/api/extractor_config.dart';
import 'package:peipal/data/services/privacy/local_ner_engine.dart';
import 'package:peipal/data/services/privacy/privacy_redaction_config.dart';
import 'package:peipal/data/services/content_template_extractor.dart';
import 'package:peipal/domain/generation/generation_log.dart';
import 'package:peipal/domain/models/content_template.dart';
import 'package:peipal/domain/models/message.dart';
import 'package:peipal/domain/models/patient.dart';
import 'package:peipal/domain/models/record_meta.dart';
import 'package:peipal/domain/models/template.dart';
import 'package:peipal/presentation/pages/chat/record_review_page.dart';
import 'package:peipal/presentation/pages/templates/content_template_editor_page.dart';
import 'package:peipal/providers/providers.dart';

class _FakeTemplates implements TemplateRepository {
  final Map<String, Template> items;
  _FakeTemplates(this.items);
  @override
  Future<Template?> getById(String id) async => items[id];
  @override
  Future<List<Template>> getAll() async => items.values.toList();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeContents implements ContentTemplateRepository {
  final Map<String, ContentTemplate> items;
  final List<ContentTemplate> saved = [];
  _FakeContents(this.items);

  @override
  Future<ContentTemplate?> getById(String id) async => items[id];

  @override
  Future<List<ContentTemplate>> getAll() async => items.values.toList();

  @override
  Future<void> insert(ContentTemplate value) async {
    items[value.id] = value;
    saved.add(value);
  }

  @override
  Future<void> update(ContentTemplate value) async {
    items[value.id] = value;
    saved.add(value);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeMessages implements MessageRepository {
  final Map<String, Message> items;
  bool starUpdated = false;
  _FakeMessages(this.items);

  @override
  Future<Message?> getById(String id) async => items[id];

  @override
  Future<List<Message>> getAllGeneratedRecords({
    String? templateId,
    int limit = 100,
  }) async {
    final rows = items.values
        .where((m) =>
            m.type == MessageType.generatedRecord &&
            (templateId == null || m.templateId == templateId))
        .toList();
    rows.sort((a, b) {
      final aStar = a.recordMeta?.isStarred == true ? 0 : 1;
      final bStar = b.recordMeta?.isStarred == true ? 0 : 1;
      if (aStar != bStar) return aStar.compareTo(bStar);
      return b.createdAt.compareTo(a.createdAt);
    });
    return rows.take(limit).toList();
  }

  @override
  Future<List<Message>> getStarredRecords({String? templateId}) async =>
      items.values
          .where((m) =>
              m.type == MessageType.generatedRecord &&
              m.recordMeta?.isStarred == true)
          .toList();

  @override
  Future<List<Message>> getRecordsByContentTemplate(
    String contentTemplateId, {
    int limit = 50,
  }) async =>
      items.values
          .where((m) =>
              m.type == MessageType.generatedRecord &&
              m.recordMeta?.contentTemplateId == contentTemplateId)
          .toList();

  @override
  Future<Message?> updateRecordStar(
    String messageId, {
    required bool isStarred,
    String? starNote,
  }) async {
    starUpdated = true;
    final existing = items[messageId];
    if (existing == null) return null;
    final next = existing.copyWith(
      recordMeta: (existing.recordMeta ??
              RecordMeta(generatedAt: existing.createdAt))
          .copyWith(
        isStarred: isStarred,
        starNote: starNote,
        clearStarNote: !isStarred || (starNote?.trim().isEmpty ?? true),
        starredAt: isStarred ? DateTime.now() : null,
        clearStarredAt: !isStarred,
      ),
    );
    items[messageId] = next;
    return next;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePatients implements PatientRepository {
  final Map<String, Patient> items;
  _FakePatients(this.items);
  @override
  Future<Patient?> getById(String id) async => items[id];
  @override
  Future<List<Patient>> getAll() async => items.values.toList();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeLogs implements GenerationLogRepository {
  @override
  Future<GenerationLog?> getByMessageId(String messageId) async => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeSettings implements SettingsRepository {
  @override
  Future<String?> get(String key) async => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ScriptedAssistant implements ContentTemplateExtractor {
  final List<TemplateAiResult> replies;
  int index = 0;
  final List<int> receivedHistoryLengths = [];
  final List<List<TemplateChatTurn>> receivedHistories = [];

  _ScriptedAssistant(this.replies);

  @override
  Future<TemplateAiResult> assist({
    required Template targetStructure,
    required String templateName,
    required String currentGlobalGuidance,
    required Map<String, TemplateSlotDraft> currentFields,
    required String userMessage,
    List<TemplateAiAttachment> attachments = const [],
    List<TemplateChatTurn> history = const [],
    String? focusSlotKey,
    ExtractorConfig? config,
    PrivacyRedactionConfig privacyConfig = PrivacyRedactionConfig.defaults,
    PrivacyNerEngine? nerEngine,
    CancelToken? cancelToken,
    void Function(String chunk, String accumulated)? onChunk,
    void Function(String reasoning, String partialReply, bool writingFields)?
        onStreamState,
  }) async {
    receivedHistoryLengths.add(history.length);
    receivedHistories.add(List<TemplateChatTurn>.from(history));
    return replies[index++];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('RecordMeta serializes and clears star metadata cleanly', () {
    final now = DateTime(2026, 12, 10, 22, 30);
    final meta = RecordMeta(
      templateName: '入院记录',
      contentTemplateId: 'ct_1',
      contentTemplateName: '心内科常规',
      generatedAt: now,
      isStarred: true,
      starNote: '结肠息肉标准版',
      starredAt: now,
    );

    final roundTripped = RecordMeta.fromJson(meta.toJson());
    expect(roundTripped.isStarred, isTrue);
    expect(roundTripped.starNote, '结肠息肉标准版');
    expect(roundTripped.starredAt, now);

    final unstarred = roundTripped.copyWith(
      isStarred: false,
      clearStarNote: true,
      clearStarredAt: true,
    );
    expect(unstarred.isStarred, isFalse);
    expect(unstarred.starNote, isNull);
    expect(unstarred.starredAt, isNull);
  });

  testWidgets(
    'ContentTemplateEditorPage supports multi-turn clarification + multi-example diff + save without fullExample',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({'llm_api_key': 'test-key'});
      final st = Template(
        id: 'st_1',
        name: '入院记录',
        slots: const [
          TemplateSlot(key: 'chief', label: '主诉', type: SlotType.text),
        ],
      );
      final contents = _FakeContents({});
      final assistant = _ScriptedAssistant([
        // Turn 1: pure clarification without touching canvas
        const TemplateAiResult(
          reply: '请问需要保留2条不同范例吗？',
          fields: {},
        ),
        // Turn 2: applies multi-example + guidance patch
        const TemplateAiResult(
          reply: '已写入撰写要求和2条示范文本。',
          suggestedName: '心内科入院',
          fields: {
            'chief': TemplateFieldPatch(
              guidance: '时间用阿拉伯数字',
              examples: ['反复胸痛3天。', '胸闷气短1周。'],
            ),
          },
        ),
      ]);

      final container = ProviderContainer(
        overrides: [
          secureStorageProvider.overrideWithValue(const FlutterSecureStorage()),
          templateRepositoryProvider.overrideWithValue(_FakeTemplates({'st_1': st})),
          contentTemplateRepositoryProvider.overrideWithValue(contents),
          settingsRepositoryProvider.overrideWithValue(_FakeSettings()),
          catalogsProvider.overrideWith((ref) async => []),
          contentTemplateExtractorProvider.overrideWithValue(assistant),
        ],
      );
      addTearDown(container.dispose);
      await tester.runAsync(
        () => container
            .read(llmConfigProvider.notifier)
            .save(const LlmConfig(apiKey: 'test-key')),
      );

      final router = GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (ctx, _) => Scaffold(
              body: TextButton(
                onPressed: () => ctx.push('/new'),
                child: const Text('open_new'),
              ),
            ),
          ),
          GoRoute(
            path: '/new',
            builder: (_, _) => const ContentTemplateEditorPage(
              structureTemplateId: 'st_1',
            ),
          ),
        ],
      );
      addTearDown(router.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await tester.tap(find.text('open_new'));
      await tester.pumpAndSettle();

      // Open AI chat via prominent top Hero Card
      expect(find.text('AI 模板助手'), findsOneWidget);
      await tester.tap(find.text('AI 模板助手'));
      await tester.pumpAndSettle();

      // Turn 1: clarification with collapsible reasoning
      await tester.enterText(
        find.byType(TextField).last,
        '帮我起草主诉模板',
      );
      await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
      await tester.pumpAndSettle();
      expect(find.text('请问需要保留2条不同范例吗？'), findsOneWidget);
      expect(assistant.receivedHistoryLengths, [0]);

      // Collapse chat sheet and re-open -> history must survive intact!
      await tester.tap(find.byIcon(Icons.keyboard_arrow_down_rounded));
      await tester.pumpAndSettle();
      await tester.tap(find.text('AI 模板助手'));
      await tester.pumpAndSettle();
      expect(find.text('请问需要保留2条不同范例吗？'), findsOneWidget);

      // Turn 2: confirm -> multi-turn history carries previous 2 turns
      await tester.enterText(
        find.byType(TextField).last,
        '是的，保留两条并加上数字时间要求',
      );
      await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
      await tester.pumpAndSettle();
      expect(assistant.receivedHistoryLengths, [0, 2]);
      expect(find.text('已写入撰写要求和2条示范文本。'), findsOneWidget);

      // Collapse chat via the prominent 「查看改动」 button
      expect(find.text('查看改动'), findsOneWidget);
      await tester.tap(find.text('查看改动'));
      await tester.pumpAndSettle();
      await tester.drag(find.byType(ListView).first, const Offset(0, -400));
      await tester.pumpAndSettle();
      expect(find.text('示范文本 (2 条)'), findsOneWidget);
      expect(find.text('留原版'), findsWidgets);
      expect(find.text('已选新版'), findsWidgets);
      expect(find.text('确定保留'), findsWidgets);

      // Scroll back up to banner, accept all, then verify 重看末次对比 re-opens linked red/green boxes!
      await tester.drag(find.byType(ListView).first, const Offset(0, 400));
      await tester.pumpAndSettle();
      await tester.tap(find.text('全部采纳'));
      await tester.pumpAndSettle();
      expect(find.text('重看末次对比'), findsOneWidget);
      await tester.tap(find.text('重看末次对比'));
      await tester.pumpAndSettle();
      await tester.drag(find.byType(ListView).first, const Offset(0, -400));
      await tester.pumpAndSettle();
      expect(find.text('已选新版'), findsWidgets);

      // Accept all again, wait for top toast to dismiss, then save
      await tester.drag(find.byType(ListView).first, const Offset(0, 400));
      await tester.pumpAndSettle();
      await tester.tap(find.text('全部采纳'));
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(contents.saved, hasLength(1));
      expect(contents.saved.single.slots['chief']!.examples, [
        '反复胸痛3天。',
        '胸闷气短1周。',
      ]);
      expect(contents.saved.single.fullExample, isEmpty);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'RecordReviewPage displays content template provenance, supports starring, and offers template update actions',
    (tester) async {
      final st = Template(
        id: 'st_1',
        name: '入院记录',
        slots: const [
          TemplateSlot(key: 'chief', label: '主诉', type: SlotType.text),
        ],
      );
      final ct = ContentTemplate(
        id: 'ct_1',
        structureTemplateId: 'st_1',
        name: '心内科常规',
      );
      final patient = Patient(id: 'p_1', name: '张三');
      final msg = Message(
        id: 'm_1',
        patientId: 'p_1',
        sender: MessageSender.system,
        type: MessageType.generatedRecord,
        templateId: 'st_1',
        recordJson: jsonEncode({'chief': '胸痛3天。'}),
        recordMeta: RecordMeta(
          templateName: '入院记录',
          contentTemplateId: 'ct_1',
          contentTemplateName: '心内科常规',
          generatedAt: DateTime(2026, 12, 10),
          aiOriginalValues: const {'chief': '胸痛三天'},
        ),
      );
      final msgs = _FakeMessages({'m_1': msg});

      final container = ProviderContainer(
        overrides: [
          templateRepositoryProvider.overrideWithValue(_FakeTemplates({'st_1': st})),
          contentTemplateRepositoryProvider
              .overrideWithValue(_FakeContents({'ct_1': ct})),
          messageRepositoryProvider.overrideWithValue(msgs),
          patientRepositoryProvider.overrideWithValue(_FakePatients({'p_1': patient})),
          generationLogRepositoryProvider.overrideWithValue(_FakeLogs()),
          settingsRepositoryProvider.overrideWithValue(_FakeSettings()),
          favoriteDiagnosesProvider.overrideWith((ref) async => const []),
        ],
      );
      addTearDown(container.dispose);

      final router = GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (_, _) => const RecordReviewPage(
              patientId: 'p_1',
              messageId: 'm_1',
            ),
          ),
        ],
      );
      addTearDown(router.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('内容模板：心内科常规'), findsOneWidget);
      expect(find.text('更新此模板'), findsOneWidget);
      expect(find.text('存为新模板'), findsOneWidget);

      // Tap star button to bookmark the record
      await tester.tap(find.byIcon(Icons.star_border_rounded));
      await tester.pumpAndSettle();

      expect(msgs.starUpdated, isTrue);
      expect(msgs.items['m_1']!.recordMeta!.isStarred, isTrue);
      expect(find.byIcon(Icons.star_rounded), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
