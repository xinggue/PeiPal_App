import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../data/repositories/settings_repository.dart';
import '../domain/models/content_template.dart';
import '../domain/models/llm_reasoning_effort.dart';
import '../domain/models/template.dart';
import 'providers.dart';

const _uuid = Uuid();
const String kChatQuickPresetsEnabledKey = 'chat_quick_presets_enabled';
const String kRecentGenerationPresetsKey = 'recent_generation_presets';

/// 一条可持久化的快捷生成预设（置顶收藏项与最近生成记录相互独立持久化）。
class QuickGenerationPreset {
  final String id;
  final String templateId;
  final String templateName;
  final String? contentTemplateId;
  final String? contentTemplateName;
  final bool allMaterials;
  final bool selectAllSlots;
  final List<String> selectedSlotKeys;
  final String? reasoningEffort;
  final String? customTitle;
  final bool isPinned;
  final DateTime lastUsedAt;

  const QuickGenerationPreset({
    required this.id,
    required this.templateId,
    required this.templateName,
    this.contentTemplateId,
    this.contentTemplateName,
    this.allMaterials = true,
    this.selectAllSlots = true,
    this.selectedSlotKeys = const [],
    this.reasoningEffort,
    this.customTitle,
    this.isPinned = false,
    required this.lastUsedAt,
  });

  factory QuickGenerationPreset.create({
    required Template template,
    ContentTemplate? contentTemplate,
    required bool allMaterials,
    required bool selectAllSlots,
    required List<String> selectedSlotKeys,
    String? reasoningEffort,
    String? customTitle,
    bool isPinned = false,
    DateTime? lastUsedAt,
  }) {
    return QuickGenerationPreset(
      id: _uuid.v4(),
      templateId: template.id,
      templateName: template.name,
      contentTemplateId: contentTemplate?.id,
      contentTemplateName: contentTemplate?.name,
      allMaterials: allMaterials,
      selectAllSlots: selectAllSlots,
      selectedSlotKeys: List<String>.from(selectedSlotKeys),
      reasoningEffort: reasoningEffort,
      customTitle: customTitle?.trim().isEmpty == true ? null : customTitle?.trim(),
      isPinned: isPinned,
      lastUsedAt: lastUsedAt ?? DateTime.now(),
    );
  }

  QuickGenerationPreset copyWith({
    String? templateName,
    String? contentTemplateId,
    bool clearContentTemplate = false,
    String? contentTemplateName,
    bool? allMaterials,
    bool? selectAllSlots,
    List<String>? selectedSlotKeys,
    String? reasoningEffort,
    bool clearReasoningEffort = false,
    String? customTitle,
    bool clearCustomTitle = false,
    bool? isPinned,
    DateTime? lastUsedAt,
  }) {
    return QuickGenerationPreset(
      id: id,
      templateId: templateId,
      templateName: templateName ?? this.templateName,
      contentTemplateId:
          clearContentTemplate ? null : (contentTemplateId ?? this.contentTemplateId),
      contentTemplateName:
          clearContentTemplate ? null : (contentTemplateName ?? this.contentTemplateName),
      allMaterials: allMaterials ?? this.allMaterials,
      selectAllSlots: selectAllSlots ?? this.selectAllSlots,
      selectedSlotKeys: selectedSlotKeys ?? this.selectedSlotKeys,
      reasoningEffort:
          clearReasoningEffort ? null : (reasoningEffort ?? this.reasoningEffort),
      customTitle: clearCustomTitle ? null : (customTitle ?? this.customTitle),
      isPinned: isPinned ?? this.isPinned,
      lastUsedAt: lastUsedAt ?? this.lastUsedAt,
    );
  }

