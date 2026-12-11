import 'dart:convert';
import 'dart:math';

import 'package:uuid/uuid.dart';

import 'template.dart';

const _uuid = Uuid();

class PipelineNode {
  final String id;
  String label;
  int col;
  int row;
  List<String> slotKeys;
  int group;
  String prompt;

  PipelineNode({
    String? id,
    required this.label,
    this.col = 0,
    this.row = 0,
    List<String>? slotKeys,
    this.group = 0,
    this.prompt = '',
  })  : id = id ?? _uuid.v4(),
        slotKeys = slotKeys ?? [];

  bool get isGrouped => group > 0;

  String get unitKey => isGrouped ? 'group_$group' : 'node_$id';

  Map<String, dynamic> toJson() => {
        'id': id,
        'label': label,
        'col': col,
        'row': row,
        'slotKeys': slotKeys,
        'group': group,
        if (prompt.isNotEmpty) 'prompt': prompt,
      };

  factory PipelineNode.fromJson(Map<String, dynamic> json) => PipelineNode(
        id: json['id'] as String,
        label: json['label'] as String? ?? '',
        col: json['col'] as int? ?? 0,
        row: json['row'] as int? ?? 0,
        slotKeys: json['slotKeys'] != null
            ? List<String>.from(json['slotKeys'])
            : [],
        group: json['group'] as int? ?? 0,
        prompt: json['prompt'] as String? ?? '',
      );
}

class PipelineEdge {
  final String from;
  final String to;

  const PipelineEdge({required this.from, required this.to});

  Map<String, dynamic> toJson() => {'from': from, 'to': to};
  factory PipelineEdge.fromJson(Map<String, dynamic> json) =>
      PipelineEdge(from: json['from'] as String, to: json['to'] as String);
}

/// Resolved execution step computed by topological sort over [PipelineGraph].
class PipelineTopoStep {
  final int stepIndex; // 1-based
  final String unitKey;
  final String title;
  final List<String> slotKeys;
  final List<String> nodeIds;
  final int? groupId;

  const PipelineTopoStep({
    required this.stepIndex,
    required this.unitKey,
    required this.title,
    required this.slotKeys,
    required this.nodeIds,
    this.groupId,
  });
}

class PipelineGraph {
  List<PipelineNode> nodes;
  List<PipelineEdge> edges;
  Map<int, String> groupPrompts;

  PipelineGraph({
    List<PipelineNode>? nodes,
    List<PipelineEdge>? edges,
    Map<int, String>? groupPrompts,
  })  : nodes = nodes ?? [],
        edges = edges ?? [],
        groupPrompts = groupPrompts ?? {};

  PipelineGraph deepCopy() => PipelineGraph.fromJsonString(toJsonString());

  /// Returns a guaranteed-unused positive group ID (never collides with existing groups).
  int nextGroupId() {
    var maxId = 0;
    for (final n in nodes) {
      if (n.group > maxId) maxId = n.group;
    }
    for (final k in groupPrompts.keys) {
      if (k > maxId) maxId = k;
    }
    return maxId + 1;
  }

  /// Removes references to deleted slots from all nodes and drops stale edges.
  void pruneDeletedSlots(Set<String> validSlotKeys) {
    for (final n in nodes) {
      n.slotKeys.removeWhere((k) => !validSlotKeys.contains(k));
    }
    final validNodeIds = nodes.map((n) => n.id).toSet();
    edges.removeWhere(
      (e) => !validNodeIds.contains(e.from) || !validNodeIds.contains(e.to),
    );
  }

  /// Returns slots from [allSlots] that are not assigned to any node yet.
  List<TemplateSlot> unassignedSlots(List<TemplateSlot> allSlots) {
    final assigned = <String>{
      for (final n in nodes) ...n.slotKeys,
    };
    return allSlots.where((s) => !assigned.contains(s.key)).toList();
  }

  /// Checks whether adding an edge `fromNodeId -> toNodeId` would introduce a
  /// cycle at the execution-unit (node/group) level.
  bool wouldCreateCycle(String fromNodeId, String toNodeId) {
    final nodeById = {for (final n in nodes) n.id: n};
    final fromNode = nodeById[fromNodeId];
    final toNode = nodeById[toNodeId];
    if (fromNode == null || toNode == null) return false;

    final fromUnit = fromNode.unitKey;
    final toUnit = toNode.unitKey;
    if (fromUnit == toUnit) return true;

    final adj = <String, Set<String>>{};
    for (final e in edges) {
      final f = nodeById[e.from];
      final t = nodeById[e.to];
      if (f == null || t == null) continue;
      if (f.unitKey != t.unitKey) {
        adj.putIfAbsent(f.unitKey, () => <String>{}).add(t.unitKey);
      }
    }

    // Check if fromUnit is already reachable from toUnit.
    final visited = <String>{};
    final stack = <String>[toUnit];
    while (stack.isNotEmpty) {
      final cur = stack.removeLast();
      if (cur == fromUnit) return true;
      if (!visited.add(cur)) continue;
      for (final next in adj[cur] ?? const <String>{}) {
        if (!visited.contains(next)) stack.add(next);
      }
    }
    return false;
  }

