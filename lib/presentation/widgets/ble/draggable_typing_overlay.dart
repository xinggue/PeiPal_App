import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/router.dart';
import '../../../data/services/ble/active_timing_controller.dart';
import '../../../data/services/ble/character_sanitizer.dart';
import '../../../data/services/ble/timing_params.dart';
import '../../../data/services/ble/typing_estimate.dart';
import '../../../data/services/engine_b/typing_compiler.dart';
import '../../../domain/models/template.dart';
import '../../../domain/models/typing_action_block.dart';
import '../../../domain/models/typing_profile.dart';
import '../../../providers/mini_game_provider.dart';
import '../../../providers/providers.dart';
import '../common/app_toast.dart';
import '../mini_games/mini_game_dock.dart';
import '../mini_games/pull_to_game_floor.dart';
import 'ble_connect_manual_sheet.dart';
import 'speed_preset_selector.dart';
import 'typing_preset_library_sheet.dart';

/// 全局打字状态控制器
final typingProgressControllerProvider =
    ChangeNotifierProvider<TypingProgressController>((ref) {
  return TypingProgressController(ref);
});

class TypingProgressController extends ChangeNotifier {
  final Ref _ref;

  bool _isTyping = false;
  String _title = '';
  int _totalChars = 0;
  DateTime? _startTime;
  int _estimatedDurationMs = 0;
  Timer? _ticker;

  TypingProgressController(this._ref);

  bool get isTyping => _isTyping;
  String get title => _title;
  int get totalChars => _totalChars;
  DateTime? get startTime => _startTime;
  int get estimatedDurationMs => _estimatedDurationMs;

  int get elapsedMs => _startTime == null
      ? 0
      : DateTime.now().difference(_startTime!).inMilliseconds;

  void startTyping({
    required String title,
    required String text,
    int estimatedDurationMs = 0,
  }) {
    _title = title;
    _totalChars = text.length;
    _startTime = DateTime.now();
    if (estimatedDurationMs > 0) {
      _estimatedDurationMs = estimatedDurationMs;
    } else {
      final activeTiming = _ref.read(activeTimingControllerProvider);
      _estimatedDurationMs = TypingDurationEstimator.estimate(
        text,
        activeTiming.values,
        inputMode: activeTiming.inputMode,
      );
    }
    _isTyping = true;

    _ticker?.cancel();
    _ticker = Timer.periodic(const Duration(milliseconds: 250), (_) {
      notifyListeners();
    });
    notifyListeners();
  }

  void finishTyping() {
    _isTyping = false;
    _ticker?.cancel();
    _ticker = null;
    notifyListeners();
  }

  Future<void> emergencyStop() async {
    final ble = _ref.read(bleServiceProvider);
    await ble.emergencyStop();
    finishTyping();
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }
}

/// iOS 风格的非线性弹簧展开曲线 (流畅缓入与微回弹)
class SpringCurve extends Curve {
  final double a;
  final double w;

  const SpringCurve({this.a = 0.12, this.w = 11.0});

  @override
  double transformInternal(double t) {
    return -(math.pow(math.e, -t / a) * math.cos(t * w)) + 1.0;
  }
}

/// 临界阻尼弹簧曲线：起步快、末端缓慢收尾，具有明显的非线性「速度感」，
/// 但全程单调、无过冲回弹，因此不会出现窗口尺寸在末端抖动的观感。
class DampedSpringCurve extends Curve {
  final double stiffness;

  const DampedSpringCurve({this.stiffness = 7.0});

  @override
  double transformInternal(double t) {
    if (t <= 0) return 0;
    if (t >= 1) return 1;
    final w = stiffness;
    final raw = 1 - (1 + w * t) * math.exp(-w * t);
    final end = 1 - (1 + w) * math.exp(-w);
    return (raw / end).clamp(0.0, 1.0);
  }
}

/// 全局常驻键盘悬浮球与工作控制面板
class DraggableTypingOverlay extends ConsumerStatefulWidget {
  final Widget child;

  const DraggableTypingOverlay({super.key, required this.child});

  @override
  ConsumerState<DraggableTypingOverlay> createState() =>
      _DraggableTypingOverlayState();
}

