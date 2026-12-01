import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:peipal/data/repositories/content_template_repository.dart';
import 'package:peipal/data/repositories/message_repository.dart';
import 'package:peipal/data/repositories/template_repository.dart';
import 'package:peipal/data/services/compliance/storefront_compliance.dart';
import 'package:peipal/domain/models/content_template.dart';
import 'package:peipal/domain/models/llm_provider.dart';
import 'package:peipal/domain/models/message.dart';
import 'package:peipal/domain/models/template.dart';
import 'package:peipal/presentation/pages/settings/quick_generation_settings_page.dart';
import 'package:peipal/presentation/widgets/chat/quick_generation_bar.dart';
import 'package:peipal/presentation/widgets/chat/record_generation_wizard_sheet.dart';
import 'package:peipal/providers/providers.dart';
import 'package:peipal/providers/quick_generation_presets_provider.dart';
import 'package:peipal/providers/storefront_compliance_provider.dart';

import 'tutorial_test.dart' show MockSettingsRepo;

class _FakeTemplateRepo extends TemplateRepository {
  final List<Template> items;
  _FakeTemplateRepo(this.items);

  @override
  Future<List<Template>> getAll() async => items;
}

class _FakeContentTemplateRepo extends ContentTemplateRepository {
  final Map<String, List<ContentTemplate>> byStructure;
  _FakeContentTemplateRepo(this.byStructure);

  @override
  Future<List<ContentTemplate>> getByStructure(String structureTemplateId) async =>
      byStructure[structureTemplateId] ?? const [];
}

class _FakeMessageRepo extends MessageRepository {
  final List<Message> msgs;
  _FakeMessageRepo(this.msgs);

  @override
  Future<List<Message>> getAllChronological(String patientId) async => msgs;
}

