import '../../../domain/models/template.dart';
import '../engine_c/engine_c_differ.dart';
import 'hub_service.dart';

/// Matches Hub listings/payloads against a locally selected structure [Template]
/// so the generation wizard's Step 2 ("内容模板") can distinguish content
/// templates that can be imported directly from those that need AI migration.
class HubStructureMatcher {
  const HubStructureMatcher._();

  /// Authoritative check once the full Hub payload is fetched:
  /// matches iff Engine C's slot-signature check agrees they are compatible.
  static bool matchesExact(Template local, Template incomingStructure) {
    return EngineCDiffer.areSlotsSignatureEqual(
      local.slots,
      incomingStructure.slots,
    );
  }

  /// Fast heuristic check on a Hub summary (used to sort & tag list cards
  /// before fetching full payloads).
  static bool matchesSummary(Template local, HubStructureSummary? summary) {
    if (summary == null) return false;
    if (summary.id.isNotEmpty && summary.id == local.id) return true;
    if (local.slots.isEmpty) return false;
    if (summary.slotCount > 0 && summary.slotCount != local.slots.length) {
      return false;
    }
    if (summary.slotLabels.isEmpty) {
      return summary.name.trim().isNotEmpty &&
          summary.name.trim() == local.name.trim() &&
          (summary.slotCount == 0 || summary.slotCount == local.slots.length);
    }
    final localLabelSet = local.sortedSlots
        .map((s) => s.label.trim())
        .where((s) => s.isNotEmpty)
        .toSet();
    return summary.slotLabels.every((l) => localLabelSet.contains(l.trim()));
  }

  /// Checks whether a Hub document group's structure summary matches [local].
  static bool matchesGroupSummary(Template local, HubDocumentGroup group) {
    if (group.id.isNotEmpty && group.id == local.id) return true;
    for (final item in group.items) {
      if (item.summary.structure != null) {
        return matchesSummary(local, item.summary.structure);
      }
    }
    return false;
  }

  /// Aligns a single-unit selected Hub payload's structure `id` and `name` to
  /// [target] after [matchesExact] has succeeded, so Engine C binds the
  /// imported content template directly under [target] even if the user
  /// renamed their local structure template.
  static Map<String, dynamic> retargetPayloadStructure(
    Map<String, dynamic> payload,
    Template target,
  ) {
    final out = Map<String, dynamic>.from(payload);
    final rawUnits = out['structure_units'];
    if (rawUnits is! List || rawUnits.length != 1) return out;
    final unit = Map<String, dynamic>.from(rawUnits.single as Map);
    final rawStructure = unit['structure'];
    if (rawStructure is! Map) return out;
    final structure = Map<String, dynamic>.from(rawStructure);
    structure['id'] = target.id;
    structure['name'] = target.name;
    unit['structure'] = structure;
    out['structure_units'] = [unit];
    return out;
  }
}
