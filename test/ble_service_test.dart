import 'dart:async';
import 'dart:convert';

import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:peipal/data/services/ble/ble_auth_protocol.dart';
import 'package:peipal/data/services/ble/ble_auth_store.dart';
import 'package:peipal/data/services/ble/ble_service.dart';
import 'package:peipal/data/services/ble/timing_params.dart';
import 'package:peipal/providers/providers.dart';

import 'tutorial_test.dart' show MockSettingsRepo;

class _FakeBleLink implements BleLink {
  @override
  final String remoteId;

  @override
  bool isConnected = true;

  final StreamController<BluetoothConnectionState> stateController =
      StreamController<BluetoothConnectionState>.broadcast();

  void Function(List<int> bytes)? onValue;
  Future<void> Function(List<int> bytes)? onWrite;
  Future<int> Function()? onReadRssi;
  int disconnectCalls = 0;
  int disposeCalls = 0;

  _FakeBleLink(this.remoteId);

  @override
  Stream<BluetoothConnectionState> get connectionState => stateController.stream;

  @override
  Future<int> mtuCap() async => 100;

  @override
  Future<void> write(List<int> bytes) async {
    if (onWrite != null) {
      await onWrite!(bytes);
    }
  }

  @override
  Future<int> readRssi({Duration timeout = const Duration(seconds: 4)}) async {
    if (onReadRssi != null) {
      return onReadRssi!();
    }
    return -55;
  }

  @override
  Future<void> disconnect() async {
    disconnectCalls++;
    isConnected = false;
    if (!stateController.isClosed) {
      stateController.add(BluetoothConnectionState.disconnected);
    }
  }

  @override
  Future<void> dispose() async {
    disposeCalls++;
    await stateController.close();
  }

  void simulateDrop({bool updateCachedFlag = true}) {
    if (updateCachedFlag) {
      isConnected = false;
    }
    if (!stateController.isClosed) {
      stateController.add(BluetoothConnectionState.disconnected);
    }
  }
}

class _FakeBleTransport implements BleTransport {
  final StreamController<BluetoothAdapterState> adapterController =
      StreamController<BluetoothAdapterState>.broadcast();

  @override
  bool isAdapterOn = true;

  Future<_FakeBleLink?> Function(
    BleDeviceInfo info,
    BleDeviceConfig config,
    void Function(List<int> bytes) onValue,
  )? onConnect;

  final List<_FakeBleLink> createdLinks = [];

  @override
  Stream<BluetoothAdapterState> get adapterState => adapterController.stream;

  @override
  Future<bool> ensureAdapterOn() async => isAdapterOn;

  @override
  Future<void> stopScan() async {}

  @override
  Future<List<BleDeviceInfo>> scan({
    required Duration timeout,
    required String deviceNamePattern,
    void Function(List<BleDeviceInfo> currentList)? onDiscovered,
  }) async =>
      const [];

  @override
  Future<BleLink?> connect(
    BleDeviceInfo info,
    BleDeviceConfig config, {
    required void Function(List<int> bytes) onValue,
  }) async {
    if (onConnect != null) {
      final link = await onConnect!(info, config, onValue);
      if (link != null) {
        link.onValue = onValue;
        createdLinks.add(link);
      }
      return link;
    }
    final link = _FakeBleLink(info.remoteId)..onValue = onValue;
    createdLinks.add(link);
    return link;
  }

  Future<void> close() async {
    await adapterController.close();
  }
}

