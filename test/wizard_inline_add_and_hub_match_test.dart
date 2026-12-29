import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:peipal/data/repositories/content_template_repository.dart';
import 'package:peipal/data/repositories/message_repository.dart';
import 'package:peipal/data/repositories/template_repository.dart';
import 'package:peipal/data/services/engine_c/engine_c_models.dart';
import 'package:peipal/data/services/hub/hub_service.dart';
import 'package:peipal/data/services/hub/hub_structure_matcher.dart';
import 'package:peipal/domain/models/catalog_definition.dart';
import 'package:peipal/domain/models/content_template.dart';
import 'package:peipal/domain/models/message.dart';
import 'package:peipal/domain/models/template.dart';
import 'package:peipal/presentation/pages/hub/hub_components.dart';
import 'package:peipal/presentation/pages/hub/template_hub_page.dart';
import 'package:peipal/presentation/widgets/chat/record_generation_wizard_sheet.dart';
import 'package:peipal/providers/providers.dart';
import 'package:peipal/providers/storefront_compliance_provider.dart';

import 'tutorial_test.dart' show MockSettingsRepo;

class _MutableTemplateRepo extends TemplateRepository {
  final List<Template> items;
  _MutableTemplateRepo(this.items);

  @override
  Future<List<Template>> getAll() async => List.of(items);

  @override
  Future<Template?> getById(String id) async =>
      items.where((t) => t.id == id).firstOrNull;

  @override
  Future<void> insert(Template template) async {
    items.add(template);
  }

  @override
  Future<void> update(Template template) async {
    final idx = items.indexWhere((t) => t.id == template.id);
    if (idx >= 0) items[idx] = template;
  }
}

class _MutableContentTemplateRepo extends ContentTemplateRepository {
  final Map<String, List<ContentTemplate>> byStructure;
  _MutableContentTemplateRepo(this.byStructure);

  @override
  Future<List<ContentTemplate>> getByStructure(
    String structureTemplateId,
  ) async =>
      List.of(byStructure[structureTemplateId] ?? const []);

  @override
  Future<ContentTemplate?> getById(String id) async {
    for (final list in byStructure.values) {
      final hit = list.where((c) => c.id == id).firstOrNull;
      if (hit != null) return hit;
    }
    return null;
  }

  @override
  Future<void> insert(ContentTemplate ct) async {
    byStructure.putIfAbsent(ct.structureTemplateId, () => []).add(ct);
  }

  @override
  Future<void> update(ContentTemplate ct) async {
    final list = byStructure[ct.structureTemplateId];
    if (list == null) return;
    final idx = list.indexWhere((c) => c.id == ct.id);
    if (idx >= 0) list[idx] = ct;
  }
}

class _EmptyMessageRepo extends MessageRepository {
  @override
  Future<List<Message>> getAllChronological(String patientId) async => const [];
}

