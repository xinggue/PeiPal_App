import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:peipal/presentation/widgets/common/app_sheet.dart';
import 'package:peipal/presentation/widgets/common/app_toast.dart';

import '../../../../domain/models/pipeline_graph.dart';
import '../../../../domain/models/template.dart';

/// ComfyUI-style interactive node & wire canvas for [PipelineGraph]:
/// - Dot-grid canvas with pinch-to-zoom & pan via [InteractiveViewer]
/// - Direct drag-to-move for nodes, groups, and multi-selection with grid snap
/// - Sleek 12px ports with 44px touch targets, cycle detection, and smooth Bezier wires
/// - Live topological execution badges (#1, #2, ...) & bottom execution chain preview
/// - One-tap topological auto-layout, fit-to-view, and unassigned slot quick-assign
class PipelineGrid extends StatefulWidget {
  final PipelineGraph graph;
  final List<TemplateSlot> allSlots;
  final Set<String> assignedSlots;
  final void Function() onChanged;
  final bool readOnly;

  const PipelineGrid({
    super.key,
    required this.graph,
    required this.allSlots,
    required this.assignedSlots,
    required this.onChanged,
    this.readOnly = false,
  });

  static const double gridW = 228.0;
  static const double gridH = 88.0;
  static const double pad = 56.0;
  static const double nodeW = 164.0;
  static const double nodeH = 68.0;
  static const double folderH = 124.0;
  static const double portD = 12.0;
  static const double portHitSize = 44.0;
  static const double portHitPad = portHitSize / 2;

  @override
  State<PipelineGrid> createState() => _PipelineGridState();
}

class _PipelineGridState extends State<PipelineGrid> {
  final TransformationController _txCtrl = TransformationController();
  Size _viewportSize = const Size(380, 520);

  String? _connectingFromNodeId;
  String? _activeNodeId;
  int? _activeGroupId;

  bool _selectMode = false;
  final Set<String> _selectedIds = {};

  // Live drag tracking in canvas coordinates
  String? _draggingNodeId;
  int? _draggingGroupId;
  bool _draggingSelection = false;
  Offset _dragPixelDelta = Offset.zero;
  double _currentScale = 1.0;

  @override
  void initState() {
    super.initState();
    _txCtrl.addListener(_onTransformChanged);
  }

  @override
  void dispose() {
    _txCtrl.removeListener(_onTransformChanged);
    _txCtrl.dispose();
    super.dispose();
  }

  void _onTransformChanged() {
    final s = _txCtrl.value.getMaxScaleOnAxis();
    if ((s - _currentScale).abs() > 0.01 && mounted) {
      setState(() => _currentScale = s);
    }
  }

  int get _maxCol =>
      widget.graph.nodes.fold(0, (m, n) => n.col > m ? n.col : m) + 3;
  int get _maxRow =>
      widget.graph.nodes.fold(0, (m, n) => n.row > m ? n.row : m) + 3;

  Offset _basePos(PipelineNode n) => Offset(
        n.col * PipelineGrid.gridW + PipelineGrid.pad,
        n.row * PipelineGrid.gridH + PipelineGrid.pad,
      );

  bool _isBeingDragged(PipelineNode n) {
    if (_draggingSelection && _selectedIds.contains(n.id)) return true;
    if (_draggingGroupId != null && n.group == _draggingGroupId) return true;
    if (_draggingNodeId != null && n.id == _draggingNodeId) return true;
    return false;
  }

  Offset _folderPos(PipelineNode n) {
    final anchor = n.isGrouped
        ? (widget.graph.nodes.where((x) => x.group == n.group).firstOrNull ?? n)
        : n;
    final p = _basePos(anchor);
    if (_isBeingDragged(anchor) || _isBeingDragged(n)) {
      return Offset(
        max(16.0, p.dx + _dragPixelDelta.dx),
        max(16.0, p.dy + _dragPixelDelta.dy),
      );
    }
    return p;
  }

  Rect _rect(PipelineNode n) {
    final p = _folderPos(n);
    return n.isGrouped
        ? Rect.fromLTWH(p.dx, p.dy, PipelineGrid.nodeW, PipelineGrid.folderH)
        : Rect.fromLTWH(p.dx, p.dy, PipelineGrid.nodeW, PipelineGrid.nodeH);
  }

  void _syncAssignedSlots() {
    widget.assignedSlots
      ..clear()
      ..addAll(widget.graph.nodes.expand((n) => n.slotKeys));
  }

  void _notifyGraphChanged() {
    _syncAssignedSlots();
    widget.onChanged();
    if (mounted) setState(() {});
  }

  List<int> _groupIds() => widget.graph.nodes
      .where((n) => n.isGrouped)
      .map((n) => n.group)
      .toSet()
      .toList()
    ..sort();

  void _addNode({List<String>? initialSlotKeys, String? label}) {
    final maxR = widget.graph.nodes.isEmpty
        ? 0
        : widget.graph.nodes.fold(0, (m, n) => max(m, n.row)) + 1;
    final node = PipelineNode(
      label: label ?? '新节点',
      col: 0,
      row: maxR,
      slotKeys: initialSlotKeys ?? [],
    );
    widget.graph.nodes.add(node);
    _activeNodeId = node.id;
    _activeGroupId = null;
    _notifyGraphChanged();
  }

  void _removeNodeById(String id) {
    final idx = widget.graph.nodes.indexWhere((n) => n.id == id);
    if (idx < 0) return;
    widget.graph.edges.removeWhere((e) => e.from == id || e.to == id);
    widget.graph.nodes.removeAt(idx);
    if (_activeNodeId == id) _activeNodeId = null;
    if (_connectingFromNodeId == id) _connectingFromNodeId = null;
    _notifyGraphChanged();
  }

  void _removeGroup(int gid) {
    final ids = widget.graph.nodes
        .where((n) => n.group == gid)
        .map((n) => n.id)
        .toSet();
    widget.graph.edges
        .removeWhere((e) => ids.contains(e.from) || ids.contains(e.to));
    widget.graph.nodes.removeWhere((n) => n.group == gid);
    widget.graph.groupPrompts.remove(gid);
    if (_activeGroupId == gid) _activeGroupId = null;
    if (_connectingFromNodeId != null && ids.contains(_connectingFromNodeId)) {
      _connectingFromNodeId = null;
    }
    _notifyGraphChanged();
  }

  void _groupSelected() {
    if (_selectedIds.length < 2) return;
    final gid = widget.graph.nextGroupId();
    for (final n in widget.graph.nodes) {
      if (_selectedIds.contains(n.id)) {
        n.group = gid;
      }
    }
    _selectedIds.clear();
    _selectMode = false;
    _activeNodeId = null;
    _activeGroupId = gid;
    _notifyGraphChanged();
  }

