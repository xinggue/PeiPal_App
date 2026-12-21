import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:peipal/presentation/widgets/common/app_toast.dart';

import '../../../data/services/api/quick_ai_setup_service.dart';
import '../../../providers/asr_providers_provider.dart';
import '../../../providers/document_parser_provider.dart';
import '../../../providers/llm_providers_provider.dart';
import '../../../providers/ocr_providers_provider.dart';
import '../../../providers/storefront_compliance_provider.dart';
import 'settings_ui_kit.dart';

class AiProvidersHubPage extends ConsumerStatefulWidget {
  const AiProvidersHubPage({super.key});

  @override
  ConsumerState<AiProvidersHubPage> createState() => _AiProvidersHubPageState();
}

class _AiProvidersHubPageState extends ConsumerState<AiProvidersHubPage> {
  ApiKeyGuideProvider _selectedQuickProvider = ApiKeyGuideProvider.deepseek;
  final TextEditingController _keyCtrl = TextEditingController();
  bool _obscureKey = true;
  bool _applying = false;
  bool _userEditedKey = false;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _syncInitialQuickSelection();
    });
  }

  @override
  void dispose() {
    _keyCtrl.dispose();
    super.dispose();
  }

  void _syncInitialQuickSelection() {
    final llmState = ref.read(llmProvidersProvider);
    final activeId = llmState.activeProvider?.id;
    if (activeId == ApiKeyGuideProvider.zhipu.name) {
      _selectedQuickProvider = ApiKeyGuideProvider.zhipu;
    } else if (activeId == ApiKeyGuideProvider.deepseek.name) {
      _selectedQuickProvider = ApiKeyGuideProvider.deepseek;
    }
    _prefillSavedKey(_selectedQuickProvider);
    setState(() {});
  }

  String _savedKeyFor(ApiKeyGuideProvider provider) {
    final llm = ref
        .read(llmProvidersProvider)
        .providers
        .where((p) => p.id == provider.name)
        .firstOrNull;
    return llm?.apiKey.trim() ?? '';
  }

  void _prefillSavedKey(ApiKeyGuideProvider provider) {
    if (_userEditedKey) return;
    _keyCtrl.text = _savedKeyFor(provider);
  }

  void _selectQuickProvider(ApiKeyGuideProvider provider) {
    if (_selectedQuickProvider == provider) return;
    setState(() {
      _selectedQuickProvider = provider;
      _userEditedKey = false;
      _errorText = null;
      _keyCtrl.text = _savedKeyFor(provider);
    });
  }

  Future<void> _pasteFromClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final pasted = data?.text?.trim() ?? '';
    if (pasted.isEmpty) {
      if (mounted) showAppToast(context, '剪贴板为空');
      return;
    }
    setState(() {
      _keyCtrl.text = pasted;
      _userEditedKey = true;
      _errorText = null;
    });
  }

  Future<void> _applyAllInOne() async {
    if (_applying) return;
    final key = _keyCtrl.text.trim();
    if (key.isEmpty) {
      setState(() => _errorText = '请先粘贴 ${_selectedQuickProvider.label} API Key');
      return;
    }
    setState(() {
      _applying = true;
      _errorText = null;
    });
    try {
      final err = await ref
          .read(quickAiSetupServiceProvider)
          .verifyAndConfigureAllInOne(
            provider: _selectedQuickProvider,
            apiKey: key,
          );
      if (!mounted) return;
      if (err != null) {
        setState(() => _errorText = err);
      } else {
        setState(() => _userEditedKey = false);
        showAppToast(
          context,
          '已将文本、识图、文件与语音全部切换为 ${_selectedQuickProvider.label}',
        );
      }
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isAiRestricted = ref.watch(isChinaAiRestrictedProvider);
    final llmState = ref.watch(llmProvidersProvider);
    final cs = Theme.of(context).colorScheme;

    // Populate saved key once async secure storage finishes loading.
    if (!_userEditedKey && _keyCtrl.text.isEmpty) {
      final saved = llmState.providers
              .where((p) => p.id == _selectedQuickProvider.name)
              .firstOrNull
              ?.apiKey
              .trim() ??
          '';
      if (saved.isNotEmpty) {
        _keyCtrl.text = saved;
      }
    }

    final hasSavedDeepSeek = llmState.providers
        .any((p) => p.id == 'deepseek' && p.apiKey.trim().isNotEmpty);
    final hasSavedZhipu = llmState.providers
        .any((p) => p.id == 'zhipu' && p.apiKey.trim().isNotEmpty);

    return Scaffold(
      appBar: AppBar(title: Text(isAiRestricted ? '识别服务' : '供应商管理')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
        children: [
          if (!isAiRestricted) ...[
            SettingsGroupCard(
              children: [
                ListTile(
                  leading: Icon(
                    Icons.menu_book_outlined,
                    color: cs.primary,
                  ),
                  title: const Text(
                    '获取 API Key 教程',
                    style: settingsTileTitleStyle,
                  ),
                  subtitle: const Text(
                    'DeepSeek / 智谱图文步骤',
                    style: TextStyle(fontSize: 12),
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => context.push('/settings/api-key-guides'),
                ),
              ],
            ),
            const SettingsGroupLabel('一键全套配置'),
            SettingsGroupCard(
              children: [
                Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: _QuickBrandTile(
                              label: 'DeepSeek',
                              iconAsset: 'assets/icons/deepseek.png',
                              selected: _selectedQuickProvider ==
                                  ApiKeyGuideProvider.deepseek,
                              hasSavedKey: hasSavedDeepSeek,
                              onTap: () => _selectQuickProvider(
                                ApiKeyGuideProvider.deepseek,
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: _QuickBrandTile(
                              label: '智谱',
                              iconAsset: 'assets/icons/zhipu.png',
                              selected: _selectedQuickProvider ==
                                  ApiKeyGuideProvider.zhipu,
                              hasSavedKey: hasSavedZhipu,
                              onTap: () => _selectQuickProvider(
                                ApiKeyGuideProvider.zhipu,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: _keyCtrl,
                        obscureText: _obscureKey,
                        onChanged: (_) {
                          _userEditedKey = true;
                          if (_errorText != null) {
                            setState(() => _errorText = null);
                          }
                        },
                        decoration: InputDecoration(
                          labelText: '${_selectedQuickProvider.label} API Key',
                          hintText: '粘贴 Key，一次配齐四项服务',
                          isDense: true,
                          border: const OutlineInputBorder(),
                          suffixIcon: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                icon: Icon(
                                  _obscureKey
                                      ? Icons.visibility_outlined
                                      : Icons.visibility_off_outlined,
                                  size: 19,
                                ),
                                tooltip: _obscureKey ? '显示' : '隐藏',
                                onPressed: () => setState(
                                  () => _obscureKey = !_obscureKey,
                                ),
                              ),
                              TextButton(
                                onPressed: _pasteFromClipboard,
                                style: TextButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                  ),
                                  minimumSize: const Size(0, 32),
                                ),
                                child: const Text('粘贴'),
                              ),
                              const SizedBox(width: 4),
                            ],
                          ),
                        ),
                      ),
                      if (_errorText != null) ...[
                        const SizedBox(height: 8),
                        Text(
                          _errorText!,
                          style: TextStyle(
                            fontSize: 12,
                            color: cs.error,
                          ),
                        ),
                      ],
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: FilledButton(
                              onPressed: _applying ? null : _applyAllInOne,
                              child: _applying
                                  ? const SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: Colors.white,
                                      ),
                                    )
                                  : Text(
                                      '验证并全部使用 ${_selectedQuickProvider.label}',
                                    ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '将同时启用 ${_selectedQuickProvider.label} 的文本、识图、文件解析与语音识别',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ],
          SettingsGroupLabel(isAiRestricted ? '识别与解析' : '按项配置'),
          SettingsGroupCard(
            children: [
              if (!isAiRestricted) ...[
                ListTile(
                  leading: const Icon(Icons.psychology_outlined),
                  title: const Text('大语言模型', style: settingsTileTitleStyle),
                  subtitle: Consumer(
                    builder: (ctx, ref, _) {
                      final active =
                          ref.watch(llmProvidersProvider).activeProvider;
                      if (active == null || !active.isConfigured) {
                        return const InlineCodeRow(
                          badges: [InlineCodeSpec('未配置 Key', muted: true)],
                        );
                      }
                      final model = active.selectedModel.trim();
                      return InlineCodeRow(
                        badges: [
                          InlineCodeSpec(active.name),
                          if (model.isNotEmpty)
                            InlineCodeSpec(
                              model,
                              mono: true,
                              highlighted: true,
                            )
                          else
                            const InlineCodeSpec('未设定模型', muted: true),
                        ],
                      );
                    },
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => context.push('/settings/llm-providers'),
                ),
                const Divider(height: 1),
              ],
              ListTile(
                leading: const Icon(Icons.image_search),
                title: const Text('图像识别', style: settingsTileTitleStyle),
                subtitle: Consumer(
                  builder: (ctx, ref, _) {
                    final active =
                        ref.watch(ocrProvidersProvider).activeProvider;
                    if (active == null || !active.isConfigured) {
                      return const InlineCodeRow(
                        badges: [InlineCodeSpec('未配置', muted: true)],
                      );
                    }
                    final model = active.selectedModel.trim();
                    return InlineCodeRow(
                      badges: [
                        InlineCodeSpec(
                          active.name,
                          highlighted: model.isEmpty || model == active.name,
                        ),
                        if (model.isNotEmpty && model != active.name)
                          InlineCodeSpec(
                            model,
                            mono: true,
                            highlighted: true,
                          ),
                      ],
                    );
                  },
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => context.push('/settings/ocr'),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.description_outlined),
                title: const Text('文件解析', style: settingsTileTitleStyle),
                subtitle: Consumer(
                  builder: (ctx, ref, _) {
                    final active = ref
                        .watch(documentParserProvider)
                        .valueOrNull
                        ?.activeProvider;
                    if (active == null || !active.isConfigured) {
                      return const InlineCodeRow(
                        badges: [InlineCodeSpec('未配置', muted: true)],
                      );
                    }
                    return InlineCodeRow(
                      badges: [InlineCodeSpec(active.name, highlighted: true)],
                    );
                  },
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => context.push('/settings/document-parser'),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.mic),
                title: const Text('语音识别', style: settingsTileTitleStyle),
                subtitle: Consumer(
                  builder: (ctx, ref, _) {
                    final active =
                        ref.watch(asrProvidersProvider).activeProvider;
                    if (active == null || !active.isConfigured) {
                      return const InlineCodeRow(
                        badges: [InlineCodeSpec('未配置', muted: true)],
                      );
                    }
                    final model = active.selectedModel.trim();
                    return InlineCodeRow(
                      badges: [
                        InlineCodeSpec(
                          active.name,
                          highlighted: active.isLocal || model.isEmpty,
                        ),
                        if (!active.isLocal &&
                            model.isNotEmpty &&
                            model != active.name)
                          InlineCodeSpec(
                            model,
                            mono: true,
                            highlighted: true,
                          ),
                      ],
                    );
                  },
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => context.push('/settings/asr'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _QuickBrandTile extends StatelessWidget {
  final String label;
  final String iconAsset;
  final bool selected;
  final bool hasSavedKey;
  final VoidCallback onTap;

  const _QuickBrandTile({
    required this.label,
    required this.iconAsset,
    required this.selected,
    required this.hasSavedKey,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Material(
      color: selected
          ? cs.primary.withValues(alpha: 0.08)
          : cs.surfaceContainerHighest.withValues(alpha: 0.3),
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: selected
                  ? cs.primary
                  : cs.outlineVariant.withValues(alpha: 0.5),
              width: selected ? 1.4 : 1,
            ),
          ),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: Image.asset(
                  iconAsset,
                  width: 24,
                  height: 24,
                  excludeFromSemantics: true,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: selected ? cs.primary : cs.onSurface,
                      ),
                    ),
                    if (hasSavedKey)
                      Text(
                        '已有 Key',
                        style: TextStyle(
                          fontSize: 10.5,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
              ),
              if (selected)
                Icon(Icons.check_circle_rounded, size: 17, color: cs.primary),
            ],
          ),
        ),
      ),
    );
  }
}
