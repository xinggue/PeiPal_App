import 'dart:convert';

import 'package:flutter/material.dart';

import '../../../domain/models/template.dart';
import '../../../domain/models/typing_profile.dart';
import '../../widgets/common/unsaved_changes_guard.dart';
import 'typing_flow_tab.dart';

/// Full-screen subpage for configuring a document type's [TypingProfile]s
/// without cramping the low-code block editor beneath a name header and tabs.
class TypingFlowPage extends StatefulWidget {
  final String templateName;
  final List<TemplateSlot> slots;
  final List<TypingProfile> initialProfiles;
  final bool readOnly;
  final String? initialProfileId;

  const TypingFlowPage({
    super.key,
    required this.templateName,
    required this.slots,
    required this.initialProfiles,
    this.readOnly = false,
    this.initialProfileId,
  });

  @override
  State<TypingFlowPage> createState() => _TypingFlowPageState();
}

class _TypingFlowPageState extends State<TypingFlowPage> {
  late List<TypingProfile> _profiles;
  late String _initialSnapshot;

  static dynamic _stripIds(dynamic value) {
    if (value is Map) {
      return {
        for (final entry in value.entries)
          if (entry.key != 'id') entry.key: _stripIds(entry.value),
      };
    }
    if (value is List) {
      return value.map(_stripIds).toList();
    }
    return value;
  }

  String _computeSnapshot(List<TypingProfile> profiles) {
    final normalized = profiles.map((p) {
      final blocks = (p.blocks.isEmpty && widget.slots.isNotEmpty)
          ? p.effectiveBlocks(widget.slots)
          : p.blocks;
      return {
        'name': p.name,
        'postKeySettleMs': p.postKeySettleMs,
        'keyComboHoldMs': p.keyComboHoldMs,
        'blocks': blocks.map((b) => _stripIds(b.toJson())).toList(),
      };
    }).toList();
    return jsonEncode(normalized);
  }

  @override
  void initState() {
    super.initState();
    _profiles = widget.initialProfiles
        .map((p) => TypingProfile.fromJson(p.toJson()))
        .toList();
    if (_profiles.isEmpty) {
      _profiles = [TypingProfile(name: '默认')];
    }
    _initialSnapshot = _computeSnapshot(_profiles);
  }

  bool get _hasUnsavedChanges =>
      !widget.readOnly && _computeSnapshot(_profiles) != _initialSnapshot;

  void _finish() {
    Navigator.pop(context, _profiles);
  }

  @override
  Widget build(BuildContext context) {
    final title = widget.templateName.trim().isEmpty
        ? '输入流程'
        : '输入流程 · ${widget.templateName.trim()}';
    return UnsavedChangesGuard(
      hasUnsavedChanges: _hasUnsavedChanges,
      content: '当前输入流程修改尚未保存，离开将会丢失修改。',
      onSave: () async {
        Navigator.of(context).pop(_profiles);
        return false;
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(title),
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
        body: TypingFlowTab(
          readOnly: widget.readOnly,
          initialProfileId: widget.initialProfileId,
          slots: widget.slots,
          profiles: _profiles,
          onChanged: (updated) => setState(() => _profiles = updated),
        ),
      ),
    );
  }
}