  /// Computes execution order matching `PipelineExecutor.planBatches`.
  /// Nodes with empty `slotKeys` (e.g. 起点) are skipped in the step count.
  List<PipelineTopoStep> computeTopologicalSteps(List<TemplateSlot> allSlots) {
    final validKeys = {for (final s in allSlots) s.key};
    final effectiveNodes = nodes
        .where((n) => n.slotKeys.any(validKeys.contains))
        .toList();
    if (effectiveNodes.isEmpty) return const [];

    final nodeById = {for (final n in nodes) n.id: n};
    final units = <String, _TopoUnit>{};
    for (final node in effectiveNodes) {
      final key = node.unitKey;
      final existing = units[key];
      if (existing == null) {
        units[key] = _TopoUnit(
          key: key,
          col: node.col,
          row: node.row,
          nodes: [node],
          groupId: node.isGrouped ? node.group : null,
        );
      } else {
        existing.nodes.add(node);
        if (node.col < existing.col) existing.col = node.col;
        if (node.row < existing.row) existing.row = node.row;
      }
    }

    final inDegree = <String, int>{for (final k in units.keys) k: 0};
    final adj = <String, Set<String>>{for (final k in units.keys) k: <String>{}};
    for (final edge in edges) {
      final f = nodeById[edge.from];
      final t = nodeById[edge.to];
      if (f == null || t == null) continue;
      final fk = f.unitKey;
      final tk = t.unitKey;
      if (fk != tk && units.containsKey(fk) && units.containsKey(tk)) {
        if (adj[fk]!.add(tk)) {
          inDegree[tk] = (inDegree[tk] ?? 0) + 1;
        }
      }
    }

    final ready = units.keys.where((k) => inDegree[k] == 0).toList();
    void sortReady() {
      ready.sort((a, b) {
        final ua = units[a]!;
        final ub = units[b]!;
        final c = ua.col.compareTo(ub.col);
        return c != 0 ? c : ua.row.compareTo(ub.row);
      });
    }

    sortReady();

    final ordered = <_TopoUnit>[];
    while (ready.isNotEmpty) {
      final cur = ready.removeAt(0);
      ordered.add(units[cur]!);
      for (final nxt in adj[cur] ?? const <String>{}) {
        inDegree[nxt] = (inDegree[nxt] ?? 1) - 1;
        if (inDegree[nxt] == 0) {
          ready.add(nxt);
          sortReady();
        }
      }
    }
    if (ordered.length < units.length) {
      for (final u in units.values) {
        if (!ordered.contains(u)) ordered.add(u);
      }
    }

    final assigned = <String>{};
    final steps = <PipelineTopoStep>[];
    for (final u in ordered) {
      final stepSlots = <String>[];
      for (final n in u.nodes) {
        for (final k in n.slotKeys) {
          if (validKeys.contains(k) && assigned.add(k)) {
            stepSlots.add(k);
          }
        }
      }
      if (stepSlots.isEmpty) continue;
      final title = u.groupId != null
          ? u.nodes.map((n) => n.label).where((l) => l.isNotEmpty).join('+')
          : u.nodes.first.label;
      steps.add(
        PipelineTopoStep(
          stepIndex: steps.length + 1,
          unitKey: u.key,
          title: title.isEmpty ? '步骤 ${steps.length + 1}' : title,
          slotKeys: stepSlots,
          nodeIds: u.nodes.map((n) => n.id).toList(),
          groupId: u.groupId,
        ),
      );
    }
    return steps;
  }