  void _ungroup(int gid) {
    final members = widget.graph.nodes.where((n) => n.group == gid).toList();
    if (members.isEmpty) return;
    final baseCol = members.first.col;
    final baseRow = members.first.row;
    for (var i = 0; i < members.length; i++) {
      members[i].group = 0;
      members[i].col = baseCol;
      members[i].row = baseRow + i;
    }
    widget.graph.groupPrompts.remove(gid);
    if (_activeGroupId == gid) _activeGroupId = null;
    _notifyGraphChanged();
  }

  void _deleteSelected() {
    final ids = Set<String>.from(_selectedIds);
    widget.graph.edges
        .removeWhere((e) => ids.contains(e.from) || ids.contains(e.to));
    widget.graph.nodes.removeWhere((n) => ids.contains(n.id));
    _selectedIds.clear();
    _selectMode = false;
    _activeNodeId = null;
    _notifyGraphChanged();
  }

  void _autoLayout() {
    widget.graph.autoLayout();
    _notifyGraphChanged();
    WidgetsBinding.instance.addPostFrameCallback((_) => _fitToView());
    showAppToast(context, '已按纵向拓扑自动整理');
  }

  void _resetPipeline() {
    widget.graph.nodes.clear();
    widget.graph.edges.clear();
    widget.graph.groupPrompts.clear();
    final start = PipelineNode(label: '起点', col: 0, row: 0);
    widget.graph.nodes.add(start);
    for (int i = 0; i < widget.allSlots.length; i++) {
      final slot = widget.allSlots[i];
      widget.graph.nodes.add(
        PipelineNode(
          label: slot.label,
          slotKeys: [slot.key],
          col: 0,
          row: i + 1,
        ),
      );
    }
    _selectMode = false;
    _selectedIds.clear();
    _activeNodeId = null;
    _activeGroupId = null;
    _connectingFromNodeId = null;
    _notifyGraphChanged();
    WidgetsBinding.instance.addPostFrameCallback((_) => _fitToView());
  }

