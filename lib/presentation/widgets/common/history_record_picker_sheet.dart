import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../domain/models/message.dart';

/// Shared multi-select bottom sheet for picking historical generated records
/// as reference material. Starred records appear first (with an optional
/// starred-only filter), and every card displays an inline structured preview
/// of its fields that can be expanded on tap.
Future<Set<String>?> showHistoryRecordPickerSheet({
  required BuildContext context,
  required List<Message> records,
  required Set<String> initialSelectedIds,
  Map<String, String> patientNameById = const {},
  String title = '选择历史文书',
}) {
  return showModalBottomSheet<Set<String>>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (ctx) => _HistoryRecordPickerSheet(
      records: records,
      initialSelectedIds: initialSelectedIds,
      patientNameById: patientNameById,
      title: title,
    ),
  );
}

class _HistoryRecordPickerSheet extends StatefulWidget {
  final List<Message> records;
  final Set<String> initialSelectedIds;
  final Map<String, String> patientNameById;
  final String title;

  const _HistoryRecordPickerSheet({
    required this.records,
    required this.initialSelectedIds,
    required this.patientNameById,
    required this.title,
  });

  @override
  State<_HistoryRecordPickerSheet> createState() =>
      _HistoryRecordPickerSheetState();
}

class _HistoryRecordPickerSheetState extends State<_HistoryRecordPickerSheet> {
  late final Set<String> _selected = Set<String>.from(widget.initialSelectedIds);
  final Set<String> _expandedIds = {};
  bool _starredOnly = false;
  String? _selectedTemplateFilter; // null = 全部文书类型

  int get _starredCount =>
      widget.records.where((r) => r.recordMeta?.isStarred == true).length;

  /// Distinct document type filters derived from the loaded records:
  /// key = templateId (or fallback templateName), label = display name.
  List<({String key, String label, int count})> _buildTemplateTypeFilters() {
    final counts = <String, int>{};
    final labels = <String, String>{};
    for (final r in widget.records) {
      final key = (r.templateId?.trim().isNotEmpty == true)
          ? r.templateId!.trim()
          : (r.recordMeta?.templateName?.trim().isNotEmpty == true
              ? 'name:${r.recordMeta!.templateName!.trim()}'
              : 'unknown');
      final label = (r.recordMeta?.templateName?.trim().isNotEmpty == true)
          ? r.recordMeta!.templateName!.trim()
          : '未分类文书';
      counts[key] = (counts[key] ?? 0) + 1;
      labels.putIfAbsent(key, () => label);
    }
    final list = [
      for (final e in counts.entries)
        (key: e.key, label: labels[e.key]!, count: e.value),
    ];
    list.sort((a, b) => b.count.compareTo(a.count));
    return list;
  }

  String _recordTemplateKey(Message r) {
    if (r.templateId?.trim().isNotEmpty == true) return r.templateId!.trim();
    if (r.recordMeta?.templateName?.trim().isNotEmpty == true) {
      return 'name:${r.recordMeta!.templateName!.trim()}';
    }
    return 'unknown';
  }

