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
        home: SlotEditorSheet(
          initialSlot: initialSlot,
          existingSlots: existingSlots,
          onSave: onSave,
        ),
      ),
    );
  }

  testWidgets(
      'editing slot with condition referencing deleted field does not crash and allows recovery',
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

    // Scroll down to condition section
    await tester.drag(find.byType(ListView), const Offset(0, -500));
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

    await tester.drag(find.byType(ListView), const Offset(0, -500));
    await tester.pumpAndSettle();

    await tester.tap(find.textContaining('字段跳题与依赖条件'));
    await tester.pumpAndSettle();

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

    await tester.drag(find.byType(ListView), const Offset(0, -500));
    await tester.pumpAndSettle();

    await tester.tap(find.textContaining('字段跳题与依赖条件'));
    await tester.pumpAndSettle();

    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('暂无可选前置字段'), findsOneWidget);
  });
}
