import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:peipal/data/repositories/content_template_repository.dart';
import 'package:peipal/data/repositories/template_repository.dart';
import 'package:peipal/domain/models/content_template.dart';
import 'package:peipal/domain/models/template.dart';
import 'package:peipal/presentation/pages/templates/content_template_editor_page.dart';
import 'package:peipal/presentation/pages/templates/content_template_list_page.dart';
import 'package:peipal/presentation/pages/templates/docs_hub_page.dart';
import 'package:peipal/presentation/pages/templates/template_editor_page.dart';
import 'package:peipal/presentation/pages/templates/template_list_page.dart';
import 'package:peipal/providers/providers.dart';

import 'tutorial_test.dart' show MockSettingsRepo;

class _FakeTemplateRepo extends TemplateRepository {
  final List<Template> inserted = [];
  final List<String> deletedIds = [];
  final Map<String, Template> byId = {};

  @override
  Future<Template?> getById(String id) async => byId[id];

  @override
  Future<void> insert(Template template) async {
    inserted.add(template);
    byId[template.id] = template;
  }

  @override
  Future<void> delete(String id) async {
    deletedIds.add(id);
    byId.remove(id);
  }
}

class _FakeContentTemplateRepo extends ContentTemplateRepository {
  final Map<String, List<ContentTemplate>> byStructure = {};
  final Map<String, ContentTemplate> byId = {};
  final List<String> deletedIds = [];

  @override
  Future<List<ContentTemplate>> getByStructure(String structureTemplateId) async {
    return byStructure[structureTemplateId] ?? const [];
  }

  @override
  Future<ContentTemplate?> getById(String id) async => byId[id];

  @override
  Future<void> delete(String id) async {
    deletedIds.add(id);
    byId.remove(id);
  }
}