  void _showNodeLongPressMenu(PipelineNode node) {
    if (widget.readOnly) {
      _previewReadOnly(node.label, node.prompt, node.slotKeys);
      return;
    }
    HapticFeedback.mediumImpact();
    showAppSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 6, 18, 10),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  node.label.isEmpty ? '节点' : node.label,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: const Text('编辑节点'),
              onTap: () {
                Navigator.pop(ctx);
                _editNode(node);
              },
            ),
            ListTile(
              leading: const Icon(Icons.timeline_rounded),
              title: const Text('从此处连线'),
              onTap: () {
                Navigator.pop(ctx);
                setState(() {
                  _connectingFromNodeId = node.id;
                  _activeNodeId = null;
                  _activeGroupId = null;
                });
              },
            ),
            ListTile(
              leading: const Icon(Icons.checklist_rounded),
              title: const Text('多选并成组'),
              onTap: () {
                Navigator.pop(ctx);
                setState(() {
                  _selectMode = true;
                  _selectedIds.add(node.id);
                  _activeNodeId = null;
                  _activeGroupId = null;
                });
              },
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline, color: Colors.red),
              title: const Text('删除节点', style: TextStyle(color: Colors.red)),
              onTap: () {
                Navigator.pop(ctx);
                _removeNodeById(node.id);
              },
            ),
          ],
        ),
      ),
    );
  }

  void _showFolderLongPressMenu(int gid) {
    final members = widget.graph.nodes.where((n) => n.group == gid).toList();
    if (members.isEmpty) return;
    if (widget.readOnly) {
      _editGroupPrompt(gid);
      return;
    }
    HapticFeedback.mediumImpact();
    showAppSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 6, 18, 10),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  '分组 (${members.length} 个节点)',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.edit_note_outlined),
              title: const Text('编辑分组提示词'),
              onTap: () {
                Navigator.pop(ctx);
                _editGroupPrompt(gid);
              },
            ),
            ListTile(
              leading: const Icon(Icons.timeline_rounded),
              title: const Text('从此处连线'),
              onTap: () {
                Navigator.pop(ctx);
                setState(() {
                  _connectingFromNodeId = members.first.id;
                  _activeNodeId = null;
                  _activeGroupId = null;
                });
              },
            ),
            ListTile(
              leading: const Icon(Icons.group_remove_outlined, color: Colors.purple),
              title: const Text('取消成组', style: TextStyle(color: Colors.purple)),
              onTap: () {
                Navigator.pop(ctx);
                _ungroup(gid);
              },
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline, color: Colors.red),
              title: const Text('删除整个分组', style: TextStyle(color: Colors.red)),
              onTap: () {
                Navigator.pop(ctx);
                _removeGroup(gid);
              },
            ),
          ],
        ),
      ),
    );
  }

  void _setZoom(double targetScale) {
    final clamped = targetScale.clamp(0.45, 1.8);
    final cur = _txCtrl.value;
    final curScale = cur.getMaxScaleOnAxis().clamp(0.45, 1.8);
    final ratio = clamped / curScale;
    final cx = _viewportSize.width / 2;
    final cy = _viewportSize.height / 2;
    final tx = cx - (cx - cur.storage[12]) * ratio;
    final ty = cy - (cy - cur.storage[13]) * ratio;
    _txCtrl.value = Matrix4.translationValues(tx, ty, 0)
      ..multiply(Matrix4.diagonal3Values(clamped, clamped, 1));
  }

  void _fitToView() {
    if (widget.graph.nodes.isEmpty ||
        _viewportSize.width <= 0 ||
        _viewportSize.height <= 0) {
      return;
    }
    double minX = double.infinity;
    double minY = double.infinity;
    double maxX = double.negativeInfinity;
    double maxY = double.negativeInfinity;

    for (final n in widget.graph.nodes) {
      final r = _rect(n);
      minX = min(minX, r.left - 24);
      minY = min(minY, r.top - 24);
      maxX = max(maxX, r.right + 24);
      maxY = max(maxY, r.bottom + 24);
    }

    final contentW = max(120.0, maxX - minX);
    final contentH = max(120.0, maxY - minY);
    final scaleX = (_viewportSize.width - 32) / contentW;
    final scaleY = (_viewportSize.height - 80) / contentH;
    final scale = min(scaleX, scaleY).clamp(0.5, 1.05);

    final tx = (_viewportSize.width - contentW * scale) / 2 - minX * scale;
    final ty = (_viewportSize.height - contentH * scale) / 2 - minY * scale;

    _txCtrl.value = Matrix4.translationValues(tx, ty, 0)
      ..multiply(Matrix4.diagonal3Values(scale, scale, 1));
  }

  void _onPortTap(String nodeId, {required bool isOutput}) {
    if (widget.readOnly || _selectMode) return;

    if (_connectingFromNodeId == null) {
      if (isOutput) {
        setState(() {
          _connectingFromNodeId = nodeId;
          _activeNodeId = null;
          _activeGroupId = null;
        });
      }
      return;
    }

    if (!isOutput) {
      final fromId = _connectingFromNodeId!;
      final toId = nodeId;
      final nodeById = {for (final n in widget.graph.nodes) n.id: n};
      final fromNode = nodeById[fromId];
      final toNode = nodeById[toId];

      if (fromNode == null || toNode == null || fromNode.unitKey == toNode.unitKey) {
        setState(() => _connectingFromNodeId = null);
        return;
      }

      // Check existing edge between the two execution units
      final existingEdges = widget.graph.edges.where((e) {
        final ef = nodeById[e.from];
        final et = nodeById[e.to];
        return ef?.unitKey == fromNode.unitKey && et?.unitKey == toNode.unitKey;
      }).toList();

      if (existingEdges.isNotEmpty) {
        widget.graph.edges.removeWhere((e) => existingEdges.contains(e));
        _connectingFromNodeId = null;
        _notifyGraphChanged();
        showAppToast(context, '已断开连线');
        return;
      }

      if (widget.graph.wouldCreateCycle(fromId, toId)) {
        setState(() => _connectingFromNodeId = null);
        showAppToast(context, '不能形成循环连线');
        return;
      }

      widget.graph.edges.add(PipelineEdge(from: fromId, to: toId));
      _connectingFromNodeId = null;
      _notifyGraphChanged();
    } else {
      // Tapping another output port switches source, tapping same cancels
      setState(() {
        _connectingFromNodeId =
            _connectingFromNodeId == nodeId ? null : nodeId;
      });
    }
  }

  void _onStartDragNode(PipelineNode node) {
    if (widget.readOnly) return;
    setState(() {
      _dragPixelDelta = Offset.zero;
      if (_selectMode && _selectedIds.contains(node.id)) {
        _draggingSelection = true;
        _draggingNodeId = null;
        _draggingGroupId = null;
      } else {
        _draggingSelection = false;
        _draggingNodeId = node.id;
        _draggingGroupId = null;
      }
    });
  }

  void _onStartDragGroup(int gid) {
    if (widget.readOnly) return;
    setState(() {
      _dragPixelDelta = Offset.zero;
      _draggingSelection = false;
      _draggingNodeId = null;
      _draggingGroupId = gid;
    });
  }

  void _onUpdateDrag(DragUpdateDetails d) {
    if (widget.readOnly) return;
    final scale = _txCtrl.value.getMaxScaleOnAxis().clamp(0.45, 2.0);
    setState(() {
      _dragPixelDelta += Offset(d.delta.dx / scale, d.delta.dy / scale);
    });
  }

  void _onEndDrag() {
    if (widget.readOnly) return;
    final delta = _dragPixelDelta;
    final moved = delta.distance > 4.0;
    if (moved) {
      final targets = <PipelineNode>[];
      if (_draggingSelection) {
        targets.addAll(
          widget.graph.nodes.where((n) => _selectedIds.contains(n.id)),
        );
      } else if (_draggingGroupId != null) {
        targets.addAll(
          widget.graph.nodes.where((n) => n.group == _draggingGroupId),
        );
      } else if (_draggingNodeId != null) {
        final hit = widget.graph.nodes
            .where((n) => n.id == _draggingNodeId)
            .firstOrNull;
        if (hit != null) targets.add(hit);
      }

      if (targets.isNotEmpty) {
        if (_draggingGroupId != null) {
          final anchor = targets.first;
          final px = _basePos(anchor) + delta;
          final newCol = max(0, ((px.dx - PipelineGrid.pad) / PipelineGrid.gridW).round());
          final newRow = max(0, ((px.dy - PipelineGrid.pad) / PipelineGrid.gridH).round());
          for (final n in targets) {
            n.col = newCol;
            n.row = newRow;
          }
        } else {
          for (final n in targets) {
            final px = _basePos(n) + delta;
            n.col = max(0, ((px.dx - PipelineGrid.pad) / PipelineGrid.gridW).round());
            n.row = max(0, ((px.dy - PipelineGrid.pad) / PipelineGrid.gridH).round());
          }
        }
      }
    }

    _draggingNodeId = null;
    _draggingGroupId = null;
    _draggingSelection = false;
    _dragPixelDelta = Offset.zero;
    if (moved) {
      _notifyGraphChanged();
    } else {
      setState(() {});
    }
  }

  void _previewReadOnly(String title, String prompt, List<String> keys) {
    final slotLabels = keys
        .map(
          (k) =>
              widget.allSlots.where((s) => s.key == k).firstOrNull?.label ?? k,
        )
        .join('、');
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: SingleChildScrollView(
          child: SelectableText([
            if (slotLabels.isNotEmpty) '包含字段：$slotLabels',
            if (prompt.isNotEmpty) '节点提示词：\n$prompt',
          ].join('\n\n')),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  Future<void> _editNode(PipelineNode node) async {
    if (widget.readOnly) {
      _previewReadOnly(node.label, node.prompt, node.slotKeys);
      return;
    }
    final lc = TextEditingController(text: node.label);
    final pc = TextEditingController(text: node.prompt);
    final sel = Set<String>.from(node.slotKeys);
    final assignedElsewhere = <String>{
      for (final other in widget.graph.nodes)
        if (other.id != node.id) ...other.slotKeys,
    };

    try {
      await showAppSheet<void>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setSheet) {
            final cs = Theme.of(ctx).colorScheme;
            final availableSlots = widget.allSlots
                .where(
                  (s) => sel.contains(s.key) || !assignedElsewhere.contains(s.key),
                )
                .toList();
            return ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(ctx).height * 0.78,
              ),
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  16,
                  8,
                  16,
                  16 + MediaQuery.viewInsetsOf(ctx).bottom,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        const Text(
                          '编辑节点',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const Spacer(),
                        IconButton(
                          icon: const Icon(Icons.close, size: 20),
                          visualDensity: VisualDensity.compact,
                          onPressed: () => Navigator.pop(ctx),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Flexible(
                      child: SingleChildScrollView(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            TextField(
                              controller: lc,
                              decoration: const InputDecoration(
                                labelText: '节点名称',
                                border: OutlineInputBorder(),
                                isDense: true,
                              ),
                            ),
                            const SizedBox(height: 12),
                            Text(
                              '包含字段（已选 ${sel.length}）',
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                            const SizedBox(height: 6),
                            if (availableSlots.isEmpty)
                              Text(
                                '所有字段均已分配到其他节点',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: cs.onSurfaceVariant,
                                ),
                              )
                            else
                              Wrap(
                                spacing: 6,
                                runSpacing: 6,
                                children: [
                                  for (final slot in availableSlots)
                                    FilterChip(
                                      label: Text(
                                        slot.label,
                                        style: const TextStyle(fontSize: 12.5),
                                      ),
                                      selected: sel.contains(slot.key),
                                      visualDensity: VisualDensity.compact,
                                      onSelected: (v) {
                                        setSheet(() {
                                          if (v) {
                                            sel.add(slot.key);
                                          } else {
                                            sel.remove(slot.key);
                                          }
                                        });
                                      },
                                    ),
                                ],
                              ),
                            const SizedBox(height: 14),
                            TextField(
                              controller: pc,
                              maxLines: 3,
                              decoration: const InputDecoration(
                                labelText: '节点提示词（可选）',
                                hintText: '针对本阶段生成的额外说明…',
                                border: OutlineInputBorder(),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    FilledButton(
                      onPressed: () {
                        node.label =
                            lc.text.trim().isEmpty ? '节点' : lc.text.trim();
                        node.prompt = pc.text.trim();
                        node.slotKeys = sel.toList();
                        _notifyGraphChanged();
                        Navigator.pop(ctx);
                      },
                      child: const Text('保存节点'),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      );
    } finally {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        lc.dispose();
        pc.dispose();
      });
    }
  }

  Future<void> _editGroupPrompt(int gid) async {
    final members = widget.graph.nodes.where((n) => n.group == gid).toList();
    if (widget.readOnly) {
      _previewReadOnly(
        members.map((n) => n.label).join('、'),
        [
          widget.graph.groupPrompts[gid] ?? '',
          ...members.map((n) => n.prompt),
        ].where((s) => s.isNotEmpty).join('\n'),
        members.expand((n) => n.slotKeys).toList(),
      );
      return;
    }

    final pc = TextEditingController(
      text: widget.graph.groupPrompts[gid] ?? '',
    );
    try {
      await showAppSheet<void>(
        context: context,
        builder: (ctx) => Padding(
          padding: EdgeInsets.fromLTRB(
            16,
            8,
            16,
            16 + MediaQuery.viewInsetsOf(ctx).bottom,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '分组 (${members.length} 个节点)',
                style:
                    const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  for (final m in members)
                    Chip(
                      label: Text(m.label, style: const TextStyle(fontSize: 12)),
                      visualDensity: VisualDensity.compact,
                    ),
                ],
              ),
              const SizedBox(height: 10),
              TextField(
                controller: pc,
                maxLines: 4,
                decoration: const InputDecoration(
                  labelText: '分组共享提示词（可选）',
                  hintText: '整个分组共享的生成要求…',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              FilledButton(
                onPressed: () {
                  final text = pc.text.trim();
                  if (text.isEmpty) {
                    widget.graph.groupPrompts.remove(gid);
                  } else {
                    widget.graph.groupPrompts[gid] = text;
                  }
                  _notifyGraphChanged();
                  Navigator.pop(ctx);
                },
                child: const Text('保存分组设置'),
              ),
            ],
          ),
        ),
      );
    } finally {
      WidgetsBinding.instance.addPostFrameCallback((_) => pc.dispose());
    }
  }

  void _openUnassignedSheet(List<TemplateSlot> unassigned) {
    if (unassigned.isEmpty || widget.readOnly) return;
    showAppSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '未分配字段 (${unassigned.length})',
                style:
                    const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final s in unassigned)
                    Chip(
                      label: Text(s.label, style: const TextStyle(fontSize: 12)),
                      visualDensity: VisualDensity.compact,
                    ),
                ],
              ),
              const SizedBox(height: 14),
              FilledButton.icon(
                icon: const Icon(Icons.add_box_outlined, size: 18),
                label: const Text('合并放入一个新节点'),
                onPressed: () {
                  Navigator.pop(ctx);
                  _addNode(
                    label: unassigned.length == 1
                        ? unassigned.first.label
                        : '${unassigned.first.label}等${unassigned.length}项',
                    initialSlotKeys: unassigned.map((s) => s.key).toList(),
                  );
                },
              ),
              if (unassigned.length > 1) ...[
                const SizedBox(height: 8),
                OutlinedButton(
                  onPressed: () {
                    Navigator.pop(ctx);
                    for (final s in unassigned) {
                      _addNode(label: s.label, initialSlotKeys: [s.key]);
                    }
                  },
                  child: const Text('逐个创建独立节点'),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final topoSteps = widget.graph.computeTopologicalSteps(widget.allSlots);
    final stepByUnit = {for (final s in topoSteps) s.unitKey: s.stepIndex};
    final slotLabelByKey = {for (final s in widget.allSlots) s.key: s.label};
    final unassigned = widget.graph.unassignedSlots(widget.allSlots);

    if (widget.graph.nodes.isEmpty) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.account_tree_outlined,
              size: 48,
              color: cs.onSurfaceVariant.withValues(alpha: 0.5),
            ),
            const SizedBox(height: 10),
            Text(
              '暂无节点',
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w500,
                color: cs.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              '默认单阶段解析（全部字段一次生成）',
              style: TextStyle(
                fontSize: 12.5,
                color: cs.onSurfaceVariant.withValues(alpha: 0.75),
              ),
            ),
            if (!widget.readOnly) ...[
              const SizedBox(height: 16),
              Wrap(
                spacing: 10,
                children: [
                  FilledButton.icon(
                    icon: const Icon(Icons.auto_awesome_mosaic_outlined, size: 18),
                    label: const Text('初始化节点画布'),
                    onPressed: _resetPipeline,
                  ),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.add, size: 18),
                    label: const Text('新增空白节点'),
                    onPressed: () => _addNode(),
                  ),
                ],
              ),
            ],
          ],
        ),
      );
    }

    final cw = max(720.0, _maxCol * PipelineGrid.gridW + 240.0);
    final ch = max(520.0, _maxRow * PipelineGrid.gridH + 240.0);
    final nodeById = {for (final n in widget.graph.nodes) n.id: n};
    final connectingUnitKey = _connectingFromNodeId != null
        ? nodeById[_connectingFromNodeId]?.unitKey
        : null;

    return Column(
      children: [
        // Top compact toolbar
        if (!widget.readOnly)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: cs.surfaceContainerLow,
              border: Border(
                bottom: BorderSide(
                  color: cs.outlineVariant.withValues(alpha: 0.45),
                ),
              ),
            ),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  _toolChip(
                    cs,
                    icon: Icons.add,
                    label: '新增节点',
                    onTap: () => _addNode(),
                  ),
                  const SizedBox(width: 6),
                  _toolChip(
                    cs,
                    icon: _selectMode ? Icons.close : Icons.checklist_rounded,
                    label: _selectMode ? '退出多选' : '多选成组',
                    active: _selectMode,
                    onTap: () => setState(() {
                      _selectMode = !_selectMode;
                      _selectedIds.clear();
                      _connectingFromNodeId = null;
                      _activeNodeId = null;
                      _activeGroupId = null;
                    }),
                  ),
                  if (_selectMode) ...[
                    const SizedBox(width: 6),
                    _toolChip(
                      cs,
                      icon: Icons.folder_outlined,
                      label: '成组(${_selectedIds.length})',
                      onTap: _selectedIds.length >= 2 ? _groupSelected : null,
                    ),
                    const SizedBox(width: 6),
                    _toolChip(
                      cs,
                      icon: Icons.delete_outline,
                      label: '删除(${_selectedIds.length})',
                      danger: true,
                      onTap: _selectedIds.isNotEmpty ? _deleteSelected : null,
                    ),
                  ] else ...[
                    const SizedBox(width: 6),
                    _toolChip(
                      cs,
                      icon: Icons.auto_fix_high_rounded,
                      label: '自动排布',
                      onTap: _autoLayout,
                    ),
                    if (unassigned.isNotEmpty) ...[
                      const SizedBox(width: 6),
                      _toolChip(
                        cs,
                        icon: Icons.warning_amber_rounded,
                        label: '未分配 (${unassigned.length})',
                        warning: true,
                        onTap: () => _openUnassignedSheet(unassigned),
                      ),
                    ],
                    const SizedBox(width: 6),
                    _toolChip(
                      cs,
                      icon: Icons.restart_alt_rounded,
                      label: '还原初始',
                      onTap: _resetPipeline,
                    ),
                  ],
                ],
              ),
            ),
          ),

        // Interactive ComfyUI Canvas
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              _viewportSize = Size(constraints.maxWidth, constraints.maxHeight);
              return Stack(
                children: [
                  GestureDetector(
                    behavior: HitTestBehavior.translucent,
                    onTap: () {
                      if (_connectingFromNodeId != null ||
                          _activeNodeId != null ||
                          _activeGroupId != null) {
                        setState(() {
                          _connectingFromNodeId = null;
                          _activeNodeId = null;
                          _activeGroupId = null;
                        });
                      }
                    },
                    child: InteractiveViewer(
                      transformationController: _txCtrl,
                      constrained: false,
                      minScale: 0.45,
                      maxScale: 1.8,
                      boundaryMargin: const EdgeInsets.all(240),
                      child: SizedBox(
                        width: cw,
                        height: ch,
                        child: Stack(
                          clipBehavior: Clip.none,
                          children: [
                            // Dot-grid background
                            Positioned.fill(
                              child: IgnorePointer(
                                child: CustomPaint(
                                  painter: _DotGridPainter(
                                    color: cs.outlineVariant.withValues(
                                      alpha: 0.42,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            // Bezier wires behind port hit areas (never block taps)
                            Positioned.fill(
                              child: IgnorePointer(
                                child: CustomPaint(
                                  painter: _EdgePainter(
                                    graph: widget.graph,
                                    nodes: widget.graph.nodes,
                                    rectFn: _rect,
                                    color: cs.primary.withValues(alpha: 0.72),
                                  ),
                                ),
                              ),
                            ),
                            // Standalone nodes
                            for (final node in widget.graph.nodes)
                              if (!node.isGrouped)
                                Positioned(
                                  left: _folderPos(node).dx -
                                      PipelineGrid.portHitPad,
                                  top: _folderPos(node).dy,
                                  child: _ComfyNodeCard(
                                    node: node,
                                    stepIndex: stepByUnit[node.unitKey],
                                    slotLabels: node.slotKeys
                                        .map((k) => slotLabelByKey[k] ?? k)
                                        .toList(),
                                    isConnectingSource:
                                        _connectingFromNodeId == node.id,
                                    isConnectingTarget:
                                        connectingUnitKey != null &&
                                            connectingUnitKey != node.unitKey,
                                    isActive: _activeNodeId == node.id,
                                    isSelected: _selectMode &&
                                        _selectedIds.contains(node.id),
                                    isDragging: _isBeingDragged(node),
                                    onTap: () {
                                      if (widget.readOnly) {
                                        _editNode(node);
                                        return;
                                      }
                                      if (_connectingFromNodeId != null) {
                                        _onPortTap(node.id, isOutput: false);
                                        return;
                                      }
                                      if (_selectMode) {
                                        setState(() {
                                          if (!_selectedIds.remove(node.id)) {
                                            _selectedIds.add(node.id);
                                          }
                                        });
                                      } else {
                                        setState(() {
                                          _activeNodeId =
                                              _activeNodeId == node.id
                                                  ? null
                                                  : node.id;
                                          _activeGroupId = null;
                                        });
                                      }
                                    },
                                    onDoubleTap: () => _editNode(node),
                                    onLongPress: () =>
                                        _showNodeLongPressMenu(node),
                                    onPanStart: (_) => _onStartDragNode(node),
                                    onPanUpdate: _onUpdateDrag,
                                    onPanEnd: (_) => _onEndDrag(),
                                    onInPortTap: () =>
                                        _onPortTap(node.id, isOutput: false),
                                    onOutPortTap: () =>
                                        _onPortTap(node.id, isOutput: true),
                                  ),
                                ),
                            // Grouped folder cards
                            for (final gid in _groupIds())
                              Builder(
                                builder: (_) {
                                  final members = widget.graph.nodes
                                      .where((n) => n.group == gid)
                                      .toList();
                                  final anchor = members.first;
                                  final pos = _folderPos(anchor);
                                  final unitKey = anchor.unitKey;
                                  final groupSlotLabels = members
                                      .expand((m) => m.slotKeys)
                                      .map((k) => slotLabelByKey[k] ?? k)
                                      .toList();
                                  return Positioned(
                                    left: pos.dx - PipelineGrid.portHitPad,
                                    top: pos.dy,
                                    child: _ComfyFolderCard(
                                      members: members,
                                      stepIndex: stepByUnit[unitKey],
                                      slotLabels: groupSlotLabels,
                                      hasPrompt: (widget
                                                  .graph.groupPrompts[gid] ??
                                              '')
                                          .isNotEmpty,
                                      isConnectingSource:
                                          connectingUnitKey == unitKey,
                                      isConnectingTarget:
                                          connectingUnitKey != null &&
                                              connectingUnitKey != unitKey,
                                      isActive: _activeGroupId == gid,
                                      isDragging: _draggingGroupId == gid,
                                      onTap: () {
                                        if (widget.readOnly) {
                                          _editGroupPrompt(gid);
                                          return;
                                        }
                                        if (_connectingFromNodeId != null) {
                                          _onPortTap(anchor.id,
                                              isOutput: false);
                                          return;
                                        }
                                        setState(() {
                                          _activeGroupId =
                                              _activeGroupId == gid
                                                  ? null
                                                  : gid;
                                          _activeNodeId = null;
                                        });
                                      },
                                      onDoubleTap: () => _editGroupPrompt(gid),
                                      onLongPress: () =>
                                          _showFolderLongPressMenu(gid),
                                      onPanStart: (_) => _onStartDragGroup(gid),
                                      onPanUpdate: _onUpdateDrag,
                                      onPanEnd: (_) => _onEndDrag(),
                                      onInPortTap: () =>
                                          _onPortTap(anchor.id, isOutput: false),
                                      onOutPortTap: () =>
                                          _onPortTap(anchor.id, isOutput: true),
                                    ),
                                  );
                                },
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),

                  // Connecting hint banner
                  if (_connectingFromNodeId != null)
                    Positioned(
                      top: 10,
                      left: 12,
                      right: 12,
                      child: Center(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: cs.primary,
                            borderRadius: BorderRadius.circular(999),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withValues(alpha: 0.16),
                                blurRadius: 8,
                              ),
                            ],
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.timeline_rounded,
                                size: 15,
                                color: Colors.white,
                              ),
                              const SizedBox(width: 6),
                              const Text(
                                '点目标节点左侧端口连线（已连则断开）',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: Colors.white,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                              const SizedBox(width: 8),
                              GestureDetector(
                                onTap: () => setState(
                                  () => _connectingFromNodeId = null,
                                ),
                                child: const Icon(
                                  Icons.close,
                                  size: 16,
                                  color: Colors.white,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),

                  // Floating zoom control pill
                  Positioned(
                    top: _connectingFromNodeId != null ? 48 : 10,
                    right: 10,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: cs.surface.withValues(alpha: 0.94),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: cs.outlineVariant.withValues(alpha: 0.55),
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.08),
                            blurRadius: 6,
                          ),
                        ],
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _zoomIconBtn(
                            Icons.remove,
                            () => _setZoom(_currentScale - 0.15),
                          ),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                            child: Text(
                              '${(_currentScale * 100).round()}%',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: cs.onSurface,
                              ),
                            ),
                          ),
                          _zoomIconBtn(
                            Icons.add,
                            () => _setZoom(_currentScale + 0.15),
                          ),
                          Container(
                            width: 1,
                            height: 14,
                            color: cs.outlineVariant.withValues(alpha: 0.5),
                            margin: const EdgeInsets.symmetric(horizontal: 2),
                          ),
                          InkWell(
                            borderRadius: BorderRadius.circular(6),
                            onTap: _fitToView,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 4,
                              ),
                              child: Text(
                                '适配',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  color: cs.primary,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),

                  // Contextual quick action bar for selected node or folder
                  if (!widget.readOnly &&
                      (_activeNodeId != null || _activeGroupId != null))
                    Positioned(
                      left: 12,
                      right: 12,
                      bottom: 12,
                      child: Center(
                        child: _buildQuickActionPill(cs, nodeById),
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildQuickActionPill(
    ColorScheme cs,
    Map<String, PipelineNode> nodeById,
  ) {
    final isGroup = _activeGroupId != null;
    final node = _activeNodeId != null ? nodeById[_activeNodeId!] : null;
    final groupMembers = isGroup
        ? widget.graph.nodes.where((n) => n.group == _activeGroupId).toList()
        : const <PipelineNode>[];
    if (!isGroup && node == null) return const SizedBox.shrink();
    if (isGroup && groupMembers.isEmpty) return const SizedBox.shrink();

    final label = isGroup
        ? '分组 (${groupMembers.length})'
        : (node!.label.isEmpty ? '节点' : node.label);
    final anchorId = isGroup ? groupMembers.first.id : node!.id;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.6)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.14),
            blurRadius: 12,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 110),
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          const SizedBox(width: 8),
          _pillAction('编辑', cs.primary, () {
            if (isGroup) {
              _editGroupPrompt(_activeGroupId!);
            } else {
              _editNode(node!);
            }
          }),
          _pillAction('连线', cs.primary, () {
            setState(() {
              _connectingFromNodeId = anchorId;
              _activeNodeId = null;
              _activeGroupId = null;
            });
          }),
          if (isGroup)
            _pillAction('拆组', Colors.purple, () => _ungroup(_activeGroupId!)),
          _pillAction('删除', Colors.red.shade600, () {
            if (isGroup) {
              _removeGroup(_activeGroupId!);
            } else {
              _removeNodeById(node!.id);
            }
          }),
        ],
      ),
    );
  }

  Widget _pillAction(String text, Color color, VoidCallback onTap) {
    return InkWell(
      borderRadius: BorderRadius.circular(6),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Text(
          text,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: color,
          ),
        ),
      ),
    );
  }

  Widget _zoomIconBtn(IconData icon, VoidCallback onTap) {
    return InkWell(
      borderRadius: BorderRadius.circular(6),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: Icon(icon, size: 15),
      ),
    );
  }

  Widget _toolChip(
    ColorScheme cs, {
    required IconData icon,
    required String label,
    required VoidCallback? onTap,
    bool active = false,
    bool danger = false,
    bool warning = false,
  }) {
    final disabled = onTap == null;
    final fg = disabled
        ? cs.onSurfaceVariant.withValues(alpha: 0.4)
        : danger
            ? Colors.red.shade700
            : warning
                ? Colors.amber.shade900
                : active
                    ? cs.onPrimary
                    : cs.onSurface;
    final bg = active
        ? cs.primary
        : warning
            ? Colors.amber.withValues(alpha: 0.16)
            : cs.surface;
    final border = active
        ? cs.primary
        : warning
            ? Colors.amber.shade700.withValues(alpha: 0.45)
            : cs.outlineVariant.withValues(alpha: 0.55);

    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 14, color: fg),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: fg,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ComfyNodeCard extends StatelessWidget {
  final PipelineNode node;
  final int? stepIndex;
  final List<String> slotLabels;
  final bool isConnectingSource;
  final bool isConnectingTarget;
  final bool isActive;
  final bool isSelected;
  final bool isDragging;
  final VoidCallback onTap;
  final VoidCallback onDoubleTap;
  final VoidCallback onLongPress;
  final GestureDragStartCallback onPanStart;
  final GestureDragUpdateCallback onPanUpdate;
  final GestureDragEndCallback onPanEnd;
  final VoidCallback onInPortTap;
  final VoidCallback onOutPortTap;

  const _ComfyNodeCard({
    required this.node,
    required this.stepIndex,
    required this.slotLabels,
    required this.isConnectingSource,
    required this.isConnectingTarget,
    required this.isActive,
    required this.isSelected,
    required this.isDragging,
    required this.onTap,
    required this.onDoubleTap,
    required this.onLongPress,
    required this.onPanStart,
    required this.onPanUpdate,
    required this.onPanEnd,
    required this.onInPortTap,
    required this.onOutPortTap,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isStart = node.slotKeys.isEmpty;
    final portHit = PipelineGrid.portHitSize;
    final portPad = PipelineGrid.portHitPad;

    final borderColor = isSelected
        ? Colors.green.shade600
        : isConnectingSource || isActive
            ? cs.primary
            : isDragging
                ? cs.primary.withValues(alpha: 0.8)
                : cs.outlineVariant.withValues(alpha: 0.75);

    return SizedBox(
      width: PipelineGrid.nodeW + portHit,
      height: PipelineGrid.nodeH,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned(
            left: portPad,
            right: portPad,
            top: 0,
            bottom: 0,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onTap,
              onDoubleTap: onDoubleTap,
              onLongPress: onLongPress,
              onPanStart: onPanStart,
              onPanUpdate: onPanUpdate,
              onPanEnd: onPanEnd,
              child: Container(
                padding: const EdgeInsets.fromLTRB(10, 7, 10, 6),
                decoration: BoxDecoration(
                  color: isSelected
                      ? Colors.green.withValues(alpha: 0.1)
                      : isStart
                          ? cs.surfaceContainerHighest.withValues(alpha: 0.75)
                          : cs.surface,
                  borderRadius: BorderRadius.circular(11),
                  border: Border.all(
                    color: borderColor,
                    width: (isActive || isSelected || isConnectingSource)
                        ? 1.8
                        : 1.1,
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black
                          .withValues(alpha: isDragging ? 0.16 : 0.06),
                      blurRadius: isDragging ? 10 : 4,
                      offset: Offset(0, isDragging ? 4 : 1.5),
                    ),
                  ],
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Row(
                      children: [
                        if (stepIndex != null) ...[
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 5,
                              vertical: 1,
                            ),
                            decoration: BoxDecoration(
                              color: cs.primary,
                              borderRadius: BorderRadius.circular(5),
                            ),
                            child: Text(
                              '#$stepIndex',
                              style: TextStyle(
                                fontSize: 9.5,
                                fontWeight: FontWeight.w700,
                                color: cs.onPrimary,
                              ),
                            ),
                          ),
                          const SizedBox(width: 5),
                        ],
                        Expanded(
                          child: Text(
                            node.label.isEmpty ? '节点' : node.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (node.prompt.isNotEmpty)
                          Icon(
                            Icons.notes_rounded,
                            size: 13,
                            color: cs.primary,
                          ),
                        if (isSelected)
                          Icon(
                            Icons.check_circle,
                            size: 14,
                            color: Colors.green.shade600,
                          ),
                      ],
                    ),
                    if (slotLabels.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        slotLabels.length <= 2
                            ? slotLabels.join(' · ')
                            : '${slotLabels.take(2).join(' · ')} +${slotLabels.length - 2}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 10.5,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
          // Input port (left)
          Positioned(
            left: 0,
            top: 0,
            bottom: 0,
            width: portHit,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onInPortTap,
              child: Center(
                child: _PortDot(
                  active: isConnectingTarget,
                  filled: false,
                ),
              ),
            ),
          ),
          // Output port (right)
          Positioned(
            right: 0,
            top: 0,
            bottom: 0,
            width: portHit,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onOutPortTap,
              child: Center(
                child: _PortDot(
                  active: isConnectingSource,
                  filled: isConnectingSource,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ComfyFolderCard extends StatelessWidget {
  final List<PipelineNode> members;
  final int? stepIndex;
  final List<String> slotLabels;
  final bool hasPrompt;
  final bool isConnectingSource;
  final bool isConnectingTarget;
  final bool isActive;
  final bool isDragging;
  final VoidCallback onTap;
  final VoidCallback onDoubleTap;
  final VoidCallback onLongPress;
  final GestureDragStartCallback onPanStart;
  final GestureDragUpdateCallback onPanUpdate;
  final GestureDragEndCallback onPanEnd;
  final VoidCallback onInPortTap;
  final VoidCallback onOutPortTap;

  const _ComfyFolderCard({
    required this.members,
    required this.stepIndex,
    required this.slotLabels,
    required this.hasPrompt,
    required this.isConnectingSource,
    required this.isConnectingTarget,
    required this.isActive,
    required this.isDragging,
    required this.onTap,
    required this.onDoubleTap,
    required this.onLongPress,
    required this.onPanStart,
    required this.onPanUpdate,
    required this.onPanEnd,
    required this.onInPortTap,
    required this.onOutPortTap,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final portHit = PipelineGrid.portHitSize;
    final portPad = PipelineGrid.portHitPad;
    final accent = Colors.deepPurple.shade400;

    return SizedBox(
      width: PipelineGrid.nodeW + portHit,
      height: PipelineGrid.folderH,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned(
            left: portPad,
            right: portPad,
            top: 0,
            bottom: 0,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onTap,
              onDoubleTap: onDoubleTap,
              onLongPress: onLongPress,
              onPanStart: onPanStart,
              onPanUpdate: onPanUpdate,
              onPanEnd: onPanEnd,
              child: Container(
                padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: (isActive || isConnectingSource)
                        ? cs.primary
                        : accent.withValues(alpha: 0.6),
                    width: (isActive || isConnectingSource) ? 1.8 : 1.3,
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black
                          .withValues(alpha: isDragging ? 0.16 : 0.05),
                      blurRadius: isDragging ? 10 : 4,
                      offset: Offset(0, isDragging ? 4 : 1.5),
                    ),
                  ],
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        if (stepIndex != null) ...[
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 5,
                              vertical: 1,
                            ),
                            decoration: BoxDecoration(
                              color: accent,
                              borderRadius: BorderRadius.circular(5),
                            ),
                            child: Text(
                              '#$stepIndex',
                              style: const TextStyle(
                                fontSize: 9.5,
                                fontWeight: FontWeight.w700,
                                color: Colors.white,
                              ),
                            ),
                          ),
                          const SizedBox(width: 5),
                        ],
                        Expanded(
                          child: Text(
                            '分组 (${members.length})',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: accent,
                            ),
                          ),
                        ),
                        if (hasPrompt)
                          Icon(Icons.notes_rounded, size: 13, color: accent),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Expanded(
                      child: Wrap(
                        spacing: 4,
                        runSpacing: 4,
                        clipBehavior: Clip.hardEdge,
                        children: [
                          for (final lbl in slotLabels.take(4))
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 5,
                                vertical: 1.5,
                              ),
                              decoration: BoxDecoration(
                                color: cs.surface.withValues(alpha: 0.85),
                                borderRadius: BorderRadius.circular(4),
                                border: Border.all(
                                  color:
                                      cs.outlineVariant.withValues(alpha: 0.45),
                                ),
                              ),
                              child: Text(
                                lbl,
                                style: TextStyle(
                                  fontSize: 10,
                                  color: cs.onSurfaceVariant,
                                ),
                              ),
                            ),
                          if (slotLabels.length > 4)
                            Text(
                              '+${slotLabels.length - 4}',
                              style: TextStyle(
                                fontSize: 10,
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Positioned(
            left: 0,
            top: 0,
            bottom: 0,
            width: portHit,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onInPortTap,
              child: Center(
                child: _PortDot(active: isConnectingTarget, filled: false),
              ),
            ),
          ),
          Positioned(
            right: 0,
            top: 0,
            bottom: 0,
            width: portHit,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onOutPortTap,
              child: Center(
                child: _PortDot(
                  active: isConnectingSource,
                  filled: isConnectingSource,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _PortDot extends StatelessWidget {
  final bool active;
  final bool filled;

  const _PortDot({required this.active, required this.filled});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final size = active ? PipelineGrid.portD + 3 : PipelineGrid.portD;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 120),
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: filled ? cs.primary : cs.surface,
        border: Border.all(
          color: active ? cs.primary : cs.outline.withValues(alpha: 0.7),
          width: active ? 2.4 : 1.8,
        ),
        boxShadow: active
            ? [
                BoxShadow(
                  color: cs.primary.withValues(alpha: 0.35),
                  blurRadius: 6,
                ),
              ]
            : null,
      ),
    );
  }
}

class _DotGridPainter extends CustomPainter {
  final Color color;
  static const double _step = 20.0;

  const _DotGridPainter({required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1.6
      ..strokeCap = StrokeCap.round;

    final points = <Offset>[];
    for (double x = _step; x < size.width; x += _step) {
      for (double y = _step; y < size.height; y += _step) {
        points.add(Offset(x, y));
      }
    }
    canvas.drawPoints(ui.PointMode.points, points, paint);
  }

  @override
  bool shouldRepaint(covariant _DotGridPainter oldDelegate) =>
      oldDelegate.color != color;
}

class _EdgePainter extends CustomPainter {
  final PipelineGraph graph;
  final List<PipelineNode> nodes;
  final Rect Function(PipelineNode) rectFn;
  final Color color;

  _EdgePainter({
    required this.graph,
    required this.nodes,
    required this.rectFn,
    required this.color,
  });

  static const double _arrowLen = 8.5;
  static const double _arrowHalfW = 4.5;
  static const double _stub = 20.0;
  static const double _cornerRadius = 12.0;

  @override
  void paint(Canvas c, Size s) {
    final strokePaint = Paint()
      ..color = color
      ..strokeWidth = 2.0
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final arrowPaint = Paint()
      ..color = color
      ..style = PaintingStyle.fill;

    const portR = PipelineGrid.portD / 2;
    final m = {for (final n in nodes) n.id: n};
    final drawnUnitPairs = <String>{};

    for (final e in graph.edges) {
      final f = m[e.from], t = m[e.to];
      if (f == null || t == null) continue;
      if (f.unitKey == t.unitKey) continue;
      if (!drawnUnitPairs.add('${f.unitKey}->${t.unitKey}')) continue;

      final fr = rectFn(f), tr = rectFn(t);
      final start = Offset(fr.right + portR, fr.center.dy);
      final end = Offset(tr.left - portR, tr.center.dy);
      final lineEnd = Offset(end.dx - _arrowLen + 1.5, end.dy);

      final path = Path();
      final dx = lineEnd.dx - start.dx;

      if (dx >= 24.0) {
        final ctrl = (dx * 0.5).clamp(24.0, 120.0);
        path
          ..moveTo(start.dx, start.dy)
          ..cubicTo(
            start.dx + ctrl,
            start.dy,
            lineEnd.dx - ctrl,
            lineEnd.dy,
            lineEnd.dx,
            lineEnd.dy,
          );
      } else {
        final outX = start.dx + _stub;
        final inX = end.dx - _stub;
        final double midY;
        if (tr.top >= fr.bottom - 2) {
          midY = (fr.bottom + tr.top) / 2;
        } else if (fr.top >= tr.bottom - 2) {
          midY = (tr.bottom + fr.top) / 2;
        } else {
          midY = max(fr.bottom, tr.bottom) + 20.0;
        }

        _buildRoundedPolyline(
          path,
          [
            start,
            Offset(outX, start.dy),
            Offset(outX, midY),
            Offset(inX, midY),
            Offset(inX, end.dy),
            lineEnd,
          ],
          _cornerRadius,
        );
      }

      c.drawPath(path, strokePaint);

      final arrow = Path()
        ..moveTo(end.dx, end.dy)
        ..lineTo(end.dx - _arrowLen, end.dy - _arrowHalfW)
        ..lineTo(end.dx - _arrowLen, end.dy + _arrowHalfW)
        ..close();
      c.drawPath(arrow, arrowPaint);
    }
  }

  static void _buildRoundedPolyline(
    Path path,
    List<Offset> points,
    double radius,
  ) {
    if (points.isEmpty) return;
    path.moveTo(points.first.dx, points.first.dy);
    if (points.length == 2) {
      path.lineTo(points.last.dx, points.last.dy);
      return;
    }

    for (int i = 1; i < points.length - 1; i++) {
      final prev = points[i - 1];
      final curr = points[i];
      final next = points[i + 1];

      final v1 = curr - prev;
      final v2 = next - curr;
      final len1 = v1.distance;
      final len2 = v2.distance;

      if (len1 < 0.001 || len2 < 0.001) {
        path.lineTo(curr.dx, curr.dy);
        continue;
      }

      final r = min(radius, min(len1, len2) / 2);
      final entry = curr - Offset(v1.dx / len1 * r, v1.dy / len1 * r);
      final exit = curr + Offset(v2.dx / len2 * r, v2.dy / len2 * r);

      path.lineTo(entry.dx, entry.dy);
      path.quadraticBezierTo(curr.dx, curr.dy, exit.dx, exit.dy);
    }

    path.lineTo(points.last.dx, points.last.dy);
  }

  @override
  bool shouldRepaint(covariant _EdgePainter oldDelegate) => true;
}
