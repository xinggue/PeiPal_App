import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../providers/providers.dart';
import '../../../providers/storefront_compliance_provider.dart';
import 'settings_ui_kit.dart';

class PromptSettingsPage extends ConsumerWidget {
  const PromptSettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isAiRestricted = ref.watch(isChinaAiRestrictedProvider);

    return Scaffold(
      appBar: AppBar(title: const Text('提示词管理')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          const SettingsGroupLabel('提示词'),
          SettingsGroupCard(
            children: [
              ListTile(
                leading: const Icon(Icons.edit_note_outlined),
                title: const Text('文书生成', style: settingsTileTitleStyle),
                subtitle: const Text('系统提示词与生成指令'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => context.push('/settings/llm'),
              ),
              if (!isAiRestricted) ...[
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.auto_awesome_outlined),
                  title: const Text('内容模板 AI 助手',
                      style: settingsTileTitleStyle),
                  subtitle: const Text('反推提取与对话改写提示词'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => context.push('/settings/extractor'),
                ),
              ],
            ],
          ),
          if (!isAiRestricted) ...[
            const SettingsGroupLabel('调试'),
            SettingsGroupCard(
              children: [
                SwitchListTile(
                  secondary: const Icon(Icons.bug_report_outlined),
                  title: const Text('提示词监视', style: settingsTileTitleStyle),
                  value: ref.watch(llmDryRunEnabledProvider),
                  onChanged: (v) =>
                      ref.read(llmDryRunEnabledProvider.notifier).toggle(v),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
