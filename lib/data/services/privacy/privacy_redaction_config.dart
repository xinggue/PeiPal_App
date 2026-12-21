import 'dart:convert';

/// Outbound text privacy redaction strength.
enum PrivacyRedactionLevel {
  /// Disabled: outbound text is sent as-is.
  off,

  /// Standard (default): redacts names (known + form anchors + local NER),
  /// ID cards, phone numbers, emails, bank cards, record/case IDs, and
  /// detailed addresses. Preserves domain facts (dates, ages, genders,
  /// technical/clinical terms).
  standard,

  /// Strict: standard rules plus organization/institution names (e.g.
  /// companies, hospitals — while preserving generic department names) and
  /// shorter location entities.
  strict;

  String get id => name;

  String get label => switch (this) {
        PrivacyRedactionLevel.off => '关闭',
        PrivacyRedactionLevel.standard => '标准',
        PrivacyRedactionLevel.strict => '严格',
      };

  String get shortDescription => switch (this) {
        PrivacyRedactionLevel.off => '不对发送内容做脱敏处理',
        PrivacyRedactionLevel.standard => '脱敏姓名、证件号、电话、邮箱、编号与详细地址',
        PrivacyRedactionLevel.strict => '在标准基础上，额外脱敏机构/医院/单位与地名',
      };

  static PrivacyRedactionLevel fromId(String? value) {
    return PrivacyRedactionLevel.values.firstWhere(
      (e) => e.id == value,
      orElse: () => PrivacyRedactionLevel.standard,
    );
  }
}

class PrivacyRedactionConfig {
  static const String settingsKey = 'privacy_redaction_config_v1';

  final PrivacyRedactionLevel level;
  final bool useLocalNer;
  final bool restoreOutput;
  final bool preserveDomainTerms;
  final List<String> customTerms;
  final List<String> whitelistTerms;

  const PrivacyRedactionConfig({
    this.level = PrivacyRedactionLevel.standard,
    this.useLocalNer = true,
    this.restoreOutput = true,
    this.preserveDomainTerms = true,
    this.customTerms = const [],
    this.whitelistTerms = const [],
  });

  static const PrivacyRedactionConfig defaults = PrivacyRedactionConfig();
  static const PrivacyRedactionConfig disabled =
      PrivacyRedactionConfig(level: PrivacyRedactionLevel.off);

  bool get isEnabled => level != PrivacyRedactionLevel.off;

  PrivacyRedactionConfig copyWith({
    PrivacyRedactionLevel? level,
    bool? useLocalNer,
    bool? restoreOutput,
    bool? preserveDomainTerms,
    List<String>? customTerms,
    List<String>? whitelistTerms,
  }) {
    return PrivacyRedactionConfig(
      level: level ?? this.level,
      useLocalNer: useLocalNer ?? this.useLocalNer,
      restoreOutput: restoreOutput ?? this.restoreOutput,
      preserveDomainTerms: preserveDomainTerms ?? this.preserveDomainTerms,
      customTerms: customTerms ?? this.customTerms,
      whitelistTerms: whitelistTerms ?? this.whitelistTerms,
    );
  }

  Map<String, dynamic> toJson() => {
        'level': level.id,
        'useLocalNer': useLocalNer,
        'restoreOutput': restoreOutput,
        'preserveDomainTerms': preserveDomainTerms,
        'customTerms': customTerms,
        'whitelistTerms': whitelistTerms,
      };

  String toJsonString() => jsonEncode(toJson());

  factory PrivacyRedactionConfig.fromJson(Map<String, dynamic> json) {
    List<String> parseList(dynamic raw) {
      if (raw is! List) return const <String>[];
      return raw
          .map((e) => e.toString().trim())
          .where((e) => e.isNotEmpty)
          .toList();
    }

    return PrivacyRedactionConfig(
      level: PrivacyRedactionLevel.fromId(json['level'] as String?),
      useLocalNer: json['useLocalNer'] as bool? ?? true,
      restoreOutput: json['restoreOutput'] as bool? ?? true,
      preserveDomainTerms: (json['preserveDomainTerms'] as bool?) ??
          (json['preserveMedicalTerms'] as bool?) ??
          true,
      customTerms: parseList(json['customTerms']),
      whitelistTerms: parseList(json['whitelistTerms']),
    );
  }

  static PrivacyRedactionConfig fromJsonString(String? raw) {
    if (raw == null || raw.trim().isEmpty) return defaults;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return PrivacyRedactionConfig.fromJson(decoded);
      }
    } catch (_) {}
    return defaults;
  }
}