void main() {
  final t1 = Template(
    id: 't1',
    name: '门诊病历',
    slots: const [
      TemplateSlot(key: 'cc', label: '主诉', type: SlotType.text),
      TemplateSlot(key: 'hpi', label: '现病史', type: SlotType.text),
      TemplateSlot(key: 'dx', label: '诊断', type: SlotType.text),
    ],
  );
  final t2 = Template(
    id: 't2',
    name: '入院记录',
    slots: const [
      TemplateSlot(key: 'adm', label: '入院情况', type: SlotType.text),
      TemplateSlot(key: 'plan', label: '诊疗计划', type: SlotType.text),
    ],
  );
  final ct1 = ContentTemplate(
    id: 'ct1',
    structureTemplateId: 't1',
    name: '糖尿病',
  );

  test('同文书同模板但不同字段应区分展示字段数量', () {
    final full = QuickGenerationPreset.create(
      template: t1,
      contentTemplate: ct1,
      allMaterials: true,
      selectAllSlots: true,
      selectedSlotKeys: const ['cc', 'hpi', 'dx'],
    );
    final partial = QuickGenerationPreset.create(
      template: t1,
      contentTemplate: ct1,
      allMaterials: true,
      selectAllSlots: false,
      selectedSlotKeys: const ['cc', 'dx'],
    );

    expect(
      full.displayTitle(liveTemplate: t1, liveContentTemplate: ct1),
      '门诊病历 · 糖尿病 · 全3字段',
    );
    expect(
      partial.displayTitle(liveTemplate: t1, liveContentTemplate: ct1),
      '门诊病历 · 糖尿病 · 2/3字段',
    );
  });

  test('pinFromRecent 会在置顶区多出一份且保留最近区，删除置顶不影响最近区', () async {
    final repo = MockSettingsRepo();
    final container = ProviderContainer(
      overrides: [settingsRepositoryProvider.overrideWithValue(repo)],
    );
    addTearDown(container.dispose);

    final notifier = container.read(quickGenerationPresetsProvider.notifier);
    await notifier.ensureLoaded();

    await notifier.recordUsage(
      template: t1,
      contentTemplate: ct1,
      allMaterials: true,
      selectedSlotKeys: const {'cc', 'hpi', 'dx'},
    );

    final recentItem = container.read(quickGenerationPresetsProvider).single;
    expect(recentItem.isPinned, isFalse);

    // 收藏/Pin 后：置顶区多 1 份，最近区仍保留原记录
    expect(await notifier.pinFromRecent(recentItem.id), isTrue);
    final afterPin = container.read(quickGenerationPresetsProvider);
    expect(afterPin.where((p) => p.isPinned).length, 1);
    expect(afterPin.where((p) => !p.isPinned).length, 1);

    // 重复点同一个配置的 Pin 不重复生成两份
    expect(await notifier.pinFromRecent(recentItem.id), isFalse);

    // 删除置顶区的副本：只删上面那份，下面最近记录依然保留
    final pinnedItem = afterPin.firstWhere((p) => p.isPinned);
    await notifier.deletePreset(pinnedItem.id);
    final afterDeletePinned = container.read(quickGenerationPresetsProvider);
    expect(afterDeletePinned.where((p) => p.isPinned), isEmpty);
    expect(afterDeletePinned.where((p) => !p.isPinned).length, 1);
  });

  test('QuickGenerationPresetsNotifier 持久化、LRU 去重淘汰与 Pin 置顶保护', () async {
    final repo = MockSettingsRepo();
    final container = ProviderContainer(
      overrides: [settingsRepositoryProvider.overrideWithValue(repo)],
    );
    addTearDown(container.dispose);

    final notifier = container.read(quickGenerationPresetsProvider.notifier);
    await notifier.ensureLoaded();

    await notifier.addPinnedPreset(
      template: t1,
      contentTemplate: ct1,
      allMaterials: true,
      customTitle: '糖随访',
    );

    for (var i = 0; i < 6; i++) {
      final tmpl = Template(
        id: 'extra_$i',
        name: '文书_$i',
        slots: const [TemplateSlot(key: 's1', label: '字段', type: SlotType.text)],
      );
      await notifier.recordUsage(
        template: tmpl,
        contentTemplate: null,
        allMaterials: true,
        selectedSlotKeys: const {'s1'},
      );
    }

    final list = container.read(quickGenerationPresetsProvider);
    expect(list.first.isPinned, isTrue);
    expect(list.first.customTitle, '糖随访');
    expect(list.where((p) => !p.isPinned).length, 5);
    expect(list.any((p) => p.templateId == 'extra_0'), isFalse);
    expect(list.any((p) => p.templateId == 'extra_5'), isTrue);

    final reloaded = ProviderContainer(
      overrides: [settingsRepositoryProvider.overrideWithValue(repo)],
    );
    addTearDown(reloaded.dispose);
    final loadedList = await reloaded
        .read(quickGenerationPresetsProvider.notifier)
        .ensureLoaded();
    expect(loadedList.length, 6);
    expect(loadedList.first.customTitle, '糖随访');
  });

  test('QuickGenerationPreset 解析兼容新字段与已删除内容模板回退', () {
    final pAll = QuickGenerationPreset.create(
      template: t1,
      contentTemplate: ContentTemplate(
        id: 'deleted_ct',
        structureTemplateId: 't1',
        name: '已删范例',
      ),
      allMaterials: false,
      selectAllSlots: true,
      selectedSlotKeys: const ['cc', 'hpi', 'dx'],
    );
    final t1WithExtra = t1.copyWith(slots: [
      ...t1.slots,
      const TemplateSlot(key: 'rx', label: '处方', type: SlotType.text),
    ]);

    final resolved = pAll.resolve(
      templates: [t1WithExtra],
      contentTemplatesByStructure: {'t1': [ct1]},
      hasPastRecords: false,
    );
    expect(resolved, isNotNull);
    expect(resolved!.contentTemplate, isNull);
    expect(resolved.allMaterials, isTrue);
    expect(resolved.selectedSlotKeys, {'cc', 'hpi', 'dx', 'rx'});
  });

  testWidgets(
    '3 步向导：第 1 步含最近生成+设置按钮并就地展开字段，点胶囊直达第 3 步且总览干净，可回退修改',
    (tester) async {
      tester.view.physicalSize = const Size(420, 860);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final repo = MockSettingsRepo();
      final preseeded = QuickGenerationPreset.create(
        template: t2,
        contentTemplate: null,
        allMaterials: true,
        selectAllSlots: true,
        selectedSlotKeys: const ['adm', 'plan'],
        isPinned: true,
      );
      repo.data[kRecentGenerationPresetsKey] =
          QuickGenerationPreset.encodeList([preseeded]);

      final container = ProviderContainer(
        overrides: [
          settingsRepositoryProvider.overrideWithValue(repo),
          templateRepositoryProvider.overrideWithValue(_FakeTemplateRepo([t1, t2])),
          contentTemplateRepositoryProvider.overrideWithValue(
            _FakeContentTemplateRepo({'t1': [ct1]}),
          ),
          messageRepositoryProvider.overrideWithValue(_FakeMessageRepo(const [])),
          templatesProvider.overrideWith((_) => Stream.value([t1, t2])),
          contentTemplatesProvider('t1').overrideWith((_) => Stream.value([ct1])),
          contentTemplatesProvider('t2').overrideWith((_) => Stream.value([])),
        ],
      );
      addTearDown(container.dispose);

      await container.read(quickGenerationPresetsProvider.notifier).ensureLoaded();

      GenerationWizardResult? wizardResult;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (ctx) => Center(
                  child: FilledButton(
                    onPressed: () async {
                      wizardResult = await showDialog<GenerationWizardResult>(
                        context: ctx,
                        builder: (_) =>
                            const RecordGenerationWizardSheet(patientId: 'p1'),
                      );
                    },
                    child: const Text('OPEN_WIZARD'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('OPEN_WIZARD'));
      await tester.pumpAndSettle();

      expect(find.text('第 1 / 3 步'), findsOneWidget);
      expect(find.text('最近生成'), findsOneWidget);
      expect(find.text('设置'), findsOneWidget);
      expect(find.text('入院记录'), findsNWidgets(2)); // 1 个在快捷胶囊，1 个在下方模板列表
      expect(find.text('无模板 · 全2字段'), findsOneWidget);
      expect(find.text('点选直达最后一步'), findsNothing);
      expect(find.byIcon(Icons.push_pin), findsNothing);

      // 向导内两行布局：标题+设置在上，胶囊在下一行
      final wizardHeaderY = tester.getCenter(find.text('最近生成')).dy;
      final wizardSettingsY = tester.getCenter(find.text('设置')).dy;
      final wizardCapsuleY = tester.getCenter(find.text('无模板 · 全2字段')).dy;
      expect((wizardHeaderY - wizardSettingsY).abs(), lessThan(6));
      expect(wizardCapsuleY, greaterThan(wizardHeaderY + 12));

      // 初始不默认选中任何文书类型，所有卡片折叠
      expect(find.text('主诉'), findsNothing);
      expect(find.text('现病史'), findsNothing);
      expect(find.text('诊断'), findsNothing);
      expect(find.text('入院情况'), findsNothing);

      // 点击「门诊病历」展开字段勾选
      await tester.tap(find.text('门诊病历'));
      await tester.pumpAndSettle();
      expect(find.text('主诉'), findsOneWidget);
      expect(find.text('现病史'), findsOneWidget);
      expect(find.text('诊断'), findsOneWidget);

      await tester.tap(find.text('全不选'));
      await tester.pumpAndSettle();
      expect(find.text('3 个字段（已选 0/3）'), findsOneWidget);
      await tester.tap(find.text('全选'));
      await tester.pumpAndSettle();
      expect(find.text('3 个字段（已选 3/3）'), findsOneWidget);

      // 再次点击「门诊病历」取消选中并收起
      await tester.tap(find.text('门诊病历'));
      await tester.pumpAndSettle();
      expect(find.text('主诉'), findsNothing);

      // 点快捷胶囊直达第 3 步
      await tester.tap(find.text('无模板 · 全2字段'));
      await tester.pumpAndSettle();

      expect(find.text('第 3 / 3 步'), findsOneWidget);
      expect(find.text('生成总览'), findsOneWidget);
      expect(find.text('点顶部站点可回退修改'), findsNothing);
      expect(find.text('入院记录（2/2 个字段）'), findsOneWidget);
      expect(find.text('不使用内容模板'), findsOneWidget);

      await tester.tap(find.text('上一步'));
      await tester.pumpAndSettle();
      expect(find.text('第 2 / 3 步'), findsOneWidget);

      await tester.tap(find.text('类型与字段'));
      await tester.pumpAndSettle();
      expect(find.text('第 1 / 3 步'), findsOneWidget);

      await tester.tap(find.text('生成要求'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('开始生成 (2)'));
      await tester.pumpAndSettle();

      expect(wizardResult, isNotNull);
      expect(wizardResult!.template.id, 't2');
      expect(wizardResult!.selectedSlotKeys, {'adm', 'plan'});
    },
  );

  testWidgets(
    'QuickGenerationBar 单行显示字段数量；设置页置顶区仅有排序与删除，最近区仅有收藏按钮且 Pin 保留最近记录',
    (tester) async {
      final repo = MockSettingsRepo();
      final preset = QuickGenerationPreset.create(
        template: t1,
        contentTemplate: ct1,
        allMaterials: true,
        selectAllSlots: false,
        selectedSlotKeys: const ['cc', 'dx'],
      );
      repo.data[kRecentGenerationPresetsKey] =
          QuickGenerationPreset.encodeList([preset]);

      final container = ProviderContainer(
        overrides: [
          settingsRepositoryProvider.overrideWithValue(repo),
          templatesProvider.overrideWith((_) => Stream.value([t1, t2])),
          contentTemplatesProvider('t1').overrideWith((_) => Stream.value([ct1])),
        ],
      );
      addTearDown(container.dispose);

      await container.read(quickGenerationPresetsProvider.notifier).ensureLoaded();
      await container.read(chatQuickPresetsEnabledProvider.notifier).ensureLoaded();

      var closed = false;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            home: Scaffold(
              body: QuickGenerationBar(
                onClose: () => closed = true,
                onSelectPreset: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('最近生成'), findsOneWidget);
      expect(find.text('门诊病历'), findsOneWidget);
      expect(find.text('糖尿病 · 2/3字段'), findsOneWidget);
      expect(find.byIcon(Icons.push_pin), findsNothing);
      expect(find.text('点选直达最后一步'), findsNothing);

      // 胶囊内部上下两行展示：文书名在上、模板与字段数在下
      final capsuleTitleY = tester.getCenter(find.text('门诊病历')).dy;
      final capsuleSubY = tester.getCenter(find.text('糖尿病 · 2/3字段')).dy;
      expect(capsuleTitleY, lessThan(capsuleSubY));

      final labelCenterY = tester.getCenter(find.text('最近生成')).dy;
      final capsuleCenterY = (capsuleTitleY + capsuleSubY) / 2;
      final closeCenterY = tester.getCenter(find.byIcon(Icons.close)).dy;
      expect((labelCenterY - capsuleCenterY).abs(), lessThan(4));
      expect((closeCenterY - capsuleCenterY).abs(), lessThan(4));
      final barHeight = tester.getSize(find.byType(QuickGenerationBar)).height;
      expect(barHeight, greaterThanOrEqualTo(46));
      expect(barHeight, lessThanOrEqualTo(66));

      await tester.tap(find.byIcon(Icons.close));
      expect(closed, isTrue);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: QuickGenerationSettingsPage()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('文书快捷生成管理'), findsOneWidget);
      expect(find.byIcon(Icons.bolt_outlined), findsNothing);
      expect(find.text('置顶管理'), findsOneWidget);
      expect(find.text('暂无置顶'), findsOneWidget);
      expect(find.text('门诊病历 · 糖尿病 · 2/3字段'), findsOneWidget);

      // 最近区只有 1 个收藏/Pin 按钮，点 Pin 后置顶区多出一份且最近区仍在
      await tester.tap(find.byIcon(Icons.push_pin_outlined));
      await tester.pumpAndSettle();
      expect(find.text('暂无置顶'), findsNothing);
      expect(find.text('门诊病历 · 糖尿病 · 2/3字段'), findsNWidgets(2));
      expect(find.text('暂无最近生成记录'), findsNothing);

      // 置顶区有排序(↑/↓)和删除按钮，无独立重命名按钮；删除后只删置顶区那份
      expect(find.byIcon(Icons.keyboard_arrow_up), findsOneWidget);
      expect(find.byIcon(Icons.keyboard_arrow_down), findsOneWidget);
      expect(find.byIcon(Icons.edit_outlined), findsNothing);

      await tester.tap(find.byIcon(Icons.delete_outline));
      await tester.pumpAndSettle();
      expect(find.text('暂无置顶'), findsOneWidget);
      expect(find.text('门诊病历 · 糖尿病 · 2/3字段'), findsOneWidget);

      await tester.tap(find.text('输入框上方显示最近生成'));
      await tester.pumpAndSettle();
      expect(container.read(chatQuickPresetsEnabledProvider), isFalse);
      expect(repo.data[kChatQuickPresetsEnabledKey], 'false');

      // 消耗 AppToast 的 2.2s 自动消失计时器，避免结束时 pending timer 断言失败
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    '3 步向导顶部地铁站标签在大字体 (1.6x) 与窄屏 (360px) 下完整显示不截断也不溢出',
    (tester) async {
      tester.view.physicalSize = const Size(360, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final repo = MockSettingsRepo();
      final container = ProviderContainer(
        overrides: [
          settingsRepositoryProvider.overrideWithValue(repo),
          templateRepositoryProvider.overrideWithValue(_FakeTemplateRepo([t1, t2])),
          contentTemplateRepositoryProvider
              .overrideWithValue(_FakeContentTemplateRepo({'t1': [ct1]})),
          messageRepositoryProvider.overrideWithValue(_FakeMessageRepo(const [])),
          templatesProvider.overrideWith((_) => Stream.value([t1, t2])),
          contentTemplatesProvider('t1').overrideWith((_) => Stream.value([ct1])),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(1.6)),
            child: MaterialApp(
              home: Scaffold(
                body: RecordGenerationWizardSheet(patientId: 'p1'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final stepLabelRect = tester.getRect(find.text('类型与字段').last);
      final fittedBoxRect = tester.getRect(
        find.ancestor(
          of: find.text('类型与字段').last,
          matching: find.byType(FittedBox),
        ),
      );
      expect(stepLabelRect.width, greaterThan(0));
      expect(fittedBoxRect.width, greaterThanOrEqualTo(stepLabelRect.width - 1));
      expect(find.text('内容模板'), findsOneWidget);
      expect(find.text('生成要求'), findsOneWidget);
    },
  );

  testWidgets(
    '向导第 2 步选中内容模板后展开固定上限纵向预览并支持查看全文弹窗',
    (tester) async {
      tester.view.physicalSize = const Size(420, 860);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final richCt = ContentTemplate(
        id: 'ct_rich',
        structureTemplateId: 't1',
        name: '内分泌专科规范',
        globalGuidance: '客观简洁记录病程，禁止杜撰实验室指标。',
        fullExample: '主诉：口渴多饮3年。\n现病史：规范控糖后复诊。',
        slots: {
          'cc': const SlotContent(
            guidance: '简明扼要写主要不适及持续时间',
            examples: ['口渴、多饮、多尿3年，加重1周'],
          ),
          'hpi': const SlotContent(
            guidance: '按起病诱因、诊治经过顺序描述',
            examples: ['3年前体检发现空腹血糖升高...', '第二条示范病史'],
          ),
          'dx': const SlotContent(
            guidance: '优先匹配 \uFFFC[CATALOG:diagnosis:内分泌]\uFFFC 词库标准诊断名',
            examples: ['2型糖尿病'],
          ),
        },
      );
      final emptyCt = ContentTemplate(
        id: 'ct_empty',
        structureTemplateId: 't1',
        name: '空白内容模板',
      );

      final repo = MockSettingsRepo();
      final container = ProviderContainer(
        overrides: [
          settingsRepositoryProvider.overrideWithValue(repo),
          templateRepositoryProvider.overrideWithValue(_FakeTemplateRepo([t1])),
          contentTemplateRepositoryProvider.overrideWithValue(
            _FakeContentTemplateRepo({'t1': [richCt, emptyCt]}),
          ),
          messageRepositoryProvider.overrideWithValue(_FakeMessageRepo(const [])),
          templatesProvider.overrideWith((_) => Stream.value([t1])),
          contentTemplatesProvider('t1')
              .overrideWith((_) => Stream.value([richCt, emptyCt])),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            home: Scaffold(
              body: RecordGenerationWizardSheet(patientId: 'p1'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 第 1 步选「门诊病历」并进入第 2 步
      await tester.tap(find.text('门诊病历'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('下一步'));
      await tester.pumpAndSettle();

      expect(find.text('第 2 / 3 步'), findsOneWidget);
      expect(find.text('内容预览'), findsNothing);
      expect(find.text('2条范例'), findsNothing);
      expect(find.text('查看全文'), findsOneWidget);
      expect(find.text('空白内容模板'), findsOneWidget);

      // 「查看全文」并入模板名称同一行，不单独占行
      final tplTitleY = tester.getCenter(find.text('内分泌专科规范')).dy;
      final fullTextBtnY = tester.getCenter(find.text('查看全文')).dy;
      expect((tplTitleY - fullTextBtnY).abs(), lessThan(4));

      // 示例文本在前、撰写要求在后，字体大小与灰阶一致，词库标记转换干净
      final exFinder = find.text('示例文本：口渴、多饮、多尿3年，加重1周');
      final gdFinder = find.text('撰写要求：简明扼要写主要不适及持续时间');
      expect(exFinder, findsOneWidget);
      expect(gdFinder, findsOneWidget);
      expect(tester.getTopLeft(exFinder).dy, lessThan(tester.getTopLeft(gdFinder).dy));
      final exStyle = tester.widget<Text>(exFinder).style!;
      final gdStyle = tester.widget<Text>(gdFinder).style!;
      expect(exStyle.fontSize, gdStyle.fontSize);
      expect(exStyle.color, gdStyle.color);
      expect(tester.widget<Text>(exFinder).maxLines, 3);
      expect(tester.widget<Text>(gdFinder).maxLines, 3);
      expect(find.textContaining('\uFFFC'), findsNothing);

      // 约 1/3 屏高纵向预览区内向下滚动可看到其余字段与整体规范
      await tester.drag(gdFinder, const Offset(0, -160));
      await tester.pumpAndSettle();
      expect(find.text('撰写要求：优先匹配 @内分泌诊断 词库标准诊断名'), findsOneWidget);

      // 点击「查看全文」弹出全文弹窗
      await tester.tap(find.text('查看全文'));
      await tester.pumpAndSettle();
      expect(find.text('示例文本 2：第二条示范病史'), findsOneWidget);
      expect(find.text('关闭'), findsOneWidget);

      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();

      // 再次点击已选中的「内分泌专科规范」可取消选择并收起展开预览
      await tester.tap(find.text('内分泌专科规范'));
      await tester.pumpAndSettle();
      expect(find.text('查看全文'), findsNothing);
      expect(find.text('撰写要求：优先匹配 @内分泌诊断 词库标准诊断名'), findsNothing);

      // 重新点选后恢复展开
      await tester.tap(find.text('内分泌专科规范'));
      await tester.pumpAndSettle();
      expect(find.text('查看全文'), findsOneWidget);

      // 切换为空白内容模板，提示无内容且收起预览区
      await tester.tap(find.text('空白内容模板'));
      await tester.pumpAndSettle();
      expect(find.text('该模板暂未填写规范或范例'), findsOneWidget);
      expect(find.text('查看全文'), findsNothing);
    },
  );

  test(
    '不同推理强度配置在最近生成与置顶管理中各自独立记录、序列化并支持兼容性解析',
    () async {
      final repo = MockSettingsRepo();
      final container = ProviderContainer(
        overrides: [settingsRepositoryProvider.overrideWithValue(repo)],
      );
      addTearDown(container.dispose);

      final notifier = container.read(quickGenerationPresetsProvider.notifier);
      await notifier.ensureLoaded();

      await notifier.recordUsage(
        template: t1,
        contentTemplate: ct1,
        allMaterials: true,
        selectedSlotKeys: const {'cc', 'hpi', 'dx'},
        reasoningEffort: 'high',
      );
      await notifier.recordUsage(
        template: t1,
        contentTemplate: ct1,
        allMaterials: true,
        selectedSlotKeys: const {'cc', 'hpi', 'dx'},
        reasoningEffort: 'max',
      );
      await notifier.recordUsage(
        template: t1,
        contentTemplate: ct1,
        allMaterials: true,
        selectedSlotKeys: const {'cc', 'hpi', 'dx'},
        reasoningEffort: '',
      );

      final recents = container.read(quickGenerationPresetsProvider);
      expect(recents, hasLength(3));
      expect(
        recents.map((p) => p.displayTitle(liveTemplate: t1, liveContentTemplate: ct1)),
        containsAll([
          '门诊病历 · 糖尿病 · 全3字段 · 推理高',
          '门诊病历 · 糖尿病 · 全3字段 · 推理最高',
          '门诊病历 · 糖尿病 · 全3字段 · 推理默认',
        ]),
      );

      // Pin 其中带有 reasoningEffort = 'max' 的记录，置顶副本保留该推理强度；胶囊文案不显示推理强度
      final maxPreset = recents.firstWhere((p) => p.reasoningEffort == 'max');
      expect(
        maxPreset.capsuleSubtitle(liveTemplate: t1, liveContentTemplate: ct1),
        '糖尿病 · 全3字段',
      );
      expect(await notifier.pinFromRecent(maxPreset.id), isTrue);

      final decoded = QuickGenerationPreset.decodeList(
        repo.data[kRecentGenerationPresetsKey],
      );
      final pinnedCopy = decoded.firstWhere((p) => p.isPinned);
      expect(pinnedCopy.reasoningEffort, 'max');
      expect(
        decoded.firstWhere((p) => !p.isPinned && p.reasoningEffort == '').reasoningEffort,
        '',
      );

      // 解析时若当前模型支持则恢复 'max'，若模型不支持（如列表不含 'max'）则回落默认
      final resolvedOk = pinnedCopy.resolve(
        templates: [t1],
        contentTemplatesByStructure: {'t1': [ct1]},
        hasPastRecords: false,
        supportedReasoningEfforts: const ['', 'low', 'high', 'max'],
        defaultReasoningEffort: 'high',
      );
      expect(resolvedOk!.reasoningEffort, 'max');

      final resolvedFallback = pinnedCopy.resolve(
        templates: [t1],
        contentTemplatesByStructure: {'t1': [ct1]},
        hasPastRecords: false,
        supportedReasoningEfforts: const ['', 'low', 'high'],
        defaultReasoningEffort: 'high',
      );
      expect(resolvedFallback!.reasoningEffort, 'high');
    },
  );

  testWidgets(
    '向导第 3 步可选推理强度（中国大陆 iOS 隐藏），快捷复用到第 3 步还原推理强度并在设置页可添加带推理强度的置顶',
    (tester) async {
      tester.view.physicalSize = const Size(420, 880);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      FlutterSecureStorage.setMockInitialValues({});
      final repo = MockSettingsRepo();
      final preseeded = QuickGenerationPreset.create(
        template: t2,
        contentTemplate: null,
        allMaterials: true,
        selectAllSlots: true,
        selectedSlotKeys: const ['adm', 'plan'],
        reasoningEffort: 'low',
        isPinned: true,
      );
      repo.data[kRecentGenerationPresetsKey] =
          QuickGenerationPreset.encodeList([preseeded]);

      final container = ProviderContainer(
        overrides: [
          secureStorageProvider.overrideWithValue(const FlutterSecureStorage()),
          settingsRepositoryProvider.overrideWithValue(repo),
          templateRepositoryProvider.overrideWithValue(_FakeTemplateRepo([t1, t2])),
          contentTemplateRepositoryProvider.overrideWithValue(
            _FakeContentTemplateRepo({'t1': [ct1]}),
          ),
          messageRepositoryProvider.overrideWithValue(_FakeMessageRepo(const [])),
          templatesProvider.overrideWith((_) => Stream.value([t1, t2])),
          contentTemplatesProvider('t1').overrideWith((_) => Stream.value([ct1])),
          contentTemplatesProvider('t2').overrideWith((_) => Stream.value([])),
        ],
      );
      addTearDown(container.dispose);

      // 1. 常规开启向导并一路选到第 3 步：DeepSeek 默认高，可改为最高
      GenerationWizardResult? res1;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (ctx) => Center(
                  child: FilledButton(
                    onPressed: () async {
                      res1 = await showDialog<GenerationWizardResult>(
                        context: ctx,
                        builder: (_) =>
                            const RecordGenerationWizardSheet(patientId: 'p1'),
                      );
                    },
                    child: const Text('OPEN_NORMAL'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('OPEN_NORMAL'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('门诊病历').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('下一步'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('下一步'));
      await tester.pumpAndSettle();

      expect(find.text('推理强度'), findsNWidgets(2)); // 标题与生成总览行各 1 个
      expect(find.text('默认：高'), findsOneWidget);
      await tester.tap(find.text('最高'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('开始生成 (3)'));
      await tester.pumpAndSettle();

      expect(res1, isNotNull);
      expect(res1!.reasoningEffort, 'max');

      // 验证内置 DeepSeek 预设本身仍保持默认，未被单次修改污染
      expect(
        LlmProviderPresets.builtIn.firstWhere((p) => p.id == 'deepseek').reasoningEffort,
        'high',
      );

      // 2. 从快捷胶囊直达第 3 步，自动还原预设里的 reasoningEffort ('low')
      GenerationWizardResult? res2;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (ctx) => Center(
                  child: FilledButton(
                    onPressed: () async {
                      res2 = await showDialog<GenerationWizardResult>(
                        context: ctx,
                        builder: (_) => RecordGenerationWizardSheet(
                          patientId: 'p1',
                          initialQuickPreset: preseeded,
                        ),
                      );
                    },
                    child: const Text('OPEN_QUICK'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('OPEN_QUICK'));
      await tester.pumpAndSettle();

      expect(find.text('第 3 / 3 步'), findsOneWidget);
      expect(find.text('推理强度'), findsNWidgets(2));
      await tester.tap(find.text('开始生成 (2)'));
      await tester.pumpAndSettle();
      expect(res2!.reasoningEffort, 'low');

      // 3. 中国大陆 iOS 受限模式：向导第 3 步隐藏推理强度选项且返回 null
      final cnContainer = ProviderContainer(
        overrides: [
          secureStorageProvider.overrideWithValue(const FlutterSecureStorage()),
          settingsRepositoryProvider.overrideWithValue(repo),
          initialStorefrontComplianceProvider.overrideWithValue(
            const StorefrontComplianceState.chinaRestricted(),
          ),
          templateRepositoryProvider.overrideWithValue(_FakeTemplateRepo([t1])),
          contentTemplateRepositoryProvider
              .overrideWithValue(_FakeContentTemplateRepo({'t1': [ct1]})),
          messageRepositoryProvider.overrideWithValue(_FakeMessageRepo(const [])),
          templatesProvider.overrideWith((_) => Stream.value([t1])),
          contentTemplatesProvider('t1').overrideWith((_) => Stream.value([ct1])),
        ],
      );
      addTearDown(cnContainer.dispose);

      GenerationWizardResult? resCn;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: cnContainer,
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (ctx) => FilledButton(
                  onPressed: () async {
                    resCn = await showDialog<GenerationWizardResult>(
                      context: ctx,
                      builder: (_) =>
                          const RecordGenerationWizardSheet(patientId: 'p1'),
                    );
                  },
                  child: const Text('OPEN_CN'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('OPEN_CN'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('门诊病历'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('下一步'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('下一步'));
      await tester.pumpAndSettle();

      expect(find.text('推理强度'), findsNothing);
      await tester.tap(find.text('开始生成 (3)'));
      await tester.pumpAndSettle();
      expect(resCn!.reasoningEffort, isNull);

      // 4. 设置页「添加置顶」可选择推理强度并写入置顶列表
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: QuickGenerationSettingsPage()),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('添加置顶'));
      await tester.pumpAndSettle();
      expect(find.text('保存并置顶'), findsOneWidget);
      await tester.tap(find.text('高').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('最高').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存并置顶'));
      await tester.pumpAndSettle();

      final latestPresets = container.read(quickGenerationPresetsProvider);
      expect(
        latestPresets.any((p) => p.isPinned && p.reasoningEffort == 'max'),
        isTrue,
      );

      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
    },
  );
}
