import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../repositories/settings_repository.dart';
import '../../../providers/providers.dart';
import 'ble_service.dart';
import 'timing_params.dart';

/// 描述当前生效的输入速度状态
class ActiveTimingState {
  final Map<String, double> values;
  final TimingPreset? matchedPreset;
  final double estimatedCharsPerSec;
  final bool isSyncing;
  final KeyboardInputMode inputMode;

  const ActiveTimingState({
    required this.values,
    this.matchedPreset,
    required this.estimatedCharsPerSec,
    this.isSyncing = false,
    this.inputMode = KeyboardInputMode.winGbk,
  });

  ActiveTimingState copyWith({
    Map<String, double>? values,
    TimingPreset? matchedPreset,
    double? estimatedCharsPerSec,
    bool? isSyncing,
    KeyboardInputMode? inputMode,
    bool clearMatchedPreset = false,
  }) {
    return ActiveTimingState(
      values: values ?? this.values,
      matchedPreset: clearMatchedPreset ? null : (matchedPreset ?? this.matchedPreset),
      estimatedCharsPerSec: estimatedCharsPerSec ?? this.estimatedCharsPerSec,
      isSyncing: isSyncing ?? this.isSyncing,
      inputMode: inputMode ?? this.inputMode,
    );
  }

  /// 计算单个字符耗时与每秒字符速率（按当前输入编码模式）
  static double calcCharsPerSec(
    Map<String, double> vals, {
    KeyboardInputMode inputMode = KeyboardInputMode.winGbk,
  }) =>
      calcEstimatedCharsPerSec(vals, inputMode: inputMode);

  /// 格式化标签，如 “常规均衡 · 37字/秒” 或 “实时参数 · 42字/秒”
  String get displaySummary {
    final speed = estimatedCharsPerSec.toStringAsFixed(0);
    if (matchedPreset != null) {
      return '${matchedPreset!.name} · $speed字/秒';
    }
    return '实时参数 · $speed字/秒';
  }

  /// 紧凑版标签，适合两行胶囊第二行展示，如 “常规均衡 · 37字/s”
  String get compactSummary {
    final speed = estimatedCharsPerSec.toStringAsFixed(0);
    final name = matchedPreset?.name.split(' ').first ?? '实时';
    return '$name · $speed字/s';
  }
}

/// 输入速度唯一源控制器：
/// 1. 负责管理 App 与固件之间当前生效的时序参数与预设；
/// 2. 监听连接成功、打字完成、急停等时机自动向硬件下发 {CFG?} 回读最新参数；
/// 3. 当用户在悬浮窗、蓝牙胶囊或设置页切速度时，一次调用同步写入 App 与设备 Flash。
class ActiveTimingController extends StateNotifier<ActiveTimingState> {
  final SettingsRepository _settingsRepo;
  final BleService _bleService;
  final Ref _ref;
  StreamSubscription<String>? _bleEventsSub;
  Future<bool>? _inFlightRefresh;
  int _mutationEpoch = 0;
  bool _disposed = false;

  ActiveTimingController(this._settingsRepo, this._bleService, this._ref)
      : super(ActiveTimingState(
          values: defaultTimingValues(),
          matchedPreset: kBuiltInTimingPresets.first,
          estimatedCharsPerSec: ActiveTimingState.calcCharsPerSec(defaultTimingValues()),
        )) {
    _listenBleEvents();
    _init();
  }

  Future<void> _init() async {
    await _loadFromLocal();
    if (!_disposed && _bleService.isConnected) {
      await refreshFromDevice(silent: true, createPresetIfUnmatched: true);
    }
  }