  /// Auto-arranges all nodes/groups top-to-bottom by longest DAG path depth so
  /// workflows fit naturally on portrait mobile screens without overlapping cards.
  void autoLayout() {
    if (nodes.isEmpty) return;

    final nodeById = {for (final n in nodes) n.id: n};
    final units = <String, _TopoUnit>{};
    for (final n in nodes) {
      final k = n.unitKey;
      final ex = units[k];
      if (ex == null) {
        units[k] = _TopoUnit(
          key: k,
          col: n.col,
          row: n.row,
          nodes: [n],
          groupId: n.isGrouped ? n.group : null,
        );
      } else {
        ex.nodes.add(n);
        ex.col = min(ex.col, n.col);
        ex.row = min(ex.row, n.row);
      }
    }

    final inDegree = <String, int>{for (final k in units.keys) k: 0};
    final adj = <String, Set<String>>{for (final k in units.keys) k: <String>{}};
    for (final e in edges) {
      final f = nodeById[e.from];
      final t = nodeById[e.to];
      if (f == null || t == null) continue;
      final fk = f.unitKey;
      final tk = t.unitKey;
      if (fk != tk && units.containsKey(fk) && units.containsKey(tk)) {
        if (adj[fk]!.add(tk)) {
          inDegree[tk] = (inDegree[tk] ?? 0) + 1;
        }
      }
    }

    final hasStartNode = units.values.any(
      (u) => u.groupId == null && u.nodes.first.slotKeys.isEmpty,
    );

    final depth = <String, int>{};
    final queue = <String>[];
    for (final entry in inDegree.entries) {
      if (entry.value == 0) {
        final u = units[entry.key]!;
        final isStart = u.groupId == null && u.nodes.first.slotKeys.isEmpty;
        depth[entry.key] = (hasStartNode && !isStart) ? 1 : 0;
        queue.add(entry.key);
      }
    }

    final remainingIn = Map<String, int>.from(inDegree);
    var head = 0;
    while (head < queue.length) {
      final cur = queue[head++];
      final curDepth = depth[cur] ?? 0;
      for (final nxt in adj[cur] ?? const <String>{}) {
        depth[nxt] = max(depth[nxt] ?? 0, curDepth + 1);
        remainingIn[nxt] = (remainingIn[nxt] ?? 1) - 1;
        if (remainingIn[nxt] == 0) {
          queue.add(nxt);
        }
      }
    }

    for (final k in units.keys) {
      depth.putIfAbsent(k, () => hasStartNode ? 1 : 0);
    }

    final byLayer = <int, List<_TopoUnit>>{};
    for (final entry in units.entries) {
      final layer = depth[entry.key] ?? 0;
      byLayer.putIfAbsent(layer, () => []).add(entry.value);
    }

    // Stack layers vertically (row increases with depth). Within each layer,
    // keep nodes vertical-friendly (at most 2 columns wide on mobile screens).
    const maxColsPerLayer = 2;
    final sortedLayers = byLayer.keys.toList()..sort();
    var nextRow = 0;
    for (final layer in sortedLayers) {
      final list = byLayer[layer]!;
      list.sort((a, b) {
        final r = a.row.compareTo(b.row);
        return r != 0 ? r : a.col.compareTo(b.col);
      });

      if (list.length == 1) {
        final u = list.first;
        for (final n in u.nodes) {
          n.col = 0;
          n.row = nextRow;
        }
        nextRow += u.groupId != null ? 2 : 1;
      } else {
        for (var i = 0; i < list.length; i += maxColsPerLayer) {
          final sliceEnd = min(i + maxColsPerLayer, list.length);
          var rowHasGroup = false;
          for (var j = i; j < sliceEnd; j++) {
            final u = list[j];
            final col = j - i;
            if (u.groupId != null) rowHasGroup = true;
            for (final n in u.nodes) {
              n.col = col;
              n.row = nextRow;
            }
          }
          nextRow += rowHasGroup ? 2 : 1;
        }
      }
    }
  }

  String toJsonString() => jsonEncode({
        'nodes': nodes.map((n) => n.toJson()).toList(),
        'edges': edges.map((e) => e.toJson()).toList(),
        if (groupPrompts.isNotEmpty)
          'groupPrompts':
              groupPrompts.map((k, v) => MapEntry(k.toString(), v)),
      });

  factory PipelineGraph.fromJsonString(String json) {
    if (json.isEmpty) return PipelineGraph();
    final map = jsonDecode(json) as Map<String, dynamic>;
    final rawGroupPrompts = map['groupPrompts'] as Map<String, dynamic>?;
    return PipelineGraph(
      nodes: (map['nodes'] as List?)
              ?.map((n) => PipelineNode.fromJson(n))
              .toList() ??
          [],
      edges: (map['edges'] as List?)
              ?.map((e) => PipelineEdge.fromJson(e))
              .toList() ??
          [],
      groupPrompts: rawGroupPrompts
              ?.map((k, v) => MapEntry(int.parse(k), v.toString())) ??
          {},
    );
  }
}

class _TopoUnit {
  final String key;
  int col;
  int row;
  final List<PipelineNode> nodes;
  final int? groupId;

  _TopoUnit({
    required this.key,
    required this.col,
    required this.row,
    required this.nodes,
    this.groupId,
  });
}
