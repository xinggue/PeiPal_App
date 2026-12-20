import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

/// 固件端设备名称 UTF-8 字节上限（保证 ScanResponse <= 31 字节）。
const int kBleDeviceNameMaxBytes = 27;

/// 管理密码长度范围（字母 + 数字）。
const int kBleAuthPinMinLength = 4;
const int kBleAuthPinMaxLength = 16;

final RegExp _kAuthPinRegExp = RegExp(r'^[A-Za-z0-9]{4,16}$');

/// 校验蓝牙键盘自定义名称（按 UTF-8 字节数计，禁止协议花括号与换行）。
String? validateBleDeviceName(String raw) {
  final name = raw.trim();
  if (name.isEmpty) return '名称不能为空';
  if (name.contains('{') ||
      name.contains('}') ||
      name.contains('\r') ||
      name.contains('\n')) {
    return '名称不能包含花括号或换行符';
  }
  final byteLen = utf8.encode(name).length;
  if (byteLen > kBleDeviceNameMaxBytes) {
    return '名称超过 $kBleDeviceNameMaxBytes 字节限制（当前 $byteLen 字节）';
  }
  return null;
}

/// 校验管理密码（4~16 位字母加数字）。
String? validateAuthPassword(String raw) {
  if (raw.length < kBleAuthPinMinLength || raw.length > kBleAuthPinMaxLength) {
    return '密码长度需为 $kBleAuthPinMinLength~$kBleAuthPinMaxLength 位';
  }
  if (!_kAuthPinRegExp.hasMatch(raw)) {
    return '密码仅支持英文字母和数字';
  }
  return null;
}

/// 清洗设备备注标签，过滤协议分隔符并裁剪至 UTF-8 <= 24 字节。
String sanitizeAuthLabel(String raw) {
  final cleaned = raw
      .trim()
      .replaceAll(RegExp(r'[:,\{\}\r\n]'), '');
  if (cleaned.isEmpty) return '本机设备';
  final bytes = utf8.encode(cleaned);
  if (bytes.length <= 24) return cleaned;
  final buf = StringBuffer();
  var used = 0;
  for (final rune in cleaned.runes) {
    final ch = String.fromCharCode(rune);
    final len = utf8.encode(ch).length;
    if (used + len > 24) break;
    buf.write(ch);
    used += len;
  }
  final res = buf.toString();
  return res.isEmpty ? '本机设备' : res;
}

String sha256Hex(String input) =>
    sha256.convert(utf8.encode(input)).toString();

String computePinHash(String saltHex, String pin) =>
    sha256Hex('${saltHex.toLowerCase()}:$pin');

String computeChallengeProof(String secretHex, String nonceHex) =>
    sha256Hex('${secretHex.toLowerCase()}:${nonceHex.toLowerCase()}');

String generateRandomHex(int byteLen, [Random? random]) {
  final rng = random ?? Random.secure();
  final buf = StringBuffer();
  for (var i = 0; i < byteLen; i++) {
    buf.write(rng.nextInt(256).toRadixString(16).padLeft(2, '0'));
  }
  return buf.toString();
}

/// 固件返回的鉴权状态快照。
class BleAuthStatus {
  final bool supported;
  final bool lockEnabled;
  final bool initialized;
  final bool authed;
  final String chipId;
  final String salt;
  final String nonce;
  final int deviceCount;
  final int maxDevices;

  const BleAuthStatus({
    required this.supported,
    required this.lockEnabled,
    required this.initialized,
    required this.authed,
    required this.chipId,
    required this.salt,
    required this.nonce,
    required this.deviceCount,
    required this.maxDevices,
  });

  const BleAuthStatus.unsupported()
      : supported = false,
        lockEnabled = false,
        initialized = false,
        authed = true,
        chipId = '',
        salt = '',
        nonce = '',
        deviceCount = 0,
        maxDevices = 0;

  bool get isLocked => supported && lockEnabled && !authed;

