import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../data/services/generation/output_schema_builder.dart';
import '../../../providers/providers.dart';
import '../../widgets/common/app_toast.dart';
import 'settings_ui_kit.dart';

class SessionSettingsPage extends ConsumerWidget {
  const SessionSettingsPage({super.key});

  Future<void> _editPrompt(BuildContext context, WidgetRef ref) async {
    final current = ref.read(aiFeedbackPromptProvider);
    final result = await showDialog<({String action, String text})>(
      context: context,
      builder: (_) => _AiFeedbackPromptDialog(initialText: current),
    );
    if (result == null) return;

    if (result.action == 'reset') {
      await ref.read(aiFeedbackPromptProvider.notifier).reset();
      if (context.mounted) {
        showAppToast(context, '已恢复默认留言提示词');
      }
    } else if (result.action == 'save') {
      await ref.read(aiFeedbackPromptProvider.notifier).save(result.text);
      if (context.mounted) {
        showAppToast(context, '已保存留言提示词');
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final aiFeedbackEnabled = ref.watch(aiFeedbackEnabledProvider);
    final aiFeedbackPrompt = ref.watch(aiFeedbackPromptProvider);
    final isCustomized = aiFeedbackPrompt.trim() !=
        OutputSchemaBuilder.defaultAiFeedbackPrompt.trim();

    return Scaffold(
      appBar: AppBar(title: const Text('会话设置')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          const SettingsGroupLabel('文书生成'),
          SettingsGroupCard(
            children: [
              SwitchListTile(
                secondary: const Icon(Icons.chat_bubble_outline_rounded),
                title: const Text(
                  '生成后附带 AI 建议与提醒',
                  style: settingsTileTitleStyle,
                ),
                subtitle: const Text('在文书下方以「AI 留言」气泡显示'),
                value: aiFeedbackEnabled,
                onChanged: (v) =>
                    ref.read(aiFeedbackEnabledProvider.notifier).toggle(v),
              ),
              const Divider(height: 1),
              ListTile(
                enabled: aiFeedbackEnabled,
                leading: const Icon(Icons.edit_note_outlined),
                title: Row(
                  children: [
                    const Text('AI 留言提示词', style: settingsTileTitleStyle),
                    if (isCustomized) ...[
                      const SizedBox(width: 6),
                      const InlineCodePill(
                        spec: InlineCodeSpec('已自定义', highlighted: true),
                      ),
                    ],
                  ],
                ),
                subtitle: Text(
                  aiFeedbackPrompt.replaceAll('\n', ' '),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _editPrompt(context, ref),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _AiFeedbackPromptDialog extends StatefulWidget {
  final String initialText;

  const _AiFeedbackPromptDialog({required this.initialText});

  @override
  State<_AiFeedbackPromptDialog> createState() =>
      _AiFeedbackPromptDialogState();
}

class _AiFeedbackPromptDialogState extends State<_AiFeedbackPromptDialog> {
  late final TextEditingController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(text: widget.initialText);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('AI 留言提示词'),
      content: SizedBox(
        width: double.maxFinite,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '控制留言内容、语气与留空条件；JSON 字段协议由系统自动维护。',
              style: TextStyle(
                fontSize: 12,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _ctrl,
              maxLines: 8,
              minLines: 4,
              decoration: const InputDecoration(
                border: OutlineInputBorder(),
                isDense: true,
              ),
              style: const TextStyle(fontSize: 13, height: 1.45),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () =>
              Navigator.pop(context, (action: 'reset', text: '')),
          child: const Text('恢复默认'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () =>
              Navigator.pop(context, (action: 'save', text: _ctrl.text)),
          child: const Text('保存'),
        ),
      ],
    );
  }
}
