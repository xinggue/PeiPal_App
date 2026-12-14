import 'dart:ui' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../providers/mini_game_provider.dart';

/// 微信「下拉二楼」风格的顶部隐藏指示条（被页面级与悬浮窗内下拉共用）
class SecondFloorIndicator extends StatelessWidget {
  final double pullExtent;
  final double threshold;
  final bool armed;
  final String pullLabel;
  final String armedLabel;
  final bool compact;

  const SecondFloorIndicator({
    super.key,
    required this.pullExtent,
    required this.threshold,
    required this.armed,
    this.pullLabel = '继续下拉',
    this.armedLabel = '松手进入',
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    if (pullExtent <= 1.0) return const SizedBox.shrink();

    final cs = Theme.of(context).colorScheme;
    final progress = (pullExtent / threshold).clamp(0.0, 1.0);
    final sideGap = 5.0 + progress * (compact ? 10.0 : 14.0);
    final centerSize = (4.5 + progress * 3.0).clamp(4.5, 7.5);
    final sideSize = (3.0 + progress * 2.0).clamp(3.0, 5.0);
    final dotColor = armed
        ? cs.primary
        : cs.onSurfaceVariant.withValues(alpha: (0.25 + progress * 0.45).clamp(0.0, 0.85));

    return SizedBox(
      height: pullExtent.clamp(0.0, compact ? 62.0 : 88.0),
      child: ClipRect(
        child: Container(
          alignment: Alignment.center,
          color: cs.surfaceContainerHighest
              .withValues(alpha: (0.18 + progress * 0.25).clamp(0.0, 0.48)),
          child: OverflowBox(
            minHeight: 0,
            maxHeight: compact ? 62.0 : 88.0,
            alignment: Alignment.center,
            child: Opacity(
              opacity: (progress * 1.4).clamp(0.0, 1.0),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (armed)
                    Icon(
                      Icons.bubble_chart_outlined,
                      size: compact ? 15 : 18,
                      color: cs.primary,
                    )
                  else
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _Dot(size: sideSize, color: dotColor),
                        SizedBox(width: sideGap),
                        _Dot(size: centerSize, color: dotColor),
                        SizedBox(width: sideGap),
                        _Dot(size: sideSize, color: dotColor),
                      ],
                    ),
                  if (pullExtent >= (compact ? 26.0 : 34.0)) ...[
                    SizedBox(height: compact ? 3 : 5),
                    Text(
                      armed ? armedLabel : pullLabel,
                      style: TextStyle(
                        fontSize: compact ? 10.5 : 11.5,
                        fontWeight: armed ? FontWeight.w600 : FontWeight.w400,
                        color: armed ? cs.primary : cs.onSurfaceVariant,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Dot extends StatelessWidget {
  final double size;
  final Color color;

  const _Dot({required this.size, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    );
  }
}

/// 包装可滚动列表，滑到顶后继续下拉呼出大悬浮窗小游戏二楼。
///
/// 内部使用 BouncingScrollPhysics 兼容 Android/iOS/桌面端，
/// 并在实验功能关闭时完全透传无开销。
class PullToGameFloor extends ConsumerStatefulWidget {
  final Widget child;
  final double triggerThreshold;
  final bool compact;
  final VoidCallback? onTrigger;

  const PullToGameFloor({
    super.key,
    required this.child,
    this.triggerThreshold = 74.0,
    this.compact = false,
    this.onTrigger,
  });

  /// 推荐赋给子 ScrollView 的 physics，保证各平台到顶后都有丝滑弹性下拉。
  static const ScrollPhysics physics = AlwaysScrollableScrollPhysics(
    parent: BouncingScrollPhysics(),
  );

  @override
  ConsumerState<PullToGameFloor> createState() => _PullToGameFloorState();
}

class _PullToGameFloorState extends ConsumerState<PullToGameFloor> {
  double _pullExtent = 0.0;
  bool _pointerDown = false;
  bool _armed = false;

  void _updatePull(double extent) {
    final clamped = extent.clamp(0.0, 120.0);
    final nextArmed = clamped >= widget.triggerThreshold;
    if (nextArmed && !_armed && _pointerDown) {
      HapticFeedback.mediumImpact();
    }
    if ((clamped - _pullExtent).abs() > 0.4 || nextArmed != _armed) {
      setState(() {
        _pullExtent = clamped;
        _armed = nextArmed;
      });
    }
  }

  void _handleRelease() {
    final shouldTrigger = _armed && _pullExtent >= widget.triggerThreshold * 0.85;
    _pointerDown = false;
    if (_pullExtent != 0 || _armed) {
      setState(() {
        _pullExtent = 0.0;
        _armed = false;
      });
    }
    if (shouldTrigger) {
      if (widget.onTrigger != null) {
        widget.onTrigger!();
      } else {
        ref.read(miniGameProvider.notifier).openGame();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final enabled = ref.watch(miniGameProvider.select((s) => s.enabled));
    if (!enabled) return widget.child;

    return ScrollConfiguration(
      behavior: ScrollConfiguration.of(context).copyWith(
        dragDevices: const {
          PointerDeviceKind.touch,
          PointerDeviceKind.mouse,
          PointerDeviceKind.trackpad,
          PointerDeviceKind.stylus,
        },
      ),
      child: Listener(
        onPointerDown: (_) => _pointerDown = true,
        onPointerUp: (_) => _handleRelease(),
        onPointerCancel: (_) {
          _pointerDown = false;
          if (_pullExtent != 0 || _armed) {
            setState(() {
              _pullExtent = 0.0;
              _armed = false;
            });
          }
        },
        child: NotificationListener<ScrollNotification>(
          onNotification: (notification) {
            if (notification.metrics.axis != Axis.vertical) return false;
            if (notification is ScrollUpdateNotification) {
              if (notification.metrics.pixels < 0) {
                _updatePull(-notification.metrics.pixels);
              } else if (_pullExtent > 0) {
                _updatePull(0);
              }
            } else if (notification is OverscrollNotification) {
              if (notification.overscroll < 0 && _pointerDown) {
                _updatePull(_pullExtent - notification.overscroll * 0.55);
              }
            } else if (notification is ScrollEndNotification) {
              if (!_pointerDown && _pullExtent > 0) {
                setState(() {
                  _pullExtent = 0.0;
                  _armed = false;
                });
              }
            }
            return false;
          },
          child: Stack(
            children: [
              widget.child,
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: IgnorePointer(
                  child: SecondFloorIndicator(
                    pullExtent: _pullExtent,
                    threshold: widget.triggerThreshold,
                    armed: _armed,
                    compact: widget.compact,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
