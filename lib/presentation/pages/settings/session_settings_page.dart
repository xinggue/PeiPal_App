import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../providers/providers.dart';
import 'settings_ui_kit.dart';

class SessionSettingsPage extends ConsumerWidget {
  const SessionSettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final aiFeedbackEnabled = ref.watch(aiFeedbackEnabledProvider);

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
                title: const Text('AI 生成附言', style: settingsTileTitleStyle),
                subtitle: const Text('生成文书时附带核对建议或遗漏提示'),
                value: aiFeedbackEnabled,
                onChanged: (v) =>
                    ref.read(aiFeedbackEnabledProvider.notifier).toggle(v),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
