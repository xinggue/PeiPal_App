import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import '../logging/app_log_service.dart';
import 'ble_auth_protocol.dart';
import 'ble_auth_store.dart';
import 'timing_params.dart';

class BleDeviceConfig {
  final String deviceNamePattern;
  final String serviceUuid;
  final String txCharacteristicUuid;
  final String rxCharacteristicUuid;
  final int mtu;

  const BleDeviceConfig({
    this.deviceNamePattern = '键盘',
    this.serviceUuid = '6E400001-B5A3-F393-E0A9-E50E24DCCA9E',
    this.txCharacteristicUuid = '6E400002-B5A3-F393-E0A9-E50E24DCCA9E',
    this.rxCharacteristicUuid = '6E400003-B5A3-F393-E0A9-E50E24DCCA9E',
    this.mtu = 512,
  });

  BleDeviceConfig copyWith({
    String? deviceNamePattern,
    String? serviceUuid,
    String? txCharacteristicUuid,
    String? rxCharacteristicUuid,
    int? mtu,
  }) =>
      BleDeviceConfig(
        deviceNamePattern: deviceNamePattern ?? this.deviceNamePattern,
        serviceUuid: serviceUuid ?? this.serviceUuid,
        txCharacteristicUuid:
            txCharacteristicUuid ?? this.txCharacteristicUuid,
        rxCharacteristicUuid:
            rxCharacteristicUuid ?? this.rxCharacteristicUuid,
        mtu: mtu ?? this.mtu,
      );
}

enum BleConnectionStatus { disconnected, scanning, connecting, connected, sending }

class BleDeviceInfo {
  final String remoteId;
  final String name;
  final int rssi;

  const BleDeviceInfo({
    required this.remoteId,
    required this.name,
    required this.rssi,
  });

  factory BleDeviceInfo.fromScan(ScanResult r) {
    var name = r.advertisementData.advName.trim();
    if (name.isEmpty) name = r.device.platformName.trim();
    return BleDeviceInfo(
      remoteId: r.device.remoteId.str,
      name: name,
      rssi: r.rssi,
    );
  }

  bool matches(String pattern) => name.contains(pattern);
}

/// 内部链路抽象，便于连接状态机与断连回归测试脱离平台通道运行。
@visibleForTesting
abstract interface class BleLink {
  String get remoteId;
  bool get isConnected;
  Stream<BluetoothConnectionState> get connectionState;
  Future<int> mtuCap();
  Future<void> write(List<int> bytes);
  Future<int> readRssi({Duration timeout});
  Future<void> disconnect();
  Future<void> dispose();
}

@visibleForTesting
abstract interface class BleTransport {
  Stream<BluetoothAdapterState> get adapterState;
  bool get isAdapterOn;
  Future<bool> ensureAdapterOn();
  Future<List<BleDeviceInfo>> scan({
    required Duration timeout,
    required String deviceNamePattern,
    void Function(List<BleDeviceInfo> currentList)? onDiscovered,
  });
  Future<void> stopScan();
  Future<BleLink?> connect(
    BleDeviceInfo info,
    BleDeviceConfig config, {
    required void Function(List<int> bytes) onValue,
  });
}

class _FbpLink implements BleLink {
  final BluetoothDevice _device;
  final BluetoothCharacteristic _tx;
  final StreamSubscription<List<int>>? _rxSub;

  _FbpLink(this._device, this._tx, this._rxSub);

  @override
  String get remoteId => _device.remoteId.str;

  @override
  bool get isConnected => _device.isConnected;

  @override
  Stream<BluetoothConnectionState> get connectionState => _device.connectionState;

  @override
  Future<int> mtuCap() async {
    try {
      final mtuNow =
          await _device.mtu.first.timeout(const Duration(milliseconds: 400));
      return (mtuNow - 3).clamp(20, 509);
    } catch (_) {
      return 20;
    }
  }

  @override
  Future<void> write(List<int> bytes) =>
      _tx.write(bytes, withoutResponse: false);

  @override
  Future<int> readRssi({Duration timeout = const Duration(seconds: 4)}) =>
      _device.readRssi(timeout: timeout.inSeconds.clamp(1, 30));

  @override
  Future<void> disconnect() => _device.disconnect();

  @override
  Future<void> dispose() async {
    await _rxSub?.cancel();
  }
}

class _FbpTransport implements BleTransport {
  @override
  Stream<BluetoothAdapterState> get adapterState => FlutterBluePlus.adapterState;

  @override
  bool get isAdapterOn =>
      FlutterBluePlus.adapterStateNow == BluetoothAdapterState.on;

