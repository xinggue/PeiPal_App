import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:peipal/presentation/widgets/common/app_toast.dart';

import '../../../domain/models/catalog_definition.dart';
import '../../../domain/models/template.dart';
import '../../../providers/providers.dart';
import '../../widgets/common/control_key_pad.dart';
import '../../widgets/common/unsaved_changes_guard.dart';

/// Simplified user-facing field kinds mapped losslessly onto [SlotType].
/// Underlying [SlotType] preserves all 6 enum values for full backward compatibility.
enum _SimpleFieldKind { text, singleChoice, multiChoice, date }

/// Compact half-screen field editor sheet:
/// - Main area shows only the 3 high-frequency fields: 字段名称 / 填写形式 / 默认值;
/// - Low-frequency settings (关联标准词库 / 缺省按键动作 / 字段跳题与依赖条件)
///   are collapsed under "高级设置" by default (auto-expands if a broken condition exists).
class SlotEditorSheet extends StatefulWidget {
  final TemplateSlot? initialSlot;
  final List<TemplateSlot> existingSlots;
  final ValueChanged<TemplateSlot> onSave;
  final VoidCallback? onDelete;

  const SlotEditorSheet({
    super.key,
    this.initialSlot,
    required this.existingSlots,
    required this.onSave,
    this.onDelete,
  });

  static Future<void> show({
    required BuildContext context,
    TemplateSlot? initialSlot,
    required List<TemplateSlot> existingSlots,
    required ValueChanged<TemplateSlot> onSave,
    VoidCallback? onDelete,
  }) {
    return showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => SlotEditorSheet(
        initialSlot: initialSlot,
        existingSlots: existingSlots,
        onSave: onSave,
        onDelete: onDelete,
      ),
    );
  }

  @override
  State<SlotEditorSheet> createState() => _SlotEditorSheetState();
}

class _SlotEditorSheetState extends State<SlotEditorSheet> {
  late final TextEditingController _nameCtrl;
  late final TextEditingController _dvCtrl;
  late final TextEditingController _optionsCtrl;
  late final TextEditingController _preCtrl;
  late final TextEditingController _postCtrl;

  late SlotType _type;
  Condition? _cond;
  String? _catalogType;

  bool _advancedExpanded = false;
  bool _preKeyPadExpanded = false;
  bool _postKeyPadExpanded = false;
  late final String _initialSnapshot;
  bool _lastDirty = false;

  bool get _isEditing => widget.initialSlot != null;

  _SimpleFieldKind get _simpleKind => switch (_type) {
        SlotType.text || SlotType.multiline => _SimpleFieldKind.text,
        SlotType.dropdown || SlotType.typedChoice => _SimpleFieldKind.singleChoice,
        SlotType.checkbox => _SimpleFieldKind.multiChoice,
        SlotType.date => _SimpleFieldKind.date,
      };

  bool get _needsOptions =>
      _simpleKind == _SimpleFieldKind.singleChoice ||
      _simpleKind == _SimpleFieldKind.multiChoice;

  List<TemplateSlot> get _conditionCandidateSlots {
    final seen = <String>{};
    return widget.existingSlots
        .where((s) => s.key != widget.initialSlot?.key && seen.add(s.key))
        .toList();
  }

  bool get _hasBrokenCond =>
      _cond != null &&
      !_conditionCandidateSlots.any((s) => s.key == _cond!.field);

  String _computeSnapshot() => jsonEncode({
        'name': _nameCtrl.text,
        'dv': _dvCtrl.text,
        'options': _optionsCtrl.text,
        'pre': _preCtrl.text,
        'post': _postCtrl.text,
        'type': _type.name,
        'cond': _cond?.toJson(),
        'catalogType': _catalogType,
      });

