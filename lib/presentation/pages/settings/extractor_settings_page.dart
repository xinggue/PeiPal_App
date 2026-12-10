import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:peipal/presentation/widgets/common/app_toast.dart';

import '../../../data/services/api/extractor_config.dart';
import '../../../providers/providers.dart';
import '../../widgets/common/unsaved_changes_guard.dart';

class ExtractorSettingsPage extends ConsumerStatefulWidget {
  const ExtractorSettingsPage({super.key});

  @override
  ConsumerState<ExtractorSettingsPage> createState() =>
      _ExtractorSettingsPageState();
}

class _ExtractorSettingsPageState extends ConsumerState<ExtractorSettingsPage> {
  late final TextEditingController _promptCtrl;
  bool _isLoading = true;
  String? _initialSnapshot;
  bool _lastDirty = false;

  bool get _hasUnsavedChanges =>
      !_isLoading &&
      _initialSnapshot != null &&
      _promptCtrl.text != _initialSnapshot;

  void _onTextChanged() {
    final dirty = _hasUnsavedChanges;
    if (dirty != _lastDirty && mounted) {
      _lastDirty = dirty;
      setState(() {});
    }
  }

  @override
  void initState() {
    super.initState();
    _promptCtrl = TextEditingController()..addListener(_onTextChanged);
    _load();
  }

  Future<void> _load() async {
    await ref.read(extractorConfigProvider.notifier).ready;
    if (!mounted) return;
    final cfg = ref.read(extractorConfigProvider);
    _promptCtrl.text = cfg.assistantPromptTemplate;
    setState(() {
      _isLoading = false;
      _initialSnapshot = _promptCtrl.text;
      _lastDirty = false;
    });
  }

  @override
  void dispose() {
    _promptCtrl.removeListener(_onTextChanged);
    _promptCtrl.dispose();
    super.dispose();
  }

  Future<bool> _save({bool showFeedback = true}) async {
    final cfg = ExtractorConfig(
      assistantPromptTemplate: _promptCtrl.text,
    );
    await ref.read(extractorConfigProvider.notifier).save(cfg);
    if (mounted) {
      setState(() {
        _initialSnapshot = _promptCtrl.text;
        _lastDirty = false;
      });
      if (showFeedback) {
        showAppToast(context, '已保存提示词设置');
      }
    }
    return true;
  }

  Future<void> _reset() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('恢复默认提示词'),
        content: const Text('确定将内容模板 AI 助手提示词恢复为默认设置吗？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('恢复默认'),
          ),
        ],
      ),
    );
    if (ok != true) return;

    await ref.read(extractorConfigProvider.notifier).reset();
    await _load();
    if (mounted) {
      showAppToast(context, '已恢复默认设置');
    }
  }

  void _insertPlaceholder(String token) {
    final text = _promptCtrl.text;
    final selection = _promptCtrl.selection;
    final newText = selection.isValid
        ? text.replaceRange(selection.start, selection.end, token)
        : '$text$token';
    _promptCtrl.text = newText;
    _promptCtrl.selection = TextSelection.collapsed(
      offset:
          (selection.isValid ? selection.start : text.length) + token.length,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return Scaffold(
        appBar: AppBar(title: const Text('内容模板 AI 助手')),
        body: const Center(child: CircularProgressIndicator()),
      );
    }

    final dirty = _hasUnsavedChanges;
    _lastDirty = dirty;

    const placeholders = [
      ('{target_doc_name}', '目标文书名称'),
      ('{template_name}', '当前模板名称'),
      ('{field_list}', '目标字段规格列表'),
    ];

    return UnsavedChangesGuard(
      hasUnsavedChanges: dirty,
      content: '当前提示词修改尚未保存，离开将会丢失修改。',
      onSave: () => _save(showFeedback: false),
      child: Scaffold(
        appBar: AppBar(
          title: const Text('内容模板 AI 助手'),
          actions: [
            TextButton(
              onPressed: _reset,
              child: const Text('恢复默认'),
            ),
            FilledButton(
              onPressed: () => _save(),
              child: const Text('保存'),
            ),
            const SizedBox(width: 8),
          ],
        ),
        body: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            const Text(
              '点击插入占位符：',
              style: TextStyle(fontSize: 12, color: Colors.grey),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                for (final p in placeholders)
                  ActionChip(
                    visualDensity: VisualDensity.compact,
                    avatar: const Icon(Icons.add, size: 14),
                    label: Text(
                      '${p.$1} ${p.$2}',
                      style: const TextStyle(fontSize: 12),
                    ),
                    onPressed: () => _insertPlaceholder(p.$1),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _promptCtrl,
              maxLines: 24,
              minLines: 14,
              decoration: const InputDecoration(
                border: OutlineInputBorder(),
                isDense: true,
              ),
              style: const TextStyle(fontSize: 13, height: 1.45),
            ),
          ],
        ),
      ),
    );
  }
}
