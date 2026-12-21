import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/repositories/settings_repository.dart';
import '../data/services/privacy/local_ner_engine.dart';
import '../data/services/privacy/privacy_redaction_config.dart';
import 'providers.dart';

final privacyRedactionConfigProvider =
    StateNotifierProvider<PrivacyRedactionConfigNotifier, PrivacyRedactionConfig>(
  (ref) => PrivacyRedactionConfigNotifier(ref.read(settingsRepositoryProvider)),
);

final privacyNerStatusProvider = FutureProvider<PrivacyNerStatus>((ref) async {
  return OnnxPrivacyNerEngine.instance.getStatus();
});

class PrivacyRedactionConfigNotifier
    extends StateNotifier<PrivacyRedactionConfig> {
  final SettingsRepository _repo;
  PrivacyRedactionLevel _lastEnabledLevel = PrivacyRedactionLevel.standard;

  /// Resolves once persisted settings have been loaded from SQLite.
  late final Future<void> ready;

  PrivacyRedactionConfigNotifier(this._repo)
      : super(PrivacyRedactionConfig.defaults) {
    ready = _load();
  }

  Future<void> _load() async {
    try {
      final raw = await _repo.get(PrivacyRedactionConfig.settingsKey);
      if (raw == null) return;
      final loaded = PrivacyRedactionConfig.fromJsonString(raw);
      if (loaded.isEnabled) {
        _lastEnabledLevel = loaded.level;
      }
      state = loaded;
    } catch (_) {
      // Keep defaults on parse/storage error.
    }
  }

  Future<void> save(PrivacyRedactionConfig config) async {
    if (config.isEnabled) {
      _lastEnabledLevel = config.level;
    }
    state = config;
    await _repo.set(PrivacyRedactionConfig.settingsKey, config.toJsonString());
  }

  Future<void> toggle(bool enabled) {
    return setLevel(
      enabled ? _lastEnabledLevel : PrivacyRedactionLevel.off,
    );
  }

  Future<void> setLevel(PrivacyRedactionLevel level) =>
      save(state.copyWith(level: level));

  Future<void> setUseLocalNer(bool enabled) =>
      save(state.copyWith(useLocalNer: enabled));

  Future<void> setRestoreOutput(bool enabled) =>
      save(state.copyWith(restoreOutput: enabled));

  Future<void> setPreserveDomainTerms(bool enabled) =>
      save(state.copyWith(preserveDomainTerms: enabled));

  Future<void> setCustomTerms(List<String> terms) =>
      save(state.copyWith(customTerms: _cleanTerms(terms)));

  Future<void> setWhitelistTerms(List<String> terms) =>
      save(state.copyWith(whitelistTerms: _cleanTerms(terms)));

  static List<String> _cleanTerms(List<String> terms) {
    final cleaned = <String>[];
    final seen = <String>{};
    for (final t in terms) {
      final s = t.trim();
      if (s.isNotEmpty && seen.add(s)) {
        cleaned.add(s);
      }
    }
    return cleaned;
  }

  Future<void> reset() async {
    _lastEnabledLevel = PrivacyRedactionLevel.standard;
    state = PrivacyRedactionConfig.defaults;
    await _repo.delete(PrivacyRedactionConfig.settingsKey);
  }
}
