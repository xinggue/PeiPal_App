import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:peipal/domain/models/catalog_definition.dart';
import 'package:peipal/domain/models/template.dart';
import 'package:peipal/presentation/pages/templates/slot_editor_sheet.dart';
import 'package:peipal/providers/providers.dart';

void main() {
  Widget wrapSheet({
    TemplateSlot? initialSlot,
    required List<TemplateSlot> existingSlots,
    required ValueChanged<TemplateSlot> onSave,
  }) {
    return ProviderScope(
      overrides: [
        catalogsProvider.overrideWith(
          (ref) async => const <CatalogDefinition>[],
        ),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: SlotEditorSheet(
            initialSlot: initialSlot,
            existingSlots: existingSlots,
            onSave: onSave,
          ),
        ),
      ),
    );
  }

  testWidgets(
      'editing slot with condition referencing deleted field auto-expands advanced settings and allows recovery',
      (tester) async {
    final slotA = TemplateSlot(
      key: '糖尿病病程',
      label: '糖尿病病程',
      type: SlotType.text,
      condition: const Condition(
        field: '有无糖尿病',
        operator: ConditionOperator.equals,
        value: '有',
      ),
    );
    const otherSlot = TemplateSlot(
      key: '既往史',
      label: '既往史',
      type: SlotType.text,
    );

    TemplateSlot? saved;
    await tester.pumpWidget(
      wrapSheet(
        initialSlot: slotA,
        existingSlots: [otherSlot, slotA],
        onSave: (s) => saved = s,
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);

    // Broken condition automatically expands "高级设置" so the error is visible
    await tester.drag(find.byType(ListView), const Offset(0, -400));
    await tester.pumpAndSettle();

    expect(find.textContaining('原前置字段「有无糖尿病」已删除'), findsOneWidget);

    // Submitting without fixing or disabling the broken condition is blocked
    await tester.tap(find.text('保存'));
    await tester.pump();
    expect(saved, isNull);

    // Wait for toast overlay to dismiss
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();

    // Disabling condition allows saving cleanly
    await tester.ensureVisible(find.byType(Switch));
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(saved, isNotNull);
    expect(saved!.condition, isNull);
  });

  testWidgets(
      'enabling condition on first slot selects another candidate instead of itself',
      (tester) async {
    const firstSlot = TemplateSlot(
      key: '主诉',
      label: '主诉',
      type: SlotType.text,
    );
    const secondSlot = TemplateSlot(
      key: '性别',
      label: '性别',
      type: SlotType.dropdown,
      options: ['男', '女'],
    );

    TemplateSlot? saved;
    await tester.pumpWidget(
      wrapSheet(
        initialSlot: firstSlot,
        existingSlots: [firstSlot, secondSlot],
        onSave: (s) => saved = s,
      ),
    );
    await tester.pumpAndSettle();

    // Advanced settings collapsed by default; tap to expand
    expect(find.byType(Switch), findsNothing);
    await tester.tap(find.text('高级设置'));
    await tester.pumpAndSettle();

    await tester.drag(find.byType(ListView), const Offset(0, -400));
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.byType(Switch));
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);

    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(saved, isNotNull);
    expect(saved!.condition?.field, '性别');
  });

  testWidgets('enabling condition when no other slots exist does not crash',
      (tester) async {
    const onlySlot = TemplateSlot(
      key: '唯一字段',
      label: '唯一字段',
      type: SlotType.text,
    );

    await tester.pumpWidget(
      wrapSheet(
        initialSlot: onlySlot,
        existingSlots: [onlySlot],
        onSave: (_) {},
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('高级设置'));
    await tester.pumpAndSettle();

    await tester.drag(find.byType(ListView), const Offset(0, -400));
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.byType(Switch));
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('暂无可选前置字段'), findsOneWidget);
  });

  testWidgets(
      '4-kind segmented selector toggles options input and preserves slot key on rename',
      (tester) async {
    const existing = TemplateSlot(
      key: '查体',
      label: '查体',
      type: SlotType.multiline,
    );
    TemplateSlot? saved;
    await tester.pumpWidget(
      wrapSheet(
        initialSlot: existing,
        existingSlots: const [existing],
        onSave: (s) => saved = s,
      ),
    );
    await tester.pumpAndSettle();

    // Options box hidden for text/multiline
    expect(find.text('可选选项（每行一个）'), findsNothing);

    // Switch to 单选 -> options box appears
    await tester.tap(find.text('单选'));
    await tester.pumpAndSettle();
    expect(find.text('可选选项（每行一个）'), findsOneWidget);

    // Rename label and fill options
    final nameField = find.byType(TextField).first;
    await tester.enterText(nameField, '专科查体');
    final optionsField = find.byType(TextField).at(1);
    await tester.enterText(optionsField, '正常\n异常');
    await tester.pumpAndSettle();

    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(saved, isNotNull);
    expect(saved!.key, '查体'); // Original key locked!
    expect(saved!.label, '专科查体');
    expect(saved!.type, SlotType.dropdown);
    expect(saved!.options, ['正常', '异常']);
  });
}