  @override
  Future<bool> ensureAdapterOn() async {
    try {
      await FlutterBluePlus.adapterState
          .where((s) => s == BluetoothAdapterState.on)
          .first
          .timeout(const Duration(seconds: 3));
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> stopScan() => FlutterBluePlus.stopScan();

  @override
  Future<List<BleDeviceInfo>> scan({
    required Duration timeout,
    required String deviceNamePattern,
    void Function(List<BleDeviceInfo> currentList)? onDiscovered,
  }) async {
    await FlutterBluePlus.stopScan();

    final found = <String, ScanResult>{};
    final sub = FlutterBluePlus.scanResults.listen((results) {
      for (final r in results) {
        found[r.device.remoteId.str] = r; // 同名去重，保留后到的
      }
      if (onDiscovered != null) {
        onDiscovered(
          BleService.sortScannedDevices(found.values, deviceNamePattern),
        );
      }
    });

    try {
      await FlutterBluePlus.startScan(
        timeout: timeout,
        androidUsesFineLocation: true,
      );
      await FlutterBluePlus.isScanning
          .where((v) => v == false)
          .first
          .timeout(timeout + const Duration(seconds: 2));
    } catch (_) {
      // 扫描被中断/失败：用已收集到的结果
    } finally {
      await sub.cancel();
    }

    return BleService.sortScannedDevices(found.values, deviceNamePattern);
  }

  @override
  Future<BleLink?> connect(
    BleDeviceInfo info,
    BleDeviceConfig config, {
    required void Function(List<int> bytes) onValue,
  }) async {
    final device = BluetoothDevice.fromId(info.remoteId);
    StreamSubscription<List<int>>? rxSub;
    try {
      await device.connect(timeout: const Duration(seconds: 15));
      await device.discoverServices();

      BluetoothCharacteristic? tx;
      BluetoothCharacteristic? rx;
      for (final service in device.servicesList) {
        if (service.uuid.toString().toUpperCase() !=
            config.serviceUuid.toUpperCase()) {
          continue;
        }
        for (final char in service.characteristics) {
          final uuid = char.uuid.toString().toUpperCase();
          if (uuid == config.txCharacteristicUuid.toUpperCase()) {
            tx = char;
          } else if (uuid == config.rxCharacteristicUuid.toUpperCase()) {
            rx = char;
          }
        }
      }

      if (tx == null) {
        AppLogService.instance.warn('BLE', '未找到串口写入特征值，断开连接');
        await device.disconnect();
        return null;
      }

      // 订阅固件的回执/状态（{DONE} 完成回执依赖它）
      if (rx != null) {
        try {
          await rx.setNotifyValue(true);
          rxSub = rx.onValueReceived.listen(onValue);
        } catch (_) {
          rxSub = null;
        }
      }

      // 尽量协商更快的 MTU（失败不影响连接）
      try {
        await device.requestMtu(config.mtu);
      } catch (_) {}

      return _FbpLink(device, tx, rxSub);
    } catch (e) {
      AppLogService.instance.warn('BLE', '连接设备失败: $e');
      await rxSub?.cancel();
      try {
        await device.disconnect();
      } catch (_) {}
      return null;
    }
  }
}

/// 有状态的 BLE 连接中心：扫描 / 连接指定设备 / 记住上次设备 / 断线感知 / 发送。
/// 用 ChangeNotifierProvider 暴露，UI watch 即可响应状态变化。
class BleService extends ChangeNotifier {
  final BleTransport _transport;
  final Duration _rssiPollInterval;
  BleAuthKeyStore _authStore;

  BleService([
    BleTransport? transport,
    Duration rssiPollInterval = const Duration(seconds: 8),
    BleAuthKeyStore? authStore,
  ])  : _transport = transport ?? _FbpTransport(),
        _rssiPollInterval = rssiPollInterval,
        _authStore = authStore ?? MemoryBleAuthStore();

  BleDeviceConfig _config = const BleDeviceConfig();
  BleConnectionStatus _status = BleConnectionStatus.disconnected;

  BleLink? _link;
  StreamSubscription<BluetoothConnectionState>? _watchSub;
  StreamSubscription<BluetoothAdapterState>? _adapterSub;

  // 设备→手机 的回执/状态行（按换行切分，trim 后抛出）
  final StreamController<String> _incoming = StreamController.broadcast();
  String _rxBuffer = '';

  String? _connectedName;
  String? _connectedRemoteId;
  int _connectedRssi = 0;
  Timer? _rssiTimer;
  int _rssiFailCount = 0;

  // 固件状态变化钩子（连接成功、断连、队列打字结束、急停完成、鉴权状态变化）
  final StreamController<String> _eventController = StreamController.broadcast();
  Stream<String> get events => _eventController.stream;

  // 上次成功连接的设备（用于“一键连上次”）与历史曾连接设备（按 MAC/remoteId 扫描置顶）
  String? _lastRemoteId;
  String? _lastName;
  final List<String> _knownRemoteIds = [];

  // 设备安全锁状态与物理验证进度
  BleAuthStatus? _authStatus;
  BleAuthVerifyProgress? _verifyProgress;
  final StreamController<BleAuthVerifyProgress?> _verifyProgressController =
      StreamController.broadcast();
  KeyboardInputMode? _lastFetchedInputMode;
  bool? _supportsAuthProtocol;
  Future<void>? _capabilityProbeFuture;
  bool _isProbingCapability = false;
  Map<String, double>? _cachedInitialTiming;
  bool _initialTimingConsumed = false;

  bool _disconnecting = false;
  int _connectEpoch = 0;

  // 先进先出发送队列：支持随时追加发送，写入仍串行、完成回执按唯一 ID 区分
  int _doneSeq = DateTime.now().millisecondsSinceEpoch % 100000;
  final List<_QueuedSend> _queue = [];
  _QueuedSend? _currentSending;
  void Function(bool)? _activeWaiterFinish;
  int _pushGen = 0;
  bool _workerRunning = false;

  BleDeviceConfig get config => _config;
  BleConnectionStatus get status => _status;
  bool get isConnected =>
      (_status == BleConnectionStatus.connected ||
          _status == BleConnectionStatus.sending) &&
      _link != null &&
      _link!.isConnected;
  bool get hasPendingSends => _queue.isNotEmpty;
  String? get connectedName => _connectedName;
  String? get connectedRemoteId => _connectedRemoteId;
  int get connectedRssi => _connectedRssi;
  String? get lastRemoteId => _lastRemoteId;
  String? get lastName => _lastName;
  List<String> get knownRemoteIds => List.unmodifiable(_knownRemoteIds);
  BleAuthStatus? get authStatus => _authStatus;
  bool get isAuthSupported => _authStatus?.supported ?? false;
  bool get isAuthLocked => isConnected && (_authStatus?.isLocked ?? false);
  BleAuthVerifyProgress? get verifyProgress => _verifyProgress;
  Stream<BleAuthVerifyProgress?> get verifyProgressStream =>
      _verifyProgressController.stream;
  KeyboardInputMode? get lastFetchedInputMode => _lastFetchedInputMode;
  Stream<String> get incoming => _incoming.stream;

  void setAuthStore(BleAuthKeyStore store) {
    _authStore = store;
  }

  void updateConfig(BleDeviceConfig config) {
    _config = config;
    notifyListeners();
  }

  void setLastDevice(String? remoteId, String? name) {
    _lastRemoteId = remoteId;
    _lastName = name;
    if (remoteId != null && remoteId.trim().isNotEmpty) {
      _upsertKnownRemoteId(remoteId);
    }
    notifyListeners();
  }

  void setKnownRemoteIds(Iterable<String> ids) {
    _knownRemoteIds.clear();
    final seen = <String>{};
    for (final raw in ids) {
      final norm = raw.trim();
      if (norm.isEmpty) continue;
      final key = norm.toUpperCase();
      if (seen.add(key)) {
        _knownRemoteIds.add(norm);
        if (_knownRemoteIds.length >= 20) break;
      }
    }
    notifyListeners();
  }

  bool isKnownDevice(String remoteId) {
    final key = remoteId.trim().toUpperCase();
    if (key.isEmpty) return false;
    return _knownRemoteIds.any((e) => e.toUpperCase() == key);
  }

  void _upsertKnownRemoteId(String remoteId) {
    final norm = remoteId.trim();
    if (norm.isEmpty) return;
    final key = norm.toUpperCase();
    _knownRemoteIds.removeWhere((e) => e.toUpperCase() == key);
    _knownRemoteIds.insert(0, norm);
    if (_knownRemoteIds.length > 20) {
      _knownRemoteIds.removeRange(20, _knownRemoteIds.length);
    }
  }

  void _setVerifyProgress(BleAuthVerifyProgress? progress) {
    _verifyProgress = progress;
    if (!_verifyProgressController.isClosed) {
      _verifyProgressController.add(progress);
    }
    notifyListeners();
  }

  void _setStatus(BleConnectionStatus s) {
    if (_status != s) {
      _status = s;
      notifyListeners();
    }
  }

  Future<bool> ensureAdapterOn() => _transport.ensureAdapterOn();

  /// 扫描一段时间的可见设备：优先置顶曾连接设备（按 MAC/remoteId），其次名称含键盘，其余按 RSSI 排序。
  @visibleForTesting
  static List<BleDeviceInfo> sortScannedDevices(
    Iterable<ScanResult> results,
    String pattern, {
    List<String> knownRemoteIds = const [],
  }) {
    final list = results.map(BleDeviceInfo.fromScan).toList();
    return sortDeviceInfos(list, pattern, knownRemoteIds: knownRemoteIds);
  }

  @visibleForTesting
  static List<BleDeviceInfo> sortDeviceInfos(
    List<BleDeviceInfo> devices,
    String pattern, {
    List<String> knownRemoteIds = const [],
  }) {
    final list = List<BleDeviceInfo>.from(devices);
    final knownIndex = <String, int>{};
    for (var i = 0; i < knownRemoteIds.length; i++) {
      final k = knownRemoteIds[i].trim().toUpperCase();
      if (k.isNotEmpty) knownIndex.putIfAbsent(k, () => i);
    }

    list.sort((a, b) {
      final aKnown = knownIndex[a.remoteId.trim().toUpperCase()];
      final bKnown = knownIndex[b.remoteId.trim().toUpperCase()];
      if (aKnown != null && bKnown != null) {
        return aKnown.compareTo(bKnown);
      }
      if (aKnown != null) return -1;
      if (bKnown != null) return 1;

      final aKey = a.name.contains('键盘') ||
          a.name.toLowerCase().contains('keyboard') ||
          a.matches(pattern);
      final bKey = b.name.contains('键盘') ||
          b.name.toLowerCase().contains('keyboard') ||
          b.matches(pattern);
      if (aKey && !bKey) return -1;
      if (!aKey && bKey) return 1;
      return b.rssi.compareTo(a.rssi);
    });
    return list;
  }

  Future<List<BleDeviceInfo>> scan({
    Duration timeout = const Duration(seconds: 8),
    void Function(List<BleDeviceInfo> currentList)? onDiscovered,
  }) async {
    if (!await ensureAdapterOn()) return const [];
    final results = await _transport.scan(
      timeout: timeout,
      deviceNamePattern: _config.deviceNamePattern,
      onDiscovered: onDiscovered == null
          ? null
          : (list) => onDiscovered(
                sortDeviceInfos(
                  list,
                  _config.deviceNamePattern,
                  knownRemoteIds: _knownRemoteIds,
                ),
              ),
    );
    return sortDeviceInfos(
      results,
      _config.deviceNamePattern,
      knownRemoteIds: _knownRemoteIds,
    );
  }

  Future<void> _cancelWatch() async {
    final sub = _watchSub;
    _watchSub = null;
    await sub?.cancel();
  }

  Future<void> _cancelAdapterWatch() async {
    final sub = _adapterSub;
    _adapterSub = null;
    await sub?.cancel();
  }

  void _watchAdapterState() {
    if (_adapterSub != null) return;
    try {
      _adapterSub = _transport.adapterState.listen(
        (state) {
          if (state == BluetoothAdapterState.off ||
              state == BluetoothAdapterState.turningOff ||
              state == BluetoothAdapterState.unavailable ||
              state == BluetoothAdapterState.unauthorized) {
            _connectEpoch++;
            if (_link != null ||
                _status == BleConnectionStatus.connected ||
                _status == BleConnectionStatus.sending ||
                _status == BleConnectionStatus.connecting) {
              _handleDisconnected(reason: '系统蓝牙已关闭');
            }
          }
        },
        onError: (_) {},
      );
    } catch (_) {
      _adapterSub = null;
    }
  }

  /// 连接指定设备（含发现服务、定位 TX 特征、请求 MTU）。
  Future<bool> connectTo(BleDeviceInfo info) async {
    if (isConnected && _link != null && _link!.remoteId == info.remoteId) {
      return true;
    }
    if (!await ensureAdapterOn()) {
      _setStatus(BleConnectionStatus.disconnected);
      return false;
    }

    final epoch = ++_connectEpoch;
    _disconnecting = false;
    _setStatus(BleConnectionStatus.connecting);
    _watchAdapterState();

    // 连接开始前立即中止后台扫描，避免扫描射频占用造成握手延迟或超时
    try {
      await _transport.stopScan();
    } catch (_) {}

    // 清理旧连接与未完成的队列
    await _teardownLink(
      reason: '切换设备',
      disconnectDevice: true,
      updateStatusToDisconnected: false,
    );

    if (epoch != _connectEpoch || _disconnecting) {
      return false;
    }

    final link = await _transport.connect(
      info,
      _config,
      onValue: _onDeviceValue,
    );

    if (epoch != _connectEpoch || _disconnecting || link == null) {
      if (link != null) {
        try {
          await link.disconnect();
        } catch (_) {}
        await link.dispose();
      }
      if (epoch == _connectEpoch && !_disconnecting) {
        _setStatus(BleConnectionStatus.disconnected);
      }
      return false;
    }

    if (!link.isConnected) {
      try {
        await link.disconnect();
      } catch (_) {}
      await link.dispose();
      _setStatus(BleConnectionStatus.disconnected);
      return false;
    }

    _link = link;
    _connectedName = info.name;
    _connectedRemoteId = info.remoteId;
    _connectedRssi = info.rssi;
    _rssiFailCount = 0;
    _lastRemoteId = info.remoteId;
    _lastName = info.name;
    _upsertKnownRemoteId(info.remoteId);
    _authStatus = null;
    _lastFetchedInputMode = null;
    _supportsAuthProtocol = null;
    _capabilityProbeFuture = null;
    _isProbingCapability = false;
    _cachedInitialTiming = null;
    _initialTimingConsumed = false;
    _setVerifyProgress(null);

    _watchDevice(link);

    // 防止在挂监听瞬间已经断开
    if (!link.isConnected) {
      _handleDisconnected(reason: '连接已断开', expectedLink: link);
      return false;
    }

    _startRssiPolling(link);
    _setStatus(BleConnectionStatus.connected);
    if (!_eventController.isClosed) {
      _eventController.add('connected');
    }
    AppLogService.instance.info('BLE', '已连接设备 name=${info.name}');
    unawaited(_probeAndAutoAuth(link));
    return true;
  }

  void _onDeviceValue(List<int> bytes) {
    try {
      _rxBuffer += utf8.decode(bytes);
    } catch (_) {
      _rxBuffer += String.fromCharCodes(bytes);
    }
    while (true) {
      final idx = _rxBuffer.indexOf('\n');
      if (idx < 0) break;
      final line = _rxBuffer.substring(0, idx).trim();
      _rxBuffer = _rxBuffer.substring(idx + 1);
      if (line.isNotEmpty) {
        _handlePassiveAuthLine(line);
        if (!_incoming.isClosed) {
          _incoming.add(line);
        }
      }
    }
  }

  void _handlePassiveAuthLine(String line) {
    if (line == 'AUTH:REQUIRED') {
      _supportsAuthProtocol = true;
      // 能力探测阶段收到 AUTH:REQUIRED 属于正常分支：交由 _probeAndAutoAuth 完成无感登录，
      // 避免已注册设备在自动解锁完成前误弹解锁提示。
      if (_isProbingCapability) return;
      final cur = _authStatus;
      if (cur == null || !cur.isLocked) {
        _authStatus = (cur ??
                const BleAuthStatus(
                  supported: true,
                  lockEnabled: true,
                  initialized: true,
                  authed: false,
                  chipId: '',
                  salt: '',
                  nonce: '',
                  deviceCount: 0,
                  maxDevices: 8,
                ))
            .copyWith(supported: true, lockEnabled: true, authed: false);
        notifyListeners();
        if (!_eventController.isClosed) {
          _eventController.add('auth_required');
        }
      }
      return;
    }
    if (line == 'AUTH:OK:WIPE') {
      final chipId = _authStatus?.chipId ?? '';
      if (chipId.isNotEmpty) {
        unawaited(_authStore.removeDeviceKey(chipId));
      }
      _authStatus = (_authStatus ??
              const BleAuthStatus(
                supported: true,
                lockEnabled: false,
                initialized: false,
                authed: true,
                chipId: '',
                salt: '',
                nonce: '',
                deviceCount: 0,
                maxDevices: 8,
              ))
          .copyWith(
        supported: true,
        lockEnabled: false,
        initialized: false,
        authed: true,
        salt: '',
        deviceCount: 0,
      );
      _setVerifyProgress(null);
      notifyListeners();
    }
  }

  /// 先发送所有固件均识别的无害探针 `{CFG?}` 识别新旧固件，避免向旧固件盲发 `{AUTH?}` 导致电脑误打出 `{AUTH?}`：
  /// - 收到 `AUTH:REQUIRED`：确认新版已上锁固件 → 允许后续发 `{AUTH?}`；
  /// - 收到 `CFG:...` 且含 `input_mode=`：确认新版未上锁固件 → 缓存时序并允许后续发 `{AUTH?}`；
  /// - 收到 `CFG:...` 但不含 `input_mode=`（或超时）：确认旧版固件 → 标记不支持安全锁，绝不发 `{AUTH?}`。
  Future<void> _ensureCapabilityProbed(BleLink link) {
    if (_link != link) return Future.value();
    if (_supportsAuthProtocol != null) return Future.value();
    final existing = _capabilityProbeFuture;
    if (existing != null) return existing;

    final future = _runCapabilityProbe(link);
    _capabilityProbeFuture = future;
    future.whenComplete(() {
      if (identical(_capabilityProbeFuture, future)) {
        _capabilityProbeFuture = null;
      }
    });
    return future;
  }

  Future<void> _runCapabilityProbe(BleLink link) async {
    if (_link != link || !isConnected) return;
    final completer = Completer<bool>();
    late final StreamSubscription<String> sub;
    Timer? timer;
    void finish(bool supported) {
      timer?.cancel();
      if (!completer.isCompleted) completer.complete(supported);
    }

    _isProbingCapability = true;
    sub = incoming.listen(
      (l) {
        if (l == 'AUTH:REQUIRED') {
          finish(true);
          return;
        }
        final parsedTiming = parseCfgEcho(l);
        if (parsedTiming != null) {
          _cachedInitialTiming = parsedTiming;
          final mode = parseInputModeFromCfgEcho(l);
          if (mode != null) _lastFetchedInputMode = mode;
          finish(mode != null);
        }
      },
      onDone: () => finish(false),
      onError: (_, _) => finish(false),
    );
    timer = Timer(const Duration(milliseconds: 1200), () => finish(false));

    try {
      final ok = await sendCommand('{CFG?}', silentStatus: true);
      if (!ok) finish(false);
    } catch (_) {
      finish(false);
    }

    final supported = await completer.future;
    await sub.cancel();
    timer.cancel();
    _isProbingCapability = false;

    if (_link != link) return;
    _supportsAuthProtocol = supported;
    if (!supported) {
      _authStatus = const BleAuthStatus.unsupported();
      notifyListeners();
    }
  }

  Future<void> _probeAndAutoAuth(BleLink expectedLink) async {
    if (_link != expectedLink || !isConnected) return;
    await _ensureCapabilityProbed(expectedLink);
    if (_link != expectedLink || !isConnected) return;
    if (_supportsAuthProtocol != true) return;

    final status = await queryAuthStatus(
      timeout: const Duration(milliseconds: 1200),
      expectedLink: expectedLink,
    );
    if (_link != expectedLink || !isConnected) return;
    if (status == null || !status.supported) return;

    if (status.lockEnabled && !status.authed) {
      final storedKey = await _authStore.getDeviceKey(status.chipId);
      if (_link != expectedLink || !isConnected) return;
      if (storedKey != null && storedKey.isNotEmpty && status.nonce.isNotEmpty) {
        final clientId = await _authStore.getOrCreateClientId();
        final proof = computeChallengeProof(storedKey, status.nonce);
        final loginOk = await _sendAndWaitAuthLine(
          buildAuthLoginCmd(clientId: clientId, proofHex: proof),
          expectedLink: expectedLink,
          timeout: const Duration(seconds: 3),
        );
        if (_link != expectedLink || !isConnected) return;
        if (loginOk == 'AUTH:OK:LOGIN') {
          _authStatus = status.copyWith(authed: true);
          notifyListeners();
          if (!_eventController.isClosed) {
            _eventController.add('auth_unlocked');
          }
          AppLogService.instance.info('BLE', '安全锁自动无感解锁成功');
          unawaited(queryAuthStatus(expectedLink: expectedLink));
          return;
        }
        if (loginOk == 'AUTH:ERR:INVALID_KEY' && status.chipId.isNotEmpty) {
          await _authStore.removeDeviceKey(status.chipId);
        }
      }
      if (!_eventController.isClosed) {
        _eventController.add('auth_required');
      }
    }
  }

  /// 扫描并按名称匹配自动连接（找不到就连接扫描到的最强设备名匹配）。
  Future<bool> connectAuto() async {
    final results = await scan();
    if (results.isEmpty) return false;

    final pattern = _config.deviceNamePattern;
    BleDeviceInfo? target;
    for (final d in results) {
      if (d.matches(pattern)) {
        target = d;
        break;
      }
    }
    target ??= results.first;
    return connectTo(target);
  }

  /// 尝试连接上次设备；失败则退回 connectAuto。
  Future<bool> connectLast() async {
    try {
      await _transport.stopScan();
    } catch (_) {}
    if (_lastRemoteId != null) {
      final ok = await connectTo(BleDeviceInfo(
        remoteId: _lastRemoteId!,
        name: _lastName ?? _config.deviceNamePattern,
        rssi: 0,
      ));
      if (ok) return true;
    }
    return connectAuto();
  }

  void _startRssiPolling(BleLink link) {
    _rssiTimer?.cancel();
    _rssiFailCount = 0;
    _rssiTimer = Timer.periodic(_rssiPollInterval, (_) async {
      if (_link != link) return;
      // 正在发送时避开全局 BLE 互斥锁竞争
      if (_status == BleConnectionStatus.sending) return;

      if (!link.isConnected || !_transport.isAdapterOn) {
        _handleDisconnected(reason: '连接已断开', expectedLink: link);
        return;
      }

      try {
        final rssi = await link.readRssi(timeout: const Duration(seconds: 4));
        if (_link != link) return;
        _rssiFailCount = 0;
        if (_connectedRssi != rssi) {
          _connectedRssi = rssi;
          notifyListeners();
        }
      } catch (_) {
        if (_link != link) return;
        if (!link.isConnected || !_transport.isAdapterOn) {
          _handleDisconnected(reason: '心跳检测断连', expectedLink: link);
          return;
        }
        _rssiFailCount++;
        if (_rssiFailCount >= 2) {
          AppLogService.instance.warn('BLE', '连续 RSSI 心跳失败，判定链路已失效并断开');
          unawaited(link.disconnect().catchError((_) {}));
          _handleDisconnected(reason: '链路无响应', expectedLink: link);
        }
      }
    });
  }

  void _stopRssiPolling() {
    _rssiTimer?.cancel();
    _rssiTimer = null;
    _rssiFailCount = 0;
  }

  void _watchDevice(BleLink link) {
    final prev = _watchSub;
    _watchSub = null;
    if (prev != null) unawaited(prev.cancel());

    _watchSub = link.connectionState.listen(
      (state) {
        if (_link != link) return;
        if (state == BluetoothConnectionState.disconnected) {
          _handleDisconnected(reason: '断连', expectedLink: link);
        }
      },
      onError: (_) {
        if (_link == link) {
          _handleDisconnected(reason: '连接监听异常', expectedLink: link);
        }
      },
    );
  }

  Future<void> _verifyLinkOrDisconnect(
    BleLink link, {
    required String reason,
  }) async {
    if (_link != link) return;
    if (!link.isConnected || !_transport.isAdapterOn) {
      _handleDisconnected(reason: reason, expectedLink: link);
      return;
    }
    try {
      await link.readRssi(timeout: const Duration(seconds: 2));
    } catch (_) {
      if (_link == link) {
        unawaited(link.disconnect().catchError((_) {}));
        _handleDisconnected(reason: reason, expectedLink: link);
      }
    }
  }

  void _handleDisconnected({
    required String reason,
    BleLink? expectedLink,
  }) {
    if (expectedLink != null && _link != expectedLink) return;
    if (_link == null && _status == BleConnectionStatus.disconnected) return;

    final wasActive = _status == BleConnectionStatus.connected ||
        _status == BleConnectionStatus.sending ||
        _status == BleConnectionStatus.connecting;

    _stopRssiPolling();
    final watchSub = _watchSub;
    _watchSub = null;
    if (watchSub != null) unawaited(watchSub.cancel());

    final oldLink = _link;
    _link = null;
    _rxBuffer = '';
    if (oldLink != null) {
      unawaited(oldLink.dispose().catchError((_) {}));
    }

    _connectedName = null;
    _connectedRemoteId = null;
    _connectedRssi = 0;
    _authStatus = null;
    _lastFetchedInputMode = null;
    _supportsAuthProtocol = null;
    _capabilityProbeFuture = null;
    _isProbingCapability = false;
    _cachedInitialTiming = null;
    _initialTimingConsumed = false;
    _setVerifyProgress(null);

    _abortInFlightSends(reason);

    if (!_disconnecting) {
      _setStatus(BleConnectionStatus.disconnected);
      if (wasActive && !_eventController.isClosed) {
        _eventController.add('disconnected');
      }
      AppLogService.instance.warn('BLE', '设备已断开 ($reason)');
    }
  }

  Future<void> _teardownLink({
    required String reason,
    required bool disconnectDevice,
    required bool updateStatusToDisconnected,
  }) async {
    _stopRssiPolling();
    await _cancelWatch();

    final oldLink = _link;
    _link = null;
    _rxBuffer = '';
    _connectedName = null;
    _connectedRemoteId = null;
    _connectedRssi = 0;
    _authStatus = null;
    _lastFetchedInputMode = null;
    _supportsAuthProtocol = null;
    _capabilityProbeFuture = null;
    _isProbingCapability = false;
    _cachedInitialTiming = null;
    _initialTimingConsumed = false;
    _setVerifyProgress(null);

    _abortInFlightSends(reason);

    if (oldLink != null) {
      if (disconnectDevice) {
        try {
          await oldLink.disconnect();
        } catch (_) {}
      }
      await oldLink.dispose();
    }

    if (updateStatusToDisconnected) {
      _setStatus(BleConnectionStatus.disconnected);
    }
  }

  void _abortInFlightSends(String reason) {
    _pushGen++;
    final finish = _activeWaiterFinish;
    _activeWaiterFinish = null;
    finish?.call(false);

    final cur = _currentSending;
    _currentSending = null;
    if (cur != null && !cur.completer.isCompleted) {
      cur.completer.complete(false);
    }
    _failQueue(reason);
  }

  Future<void> disconnect() async {
    _disconnecting = true;
    _connectEpoch++;
    await _cancelAdapterWatch();
    await _teardownLink(
      reason: '手动断开',
      disconnectDevice: true,
      updateStatusToDisconnected: false,
    );
    _disconnecting = false;
    _setStatus(BleConnectionStatus.disconnected);
  }

  /// UTF-8 编码并按多字节字符边界分包；分包上限 = MTU-3。
  List<List<int>> _chunkUtf8(String text, int cap) {
    final bytes = utf8.encode(text);
    final chunks = <List<int>>[];
    var i = 0;
    while (i < bytes.length) {
      var end = i;
      var size = 0;
      while (end < bytes.length) {
        final len = _utf8SeqLen(bytes[end]);
        if (size > 0 && size + len > cap) break;
        size += len;
        end += len;
      }
      if (end == i) end = i + 1; // 极端保护
      chunks.add(bytes.sublist(i, end));
      i = end;
    }
    return chunks;
  }

  Future<void> _pushText(String text) async {
    final link = _link;
    if (link == null || !isConnected) {
      throw StateError('disconnected');
    }
    final pushGen = _pushGen;
    final chunks = _chunkUtf8(text, await link.mtuCap());
    for (final chunk in chunks) {
      if (pushGen != _pushGen || _link != link || !isConnected) {
        throw StateError('aborted');
      }
      try {
        await link.write(chunk);
      } catch (_) {
        if (pushGen == _pushGen && _link == link) {
          await _verifyLinkOrDisconnect(link, reason: '写入失败，连接已断开');
        }
        rethrow;
      }
      if (pushGen != _pushGen || _link != link) {
        throw StateError('aborted');
      }
      await Future.delayed(const Duration(milliseconds: 12));
    }
  }

  /// 普通发送：把内容全部写入 BLE（不等固件打完）。返回写完了没有。
  Future<bool> sendText(String text) async {
    if (!isConnected) return false;
    if (isAuthLocked) {
      if (!_eventController.isClosed) {
        _eventController.add('auth_required');
      }
      return false;
    }
    if (utf8.encode(text).isEmpty) return true;

    _setStatus(BleConnectionStatus.sending);
    try {
      await _pushText(text);
      if (isConnected) {
        _setStatus(BleConnectionStatus.connected);
      }
      return true;
    } catch (_) {
      if (isConnected) {
        _setStatus(BleConnectionStatus.connected);
      } else if (_link != null) {
        _handleDisconnected(reason: '发送失败断连', expectedLink: _link);
      }
      return false;
    }
  }

  /// 发送一条待“打完”回执的文本（含 {KEY}/{CFG} 命令文本均可）。
  ///
  /// 进 FIFO 队列：可随时追加发送（固件本就是连续字节流、边打边收）。
  /// 每条带唯一完成标记 {DONE:ID}，固件打完它后回 DONE:ID，App 只认自己那条，
  /// 因此多条并发/排队互不干扰。返回该条是否在超时内等到了回执。
  Future<bool> sendTextDone(
    String text, {
    Duration timeout = const Duration(minutes: 10),
  }) {
    if (isAuthLocked) {
      if (!_eventController.isClosed) {
        _eventController.add('auth_required');
      }
      return Future.value(false);
    }
    return _enqueue(text, awaitDone: true, timeout: timeout);
  }

  /// 一段“命令/无回执”文本也走同一队列（保证与长文本不交错写入），
  /// 写完即算成功（固件命令回执另经 incoming 返回，如 CFG? 解析）。
  Future<bool> sendCommand(String command, {bool silentStatus = false}) {
    return _enqueue(
      command,
      awaitDone: false,
      silentStatus: silentStatus,
      timeout: const Duration(minutes: 1),
    );
  }

  Future<bool> _enqueue(
    String text, {
    required bool awaitDone,
    bool silentStatus = false,
    Duration timeout = const Duration(minutes: 10),
  }) async {
    if (!isConnected) {
      if (_link != null && !_link!.isConnected) {
        _handleDisconnected(reason: '发送前检测到断连', expectedLink: _link);
      }
      return false;
    }
    _doneSeq++;
    final queued = _QueuedSend(
      id: _doneSeq,
      text: text,
      timeout: timeout,
      awaitDone: awaitDone,
      silentStatus: silentStatus,
      completer: Completer<bool>(),
    );
    _queue.add(queued);
    _startWorker();
    return queued.completer.future;
  }

  void _startWorker() {
    if (_workerRunning) return;
    _workerRunning = true;
    _runWorker();
  }

  Future<void> _runWorker() async {
    bool hasTypingTask = false;
    try {
      while (_queue.isNotEmpty) {
        if (!isConnected) {
          if (_link != null && !_link!.isConnected) {
            _handleDisconnected(reason: '断连', expectedLink: _link);
          } else {
            _failQueue('断连');
          }
          break;
        }
        final m = _queue.removeAt(0);
        if (m.awaitDone) {
          hasTypingTask = true;
        }
        _currentSending = m;
        if (!m.silentStatus) {
          _setStatus(BleConnectionStatus.sending);
        }
        bool ok;
        try {
          if (m.awaitDone) {
            ok = await _awaitDone(m);
          } else {
            await _pushText(m.text);
            ok = true;
          }
        } catch (_) {
          ok = false;
        } finally {
          if (_currentSending == m) {
            _currentSending = null;
          }
        }
        if (!m.completer.isCompleted) m.completer.complete(ok);

        // 若发送期间已断连，绝不把状态覆盖回 connected
        if (!isConnected) {
          if (_link != null && !_link!.isConnected) {
            _handleDisconnected(reason: '断连', expectedLink: _link);
          }
          break;
        }

        // 连续发送时保持 sending；仅清空后回到 connected
        if (_queue.isNotEmpty) {
          if (!_queue.first.silentStatus) {
            _setStatus(BleConnectionStatus.sending);
          }
        } else {
          _setStatus(BleConnectionStatus.connected);
          if (hasTypingTask) {
            hasTypingTask = false;
            if (!_eventController.isClosed) {
              _eventController.add('typing_finished');
            }
          }
        }
      }
    } finally {
      _workerRunning = false;
      _currentSending = null;
    }
  }

  Future<bool> _awaitDone(_QueuedSend m) async {
    final label = 'DONE:${m.id}';
    final completer = Completer<bool>();
    StreamSubscription<String>? sub;
    Timer? timer;
    void finish(bool ok) {
      if (!completer.isCompleted) completer.complete(ok);
      sub?.cancel();
      timer?.cancel();
    }
    _activeWaiterFinish = finish;

    // 先挂监听再写内容，避免漏掉极快回执；同时监听 STOPPED 急停响应
    sub = incoming.listen((l) {
      final trimmed = l.trim();
      if (trimmed == label) {
        finish(true);
      } else if (trimmed == 'STOPPED') {
        finish(false);
      }
    });
    timer = Timer(m.timeout, () => finish(false));

    final link = _link;
    final pushGen = _pushGen;
    try {
      await _pushText(m.text);
      if (pushGen != _pushGen || _link != link || link == null || !isConnected) {
        finish(false);
        return false;
      }
      try {
        await link.write(utf8.encode('{$label}'));
      } catch (_) {
        if (pushGen == _pushGen && _link == link) {
          await _verifyLinkOrDisconnect(link, reason: '写入回执标记失败，连接已断开');
        }
        rethrow;
      }
      final ok = await completer.future;
      return ok;
    } catch (_) {
      finish(false);
      return false;
    } finally {
      if (_activeWaiterFinish == finish) {
        _activeWaiterFinish = null;
      }
      await sub.cancel();
      timer.cancel();
    }
  }

  void _failQueue(String reason) {
    for (final m in _queue) {
      if (!m.completer.isCompleted) m.completer.complete(false);
    }
    _queue.clear();
  }

  /// 紧急停止：立即中断当前正在等待回执的发送，清空队列，复位状态，并向固件下发 {STOP}
  Future<void> emergencyStop() async {
    _abortInFlightSends('用户主动急停');

    final link = _link;
    if (isConnected && link != null) {
      try {
        await link.write(utf8.encode('{STOP}'));
      } catch (_) {
        await _verifyLinkOrDisconnect(link, reason: '急停写入失败，连接已断开');
      }
    }

    if (isConnected) {
      _setStatus(BleConnectionStatus.connected);
    } else if (_link != null) {
      _handleDisconnected(reason: '连接已断开', expectedLink: _link);
    } else {
      _setStatus(BleConnectionStatus.disconnected);
    }
    if (!_eventController.isClosed) {
      _eventController.add('emergency_stopped');
    }
  }

  Future<bool> testSend(String text) async {
    if (!isConnected) return false;
    return sendText(text);
  }

  /// 发 {CFG?} 并解析固件回执，返回当前参数；超时/未连接返回 null。
  /// 当 [useInitialProbeCache] 为 true 时，优先复用连接初始探针已读回的 `{CFG?}` 结果，避免建连瞬间重复发两次 `{CFG?}`。
  Future<Map<String, double>?> fetchTiming({
    bool useInitialProbeCache = false,
  }) async {
    final link = _link;
    if (!isConnected || link == null) return null;
    final inFlightProbe = _capabilityProbeFuture;
    if (inFlightProbe != null) {
      await inFlightProbe;
      if (_link != link || !isConnected) return null;
      if (_cachedInitialTiming != null && !_initialTimingConsumed) {
        _initialTimingConsumed = true;
        return Map<String, double>.from(_cachedInitialTiming!);
      }
    } else if (useInitialProbeCache &&
        _cachedInitialTiming != null &&
        !_initialTimingConsumed) {
      _initialTimingConsumed = true;
      return Map<String, double>.from(_cachedInitialTiming!);
    }
    if (isAuthLocked) return null;
    final completer = Completer<Map<String, double>?>();
    StreamSubscription<String>? sub;
    Timer? timer;
    void finish(Map<String, double>? m) {
      timer?.cancel();
      if (!completer.isCompleted) completer.complete(m);
    }

    sub = incoming.where((l) => parseCfgEcho(l) != null).listen(
      (l) {
        final mode = parseInputModeFromCfgEcho(l);
        if (mode != null) _lastFetchedInputMode = mode;
        finish(parseCfgEcho(l));
      },
      onDone: () => finish(null),
      onError: (_, _) => finish(null),
    );
    timer = Timer(const Duration(seconds: 6), () => finish(null));

    try {
      final ok = await sendCommand('{CFG?}'); // 走同一发送队列，避免与长文本交错
      if (!ok) finish(null);
    } catch (_) {
      finish(null);
    }
    final res = await completer.future;
    await sub.cancel();
    timer.cancel();
    return res;
  }

  /// 向固件发送重命名指令，写入 NVS Flash（重新上电后生效）。
  Future<bool> renameDevice(String newName) async {
    final trimmed = newName.trim();
    if (validateBleDeviceName(trimmed) != null || !isConnected || isAuthLocked) {
      return false;
    }
    final completer = Completer<bool>();
    late final StreamSubscription<String> sub;
    Timer? timer;
    void finish(bool ok) {
      timer?.cancel();
      if (!completer.isCompleted) completer.complete(ok);
    }

    sub = incoming
        .where((l) => l.startsWith('NAME:OK:') || l.startsWith('NAME:ERR:'))
        .listen(
      (l) {
        if (l.startsWith('NAME:OK:')) {
          _connectedName = trimmed;
          _lastName = trimmed;
          notifyListeners();
          finish(true);
        } else {
          finish(false);
        }
      },
      onDone: () => finish(false),
      onError: (_, _) => finish(false),
    );
    timer = Timer(const Duration(seconds: 5), () => finish(false));

    try {
      final ok = await sendCommand('{NAME:$trimmed}');
      if (!ok) finish(false);
    } catch (_) {
      finish(false);
    }
    final res = await completer.future;
    await sub.cancel();
    timer.cancel();
    return res;
  }

  /// 向固件发送恢复默认名称指令，返回新默认名称（失败返回 null）。
  Future<String?> resetDeviceName() async {
    if (!isConnected || isAuthLocked) return null;
    final completer = Completer<String?>();
    late final StreamSubscription<String> sub;
    Timer? timer;
    void finish(String? name) {
      timer?.cancel();
      if (!completer.isCompleted) completer.complete(name);
    }

    sub = incoming.where((l) => l.startsWith('NAME:RESET:')).listen(
      (l) {
        final name = l.substring('NAME:RESET:'.length).trim();
        if (name.isNotEmpty) {
          _connectedName = name;
          _lastName = name;
          notifyListeners();
          finish(name);
        } else {
          finish(null);
        }
      },
      onDone: () => finish(null),
      onError: (_, _) => finish(null),
    );
    timer = Timer(const Duration(seconds: 5), () => finish(null));

    try {
      final ok = await sendCommand('{NAMERESET}');
      if (!ok) finish(null);
    } catch (_) {
      finish(null);
    }
    final res = await completer.future;
    await sub.cancel();
    timer.cancel();
    return res;
  }

  // ==========================================================================
  // 设备安全锁与 CapsLock 物理主权认证协议方法
  // ==========================================================================

  Future<BleAuthStatus?> queryAuthStatus({
    Duration timeout = const Duration(seconds: 3),
    BleLink? expectedLink,
  }) async {
    final link = expectedLink ?? _link;
    if (!isConnected || link == null || _link != link) return null;
    // 先确保已完成无害 {CFG?} 能力探测；旧固件绝不发送 {AUTH?}，防止被当作文本敲进电脑
    if (_supportsAuthProtocol == null) {
      await _ensureCapabilityProbed(link);
      if (_link != link || !isConnected) return null;
    }
    if (_supportsAuthProtocol != true) {
      if (_authStatus == null || _authStatus!.supported) {
        _authStatus = const BleAuthStatus.unsupported();
        notifyListeners();
      }
      return _authStatus;
    }
    final completer = Completer<BleAuthStatus?>();
    late final StreamSubscription<String> sub;
    Timer? timer;
    void finish(BleAuthStatus? s) {
      timer?.cancel();
      if (!completer.isCompleted) completer.complete(s);
    }

    sub = incoming.listen(
      (l) {
        final parsed = parseAuthStatusLine(l);
        if (parsed != null) finish(parsed);
      },
      onDone: () => finish(null),
      onError: (_, _) => finish(null),
    );
    timer = Timer(timeout, () => finish(null));

    try {
      final ok = await sendCommand('{AUTH?}', silentStatus: true);
      if (!ok) finish(null);
    } catch (_) {
      finish(null);
    }
    final res = await completer.future;
    await sub.cancel();
    timer.cancel();

    if (_link != link) return null;
    if (res != null) {
      _authStatus = res;
      notifyListeners();
      return res;
    }
    // 仅在尚未确认支持时才降级为 unsupported
    if (_authStatus == null) {
      _authStatus = const BleAuthStatus.unsupported();
      notifyListeners();
    }
    return _authStatus;
  }

  Future<String?> _sendAndWaitAuthLine(
    String command, {
    BleLink? expectedLink,
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final link = expectedLink ?? _link;
    if (!isConnected || link == null || _link != link) return null;
    final completer = Completer<String?>();
    late final StreamSubscription<String> sub;
    Timer? timer;
    void finish(String? line) {
      timer?.cancel();
      if (!completer.isCompleted) completer.complete(line);
    }

    sub = incoming.listen(
      (l) {
        if (l.startsWith('AUTH:OK:') ||
            l.startsWith('AUTH:ERR:') ||
            l == 'AUTH:REQUIRED') {
          finish(l);
        }
      },
      onDone: () => finish(null),
      onError: (_, _) => finish(null),
    );
    timer = Timer(timeout, () => finish(null));

    try {
      final ok = await sendCommand(command, silentStatus: true);
      if (!ok) finish(null);
    } catch (_) {
      finish(null);
    }
    final res = await completer.future;
    await sub.cancel();
    timer.cancel();
    return res;
  }

  BleAuthResult _parseAuthResponse(String? line, {required String okPrefix}) {
    if (line == null) {
      return BleAuthResult.fail(isConnected ? 'TIMEOUT' : 'DISCONNECTED');
    }
    if (line == 'AUTH:REQUIRED') {
      return BleAuthResult.fail('REQUIRED');
    }
    if (line.startsWith('AUTH:ERR:')) {
      final err = parseAuthErrorLine(line);
      return BleAuthResult.fail(err?.$1 ?? 'UNKNOWN', retryAfterSeconds: err?.$2 ?? 0);
    }
    if (line.startsWith(okPrefix)) {
      final extra = line.length > okPrefix.length
          ? line.substring(okPrefix.length).trim()
          : '';
      return BleAuthResult.success(deviceKey: extra.isEmpty ? null : extra);
    }
    return BleAuthResult.fail('UNKNOWN', message: line);
  }

  /// 首次开启设备锁：下发密码哈希并进入电脑键盘 5 次 CapsLock 物理主权确认流程。
  Future<BleAuthResult> startSetupLockWithCapsVerify(
    String password, {
    String? label,
  }) async {
    final pinErr = validateAuthPassword(password);
    if (pinErr != null) return BleAuthResult.fail('BAD_PIN', message: pinErr);
    if (!isConnected) return BleAuthResult.fail('DISCONNECTED');

    final status = await queryAuthStatus();
    if (status == null || !status.supported) {
      return BleAuthResult.fail('UNSUPPORTED', message: '当前固件不支持设备安全锁');
    }
    final clientId = await _authStore.getOrCreateClientId();
    final salt = generateRandomHex(8);
    final pinHash = computePinHash(salt, password);
    final devLabel = sanitizeAuthLabel(label ?? _authStore.defaultDeviceLabel());

    final cmd = buildAuthSetupStartCmd(
      saltHex: salt,
      pinHashHex: pinHash,
      clientId: clientId,
      label: devLabel,
    );

    final completer = Completer<BleAuthResult>();
    late final StreamSubscription<String> sub;
    late final StreamSubscription<String> evtSub;
    Timer? timer;

    void finish(BleAuthResult r) {
      timer?.cancel();
      _setVerifyProgress(null);
      if (!completer.isCompleted) completer.complete(r);
    }

    sub = incoming.listen(
      (l) {
        final startTotal = parseAuthVerifyStartLine(l);
        if (startTotal != null) {
          _setVerifyProgress(
            BleAuthVerifyProgress(current: 0, total: startTotal, isReset: false),
          );
          return;
        }
        final prog = parseAuthVerifyProgressLine(l);
        if (prog != null) {
          _setVerifyProgress(
            BleAuthVerifyProgress(current: prog.$1, total: prog.$2, isReset: false),
          );
          return;
        }
        if (l.startsWith('AUTH:OK:SETUP:')) {
          final key = l.substring('AUTH:OK:SETUP:'.length).trim();
          finish(BleAuthResult.success(deviceKey: key, message: '设备安全锁已开启'));
          return;
        }
        if (l == 'AUTH:OK:CANCEL') {
          finish(BleAuthResult.fail('CANCELLED'));
          return;
        }
        if (l.startsWith('AUTH:ERR:')) {
          final err = parseAuthErrorLine(l);
          finish(BleAuthResult.fail(err?.$1 ?? 'UNKNOWN', retryAfterSeconds: err?.$2 ?? 0));
        }
      },
      onDone: () => finish(BleAuthResult.fail('DISCONNECTED')),
      onError: (_, _) => finish(BleAuthResult.fail('DISCONNECTED')),
    );
    evtSub = events.listen((e) {
      if (e == 'disconnected') finish(BleAuthResult.fail('DISCONNECTED'));
    });
    timer = Timer(const Duration(seconds: 35), () => finish(BleAuthResult.fail('VERIFY_TIMEOUT')));

    final sent = await sendCommand(cmd);
    if (!sent) finish(BleAuthResult.fail('DISCONNECTED'));

    final result = await completer.future;
    await sub.cancel();
    await evtSub.cancel();
    timer.cancel();

    if (result.ok && result.deviceKey != null && status.chipId.isNotEmpty) {
      await _authStore.saveDeviceKey(status.chipId, result.deviceKey!);
      await queryAuthStatus();
    }
    return result;
  }

  /// 忘记密码时发起物理重置：15 秒内连按 8 下电脑键盘 CapsLock 清空全部授权。
  Future<BleAuthResult> startPhysicalResetWithCapsVerify() async {
    if (!isConnected) return BleAuthResult.fail('DISCONNECTED');
    final status = _authStatus ?? await queryAuthStatus();
    final chipId = status?.chipId ?? '';

    final completer = Completer<BleAuthResult>();
    late final StreamSubscription<String> sub;
    late final StreamSubscription<String> evtSub;
    Timer? timer;

    void finish(BleAuthResult r) {
      timer?.cancel();
      _setVerifyProgress(null);
      if (!completer.isCompleted) completer.complete(r);
    }

    sub = incoming.listen(
      (l) {
        final startTotal = parseAuthVerifyStartLine(l);
        if (startTotal != null) {
          _setVerifyProgress(
            BleAuthVerifyProgress(current: 0, total: startTotal, isReset: true),
          );
          return;
        }
        final prog = parseAuthVerifyProgressLine(l);
        if (prog != null) {
          _setVerifyProgress(
            BleAuthVerifyProgress(current: prog.$1, total: prog.$2, isReset: true),
          );
          return;
        }
        if (l == 'AUTH:OK:WIPE') {
          finish(BleAuthResult.success(message: '已重置安全锁与全部授权设备'));
          return;
        }
        if (l == 'AUTH:OK:CANCEL') {
          finish(BleAuthResult.fail('CANCELLED'));
          return;
        }
        if (l.startsWith('AUTH:ERR:')) {
          final err = parseAuthErrorLine(l);
          finish(BleAuthResult.fail(err?.$1 ?? 'UNKNOWN', retryAfterSeconds: err?.$2 ?? 0));
        }
      },
      onDone: () => finish(BleAuthResult.fail('DISCONNECTED')),
      onError: (_, _) => finish(BleAuthResult.fail('DISCONNECTED')),
    );
    evtSub = events.listen((e) {
      if (e == 'disconnected') finish(BleAuthResult.fail('DISCONNECTED'));
    });
    timer = Timer(const Duration(seconds: 20), () => finish(BleAuthResult.fail('VERIFY_TIMEOUT')));

    final sent = await sendCommand('{AUTH:RESET_START}');
    if (!sent) finish(BleAuthResult.fail('DISCONNECTED'));

    final result = await completer.future;
    await sub.cancel();
    await evtSub.cancel();
    timer.cancel();

    if (result.ok) {
      if (chipId.isNotEmpty) await _authStore.removeDeviceKey(chipId);
      await queryAuthStatus();
      if (!_eventController.isClosed) _eventController.add('auth_unlocked');
    }
    return result;
  }

  Future<void> cancelPhysicalVerify() async {
    _setVerifyProgress(null);
    if (isConnected) {
      await sendCommand('{AUTH:CANCEL}');
    }
  }

  /// 新设备凭管理密码注册并解锁当前连接。
  Future<BleAuthResult> registerDeviceWithPin(
    String password, {
    String? label,
  }) async {
    final pinErr = validateAuthPassword(password);
    if (pinErr != null) return BleAuthResult.fail('BAD_PIN', message: pinErr);
    final status = await queryAuthStatus();
    if (status == null || !status.supported) {
      return BleAuthResult.fail('DISCONNECTED');
    }
    final clientId = await _authStore.getOrCreateClientId();
    final pinHash = computePinHash(status.salt, password);
    final proof = computeChallengeProof(pinHash, status.nonce);
    final cmd = buildAuthRegCmd(
      clientId: clientId,
      proofHex: proof,
      label: label ?? _authStore.defaultDeviceLabel(),
    );

    final line = await _sendAndWaitAuthLine(cmd);
    final res = _parseAuthResponse(line, okPrefix: 'AUTH:OK:REG:');
    if (res.ok && res.deviceKey != null && status.chipId.isNotEmpty) {
      await _authStore.saveDeviceKey(status.chipId, res.deviceKey!);
      _authStatus = status.copyWith(authed: true);
      notifyListeners();
      if (!_eventController.isClosed) _eventController.add('auth_unlocked');
      await queryAuthStatus();
    } else if (!res.ok) {
      await queryAuthStatus();
    }
    return res;
  }

  /// 关闭设备锁开关（保留密码与已注册设备列表）。
  Future<BleAuthResult> disableLockWithPin(String password) async {
    final status = await queryAuthStatus();
    if (status == null || !status.supported) return BleAuthResult.fail('DISCONNECTED');
    final proof = computeChallengeProof(computePinHash(status.salt, password), status.nonce);
    final line = await _sendAndWaitAuthLine(buildAuthDisableCmd(proof));
    final res = _parseAuthResponse(line, okPrefix: 'AUTH:OK:DISABLE');
    await queryAuthStatus();
    return res;
  }

  /// 重新开启设备锁开关（沿用既有密码与已注册设备）。
  Future<BleAuthResult> enableLockWithPin(String password) async {
    final status = await queryAuthStatus();
    if (status == null || !status.supported) return BleAuthResult.fail('DISCONNECTED');
    final proof = computeChallengeProof(computePinHash(status.salt, password), status.nonce);
    final line = await _sendAndWaitAuthLine(buildAuthEnableCmd(proof));
    final res = _parseAuthResponse(line, okPrefix: 'AUTH:OK:ENABLE');
    await queryAuthStatus();
    return res;
  }

  /// 凭管理密码彻底清空全部授权（密码、已注册设备与开关全部归零）。
  Future<BleAuthResult> wipeAuthWithPin(String password) async {
    final status = await queryAuthStatus();
    if (status == null || !status.supported) return BleAuthResult.fail('DISCONNECTED');
    final proof = computeChallengeProof(computePinHash(status.salt, password), status.nonce);
    final line = await _sendAndWaitAuthLine(buildAuthWipeCmd(proof));
    final res = _parseAuthResponse(line, okPrefix: 'AUTH:OK:WIPE');
    if (res.ok && status.chipId.isNotEmpty) {
      await _authStore.removeDeviceKey(status.chipId);
    }
    await queryAuthStatus();
    return res;
  }

  /// 拉取当前固件内已注册设备列表。
  Future<List<BleAuthorizedDevice>> listAuthorizedDevices() async {
    if (!isConnected || isAuthLocked) return const [];
    final list = <BleAuthorizedDevice>[];
    final completer = Completer<List<BleAuthorizedDevice>>();
    late final StreamSubscription<String> sub;
    Timer? timer;

    void finish() {
      timer?.cancel();
      if (!completer.isCompleted) completer.complete(List.unmodifiable(list));
    }

    sub = incoming.listen(
      (l) {
        final dev = parseAuthDeviceLine(l);
        if (dev != null) {
          list.add(dev);
        } else if (l == 'AUTH:LIST:END' || l == 'AUTH:REQUIRED') {
          finish();
        }
      },
      onDone: finish,
      onError: (_, _) => finish(),
    );
    timer = Timer(const Duration(seconds: 4), finish);

    final ok = await sendCommand('{AUTH:LIST}');
    if (!ok) finish();
    final res = await completer.future;
    await sub.cancel();
    timer.cancel();
    return res;
  }

  /// 移除指定已注册设备。
  Future<BleAuthResult> removeAuthorizedDevice(
    String targetClientId,
    String password,
  ) async {
    final status = await queryAuthStatus();
    if (status == null || !status.supported) return BleAuthResult.fail('DISCONNECTED');
    final proof = computeChallengeProof(computePinHash(status.salt, password), status.nonce);
    final line = await _sendAndWaitAuthLine(
      buildAuthDelCmd(clientId: targetClientId, proofHex: proof),
    );
    final res = _parseAuthResponse(line, okPrefix: 'AUTH:OK:DEL:');
    if (res.ok) {
      final selfId = await _authStore.getOrCreateClientId();
      if (selfId == targetClientId && status.chipId.isNotEmpty) {
        await _authStore.removeDeviceKey(status.chipId);
      }
    }
    await queryAuthStatus();
    return res;
  }

  /// 修改管理密码（保留已注册设备）。
  Future<BleAuthResult> changeLockPassword(
    String oldPassword,
    String newPassword,
  ) async {
    final newErr = validateAuthPassword(newPassword);
    if (newErr != null) return BleAuthResult.fail('BAD_PIN', message: newErr);
    final status = await queryAuthStatus();
    if (status == null || !status.supported) return BleAuthResult.fail('DISCONNECTED');
    final oldProof = computeChallengeProof(
      computePinHash(status.salt, oldPassword),
      status.nonce,
    );
    final newSalt = generateRandomHex(8);
    final newHash = computePinHash(newSalt, newPassword);
    final line = await _sendAndWaitAuthLine(
      buildAuthPasswdCmd(
        oldProofHex: oldProof,
        newSaltHex: newSalt,
        newPinHashHex: newHash,
      ),
    );
    final res = _parseAuthResponse(line, okPrefix: 'AUTH:OK:PASSWD');
    await queryAuthStatus();
    return res;
  }

  Future<String> getLocalClientId() => _authStore.getOrCreateClientId();

  String get defaultAuthDeviceLabel => _authStore.defaultDeviceLabel();

  static int _utf8SeqLen(int b) {
    if (b < 0x80) return 1;
    if (b < 0xE0) return 2;
    if (b < 0xF0) return 3;
    return 4;
  }

  @override
  void dispose() {
    _connectEpoch++;
    _stopRssiPolling();
    unawaited(_cancelAdapterWatch());
    unawaited(_cancelWatch());
    final oldLink = _link;
    _link = null;
    if (oldLink != null) {
      unawaited(oldLink.dispose().catchError((_) {}));
    }
    _abortInFlightSends('service disposed');
    _incoming.close();
    _eventController.close();
    _verifyProgressController.close();
    super.dispose();
  }
}

/// FIFO 队列里的一条待发送消息。
class _QueuedSend {
  final int id;
  final String text;
  final Duration timeout;
  final bool awaitDone;
  final bool silentStatus;
  final Completer<bool> completer;

  const _QueuedSend({
    required this.id,
    required this.text,
    required this.timeout,
    required this.awaitDone,
    this.silentStatus = false,
    required this.completer,
  });
}