  BleAuthStatus copyWith({
    bool? supported,
    bool? lockEnabled,
    bool? initialized,
    bool? authed,
    String? chipId,
    String? salt,
    String? nonce,
    int? deviceCount,
    int? maxDevices,
  }) =>
      BleAuthStatus(
        supported: supported ?? this.supported,
        lockEnabled: lockEnabled ?? this.lockEnabled,
        initialized: initialized ?? this.initialized,
        authed: authed ?? this.authed,
        chipId: chipId ?? this.chipId,
        salt: salt ?? this.salt,
        nonce: nonce ?? this.nonce,
        deviceCount: deviceCount ?? this.deviceCount,
        maxDevices: maxDevices ?? this.maxDevices,
      );
}

class BleAuthorizedDevice {
  final String clientId;
  final String label;

  const BleAuthorizedDevice({
    required this.clientId,
    required this.label,
  });
}

class BleAuthVerifyProgress {
  final int current;
  final int total;
  final bool isReset;

  const BleAuthVerifyProgress({
    required this.current,
    required this.total,
    this.isReset = false,
  });
}

class BleAuthResult {
  final bool ok;
  final String? errorCode;
  final int retryAfterSeconds;
  final String? deviceKey;
  final String message;

  const BleAuthResult({
    required this.ok,
    this.errorCode,
    this.retryAfterSeconds = 0,
    this.deviceKey,
    this.message = '',
  });

  factory BleAuthResult.success({String? deviceKey, String message = ''}) =>
      BleAuthResult(ok: true, deviceKey: deviceKey, message: message);

  factory BleAuthResult.fail(
    String errorCode, {
    int retryAfterSeconds = 0,
    String? message,
  }) =>
      BleAuthResult(
        ok: false,
        errorCode: errorCode,
        retryAfterSeconds: retryAfterSeconds,
        message: message ?? describeAuthError(errorCode, retryAfterSeconds),
      );
}

String describeAuthError(String code, [int retryAfterSeconds = 0]) {
  switch (code) {
    case 'BAD_PIN':
      if (retryAfterSeconds > 0) {
        return '管理密码错误次数过多，请 $retryAfterSeconds 秒后重试';
      }
      return '管理密码错误';
    case 'LOCKED':
      return '验证已锁定，请 $retryAfterSeconds 秒后重试';
    case 'COOLDOWN':
      return '操作过于频繁，请 $retryAfterSeconds 秒后再试';
    case 'NO_HOST_LED':
      return '未检测到电脑键盘连接，请先将键盘插入电脑 USB';
    case 'VERIFY_TIMEOUT':
      return 'CapsLock 物理确认超时，已取消';
    case 'CANCELLED':
      return '已取消物理确认';
    case 'FULL':
      return '已注册设备数已达上限，请先移除旧设备';
    case 'ALREADY_INIT':
      return '设备已初始化密码，请直接输入密码操作';
    case 'NOT_INIT':
      return '设备尚未初始化安全锁';
    case 'INVALID_KEY':
      return '本机授权已失效，请重新输入管理密码注册';
    case 'REQUIRED':
      return '设备已锁定，请先完成密码验证';
    case 'NOT_FOUND':
      return '未找到对应设备';
    case 'TIMEOUT':
      return '设备响应超时';
    case 'DISCONNECTED':
      return '蓝牙未连接';
    default:
      return '操作失败 ($code)';
  }
}

/// 解析 `AUTH:STATUS:lock=...,init=...,authed=...,id=...,salt=...,nonce=...,count=...,max=...`
BleAuthStatus? parseAuthStatusLine(String line) {
  const prefix = 'AUTH:STATUS:';
  if (!line.startsWith(prefix)) return null;
  final body = line.substring(prefix.length).trim();
  if (body.isEmpty) return null;

  final kv = <String, String>{};
  for (final part in body.split(',')) {
    final eq = part.indexOf('=');
    if (eq <= 0) continue;
    kv[part.substring(0, eq).trim().toLowerCase()] =
        part.substring(eq + 1).trim();
  }
  if (!kv.containsKey('lock') || !kv.containsKey('nonce')) return null;

  return BleAuthStatus(
    supported: true,
    lockEnabled: kv['lock'] == '1',
    initialized: kv['init'] == '1',
    authed: kv['authed'] == '1',
    chipId: kv['id'] ?? '',
    salt: kv['salt'] ?? '',
    nonce: kv['nonce'] ?? '',
    deviceCount: int.tryParse(kv['count'] ?? '0') ?? 0,
    maxDevices: int.tryParse(kv['max'] ?? '8') ?? 8,
  );
}

