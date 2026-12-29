import 'package:flutter/material.dart';

import '../../../domain/models/pipeline_graph.dart';
import '../../../domain/models/template.dart';
import '../../widgets/common/unsaved_changes_guard.dart';
import '../../widgets/templates/pipeline_grid.dart';

/// Full-screen subpage for editing a document type's [PipelineGraph] using the
/// ComfyUI-style interactive node canvas.
class PipelineEditorPage extends StatefulWidget {
  final String templateName;
  final PipelineGraph initialGraph;
  final List<TemplateSlot> slots;
  final bool readOnly;

  const PipelineEditorPage({
    super.key,
    required this.templateName,
    required this.initialGraph,
    required this.slots,
    this.readOnly = false,
  });

  @override
  State<PipelineEditorPage> createState() => _PipelineEditorPageState();
}

class _PipelineEditorPageState extends State<PipelineEditorPage> {
  late PipelineGraph _graph;
  late String _initialSnapshot;
  final Set<String> _assignedSlots = {};

  @override
  void initState() {
    super.initState();
    _graph = widget.initialGraph.deepCopy();
    _graph.pruneDeletedSlots({for (final s in widget.slots) s.key});
    _syncAssigned();
    _initialSnapshot = _graph.toJsonString();
  }

  bool get _hasUnsavedChanges =>
      !widget.readOnly && _graph.toJsonString() != _initialSnapshot;

  void _syncAssigned() {
    _assignedSlots
      ..clear()
      ..addAll(_graph.nodes.expand((n) => n.slotKeys));
  }

  void _finish() {
    Navigator.pop(context, _graph);
  }

  @override
  Widget build(BuildContext context) {
    final subtitle = widget.templateName.trim().isEmpty
        ? '解析流程'
        : '解析流程 · ${widget.templateName.trim()}';
    return UnsavedChangesGuard(
      hasUnsavedChanges: _hasUnsavedChanges,
      content: '当前解析流程修改尚未保存，离开将会丢失修改。',
      onSave: () async {
        Navigator.of(context).pop(_graph);
        return false;
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(subtitle),
          actions: [
            if (!widget.readOnly)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: FilledButton.tonal(
                  style: FilledButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                  ),
                  onPressed: _finish,
                  child: const Text(
                    '完成',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
              ),
          ],
        ),
        body: PipelineGrid(
          readOnly: widget.readOnly,
          graph: _graph,
          allSlots: widget.slots,
          assignedSlots: _assignedSlots,
          onChanged: () {
            _syncAssigned();
            setState(() {});
          },
        ),
      ),
    );
  }
}
