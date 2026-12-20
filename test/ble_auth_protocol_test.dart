import 'package:flutter_test/flutter_test.dart';
import 'package:peipal/data/services/ble/ble_auth_protocol.dart';
import 'package:peipal/data/services/ble/timing_params.dart';

void main() {
  group('validateBleDeviceName', () {
    test('accepts valid names up to 27 UTF-8 bytes (9 CJK chars)', () {
      expect(validateBleDeviceName('1号诊室键盘'), isNull);
      expect(validateBleDeviceName('小培键盘_A8F21C'), isNull);
      expect(validateBleDeviceName('一二三四五六七八九'), isNull); // 27 bytes
      expect(validateBleDeviceName('a' * 27), isNull);
    });

    test('rejects names exceeding 27 UTF-8 bytes or containing braces/newlines', () {
      expect(validateBleDeviceName(''), isNotNull);
      expect(validateBleDeviceName('   '), isNotNull);
      expect(validateBleDeviceName('一二三四五六七八九十'), isNotNull); // 30 bytes
      expect(validateBleDeviceName('a' * 28), isNotNull);
      expect(validateBleDeviceName('诊室{1}'), isNotNull);
      expect(validateBleDeviceName('诊室}1'), isNotNull);
      expect(validateBleDeviceName('诊室\n1'), isNotNull);
    });
  });

  group('validateAuthPassword', () {
    test('accepts 4..16 alphanumeric characters only', () {
      expect(validateAuthPassword('1234'), isNull);
      expect(validateAuthPassword('Abc12345'), isNull);
      expect(validateAuthPassword('a1B2c3D4e5F6g7H8'), isNull);
    });

    test('rejects too short, too long, or non-alphanumeric passwords', () {
      expect(validateAuthPassword('123'), isNotNull);
      expect(validateAuthPassword('a' * 17), isNotNull);
      expect(validateAuthPassword('abc 123'), isNotNull);
      expect(validateAuthPassword('abc-123'), isNotNull);
      expect(validateAuthPassword('密码1234'), isNotNull);
    });
  });

  group('auth protocol parsing and challenge-response', () {
    test('computes deterministic SHA-256 pinHash and challenge proof', () {
      final pinHash = computePinHash('0123456789abcdef', 'Ab12');
      expect(pinHash.length, 64);
      final proof = computeChallengeProof(pinHash, 'fedcba9876543210');
      expect(proof.length, 64);
      expect(
        computeChallengeProof(pinHash.toUpperCase(), 'FEDCBA9876543210'),
        proof,
      );
    });

    test('parses AUTH:STATUS, VERIFY, DEV, ERR lines accurately', () {
      final status = parseAuthStatusLine(
        'AUTH:STATUS:lock=1,init=1,authed=0,id=A8F21C,salt=0123456789abcdef,nonce=fedcba9876543210,count=2,max=8',
      );
      expect(status, isNotNull);
      expect(status!.supported, isTrue);
      expect(status.lockEnabled, isTrue);
      expect(status.initialized, isTrue);
      expect(status.authed, isFalse);
      expect(status.isLocked, isTrue);
      expect(status.chipId, 'A8F21C');
      expect(status.salt, '0123456789abcdef');
      expect(status.nonce, 'fedcba9876543210');
      expect(status.deviceCount, 2);
      expect(status.maxDevices, 8);

      expect(parseAuthVerifyStartLine('AUTH:VERIFY:START:5'), 5);
      expect(parseAuthVerifyProgressLine('AUTH:VERIFY:PROGRESS:3/5'), (3, 5));
      expect(parseAuthErrorLine('AUTH:ERR:BAD_PIN:30'), ('BAD_PIN', 30));
      expect(parseAuthErrorLine('AUTH:ERR:NO_HOST_LED'), ('NO_HOST_LED', 0));

      final dev = parseAuthDeviceLine('AUTH:DEV:11223344aabbccdd:我的手机');
      expect(dev, isNotNull);
      expect(dev!.clientId, '11223344aabbccdd');
      expect(dev.label, '我的手机');
    });
  });

  group('KeyboardInputMode parsing and preset decoupling', () {
    test('parses all 8 input_mode values (including vuc/vgb) without affecting timing preset match', () {
      expect(KeyboardInputMode.values.length, 8);
      for (final mode in KeyboardInputMode.values) {
        final cfgLine =
            'CFG:tap_press_ms=20.0 tap_release_ms=20.0 alt_hold_ms=3.0 alt_digit_press=3.0 '
            'alt_digit_release=3.0 alt_release_ms=3.0 cjk_gap_ms=3.0 ascii_gap_ms=20.0 '
            'numlock_auto=1 alt_ascii=1 fence_auto=1 shake_auto=0 check_interval=15 '
            'input_mode=${mode.code}';
        expect(parseInputModeFromCfgEcho(cfgLine), mode);
        final parsedTiming = parseCfgEcho(cfgLine);
        expect(parsedTiming, isNotNull);
        expect(parsedTiming!.containsKey('input_mode'), isFalse);
      }
      expect(buildInputModeCfg(KeyboardInputMode.linuxUnicode), '{CFG:input_mode=3}');
      expect(buildInputModeCfg(KeyboardInputMode.winMspyVuc), '{CFG:input_mode=6}');
      expect(buildInputModeCfg(KeyboardInputMode.winMspyVgb), '{CFG:input_mode=7}');
      expect(parseInputModeFromCfgEcho('CFG:alt_hold_ms=3.0'), isNull);
    });
  });
}
