import 'package:flutter/material.dart';

import '../../../domain/models/template.dart';
import '../../../domain/models/typing_profile.dart';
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

  @override
  void initState() {
    super.initState();
    _profiles = widget.initialProfiles
        .map((p) => TypingProfile.fromJson(p.toJson()))
        .toList();
    if (_profiles.isEmpty) {
      _profiles = [TypingProfile(name: '默认')];
    }
  }

  void _finish() {
    Navigator.pop(context, _profiles);
  }

  @override
  Widget build(BuildContext context) {
    final title = widget.templateName.trim().isEmpty
        ? '输入流程'
        : '输入流程 · ${widget.templateName.trim()}';
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          Navigator.pop(context, widget.readOnly ? null : _profiles);
        }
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
