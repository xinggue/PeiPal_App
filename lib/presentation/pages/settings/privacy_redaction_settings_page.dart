import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:peipal/presentation/widgets/common/app_toast.dart';

import '../../../data/services/privacy/local_ner_engine.dart';
import '../../../data/services/privacy/privacy_redaction_config.dart';
import '../../../data/services/privacy/privacy_redactor.dart';
import '../../../providers/privacy_redaction_provider.dart';
import 'settings_ui_kit.dart';

class PrivacyRedactionSettingsPage extends ConsumerStatefulWidget {
  const PrivacyRedactionSettingsPage({super.key});

  @override
  ConsumerState<PrivacyRedactionSettingsPage> createState() =>
      _PrivacyRedactionSettingsPageState();
}

class _PrivacyRedactionSettingsPageState
    extends ConsumerState<PrivacyRedactionSettingsPage> {
  final _sampleCtrl = TextEditingController(
    text:
        '姓名：张伟明  编号：ZY202503180042\n联系电话：13812345678，身份证号11010519491231002X，住址上海市徐汇区漕溪北路88号302室。联系人赵强。',
  );

  PrivacyRedactionTestResult? _testResult;
  bool _testing = false;

  @override
  void dispose() {
    _sampleCtrl.dispose();
    super.dispose();
  }

  Future<void> _showAddTermsDialog({required bool isWhitelist}) async {
    final ctrl = TextEditingController();
    try {
      final added = await showDialog<List<String>>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(isWhitelist ? '添加免脱敏白名单' : '添加自定义屏蔽词'),
          content: TextField(
            controller: ctrl,
            autofocus: true,
            minLines: 2,
            maxLines: 5,
            decoration: InputDecoration(
              hintText: isWhitelist
                  ? '输入不希望被脱敏的词，逗号或换行分隔'
                  : '输入需要强制脱敏的词，逗号或换行分隔',
              border: const OutlineInputBorder(),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () {
                final parts = ctrl.text
                    .split(RegExp(r'[\n,，、;；]+'))
                    .map((e) => e.trim())
                    .where((e) => e.isNotEmpty)
                    .toList();
                Navigator.pop(ctx, parts);
              },
              child: const Text('添加'),
            ),
          ],
        ),
      );
      if (added == null || added.isEmpty || !mounted) return;
      final cfg = ref.read(privacyRedactionConfigProvider);
      final notifier = ref.read(privacyRedactionConfigProvider.notifier);
      if (isWhitelist) {
        await notifier.setWhitelistTerms([...cfg.whitelistTerms, ...added]);
      } else {
        await notifier.setCustomTerms([...cfg.customTerms, ...added]);
      }
    } finally {
      WidgetsBinding.instance.addPostFrameCallback((_) => ctrl.dispose());
    }
  }

  Future<void> _confirmReset() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('恢复默认设置'),
        content: const Text('将脱敏档位、开关及自定义词表恢复为默认配置？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('恢复'),
          ),
        ],
      ),
    );
    if (confirm != true || !mounted) return;
    await ref.read(privacyRedactionConfigProvider.notifier).reset();
    if (mounted) {
      setState(() => _testResult = null);
      showAppToast(context, '已恢复默认脱敏设置');
    }
  }

  Future<void> _runTest() async {
    final text = _sampleCtrl.text;
    if (text.trim().isEmpty || _testing) return;
    setState(() => _testing = true);
    try {
      final config = ref.read(privacyRedactionConfigProvider);
      final result = await PrivacyRedactor.redactSingleText(
        text: text,
        config: config,
        nerEngine: OnnxPrivacyNerEngine.instance,
      );
      if (mounted) {
        setState(() => _testResult = result);
      }
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final config = ref.watch(privacyRedactionConfigProvider);
    final notifier = ref.read(privacyRedactionConfigProvider.notifier);
    final cs = Theme.of(context).colorScheme;
    final enabled = config.isEnabled;

    return Scaffold(
      appBar: AppBar(
        title: const Text('内容脱敏'),
        actions: [
          IconButton(
            icon: const Icon(Icons.restart_alt),
            tooltip: '恢复默认',
            onPressed: _confirmReset,
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        children: [
          SettingsGroupCard(
            children: [
              SwitchListTile(
                secondary: const Icon(Icons.shield_outlined),
                title: const Text('内容脱敏', style: settingsTileTitleStyle),
                subtitle: InlineCodeRow(
                  badges: [
                    InlineCodeSpec(
                      enabled ? config.level.label : '已关闭',
                      highlighted: enabled,
                      muted: !enabled,
                    ),
                    if (enabled && config.restoreOutput)
                      const InlineCodeSpec('自动还原'),
                  ],
                ),
                value: enabled,
                onChanged: notifier.toggle,
              ),
            ],
          ),
          const SettingsGroupLabel('脱敏策略'),
          SettingsGroupCard(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Text('脱敏范围', style: settingsTileTitleStyle),
                        const Spacer(),
                        Wrap(
                          spacing: 6,
                          children: [
                            for (final lvl in const [
                              PrivacyRedactionLevel.standard,
                              PrivacyRedactionLevel.strict,
                            ])
                              ChoiceChip(
                                label: Text(
                                  lvl.label,
                                  style: const TextStyle(fontSize: 12),
                                ),
                                selected: config.level == lvl,
                                visualDensity: VisualDensity.compact,
                                onSelected: enabled
                                    ? (_) => notifier.setLevel(lvl)
                                    : null,
                              ),
                          ],
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      enabled
                          ? config.level.shortDescription
                          : '开启后可选择标准或严格范围',
                      style: TextStyle(
                        fontSize: 12,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              SwitchListTile(
                title: const Text('自动还原原文', style: settingsTileTitleStyle),
                subtitle: const Text(
                  '收到回答后将占位符还原为原内容',
                  style: TextStyle(fontSize: 12),
                ),
                value: config.restoreOutput,
                onChanged: enabled ? notifier.setRestoreOutput : null,
              ),
              const Divider(height: 1),
              SwitchListTile(
                title: const Text('保护专业术语', style: settingsTileTitleStyle),
                subtitle: const Text(
                  '跳过常见译名术语与通用部门/科室名',
                  style: TextStyle(fontSize: 12),
                ),
                value: config.preserveDomainTerms,
                onChanged: enabled ? notifier.setPreserveDomainTerms : null,
              ),
            ],
          ),
          const SettingsGroupLabel('词表'),
          SettingsGroupCard(
            children: [
              _buildTermSection(
                context: context,
                title: '自定义屏蔽词',
                subtitle: '始终脱敏',
                terms: config.customTerms,
                enabled: enabled,
                onAdd: () => _showAddTermsDialog(isWhitelist: false),
                onDelete: (t) => notifier.setCustomTerms(
                  config.customTerms.where((e) => e != t).toList(),
                ),
              ),
              const Divider(height: 1),
              _buildTermSection(
                context: context,
                title: '免脱敏白名单',
                subtitle: '始终保留原文',
                terms: config.whitelistTerms,
                enabled: enabled,
                onAdd: () => _showAddTermsDialog(isWhitelist: true),
                onDelete: (t) => notifier.setWhitelistTerms(
                  config.whitelistTerms.where((e) => e != t).toList(),
                ),
              ),
            ],
          ),
          const SettingsGroupLabel('效果测试'),
          SettingsGroupCard(
            children: [
              Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    TextField(
                      controller: _sampleCtrl,
                      minLines: 3,
                      maxLines: 6,
                      style: const TextStyle(fontSize: 13, height: 1.4),
                      decoration: const InputDecoration(
                        hintText: '粘贴任意文本测试本地脱敏与还原效果',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        FilledButton.tonalIcon(
                          onPressed: _testing ? null : _runTest,
                          icon: _testing
                              ? const SizedBox(
                                  width: 14,
                                  height: 14,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.play_arrow_rounded, size: 18),
                          label: const Text('测试'),
                        ),
                        const Spacer(),
                        if (_testResult != null)
                          InlineCodePill(
                            spec: InlineCodeSpec(
                              '命中 ${_testResult!.stats.totalReplacements} 处 · ${_testResult!.stats.elapsedMs}ms',
                            ),
                          ),
                      ],
                    ),
                    if (_testResult != null) ...[
                      const SizedBox(height: 12),
                      _resultBox(
                        context,
                        label: '脱敏后（发给 AI）',
                        text: _testResult!.redactedText,
                      ),
                      if (config.restoreOutput &&
                          _testResult!.stats.hasRedactions) ...[
                        const SizedBox(height: 8),
                        _resultBox(
                          context,
                          label: '自动还原后（本地结果）',
                          text: _testResult!.restoredText,
                        ),
                      ],
                    ],
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildTermSection({
    required BuildContext context,
    required String title,
    required String subtitle,
    required List<String> terms,
    required bool enabled,
    required VoidCallback onAdd,
    required ValueChanged<String> onDelete,
  }) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 12, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(title, style: settingsTileTitleStyle),
                        if (terms.isNotEmpty) ...[
                          const SizedBox(width: 6),
                          InlineCodePill(
                            spec: InlineCodeSpec('${terms.length}'),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: TextStyle(
                        fontSize: 12,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              TextButton.icon(
                onPressed: enabled ? onAdd : null,
                icon: const Icon(Icons.add, size: 17),
                label: const Text('添加'),
              ),
            ],
          ),
          if (terms.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final term in terms)
                  InputChip(
                    label: Text(term, style: const TextStyle(fontSize: 12.5)),
                    visualDensity: VisualDensity.compact,
                    onDeleted: enabled ? () => onDelete(term) : null,
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _resultBox(
    BuildContext context, {
    required String label,
    required String text,
  }) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withValues(alpha: 0.4),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.6)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: cs.primary,
            ),
          ),
          const SizedBox(height: 4),
          SelectableText(
            text,
            style: const TextStyle(fontSize: 13, height: 1.45),
          ),
        ],
      ),
    );
  }
}
