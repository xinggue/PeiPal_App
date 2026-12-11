import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../presentation/widgets/common/app_toast.dart';

const MethodChannel _externalAppChannel =
    MethodChannel('com.xinggue.docmasterPei/external_app');

/// 外部 AI 原生拉起目标定义（仅拉起已安装原生 App，绝不回落浏览器）。
class ExternalAiApp {
  final String id;
  final String name;
  final String androidPackage;
  final List<String> iosSchemes;
  final String? iosUniversalLink;

  const ExternalAiApp({
    required this.id,
    required this.name,
    required this.androidPackage,
    this.iosSchemes = const [],
    this.iosUniversalLink,
  });
}

/// 默认优先目标：豆包（iOS / Android 均最可控）。
const ExternalAiApp kDefaultExternalAiApp = ExternalAiApp(
  id: 'doubao',
  name: '豆包',
  androidPackage: 'com.larus.nova',
  iosSchemes: ['doubao'],
  iosUniversalLink: 'https://www.doubao.com/chat/',
);

const List<ExternalAiApp> kExternalAiApps = [
  kDefaultExternalAiApp,
  ExternalAiApp(
    id: 'deepseek',
    name: 'DeepSeek',
    androidPackage: 'com.deepseek.chat',
    iosSchemes: ['deepseek'],
  ),
];

/// 兼容旧引用别名。
const List<ExternalAiApp> kChinaExternalAiApps = kExternalAiApps;

ExternalAiApp findExternalAiApp(String? id) {
  if (id == null || id.trim().isEmpty) return kExternalAiApps.first;
  return kExternalAiApps.where((app) => app.id == id.trim()).firstOrNull ??
      kExternalAiApps.first;
}

class ExternalAiLaunchResult {
  /// 成功拉起的原生 App；为 null 表示未检测到可用原生 App（绝不打开浏览器）。
  final ExternalAiApp? openedApp;

  const ExternalAiLaunchResult({this.openedApp});

  bool get launched => openedApp != null;
}

typedef ExternalUriLauncher = Future<bool> Function(
  Uri uri, {
  required LaunchMode mode,
});

typedef ExternalUriCanLaunch = Future<bool> Function(Uri uri);

typedef AndroidPackageLauncher = Future<bool> Function(String packageName);

/// 移动端（Android / iOS）统一直达外部原生 AI App：
/// - Android：通过 PackageManager.getLaunchIntentForPackage 按包名拉起（需 `<queries>` 白名单，无敏感权限）
/// - iOS：按 URL Scheme（`LSApplicationQueriesSchemes`）与 `universalLinksOnly` 拉起，绝不回落 Safari
class ExternalAiLauncher {
  static Future<bool> _defaultCanLaunch(Uri uri) => canLaunchUrl(uri);

  static Future<bool> _defaultUriLaunch(Uri uri, {required LaunchMode mode}) {
    return launchUrl(uri, mode: mode);
  }

