import 'template.dart';

enum SlotTagTone { neutral, accent, warning, danger }

class SlotDisplayTag {
  final String label;
  final SlotTagTone tone;

  const SlotDisplayTag(this.label, this.tone);
}

/// Builds restrained, noise-free display tags for a [TemplateSlot] row.
/// Plain text slots with no extra configuration return an empty list.
List<SlotDisplayTag> buildSlotDisplayTags({
  required TemplateSlot slot,
  required List<TemplateSlot> allSlots,
  Map<String, String> catalogNameById = const {},
}) {
  final tags = <SlotDisplayTag>[];

  final typeTag = switch (slot.type) {
    SlotType.dropdown || SlotType.typedChoice => '单选',
    SlotType.checkbox => '多选',
    SlotType.date => '日期',
    SlotType.text || SlotType.multiline => null,
  };
  if (typeTag != null) {
    tags.add(SlotDisplayTag(typeTag, SlotTagTone.neutral));
  }

  final dv = slot.defaultValue?.trim() ?? '';
  if (dv.isNotEmpty) {
    final short = dv.length > 8 ? '${dv.substring(0, 8)}…' : dv;
    tags.add(SlotDisplayTag('默认: $short', SlotTagTone.neutral));
  }

  final cat = slot.catalogType?.trim() ?? '';
  if (cat.isNotEmpty) {
    tags.add(
      SlotDisplayTag(catalogNameById[cat] ?? cat, SlotTagTone.accent),
    );
  }

  if (slot.condition != null) {
    final valid = allSlots
        .any((s) => s.key != slot.key && s.key == slot.condition!.field);
    tags.add(
      valid
          ? const SlotDisplayTag('条件', SlotTagTone.warning)
          : const SlotDisplayTag('⚠ 条件失效', SlotTagTone.danger),
    );
  }

  return tags;
}