/// 解析 `AUTH:DEV:<client_id>:<label>`
BleAuthorizedDevice? parseAuthDeviceLine(String line) {
  const prefix = 'AUTH:DEV:';
  if (!line.startsWith(prefix)) return null;
  final rest = line.substring(prefix.length);
  final colon = rest.indexOf(':');
  if (colon <= 0) return null;
  return BleAuthorizedDevice(
    clientId: rest.substring(0, colon).trim(),
    label: rest.substring(colon + 1).trim(),
  );
}

/// 解析 `AUTH:VERIFY:START:<total>`
int? parseAuthVerifyStartLine(String line) {
  const prefix = 'AUTH:VERIFY:START:';
  if (!line.startsWith(prefix)) return null;
  return int.tryParse(line.substring(prefix.length).trim());
}

/// 解析 `AUTH:VERIFY:PROGRESS:<cur>/<total>`
(int, int)? parseAuthVerifyProgressLine(String line) {
  const prefix = 'AUTH:VERIFY:PROGRESS:';
  if (!line.startsWith(prefix)) return null;
  final body = line.substring(prefix.length).trim();
  final slash = body.indexOf('/');
  if (slash <= 0) return null;
  final cur = int.tryParse(body.substring(0, slash));
  final total = int.tryParse(body.substring(slash + 1));
  if (cur == null || total == null) return null;
  return (cur, total);
}

/// 解析 `AUTH:ERR:<CODE>` 或 `AUTH:ERR:<CODE>:<seconds>`
(String, int)? parseAuthErrorLine(String line) {
  const prefix = 'AUTH:ERR:';
  if (!line.startsWith(prefix)) return null;
  final body = line.substring(prefix.length).trim();
  if (body.isEmpty) return null;
  final colon = body.indexOf(':');
  if (colon < 0) return (body, 0);
  final code = body.substring(0, colon).trim();
  final sec = int.tryParse(body.substring(colon + 1).trim()) ?? 0;
  return (code, sec);
}

// ---- 指令构造器 ----

String buildAuthSetupStartCmd({
  required String saltHex,
  required String pinHashHex,
  required String clientId,
  required String label,
}) =>
    '{AUTH:SETUP_START:$saltHex:$pinHashHex:$clientId:${sanitizeAuthLabel(label)}}';

String buildAuthLoginCmd({
  required String clientId,
  required String proofHex,
}) =>
    '{AUTH:LOGIN:$clientId:$proofHex}';

String buildAuthRegCmd({
  required String clientId,
  required String proofHex,
  required String label,
}) =>
    '{AUTH:REG:$clientId:$proofHex:${sanitizeAuthLabel(label)}}';

String buildAuthEnableCmd(String proofHex) => '{AUTH:ENABLE:$proofHex}';

String buildAuthDisableCmd(String proofHex) => '{AUTH:DISABLE:$proofHex}';

String buildAuthWipeCmd(String proofHex) => '{AUTH:WIPE:$proofHex}';

String buildAuthDelCmd({
  required String clientId,
  required String proofHex,
}) =>
    '{AUTH:DEL:$clientId:$proofHex}';

String buildAuthPasswdCmd({
  required String oldProofHex,
  required String newSaltHex,
  required String newPinHashHex,
}) =>
    '{AUTH:PASSWD:$oldProofHex:$newSaltHex:$newPinHashHex}';