  List<({String label, String value})> _extractFields(Message m) {
    final rawJson = m.recordJson?.trim();
    if (rawJson == null || rawJson.isEmpty) return const [];
    final labels = <String, String>{
      for (final s in m.recordMeta?.slotSnapshots ?? const [])
        if (s['key'] != null)
          s['key'].toString(): (s['label']?.toString().trim().isNotEmpty == true
              ? s['label'].toString().trim()
              : s['key'].toString()),
    };
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is! Map) return const [];
      final out = <({String label, String value})>[];
      final seen = <String>{};
      for (final s in m.recordMeta?.slotSnapshots ?? const []) {
        final k = s['key']?.toString();
        if (k == null || !decoded.containsKey(k)) continue;
        final v = decoded[k]?.toString().trim() ?? '';
        if (v.isEmpty) continue;
        out.add((label: labels[k] ?? k, value: v));
        seen.add(k);
      }
      for (final e in decoded.entries) {
        final k = e.key.toString();
        if (seen.contains(k)) continue;
        final v = e.value?.toString().trim() ?? '';
        if (v.isEmpty) continue;
        out.add((label: labels[k] ?? k, value: v));
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  void _toggleSelect(String id) {
    setState(() {
      if (_selected.contains(id)) {
        _selected.remove(id);
      } else {
        _selected.add(id);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final df = DateFormat('MM-dd HH:mm');
    final typeFilters = _buildTemplateTypeFilters();

    final byType = _selectedTemplateFilter == null
        ? widget.records
        : widget.records
            .where((r) => _recordTemplateKey(r) == _selectedTemplateFilter)
            .toList();
    final starredInType =
        byType.where((r) => r.recordMeta?.isStarred == true).length;
    final visible = _starredOnly
        ? byType.where((r) => r.recordMeta?.isStarred == true).toList()
        : byType;

    // Build flat display items with optional section headers when both groups exist.
    final items = <Object>[];
    final hasStarred = visible.any((r) => r.recordMeta?.isStarred == true);
    final hasNormal = visible.any((r) => r.recordMeta?.isStarred != true);
    if (!_starredOnly && hasStarred && hasNormal) {
      items.add('★ 已收藏');
      var addedNormalHeader = false;
      for (final r in visible) {
        if (!addedNormalHeader && r.recordMeta?.isStarred != true) {
          items.add('全部历史文书');
          addedNormalHeader = true;
        }
        items.add(r);
      }
    } else {
      items.addAll(visible);
    }

    final currentTypeLabel = _selectedTemplateFilter == null
        ? '全部文书类型'
        : typeFilters
            .firstWhere(
              (f) => f.key == _selectedTemplateFilter,
              orElse: () => (key: '', label: '全部文书类型', count: 0),
            )
            .label;

    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.82,
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 12, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.title,
                      style: const TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  FilledButton.tonal(
                    style: FilledButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                    onPressed: () => Navigator.pop(context, _selected),
                    child: Text('确定 (${_selected.length})'),
                  ),
                ],
              ),
            ),
            // Compact filter row: Document type dropdown + Starred filter together
            if (typeFilters.length > 1 || _starredCount > 0)
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
                child: Row(
                  children: [
                    if (typeFilters.length > 1)
                      PopupMenuButton<String?>(
                        tooltip: '按文书类型筛选',
                        onSelected: (v) => setState(() {
                          _selectedTemplateFilter = v == '__ALL__' ? null : v;
                        }),
                        itemBuilder: (_) => [
                          PopupMenuItem<String?>(
                            value: '__ALL__',
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    '全部文书类型 (${widget.records.length})',
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: _selectedTemplateFilter == null
                                          ? FontWeight.w600
                                          : FontWeight.normal,
                                    ),
                                  ),
                                ),
                                if (_selectedTemplateFilter == null)
                                  Icon(Icons.check, size: 16, color: cs.primary),
                              ],
                            ),
                          ),
                          for (final f in typeFilters)
                            PopupMenuItem<String?>(
                              value: f.key,
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      '${f.label} (${f.count})',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 13,
                                        fontWeight:
                                            _selectedTemplateFilter == f.key
                                                ? FontWeight.w600
                                                : FontWeight.normal,
                                      ),
                                    ),
                                  ),
                                  if (_selectedTemplateFilter == f.key)
                                    Icon(Icons.check,
                                        size: 16, color: cs.primary),
                                ],
                              ),
                            ),
                        ],
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 5,
                          ),
                          decoration: BoxDecoration(
                            color: _selectedTemplateFilter != null
                                ? cs.primaryContainer.withValues(alpha: 0.55)
                                : cs.surfaceContainerLow,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: _selectedTemplateFilter != null
                                  ? cs.primary.withValues(alpha: 0.45)
                                  : cs.outlineVariant.withValues(alpha: 0.5),
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.schema_outlined,
                                size: 14,
                                color: _selectedTemplateFilter != null
                                    ? cs.primary
                                    : cs.onSurfaceVariant,
                              ),
                              const SizedBox(width: 5),
                              ConstrainedBox(
                                constraints:
                                    const BoxConstraints(maxWidth: 140),
                                child: Text(
                                  currentTypeLabel,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w500,
                                    color: _selectedTemplateFilter != null
                                        ? cs.primary
                                        : cs.onSurface,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 2),
                              Icon(
                                Icons.arrow_drop_down_rounded,
                                size: 18,
                                color: _selectedTemplateFilter != null
                                    ? cs.primary
                                    : cs.onSurfaceVariant,
                              ),
                            ],
                          ),
                        ),
                      ),
                    if (typeFilters.length > 1 && _starredCount > 0)
                      const SizedBox(width: 8),
                    if (_starredCount > 0)
                      InkWell(
                        borderRadius: BorderRadius.circular(8),
                        onTap: () =>
                            setState(() => _starredOnly = !_starredOnly),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 5,
                          ),
                          decoration: BoxDecoration(
                            color: _starredOnly
                                ? Colors.amber.withValues(alpha: 0.16)
                                : cs.surfaceContainerLow,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: _starredOnly
                                  ? Colors.amber.shade700
                                      .withValues(alpha: 0.55)
                                  : cs.outlineVariant.withValues(alpha: 0.5),
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                _starredOnly
                                    ? Icons.star_rounded
                                    : Icons.star_outline_rounded,
                                size: 15,
                                color: _starredOnly
                                    ? Colors.amber.shade800
                                    : cs.onSurfaceVariant,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                '仅看收藏 ($starredInType)',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w500,
                                  color: _starredOnly
                                      ? Colors.amber.shade900
                                      : cs.onSurface,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            const Divider(height: 1),
            if (visible.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 36),
                child: Center(child: Text('暂无可选的历史文书')),
              )
            else
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  padding: const EdgeInsets.fromLTRB(14, 10, 14, 18),
                  itemCount: items.length,
                  itemBuilder: (_, idx) {
                    final item = items[idx];
                    if (item is String) {
                      return Padding(
                        padding: EdgeInsets.only(
                          top: idx == 0 ? 0 : 8,
                          bottom: 6,
                          left: 2,
                        ),
                        child: Text(
                          item,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: item.startsWith('★')
                                ? Colors.amber.shade900
                                : cs.onSurfaceVariant,
                          ),
                        ),
                      );
                    }
                    final m = item as Message;
                    return _buildRecordCard(m, cs, df);
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildRecordCard(Message m, ColorScheme cs, DateFormat df) {
    final meta = m.recordMeta;
    final isStarred = meta?.isStarred == true;
    final isSelected = _selected.contains(m.id);
    final expanded = _expandedIds.contains(m.id);
    final pName = widget.patientNameById[m.patientId] ?? '';
    final title = (meta?.starNote?.trim().isNotEmpty == true)
        ? meta!.starNote!.trim()
        : (meta?.templateName?.trim().isNotEmpty == true
            ? meta!.templateName!.trim()
            : '已生成文书');

    final subParts = <String>[
      if (meta?.templateName?.trim().isNotEmpty == true &&
          meta!.templateName!.trim() != title)
        meta.templateName!.trim(),
      if (pName.isNotEmpty) pName,
      df.format(m.createdAt.toLocal()),
    ];

    final fields = _extractFields(m);
    final visibleFields = expanded ? fields : fields.take(2).toList();

    return Container(
      margin: const EdgeInsets.only(bottom: 9),
      decoration: BoxDecoration(
        color: isSelected
            ? cs.primaryContainer.withValues(alpha: 0.16)
            : cs.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isSelected
              ? cs.primary
              : cs.outlineVariant.withValues(alpha: 0.45),
          width: isSelected ? 1.4 : 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => _toggleSelect(m.id),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(6, 6, 12, 6),
              child: Row(
                children: [
                  Checkbox(
                    value: isSelected,
                    visualDensity: VisualDensity.compact,
                    onChanged: (_) => _toggleSelect(m.id),
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            if (isStarred) ...[
                              const Icon(
                                Icons.star_rounded,
                                size: 15,
                                color: Colors.amber,
                              ),
                              const SizedBox(width: 4),
                            ],
                            Expanded(
                              child: Text(
                                title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 1),
                        Text(
                          subParts.join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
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
            ),
          ),
          if (fields.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 9),
              child: InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: () => setState(() {
                  if (expanded) {
                    _expandedIds.remove(m.id);
                  } else {
                    _expandedIds.add(m.id);
                  }
                }),
                child: Container(
                  width: double.infinity,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
                  decoration: BoxDecoration(
                    color: cs.surfaceContainerLow,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final f in visibleFields) ...[
                        Text.rich(
                          TextSpan(
                            children: [
                              TextSpan(
                                text: '${f.label}：',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: cs.onSurface,
                                ),
                              ),
                              TextSpan(
                                text: expanded
                                    ? f.value
                                    : f.value.replaceAll('\n', ' '),
                                style: TextStyle(
                                  fontSize: 11.5,
                                  height: 1.35,
                                  color: cs.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                          maxLines: expanded ? null : 2,
                          overflow: expanded
                              ? TextOverflow.visible
                              : TextOverflow.ellipsis,
                        ),
                        if (f != visibleFields.last) const SizedBox(height: 4),
                      ],
                      if (fields.length > 2 ||
                          visibleFields.any((f) => f.value.length > 55)) ...[
                        const SizedBox(height: 4),
                        Text(
                          expanded
                              ? '收起预览 ▲'
                              : '展开全部字段 (共 ${fields.length} 项) ▼',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w500,
                            color: cs.primary,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