void main() {
  testWidgets(
    'DocsHubPage shows 文书一览 (expand/collapse all, 3-dot menu with 另存副本, slot-only count, 内容模板： prefix) above 文书管理 portals',
    (tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final t1 = Template(
        id: 't1',
        name: '门诊病历',
        slots: const [
          TemplateSlot(key: 'cc', label: '主诉', type: SlotType.text),
          TemplateSlot(key: 'dx', label: '诊断', type: SlotType.text),
        ],
      );
      final t2 = Template(
        id: 't2',
        name: '入院记录',
        slots: const [
          TemplateSlot(key: 'hpi', label: '现病史', type: SlotType.text),
        ],
      );

      final ct1 = ContentTemplate(
        id: 'ct1',
        structureTemplateId: 't1',
        name: '糖尿病',
        slots: {'cc': const SlotContent(examples: ['口渴多饮'])},
      );

      final router = GoRouter(
        routes: [
          GoRoute(path: '/', builder: (_, _) => const DocsHubPage()),
          GoRoute(
            path: '/templates/new',
            builder: (_, _) => const Scaffold(body: Text('TEMPLATE_NEW')),
          ),
          GoRoute(
            path: '/templates/:id/overview',
            builder: (_, s) => Scaffold(
              body: Text('TEMPLATE_OVERVIEW:${s.pathParameters['id']}'),
            ),
          ),
          GoRoute(
            path: '/templates/:id/edit',
            builder: (_, s) =>
                Scaffold(body: Text('TEMPLATE_EDIT:${s.pathParameters['id']}')),
          ),
          GoRoute(
            path: '/templates/:id/content/new',
            builder: (_, s) =>
                Scaffold(body: Text('CONTENT_NEW:${s.pathParameters['id']}')),
          ),
          GoRoute(
            path: '/templates/:sid/content/:cid/edit',
            builder: (_, s) => Scaffold(
              body: Text(
                'CONTENT_EDIT:${s.pathParameters['sid']}:${s.pathParameters['cid']}',
              ),
            ),
          ),
          GoRoute(
            path: '/templates',
            builder: (_, _) => const Scaffold(body: Text('TEMPLATES_LIST')),
          ),
          GoRoute(
            path: '/content-templates',
            builder: (_, _) => const Scaffold(body: Text('CONTENT_LIST')),
          ),
          GoRoute(
            path: '/diagnoses',
            builder: (_, _) => const Scaffold(body: Text('DIAGNOSES_PAGE')),
          ),
          GoRoute(
            path: '/hub',
            builder: (_, _) => const Scaffold(body: Text('HUB_PAGE')),
          ),
          GoRoute(
            path: '/typing-presets',
            builder: (_, _) => const Scaffold(body: Text('TYPING_PRESETS')),
          ),
          GoRoute(
            path: '/settings/backup',
            builder: (_, _) => const Scaffold(body: Text('BACKUP_PAGE')),
          ),
        ],
      );

      final fakeRepo = _FakeTemplateRepo();
      final fakeCtRepo = _FakeContentTemplateRepo()
        ..byStructure['t1'] = [ct1]
        ..byStructure['t2'] = [];
      final container = ProviderContainer(
        overrides: [
          settingsRepositoryProvider.overrideWithValue(MockSettingsRepo()),
          templateRepositoryProvider.overrideWithValue(fakeRepo),
          contentTemplateRepositoryProvider.overrideWithValue(fakeCtRepo),
          templatesProvider.overrideWith((_) => Stream.value([t1, t2])),
          contentTemplatesProvider('t1').overrideWith((_) => Stream.value([ct1])),
          contentTemplatesProvider('t2').overrideWith((_) => Stream.value([])),
          favoriteDiagnosesProvider.overrideWith((_) async => []),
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

      // 1. 顶部操作为「新建文书 + ⋮」（无裸下载图标），上半区为 3×2 文书管理快捷按钮，下半区为文书一览
      expect(find.byIcon(Icons.download), findsNothing);
      expect(find.text('新建文书'), findsOneWidget);
      expect(find.text('新建'), findsNothing);
      expect(find.text('文书管理'), findsOneWidget);
      expect(find.text('文书一览'), findsOneWidget);
      final manageY = tester.getTopLeft(find.text('文书管理')).dy;
      final row1Y = tester.getTopLeft(find.text('文书类型')).dy;
      final row1MidY = tester.getTopLeft(find.text('内容模板')).dy;
      final row1RightY = tester.getTopLeft(find.text('标准词条库')).dy;
      final row2Y = tester.getTopLeft(find.text('在线模板广场')).dy;
      final row2MidY = tester.getTopLeft(find.text('快捷动作预设')).dy;
      final row2RightY = tester.getTopLeft(find.text('导入与导出中心')).dy;
      final overviewY = tester.getTopLeft(find.text('文书一览')).dy;
      final docY = tester.getTopLeft(find.text('门诊病历')).dy;
      expect(manageY, lessThan(row1Y));
      expect(row1Y, row1MidY);
      expect(row1Y, row1RightY);
      expect(row1Y, lessThan(row2Y));
      expect(row2Y, row2MidY);
      expect(row2Y, row2RightY);
      expect(row2Y, lessThan(overviewY));
      expect(overviewY, lessThan(docY));

      // 2. 文书类型小字仅显示字段数量，不显示输入方案数；内容模板带「内容模板：」前缀且无已填比例
      expect(find.text('2 个字段'), findsOneWidget);
      expect(find.text('1 个字段'), findsOneWidget);
      expect(find.textContaining('套输入'), findsNothing);
      expect(find.text('内容模板：糖尿病'), findsOneWidget);
      expect(find.text('1/2'), findsNothing);
      expect(find.text('新建内容模板'), findsOneWidget);

      // 3. AppBar 右上角 1 个 ⋮ + 2 张文书类型卡片 + 1 条内容模板子行均有三点菜单按钮，且卡片/子行 ⋮ 水平居中对齐
      expect(find.byIcon(Icons.more_vert), findsNWidgets(4));
      expect(find.byIcon(Icons.add_circle_outline), findsNothing);
      final appBarMore = find.descendant(
        of: find.byType(AppBar),
        matching: find.byIcon(Icons.more_vert),
      );
      final bodyMores = find.descendant(
        of: find.byType(ListView),
        matching: find.byIcon(Icons.more_vert),
      );
      expect(appBarMore, findsOneWidget);
      expect(bodyMores, findsNWidgets(3));
      final moreCenterX = tester.getCenter(bodyMores.first).dx;
      final subMoreCenterX = tester.getCenter(bodyMores.at(1)).dx;
      expect(subMoreCenterX, moreCenterX);

      // 3b. 顶栏 ⋮ 菜单包含导入模板与快捷跳转
      await tester.tap(appBarMore);
      await tester.pumpAndSettle();
      expect(find.text('导入模板'), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      // 4. 一键全部折叠 / 全部展开
      expect(find.text('全部折叠'), findsOneWidget);
      await tester.tap(find.text('全部折叠'));
      await tester.pumpAndSettle();
      expect(find.text('内容模板：糖尿病'), findsNothing);
      expect(find.text('全部展开'), findsOneWidget);

      await tester.tap(find.text('全部展开'));
      await tester.pumpAndSettle();
      expect(find.text('内容模板：糖尿病'), findsOneWidget);
      expect(find.text('全部折叠'), findsOneWidget);

      // 5. 三点菜单复用统一底部菜单并执行「另存副本」
      await tester.tap(bodyMores.first);
      await tester.pumpAndSettle();
      expect(find.text('另存副本'), findsOneWidget);
      expect(find.text('分享模板'), findsOneWidget);
      expect(find.byIcon(Icons.share_outlined), findsOneWidget);
      expect(find.text('发布到广场'), findsOneWidget);
      expect(find.text('删除文书类型'), findsOneWidget);

      await tester.tap(find.text('另存副本'));
      await tester.pumpAndSettle();
      expect(find.text('另存副本'), findsOneWidget);
      await tester.tap(find.text('另存'));
      await tester.pumpAndSettle();
      expect(fakeRepo.inserted.length, 1);
      expect(fakeRepo.inserted.single.id, isNot(t1.id));
      expect(fakeRepo.inserted.single.name, '门诊病历（副本）');
      expect(fakeRepo.inserted.single.slots.length, 2);

      // 5b. 在小屏上删除文书类型不被裁切且可正常完成删除
      await tester.tap(bodyMores.first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('删除文书类型'));
      await tester.pumpAndSettle();
      expect(find.text('确认删除'), findsOneWidget);
      expect(find.textContaining('1 份内容模板'), findsOneWidget);
      await tester.tap(find.text('删除'));
      await tester.pumpAndSettle();
      expect(fakeRepo.deletedIds, ['t1']);
      await tester.pump(const Duration(seconds: 3));

      // 6. 去掉废话副标题，保留全部 6 个入口
      expect(find.text('字段定义、解析流程与打字方案'), findsNothing);
      expect(find.text('档案袋式范例库与各字段写作示范'), findsNothing);
      expect(find.text('文书类型'), findsOneWidget);
      expect(find.text('内容模板'), findsOneWidget);
      expect(find.text('标准词条库'), findsOneWidget);
      expect(find.text('在线模板广场'), findsOneWidget);
      expect(find.text('快捷动作预设'), findsOneWidget);
      expect(find.text('导入与导出中心'), findsOneWidget);

      // 7. 点击下属内容模板直接进入编辑
      await tester.tap(find.text('内容模板：糖尿病'));
      await tester.pumpAndSettle();
      expect(find.text('CONTENT_EDIT:t1:ct1'), findsOneWidget);

      // 8. 返回后点击文书类型先进入预览页
      router.pop();
      await tester.pumpAndSettle();
      await tester.tap(find.text('门诊病历'));
      await tester.pumpAndSettle();
      expect(find.text('TEMPLATE_OVERVIEW:t1'), findsOneWidget);
    },
  );

  testWidgets(
    'ContentTemplateListPage omits filledSlotCount subtitle fluff under each content template',
    (tester) async {
      final t1 = Template(
        id: 't1',
        name: '门诊病历',
        slots: const [
          TemplateSlot(key: 'cc', label: '主诉', type: SlotType.text),
          TemplateSlot(key: 'dx', label: '诊断', type: SlotType.text),
        ],
      );
      final ct1 = ContentTemplate(
        id: 'ct1',
        structureTemplateId: 't1',
        name: '糖尿病',
        slots: {'cc': const SlotContent(examples: ['口渴多饮'])},
      );

      final container = ProviderContainer(
        overrides: [
          settingsRepositoryProvider.overrideWithValue(MockSettingsRepo()),
          templatesProvider.overrideWith((_) => Stream.value([t1])),
          contentTemplatesProvider('t1').overrideWith((_) => Stream.value([ct1])),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: ContentTemplateListPage()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('糖尿病'), findsOneWidget);
      expect(find.textContaining('已填入范例'), findsNothing);
      expect(find.text('新建'), findsOneWidget);
      expect(find.byIcon(Icons.download), findsNothing);
      expect(find.byType(FloatingActionButton), findsNothing);

      // 内容模板列表中，文书类型分组头与内容模板行的 ⋮ 均包含「查看文书类型」
      final listMores = find.descendant(
        of: find.byType(ListView),
        matching: find.byIcon(Icons.more_vert),
      );
      expect(listMores, findsNWidgets(2));
      await tester.tap(listMores.first);
      await tester.pumpAndSettle();
      expect(find.text('查看文书类型'), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      await tester.tap(listMores.last);
      await tester.pumpAndSettle();
      expect(find.text('查看文书类型'), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: TemplateListPage()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('新建'), findsOneWidget);
      expect(find.text('新建文书类型'), findsOneWidget);
      expect(find.byIcon(Icons.download), findsNothing);
      expect(find.byType(FloatingActionButton), findsNothing);
    },
  );

  testWidgets(
    'TemplateEditorPage and ContentTemplateEditorPage unify AppBar (保存 + ⋮) and support deletion',
    (tester) async {
      tester.view.physicalSize = const Size(375, 667);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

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
        name: '冠心病模板',
        slots: {'cc': const SlotContent(examples: ['胸痛3小时'])},
      );

      final fakeRepo = _FakeTemplateRepo()..byId['t1'] = t1;
      final fakeCtRepo = _FakeContentTemplateRepo()
        ..byId['ct1'] = ct1
        ..byStructure['t1'] = [ct1];

      final router = GoRouter(
        initialLocation: '/templates/t1/edit',
        routes: [
          GoRoute(path: '/', builder: (_, _) => const Scaffold(body: Text('HOME'))),
          GoRoute(
            path: '/templates/:id/overview',
            builder: (_, s) => Scaffold(
              body: Text('TEMPLATE_OVERVIEW:${s.pathParameters['id']}'),
            ),
          ),
          GoRoute(
            path: '/templates/:id/edit',
            builder: (_, s) => TemplateEditorPage(templateId: s.pathParameters['id']),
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

      // 1. TemplateEditorPage: AppBar has 保存 + ⋮, no standalone cloud_upload
      expect(find.text('保存'), findsOneWidget);
      expect(find.byIcon(Icons.more_vert), findsOneWidget);
      expect(find.byIcon(Icons.cloud_upload_outlined), findsNothing);

      // Open ⋮ menu on small screen (375x667) and verify 删除文书类型 is tappable
      await tester.tap(find.byIcon(Icons.more_vert));
      await tester.pumpAndSettle();
      expect(find.text('删除文书类型'), findsOneWidget);
      await tester.tap(find.text('删除文书类型'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('删除'));
      await tester.pumpAndSettle();
      expect(fakeRepo.deletedIds, ['t1']);

      // 2. ContentTemplateEditorPage: AppBar has 保存 + ⋮, no standalone cloud_upload or 另存为
      router.go('/templates/t1/content/ct1/edit');
      fakeRepo.byId['t1'] = t1;
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(find.text('保存'), findsOneWidget);
      expect(find.text('另存为'), findsNothing);
      expect(find.byIcon(Icons.cloud_upload_outlined), findsNothing);
      expect(find.byIcon(Icons.more_vert), findsOneWidget);

      await tester.tap(find.byIcon(Icons.more_vert));
      await tester.pumpAndSettle();
      expect(find.text('另存副本'), findsOneWidget);
      expect(find.text('分享模板'), findsOneWidget);
      expect(find.byIcon(Icons.share_outlined), findsOneWidget);
      expect(find.text('发布到广场'), findsOneWidget);
      expect(find.text('删除内容模板'), findsOneWidget);
      await tester.tap(find.text('删除内容模板'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('删除'));
      await tester.pumpAndSettle();
      expect(fakeCtRepo.deletedIds, ['ct1']);
      await tester.pump(const Duration(seconds: 3));
    },
  );
}
