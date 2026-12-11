import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:peipal/data/repositories/content_template_repository.dart';
import 'package:peipal/data/repositories/template_repository.dart';
import 'package:peipal/domain/models/content_template.dart';
import 'package:peipal/domain/models/template.dart';
import 'package:peipal/presentation/pages/templates/content_template_editor_page.dart';
import 'package:peipal/presentation/pages/templates/slot_editor_sheet.dart';
import 'package:peipal/presentation/pages/templates/template_editor_page.dart';
import 'package:peipal/presentation/widgets/common/unsaved_changes_guard.dart';
import 'package:peipal/providers/providers.dart';

import 'tutorial_test.dart' show MockSettingsRepo;

class _FakeTemplateRepo extends TemplateRepository {
  final Map<String, Template> byId = {};
  final List<Template> updated = [];

  @override
  Future<Template?> getById(String id) async => byId[id];

  @override
  Future<void> update(Template template) async {
    updated.add(template);
    byId[template.id] = template;
  }
}

class _FakeContentTemplateRepo extends ContentTemplateRepository {
  final Map<String, ContentTemplate> byId = {};
  final List<ContentTemplate> updated = [];

  @override
  Future<ContentTemplate?> getById(String id) async => byId[id];

  @override
  Future<void> update(ContentTemplate ct) async {
    updated.add(ct);
    byId[ct.id] = ct;
  }
}