void main() {
  const device = BleDeviceInfo(
    remoteId: 'AA:BB:CC:DD:EE:FF',
    name: 'ESP32S3 键盘_1234',
    rssi: -50,
  );

  test('sending 期间断连应立刻复位为 disconnected 并中止等待回执', () async {
    final transport = _FakeBleTransport();
    final ble = BleService(transport, const Duration(seconds: 60));
    addTearDown(() async {
      ble.dispose();
      await transport.close();
    });

    final events = <String>[];
    final sub = ble.events.listen(events.add);
    addTearDown(sub.cancel);

    expect(await ble.connectTo(device), isTrue);
    expect(ble.status, BleConnectionStatus.connected);
    expect(ble.isConnected, isTrue);

    final link = transport.createdLinks.single;
    final firstSend = ble.sendTextDone('第一段病历', timeout: const Duration(minutes: 10));
    final secondSend = ble.sendTextDone('第二段病历', timeout: const Duration(minutes: 10));

    // 等待写入第一段进入等待 DONE 状态
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(ble.status, BleConnectionStatus.sending);

    // 模拟在 sending 态下突然断连
    link.simulateDrop();

    expect(await firstSend, isFalse);
    expect(await secondSend, isFalse);
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(ble.status, BleConnectionStatus.disconnected);
    expect(ble.isConnected, isFalse);
    expect(ble.connectedName, isNull);
    expect(ble.connectedRemoteId, isNull);
    expect(events, contains('disconnected'));
    expect(events, isNot(contains('typing_finished')));
  });

  test('底层链路静默失效且写入抛错时，应探测心跳并清理幽灵连接', () async {
    final transport = _FakeBleTransport();
    final ble = BleService(transport, const Duration(seconds: 60));
    addTearDown(() async {
      ble.dispose();
      await transport.close();
    });

    expect(await ble.connectTo(device), isTrue);
    final link = transport.createdLinks.single;

    // 模拟系统尚未发出断连回调（link.isConnected 仍为 true），但写入与 RSSI 探测均已失败
    link.onWrite = (_) async => throw StateError('GATT write failed');
    link.onReadRssi = () async => throw StateError('GATT dead');

    final ok = await ble.sendText('测试幽灵断联');
    expect(ok, isFalse);
    expect(ble.status, BleConnectionStatus.disconnected);
    expect(ble.isConnected, isFalse);
    expect(link.disconnectCalls, greaterThanOrEqualTo(1));
  });

  test('空闲态连续两次 RSSI 心跳失败应自动清理幽灵连接', () async {
    final transport = _FakeBleTransport();
    final ble = BleService(transport, const Duration(milliseconds: 25));
    addTearDown(() async {
      ble.dispose();
      await transport.close();
    });

    expect(await ble.connectTo(device), isTrue);
    final link = transport.createdLinks.single;

    var failRssi = false;
    link.onReadRssi = () async {
      if (failRssi) throw StateError('timeout');
      return -52;
    };

    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(ble.isConnected, isTrue);

    failRssi = true;
    await Future<void>.delayed(const Duration(milliseconds: 120));

    expect(ble.status, BleConnectionStatus.disconnected);
    expect(ble.isConnected, isFalse);
  });

  test('系统蓝牙关闭时应立即断开并清理状态', () async {
    final transport = _FakeBleTransport();
    final ble = BleService(transport, const Duration(seconds: 60));
    addTearDown(() async {
      ble.dispose();
      await transport.close();
    });

    expect(await ble.connectTo(device), isTrue);
    final sendFuture = ble.sendTextDone('长文本');
    await Future<void>.delayed(const Duration(milliseconds: 30));

    transport.isAdapterOn = false;
    transport.adapterController.add(BluetoothAdapterState.off);

    expect(await sendFuture, isFalse);
    expect(ble.status, BleConnectionStatus.disconnected);
    expect(ble.isConnected, isFalse);
  });

  test('断连后再次连接同一设备不得命中假连接短路', () async {
    final transport = _FakeBleTransport();
    final ble = BleService(transport, const Duration(seconds: 60));
    addTearDown(() async {
      ble.dispose();
      await transport.close();
    });

    expect(await ble.connectTo(device), isTrue);
    transport.createdLinks.first.simulateDrop();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(ble.isConnected, isFalse);

    expect(await ble.connectTo(device), isTrue);
    expect(transport.createdLinks.length, 2);
    expect(ble.isConnected, isTrue);
  });

  test('connectTo 进行中被手动 disconnect 中断时不得回写为 connected', () async {
    final transport = _FakeBleTransport();
    final connectGate = Completer<_FakeBleLink?>();
    transport.onConnect = (info, _, _) => connectGate.future;

    final ble = BleService(transport, const Duration(seconds: 60));
    addTearDown(() async {
      ble.dispose();
      await transport.close();
    });

    final connectFuture = ble.connectTo(device);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(ble.status, BleConnectionStatus.connecting);

    await ble.disconnect();
    final lateLink = _FakeBleLink(device.remoteId);
    connectGate.complete(lateLink);

    expect(await connectFuture, isFalse);
    expect(ble.status, BleConnectionStatus.disconnected);
    expect(ble.isConnected, isFalse);
    expect(lateLink.disconnectCalls, 1);
  });

  test('sendCommand({CFG?}) 不触发 typing_finished，sendTextDone 触发且仅回读一次', () async {
    final transport = _FakeBleTransport();
    final ble = BleService(transport, const Duration(seconds: 60));
    addTearDown(() async {
      ble.dispose();
      await transport.close();
    });

    final events = <String>[];
    final sub = ble.events.listen(events.add);
    addTearDown(sub.cancel);

    expect(await ble.connectTo(device), isTrue);
    final link = transport.createdLinks.single;
    var cfgQueryCount = 0;
    link.onWrite = (bytes) async {
      final text = utf8.decode(bytes);
      if (text.contains('{CFG?}')) {
        cfgQueryCount++;
        link.onValue?.call(utf8.encode(
          'CFG:tap_press_ms=20.0 tap_release_ms=20.0 alt_hold_ms=2.0 alt_digit_press=2.0 alt_digit_release=2.0 alt_release_ms=2.0 ascii_gap_ms=20.0 cjk_gap_ms=2.0 numlock_auto=1 alt_ascii=1 fence_auto=1 shake_auto=0 check_interval=15\n',
        ));
      } else {
        final match = RegExp(r'\{(DONE:\d+)\}').firstMatch(text);
        if (match != null) {
          link.onValue?.call(utf8.encode('${match.group(1)}\n'));
        }
      }
    };

    final fetched = await ble.fetchTiming();
    expect(fetched, isNotNull);
    expect(cfgQueryCount, 1);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(events, isNot(contains('typing_finished')));

    expect(await ble.sendTextDone('测试'), isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(events.where((e) => e == 'typing_finished').length, 1);
  });

  test('连接设备后自动读取 {CFG?}：命中本地预设时匹配，未命中时新建“设备参数”且重连不重复创建', () async {
    final transport = _FakeBleTransport();
    final ble = BleService(transport, const Duration(seconds: 60));
    final settings = MockSettingsRepo();
    final container = ProviderContainer(
      overrides: [
        settingsRepositoryProvider.overrideWithValue(settings),
        bleServiceProvider.overrideWith((_) => ble),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await transport.close();
    });

    // 启动控制器，触发 _init()
    container.read(activeTimingControllerProvider);
    await Future<void>.delayed(const Duration(milliseconds: 30));

    // 第 1 次连接：固件返回「较快」(2.0ms) 参数，应命中内置 preset_fast
    var cfgEcho =
        'CFG:tap_press_ms=20.0 tap_release_ms=20.0 alt_hold_ms=2.0 alt_digit_press=2.0 alt_digit_release=2.0 alt_release_ms=2.0 ascii_gap_ms=20.0 cjk_gap_ms=2.0 numlock_auto=1 alt_ascii=1 fence_auto=1 shake_auto=0 check_interval=15\n';
    transport.onConnect = (info, _, onValue) async {
      final link = _FakeBleLink(info.remoteId)..onValue = onValue;
      link.onWrite = (bytes) async {
        final text = utf8.decode(bytes);
        if (text.contains('{CFG?}')) {
          onValue(utf8.encode(cfgEcho));
        }
      };
      return link;
    };

    expect(await ble.connectTo(device), isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 250));

    final fastState = container.read(activeTimingControllerProvider);
    expect(fastState.matchedPreset?.id, 'preset_fast');
    expect(container.read(timingPresetsProvider).length, kBuiltInTimingPresets.length);

    // 断连后切换固件参数为未命中的自定义值 (4.5ms)，再次连接应新建「设备参数」
    await ble.disconnect();
    cfgEcho =
        'CFG:tap_press_ms=20.0 tap_release_ms=20.0 alt_hold_ms=4.5 alt_digit_press=4.5 alt_digit_release=4.5 alt_release_ms=4.5 ascii_gap_ms=20.0 cjk_gap_ms=4.5 numlock_auto=1 alt_ascii=1 fence_auto=1 shake_auto=0 check_interval=15\n';
    expect(await ble.connectTo(device), isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 250));

    final customState = container.read(activeTimingControllerProvider);
    expect(customState.matchedPreset?.name, '设备参数');
    expect(customState.values['alt_hold_ms'], 4.5);
    final presetsAfterCreate = container.read(timingPresetsProvider);
    expect(presetsAfterCreate.length, kBuiltInTimingPresets.length + 1);

    // 相同自定义参数再次重连，必须直接命中刚才新建的「设备参数」，不能重复新建
    await ble.disconnect();
    expect(await ble.connectTo(device), isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 250));

    final reconnectState = container.read(activeTimingControllerProvider);
    expect(reconnectState.matchedPreset?.id, customState.matchedPreset?.id);
    expect(container.read(timingPresetsProvider).length, kBuiltInTimingPresets.length + 1);
  });

  test('typing_finished 自动回读硬件最新参数且不新建临时预设、不死循环', () async {
    final transport = _FakeBleTransport();
    final ble = BleService(transport, const Duration(seconds: 60));
    final settings = MockSettingsRepo();
    final container = ProviderContainer(
      overrides: [
        settingsRepositoryProvider.overrideWithValue(settings),
        bleServiceProvider.overrideWith((_) => ble),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await transport.close();
    });

    container.read(activeTimingControllerProvider);
    await Future<void>.delayed(const Duration(milliseconds: 30));

    var currentCfgEcho =
        'CFG:tap_press_ms=20.0 tap_release_ms=20.0 alt_hold_ms=3.0 alt_digit_press=3.0 alt_digit_release=3.0 alt_release_ms=3.0 ascii_gap_ms=20.0 cjk_gap_ms=3.0 numlock_auto=1 alt_ascii=1 fence_auto=1 shake_auto=0 check_interval=15\n';
    var cfgQueries = 0;

    transport.onConnect = (info, _, onValue) async {
      final link = _FakeBleLink(info.remoteId)..onValue = onValue;
      link.onWrite = (bytes) async {
        final text = utf8.decode(bytes);
        if (text.contains('{CFG?}')) {
          cfgQueries++;
          onValue(utf8.encode(currentCfgEcho));
        } else {
          final match = RegExp(r'\{(DONE:\d+)\}').firstMatch(text);
          if (match != null) {
            // 模拟输入过程中通过 {CFG:...} 动态修改了 cjk_gap_ms
            currentCfgEcho =
                'CFG:tap_press_ms=20.0 tap_release_ms=20.0 alt_hold_ms=3.0 alt_digit_press=3.0 alt_digit_release=3.0 alt_release_ms=3.0 ascii_gap_ms=20.0 cjk_gap_ms=30.0 numlock_auto=1 alt_ascii=1 fence_auto=1 shake_auto=0 check_interval=15\n';
            onValue(utf8.encode('${match.group(1)}\n'));
          }
        }
      };
      return link;
    };

    expect(await ble.connectTo(device), isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 250));
    expect(cfgQueries, 1);

    expect(await ble.sendTextDone('{CFG:cjk_gap_ms=30}测试'), isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 300));

    expect(cfgQueries, 2);
    final updatedState = container.read(activeTimingControllerProvider);
    expect(updatedState.values['cjk_gap_ms'], 30.0);
    expect(updatedState.matchedPreset, isNull);
    expect(container.read(timingPresetsProvider).length, kBuiltInTimingPresets.length);
  });

  test('sortDeviceInfos 优先置顶历史连接设备（即便改名不含键盘且信号较弱）', () {
    final sorted = BleService.sortDeviceInfos(
      const [
        BleDeviceInfo(remoteId: 'AA:AA', name: '小培键盘_111111', rssi: -40),
        BleDeviceInfo(remoteId: 'BB:BB', name: '1号诊室', rssi: -82),
        BleDeviceInfo(remoteId: 'CC:CC', name: '陌生蓝牙耳机', rssi: -30),
        BleDeviceInfo(remoteId: 'DD:DD', name: '2号诊室', rssi: -75),
      ],
      '键盘',
      knownRemoteIds: const ['dd:dd', 'BB:BB'],
    );

    expect(sorted.map((d) => d.remoteId).toList(), [
      'DD:DD', // 最近曾连接
      'BB:BB', // 次近曾连接（虽无"键盘"字样且信号弱）
      'AA:AA', // 名称含键盘
      'CC:CC', // 其他设备
    ]);
  });

  test('resetDeviceName 等待 NAME:RESET 回执并更新本地名称；renameDevice 拦截超长名', () async {
    final transport = _FakeBleTransport();
    final ble = BleService(transport, const Duration(seconds: 60));
    addTearDown(() async {
      ble.dispose();
      await transport.close();
    });

    transport.onConnect = (info, _, onValue) async {
      final link = _FakeBleLink(info.remoteId)..onValue = onValue;
      link.onWrite = (bytes) async {
        final cmd = utf8.decode(bytes);
        if (cmd.contains('{NAMERESET}')) {
          onValue(utf8.encode('NAME:RESET:小培键盘_A8F21C\n'));
        }
      };
      return link;
    };

    expect(await ble.connectTo(device), isTrue);
    expect(await ble.renameDevice('一二三四五六七八九十'), isFalse); // 30B > 27B
    final resetName = await ble.resetDeviceName();
    expect(resetName, '小培键盘_A8F21C');
    expect(ble.connectedName, '小培键盘_A8F21C');
    expect(ble.lastName, '小培键盘_A8F21C');
  });

  test('设备安全锁：CapsLock 5 次开锁 -> 重连自动无感登录 -> 未注册拦截 -> 8 次 CapsLock 物理重置', () async {
    final transport = _FakeBleTransport();
    final store = MemoryBleAuthStore(clientId: 'client_phone_a1');
    final ble = BleService(transport, const Duration(seconds: 60), store);
    addTearDown(() async {
      ble.dispose();
      await transport.close();
    });

    // 模拟固件内部安全锁状态
    var fwInit = false;
    var fwLock = false;
    var fwAuthed = true;
    var fwSalt = '';
    var fwPinHash = '';
    var fwNonce = '1122334455667788';
    final fwKeys = <String, String>{};
    const fwChipId = 'A8F21C';

    transport.onConnect = (info, _, onValue) async {
      fwAuthed = !fwLock;
      fwNonce = '1122334455667788';
      final link = _FakeBleLink(info.remoteId)..onValue = onValue;
      var rxAccum = '';
      link.onWrite = (bytes) async {
        rxAccum += utf8.decode(bytes);
        while (rxAccum.contains('{') && rxAccum.contains('}')) {
          final s = rxAccum.indexOf('{');
          final e = rxAccum.indexOf('}', s);
          if (e < 0) break;
          final token = rxAccum.substring(s, e + 1);
          rxAccum = rxAccum.substring(e + 1);

          if (token == '{CFG?}') {
            if (fwLock && !fwAuthed) {
              onValue(utf8.encode('AUTH:REQUIRED\n'));
            } else {
              onValue(utf8.encode(
                'CFG:tap_press_ms=20.0 tap_release_ms=20.0 alt_hold_ms=3.0 alt_digit_press=3.0 '
                'alt_digit_release=3.0 alt_release_ms=3.0 ascii_gap_ms=20.0 cjk_gap_ms=3.0 '
                'numlock_auto=1 alt_ascii=1 fence_auto=1 shake_auto=0 check_interval=15 input_mode=0\n',
              ));
            }
          } else if (token == '{AUTH?}') {
            onValue(utf8.encode(
              'AUTH:STATUS:lock=${fwLock ? 1 : 0},init=${fwInit ? 1 : 0},authed=${fwAuthed ? 1 : 0},'
              'id=$fwChipId,salt=$fwSalt,nonce=$fwNonce,count=${fwKeys.length},max=8\n',
            ));
          } else if (token.startsWith('{AUTH:SETUP_START:')) {
            final parts = token.substring(18, token.length - 1).split(':');
            fwSalt = parts[0];
            fwPinHash = parts[1];
            final cid = parts[2];
            onValue(utf8.encode('AUTH:VERIFY:START:5\n'));
            for (var step = 1; step <= 5; step++) {
              onValue(utf8.encode('AUTH:VERIFY:PROGRESS:$step/5\n'));
            }
            fwInit = true;
            fwLock = true;
            fwAuthed = true;
            const devKey = 'aabbccddeeff00112233445566778899';
            fwKeys[cid] = devKey;
            onValue(utf8.encode('AUTH:OK:SETUP:$devKey\n'));
          } else if (token.startsWith('{AUTH:LOGIN:')) {
            final parts = token.substring(12, token.length - 1).split(':');
            final cid = parts[0];
            final proof = parts[1];
            final stored = fwKeys[cid];
            if (stored != null && computeChallengeProof(stored, fwNonce) == proof) {
              fwAuthed = true;
              onValue(utf8.encode('AUTH:OK:LOGIN\n'));
            } else {
              onValue(utf8.encode('AUTH:ERR:INVALID_KEY\n'));
            }
          } else if (token.startsWith('{AUTH:DISABLE:')) {
            final proof = token.substring(14, token.length - 1);
            if (computeChallengeProof(fwPinHash, fwNonce) == proof) {
              fwLock = false;
              fwAuthed = true;
              onValue(utf8.encode('AUTH:OK:DISABLE\n'));
            } else {
              onValue(utf8.encode('AUTH:ERR:BAD_PIN:0\n'));
            }
          } else if (token.startsWith('{AUTH:ENABLE:')) {
            final proof = token.substring(13, token.length - 1);
            if (computeChallengeProof(fwPinHash, fwNonce) == proof) {
              fwLock = true;
              fwAuthed = true;
              onValue(utf8.encode('AUTH:OK:ENABLE\n'));
            } else {
              onValue(utf8.encode('AUTH:ERR:BAD_PIN:0\n'));
            }
          } else if (token == '{AUTH:RESET_START}') {
            onValue(utf8.encode('AUTH:VERIFY:START:8\n'));
            for (var step = 1; step <= 8; step++) {
              onValue(utf8.encode('AUTH:VERIFY:PROGRESS:$step/8\n'));
            }
            fwInit = false;
            fwLock = false;
            fwAuthed = true;
            fwSalt = '';
            fwPinHash = '';
            fwKeys.clear();
            onValue(utf8.encode('AUTH:OK:WIPE\n'));
          }
        }
      };
      return link;
    };

    // 1. 首次开启安全锁并跟踪 CapsLock 5 次进度
    expect(await ble.connectTo(device), isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(ble.isAuthSupported, isTrue);
    expect(ble.isAuthLocked, isFalse);

    final progressSteps = <int>[];
    final progSub = ble.verifyProgressStream.listen((p) {
      if (p != null) progressSteps.add(p.current);
    });
    final setupRes = await ble.startSetupLockWithCapsVerify('Pass1234', label: '测试机');
    await progSub.cancel();
    expect(setupRes.ok, isTrue);
    expect(progressSteps, containsAllInOrder([0, 1, 2, 3, 4, 5]));
    expect(await store.getDeviceKey(fwChipId), isNotNull);

    // 2. 断开重连，验证已注册设备自动无感解锁
    await ble.disconnect();
    expect(await ble.connectTo(device), isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(ble.isAuthLocked, isFalse);

    // 3. 关开关保留密码与设备 -> 再开开关无需重注册
    expect((await ble.disableLockWithPin('Pass1234')).ok, isTrue);
    expect(ble.authStatus?.lockEnabled, isFalse);
    expect(ble.authStatus?.initialized, isTrue);
    expect(fwKeys.isNotEmpty, isTrue);
    expect((await ble.enableLockWithPin('Pass1234')).ok, isTrue);
    expect(ble.authStatus?.lockEnabled, isTrue);

    // 4. 清除本机密钥模拟陌生新手机重连 -> 被锁定拦截 sendText -> 8 次 CapsLock 物理重置
    await store.removeDeviceKey(fwChipId);
    await ble.disconnect();
    expect(await ble.connectTo(device), isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(ble.isAuthLocked, isTrue);
    expect(await ble.sendText('非法输入'), isFalse);

    final resetRes = await ble.startPhysicalResetWithCapsVerify();
    expect(resetRes.ok, isTrue);
    expect(ble.isAuthLocked, isFalse);
    expect(ble.authStatus?.initialized, isFalse);
  });

  test('ActiveTimingController.setInputMode 独立持久化且切速度预设不覆盖编码模式', () async {
    final transport = _FakeBleTransport();
    final ble = BleService(transport, const Duration(seconds: 60));
    final settings = MockSettingsRepo();
    final container = ProviderContainer(
      overrides: [
        settingsRepositoryProvider.overrideWithValue(settings),
        bleServiceProvider.overrideWith((_) => ble),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await transport.close();
    });

    final sent = <String>[];
    transport.onConnect = (info, _, onValue) async {
      final link = _FakeBleLink(info.remoteId)..onValue = onValue;
      link.onWrite = (bytes) async {
        sent.add(utf8.decode(bytes));
      };
      return link;
    };

    container.read(activeTimingControllerProvider);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(await ble.connectTo(device), isTrue);

    await container
        .read(activeTimingControllerProvider.notifier)
        .setInputMode(KeyboardInputMode.linuxUnicode);
    expect(container.read(activeTimingControllerProvider).inputMode, KeyboardInputMode.linuxUnicode);
    expect(sent.join(), contains('{CFG:input_mode=3}'));

    // 切换速度预设后，inputMode 仍保持 Linux/信创，不被覆盖
    await container
        .read(activeTimingControllerProvider.notifier)
        .applyPreset(kBuiltInTimingPresets.first);
    expect(container.read(activeTimingControllerProvider).inputMode, KeyboardInputMode.linuxUnicode);
  });

  test('旧版固件（CFG 不含 input_mode）连接、回读参数与手动查询安全锁均绝不发送 {AUTH?}', () async {
    final transport = _FakeBleTransport();
    final ble = BleService(transport, const Duration(seconds: 60));
    final settings = MockSettingsRepo();
    final container = ProviderContainer(
      overrides: [
        settingsRepositoryProvider.overrideWithValue(settings),
        bleServiceProvider.overrideWith((_) => ble),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await transport.close();
    });

    final written = <String>[];
    var cfgQueries = 0;
    transport.onConnect = (info, _, onValue) async {
      final link = _FakeBleLink(info.remoteId)..onValue = onValue;
      link.onWrite = (bytes) async {
        final text = utf8.decode(bytes);
        written.add(text);
        if (text.contains('{CFG?}')) {
          cfgQueries++;
          // 旧版固件只回传到 check_interval，不含 input_mode=
          onValue(utf8.encode(
            'CFG:tap_press_ms=20.0 tap_release_ms=20.0 alt_hold_ms=2.0 alt_digit_press=2.0 '
            'alt_digit_release=2.0 alt_release_ms=2.0 ascii_gap_ms=20.0 cjk_gap_ms=2.0 '
            'numlock_auto=1 alt_ascii=1 fence_auto=1 shake_auto=0 check_interval=15\n',
          ));
        }
      };
      return link;
    };

    container.read(activeTimingControllerProvider);
    await Future<void>.delayed(const Duration(milliseconds: 30));

    expect(await ble.connectTo(device), isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 250));

    // 手动再次查询安全锁状态，也绝不能发 {AUTH?}
    final authStatus = await ble.queryAuthStatus();
    expect(authStatus?.supported, isFalse);
    expect(ble.isAuthSupported, isFalse);
    expect(ble.isAuthLocked, isFalse);

    // 建连仅发 1 次 {CFG?}，且全程 0 次发送任何 AUTH 指令
    expect(cfgQueries, 1);
    expect(written.join(), isNot(contains('{AUTH')));
    expect(container.read(activeTimingControllerProvider).matchedPreset?.id, 'preset_fast');
  });

  test('新版已上锁固件：已注册设备建连收到 AUTH:REQUIRED 后静默无感解锁，不误发 auth_required', () async {
    final transport = _FakeBleTransport();
    const chipId = 'B1C2D3';
    const devKey = '00112233445566778899aabbccddeeff';
    const nonce = 'fedcba9876543210';
    final store = MemoryBleAuthStore(clientId: 'client_reg_1');
    await store.saveDeviceKey(chipId, devKey);
    final ble = BleService(transport, const Duration(seconds: 60), store);
    addTearDown(() async {
      ble.dispose();
      await transport.close();
    });

    final events = <String>[];
    final sub = ble.events.listen(events.add);
    addTearDown(sub.cancel);

    var fwAuthed = false;
    transport.onConnect = (info, _, onValue) async {
      fwAuthed = false;
      final link = _FakeBleLink(info.remoteId)..onValue = onValue;
      link.onWrite = (bytes) async {
        final text = utf8.decode(bytes);
        if (text.contains('{CFG?}')) {
          if (!fwAuthed) {
            onValue(utf8.encode('AUTH:REQUIRED\n'));
          } else {
            onValue(utf8.encode(
              'CFG:tap_press_ms=20.0 tap_release_ms=20.0 alt_hold_ms=3.0 alt_digit_press=3.0 '
              'alt_digit_release=3.0 alt_release_ms=3.0 ascii_gap_ms=20.0 cjk_gap_ms=3.0 '
              'numlock_auto=1 alt_ascii=1 fence_auto=1 shake_auto=0 check_interval=15 input_mode=6\n',
            ));
          }
        } else if (text.contains('{AUTH?}')) {
          onValue(utf8.encode(
            'AUTH:STATUS:lock=1,init=1,authed=${fwAuthed ? 1 : 0},id=$chipId,salt=abcd,nonce=$nonce,count=1,max=8\n',
          ));
        } else if (text.contains('{AUTH:LOGIN:')) {
          fwAuthed = true;
          onValue(utf8.encode('AUTH:OK:LOGIN\n'));
        }
      };
      return link;
    };

    expect(await ble.connectTo(device), isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 120));

    expect(ble.isAuthSupported, isTrue);
    expect(ble.isAuthLocked, isFalse);
    expect(events, contains('auth_unlocked'));
    expect(events, isNot(contains('auth_required')));
  });
}
