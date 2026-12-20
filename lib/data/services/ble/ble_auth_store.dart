import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'ble_auth_protocol.dart';

/// 本机 BLE 安全锁凭据存储抽象（便于单元测试替换内存实现）。
abstract interface class BleAuthKeyStore {
  Future<String> getOrCreateClientId();
  String defaultDeviceLabel();
  Future<String?> getDeviceKey(String chipId);
  Future<void> saveDeviceKey(String chipId, String deviceKeyHex);
  Future<void> removeDeviceKey(String chipId);
}

class SecureBleAuthStore implements BleAuthKeyStore {
  static const _kClientIdKey = 'ble_auth_client_id';
  static const _kDeviceKeysMapKey = 'ble_auth_device_keys_v1';

  final FlutterSecureStorage _storage;
  String? _cachedClientId;

  SecureBleAuthStore(this._storage);

  @override
  Future<String> getOrCreateClientId() async {
    if (_cachedClientId != null && _cachedClientId!.isNotEmpty) {
      return _cachedClientId!;
    }
    final existing = await _storage.read(key: _kClientIdKey);
    if (existing != null && existing.trim().length >= 8) {
      _cachedClientId = existing.trim();
      return _cachedClientId!;
    }
    final generated = generateRandomHex(8);
    await _storage.write(key: _kClientIdKey, value: generated);
    _cachedClientId = generated;
    return generated;
  }

  @override
  String defaultDeviceLabel() {
    if (kIsWeb) return 'Web 浏览器';
    try {
      if (Platform.isAndroid) return 'Android 手机';
      if (Platform.isIOS) return 'iPhone / iPad';
      if (Platform.isMacOS) return 'Mac 电脑';
      if (Platform.isWindows) return 'Windows 电脑';
      if (Platform.isLinux) return 'Linux 设备';
    } catch (_) {}
    return '本机设备';
  }

  Future<Map<String, String>> _readKeyMap() async {
    final raw = await _storage.read(key: _kDeviceKeysMapKey);
    if (raw == null || raw.isEmpty) return <String, String>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return decoded.map((k, v) => MapEntry(k.toString(), v.toString()));
      }
    } catch (_) {}
    return <String, String>{};
  }

  @override
  Future<String?> getDeviceKey(String chipId) async {
    if (chipId.isEmpty) return null;
    final map = await _readKeyMap();
    return map[chipId.toUpperCase()];
  }

  @override
  Future<void> saveDeviceKey(String chipId, String deviceKeyHex) async {
    if (chipId.isEmpty || deviceKeyHex.isEmpty) return;
    final map = await _readKeyMap();
    map[chipId.toUpperCase()] = deviceKeyHex.toLowerCase();
    await _storage.write(key: _kDeviceKeysMapKey, value: jsonEncode(map));
  }

  @override
  Future<void> removeDeviceKey(String chipId) async {
    if (chipId.isEmpty) return;
    final map = await _readKeyMap();
    if (map.remove(chipId.toUpperCase()) != null) {
      await _storage.write(key: _kDeviceKeysMapKey, value: jsonEncode(map));
    }
  }
}

/// 纯内存实现（供默认无存储构造或单元测试使用）。
class MemoryBleAuthStore implements BleAuthKeyStore {
  final String _clientId;
  final Map<String, String> _keys = {};

  MemoryBleAuthStore({String? clientId})
      : _clientId = clientId ?? generateRandomHex(8);

  @override
  Future<String> getOrCreateClientId() async => _clientId;

  @override
  String defaultDeviceLabel() => '本机设备';

  @override
  Future<String?> getDeviceKey(String chipId) async =>
      _keys[chipId.toUpperCase()];

  @override
  Future<void> saveDeviceKey(String chipId, String deviceKeyHex) async {
    if (chipId.isEmpty) return;
    _keys[chipId.toUpperCase()] = deviceKeyHex.toLowerCase();
  }

  @override
  Future<void> removeDeviceKey(String chipId) async {
    _keys.remove(chipId.toUpperCase());
  }
}
