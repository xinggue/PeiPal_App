import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/repositories/settings_repository.dart';
import '../data/services/task/app_lifecycle_gate.dart';
import 'providers.dart';

const kBgKeepAliveEnabledKey = 'bg_keep_alive_enabled';
const kBgCompletionNotificationEnabledKey =
    'bg_completion_notification_enabled';
const kBgAutoResumeOnForegroundKey = 'bg_auto_resume_on_foreground';

class BackgroundTaskSettings {
  final bool keepAliveEnabled;
  final bool completionNotificationEnabled;
  final bool autoResumeOnForeground;

  const BackgroundTaskSettings({
    this.keepAliveEnabled = true,
    this.completionNotificationEnabled = true,
    this.autoResumeOnForeground = true,
  });

  BackgroundTaskSettings copyWith({
    bool? keepAliveEnabled,
    bool? completionNotificationEnabled,
    bool? autoResumeOnForeground,
  }) {
    return BackgroundTaskSettings(
      keepAliveEnabled: keepAliveEnabled ?? this.keepAliveEnabled,
      completionNotificationEnabled:
          completionNotificationEnabled ?? this.completionNotificationEnabled,
      autoResumeOnForeground:
          autoResumeOnForeground ?? this.autoResumeOnForeground,
    );
  }
}

class BackgroundTaskSettingsNotifier
    extends StateNotifier<BackgroundTaskSettings> {
  final SettingsRepository _repo;

  BackgroundTaskSettingsNotifier(this._repo)
      : super(const BackgroundTaskSettings()) {
    _syncRuntime(state);
    _load();
  }

  Future<void> _load() async {
    try {
      final keepAliveRaw = await _repo.get(kBgKeepAliveEnabledKey);
      final notifyRaw = await _repo.get(kBgCompletionNotificationEnabledKey);
      final autoResumeRaw = await _repo.get(kBgAutoResumeOnForegroundKey);
      if (!mounted) return;
      final loaded = BackgroundTaskSettings(
        keepAliveEnabled: keepAliveRaw == null ? true : keepAliveRaw == 'true',
        completionNotificationEnabled:
            notifyRaw == null ? true : notifyRaw == 'true',
        autoResumeOnForeground:
            autoResumeRaw == null ? true : autoResumeRaw == 'true',
      );
      state = loaded;
      _syncRuntime(loaded);
    } catch (_) {
      // 保留默认值
    }
  }

  void _syncRuntime(BackgroundTaskSettings settings) {
    AppLifecycleGate.instance
        .setAutoResumeEnabled(settings.autoResumeOnForeground);
  }

  Future<void> setKeepAliveEnabled(bool enabled) async {
    state = state.copyWith(keepAliveEnabled: enabled);
    _syncRuntime(state);
    await _repo.set(kBgKeepAliveEnabledKey, enabled ? 'true' : 'false');
  }

  Future<void> setCompletionNotificationEnabled(bool enabled) async {
    state = state.copyWith(completionNotificationEnabled: enabled);
    _syncRuntime(state);
    await _repo.set(
      kBgCompletionNotificationEnabledKey,
      enabled ? 'true' : 'false',
    );
  }

  Future<void> setAutoResumeOnForeground(bool enabled) async {
    state = state.copyWith(autoResumeOnForeground: enabled);
    _syncRuntime(state);
    await _repo.set(
      kBgAutoResumeOnForegroundKey,
      enabled ? 'true' : 'false',
    );
  }
}

final backgroundTaskSettingsProvider = StateNotifierProvider<
    BackgroundTaskSettingsNotifier, BackgroundTaskSettings>((ref) {
  return BackgroundTaskSettingsNotifier(ref.read(settingsRepositoryProvider));
});