  static Future<bool> _defaultAndroidPackageLaunch(String packageName) async {
    try {
      final ok = await _externalAppChannel.invokeMethod<bool>(
        'launchPackage',
        {'packageName': packageName},
      );
      return ok == true;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> _tryLaunchUri(
    ExternalUriLauncher launcher,
    String? rawUrl,
    LaunchMode mode,
  ) async {
    if (rawUrl == null || rawUrl.isEmpty) return false;
    final uri = Uri.tryParse(rawUrl);
    if (uri == null) return false;
    try {
      return await launcher(uri, mode: mode);
    } catch (_) {
      return false;
    }
  }

  static Future<bool> _tryLaunchIosScheme(
    String scheme, {
    required ExternalUriCanLaunch canLaunch,
    required ExternalUriLauncher launcher,
  }) async {
    final trimmed = scheme.trim();
    if (trimmed.isEmpty) return false;
    final uri = Uri.tryParse('$trimmed://');
    if (uri == null) return false;
    try {
      if (!await canLaunch(uri)) return false;
      return await launcher(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      return false;
    }
  }

  /// 仅尝试拉起指定的单个原生 App，失败直接返回 false（不跳网页）。
  static Future<bool> launchApp(
    ExternalAiApp app, {
    TargetPlatform? platform,
    ExternalUriCanLaunch? canLaunch,
    ExternalUriLauncher? uriLauncher,
    AndroidPackageLauncher? androidPackageLauncher,
  }) async {
    final targetPlatform = platform ?? defaultTargetPlatform;

    if (targetPlatform == TargetPlatform.android) {
      final pkgLauncher =
          androidPackageLauncher ?? _defaultAndroidPackageLaunch;
      return pkgLauncher(app.androidPackage);
    }

    if (targetPlatform == TargetPlatform.iOS) {
      final canFn = canLaunch ?? _defaultCanLaunch;
      final launchFn = uriLauncher ?? _defaultUriLaunch;

      for (final scheme in app.iosSchemes) {
        if (await _tryLaunchIosScheme(
          scheme,
          canLaunch: canFn,
          launcher: launchFn,
        )) {
          return true;
        }
      }

      // 仅使用 externalNonBrowserApplication (universalLinksOnly: true)，
      // 未安装对应 App 时系统直接返回 false，绝不打开 Safari。
      if (await _tryLaunchUri(
        launchFn,
        app.iosUniversalLink,
        LaunchMode.externalNonBrowserApplication,
      )) {
        return true;
      }
      return false;
    }

    return false;
  }

  /// 装了哪个开哪个：优先尝试 [preferred]，若未安装则自动尝试其他候选 App。
  static Future<ExternalAiLaunchResult> launchBestAvailable({
    required ExternalAiApp preferred,
    List<ExternalAiApp> candidates = kExternalAiApps,
    TargetPlatform? platform,
    ExternalUriCanLaunch? canLaunch,
    ExternalUriLauncher? uriLauncher,
    AndroidPackageLauncher? androidPackageLauncher,
  }) async {
    final ordered = <ExternalAiApp>[
      preferred,
      for (final app in candidates)
        if (app.id != preferred.id) app,
    ];

    for (final app in ordered) {
      final ok = await launchApp(
        app,
        platform: platform,
        canLaunch: canLaunch,
        uriLauncher: uriLauncher,
        androidPackageLauncher: androidPackageLauncher,
      );
      if (ok) {
        return ExternalAiLaunchResult(openedApp: app);
      }
    }

    return const ExternalAiLaunchResult();
  }
}

/// 当前运行平台是否支持“复制并打开外部原生 AI App”（Android 与 iOS 一致开启）。
final externalAiLauncherSupportedProvider = Provider<bool>((ref) {
  if (kIsWeb) return false;
  return defaultTargetPlatform == TargetPlatform.android ||
      defaultTargetPlatform == TargetPlatform.iOS;
});

/// 测试时可注入模拟启动器；生产环境保持 null 使用系统原生实现。
final externalUriCanLaunchProvider =
    Provider<ExternalUriCanLaunch?>((ref) => null);
final externalUriLauncherProvider =
    Provider<ExternalUriLauncher?>((ref) => null);
final androidPackageLauncherProvider =
    Provider<AndroidPackageLauncher?>((ref) => null);
final externalLauncherPlatformProvider =
    Provider<TargetPlatform?>((ref) => null);

/// 复制提示词并拉起外部原生 AI App（绝不回落浏览器）。
/// - [allowFallbackToOther] 为 true 时（主按钮默认豆包点击）：优先开豆包，未安装时自动尝试 DeepSeek。
/// - [allowFallbackToOther] 为 false 时（下拉菜单指定点击）：仅尝试拉起 [target]。
Future<ExternalAiLaunchResult> copyPromptAndLaunchExternalAi({
  required BuildContext context,
  required WidgetRef ref,
  required String promptText,
  ExternalAiApp target = kDefaultExternalAiApp,
  bool allowFallbackToOther = true,
}) async {
  await Clipboard.setData(ClipboardData(text: promptText));

  final platform = ref.read(externalLauncherPlatformProvider);
  final canLaunch = ref.read(externalUriCanLaunchProvider);
  final uriLauncher = ref.read(externalUriLauncherProvider);
  final pkgLauncher = ref.read(androidPackageLauncherProvider);

  final ExternalAiLaunchResult result;
  if (allowFallbackToOther) {
    result = await ExternalAiLauncher.launchBestAvailable(
      preferred: target,
      platform: platform,
      canLaunch: canLaunch,
      uriLauncher: uriLauncher,
      androidPackageLauncher: pkgLauncher,
    );
  } else {
    final ok = await ExternalAiLauncher.launchApp(
      target,
      platform: platform,
      canLaunch: canLaunch,
      uriLauncher: uriLauncher,
      androidPackageLauncher: pkgLauncher,
    );
    result = ExternalAiLaunchResult(openedApp: ok ? target : null);
  }

  if (result.openedApp != null) {
    if (context.mounted) {
      showAppToast(context, '已复制全部内容，正在打开${result.openedApp!.name}');
    }
  } else if (context.mounted) {
    if (allowFallbackToOther) {
      showAppToast(context, '已复制全部内容，未检测到豆包或 DeepSeek，请手动打开粘贴');
    } else {
      showAppToast(context, '已复制全部内容，未检测到${target.name}，请手动打开粘贴');
    }
  }

  return result;
}