  Future<void> _loadFromLocal() async {
    final raw = await _settingsRepo.get('timing_app_defaults');
    final modeRaw = await _settingsRepo.get('keyboard_input_mode');
    Map<String, double> vals = defaultTimingValues();
    if (raw != null) {
      final decoded = decodeTimingJson(raw);
      if (decoded != null) {
        vals = clampTimingValues(decoded);
      }
    }
    final mode = KeyboardInputMode.fromCode(int.tryParse(modeRaw ?? ''));
    await _ref.read(timingPresetsProvider.notifier).ensureLoaded();
    if (_disposed) return;
    state = state.copyWith(inputMode: mode);
    _updateInternalState(vals);
  }

  void _listenBleEvents() {
    _bleEventsSub?.cancel();
    _bleEventsSub = _bleService.events.listen((event) {
      if (event == 'connected') {
        _scheduleDeviceRefresh(
          delay: const Duration(milliseconds: 150),
          createPresetIfUnmatched: true,
          useInitialProbeCache: true,
        );
      } else if (event == 'auth_unlocked') {
        _scheduleDeviceRefresh(
          delay: const Duration(milliseconds: 150),
          createPresetIfUnmatched: true,
          useInitialProbeCache: false,
        );
      } else if (event == 'typing_finished' || event == 'emergency_stopped') {
        _scheduleDeviceRefresh(
          delay: const Duration(milliseconds: 200),
          createPresetIfUnmatched: false,
          useInitialProbeCache: false,
        );
      }
    });
  }

  void _scheduleDeviceRefresh({
    required Duration delay,
    required bool createPresetIfUnmatched,
    required bool useInitialProbeCache,
  }) {
    Future.delayed(delay, () async {
      if (_disposed || !_bleService.isConnected) return;
      await refreshFromDevice(
        silent: true,
        createPresetIfUnmatched: createPresetIfUnmatched,
        useInitialProbeCache: useInitialProbeCache,
      );
    });
  }

  /// 与固件通信读取当前参数并校准唯一源；
  /// [createPresetIfUnmatched] 为 true 时，若设备当前参数未命中本机任何预设，会自动新建一个本地预设并选中。
  Future<bool> refreshFromDevice({
    bool silent = false,
    bool createPresetIfUnmatched = true,
    bool useInitialProbeCache = false,
  }) {
    final existing = _inFlightRefresh;
    if (existing != null) return existing;

    final future = _refreshFromDeviceImpl(
      silent: silent,
      createPresetIfUnmatched: createPresetIfUnmatched,
      useInitialProbeCache: useInitialProbeCache,
    );
    _inFlightRefresh = future;
    future.whenComplete(() {
      if (identical(_inFlightRefresh, future)) {
        _inFlightRefresh = null;
      }
    });
    return future;
  }

  Future<bool> _refreshFromDeviceImpl({
    required bool silent,
    required bool createPresetIfUnmatched,
    required bool useInitialProbeCache,
  }) async {
    if (_disposed || !_bleService.isConnected) return false;
    final startEpoch = _mutationEpoch;
    if (!silent) state = state.copyWith(isSyncing: true);
    try {
      final fetched = await _bleService.fetchTiming(
        useInitialProbeCache: useInitialProbeCache,
      );
      if (_disposed || !_bleService.isConnected || _mutationEpoch != startEpoch) {
        return false;
      }
      if (fetched == null || fetched.isEmpty) return false;

      final clamped = clampTimingValues(fetched);
      await _ref.read(timingPresetsProvider.notifier).ensureLoaded();
      if (_disposed || _mutationEpoch != startEpoch) return false;

      final allPresets = _ref.read(timingPresetsProvider);
      TimingPreset? matched =
          allPresets.where((p) => timingValuesEqual(p.values, clamped)).firstOrNull;

      if (matched == null && createPresetIfUnmatched) {
        final presetName = _nextDevicePresetName(allPresets);
        final created = TimingPreset(name: presetName, values: clamped);
        await _ref.read(timingPresetsProvider.notifier).savePreset(created);
        if (_disposed || _mutationEpoch != startEpoch) return false;
        matched = created;
      }

      final fetchedMode = _bleService.lastFetchedInputMode;
      _setInternalState(
        clamped,
        matchedPreset: matched,
        inputMode: fetchedMode ?? state.inputMode,
      );
      await _settingsRepo.set('timing_app_defaults', encodeTimingJson(clamped));
      if (fetchedMode != null) {
        await _settingsRepo.set('keyboard_input_mode', fetchedMode.code.toString());
      }
      return true;
    } finally {
      if (!silent && !_disposed) {
        state = state.copyWith(isSyncing: false);
      }
    }
  }