class _DraggableTypingOverlayState
    extends ConsumerState<DraggableTypingOverlay>
    with SingleTickerProviderStateMixin {
  static const double _ballSize = 56.0;
  static const double _panelWidth = 216.0;
  static const double _panelHeight = 292.0;

  // 悬浮球当前坐标与贴边藏入状态：-1=藏在左边缘, 0=常规悬浮, 1=藏在右边缘
  Offset _ballPosition = const Offset(12, 140);
  int _dockedSide = 1; // 默认贴在右侧边缘
  bool _isPositionInitialized = false;
  Size? _lastScreenSize;

  void _ensurePositionInitialized(Size screenSize) {
    if (_isPositionInitialized) return;
    if (screenSize.width <= 0 || screenSize.height <= 0) return;
    _isPositionInitialized = true;
    _dockedSide = 1;
    // 默认放在右侧上方三分之一左右位置
    final defaultY = (screenSize.height / 3.0).clamp(36.0, screenSize.height - 100.0);
    _ballPosition = Offset(screenSize.width - _ballSize / 2, defaultY);
    final targetLeft = (screenSize.width - _panelWidth - 10.0).clamp(10.0, double.infinity);
    _panelPosition = Offset(
      targetLeft,
      defaultY.clamp(36.0, (screenSize.height - _panelHeight - 16.0).clamp(36.0, double.infinity)),
    );
  }

  // 展开面板的坐标与窗口形态：false=常规悬浮窗(310x400)，true=大窗(80%宽、2/3高)
  Offset _panelPosition = const Offset(16, 120);
  Offset? _savedFloatingPosition;
  bool _isExpanded = false;
  bool _isMaximized = false;

  // 苹果风格非线性弹性展开/收起动画控制器
  late final AnimationController _animController;
  late final Animation<double> _scaleAnimation;
  late final Animation<double> _fadeAnimation;

  // 下半部功能区 Tab：0 = 快速贴入, 1 = 快捷动作
  int _currentTab = 0;

  // 输入速度与输入编码各自独立折叠（默认均折叠）
  bool _isSpeedSquaresExpanded = false;
  bool _isInputModeExpanded = false;

  // 悬浮窗内部是否正在显示确认关闭对话框（避免全局 Dialog 无法覆盖悬浮窗）
  bool _isConfirmingClose = false;
  bool _confirmCloseDontAsk = false;

  // 快速贴入输入框
  final _quickTextCtrl = TextEditingController();

  // 小窗速度方块与编码选项横向滚动控制器（用于常显滚动条）
  final ScrollController _speedScrollCtrl = ScrollController();
  final ScrollController _inputModeScrollCtrl = ScrollController();

  // 悬浮窗内部「下拉二楼」手势状态
  double _overlayPullExtent = 0.0;
  bool _overlayPullArmed = false;

  @override
  void initState() {
    super.initState();
    _animController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 320),
      reverseDuration: const Duration(milliseconds: 220),
    );

    // 展开使用有弹性回弹的弹簧曲线，收起使用干脆利落的加速收缩
    final curved = CurvedAnimation(
      parent: _animController,
      curve: const SpringCurve(),
      reverseCurve: Curves.easeInCubic,
    );

    _scaleAnimation = Tween<double>(begin: 0.15, end: 1.0).animate(curved);
    _fadeAnimation = Tween<double>(begin: 0.0, end: 1.0).animate(CurvedAnimation(
      parent: _animController,
      curve: const Interval(0.0, 0.6, curve: Curves.easeOut),
      reverseCurve: const Interval(0.3, 1.0, curve: Curves.easeIn),
    ));

    ref.listenManual(
      typingProgressControllerProvider.select((ctrl) => ctrl.isTyping),
      (_, isTyping) {
        if (!isTyping) return;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || !ref.read(typingProgressControllerProvider).isTyping) {
            return;
          }
          if (_isExpanded) {
            // 输入开始时可能正处于收起动画或关闭确认中。
            if (_animController.status == AnimationStatus.reverse) {
              _animController.forward();
            }
            if (_isConfirmingClose) {
              setState(() => _isConfirmingClose = false);
            }
            return;
          }
          _isMaximized = false;
          _isHandleMenuOpen = false;
          _isConfirmingClose = false;
          _expandPanel(MediaQuery.sizeOf(context));
        });
      },
      fireImmediately: true,
    );

    ref.listenManual(
      miniGameProvider.select((s) => s.openRequestNonce),
      (_, nonce) {
        if (nonce == 0) return;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          if (!ref.read(miniGameProvider).isGameOpen) return;
          _openGameInMaximizedWindow(MediaQuery.sizeOf(context));
        });
      },
    );
  }

  void _openGameInMaximizedWindow(Size screenSize) {
    if (!_isMaximized) {
      _savedFloatingPosition ??= _panelPosition;
      _isMaximized = true;
    }
    final w = _effectiveWidth(screenSize);
    final h = _effectiveHeight(screenSize);
    final centered = Offset(
      ((screenSize.width - w) / 2).clamp(10.0, double.infinity),
      ((screenSize.height - h) / 2).clamp(36.0, double.infinity),
    );
    final wasExpanded = _isExpanded;
    setState(() {
      _panelPosition = centered;
      _isExpanded = true;
      _isHandleMenuOpen = false;
      _isConfirmingClose = false;
      _overlayPullExtent = 0.0;
      _overlayPullArmed = false;
    });
    if (!wasExpanded || _animController.status == AnimationStatus.reverse) {
      _animController.forward(from: wasExpanded ? null : 0.0);
    }
  }

  void _closeGameMode() {
    ref.read(miniGameProvider.notifier).closeGame();
    final enabled = ref.read(floatingOverlayEnabledProvider);
    final isTyping = ref.read(typingProgressControllerProvider).isTyping;
    if (!enabled && !isTyping && mounted) {
      final screenWidth = MediaQuery.sizeOf(context).width;
      setState(() {
        _isExpanded = false;
        _isMaximized = false;
        _isHandleMenuOpen = false;
        if (_ballPosition.dx < -4.0) {
          _dockedSide = -1;
        } else if (_ballPosition.dx > screenWidth - _ballSize + 4.0) {
          _dockedSide = 1;
        } else {
          _dockedSide = 0;
        }
      });
    }
  }

  @override
  void dispose() {
    _animController.dispose();
    _quickTextCtrl.dispose();
    _speedScrollCtrl.dispose();
    _inputModeScrollCtrl.dispose();
    super.dispose();
  }

  double _effectiveWidth(Size screenSize) =>
      _isMaximized ? (screenSize.width * 0.80).clamp(280.0, 700.0) : _panelWidth;

  double _effectiveHeight(Size screenSize) {
    if (_isMaximized) {
      final isGameOpen = ref.read(miniGameProvider).isGameOpen;
      if (isGameOpen) {
        return (screenSize.height * 0.78).clamp(460.0, 880.0);
      }
      return (screenSize.height * 0.70).clamp(380.0, 840.0);
    }
    // 急停和计时出现或输入编码展开时按需增高，保证输入区不溢出。
    final isTyping = ref.read(typingProgressControllerProvider).isTyping;
    return _panelHeight +
        (isTyping ? 80.0 : 0.0) +
        (_isInputModeExpanded ? 42.0 : 0.0);
  }

  void _toggleMaximize(Size screenSize) {
    if (_isMaximized && ref.read(miniGameProvider).isGameOpen) {
      ref.read(miniGameProvider.notifier).closeGame();
    }
    setState(() {
      if (!_isMaximized) {
        _savedFloatingPosition = _panelPosition;
        _isMaximized = true;
        final w = _effectiveWidth(screenSize);
        final h = _effectiveHeight(screenSize);
        _panelPosition = Offset(
          ((screenSize.width - w) / 2).clamp(10.0, double.infinity),
          ((screenSize.height - h) / 2).clamp(36.0, double.infinity),
        );
      } else {
        _isMaximized = false;
        if (_savedFloatingPosition != null) {
          final maxLeft = screenSize.width - _panelWidth - 10.0;
          final maxTop = screenSize.height - _effectiveHeight(screenSize) - 16.0;
          _panelPosition = Offset(
            _savedFloatingPosition!.dx.clamp(10.0, maxLeft > 10.0 ? maxLeft : 10.0),
            _savedFloatingPosition!.dy.clamp(36.0, maxTop > 36.0 ? maxTop : 36.0),
          );
        }
      }
    });
  }

  Future<void> _closeOverlayPermanently() async {
    final typingCtrl = ref.read(typingProgressControllerProvider);
    if (typingCtrl.isTyping) {
      showAppToast(context, '正在输入中，暂不可关闭悬浮窗');
      return;
    }

    final settingsRepo = ref.read(settingsRepositoryProvider);
    final dontAsk = await settingsRepo.get('floating_close_dont_ask') == 'true';

    if (!dontAsk && mounted) {
      setState(() {
        _isConfirmingClose = true;
        _confirmCloseDontAsk = false;
        _isHandleMenuOpen = false;
      });
      return;
    }

    await _performCloseOverlay();
  }

  Future<void> _performCloseOverlay() async {
    if (ref.read(typingProgressControllerProvider).isTyping) return;
    ref.read(miniGameProvider.notifier).closeGame();
    await _animController.reverse();
    if (mounted) {
      if (ref.read(typingProgressControllerProvider).isTyping) {
        _animController.forward();
        return;
      }
      setState(() {
        _isExpanded = false;
        _isMaximized = false;
        _isConfirmingClose = false;
        _isHandleMenuOpen = false;
      });
      await ref.read(floatingOverlayEnabledProvider.notifier).toggle(false);
      showAppToast(context, '悬浮窗已关闭，可在设置中重新开启');
    }
  }

  void _expandPanel(Size screenSize) {
    double targetLeft = _ballPosition.dx;
    double targetTop = _ballPosition.dy;

    final curWidth = _effectiveWidth(screenSize);
    final curHeight = _effectiveHeight(screenSize);

    if (targetLeft + curWidth > screenSize.width - 10.0) {
      targetLeft = screenSize.width - curWidth - 10.0;
    }
    if (targetTop + curHeight > screenSize.height - 24.0) {
      targetTop = screenSize.height - curHeight - 24.0;
    }

    targetLeft = targetLeft.clamp(
      10.0,
      (screenSize.width - curWidth - 10.0).clamp(10.0, double.infinity),
    );
    targetTop = targetTop.clamp(
      36.0,
      (screenSize.height - curHeight - 16.0).clamp(36.0, double.infinity),
    );

    setState(() {
      _panelPosition = Offset(targetLeft, targetTop);
      _isExpanded = true;
    });
    _animController.forward(from: 0.0);
  }

  Future<void> _collapsePanel() async {
    if (ref.read(typingProgressControllerProvider).isTyping) return;
    ref.read(miniGameProvider.notifier).closeGame();
    await _animController.reverse();
    if (mounted) {
      if (ref.read(typingProgressControllerProvider).isTyping) {
        _animController.forward();
        return;
      }
      final screenWidth = MediaQuery.sizeOf(context).width;
      setState(() {
        _isExpanded = false;
        _isMaximized = false;
        _isHandleMenuOpen = false;
        if (_ballPosition.dx < -4.0) {
          _dockedSide = -1;
        } else if (_ballPosition.dx > screenWidth - _ballSize + 4.0) {
          _dockedSide = 1;
        } else {
          _dockedSide = 0;
        }
      });
    }
  }

  Widget _buildWindowButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback? onTap,
    required Color color,
    double size = 24,
    double iconSize = 14,
  }) {
    final enabled = onTap != null;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: enabled ? color.withValues(alpha: 0.12) : Colors.grey.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(size * 0.25),
        ),
        child: Icon(
          icon,
          size: iconSize,
          color: enabled ? color : Colors.grey.shade400,
        ),
      ),
    );
  }

  Widget _buildHandleActionChip({
    required IconData icon,
    required String label,
    required VoidCallback? onTap,
    required Color color,
  }) {
    final enabled = onTap != null;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 14, color: enabled ? color : Colors.grey.shade400),
            const SizedBox(width: 3),
            Text(
              label,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.bold,
                color: enabled ? color : Colors.grey.shade400,
              ),
            ),
          ],
        ),
      ),
    );
  }

  // 记录点击横条时是否展开气泡菜单
  bool _isHandleMenuOpen = false;

  // 是否正在拖动窗口（拖动时禁用位置补间，保证跟手；否则用于最大化/还原的平滑过渡）
  bool _isDragging = false;

  void _showHandleMenu(Size screenSize) {
    setState(() {
      _isHandleMenuOpen = !_isHandleMenuOpen;
    });
  }

  Future<void> _openConnectSheet() async {
    await BleConnectManualSheet.showAboveOverlay(context);
  }

  Future<void> _openPresetsSheet() async {
    final navContext = rootNavigatorKey.currentContext ?? context;
    await TypingPresetLibrarySheet.show(navContext);
  }

  Future<void> _sendQuickText() async {
    final text = _quickTextCtrl.text;
    if (text.trim().isEmpty) {
      showAppToast(context, '请输入需要贴入的文字');
      return;
    }

    final ble = ref.read(bleServiceProvider);
    if (!ble.isConnected) {
      final ok = await BleConnectManualSheet.showAboveOverlay(context);
      if (!ok || !mounted || !ble.isConnected) return;
    }

    final rules = ref.read(charReplacementRulesProvider);
    final clean = CharacterSanitizer.applyReplacements(text, rules);

    final progress = ref.read(typingProgressControllerProvider);
    progress.startTyping(title: '快速文字贴入', text: clean);

    showAppToast(context, '已加入发送队列');
    final ok = await ble.sendTextDone(clean);
    progress.finishTyping();

    if (mounted) {
      if (ok) {
        showAppToast(context, '文字已输入完成');
        _quickTextCtrl.clear();
      } else {
        showAppToast(context, '输入中断或未完成');
      }
    }
  }

  Future<void> _triggerPresetBlock(TypingBlockPreset preset) async {
    final ble = ref.read(bleServiceProvider);
    if (!ble.isConnected) {
      final ok = await BleConnectManualSheet.showAboveOverlay(context);
      if (!ok || !mounted || !ble.isConnected) return;
    }

    final dummyProfile = TypingProfile(name: preset.name, blocks: preset.blocks);
    final compiled = TypingCompiler.compile(TypingCompileContext(
      template: Template(id: 'preset_run', name: preset.name, slots: const []),
      profile: dummyProfile,
      recordValues: const {},
      activeSlotKeys: const {},
      mode: TypingSendMode.pipelineKeepFlow,
    ));

    if (compiled.isEmpty) return;

    final progress = ref.read(typingProgressControllerProvider);
    progress.startTyping(title: preset.name, text: compiled);

    showAppToast(context, '正在执行动作「${preset.name}」');
    final ok = await ble.sendTextDone(compiled);
    progress.finishTyping();

    if (mounted) {
      if (ok) {
        showAppToast(context, '动作「${preset.name}」执行完成');
      } else {
        showAppToast(context, '动作执行中断');
      }
    }
  }

  /// 计算悬浮球中心相对于面板的归一化锚点 (从 -1 到 1)，实现永远朝向球体展开和吸入
  Alignment _calcPanelPivot(Size screenSize) {
    final ballCenterX = _ballPosition.dx + _ballSize / 2;
    final ballCenterY = _ballPosition.dy + _ballSize / 2;

    final curWidth = _effectiveWidth(screenSize);
    final curHeight = _effectiveHeight(screenSize);

    final normX = ((ballCenterX - _panelPosition.dx) / curWidth) * 2 - 1;
    final normY = ((ballCenterY - _panelPosition.dy) / curHeight) * 2 - 1;

    return Alignment(
      normX.clamp(-1.0, 1.0),
      normY.clamp(-1.0, 1.0),
    );
  }

  @override
  Widget build(BuildContext context) {
    final enabled = ref.watch(floatingOverlayEnabledProvider);
    final typingCtrl = ref.watch(typingProgressControllerProvider);
    final isGameOpen = ref.watch(miniGameProvider.select((s) => s.isGameOpen));
    final screenSize = MediaQuery.sizeOf(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    _ensurePositionInitialized(screenSize);

    // 只在视口尺寸改变时重新贴边；普通重建不能覆盖手指累积的横向位移。
    final screenSizeChanged = _lastScreenSize != screenSize;
    _lastScreenSize = screenSize;
    if (screenSizeChanged && _dockedSide == 1) {
      _ballPosition = Offset(
        screenSize.width - _ballSize / 2,
        _ballPosition.dy.clamp(36.0, screenSize.height - 100.0),
      );
    } else if (screenSizeChanged && _dockedSide == -1) {
      _ballPosition = Offset(
        -_ballSize / 2,
        _ballPosition.dy.clamp(36.0, screenSize.height - 100.0),
      );
    }

    // 当常驻开关关闭时，打字中途或小游戏打开时临时展示
    final shouldShow = enabled || typingCtrl.isTyping || isGameOpen;

    const bubbleHeight = 36.0;
    final curW = _effectiveWidth(screenSize);
    final curH = _effectiveHeight(screenSize);
    final panelTop = _panelPosition.dy.clamp(
      36.0,
      math.max(36.0, screenSize.height - curH - 16.0),
    ).toDouble();

    return Stack(
      clipBehavior: Clip.none,
      children: [
        // Floating controls animate independently of the underlying page.
        RepaintBoundary(child: widget.child),
        if (shouldShow)
          _isExpanded
              ? AnimatedPositioned(
                  duration: _isDragging || screenSizeChanged
                      ? Duration.zero
                      : const Duration(milliseconds: 300),
                  curve: Curves.fastOutSlowIn,
                  left: _panelPosition.dx,
                  top: panelTop,
                  width: curW,
                  height: curH,
                  child: Material(
                    color: Colors.transparent,
                    child: FadeTransition(
                      opacity: _fadeAnimation,
                      child: ScaleTransition(
                        scale: _scaleAnimation,
                        alignment: _calcPanelPivot(screenSize),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(16),
                          child: LayoutBuilder(
                            builder: (context, constraints) {
                              // 增高动画的首帧就按目标高度排版，再由外框逐渐展开，
                              // 避免急停已出现、外框尚未长高时发生临时溢出。
                              final contentHeight = math.max(
                                curH, constraints.maxHeight,
                              );
                              return OverflowBox(
                                alignment: Alignment.topCenter,
                                minHeight: contentHeight,
                                maxHeight: contentHeight,
                                child: _buildExpandedPanel(
                                  typingCtrl, colorScheme, screenSize,
                                ),
                              );
                            },
                          ),
                        ),
                      ),
                    ),
                  ),
                )
              : Positioned(
                  left: _ballPosition.dx,
                  top: _ballPosition.dy,
                  child: Material(
                    color: Colors.transparent,
                    child: _buildFloatingBall(
                        typingCtrl, colorScheme, screenSize),
                  ),
                ),
        // 在横条正上方浮现的气泡弹窗 (最小化 / 最大化 / 关闭)
        if (shouldShow && _isExpanded && _isHandleMenuOpen)
          Positioned(
            left: _panelPosition.dx + (curW - 200) / 2,
            top: (panelTop - bubbleHeight - 6).clamp(24.0, double.infinity),
            child: Material(
              color: Colors.transparent,
              child: Container(
                width: 200,
                height: bubbleHeight,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: colorScheme.surface,
                  borderRadius: BorderRadius.circular(18),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.18),
                      blurRadius: 12,
                      offset: const Offset(0, 4),
                    ),
                  ],
                  border: Border.all(
                    color: colorScheme.outlineVariant.withValues(alpha: 0.6),
                    width: 1.0,
                  ),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    _buildHandleActionChip(
                      icon: Icons.remove_rounded,
                      label: '最小化',
                      onTap: typingCtrl.isTyping
                          ? null
                          : () {
                              setState(() => _isHandleMenuOpen = false);
                              _collapsePanel();
                            },
                      color: Colors.blueGrey.shade800,
                    ),
                    Container(
                      width: 1,
                      height: 16,
                      color: colorScheme.outlineVariant.withValues(alpha: 0.6),
                    ),
                    _buildHandleActionChip(
                      icon: _isMaximized
                          ? Icons.fullscreen_exit_rounded
                          : Icons.crop_square_rounded,
                      label: _isMaximized ? '还原' : '最大化',
                      onTap: () {
                        setState(() => _isHandleMenuOpen = false);
                        _toggleMaximize(screenSize);
                      },
                      color: Colors.blueGrey.shade800,
                    ),
                    Container(
                      width: 1,
                      height: 16,
                      color: colorScheme.outlineVariant.withValues(alpha: 0.6),
                    ),
                    _buildHandleActionChip(
                      icon: Icons.close_rounded,
                      label: '关闭',
                      onTap: typingCtrl.isTyping
                          ? null
                          : () {
                              setState(() => _isHandleMenuOpen = false);
                              _closeOverlayPermanently();
                            },
                      color: typingCtrl.isTyping ? Colors.grey.shade400 : Colors.red.shade700,
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }

  /// 悬浮球形态（支持拖进左右边缘只露半圆）
  Widget _buildFloatingBall(
    TypingProgressController ctrl,
    ColorScheme colorScheme,
    Size screenSize,
  ) {
    final ble = ref.watch(bleServiceProvider);
    final isConnected = ble.isConnected;
    final isTyping = ctrl.isTyping;
    final isDocked = _dockedSide != 0;

    return MediaQuery.withNoTextScaling(
      child: GestureDetector(
        key: const ValueKey('typing-floating-ball'),
        behavior: HitTestBehavior.opaque,
        onPanUpdate: (details) {
          setState(() {
            // 允许向左右边缘外侧多滑半个球（-28 到 width - 28），以便滑进边缘变成半圆
            final newX = (_ballPosition.dx + details.delta.dx)
                .clamp(-_ballSize / 2, screenSize.width - _ballSize / 2);
            final newY = (_ballPosition.dy + details.delta.dy)
                .clamp(36.0, screenSize.height - 100.0);
            _ballPosition = Offset(newX, newY);
            // 拖动期间自由移动，松手时再决定是否吸附到边缘。
            _dockedSide = 0;
          });
        },
        onPanEnd: (_) {
          setState(() {
            // 若用户往边缘里推，则顺势贴入边缘只露半圆；否则停留在边缘内侧
            if (_ballPosition.dx < -4.0) {
              _dockedSide = -1;
              _ballPosition = Offset(-_ballSize / 2, _ballPosition.dy);
            } else if (_ballPosition.dx > screenSize.width - _ballSize + 4.0) {
              _dockedSide = 1;
              _ballPosition = Offset(
                  screenSize.width - _ballSize / 2, _ballPosition.dy);
            } else {
              _dockedSide = 0;
              _ballPosition = Offset(
                _ballPosition.dx.clamp(6.0, screenSize.width - _ballSize - 6.0),
                _ballPosition.dy,
              );
            }
          });
        },
        onTap: () => _expandPanel(screenSize),
        child: Container(
          width: _ballSize,
          height: _ballSize,
          decoration: BoxDecoration(
            color: (isTyping
                    ? colorScheme.primary
                    : (isConnected ? Colors.teal.shade700 : Colors.grey.shade700))
                .withValues(alpha: isDocked ? 0.82 : 1.0),
            shape: BoxShape.circle,
            boxShadow: [
              BoxShadow(
                color: (isTyping
                        ? colorScheme.primary
                        : (isConnected ? Colors.teal : Colors.black))
                    .withValues(alpha: 0.32),
                blurRadius: 10,
                offset: const Offset(0, 4),
              ),
            ],
            border: Border.all(color: Colors.white, width: 2),
          ),
          child: isDocked
              ? Align(
                  alignment: _dockedSide == -1
                      ? Alignment.centerRight
                      : Alignment.centerLeft,
                  child: Padding(
                    padding: EdgeInsets.only(
                      right: _dockedSide == -1 ? 6 : 0,
                      left: _dockedSide == 1 ? 6 : 0,
                    ),
                    child: Icon(
                      isConnected ? Icons.bluetooth_connected : Icons.bluetooth,
                      color: Colors.white,
                      size: 16,
                    ),
                  ),
                )
              : Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      isConnected ? Icons.bluetooth_connected : Icons.bluetooth,
                      color: Colors.white,
                      size: 15,
                    ),
                    const SizedBox(height: 1),
                    Text(
                      isTyping
                          ? '${(ctrl.elapsedMs / 1000).toStringAsFixed(0)}s'
                          : (isConnected ? '已连接' : '未连接'),
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 10,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
        ),
      ),
    );
  }

  /// 展开的工作面板（支持顶部拖动手柄拖拽位置，自适应小窗与大窗）
  Widget _buildExpandedPanel(
    TypingProgressController ctrl,
    ColorScheme colorScheme,
    Size screenSize,
  ) {
    final ble = ref.watch(bleServiceProvider);
    final isConnected = ble.isConnected;
    final activeTiming = ref.watch(activeTimingControllerProvider);
    final presets = ref.watch(timingPresetsProvider);
    final miniGame = ref.watch(miniGameProvider);
    final showGameDock = miniGame.enabled && miniGame.isGameOpen;

    return LayoutBuilder(
      builder: (context, constraints) {
        final isWide = constraints.maxWidth >= 260;
        final pullThreshold = isWide ? 52.0 : 40.0;

        return Container(
          key: const ValueKey('typing-workbench'),
          decoration: BoxDecoration(
            color: colorScheme.surface,
            borderRadius: BorderRadius.circular(16),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.16),
                blurRadius: 18,
                offset: const Offset(0, 8),
              ),
            ],
            border: Border.all(
              color: colorScheme.outlineVariant.withValues(alpha: 0.65),
              width: 1.2,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 1. 顶部拖拽手柄 + 状态栏（整块顶栏可按住上下左右拖动位置，横条上下留白对称）
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onPanStart: (_) {
                  if (!_isDragging) setState(() => _isDragging = true);
                },
                onPanEnd: (_) {
                  if (_isDragging) setState(() => _isDragging = false);
                },
                onPanCancel: () {
                  if (_isDragging) setState(() => _isDragging = false);
                },
                onPanUpdate: (details) {
                  setState(() {
                    final curW = _effectiveWidth(screenSize);
                    final curH = _effectiveHeight(screenSize);
                    final newX = (_panelPosition.dx + details.delta.dx).clamp(
                      6.0,
                      (screenSize.width - curW - 6.0).clamp(6.0, double.infinity),
                    );
                    final newY = (_panelPosition.dy + details.delta.dy).clamp(
                      32.0,
                      (screenSize.height - curH - 16.0).clamp(32.0, double.infinity),
                    );
                    _panelPosition = Offset(newX, newY);
                    _ballPosition = Offset(
                      newX.clamp(6.0, screenSize.width - _ballSize - 6.0),
                      newY.clamp(36.0, screenSize.height - 100.0),
                    );
                    _dockedSide = 0;
                  });
                },
                child: Column(
                  children: [
                    // 顶部横条（距离顶缘与底缘留白对称，支持点击呼出上方气泡菜单）
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => _showHandleMenu(screenSize),
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(0, 7, 0, 5),
                        child: Center(
                          child: Container(
                            width: 32,
                            height: 3.5,
                            decoration: BoxDecoration(
                              color: colorScheme.onSurfaceVariant.withValues(alpha: 0.35),
                              borderRadius: BorderRadius.circular(2),
                            ),
                          ),
                        ),
                      ),
                    ),
                    Padding(
                      padding: EdgeInsets.fromLTRB(isWide ? 10 : 8, 0, isWide ? 10 : 8, isWide ? 7 : 4),
                      child: Row(
                        children: [
                          InkWell(
                            borderRadius: BorderRadius.circular(6),
                            onTap: () {
                              if (!isConnected) {
                                _openConnectSheet();
                              }
                            },
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  isConnected
                                      ? Icons.bluetooth_connected
                                      : Icons.bluetooth,
                                  size: isWide ? 16 : 14,
                                  color: isConnected ? Colors.teal : Colors.grey,
                                ),
                                const SizedBox(width: 4),
                                ConstrainedBox(
                                  constraints: BoxConstraints(maxWidth: isWide ? 130 : 46),
                                  child: Text(
                                    isConnected
                                        ? (isWide ? (ble.connectedName ?? '已连键盘') : '已连接')
                                        : (isWide ? '点击连接键盘' : '未连接'),
                                    style: TextStyle(
                                      fontSize: isWide ? 12.5 : 12.5,
                                      fontWeight: FontWeight.bold,
                                      color: isConnected
                                          ? Colors.teal.shade800
                                          : Colors.grey.shade700,
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const Spacer(),
                          // 窗口三按钮（顺序：最小化、最大化、关闭，使最边缘角上的关闭最好点击）
                          _buildWindowButton(
                            icon: Icons.remove_rounded,
                            tooltip: '最小化',
                            onTap: ctrl.isTyping ? null : _collapsePanel,
                            color: Colors.grey.shade700,
                            size: isWide ? 24 : 22,
                            iconSize: isWide ? 14 : 13,
                          ),
                          const SizedBox(width: 3),
                          _buildWindowButton(
                            icon: _isMaximized
                                ? Icons.fullscreen_exit_rounded
                                : Icons.crop_square_rounded,
                            tooltip: _isMaximized ? '还原' : '最大化',
                            onTap: () => _toggleMaximize(screenSize),
                            color: Colors.grey.shade700,
                            size: isWide ? 24 : 22,
                            iconSize: isWide ? 14 : 13,
                          ),
                          const SizedBox(width: 3),
                          _buildWindowButton(
                            icon: Icons.close_rounded,
                            tooltip: ctrl.isTyping ? '正在输入，暂不可关闭' : '关闭',
                            onTap: ctrl.isTyping ? null : _closeOverlayPermanently,
                            color: Colors.red.shade700,
                            size: isWide ? 24 : 22,
                            iconSize: isWide ? 14 : 13,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),

              // 悬浮窗内部内嵌确认关闭对话框（柔和灰底警告，无刺眼大红和感叹号）
              if (_isConfirmingClose) ...[
                Container(
                  padding: const EdgeInsets.all(12),
                  color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.35),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Text(
                        '确认关闭悬浮窗？',
                        style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '关闭后悬浮窗将退出。可在「蓝牙与键盘」设置中重新开启。',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: colorScheme.onSurfaceVariant,
                          height: 1.35,
                        ),
                      ),
                      const SizedBox(height: 6),
                      InkWell(
                        borderRadius: BorderRadius.circular(4),
                        onTap: () => setState(
                            () => _confirmCloseDontAsk = !_confirmCloseDontAsk),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Checkbox(
                              value: _confirmCloseDontAsk,
                              visualDensity: VisualDensity.compact,
                              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              onChanged: (v) => setState(
                                  () => _confirmCloseDontAsk = v ?? false),
                            ),
                            const SizedBox(width: 4),
                            const Text('下次不再提示', style: TextStyle(fontSize: 11.5)),
                          ],
                        ),
                      ),
                      const SizedBox(height: 6),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          TextButton(
                            style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                            onPressed: () =>
                                setState(() => _isConfirmingClose = false),
                            child: const Text('取消', style: TextStyle(fontSize: 12)),
                          ),
                          const SizedBox(width: 8),
                          TextButton(
                            style: TextButton.styleFrom(
                              foregroundColor: Colors.red.shade700,
                              visualDensity: VisualDensity.compact,
                            ),
                            onPressed: () async {
                              if (_confirmCloseDontAsk) {
                                final settingsRepo =
                                    ref.read(settingsRepositoryProvider);
                                await settingsRepo.set(
                                    'floating_close_dont_ask', 'true');
                              }
                              await _performCloseOverlay();
                            },
                            child: const Text(
                              '确认关闭',
                              style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
              ],

              // 2-4. 主体区域：下拉揭示「二楼」小游戏（通过位移不挤压内部布局，零溢出）
              Expanded(
                child: ClipRect(
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      if (miniGame.enabled && _overlayPullExtent > 0)
                        Positioned(
                          top: 0,
                          left: 0,
                          right: 0,
                          child: SecondFloorIndicator(
                            pullExtent: _overlayPullExtent,
                            threshold: pullThreshold,
                            armed: _overlayPullArmed,
                            pullLabel: showGameDock ? '继续下拉收起' : '继续下拉',
                            armedLabel: showGameDock ? '松手收起' : '松手进入',
                            compact: true,
                          ),
                        ),
                      Transform.translate(
                        offset: Offset(0, _overlayPullExtent),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            GestureDetector(
                              behavior: HitTestBehavior.translucent,
                              onVerticalDragUpdate: !miniGame.enabled
                                  ? null
                                  : (details) {
                                      if (details.delta.dy > 0 ||
                                          _overlayPullExtent > 0) {
                                        final next = (_overlayPullExtent +
                                                details.delta.dy * 0.58)
                                            .clamp(0.0, 68.0);
                                        final armed = next >= pullThreshold;
                                        if (armed && !_overlayPullArmed) {
                                          HapticFeedback.mediumImpact();
                                        }
                                        setState(() {
                                          _overlayPullExtent = next;
                                          _overlayPullArmed = armed;
                                        });
                                      }
                                    },
                              onVerticalDragEnd: !miniGame.enabled
                                  ? null
                                  : (_) {
                                      final trigger = _overlayPullArmed;
                                      setState(() {
                                        _overlayPullExtent = 0.0;
                                        _overlayPullArmed = false;
                                      });
                                      if (trigger) {
                                        if (showGameDock) {
                                          _closeGameMode();
                                        } else {
                                          ref
                                              .read(miniGameProvider.notifier)
                                              .openGame();
                                        }
                                      }
                                    },
                              onVerticalDragCancel: !miniGame.enabled
                                  ? null
                                  : () {
                                      if (_overlayPullExtent != 0 ||
                                          _overlayPullArmed) {
                                        setState(() {
                                          _overlayPullExtent = 0.0;
                                          _overlayPullArmed = false;
                                        });
                                      }
                                    },
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  // 2. 上半部：打字实时仪表盘
                                  _buildUpperDashboard(
                                      ctrl, colorScheme, isWide),

                                  const Divider(height: 1),

                                  // 3. 中部：输入速度方形阵列快切栏
                                  _buildSpeedSquaresBar(activeTiming, presets,
                                      colorScheme, isWide),

                                  const Divider(height: 1),

                                  // 3.5 中部：输入编码独立折叠快切栏
                                  _buildInputModeBar(
                                      activeTiming, colorScheme, isWide),

                                  const Divider(height: 1),

                                  // 4. 下半部：功能切换 Tab 与具体工作区
                                  Padding(
                                    padding: EdgeInsets.symmetric(
                                        horizontal: isWide ? 10 : 6,
                                        vertical: isWide ? 6 : 4),
                                    child: Container(
                                      height: isWide ? 30 : 28,
                                      padding: const EdgeInsets.all(2),
                                      decoration: BoxDecoration(
                                        color: colorScheme
                                            .surfaceContainerHighest
                                            .withValues(alpha: 0.45),
                                        borderRadius: BorderRadius.circular(6),
                                      ),
                                      child: Row(
                                        children: [
                                          Expanded(
                                            child: InkWell(
                                              borderRadius:
                                                  BorderRadius.circular(5),
                                              onTap: () => setState(
                                                  () => _currentTab = 0),
                                              child: Container(
                                                alignment: Alignment.center,
                                                decoration: BoxDecoration(
                                                  color: _currentTab == 0
                                                      ? colorScheme.surface
                                                      : Colors.transparent,
                                                  borderRadius:
                                                      BorderRadius.circular(5),
                                                  boxShadow: _currentTab == 0
                                                      ? [
                                                          BoxShadow(
                                                            color: Colors.black
                                                                .withValues(
                                                                    alpha:
                                                                        0.06),
                                                            blurRadius: 2,
                                                          )
                                                        ]
                                                      : null,
                                                ),
                                                child: Row(
                                                  mainAxisAlignment:
                                                      MainAxisAlignment.center,
                                                  children: [
                                                    Icon(
                                                      Icons.send_rounded,
                                                      size: isWide ? 13 : 12,
                                                      color: _currentTab == 0
                                                          ? colorScheme.primary
                                                          : Colors.grey,
                                                    ),
                                                    const SizedBox(width: 3),
                                                    Text(
                                                      isWide ? '发送文字' : '文字',
                                                      style: TextStyle(
                                                        fontSize:
                                                            isWide ? 12 : 11.5,
                                                        fontWeight:
                                                            _currentTab == 0
                                                                ? FontWeight
                                                                    .bold
                                                                : FontWeight
                                                                    .normal,
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                            ),
                                          ),
                                          Expanded(
                                            child: InkWell(
                                              borderRadius:
                                                  BorderRadius.circular(5),
                                              onTap: () => setState(
                                                  () => _currentTab = 1),
                                              child: Container(
                                                alignment: Alignment.center,
                                                decoration: BoxDecoration(
                                                  color: _currentTab == 1
                                                      ? colorScheme.surface
                                                      : Colors.transparent,
                                                  borderRadius:
                                                      BorderRadius.circular(5),
                                                  boxShadow: _currentTab == 1
                                                      ? [
                                                          BoxShadow(
                                                            color: Colors.black
                                                                .withValues(
                                                                    alpha:
                                                                        0.06),
                                                            blurRadius: 2,
                                                          )
                                                        ]
                                                      : null,
                                                ),
                                                child: Row(
                                                  mainAxisAlignment:
                                                      MainAxisAlignment.center,
                                                  children: [
                                                    Icon(
                                                      Icons.auto_fix_high,
                                                      size: isWide ? 13 : 12,
                                                      color: _currentTab == 1
                                                          ? colorScheme.primary
                                                          : Colors.grey,
                                                    ),
                                                    const SizedBox(width: 3),
                                                    Text(
                                                      isWide ? '快捷动作' : '动作',
                                                      style: TextStyle(
                                                        fontSize:
                                                            isWide ? 12 : 11.5,
                                                        fontWeight:
                                                            _currentTab == 1
                                                                ? FontWeight
                                                                    .bold
                                                                : FontWeight
                                                                    .normal,
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            if (showGameDock && isWide) ...[
                              Padding(
                                padding:
                                    const EdgeInsets.fromLTRB(10, 0, 10, 6),
                                child: _currentTab == 0
                                    ? _buildCompactQuickTextRow(colorScheme)
                                    : _buildCompactPresetActionsStrip(
                                        colorScheme),
                              ),
                              Expanded(
                                child: MiniGameDock(onClose: _closeGameMode),
                              ),
                            ] else
                              Expanded(
                                child: Padding(
                                  padding: EdgeInsets.fromLTRB(
                                    isWide ? 10 : 6,
                                    0,
                                    isWide ? 10 : 6,
                                    isWide ? 10 : 6,
                                  ),
                                  child: _currentTab == 0
                                      ? _buildQuickTextTab(colorScheme, isWide)
                                      : _buildPresetActionsTab(
                                          colorScheme, isWide),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  /// 上半部仪表盘：无打字时简单显示，打字时平滑展开详细指标与急停
  Widget _buildUpperDashboard(
    TypingProgressController ctrl,
    ColorScheme colorScheme,
    bool isWide,
  ) {
    if (!ctrl.isTyping) {
      return Container(
        padding: EdgeInsets.symmetric(horizontal: isWide ? 12 : 8, vertical: isWide ? 6 : 4),
        color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.22),
        child: Row(
          children: [
            Icon(Icons.keyboard_outlined, size: isWide ? 15 : 13, color: colorScheme.primary),
            const SizedBox(width: 5),
            Expanded(
              child: Text(
                isWide ? '当前没有输入正在进行' : '就绪',
                style: TextStyle(fontSize: isWide ? 12 : 12.5, color: Colors.blueGrey),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      );
    }

    final elapsedSec = ctrl.elapsedMs ~/ 1000;

    return Container(
      padding: EdgeInsets.symmetric(horizontal: isWide ? 10 : 6, vertical: isWide ? 8 : 5),
      color: colorScheme.primary.withValues(alpha: 0.06),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              SizedBox(
                width: 9,
                height: 9,
                child: CircularProgressIndicator(
                  strokeWidth: 1.8,
                  color: colorScheme.primary,
                ),
              ),
              const SizedBox(width: 5),
              Expanded(
                child: Text(
                  ctrl.title.isNotEmpty ? ctrl.title : '输入进行中',
                  style: TextStyle(
                    fontSize: isWide ? 12 : 12,
                    fontWeight: FontWeight.bold,
                    color: colorScheme.onSurface,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Text(
                '已用${elapsedSec}s',
                style: TextStyle(
                  fontSize: isWide ? 10 : 10,
                  color: colorScheme.primary,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
          const SizedBox(height: 5),
          _buildQuickStopButton(ctrl),
        ],
      ),
    );
  }

  /// 中部：输入速度折叠条（默认仅显示当前速度 + 展开图标；展开后展示自适应方块）
  Widget _buildSpeedSquaresBar(
    ActiveTimingState activeTiming,
    List<TimingPreset> presets,
    ColorScheme colorScheme,
    bool isWide,
  ) {
    return Container(
      color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.15),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: () {
              setState(() {
                _isSpeedSquaresExpanded = !_isSpeedSquaresExpanded;
              });
            },
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: isWide ? 10 : 8, vertical: isWide ? 7 : 5),
              child: Row(
                children: [
                  const Icon(Icons.speed, size: 14, color: Colors.blueGrey),
                  const SizedBox(width: 4),
                  Text(
                    '当前输入速度：',
                    style: TextStyle(
                      fontSize: isWide ? 13 : 12,
                      fontWeight: FontWeight.bold,
                      color: Colors.blueGrey,
                    ),
                  ),
                  Expanded(
                    child: Text(
                      '${activeTiming.estimatedCharsPerSec.toStringAsFixed(0)} 字/秒',
                      style: TextStyle(
                        fontSize: isWide ? 13 : 12,
                        fontWeight: FontWeight.bold,
                        color: colorScheme.primary,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  Icon(
                    _isSpeedSquaresExpanded
                        ? Icons.keyboard_arrow_up_rounded
                        : Icons.keyboard_arrow_down_rounded,
                    size: 16,
                    color: Colors.blueGrey,
                  ),
                ],
              ),
            ),
          ),
          if (_isSpeedSquaresExpanded)
            Padding(
              padding: EdgeInsets.fromLTRB(isWide ? 12 : 6, 0, isWide ? 12 : 6, isWide ? 10 : 6),
              child: SpeedPresetSquareGrid(
                compact: !isWide,
                scrollController: _speedScrollCtrl,
              ),
            ),
        ],
      ),
    );
  }

  /// 中部：输入编码独立折叠条（与输入速度互不联动，各自展开/收起）
  Widget _buildInputModeBar(
    ActiveTimingState activeTiming,
    ColorScheme colorScheme,
    bool isWide,
  ) {
    final currentMode = activeTiming.inputMode;
    return Container(
      color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.15),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            key: const ValueKey('overlay-input-mode-toggle'),
            onTap: () {
              setState(() {
                _isInputModeExpanded = !_isInputModeExpanded;
              });
            },
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: isWide ? 10 : 8,
                vertical: isWide ? 7 : 5,
              ),
              child: Row(
                children: [
                  const Icon(Icons.translate_rounded, size: 14, color: Colors.blueGrey),
                  const SizedBox(width: 4),
                  Text(
                    '输入编码：',
                    style: TextStyle(
                      fontSize: isWide ? 13 : 12,
                      fontWeight: FontWeight.bold,
                      color: Colors.blueGrey,
                    ),
                  ),
                  Expanded(
                    child: Text(
                      currentMode.shortLabel,
                      style: TextStyle(
                        fontSize: isWide ? 13 : 12,
                        fontWeight: FontWeight.bold,
                        color: colorScheme.primary,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  Icon(
                    _isInputModeExpanded
                        ? Icons.keyboard_arrow_up_rounded
                        : Icons.keyboard_arrow_down_rounded,
                    size: 16,
                    color: Colors.blueGrey,
                  ),
                ],
              ),
            ),
          ),
          if (_isInputModeExpanded)
            Padding(
              padding: EdgeInsets.fromLTRB(
                isWide ? 12 : 6,
                0,
                isWide ? 12 : 6,
                isWide ? 10 : 6,
              ),
              child: isWide
                  ? Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: KeyboardInputMode.values
                          .map((mode) => _buildInputModeChip(
                                mode: mode,
                                isSelected: mode == currentMode,
                                colorScheme: colorScheme,
                                compact: false,
                              ))
                          .toList(),
                    )
                  : SizedBox(
                      height: 30,
                      child: Scrollbar(
                        controller: _inputModeScrollCtrl,
                        thumbVisibility: true,
                        thickness: 3,
                        radius: const Radius.circular(2),
                        child: ListView.separated(
                          controller: _inputModeScrollCtrl,
                          scrollDirection: Axis.horizontal,
                          padding: const EdgeInsets.only(bottom: 4),
                          itemCount: KeyboardInputMode.values.length,
                          separatorBuilder: (_, _) => const SizedBox(width: 4),
                          itemBuilder: (context, index) {
                            final mode = KeyboardInputMode.values[index];
                            return _buildInputModeChip(
                              mode: mode,
                              isSelected: mode == currentMode,
                              colorScheme: colorScheme,
                              compact: true,
                            );
                          },
                        ),
                      ),
                    ),
            ),
        ],
      ),
    );
  }

  Widget _buildInputModeChip({
    required KeyboardInputMode mode,
    required bool isSelected,
    required ColorScheme colorScheme,
    required bool compact,
  }) {
    final radius = compact ? 6.0 : 8.0;
    return InkWell(
      borderRadius: BorderRadius.circular(radius),
      onTap: () async {
        await ref.read(activeTimingControllerProvider.notifier).setInputMode(mode);
        if (!mounted) return;
        showAppToast(context, '已切换编码：${mode.shortLabel}');
      },
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 7 : 10,
          vertical: compact ? 3 : 5,
        ),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: isSelected ? colorScheme.primary : colorScheme.surface,
          borderRadius: BorderRadius.circular(radius),
          border: Border.all(
            color: isSelected ? colorScheme.primary : colorScheme.outlineVariant,
            width: isSelected ? 1.5 : 1.0,
          ),
        ),
        child: Text(
          mode.shortLabel,
          maxLines: 1,
          style: TextStyle(
            fontSize: compact ? 10.5 : 12,
            fontWeight: FontWeight.w600,
            color: isSelected ? colorScheme.onPrimary : colorScheme.onSurface,
          ),
        ),
      ),
    );
  }

  /// 上下两处急停使用相同的尺寸、样式和操作。
  Widget _buildQuickStopButton(TypingProgressController ctrl) {
    final colorScheme = Theme.of(context).colorScheme;
    return SizedBox(
      height: 36,
      child: FilledButton.icon(
        style: FilledButton.styleFrom(
          backgroundColor: colorScheme.error,
          foregroundColor: colorScheme.onError,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          padding: EdgeInsets.zero,
          minimumSize: const Size(double.infinity, 36),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(6),
          ),
        ),
        icon: const Icon(Icons.stop_circle_outlined, size: 16),
        label: const Text(
          '紧急停止',
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.bold,
          ),
        ),
        onPressed: () async {
          await ctrl.emergencyStop();
          if (mounted) showAppToast(context, '已发送急停指令，打字已中断');
        },
      ),
    );
  }

  /// Tab 1：快速文字贴入
  Widget _buildQuickTextTab(ColorScheme colorScheme, bool isWide) {
    final typingCtrl = ref.watch(typingProgressControllerProvider);
    final isTyping = typingCtrl.isTyping;

    if (!isWide) {
      // 小窗：输入框自适应填满剩余高度（静息无空隙，急停出现后自动收缩不溢出）
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: TextField(
              controller: _quickTextCtrl,
              maxLines: null,
              expands: true,
              textAlignVertical: TextAlignVertical.top,
              enableInteractiveSelection: true,
              style: const TextStyle(fontSize: 12.5, height: 1.35),
              decoration: InputDecoration(
                hintText: '输入文字...',
                hintStyle: const TextStyle(fontSize: 12),
                isDense: true,
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(6)),
                contentPadding: const EdgeInsets.symmetric(horizontal: 7, vertical: 6),
              ),
            ),
          ),
          const SizedBox(height: 5),
          isTyping
              ? _buildQuickStopButton(typingCtrl)
              : SizedBox(
                  height: 30,
                  child: FilledButton(
                    style: FilledButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: EdgeInsets.zero,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
                    ),
                    onPressed: _sendQuickText,
                    child: const Text(
                      '发送文字',
                      style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.bold),
                    ),
                  ),
                ),
        ],
      );
    }

    // 大窗状态：自适应铺满高度
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: TextField(
            controller: _quickTextCtrl,
            maxLines: null,
            expands: true,
            textAlignVertical: TextAlignVertical.top,
            enableInteractiveSelection: true,
            style: const TextStyle(fontSize: 13, height: 1.35),
            decoration: InputDecoration(
              hintText: '输入需要贴入的文字...',
              isDense: true,
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
              contentPadding: const EdgeInsets.all(10),
            ),
          ),
        ),
        const SizedBox(height: 8),
        isTyping
            ? _buildQuickStopButton(typingCtrl)
            : FilledButton.icon(
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(vertical: 9),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                ),
                icon: const Icon(Icons.send_rounded, size: 15),
                label: const Text(
                  '发送文字',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
                ),
                onPressed: _sendQuickText,
              ),
      ],
    );
  }

  /// 大窗游戏模式下的紧凑文字输入框（保留所有输入与发送/急停功能，让出下方游戏空间）
  Widget _buildCompactQuickTextRow(ColorScheme colorScheme) {
    final typingCtrl = ref.watch(typingProgressControllerProvider);
    final isTyping = typingCtrl.isTyping;

    return SizedBox(
      height: 52,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: TextField(
              controller: _quickTextCtrl,
              maxLines: 2,
              minLines: 2,
              enableInteractiveSelection: true,
              style: const TextStyle(fontSize: 12.5, height: 1.25),
              decoration: InputDecoration(
                hintText: '输入需要贴入的文字...',
                hintStyle: const TextStyle(fontSize: 12),
                isDense: true,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
              ),
            ),
          ),
          const SizedBox(width: 6),
          SizedBox(
            width: 74,
            child: isTyping
                ? FilledButton(
                    style: FilledButton.styleFrom(
                      backgroundColor: colorScheme.error,
                      foregroundColor: colorScheme.onError,
                      padding: EdgeInsets.zero,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                    onPressed: () async {
                      await typingCtrl.emergencyStop();
                      if (mounted) showAppToast(context, '已发送急停指令，打字已中断');
                    },
                    child: const Text(
                      '急停',
                      style:
                          TextStyle(fontSize: 12.5, fontWeight: FontWeight.bold),
                    ),
                  )
                : FilledButton(
                    style: FilledButton.styleFrom(
                      padding: EdgeInsets.zero,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                    onPressed: _sendQuickText,
                    child: const Text(
                      '发送',
                      style:
                          TextStyle(fontSize: 12.5, fontWeight: FontWeight.bold),
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  /// 大窗游戏模式下的紧凑快捷动作条
  Widget _buildCompactPresetActionsStrip(ColorScheme colorScheme) {
    final presets = ref.watch(typingBlockPresetsProvider);

    return SizedBox(
      height: 44,
      child: Row(
        children: [
          Expanded(
            child: presets.isEmpty
                ? const Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      '暂无快捷动作',
                      style: TextStyle(fontSize: 12, color: Colors.grey),
                    ),
                  )
                : ListView.separated(
                    scrollDirection: Axis.horizontal,
                    itemCount: presets.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 6),
                    itemBuilder: (ctx, i) {
                      final item = presets[i];
                      return InkWell(
                        borderRadius: BorderRadius.circular(7),
                        onTap: () => _triggerPresetBlock(item),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 9),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: colorScheme.surfaceContainerHighest
                                .withValues(alpha: 0.35),
                            borderRadius: BorderRadius.circular(7),
                            border: Border.all(
                              color: colorScheme.outlineVariant
                                  .withValues(alpha: 0.4),
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.play_circle_fill,
                                size: 14,
                                color: Colors.deepOrange,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                item.name,
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
          const SizedBox(width: 4),
          IconButton(
            visualDensity: VisualDensity.compact,
            iconSize: 16,
            tooltip: '管理快捷动作',
            onPressed: _openPresetsSheet,
            icon: const Icon(Icons.tune),
          ),
        ],
      ),
    );
  }

  /// Tab 2：快捷动作（按键精灵）
  Widget _buildPresetActionsTab(ColorScheme colorScheme, bool isWide) {
    final presets = ref.watch(typingBlockPresetsProvider);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: PullToGameFloor(
            compact: true,
            triggerThreshold: isWide ? 54.0 : 42.0,
            child: presets.isEmpty
                ? SingleChildScrollView(
                    physics: PullToGameFloor.physics,
                    child: const SizedBox(
                      height: 110,
                      child: Center(
                        child: Text(
                          '暂无快捷动作',
                          style: TextStyle(fontSize: 12, color: Colors.grey),
                        ),
                      ),
                    ),
                  )
                : ListView.separated(
                    physics: PullToGameFloor.physics,
                    padding: EdgeInsets.zero,
                    itemCount: presets.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 4),
                    itemBuilder: (ctx, i) {
                      final item = presets[i];
                      return InkWell(
                        borderRadius: BorderRadius.circular(6),
                        onTap: () => _triggerPresetBlock(item),
                        child: Container(
                          padding: EdgeInsets.symmetric(
                            horizontal: isWide ? 8 : 6,
                            vertical: isWide ? 6 : 4,
                          ),
                          decoration: BoxDecoration(
                            color: colorScheme.surfaceContainerHighest
                                .withValues(alpha: 0.3),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(
                              color: colorScheme.outlineVariant
                                  .withValues(alpha: 0.35),
                            ),
                          ),
                          child: Row(
                            children: [
                              Icon(
                                Icons.play_circle_fill,
                                size: isWide ? 16 : 14,
                                color: Colors.deepOrange,
                              ),
                              const SizedBox(width: 5),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      item.name,
                                      style: TextStyle(
                                        fontSize: isWide ? 12.5 : 12.5,
                                        fontWeight: FontWeight.bold,
                                      ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    if (isWide && item.stepsPreview.isNotEmpty) ...[
                                      Text(
                                        item.stepsPreview,
                                        style: const TextStyle(
                                          fontSize: 10,
                                          fontFamily: 'monospace',
                                          color: Colors.grey,
                                        ),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                              if (isWide)
                                const Icon(Icons.chevron_right, size: 14, color: Colors.grey),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ),
        if (isWide) ...[
          const SizedBox(height: 6),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 6),
              ),
              icon: const Icon(Icons.tune, size: 14),
              label: const Text('管理快捷动作', style: TextStyle(fontSize: 11)),
              onPressed: _openPresetsSheet,
            ),
          ),
        ],
      ],
    );
  }
}