  /// 是否与指定的配置组合语义等价（用于去重与已置顶判定）。
  bool matchesConfig({
    required String templateId,
    required String? contentTemplateId,
    required bool allMaterials,
    required bool selectAllSlots,
    required List<String> sortedSlotKeys,
    String? reasoningEffort,
  }) {
    if (this.templateId != templateId) return false;
    if ((this.contentTemplateId ?? '') != (contentTemplateId ?? '')) return false;
    if (this.allMaterials != allMaterials) return false;
    if (this.selectAllSlots != selectAllSlots) return false;
    if (this.reasoningEffort != reasoningEffort) return false;
    if (!selectAllSlots) {
      if (selectedSlotKeys.length != sortedSlotKeys.length) return false;
      final a = List<String>.from(selectedSlotKeys)..sort();
      final b = List<String>.from(sortedSlotKeys)..sort();
      for (var i = 0; i < a.length; i++) {
        if (a[i] != b[i]) return false;
      }
    }
    return true;
  }

  bool matchesPreset(QuickGenerationPreset other) => matchesConfig(
        templateId: other.templateId,
        contentTemplateId: other.contentTemplateId,
        allMaterials: other.allMaterials,
        selectAllSlots: other.selectAllSlots,
        sortedSlotKeys: other.selectedSlotKeys,
        reasoningEffort: other.reasoningEffort,
      );

  /// 紧凑字段数标签（例如：`全6字段` 或 `3/6字段`），避免同模板不同字段看起来重复。
  String fieldCountSummary({Template? liveTemplate}) {
    final total = liveTemplate?.slots.length;
    if (selectAllSlots) {
      return (total != null && total > 0) ? '全$total字段' : '全字段';
    }
    final count = liveTemplate == null
        ? selectedSlotKeys.length
        : liveTemplate.slots.where((s) => selectedSlotKeys.contains(s.key)).length;
    if (total != null && total > 0) {
      return '$count/$total字段';
    }
    return '$count字段';
  }

  String? reasoningEffortSummary() {
    final eff = reasoningEffort;
    if (eff == null) return null;
    return LlmReasoningEffort.presetBadgeLabel(eff);
  }

  String _resolvedContentTemplateName(ContentTemplate? liveContentTemplate) {
    if (contentTemplateId == null) return '无模板';
    final name = liveContentTemplate?.name ?? contentTemplateName;
    return (name == null || name.trim().isEmpty) ? '无模板' : name;
  }

  String displayTitle({
    Template? liveTemplate,
    ContentTemplate? liveContentTemplate,
  }) {
    final alias = customTitle?.trim();
    if (alias != null && alias.isNotEmpty) return alias;
    final tName = liveTemplate?.name ?? templateName;
    final resolvedCtName = _resolvedContentTemplateName(liveContentTemplate);
    final fieldsPart = fieldCountSummary(liveTemplate: liveTemplate);
    final effortPart = reasoningEffortSummary();
    return [
      tName,
      resolvedCtName,
      fieldsPart,
      ?effortPart,
    ].join(' · ');
  }

  /// 胶囊第一行主文案：有自定义别名时用别名，否则展示文书类型名。
  String capsuleTitle({Template? liveTemplate}) {
    final alias = customTitle?.trim();
    if (alias != null && alias.isNotEmpty) return alias;
    return liveTemplate?.name ?? templateName;
  }

  /// 胶囊第二行副文案：内容模板与生成字段数量（不展示推理强度）。
  String capsuleSubtitle({
    Template? liveTemplate,
    ContentTemplate? liveContentTemplate,
  }) {
    final tName = liveTemplate?.name ?? templateName;
    final resolvedCtName = _resolvedContentTemplateName(liveContentTemplate);
    final fieldsPart = fieldCountSummary(liveTemplate: liveTemplate);
    final alias = customTitle?.trim();
    return [
      if (alias != null && alias.isNotEmpty) tName,
      resolvedCtName,
      fieldsPart,
    ].join(' · ');
  }

