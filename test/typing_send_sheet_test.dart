import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:peipal/data/repositories/template_repository.dart';
import 'package:peipal/data/services/ble/ble_service.dart';
import 'package:peipal/data/services/ble/timing_params.dart';
import 'package:peipal/domain/models/message.dart';
import 'package:peipal/domain/models/template.dart';
import 'package:peipal/domain/models/typing_profile.dart';
import 'package:peipal/presentation/pages/chat/typing_send_sheet.dart';
import 'package:peipal/presentation/widgets/ble/speed_preset_selector.dart';
import 'package:peipal/providers/providers.dart';

import 'tutorial_test.dart' show MockSettingsRepo;

class _FakeTemplateRepo extends TemplateRepository {
  final Template template;
  _FakeTemplateRepo(this.template);

  @override
  Future<Template?> getById(String id) async => template;
}

class _FakeBleService extends BleService {
  final List<String> commands = [];

  @override
  bool get isConnected => true;

  @override
  Future<bool> sendCommand(String cmd, {bool silentStatus = false}) async {
    commands.add(cmd);
    return true;
  }
}

void main() {
  testWidgets(
    'shows speed & encoding options with hint only in Bluetooth flat mode and hides in profile/QR modes',
    (tester) async {
      tester.view.physicalSize = const Size(360, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final template = Template(
        id: 'tpl-1',
        name: '门诊病历',
        slots: [
          TemplateSlot(key: 'chief', label: '主诉', type: SlotType.text),
          TemplateSlot(key: 'history', label: '现病史', type: SlotType.multiline),
        ],
        typingProfiles: [TypingProfile(name: '默认方案')],
      );
      final message = Message(
        patientId: 'p-1',
        sender: MessageSender.system,
        type: MessageType.generatedRecord,
        templateId: 'tpl-1',
        recordJson: jsonEncode({'chief': '发热3天', 'history': '无明显诱因发热'}),
      );

      final fakeBle = _FakeBleService();
      final container = ProviderContainer(
        overrides: [
          settingsRepositoryProvider.overrideWithValue(MockSettingsRepo()),
          templateRepositoryProvider.overrideWithValue(_FakeTemplateRepo(template)),
          bleServiceProvider.overrideWith((ref) => fakeBle),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            home: Scaffold(body: TypingSendSheet(message: message)),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 默认「按字段平铺展开」应显示速度、编码及提示
      expect(find.byKey(const ValueKey('direct-input-options-card')), findsOneWidget);
      expect(find.text('输入速度'), findsOneWidget);
      expect(find.text('输入编码'), findsOneWidget);
      expect(find.textContaining('微软拼音 vuc'), findsOneWidget);

      // 展开速度方格零溢出
      await tester.tap(find.byKey(const ValueKey('direct-speed-toggle')));
      await tester.pumpAndSettle();
      expect(find.byType(SpeedPresetSquareGrid), findsOneWidget);
      expect(tester.takeException(), isNull);

      // 点击「输入编码」切换至微软拼音 vuc，提示与编码同步更新
      await tester.tap(find.byKey(const ValueKey('direct-input-mode-row')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('微软拼音 V 模式 (vuc Unicode)'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 3));
      expect(
        container.read(activeTimingControllerProvider).inputMode,
        KeyboardInputMode.winMspyVuc,
      );
      expect(find.text('微软拼音 vuc'), findsOneWidget);
      expect(find.textContaining('需微软拼音中文全拼'), findsOneWidget);

      // 切到「按照输入方案录入」后，速度与编码区隐藏
      await tester.tap(find.text('按照输入方案录入'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('direct-input-options-card')), findsNothing);
      expect(tester.takeException(), isNull);

      // 扫码模式下不显示蓝牙速度/编码区
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            home: Scaffold(body: TypingSendSheet(message: message, isQrMode: true)),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('direct-input-options-card')), findsNothing);
    },
  );
}
