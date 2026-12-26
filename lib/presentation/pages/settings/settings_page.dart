import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../providers/privacy_redaction_provider.dart';
import '../../../providers/providers.dart';
import '../../../providers/quick_generation_presets_provider.dart';
import '../../../providers/storefront_compliance_provider.dart';
import '../../../providers/tutorial_provider.dart';
import '../../widgets/tutorial/tutorial_spotlight_overlay.dart';
import 'settings_ui_kit.dart';

final _llmSettingsTileKey = GlobalKey();

class SettingsPage extends ConsumerWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isAiRestricted = ref.watch(isChinaAiRestrictedProvider);
    final tutorial = ref.watch(tutorialProvider);
    final guideLlm = !isAiRestricted &&
        tutorial.isActive &&
        tutorial.activeTutorial == TutorialType.aiConfig &&
        tutorial.currentStep == 2;

    void openLlmFromGuide() {
      if (guideLlm) {
        ref.read(tutorialProvider.notifier).completeTutorial();
      }
      context.push('/settings/llm-providers');
    }

    void openProviders() {
      if (guideLlm) {
        openLlmFromGuide();
        return;
      }
      context.push('/settings/ai-providers');
    }

    final scaffold = Scaffold(
      appBar: AppBar(title: const Text('设置')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          const SettingsGroupLabel('通用'),
          SettingsGroupCard(
            children: [
              ListTile(
                leading: const Icon(Icons.display_settings_outlined),
                title: const Text('显示、个性化与通知', style: settingsTileTitleStyle),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => context.push('/settings/display-notifications'),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.forum_outlined),
                title: const Text('会话设置', style: settingsTileTitleStyle),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => context.push('/settings/session'),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.playlist_add_check_rounded),
                title: const Text('文书快捷生成管理', style: settingsTileTitleStyle),
                subtitle: Consumer(
                  builder: (ctx, ref, _) {
                    final enabled = ref.watch(chatQuickPresetsEnabledProvider);
                    final presets = ref.watch(quickGenerationPresetsProvider);
                    final pinnedCount = presets.where((p) => p.isPinned).length;
                    return InlineCodeRow(
                      badges: [
                        InlineCodeSpec(
                          enabled ? '已开启' : '已关闭',
                          highlighted: enabled,
                          muted: !enabled,
                        ),
                        if (pinnedCount > 0)
                          InlineCodeSpec('$pinnedCount 个置顶'),
                      ],
                    );
                  },
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => context.push('/settings/quick-generation'),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.science_outlined),
                title: const Text('人性化与实验室', style: settingsTileTitleStyle),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => context.push('/settings/humanization-lab'),
              ),
            ],
          ),
          SettingsGroupLabel(isAiRestricted ? '识别与提示词' : '人工智能'),
          SettingsGroupCard(
            children: [
              ListTile(
                key: _llmSettingsTileKey,
                leading: const Icon(Icons.hub_outlined),
                title: Text(
                  isAiRestricted ? '识别服务' : '供应商管理',
                  style: settingsTileTitleStyle,
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: openProviders,
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.notes_outlined),
                title: const Text('提示词管理', style: settingsTileTitleStyle),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => context.push('/settings/prompts'),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.shield_outlined),
                title: const Text('内容脱敏', style: settingsTileTitleStyle),
                subtitle: Consumer(
                  builder: (ctx, ref, _) {
                    final cfg = ref.watch(privacyRedactionConfigProvider);
                    return InlineCodeRow(
                      badges: [
                        InlineCodeSpec(
                          cfg.isEnabled ? '已开启' : '已关闭',
                          highlighted: cfg.isEnabled,
                          muted: !cfg.isEnabled,
                        ),
                      ],
                    );
                  },
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => context.push('/settings/privacy-redaction'),
              ),
            ],
          ),
          const SettingsGroupLabel('输入与输出'),
          SettingsGroupCard(
            children: [
              ListTile(
                leading: const Icon(Icons.bluetooth),
                title: const Text('蓝牙与键盘', style: settingsTileTitleStyle),
                subtitle: Consumer(
                  builder: (ctx, ref, _) {
                    final ble = ref.watch(bleServiceProvider);
                    if (!ble.isConnected) {
                      return const InlineCodeRow(
                        badges: [InlineCodeSpec('未连接', muted: true)],
                      );
                    }
                    final name = (ble.connectedName ?? '').trim();
                    return InlineCodeRow(
                      badges: [
                        const InlineCodeSpec('已连接', highlighted: true),
                        if (name.isNotEmpty) InlineCodeSpec(name, mono: true),
                      ],
                    );
                  },
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => context.push('/settings/ble'),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.speed),
                title: const Text('键盘参数与输入速度', style: settingsTileTitleStyle),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => context.push('/settings/timing'),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.qr_code_2),
                title: const Text('二维码', style: settingsTileTitleStyle),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => context.push('/settings/qr'),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.spellcheck),
                title: const Text('特殊字符替换', style: settingsTileTitleStyle),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => context.push('/settings/char-replacement'),
              ),
            ],
          ),
          const SettingsGroupLabel('数据'),
          SettingsGroupCard(
            children: [
              ListTile(
                leading: const Icon(Icons.forum_outlined),
                title: const Text('会话数据备份与恢复', style: settingsTileTitleStyle),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => context.push('/settings/session-backup'),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.tune_outlined),
                title: const Text('模板与配置导入导出', style: settingsTileTitleStyle),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => context.push('/settings/backup'),
              ),
            ],
          ),
          const SettingsGroupLabel('关于'),
          SettingsGroupCard(
            children: [
              ListTile(
                leading: const Icon(Icons.info_outline_rounded),
                title: const Text('关于与帮助', style: settingsTileTitleStyle),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => context.push('/settings/about'),
              ),
            ],
          ),
        ],
      ),
    );

    if (!guideLlm) return scaffold;

    return Stack(
      children: [
        scaffold,
        const _RevealLlmTile(),
        TutorialSpotlightOverlay(
          targetKey: _llmSettingsTileKey,
          stepTag: '配置指引 · 2/2',
          title: '供应商管理',
          description: '点这里进入大语言模型配置。',
          nextButtonLabel: '进入',
          onNext: openLlmFromGuide,
          onSkip: () => ref.read(tutorialProvider.notifier).skipTutorial(),
          onTargetTap: openLlmFromGuide,
        ),
      ],
    );
  }
}

class _RevealLlmTile extends StatefulWidget {
  const _RevealLlmTile();

  @override
  State<_RevealLlmTile> createState() => _RevealLlmTileState();
}

class _RevealLlmTileState extends State<_RevealLlmTile> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = _llmSettingsTileKey.currentContext;
      if (ctx != null && ctx.mounted) {
        Scrollable.ensureVisible(
          ctx,
          alignment: 0.25,
          duration: const Duration(milliseconds: 280),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