  /// 将预设解析为当前库里真实存在的实体；若对应文书类型已被删则返回 null。
  ({
    Template template,
    ContentTemplate? contentTemplate,
    bool allMaterials,
    Set<String> selectedSlotKeys,
    String? reasoningEffort,
  })? resolve({
    required List<Template> templates,
    required Map<String, List<ContentTemplate>> contentTemplatesByStructure,
    required bool hasPastRecords,
    List<String> supportedReasoningEfforts = const [],
    String? defaultReasoningEffort,
  }) {
    final tmpl = templates.where((t) => t.id == templateId).firstOrNull;
    if (tmpl == null) return null;

    final cts = contentTemplatesByStructure[tmpl.id] ?? const <ContentTemplate>[];
    final ct = contentTemplateId == null
        ? null
        : cts.where((c) => c.id == contentTemplateId).firstOrNull;

    final allKeys = tmpl.sortedSlots.map((s) => s.key).toSet();
    final Set<String> resolvedKeys;
    if (selectAllSlots) {
      resolvedKeys = allKeys;
    } else {
      final filtered = selectedSlotKeys.where(allKeys.contains).toSet();
      resolvedKeys = filtered.isEmpty ? allKeys : filtered;
    }

    final resolvedAllMaterials = allMaterials || !hasPastRecords;
    String? resolvedEffort;
    if (supportedReasoningEfforts.isNotEmpty) {
      if (reasoningEffort != null &&
          supportedReasoningEfforts.contains(reasoningEffort)) {
        resolvedEffort = reasoningEffort;
      } else if (defaultReasoningEffort != null &&
          supportedReasoningEfforts.contains(defaultReasoningEffort)) {
        resolvedEffort = defaultReasoningEffort;
      } else {
        resolvedEffort = supportedReasoningEfforts.first;
      }
    }
    return (
      template: tmpl,
      contentTemplate: ct,
      allMaterials: resolvedAllMaterials,
      selectedSlotKeys: resolvedKeys,
      reasoningEffort: resolvedEffort,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'templateId': templateId,
        'templateName': templateName,
        if (contentTemplateId != null) 'contentTemplateId': contentTemplateId,
        if (contentTemplateName != null) 'contentTemplateName': contentTemplateName,
        'allMaterials': allMaterials,
        'selectAllSlots': selectAllSlots,
        'selectedSlotKeys': selectedSlotKeys,
        if (reasoningEffort != null) 'reasoningEffort': reasoningEffort,
        if (customTitle != null) 'customTitle': customTitle,
        'isPinned': isPinned,
        'lastUsedAt': lastUsedAt.toIso8601String(),
      };

  factory QuickGenerationPreset.fromJson(Map<String, dynamic> json) {
    final rawKeys = json['selectedSlotKeys'];
    final keys = rawKeys is List
        ? rawKeys.map((e) => e.toString()).toList()
        : const <String>[];
    final rawDate = json['lastUsedAt']?.toString();
    return QuickGenerationPreset(
      id: json['id']?.toString() ?? _uuid.v4(),
      templateId: json['templateId']?.toString() ?? '',
      templateName: json['templateName']?.toString() ?? '',
      contentTemplateId: json['contentTemplateId']?.toString(),
      contentTemplateName: json['contentTemplateName']?.toString(),
      allMaterials: json['allMaterials'] as bool? ?? true,
      selectAllSlots: json['selectAllSlots'] as bool? ?? true,
      selectedSlotKeys: keys,
      reasoningEffort: json.containsKey('reasoningEffort')
          ? json['reasoningEffort']?.toString()
          : null,
      customTitle: json['customTitle']?.toString(),
      isPinned: json['isPinned'] as bool? ?? false,
      lastUsedAt: rawDate != null ? (DateTime.tryParse(rawDate) ?? DateTime.now()) : DateTime.now(),
    );
  }

  static String encodeList(List<QuickGenerationPreset> items) =>
      jsonEncode(items.map((e) => e.toJson()).toList());

  static List<QuickGenerationPreset> decodeList(String? raw) {
    if (raw == null || raw.trim().isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return decoded
          .whereType<Map>()
          .map((m) => QuickGenerationPreset.fromJson(Map<String, dynamic>.from(m)))
          .where((p) => p.templateId.isNotEmpty)
          .toList();
    } catch (_) {
      return const [];
    }
  }
}

/// 控制是否在会话页输入框上方默认显示「最近生成」快捷栏（默认开启）。
final chatQuickPresetsEnabledProvider =
    StateNotifierProvider<ChatQuickPresetsEnabledNotifier, bool>((ref) {
  return ChatQuickPresetsEnabledNotifier(ref.read(settingsRepositoryProvider));
});

class ChatQuickPresetsEnabledNotifier extends StateNotifier<bool> {
  final SettingsRepository _repo;
  late final Future<void> _loadFuture;