void main() {
  testWidgets('UnsavedChangesGuard blocks back when dirty and supports stay/save/discard',
      (tester) async {
    var saveCalled = 0;
    var saveResult = false;
    var dirty = true;

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => StatefulBuilder(
                        builder: (ctx, setState) => UnsavedChangesGuard(
                          hasUnsavedChanges: dirty,
                          onSave: () async {
                            saveCalled++;
                            return saveResult;
                          },
                          child: Scaffold(
                            appBar: AppBar(title: const Text('EDIT_PAGE')),
                            body: const Text('BODY'),
                          ),
                        ),
                      ),
                    ),
                  );
                },
                child: const Text('OPEN'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('OPEN'));
    await tester.pumpAndSettle();
    expect(find.text('EDIT_PAGE'), findsOneWidget);

    // 1. Back opens dialog; 继续编辑 keeps page open
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.text('有未保存的修改'), findsOneWidget);
    await tester.tap(find.text('继续编辑'));
    await tester.pumpAndSettle();
    expect(find.text('EDIT_PAGE'), findsOneWidget);

    // 2. 保存并退出 stays if onSave returns false (validation failure)
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存并退出'));
    await tester.pumpAndSettle();
    expect(saveCalled, 1);
    expect(find.text('EDIT_PAGE'), findsOneWidget);

    // 3. 保存并退出 pops when onSave returns true
    saveResult = true;
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存并退出'));
    await tester.pumpAndSettle();
    expect(saveCalled, 2);
    expect(find.text('OPEN'), findsOneWidget);

    // 4. Clean state pops immediately with no dialog
    dirty = false;
    await tester.tap(find.text('OPEN'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.text('有未保存的修改'), findsNothing);
    expect(find.text('OPEN'), findsOneWidget);
  });

  testWidgets('TemplateEditorPage guards unsaved edits and allows clean exit after viewing tabs',
      (tester) async {
    final t1 = Template(
      id: 't1',
      name: '入院记录',
      slots: const [
        TemplateSlot(key: 'cc', label: '主诉', type: SlotType.text),
      ],
    );
    final fakeRepo = _FakeTemplateRepo()..byId['t1'] = t1;

    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (ctx, _) => Scaffold(
            body: ElevatedButton(
              onPressed: () => ctx.push('/templates/t1/edit'),
              child: const Text('OPEN_TEMPLATE'),
            ),
          ),
        ),
        GoRoute(
          path: '/templates/:id/edit',
          builder: (_, s) =>
              TemplateEditorPage(templateId: s.pathParameters['id']),
        ),
      ],
    );

    final container = ProviderContainer(
      overrides: [
        settingsRepositoryProvider.overrideWithValue(MockSettingsRepo()),
        templateRepositoryProvider.overrideWithValue(fakeRepo),
        templatesProvider.overrideWith((_) => Stream.value([t1])),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await tester.pumpAndSettle();

    // Open, enter full-screen 输入流程 subpage (triggers block solidification), return, then exit: should NOT prompt
    await tester.tap(find.text('OPEN_TEMPLATE'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('输入流程'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.text('有未保存的修改'), findsNothing);
    expect(find.text('OPEN_TEMPLATE'), findsOneWidget);

    // Open again, edit template name, tap back -> prompt -> 保存并退出
    await tester.tap(find.text('OPEN_TEMPLATE'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '入院记录V2');
    await tester.pumpAndSettle();

    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.text('有未保存的修改'), findsOneWidget);
    await tester.tap(find.text('保存并退出'));
    await tester.pumpAndSettle();

    expect(fakeRepo.updated.length, 1);
    expect(fakeRepo.updated.single.name, '入院记录V2');
    expect(find.text('OPEN_TEMPLATE'), findsOneWidget);
  });

  testWidgets('ContentTemplateEditorPage and SlotEditorSheet guard unsaved edits',
      (tester) async {
    final t1 = Template(
      id: 't1',
      name: '入院记录',
      slots: const [
        TemplateSlot(key: 'cc', label: '主诉', type: SlotType.text),
      ],
    );
    final ct1 = ContentTemplate(
      id: 'ct1',
      structureTemplateId: 't1',
      name: '冠心病',
      slots: {'cc': const SlotContent(examples: ['胸痛'])},
    );
    final fakeRepo = _FakeTemplateRepo()..byId['t1'] = t1;
    final fakeCtRepo = _FakeContentTemplateRepo()..byId['ct1'] = ct1;

    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (ctx, _) => Scaffold(
            body: Column(
              children: [
                ElevatedButton(
                  onPressed: () => ctx.push('/templates/t1/content/ct1/edit'),
                  child: const Text('OPEN_CT'),
                ),
                ElevatedButton(
                  onPressed: () => SlotEditorSheet.show(
                    context: ctx,
                    existingSlots: t1.slots,
                    onSave: (_) {},
                  ),
                  child: const Text('OPEN_SLOT'),
                ),
              ],
            ),
          ),
        ),
        GoRoute(
          path: '/templates/:sid/content/:cid/edit',
          builder: (_, s) => ContentTemplateEditorPage(
            structureTemplateId: s.pathParameters['sid']!,
            contentTemplateId: s.pathParameters['cid']!,
          ),
        ),
      ],
    );

    final container = ProviderContainer(
      overrides: [
        settingsRepositoryProvider.overrideWithValue(MockSettingsRepo()),
        templateRepositoryProvider.overrideWithValue(fakeRepo),
        contentTemplateRepositoryProvider.overrideWithValue(fakeCtRepo),
        templatesProvider.overrideWith((_) => Stream.value([t1])),
        contentTemplatesProvider('t1').overrideWith((_) => Stream.value([ct1])),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await tester.pumpAndSettle();

    // 1. ContentTemplateEditorPage: edit name -> Back -> 放弃修改
    await tester.tap(find.text('OPEN_CT'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '冠心病改');
    await tester.pumpAndSettle();
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.text('有未保存的修改'), findsOneWidget);
    await tester.tap(find.text('放弃修改'));
    await tester.pumpAndSettle();
    expect(fakeCtRepo.updated, isEmpty);
    expect(find.text('OPEN_CT'), findsOneWidget);

    // 2. SlotEditorSheet: edit field name -> tap close X -> prompt -> 放弃修改
    await tester.tap(find.text('OPEN_SLOT'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '现病史');
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();
    expect(find.text('有未保存的修改'), findsOneWidget);
    await tester.tap(find.text('放弃修改'));
    await tester.pumpAndSettle();
    expect(find.text('添加新字段'), findsNothing);
  });
}
