import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:peipal/data/services/structure_field_assistant.dart';
import 'package:peipal/domain/models/catalog_definition.dart';
import 'package:peipal/domain/models/content_template.dart';
import 'package:peipal/domain/models/pipeline_graph.dart';
import 'package:peipal/domain/models/structure_field_summary.dart';
import 'package:peipal/domain/models/template.dart';
import 'package:peipal/presentation/pages/templates/ai_attachment_strip.dart';
import 'package:peipal/presentation/pages/templates/template_editor_page.dart';
import 'package:peipal/presentation/pages/templates/template_overview_page.dart';
import 'package:peipal/providers/providers.dart';
import 'package:peipal/providers/storefront_compliance_provider.dart';

void main() {
  group('PipelineGraph DAG utilities', () {
    const slots = [
      TemplateSlot(key: 's1', label: '主诉', type: SlotType.text, order: 0),
      TemplateSlot(key: 's2', label: '现病史', type: SlotType.text, order: 1),
      TemplateSlot(key: 's3', label: '诊断', type: SlotType.text, order: 2),
      TemplateSlot(key: 's4', label: '计划', type: SlotType.text, order: 3),
    ];

    test('computeTopologicalSteps respects edges and groups', () {
      final start = PipelineNode(id: 'start', label: '起点', col: 0, row: 0);
      final n1 = PipelineNode(
          id: 'n1', label: '主诉', slotKeys: ['s1'], col: 1, row: 0, group: 1);
      final n2 = PipelineNode(
          id: 'n2', label: '现病史', slotKeys: ['s2'], col: 1, row: 1, group: 1);
      final n3 = PipelineNode(
          id: 'n3', label: '诊断', slotKeys: ['s3'], col: 2, row: 0);
      final n4 = PipelineNode(
          id: 'n4', label: '计划', slotKeys: ['s4'], col: 3, row: 0);

      final graph = PipelineGraph(
        nodes: [start, n1, n2, n3, n4],
        edges: const [
          PipelineEdge(from: 'start', to: 'n1'),
          PipelineEdge(from: 'n1', to: 'n3'),
          PipelineEdge(from: 'n3', to: 'n4'),
        ],
      );

      final steps = graph.computeTopologicalSteps(slots);
      expect(steps.length, 3);
      expect(steps[0].stepIndex, 1);
      expect(steps[0].slotKeys, ['s1', 's2']);
      expect(steps[1].stepIndex, 2);
      expect(steps[1].slotKeys, ['s3']);
      expect(steps[2].stepIndex, 3);
      expect(steps[2].slotKeys, ['s4']);
    });

    test('wouldCreateCycle catches direct, transitive, self, and group loops', () {
      final n1 = PipelineNode(id: 'n1', label: 'A', slotKeys: ['s1'], group: 1);
      final n2 = PipelineNode(id: 'n2', label: 'B', slotKeys: ['s2'], group: 1);
      final n3 = PipelineNode(id: 'n3', label: 'C', slotKeys: ['s3']);
      final n4 = PipelineNode(id: 'n4', label: 'D', slotKeys: ['s4']);

      final graph = PipelineGraph(
        nodes: [n1, n2, n3, n4],
        edges: const [
          PipelineEdge(from: 'n1', to: 'n3'),
          PipelineEdge(from: 'n3', to: 'n4'),
        ],
      );

      expect(graph.wouldCreateCycle('n1', 'n1'), isTrue);
      expect(graph.wouldCreateCycle('n1', 'n2'), isTrue); // same group
      expect(graph.wouldCreateCycle('n3', 'n1'), isTrue); // direct back-edge
      expect(graph.wouldCreateCycle('n4', 'n2'), isTrue); // transitive to group
      expect(graph.wouldCreateCycle('n1', 'n4'), isFalse); // valid shortcut
    });

    test('nextGroupId avoids colliding with existing groups after reload', () {
      final graph = PipelineGraph(
        nodes: [
          PipelineNode(id: 'a', label: 'A', group: 2),
          PipelineNode(id: 'b', label: 'B', group: 2),
        ],
        groupPrompts: {5: 'legacy'},
      );
      expect(graph.nextGroupId(), 6);
    });

    test('autoLayout orders layers vertically (top-to-bottom) for portrait screens', () {
      final start = PipelineNode(id: 'start', label: '起点', col: 4, row: 4);
      final n1 = PipelineNode(id: 'n1', label: '提取', slotKeys: ['s1'], col: 0, row: 0);
      final n2 = PipelineNode(id: 'n2', label: '诊断', slotKeys: ['s3'], col: 0, row: 0);
      final graph = PipelineGraph(
        nodes: [start, n1, n2],
        edges: const [
          PipelineEdge(from: 'start', to: 'n1'),
          PipelineEdge(from: 'n1', to: 'n2'),
        ],
      );

      graph.autoLayout();
      expect(start.row, 0);
      expect(n1.row, 1);
      expect(n2.row, 2);
      expect(start.col, 0);
      expect(n1.col, 0);
      expect(n2.col, 0);
    });

    test('pruneDeletedSlots and unassignedSlots stay in sync', () {
      final n1 = PipelineNode(id: 'n1', label: '提取', slotKeys: ['s1', 'deleted']);
      final graph = PipelineGraph(nodes: [n1]);
      graph.pruneDeletedSlots({'s1', 's2', 's3', 's4'});

      expect(n1.slotKeys, ['s1']);
      expect(graph.unassignedSlots(slots).map((s) => s.key), ['s2', 's3', 's4']);
    });
  });

  group('StructureFieldAssistant (add-only)', () {
    test('parseResponse deduplicates existing fields and validates types/catalogs', () {
      const existing = [
        TemplateSlot(key: '主诉', label: '主诉', type: SlotType.text),
      ];
      const raw = '''
{
  "reply": "已从申请单提取 4 个新字段。",
  "suggested_doc_name": "胃镜检查申请单",
  "fields": [
    {"label": "主诉", "type": "text"},
    {"label": "过敏史", "type": "dropdown", "options": ["无", "有"], "default_value": "无"},
    {"label": "检查日期", "type": "date"},
    {"label": "无选项单选", "type": "dropdown", "options": []},
    {"label": "临床诊断", "type": "text", "catalog_type": "diagnosis"},
    {"label": "未知词库", "type": "text", "catalog_type": "nonexistent"},
    {"label": "过敏史", "type": "text"}
  ]
}
''';
      final result = StructureFieldAssistant.parseResponse(
        raw,
        existingSlots: existing,
        validCatalogIds: {'diagnosis', 'procedure'},
      );

      expect(result.suggestedDocName, '胃镜检查申请单');
      expect(result.suggestedFields.map((f) => f.label).toList(), [
        '过敏史',
        '检查日期',
        '无选项单选',
        '临床诊断',
        '未知词库',
      ]);

      expect(result.suggestedFields[0].type, SlotType.dropdown);
      expect(result.suggestedFields[0].options, ['无', '有']);
      expect(result.suggestedFields[0].defaultValue, '无');
      expect(result.suggestedFields[1].type, SlotType.date);
      // Choice type with empty options degrades safely to text
      expect(result.suggestedFields[2].type, SlotType.text);
      expect(result.suggestedFields[2].options, isNull);
      expect(result.suggestedFields[3].catalogType, 'diagnosis');
      expect(result.suggestedFields[4].catalogType, isNull);
    });
  });

  group('buildSlotDisplayTags', () {
    test('plain text slot produces zero visual noise tags', () {
      const s = TemplateSlot(key: '主诉', label: '主诉', type: SlotType.text);
      expect(buildSlotDisplayTags(slot: s, allSlots: const [s]), isEmpty);
    });

    test('non-default slot attributes produce compact tags', () {
      const s1 = TemplateSlot(
        key: '过敏史',
        label: '过敏史',
        type: SlotType.dropdown,
        defaultValue: '无',
        catalogType: 'diagnosis',
        condition: Condition(
          field: 'missing_slot',
          operator: ConditionOperator.equals,
          value: '有',
        ),
      );
      final tags = buildSlotDisplayTags(
        slot: s1,
        allSlots: const [s1],
        catalogNameById: const {'diagnosis': '诊断词库'},
      );
      expect(tags.map((t) => t.label).toList(), [
        '单选',
        '默认: 无',
        '诊断词库',
        '⚠ 条件失效',
      ]);
      expect(tags.last.tone, SlotTagTone.danger);
    });
  });

  group('TemplateEditorPage widget flows', () {
    testWidgets(
      'brick-style field list: bottom 新增字段 card, tap-to-focus +/- insert & ⋮ menu, and ComfyUI unsaved exit guard',
      (tester) async {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              catalogsProvider.overrideWith(
                (ref) async => const <CatalogDefinition>[],
              ),
              isChinaAiRestrictedProvider.overrideWith((ref) => false),
            ],
            child: const MaterialApp(
              home: TemplateEditorPage(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('AI 字段助手'), findsOneWidget);
        expect(find.text('解析流程'), findsOneWidget);
        expect(find.text('输入流程'), findsOneWidget);
        expect(find.text('字段列表 (0)'), findsOneWidget);
        expect(find.text('新增字段'), findsOneWidget);

        // Tap bottom "新增字段" card -> opens SlotEditorSheet -> adds "现病史"
        await tester.ensureVisible(find.text('新增字段'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('新增字段'));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.widgetWithText(TextField, '如：主诉、现病史、过敏史…'),
          '现病史',
        );
        await tester.tap(find.widgetWithText(TextButton, '保存'));
        await tester.pumpAndSettle();

        expect(find.text('字段列表 (1)'), findsOneWidget);
        expect(find.text('现病史'), findsOneWidget);

        // Newly added field is focused: top '+' / bottom '+' / '⋮' appear
        expect(find.byTooltip('在此字段之前新建字段'), findsOneWidget);
        expect(find.byTooltip('在此字段之后新建字段'), findsOneWidget);
        expect(find.byTooltip('字段操作'), findsOneWidget);

        // Tap top '+' to insert "主诉" BEFORE "现病史"
        await tester.tap(find.byTooltip('在此字段之前新建字段'));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.widgetWithText(TextField, '如：主诉、现病史、过敏史…'),
          '主诉',
        );
        await tester.tap(find.widgetWithText(TextButton, '保存'));
        await tester.pumpAndSettle();

        expect(find.text('字段列表 (2)'), findsOneWidget);
        // "主诉" is placed above "现病史"
        expect(
          tester.getTopLeft(find.text('主诉')).dy,
          lessThan(tester.getTopLeft(find.text('现病史')).dy),
        );

        // Tap bottom '+' on focused "主诉" to insert "查体" right after it
        await tester.tap(find.byTooltip('在此字段之后新建字段'));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.widgetWithText(TextField, '如：主诉、现病史、过敏史…'),
          '查体',
        );
        await tester.tap(find.widgetWithText(TextButton, '保存'));
        await tester.pumpAndSettle();

        expect(find.text('字段列表 (3)'), findsOneWidget);
        expect(
          tester.getTopLeft(find.text('主诉')).dy,
          lessThan(tester.getTopLeft(find.text('查体')).dy),
        );
        expect(
          tester.getTopLeft(find.text('查体')).dy,
          lessThan(tester.getTopLeft(find.text('现病史')).dy),
        );

        // Tap ⋮ menu on focused "查体" -> tap "编辑字段" -> opens SlotEditorSheet
        await tester.tap(find.byTooltip('字段操作'));
        await tester.pumpAndSettle();
        expect(find.text('编辑字段'), findsOneWidget);
        expect(find.text('复制此字段'), findsOneWidget);
        expect(find.text('删除此字段'), findsOneWidget);
        await tester.tap(find.text('编辑字段'));
        await tester.pumpAndSettle();
        expect(find.text('编辑字段'), findsOneWidget);
        await tester.tap(find.widgetWithText(TextButton, '保存'));
        await tester.pumpAndSettle();

        // Open ComfyUI pipeline subpage
        await tester.drag(find.byType(ListView).first, const Offset(0, 400));
        await tester.pumpAndSettle();
        await tester.tap(find.text('解析流程'));
        await tester.pumpAndSettle();

        expect(find.text('自动排布'), findsOneWidget);
        expect(find.textContaining('拓扑序：'), findsNothing);

        // Long-press a node and delete it -> makes pipeline dirty
        await tester.longPress(find.text('主诉').first);
        await tester.pumpAndSettle();
        expect(find.text('编辑节点'), findsOneWidget);
        expect(find.text('从此处连线'), findsOneWidget);
        expect(find.text('删除节点'), findsOneWidget);
        await tester.tap(find.text('删除节点'));
        await tester.pumpAndSettle();

        // Pressing Back without tapping 完成 triggers UnsavedChangesGuard
        await tester.tap(find.byTooltip('Back'));
        await tester.pumpAndSettle();
        expect(find.text('有未保存的修改'), findsOneWidget);
        expect(find.text('放弃修改'), findsOneWidget);
        expect(find.text('保存并退出'), findsOneWidget);

        // Choose "继续编辑" stays on pipeline page
        await tester.tap(find.text('继续编辑'));
        await tester.pumpAndSettle();
        expect(find.text('自动排布'), findsOneWidget);

        // Tap "完成" pops cleanly without showing the guard dialog
        await tester.tap(find.text('完成'));
        await tester.pumpAndSettle();
        expect(find.text('新建文书类型'), findsOneWidget);
      },
    );

    testWidgets('read-only Hub preview honors initialTabIndex for pipeline',
        (tester) async {
      final preview = Template(
        name: '测试文书',
        slots: const [
          TemplateSlot(key: '主诉', label: '主诉', type: SlotType.text),
        ],
        pipeline: PipelineGraph(
          nodes: [
            PipelineNode(id: 's', label: '起点', col: 0, row: 0),
            PipelineNode(id: 'n1', label: '主诉', slotKeys: ['主诉'], col: 0, row: 1),
          ],
          edges: const [PipelineEdge(from: 's', to: 'n1')],
        ),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            catalogsProvider.overrideWith(
              (ref) async => const <CatalogDefinition>[],
            ),
          ],
          child: MaterialApp(
            home: TemplateEditorPage(
              previewTemplate: preview,
              initialTabIndex: 1,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('预览文书类型'), findsOneWidget);
      expect(find.text('#1'), findsOneWidget);
      expect(find.text('AI 字段助手'), findsNothing);
    });
  });

  group('In-composer OCR attachment strip & preview', () {
    test('PendingOcrJob formats multi-page progress and failure status', () {
      final job = PendingOcrJob(
        id: 'j1',
        title: '检查单',
        imagePaths: const ['/tmp/a.jpg', '/tmp/b.jpg', '/tmp/c.jpg'],
        currentPage: 1,
        totalPages: 3,
      );
      expect(job.statusLabel, '识别中 1/3');
      job.currentPage = 2;
      expect(job.statusLabel, '识别中 2/3');
      job.error = 'network error';
      expect(job.isFailed, isTrue);
      expect(job.statusLabel, '识别失败');
    });

    test('PendingOcrJob supports document file parsing status & icons', () {
      expect(AiDocumentPickerHelper.fileNameOf('/a/b/胃镜模板.docx'), '胃镜模板.docx');
      expect(
        AiDocumentPickerHelper.iconForPath('/a/b/入院记录.pdf'),
        Icons.picture_as_pdf_outlined,
      );
      final docJob = PendingOcrJob(
        id: 'd1',
        title: '入院记录.pdf',
        customStatus: '上传文件中…',
      );
      expect(docJob.statusLabel, '上传文件中…');
      docJob.customStatus = '解析文档中…';
      expect(docJob.statusLabel, '解析文档中…');
      docJob.error = '请先配置文件解析服务';
      expect(docJob.statusLabel, '解析失败');
    });

    testWidgets('tapping attachment chip opens preview with recognized text & original photos tab',
        (tester) async {
      String? updatedText;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => AiInComposerAttachmentStrip(
                items: [
                  AiComposerAttachmentItem(
                    id: 'ocr1',
                    title: '胃镜申请单',
                    subtitle: '2 页 · 查看文字/原图',
                    imagePaths: const ['/nonexistent/1.jpg', '/nonexistent/2.jpg'],
                    onTap: () => showAiAttachmentPreviewSheet(
                      context: ctx,
                      title: '胃镜申请单',
                      text: '识别出的原始正文',
                      imagePaths: const ['/nonexistent/1.jpg', '/nonexistent/2.jpg'],
                      onSaveText: (v) => updatedText = v,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('胃镜申请单'));
      await tester.pumpAndSettle();

      expect(find.text('识别文字'), findsOneWidget);
      expect(find.text('原图 (2 页)'), findsOneWidget);
      expect(find.text('识别出的原始正文'), findsOneWidget);

      // Edit OCR text and save
      await tester.enterText(find.byType(TextField), '修改后的正文');
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存修改'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 4));
      expect(updatedText, '修改后的正文');
    });
  });

  group('TemplateOverviewPage & unified AI menus', () {
    testWidgets(
      'TemplateOverviewPage shows Hub-style flowing fields, action buttons, and 3 collapsible sections (content expanded by default)',
      (tester) async {
        final t1 = Template(
          id: 't1',
          name: '门诊病历',
          slots: const [
            TemplateSlot(
              key: 'cc',
              label: '主诉',
              type: SlotType.text,
              defaultValue: '无',
              order: 0,
            ),
            TemplateSlot(
              key: 'dx',
              label: '诊断',
              type: SlotType.dropdown,
              options: ['高血压', '糖尿病'],
              order: 1,
            ),
          ],
        );
        final ct1 = ContentTemplate(
          id: 'ct1',
          structureTemplateId: 't1',
          name: '糖尿病复诊',
        );

        final router = GoRouter(
          routes: [
            GoRoute(
              path: '/',
              builder: (_, _) => const TemplateOverviewPage(templateId: 't1'),
            ),
            GoRoute(
              path: '/templates/:id/edit',
              builder: (_, s) => Scaffold(
                body: Text('EDIT:${s.pathParameters['id']}'),
              ),
            ),
            GoRoute(
              path: '/templates/:id/content/new',
              builder: (_, s) => Scaffold(
                body: Text('NEW_CT:${s.pathParameters['id']}'),
              ),
            ),
            GoRoute(
              path: '/templates/:sid/content/:cid/edit',
              builder: (_, s) => Scaffold(
                body: Text(
                  'EDIT_CT:${s.pathParameters['sid']}:${s.pathParameters['cid']}',
                ),
              ),
            ),
          ],
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              templatesProvider.overrideWith((_) => Stream.value([t1])),
              contentTemplatesProvider('t1')
                  .overrideWith((_) => Stream.value([ct1])),
            ],
            child: MaterialApp.router(routerConfig: router),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('文书详情'), findsOneWidget);
        expect(find.text('门诊病历'), findsOneWidget);
        expect(find.text('字段 (2)'), findsOneWidget);
        expect(find.text('主诉、诊断'), findsOneWidget);

        // 3 collapsible headers present
        expect(find.text('解析流程'), findsOneWidget);
        expect(find.text('输入方案'), findsOneWidget);
        expect(find.text('内容模板'), findsOneWidget);

        // 内容模板 is expanded by default; 解析流程 & 输入方案 are collapsed by default
        expect(find.text('糖尿病复诊'), findsOneWidget);
        expect(find.text('查看流程图'), findsNothing);
        expect(find.text('录入主诉 → 录入诊断'), findsNothing);

        // Expanding 解析流程 reveals pipeline details & flowchart button
        await tester.tap(find.text('解析流程'));
        await tester.pumpAndSettle();
        expect(find.text('查看流程图'), findsOneWidget);

        // Expanding 输入方案 reveals typing profile steps
        await tester.tap(find.text('输入方案'));
        await tester.pumpAndSettle();
        expect(find.text('录入主诉 → 录入诊断'), findsOneWidget);

        // Tap linked content template -> goes to content template editor
        await tester.ensureVisible(find.text('糖尿病复诊'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('糖尿病复诊'));
        await tester.pumpAndSettle();
        expect(find.text('EDIT_CT:t1:ct1'), findsOneWidget);
        router.pop();
        await tester.pumpAndSettle();

        // Tap "编辑文书类型" -> goes to structure editor
        await tester.ensureVisible(find.text('编辑文书类型'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('编辑文书类型'));
        await tester.pumpAndSettle();
        expect(find.text('EDIT:t1'), findsOneWidget);
        router.pop();
        await tester.pumpAndSettle();

        // Tap "新建内容模板" -> goes to new content template
        await tester.ensureVisible(find.text('新建内容模板'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('新建内容模板'));
        await tester.pumpAndSettle();
        expect(find.text('NEW_CT:t1'), findsOneWidget);
      },
    );

    testWidgets(
      'TemplateEditorPage bottom bar shows expand arrow & AI + menu has only 拍照/相册/发送文件',
      (tester) async {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              isChinaAiRestrictedProvider.overrideWithValue(false),
              catalogsProvider.overrideWith(
                (ref) async => const <CatalogDefinition>[],
              ),
            ],
            child: const MaterialApp(home: TemplateEditorPage()),
          ),
        );
        await tester.pumpAndSettle();

        // Unified bottom AI bar uses expand_less_rounded arrow
        expect(find.byIcon(Icons.expand_less_rounded), findsOneWidget);

        // Open AI sheet via bottom bar
        await tester.tap(find.byIcon(Icons.expand_less_rounded));
        await tester.pumpAndSettle();

        // Empty-state quick actions & + menu only expose 拍照 / 相册 / 发送文件
        expect(find.text('拍照'), findsOneWidget);
        expect(find.text('相册'), findsOneWidget);
        expect(find.text('发送文件'), findsOneWidget);
        expect(find.text('选文件'), findsNothing);
        expect(find.textContaining('OCR'), findsNothing);
        expect(find.textContaining('导入文档'), findsNothing);
        expect(find.text('粘贴'), findsNothing);
      },
    );
  });
}
