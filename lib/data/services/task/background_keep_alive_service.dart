import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../logging/app_log_service.dart';

class BackgroundPermissionStatus {
  final bool notificationsEnabled;
  final bool batteryOptimizationIgnored;
  final bool supportsBatteryOptimization;

  const BackgroundPermissionStatus({
    required this.notificationsEnabled,
    required this.batteryOptimizationIgnored,
    required this.supportsBatteryOptimization,
  });

  static const unsupported = BackgroundPermissionStatus(
    notificationsEnabled: true,
    batteryOptimizationIgnored: true,
    supportsBatteryOptimization: false,
  );
}

/// 跨平台后台任务保活与本地通知原生桥接：
/// - Android: 前台服务常驻进度通知 + 后台完成通知 + 电池优化白名单引导
/// - iOS: UIApplication.beginBackgroundTask 宽限期 + UNUserNotificationCenter 完成通知
/// - macOS / Windows / Web: 安全 No-op
class BackgroundKeepAliveService {
  BackgroundKeepAliveService._();

  static final BackgroundKeepAliveService instance =
      BackgroundKeepAliveService._();

  static const MethodChannel _channel =
      MethodChannel('com.xinggue.docmasterPei/background_task');

  bool get isSupportedPlatform {
    if (kIsWeb) return false;
    return Platform.isAndroid || Platform.isIOS;
  }

  bool get isAndroid => !kIsWeb && Platform.isAndroid;
  bool get isIOS => !kIsWeb && Platform.isIOS;

  Future<void> startKeepAlive({
    required String title,
    required String body,
  }) async {
    if (!isSupportedPlatform) return;
    try {
      await _channel.invokeMethod<void>('startKeepAlive', {
        'title': title,
        'body': body,
      });
    } catch (e) {
      AppLogService.instance.warn('KeepAlive', 'startKeepAlive 失败: $e');
    }
  }

  Future<void> updateKeepAlive({
    required String title,
    required String body,
  }) async {
    if (!isSupportedPlatform) return;
    try {
      await _channel.invokeMethod<void>('updateKeepAlive', {
        'title': title,
        'body': body,
      });
    } catch (e) {
      AppLogService.instance.warn('KeepAlive', 'updateKeepAlive 失败: $e');
    }
  }

  Future<void> stopKeepAlive() async {
    if (!isSupportedPlatform) return;
    try {
      await _channel.invokeMethod<void>('stopKeepAlive');
    } catch (e) {
      AppLogService.instance.warn('KeepAlive', 'stopKeepAlive 失败: $e');
    }
  }

  Future<void> showCompletionNotification({
    required int id,
    required String title,
    required String body,
  }) async {
    if (!isSupportedPlatform) return;
    try {
      await _channel.invokeMethod<void>('showCompletionNotification', {
        'id': id,
        'title': title,
        'body': body,
      });
    } catch (e) {
      AppLogService.instance.warn('KeepAlive', 'showCompletionNotification 失败: $e');
    }
  }

  Future<BackgroundPermissionStatus> getPermissionStatus() async {
    if (!isSupportedPlatform) return BackgroundPermissionStatus.unsupported;
    try {
      final raw = await _channel
          .invokeMapMethod<String, dynamic>('getPermissionStatus');
      if (raw == null) return BackgroundPermissionStatus.unsupported;
      return BackgroundPermissionStatus(
        notificationsEnabled: raw['notificationsEnabled'] == true,
        batteryOptimizationIgnored: raw['batteryOptimizationIgnored'] == true,
        supportsBatteryOptimization:
            raw['supportsBatteryOptimization'] == true,
      );
    } catch (e) {
      AppLogService.instance.warn('KeepAlive', 'getPermissionStatus 失败: $e');
      return BackgroundPermissionStatus.unsupported;
    }
  }

  Future<bool> requestNotificationPermission() async {
    if (!isSupportedPlatform) return true;
    try {
      final granted = await _channel
          .invokeMethod<bool>('requestNotificationPermission');
      return granted ?? false;
    } catch (e) {
      AppLogService.instance
          .warn('KeepAlive', 'requestNotificationPermission 失败: $e');
      return false;
    }
  }

  Future<void> openNotificationSettings() async {
    if (!isSupportedPlatform) return;
    try {
      await _channel.invokeMethod<void>('openNotificationSettings');
    } catch (e) {
      AppLogService.instance
          .warn('KeepAlive', 'openNotificationSettings 失败: $e');
    }
  }

  Future<void> requestIgnoreBatteryOptimizations() async {
    if (!isAndroid) return;
    try {
      await _channel.invokeMethod<void>('requestIgnoreBatteryOptimizations');
    } catch (e) {
      AppLogService.instance
          .warn('KeepAlive', 'requestIgnoreBatteryOptimizations 失败: $e');
    }
  }
}
