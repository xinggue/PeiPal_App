import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// 全局前后台生命周期闸门：
/// 1. 追踪 App 当前是否处于前台以及进入后台的代际号 [backgroundGeneration]；
/// 2. 当网络任务因切后台被系统掐断 socket 时，挂起等待回到前台后再自动继续；
/// 3. 桌面端 / Web 端始终视为前台，零副作用。
class AppLifecycleGate {
  AppLifecycleGate._() : _mobilePlatformOverride = null;

  static final AppLifecycleGate instance = AppLifecycleGate._();

  /// 供单元测试构造独立隔离实例。
  @visibleForTesting
  AppLifecycleGate.forTest({
    AppLifecycleState initialState = AppLifecycleState.resumed,
    this._autoResumeEnabled = true,
    this._mobilePlatformOverride = true,
  }) : _state = initialState;

  AppLifecycleState _state = AppLifecycleState.resumed;
  int _backgroundGeneration = 0;
  DateTime? _lastResumedAt;
  bool _autoResumeEnabled = true;
  final bool? _mobilePlatformOverride;
  final List<Completer<void>> _foregroundWaiters = [];

  bool get _isMobilePlatform {
    if (_mobilePlatformOverride != null) return _mobilePlatformOverride;
    if (kIsWeb) return false;
    return Platform.isAndroid || Platform.isIOS;
  }

  AppLifecycleState get state => _state;

  /// 当前是否处于前台可交互状态。桌面端与 Web 恒为 true。
  bool get isForeground =>
      !_isMobilePlatform || _state == AppLifecycleState.resumed;

  /// 每次离开前台（inactive/hidden/paused/detached）时递增。
  int get backgroundGeneration => _backgroundGeneration;

  bool get autoResumeEnabled => _autoResumeEnabled;

  void setAutoResumeEnabled(bool enabled) {
    _autoResumeEnabled = enabled;
  }

  /// 由根组件 WidgetsBindingObserver 调用，更新生命周期状态。
  void updateLifecycleState(AppLifecycleState newState) {
    if (newState == _state) return;
    final wasForeground = _state == AppLifecycleState.resumed;
    _state = newState;

    if (newState == AppLifecycleState.resumed) {
      _lastResumedAt = DateTime.now();
      _releaseWaiters();
    } else if (wasForeground) {
      _backgroundGeneration++;
    }
  }

  /// 判断某次请求（开始于 [startGeneration]）期间是否经历过后台，或当前正处于后台，
  /// 或刚刚从后台切回（2 秒宽限窗口，覆盖内核在唤醒瞬间才递送的 socket RST）。
  bool wasBackgroundedDuring(int startGeneration) {
    if (!_isMobilePlatform) return false;
    if (!isForeground) return true;
    if (_backgroundGeneration != startGeneration) return true;
    final resumedAt = _lastResumedAt;
    if (resumedAt != null &&
        DateTime.now().difference(resumedAt) < const Duration(seconds: 2)) {
      return true;
    }
    return false;
  }

  /// 等待直到 App 回到前台；若当前已在前台则立即返回。
  /// 若等待期间 [cancelToken] 被取消，立即抛出取消异常。
  Future<void> waitUntilForeground({CancelToken? cancelToken}) async {
    if (cancelToken?.isCancelled == true) {
      throw DioException(
        requestOptions: RequestOptions(path: 'lifecycle_gate'),
        type: DioExceptionType.cancel,
        error: cancelToken?.cancelError,
      );
    }
    if (isForeground) return;

    final completer = Completer<void>();
    _foregroundWaiters.add(completer);

    if (cancelToken != null) {
      cancelToken.whenCancel.then((cancelError) {
        if (!completer.isCompleted) {
          _foregroundWaiters.remove(completer);
          completer.completeError(cancelError);
        }
      });
    }

    await completer.future;
  }

  void _releaseWaiters() {
    if (_foregroundWaiters.isEmpty) return;
    final pending = List<Completer<void>>.from(_foregroundWaiters);
    _foregroundWaiters.clear();
    for (final c in pending) {
      if (!c.isCompleted) {
        c.complete();
      }
    }
  }

  /// 判断错误是否属于“网络连接被系统掐断 / 底层传输中断”。
  /// 明确排除用户取消与 HTTP 业务/鉴权错误（如 401/402/403/404/400）。
  static bool isBackgroundDisconnectError(Object error) {
    if (error is SocketException ||
        error is HttpException ||
        error is HandshakeException ||
        error is TimeoutException) {
      return true;
    }
    if (error is DioException) {
      if (error.type == DioExceptionType.cancel) return false;
      final status = error.response?.statusCode;
      if (status != null) {
        // 已收到明确 HTTP 状态码，属于服务端响应，不是系统掐断 socket
        return false;
      }
      if (error.type == DioExceptionType.connectionError ||
          error.type == DioExceptionType.connectionTimeout ||
          error.type == DioExceptionType.sendTimeout ||
          error.type == DioExceptionType.receiveTimeout) {
        return true;
      }
      final inner = error.error;
      if (inner != null &&
          (inner is SocketException ||
              inner is HttpException ||
              inner is HandshakeException ||
              inner is TimeoutException)) {
        return true;
      }
      final msg = '${error.message ?? ''} ${inner ?? ''}'.toLowerCase();
      return _looksLikeSocketInterrupt(msg);
    }
    final msg = error.toString().toLowerCase();
    return _looksLikeSocketInterrupt(msg);
  }

  static bool _looksLikeSocketInterrupt(String lowerMsg) {
    return lowerMsg.contains('connection closed') ||
        lowerMsg.contains('connection reset') ||
        lowerMsg.contains('connection abort') ||
        lowerMsg.contains('broken pipe') ||
        lowerMsg.contains('socketexception') ||
        lowerMsg.contains('httpexception') ||
        lowerMsg.contains('network is unreachable') ||
        lowerMsg.contains('connection terminated') ||
        lowerMsg.contains('eof');
  }

  /// 是否应由“后台断连自动恢复”接管该错误。
  bool shouldAutoResume(Object error, int startGeneration) {
    if (!_autoResumeEnabled) return false;
    if (!wasBackgroundedDuring(startGeneration)) return false;
    return isBackgroundDisconnectError(error);
  }
}