  ChatQuickPresetsEnabledNotifier(this._repo) : super(true) {
    _loadFuture = _load();
  }

  Future<void> _load() async {
    final raw = await _repo.get(kChatQuickPresetsEnabledKey);
    if (raw != null) {
      state = raw != 'false';
    }
  }

  Future<bool> ensureLoaded() async {
    await _loadFuture;
    return state;
  }

  Future<void> toggle(bool enabled) async {
    state = enabled;
    await _repo.set(kChatQuickPresetsEnabledKey, enabled ? 'true' : 'false');
  }
}

/// 持久化管理已置顶项与最近生成记录：
/// - 置顶区（`isPinned == true`）与最近区（`isPinned == false`）彼此独立；
/// - 从最近区点收藏会在置顶区新增一份副本，不移出最近区；
/// - 从置顶区删除仅移除置顶项，不影响最近区记录。
final quickGenerationPresetsProvider =
    StateNotifierProvider<QuickGenerationPresetsNotifier, List<QuickGenerationPreset>>((ref) {
  return QuickGenerationPresetsNotifier(ref.read(settingsRepositoryProvider));
});

class QuickGenerationPresetsNotifier extends StateNotifier<List<QuickGenerationPreset>> {
  static const int maxRecentCount = 5;

  final SettingsRepository _repo;
  late final Future<void> _loadFuture;

  QuickGenerationPresetsNotifier(this._repo) : super(const []) {
    _loadFuture = _load();
  }

  Future<void> _load() async {
    final raw = await _repo.get(kRecentGenerationPresetsKey);
    state = _normalizeOrder(QuickGenerationPreset.decodeList(raw));
  }

  Future<List<QuickGenerationPreset>> ensureLoaded() async {
    await _loadFuture;
    return state;
  }

  List<QuickGenerationPreset> _normalizeOrder(List<QuickGenerationPreset> list) {
    final pinned = list.where((p) => p.isPinned).toList();
    final recent = list.where((p) => !p.isPinned).toList()
      ..sort((a, b) => b.lastUsedAt.compareTo(a.lastUsedAt));
    return [
      ...pinned,
      ...recent.take(maxRecentCount),
    ];
  }

  Future<void> _save(List<QuickGenerationPreset> next) async {
    final normalized = _normalizeOrder(next);
    state = normalized;
    await _repo.set(kRecentGenerationPresetsKey, QuickGenerationPreset.encodeList(normalized));
  }

  /// 记录一次实际发起的文书生成配置到「最近生成」（仅在最近区内按配置去重并保留最近 5 条，不动置顶区）。
  Future<void> recordUsage({
    required Template template,
    required ContentTemplate? contentTemplate,
    required bool allMaterials,
    required Set<String> selectedSlotKeys,
    String? reasoningEffort,
  }) async {
    await _loadFuture;
    final templateAllKeys = template.sortedSlots.map((s) => s.key).toList();
    final selectAllSlots = templateAllKeys.isNotEmpty &&
        templateAllKeys.every((k) => selectedSlotKeys.contains(k));
    final normalizedKeys = templateAllKeys.where(selectedSlotKeys.contains).toList();
    final now = DateTime.now();

    final pinned = state.where((p) => p.isPinned).toList();
    final recent = state.where((p) => !p.isPinned).toList();

    final idx = recent.indexWhere((p) => p.matchesConfig(
          templateId: template.id,
          contentTemplateId: contentTemplate?.id,
          allMaterials: allMaterials,
          selectAllSlots: selectAllSlots,
          sortedSlotKeys: normalizedKeys,
          reasoningEffort: reasoningEffort,
        ));

    if (idx >= 0) {
      recent[idx] = recent[idx].copyWith(
        templateName: template.name,
        contentTemplateId: contentTemplate?.id,
        clearContentTemplate: contentTemplate == null,
        contentTemplateName: contentTemplate?.name,
        reasoningEffort: reasoningEffort,
        clearReasoningEffort: reasoningEffort == null,
        lastUsedAt: now,
      );
      await _save([...pinned, ...recent]);
      return;
    }

    final created = QuickGenerationPreset.create(
      template: template,
      contentTemplate: contentTemplate,
      allMaterials: allMaterials,
      selectAllSlots: selectAllSlots,
      selectedSlotKeys: normalizedKeys,
      reasoningEffort: reasoningEffort,
      lastUsedAt: now,
    );
    await _save([...pinned, created, ...recent]);
  }