  bool get _hasUnsavedChanges => _computeSnapshot() != _initialSnapshot;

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
    final s = widget.initialSlot;
    final initialName =
        (s != null && s.label.isNotEmpty) ? s.label : (s?.key ?? '');
    _nameCtrl = TextEditingController(text: initialName)
      ..addListener(_onTextChanged);
    _dvCtrl = TextEditingController(text: s?.defaultValue ?? '')
      ..addListener(_onTextChanged);
    _optionsCtrl = TextEditingController(text: s?.options?.join('\n') ?? '')
      ..addListener(_onTextChanged);
    _preCtrl = TextEditingController(text: s?.preKeys.join(', ') ?? '')
      ..addListener(_onTextChanged);
    _postCtrl = TextEditingController(text: s?.postKeys.join(', ') ?? '')
      ..addListener(_onTextChanged);
    _type = s?.type ?? SlotType.text;
    _cond = s?.condition;
    _catalogType = s?.catalogType;
    // Never hide a broken condition inside the collapsed section.
    _advancedExpanded = _hasBrokenCond;
    _initialSnapshot = _computeSnapshot();
  }

  @override
  void dispose() {
    _nameCtrl.removeListener(_onTextChanged);
    _dvCtrl.removeListener(_onTextChanged);
    _optionsCtrl.removeListener(_onTextChanged);
    _preCtrl.removeListener(_onTextChanged);
    _postCtrl.removeListener(_onTextChanged);
    _nameCtrl.dispose();
    _dvCtrl.dispose();
    _optionsCtrl.dispose();
    _preCtrl.dispose();
    _postCtrl.dispose();
    super.dispose();
  }

  void _selectKind(_SimpleFieldKind kind) {
    setState(() {
      _type = switch (kind) {
        _SimpleFieldKind.text => SlotType.text,
        _SimpleFieldKind.singleChoice => SlotType.dropdown,
        _SimpleFieldKind.multiChoice => SlotType.checkbox,
        _SimpleFieldKind.date => SlotType.date,
      };
    });
  }

  bool _submit({bool popOnSuccess = true}) {
    final name = _nameCtrl.text.trim();
    if (name.isEmpty) {
      showAppToast(context, '字段名称不能为空');
      return false;
    }

    if (_cond != null) {
      final validKeys = _conditionCandidateSlots.map((s) => s.key).toSet();
      if (_cond!.field.isEmpty || !validKeys.contains(_cond!.field)) {
        if (!_advancedExpanded) {
          setState(() => _advancedExpanded = true);
        }
        showAppToast(context, '请选择有效的前置字段，或关闭显示条件');
        return false;
      }
    }

    // Preserve original slot.key when editing so downstream content templates stay valid.
    final finalKey = widget.initialSlot?.key.isNotEmpty == true
        ? widget.initialSlot!.key
        : _uniqueNewKey(name);

    final preKeys = _preCtrl.text
        .split(',')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    final postKeys = _postCtrl.text
        .split(',')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();

    final options = _needsOptions
        ? _optionsCtrl.text
            .split('\n')
            .map((s) => s.trim())
            .where((s) => s.isNotEmpty)
            .toList()
        : null;

    final updated = (widget.initialSlot ??
            TemplateSlot(
              key: finalKey,
              label: name,
              type: _type,
              order: widget.existingSlots.length,
            ))
        .copyWith(
      key: finalKey,
      label: name,
      type: _type,
      defaultValue: _dvCtrl.text.trim().isEmpty ? null : _dvCtrl.text.trim(),
      clearDefaultValue: _dvCtrl.text.trim().isEmpty,
      options: options,
      clearOptions: options == null || options.isEmpty,
      preKeys: preKeys,
      postKeys: postKeys,
      condition: _cond,
      clearCondition: _cond == null,
      catalogType: _catalogType,
      clearCatalogType: _catalogType == null || _catalogType!.isEmpty,
    );

    widget.onSave(updated);
    if (popOnSuccess && Navigator.canPop(context)) {
      Navigator.pop(context);
    }
    return true;
  }

  String _uniqueNewKey(String base) {
    final existing = widget.existingSlots.map((s) => s.key).toSet();
    if (!existing.contains(base)) return base;
    var n = 2;
    while (existing.contains('${base}_$n')) {
      n++;
    }
    return '${base}_$n';
  }

  String _advancedSummary(List<CatalogDefinition> catalogs) {
    final parts = <String>[];
    if (_catalogType != null && _catalogType!.isNotEmpty) {
      final hit = catalogs.where((c) => c.id == _catalogType).firstOrNull;
      parts.add(hit?.name ?? _catalogType!);
    }
    if (_preCtrl.text.trim().isNotEmpty || _postCtrl.text.trim().isNotEmpty) {
      parts.add('按键');
    }
    if (_cond != null) {
      parts.add(_hasBrokenCond ? '条件失效' : '条件');
    }
    return parts.join(' · ');
  }

  InputDecoration _fieldDecoration(
    ColorScheme cs, {
    String? hintText,
    String? labelText,
    String? errorText,
  }) {
    return InputDecoration(
      labelText: labelText,
      hintText: hintText,
      errorText: errorText,
      hintStyle: TextStyle(
        fontSize: 13,
        color: cs.onSurfaceVariant.withValues(alpha: 0.55),
      ),
      filled: true,
      fillColor: cs.surface,
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.6)),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.6)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final dirty = _hasUnsavedChanges;
    _lastDirty = dirty;
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    final maxSheetHeight = MediaQuery.sizeOf(context).height * 0.88;

    return UnsavedChangesGuard(
      hasUnsavedChanges: dirty,
      content: '当前字段配置尚未保存，离开将会丢失修改。',
      onSave: () async => _submit(popOnSuccess: false),
      child: Material(
        color: cs.surfaceContainerLowest,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxSheetHeight),
          child: SafeArea(
            top: false,
            child: Padding(
              padding: EdgeInsets.only(bottom: bottomInset),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Drag handle
                  Padding(
                    padding: const EdgeInsets.only(top: 10, bottom: 4),
                    child: Container(
                      width: 36,
                      height: 4,
                      decoration: BoxDecoration(
                        color: cs.outlineVariant.withValues(alpha: 0.7),
                        borderRadius: BorderRadius.circular(999),
                      ),
                    ),
                  ),
                  // Compact header
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 8, 8),
                    child: Row(
                      children: [
                        Text(
                          _isEditing ? '编辑字段' : '添加字段',
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const Spacer(),
                        TextButton(
                          onPressed: _submit,
                          child: const Text(
                            '保存',
                            style: TextStyle(fontWeight: FontWeight.w600),
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.close, size: 20),
                          visualDensity: VisualDensity.compact,
                          onPressed: () => Navigator.maybePop(context),
                        ),
                      ],
                    ),
                  ),
                  Divider(
                    height: 1,
                    color: cs.outlineVariant.withValues(alpha: 0.4),
                  ),
                  // Scrollable body
                  Flexible(
                    child: ListView(
                      shrinkWrap: true,
                      padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
                      children: [
                        // 1. 字段名称
                        Row(
                          children: [
                            Text(
                              '字段名称',
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                            const Text(
                              ' *',
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.bold,
                                color: Colors.red,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        TextField(
                          controller: _nameCtrl,
                          minLines: 1,
                          maxLines: null,
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                          ),
                          decoration: _fieldDecoration(
                            cs,
                            hintText: '如：主诉、现病史、过敏史…',
                          ),
                        ),
                        const SizedBox(height: 14),

                        // 2. 填写形式（4 项精简分段）
                        Text(
                          '填写形式',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 6),
                        _buildKindSelector(cs),

                        // 选项列表（仅单选/多选显示）
                        if (_needsOptions) ...[
                          const SizedBox(height: 12),
                          Text(
                            '可选选项（每行一个）',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 6),
                          TextField(
                            controller: _optionsCtrl,
                            minLines: 2,
                            maxLines: 5,
                            style: const TextStyle(fontSize: 13.5),
                            decoration: _fieldDecoration(
                              cs,
                              hintText: '如：\n无\n有\n轻度\n重度',
                            ),
                          ),
                        ],
                        const SizedBox(height: 14),

                        // 3. 默认值（可选）
                        Text(
                          '默认值（可选）',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 6),
                        TextField(
                          controller: _dvCtrl,
                          minLines: 1,
                          maxLines: 3,
                          style: const TextStyle(fontSize: 13.5),
                          decoration: _fieldDecoration(
                            cs,
                            hintText: '未生成时使用的缺省内容',
                          ),
                        ),
                        const SizedBox(height: 14),

                        // 4. 高级设置（默认折叠：词库 / 缺省按键 / 跳题条件）
                        _buildAdvancedSection(cs),
                        const SizedBox(height: 18),

                        // 底部保存 / 删除
                        Row(
                          children: [
                            if (_isEditing && widget.onDelete != null) ...[
                              OutlinedButton.icon(
                                icon: const Icon(
                                  Icons.delete_outline,
                                  size: 18,
                                  color: Colors.red,
                                ),
                                label: const Text(
                                  '删除',
                                  style: TextStyle(color: Colors.red),
                                ),
                                style: OutlinedButton.styleFrom(
                                  side: BorderSide(
                                    color: Colors.red.withValues(alpha: 0.55),
                                  ),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 16,
                                    vertical: 12,
                                  ),
                                ),
                                onPressed: () {
                                  widget.onDelete!();
                                  if (Navigator.canPop(context)) {
                                    Navigator.pop(context);
                                  }
                                },
                              ),
                              const SizedBox(width: 10),
                            ],
                            Expanded(
                              child: FilledButton(
                                style: FilledButton.styleFrom(
                                  padding:
                                      const EdgeInsets.symmetric(vertical: 12),
                                ),
                                onPressed: _submit,
                                child: Text(
                                  _isEditing ? '保存字段' : '添加字段',
                                  style: const TextStyle(
                                    fontSize: 14.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildKindSelector(ColorScheme cs) {
    const items = [
      (_SimpleFieldKind.text, '文本'),
      (_SimpleFieldKind.singleChoice, '单选'),
      (_SimpleFieldKind.multiChoice, '多选'),
      (_SimpleFieldKind.date, '日期'),
    ];
    final current = _simpleKind;

    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.45)),
      ),
      child: Row(
        children: [
          for (final (kind, label) in items)
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => _selectKind(kind),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 140),
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  decoration: BoxDecoration(
                    color: current == kind ? cs.surface : Colors.transparent,
                    borderRadius: BorderRadius.circular(7),
                    boxShadow: current == kind
                        ? [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.06),
                              blurRadius: 3,
                              offset: const Offset(0, 1),
                            ),
                          ]
                        : null,
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    label,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight:
                          current == kind ? FontWeight.w600 : FontWeight.w500,
                      color: current == kind
                          ? cs.primary
                          : cs.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildAdvancedSection(ColorScheme cs) {
    return Consumer(
      builder: (context, ref, _) {
        final catalogs = (ref.watch(catalogsProvider).valueOrNull ??
                const <CatalogDefinition>[])
            .where((c) => c.isEnabled)
            .toList();
        final summary = _advancedSummary(catalogs);
        final broken = _hasBrokenCond;

        return Material(
          color: cs.surfaceContainerLow,
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(
              color: broken
                  ? Colors.red.withValues(alpha: 0.55)
                  : cs.outlineVariant.withValues(alpha: 0.5),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              InkWell(
                onTap: () =>
                    setState(() => _advancedExpanded = !_advancedExpanded),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 11,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        _advancedExpanded
                            ? Icons.keyboard_arrow_down_rounded
                            : Icons.keyboard_arrow_right_rounded,
                        size: 18,
                        color: broken ? Colors.red : cs.onSurfaceVariant,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        '高级设置',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: broken ? Colors.red : cs.onSurface,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          summary.isNotEmpty
                              ? summary
                              : '词库 · 按键 · 跳题条件',
                          textAlign: TextAlign.end,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: broken
                                ? Colors.red
                                : cs.onSurfaceVariant.withValues(
                                    alpha: summary.isNotEmpty ? 0.9 : 0.65,
                                  ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (_advancedExpanded) ...[
                Divider(
                  height: 1,
                  color: cs.outlineVariant.withValues(alpha: 0.4),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 12, 12, 14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // 1. 关联标准词库
                      DropdownButtonFormField<String?>(
                        initialValue: catalogs.any((c) => c.id == _catalogType)
                            ? _catalogType
                            : null,
                        isExpanded: true,
                        decoration: _fieldDecoration(
                          cs,
                          labelText: '关联标准词库',
                        ),
                        items: [
                          const DropdownMenuItem<String?>(
                            value: null,
                            child: Text('不关联'),
                          ),
                          for (final c in catalogs)
                            DropdownMenuItem<String?>(
                              value: c.id,
                              child: Text(c.name),
                            ),
                        ],
                        onChanged: (value) =>
                            setState(() => _catalogType = value),
                      ),
                      const SizedBox(height: 14),

                      // 2. 缺省按键动作
                      Text(
                        '缺省按键动作',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _preCtrl,
                              maxLines: 1,
                              style: const TextStyle(fontSize: 13),
                              decoration: _fieldDecoration(
                                cs,
                                labelText: '输入前动作',
                                hintText: '{TAB}, {CTRL+A}',
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          FilledButton.tonalIcon(
                            icon: Icon(
                              _preKeyPadExpanded ? Icons.close : Icons.add,
                              size: 15,
                            ),
                            label: Text(
                              _preKeyPadExpanded ? '收起' : '按键',
                              style: const TextStyle(fontSize: 12),
                            ),
                            style: FilledButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 10,
                              ),
                            ),
                            onPressed: () => setState(
                              () => _preKeyPadExpanded = !_preKeyPadExpanded,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      ControlKeyPad(
                        controller: _preCtrl,
                        label: '快捷按键与系统组合键',
                        isExpanded: _preKeyPadExpanded,
                        onExpansionChanged: (v) =>
                            setState(() => _preKeyPadExpanded = v),
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _postCtrl,
                              maxLines: 1,
                              style: const TextStyle(fontSize: 13),
                              decoration: _fieldDecoration(
                                cs,
                                labelText: '输入后动作',
                                hintText: '{ENTER}, {TAB}',
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          FilledButton.tonalIcon(
                            icon: Icon(
                              _postKeyPadExpanded ? Icons.close : Icons.add,
                              size: 15,
                            ),
                            label: Text(
                              _postKeyPadExpanded ? '收起' : '按键',
                              style: const TextStyle(fontSize: 12),
                            ),
                            style: FilledButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 10,
                              ),
                            ),
                            onPressed: () => setState(
                              () => _postKeyPadExpanded = !_postKeyPadExpanded,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      ControlKeyPad(
                        controller: _postCtrl,
                        label: '快捷按键与系统组合键',
                        isExpanded: _postKeyPadExpanded,
                        onExpansionChanged: (v) =>
                            setState(() => _postKeyPadExpanded = v),
                      ),
                      const SizedBox(height: 14),
                      Divider(
                        height: 1,
                        color: cs.outlineVariant.withValues(alpha: 0.4),
                      ),
                      const SizedBox(height: 8),

                      // 3. 字段跳题与依赖条件
                      _buildConditionEditor(cs),
                    ],
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  Widget _buildConditionEditor(ColorScheme cs) {
    final candidates = _conditionCandidateSlots;
    final hasValidField =
        _cond != null && candidates.any((s) => s.key == _cond!.field);
    final missingField =
        _cond != null && _cond!.field.isNotEmpty && !hasValidField
            ? _cond!.field
            : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          title: Text(
            missingField != null
                ? '字段跳题与依赖条件 ⚠'
                : '字段跳题与依赖条件',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: missingField != null ? Colors.red : cs.onSurface,
            ),
          ),
          value: _cond != null,
          onChanged: (v) {
            setState(() {
              _cond = v
                  ? Condition(
                      field: candidates.firstOrNull?.key ?? '',
                      operator: ConditionOperator.equals,
                    )
                  : null;
            });
          },
        ),
        if (_cond != null) ...[
          const SizedBox(height: 6),
          DropdownButtonFormField<String>(
            initialValue: hasValidField ? _cond!.field : null,
            isExpanded: true,
            hint: Text(
              candidates.isEmpty ? '暂无可选前置字段' : '请选择前置字段',
            ),
            decoration: _fieldDecoration(
              cs,
              labelText: '控制前置字段',
              errorText: missingField != null
                  ? '原前置字段「$missingField」已删除，请重新选择或关闭条件'
                  : null,
            ),
            items: candidates
                .map((s) => DropdownMenuItem(
                      value: s.key,
                      child: Text(s.label.isNotEmpty ? s.label : s.key),
                    ))
                .toList(),
            onChanged: candidates.isEmpty
                ? null
                : (v) {
                    if (v != null) {
                      setState(() {
                        _cond = Condition(
                          field: v,
                          operator: _cond!.operator,
                          value: _cond!.value,
                          valueList: _cond!.valueList,
                        );
                      });
                    }
                  },
          ),
          const SizedBox(height: 10),
          DropdownButtonFormField<ConditionOperator>(
            initialValue: _cond!.operator,
            decoration: _fieldDecoration(
              cs,
              labelText: '逻辑判断关系',
            ),
            items: const [
              DropdownMenuItem(
                value: ConditionOperator.equals,
                child: Text('等于'),
              ),
              DropdownMenuItem(
                value: ConditionOperator.notEquals,
                child: Text('不等于'),
              ),
              DropdownMenuItem(
                value: ConditionOperator.contains,
                child: Text('包含'),
              ),
              DropdownMenuItem(
                value: ConditionOperator.notEmpty,
                child: Text('非空'),
              ),
              DropdownMenuItem(
                value: ConditionOperator.isEmpty,
                child: Text('为空'),
              ),
              DropdownMenuItem(
                value: ConditionOperator.greaterThan,
                child: Text('大于 (数值)'),
              ),
              DropdownMenuItem(
                value: ConditionOperator.lessThan,
                child: Text('小于 (数值)'),
              ),
              DropdownMenuItem(
                value: ConditionOperator.inList,
                child: Text('属于列表之一'),
              ),
            ],
            onChanged: (op) {
              if (op != null) {
                setState(() {
                  _cond = Condition(
                    field: _cond!.field,
                    operator: op,
                    value: _cond!.value,
                    valueList: _cond!.valueList,
                  );
                });
              }
            },
          ),
          if (_cond!.operator != ConditionOperator.notEmpty &&
              _cond!.operator != ConditionOperator.isEmpty) ...[
            const SizedBox(height: 10),
            TextFormField(
              initialValue: _cond!.value ?? _cond!.valueList?.join(',') ?? '',
              decoration: _fieldDecoration(
                cs,
                labelText: _cond!.operator == ConditionOperator.inList
                    ? '比对值列表 (英文逗号分隔)'
                    : '目标比对值',
              ),
              onChanged: (val) {
                if (_cond!.operator == ConditionOperator.inList) {
                  _cond = Condition(
                    field: _cond!.field,
                    operator: _cond!.operator,
                    valueList: val.split(',').map((s) => s.trim()).toList(),
                  );
                } else {
                  _cond = Condition(
                    field: _cond!.field,
                    operator: _cond!.operator,
                    value: val,
                  );
                }
              },
            ),
          ],
        ],
      ],
    );
  }
}