  static String _nextDevicePresetName(List<TimingPreset> existing) {
    const base = '设备参数';
    final names = existing.map((p) => p.name).toSet();
    if (!names.contains(base)) return base;
    var index = 2;
    while (names.contains('$base $index')) {
      index++;
    }
    return '$base $index';
  }

  /// 一键应用并持久化预设（写入 App 存储 + 写入硬件 Flash + 校验）
  Future<bool> applyPreset(TimingPreset preset) async {
    return applyValues(preset.values, targetPreset: preset);
  }

  /// 应用一组完整参数
  Future<bool> applyValues(
    Map<String, double> rawValues, {
    TimingPreset? targetPreset,
  }) async {
    _mutationEpoch++;
    final clamped = clampTimingValues(rawValues);
    _updateInternalState(clamped, explicitPreset: targetPreset);
    await _settingsRepo.set('timing_app_defaults', encodeTimingJson(clamped));

    if (_bleService.isConnected) {
      state = state.copyWith(isSyncing: true);
      try {
        final cfgCmd = buildTimingCfg(clamped);
        if (cfgCmd.isNotEmpty) {
          await _bleService.sendCommand(cfgCmd);
        }
        await _bleService.sendCommand('{CFGSAVE}');
      } finally {
        if (!_disposed) state = state.copyWith(isSyncing: false);
      }
    }
    return true;
  }

  /// 独立切换硬件输入编码模式（与速度预设解耦，切速度不会覆盖此设置）。
  Future<bool> setInputMode(KeyboardInputMode mode) async {
    _mutationEpoch++;
    state = state.copyWith(
      inputMode: mode,
      estimatedCharsPerSec: ActiveTimingState.calcCharsPerSec(
        state.values,
        inputMode: mode,
      ),
    );
    await _settingsRepo.set('keyboard_input_mode', mode.code.toString());

    if (_bleService.isConnected && !_bleService.isAuthLocked) {
      state = state.copyWith(isSyncing: true);
      try {
        await _bleService.sendCommand(buildInputModeCfg(mode));
        await _bleService.sendCommand('{CFGSAVE}');
      } finally {
        if (!_disposed) state = state.copyWith(isSyncing: false);
      }
    }
    return true;
  }

  void _updateInternalState(
    Map<String, double> values, {
    TimingPreset? explicitPreset,
  }) {
    TimingPreset? matched = explicitPreset;
    if (matched == null) {
      // 遍历所有可用预设，匹配参数完全一致的一项
      final allPresets = _ref.read(timingPresetsProvider);
      matched = allPresets.where((p) => timingValuesEqual(p.values, values)).firstOrNull;
    }
    _setInternalState(values, matchedPreset: matched);
  }

  void _setInternalState(
    Map<String, double> values, {
    required TimingPreset? matchedPreset,
    KeyboardInputMode? inputMode,
  }) {
    final effectiveMode = inputMode ?? state.inputMode;
    final charsPerSec = ActiveTimingState.calcCharsPerSec(
      values,
      inputMode: effectiveMode,
    );
    state = ActiveTimingState(
      values: values,
      matchedPreset: matchedPreset,
      estimatedCharsPerSec: charsPerSec,
      isSyncing: state.isSyncing,
      inputMode: effectiveMode,
    );
  }

  @override
  void dispose() {
    _disposed = true;
    _bleEventsSub?.cancel();
    super.dispose();
  }
}