void main() {
  final localStructure = Template(
    id: 'local_t1',
    name: '我的门诊病历',
    slots: const [
      TemplateSlot(key: 'cc', label: '主诉', type: SlotType.text, order: 0),
      TemplateSlot(key: 'dx', label: '诊断', type: SlotType.text, order: 1),
    ],
  );

  final matchingHubStructure = Template(
    id: 'hub_t1',
    name: '标准门诊病历',
    slots: const [
      TemplateSlot(key: 'cc', label: '主诉', type: SlotType.text, order: 0),
      TemplateSlot(key: 'dx', label: '诊断', type: SlotType.text, order: 1),
    ],
  );

  final differentHubStructure = Template(
    id: 'hub_t2',
    name: '住院首次病程',
    slots: const [
      TemplateSlot(key: 'cc', label: '主诉', type: SlotType.text, order: 0),
      TemplateSlot(key: 'hpi', label: '现病史', type: SlotType.text, order: 1),
      TemplateSlot(key: 'plan', label: '诊疗计划', type: SlotType.text, order: 2),
    ],
  );

  group('HubStructureMatcher', () {
    test('matchesExact compares slot signatures independent of id and name', () {
      expect(
        HubStructureMatcher.matchesExact(localStructure, matchingHubStructure),
        isTrue,
      );
      expect(
        HubStructureMatcher.matchesExact(localStructure, differentHubStructure),
        isFalse,
      );
    });

    test('matchesSummary matches by id or slotCount + slotLabels', () {
      expect(
        HubStructureMatcher.matchesSummary(
          localStructure,
          const HubStructureSummary(
            id: 'other',
            name: '门诊',
            slotCount: 2,
            slotLabels: ['主诉', '诊断'],
          ),
        ),
        isTrue,
      );
      expect(
        HubStructureMatcher.matchesSummary(
          localStructure,
          const HubStructureSummary(
            id: 'other',
            name: '门诊',
            slotCount: 3,
            slotLabels: ['主诉', '诊断', '计划'],
          ),
        ),
        isFalse,
      );
    });

    test('retargetPayloadStructure aligns structure id and name to target', () {
      final payload = <String, dynamic>{
        'structure_units': [
          {
            'structure': {'id': 'hub_t1', 'name': '标准门诊病历'},
            'content_templates': [
              {'id': 'ct1', 'name': '高血压'},
            ],
          },
        ],
      };
      final retargeted = HubStructureMatcher.retargetPayloadStructure(
        payload,
        localStructure,
      );
      final structure =
          (retargeted['structure_units'] as List).single['structure'] as Map;
      expect(structure['id'], 'local_t1');
      expect(structure['name'], '我的门诊病历');
    });
  });

  group('HubDetailSheet targetTemplate matching', () {
    HubCardItem makeContentCard(String ctId, String ctName, Template struct) {
      final listing = HubListing(
        id: 'listing_$ctId',
        kind: 'content',
        title: ctName,
        name: ctName,
        readme: '',
        counts: const {},
        summary: HubListingSummary(
          structure: HubStructureSummary(
            id: struct.id,
            name: struct.name,
            slotCount: struct.slots.length,
            slotLabels: struct.sortedSlots.map((s) => s.label).toList(),
          ),
          contents: [HubContentSummary(id: ctId, name: ctName)],
        ),
        updatedAt: DateTime(2026, 12, 15),
      );
      return HubCardItem(
        listing: listing,
        subtype: HubItemSubtype.content,
        subId: ctId,
        subName: ctName,
        structureName: struct.name,
        formattedTitle: ctName,
        primaryDetail: '',
        secondaryDetail: '',
      );
    }

    testWidgets(
      'matching targetTemplate shows direct import into target and hides migrate',
      (tester) async {
        final ct = ContentTemplate(
          id: 'ct_hub_1',
          structureTemplateId: matchingHubStructure.id,
          name: '高血压初诊',
        );
        final envelope = EngineCBundleEnvelope(
          exportedAt: DateTime(2026, 12, 15),
          units: [
            StructureGroundedUnit(
              structure: matchingHubStructure,
              hasPipeline: false,
              contentTemplates: [ct],
            ),
          ],
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              isChinaAiRestrictedProvider.overrideWithValue(false),
            ],
            child: MaterialApp(
              home: HubDetailSheet(
                item: makeContentCard(ct.id, ct.name, matchingHubStructure),
                targetTemplate: localStructure,
                popOnImport: true,
                initialEnvelope: envelope,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('导入到「我的门诊病历」'), findsOneWidget);
        expect(find.textContaining('迁移'), findsNothing);
      },
    );

    testWidgets(
      'non-matching targetTemplate hides direct import and shows ONLY migrate to target',
      (tester) async {
        final ct = ContentTemplate(
          id: 'ct_hub_2',
          structureTemplateId: differentHubStructure.id,
          name: '肺炎首程',
        );
        final envelope = EngineCBundleEnvelope(
          exportedAt: DateTime(2026, 12, 15),
          units: [
            StructureGroundedUnit(
              structure: differentHubStructure,
              hasPipeline: false,
              contentTemplates: [ct],
            ),
          ],
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              isChinaAiRestrictedProvider.overrideWithValue(false),
            ],
            child: MaterialApp(
              home: HubDetailSheet(
                item: makeContentCard(ct.id, ct.name, differentHubStructure),
                targetTemplate: localStructure,
                popOnImport: true,
                initialEnvelope: envelope,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('迁移到「我的门诊病历」'), findsOneWidget);
        expect(find.textContaining('导入'), findsNothing);
      },
    );
  });

  group('RecordGenerationWizardSheet inline create & 新增 badge', () {
    testWidgets(
      'Step 1 & Step 2 allow creating structure & content templates inline, auto-selecting and tagging 新增',
      (tester) async {
        tester.view.physicalSize = const Size(430, 932);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final templateRepo = _MutableTemplateRepo([localStructure]);
        final ctRepo = _MutableContentTemplateRepo({localStructure.id: []});

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              settingsRepositoryProvider.overrideWithValue(MockSettingsRepo()),
              templateRepositoryProvider.overrideWithValue(templateRepo),
              contentTemplateRepositoryProvider.overrideWithValue(ctRepo),
              messageRepositoryProvider.overrideWithValue(_EmptyMessageRepo()),
              isChinaAiRestrictedProvider.overrideWithValue(true),
              catalogsProvider.overrideWith(
                (ref) async => const <CatalogDefinition>[],
              ),
            ],
            child: const MaterialApp(
              home: Scaffold(
                body: RecordGenerationWizardSheet(patientId: 'p1'),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Step 1 shows bottom card "新建 / 导入文书类型"
        expect(find.text('新建 / 导入文书类型'), findsOneWidget);
        await tester.tap(find.text('新建 / 导入文书类型'));
        await tester.pumpAndSettle();

        // Modal has left "新建" and right "浏览广场"
        expect(find.text('新建'), findsOneWidget);
        expect(find.text('浏览广场'), findsOneWidget);

        // Tap "新建" -> opens TemplateEditorPage
        await tester.tap(find.text('新建'));
        await tester.pumpAndSettle();
        expect(find.text('新建文书类型'), findsOneWidget);

        // Fill document name and add a slot via the uniform "新增字段" card
        await tester.enterText(
          find.widgetWithText(TextField, '如：入院记录、门诊病历、出院小结…'),
          '出院小结',
        );
        await tester.ensureVisible(find.text('新增字段'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('新增字段'));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.widgetWithText(TextField, '如：主诉、现病史、过敏史…'),
          '出院诊断',
        );
        await tester.tap(find.widgetWithText(TextButton, '保存'));
        await tester.pumpAndSettle();

        // Save -> stays on TemplateEditorPage (now in edit mode) without popping
        await tester.tap(find.text('保存'));
        await tester.pumpAndSettle();
        expect(find.text('编辑文书类型'), findsOneWidget);
        expect(templateRepo.items.length, 2);
        // Wait for top toast to clear before tapping 保存 a second time
        await tester.pump(const Duration(seconds: 3));
        await tester.pumpAndSettle();

        // Repeat save updates the same record instead of inserting a duplicate
        await tester.tap(find.text('保存'));
        await tester.pumpAndSettle();
        expect(templateRepo.items.length, 2);
        await tester.pump(const Duration(seconds: 4));
        await tester.pumpAndSettle();

        // Navigate back -> returns cleanly to wizard Step 1 without unsaved prompt
        await tester.tap(find.byTooltip('Back'));
        await tester.pumpAndSettle();

        // Newly created template is visible, tagged 新增, and auto-selected with fields expanded
        expect(find.text('出院小结'), findsOneWidget);
        expect(find.text('新增'), findsOneWidget);
        expect(find.text('出院诊断'), findsOneWidget);

        // Proceed to Step 2
        await tester.tap(find.text('下一步'));
        await tester.pumpAndSettle();

        // Step 2 shows bottom card "新建 / 导入内容模板"
        expect(find.text('新建 / 导入内容模板'), findsOneWidget);
        await tester.tap(find.text('新建 / 导入内容模板'));
        await tester.pumpAndSettle();

        expect(find.text('新建'), findsOneWidget);
        expect(find.text('浏览广场'), findsOneWidget);

        // Tap "新建" -> opens ContentTemplateEditorPage bound to "出院小结"
        await tester.tap(find.text('新建'));
        await tester.pumpAndSettle();
        expect(find.text('新建内容模板'), findsOneWidget);

        // Fill content template name and save -> stays on page, switches to edit mode
        await tester.enterText(
          find.byType(TextField).first,
          '冠心病出院',
        );
        await tester.tap(find.text('保存'));
        await tester.pumpAndSettle();
        expect(find.text('编辑内容模板'), findsOneWidget);
        final createdStructId = templateRepo.items.last.id;
        expect(ctRepo.byStructure[createdStructId]?.length, 1);
        await tester.pump(const Duration(seconds: 3));
        await tester.pumpAndSettle();

        // Repeat save updates instead of inserting a duplicate
        await tester.tap(find.text('保存'));
        await tester.pumpAndSettle();
        expect(ctRepo.byStructure[createdStructId]?.length, 1);
        await tester.pump(const Duration(seconds: 4));
        await tester.pumpAndSettle();

        // Navigate back -> returns cleanly to Step 2
        await tester.tap(find.byTooltip('Back'));
        await tester.pumpAndSettle();

        // Returns to Step 2: shows "冠心病出院" with 新增 badge and auto-selected!
        expect(find.text('冠心病出院'), findsOneWidget);
        expect(find.text('新增'), findsOneWidget);
        expect(find.text('该模板暂未填写规范或范例'), findsOneWidget);
      },
    );
  });
}