  /// 将「最近生成」中的某一条复制一份加入置顶区（保留原最近记录不删除）。
  /// 若置顶区已存在等价配置则返回 false。
  Future<bool> pinFromRecent(String recentId) async {
    await _loadFuture;
    final source = state.where((p) => p.id == recentId && !p.isPinned).firstOrNull;
    if (source == null) return false;

    final pinned = state.where((p) => p.isPinned).toList();
    if (pinned.any((p) => p.matchesPreset(source))) {
      return false;
    }

    final copy = QuickGenerationPreset(
      id: _uuid.v4(),
      templateId: source.templateId,
      templateName: source.templateName,
      contentTemplateId: source.contentTemplateId,
      contentTemplateName: source.contentTemplateName,
      allMaterials: source.allMaterials,
      selectAllSlots: source.selectAllSlots,
      selectedSlotKeys: List<String>.from(source.selectedSlotKeys),
      reasoningEffort: source.reasoningEffort,
      customTitle: source.customTitle,
      isPinned: true,
      lastUsedAt: DateTime.now(),
    );
    await _save([...state, copy]);
    return true;
  }

  /// 在设置页手动添加一个置顶项（若置顶区已存在同配置则更新名称）。
  Future<void> addPinnedPreset({
    required Template template,
    required ContentTemplate? contentTemplate,
    required bool allMaterials,
    String? reasoningEffort,
    String? customTitle,
  }) async {
    await _loadFuture;
    final allKeys = template.sortedSlots.map((s) => s.key).toList();
    final trimmedAlias = customTitle?.trim();
    final alias = (trimmedAlias == null || trimmedAlias.isEmpty) ? null : trimmedAlias;

    final pinned = state.where((p) => p.isPinned).toList();
    final recent = state.where((p) => !p.isPinned).toList();

    final idx = pinned.indexWhere((p) => p.matchesConfig(
          templateId: template.id,
          contentTemplateId: contentTemplate?.id,
          allMaterials: allMaterials,
          selectAllSlots: true,
          sortedSlotKeys: allKeys,
          reasoningEffort: reasoningEffort,
        ));

    if (idx >= 0) {
      pinned[idx] = pinned[idx].copyWith(
        customTitle: alias,
        clearCustomTitle: alias == null,
        lastUsedAt: DateTime.now(),
      );
      await _save([...pinned, ...recent]);
      return;
    }

    final created = QuickGenerationPreset.create(
      template: template,
      contentTemplate: contentTemplate,
      allMaterials: allMaterials,
      selectAllSlots: true,
      selectedSlotKeys: allKeys,
      reasoningEffort: reasoningEffort,
      customTitle: alias,
      isPinned: true,
    );
    await _save([...pinned, created, ...recent]);
  }

  Future<void> renamePreset(String id, String? customTitle) async {
    await _loadFuture;
    final trimmed = customTitle?.trim();
    final next = [
      for (final p in state)
        if (p.id == id)
          p.copyWith(
            customTitle: trimmed,
            clearCustomTitle: trimmed == null || trimmed.isEmpty,
          )
        else
          p,
    ];
    await _save(next);
  }

  Future<void> movePinned(int index, int delta) async {
    await _loadFuture;
    final pinned = state.where((p) => p.isPinned).toList();
    final recent = state.where((p) => !p.isPinned).toList();
    final target = index + delta;
    if (index < 0 || index >= pinned.length || target < 0 || target >= pinned.length) {
      return;
    }
    final item = pinned.removeAt(index);
    pinned.insert(target, item);
    await _save([...pinned, ...recent]);
  }

  Future<void> deletePreset(String id) async {
    await _loadFuture;
    await _save(state.where((p) => p.id != id).toList());
  }

  Future<void> clearRecent() async {
    await _loadFuture;
    await _save(state.where((p) => p.isPinned).toList());
  }
}
