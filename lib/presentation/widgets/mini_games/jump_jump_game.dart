import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../providers/mini_game_provider.dart';

enum _JumpPhase { idle, charging, jumping, falling, gameOver }

class _Platform {
  final double x;
  final double z;
  final double size;
  final double height;
  final int colorIndex;
  final bool isRound;
  final int bonusType; // 0 普通, 1 环形+5, 2 星标+10

  const _Platform({
    required this.x,
    required this.z,
    required this.size,
    required this.height,
    required this.colorIndex,
    required this.isRound,
    this.bonusType = 0,
  });

  JumpPlatformSnapshot toSnapshot() => JumpPlatformSnapshot(
        x: x,
        z: z,
        size: size,
        height: height,
        colorIndex: colorIndex,
        isRound: isRound,
        bonusType: bonusType,
      );

  factory _Platform.fromSnapshot(JumpPlatformSnapshot s) => _Platform(
        x: s.x,
        z: s.z,
        size: s.size,
        height: s.height,
        colorIndex: s.colorIndex,
        isRound: s.isRound,
        bonusType: s.bonusType,
      );
}

class _FloatBadge {
  final String text;
  final double worldX;
  final double worldZ;
  final Color color;
  double age = 0;

  _FloatBadge({
    required this.text,
    required this.worldX,
    required this.worldZ,
    required this.color,
  });
}

class _RippleEffect {
  final double worldX;
  final double worldZ;
  final double topY;
  final Color color;
  double age = 0;

  _RippleEffect({
    required this.worldX,
    required this.worldZ,
    required this.topY,
    required this.color,
  });
}

class JumpJumpGame extends ConsumerStatefulWidget {
  const JumpJumpGame({super.key});

  @override
  ConsumerState<JumpJumpGame> createState() => _JumpJumpGameState();
}

class _JumpJumpGameState extends ConsumerState<JumpJumpGame>
    with SingleTickerProviderStateMixin {
  static const double _maxChargeSec = 1.45;
  static const double _distancePerSec = 265.0;
  static const double _jumpDurationSec = 0.44;
  static const double _fallDurationSec = 0.36;

  final _rng = math.Random();
  final _focusNode = FocusNode();

  late final Ticker _ticker;
  Duration _lastElapsed = Duration.zero;
  late final MiniGameNotifier _notifier;

  _JumpPhase _phase = _JumpPhase.idle;
  int _score = 0;
  int _centerStreak = 0;

  final List<_Platform> _platforms = [];
  int _currentIndex = 0;
  bool _nextAlongX = true;

  // 棋子世界坐标与动画状态
  double _playerX = 0;
  double _playerZ = 0;
  double _playerY = 0;
  double _chargeTime = 0;
  double _jumpTime = 0;
  double _jumpStartX = 0;
  double _jumpStartZ = 0;
  double _jumpTargetX = 0;
  double _jumpTargetZ = 0;
  double _jumpPeakH = 95;
  double _jumpRotation = 0;

  // 跌落动画状态
  double _fallTime = 0;
  double _fallTiltDir = 1.0;
  double _gameOverCooldown = 0;

  // 相机平滑跟随（世界平面中心点）
  double _camX = 0;
  double _camZ = 0;
  double _targetCamX = 0;
  double _targetCamZ = 0;

  // 特效
  final List<_FloatBadge> _badges = [];
  final List<_RippleEffect> _ripples = [];
  bool _spaceHeld = false;

  @override
  void initState() {
    super.initState();
    _notifier = ref.read(miniGameProvider.notifier);

    final saved = ref.read(miniGameProvider).jumpSaved;
    if (saved != null && saved.platforms.length >= 2) {
      _restoreSaved(saved);
    } else {
      _startNewGame(saveState: false);
    }

    _ticker = createTicker(_onTick)..start();
  }

  @override
  void dispose() {
    if (_phase == _JumpPhase.idle || _phase == _JumpPhase.charging) {
      if (_score > 0) {
        _persistBoard();
      }
    }
    _ticker.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _restoreSaved(JumpSavedState saved) {
    _platforms
      ..clear()
      ..addAll(saved.platforms.map(_Platform.fromSnapshot));
    _currentIndex = saved.currentIndex.clamp(0, _platforms.length - 2);
    _nextAlongX = saved.nextAlongX;
    _score = saved.score;
    _centerStreak = saved.centerStreak;
    _playerX = saved.playerX;
    _playerZ = saved.playerZ;
    _playerY = 0;
    _phase = _JumpPhase.idle;
    _updateCameraTarget(snap: true);
  }

  void _startNewGame({bool saveState = true}) {
    _platforms.clear();
    _badges.clear();
    _ripples.clear();
    _score = 0;
    _centerStreak = 0;
    _currentIndex = 0;
    _nextAlongX = true;

    const first = _Platform(
      x: 0,
      z: 0,
      size: 84,
      height: 44,
      colorIndex: 0,
      isRound: false,
    );
    _platforms.add(first);
    _spawnNextPlatform();

    _playerX = first.x;
    _playerZ = first.z;
    _playerY = 0;
    _chargeTime = 0;
    _jumpRotation = 0;
    _phase = _JumpPhase.idle;
    _updateCameraTarget(snap: true);

    if (saveState) {
      _notifier.saveJumpState(null);
    }
    setState(() {});
  }

  void _spawnNextPlatform() {
    final prev = _platforms.last;
    _nextAlongX = _platforms.length == 1 ? true : _rng.nextBool();

    // 随分数略微缩小平台，增加趣味但保持舒适下限
    final shrink = (_score * 0.45).clamp(0.0, 22.0);
    final size = (82.0 - shrink + (_rng.nextDouble() * 14 - 7)).clamp(52.0, 86.0);
    final minDist = (prev.size + size) * 0.5 + 32.0;
    final maxDist = minDist + 105.0;
    final dist = minDist + _rng.nextDouble() * (maxDist - minDist);

    final nx = _nextAlongX ? prev.x + dist : prev.x;
    final nz = _nextAlongX ? prev.z : prev.z + dist;
    final colorIdx = (prev.colorIndex + 1 + _rng.nextInt(6)) % _palette.length;
    final isRound = _rng.nextDouble() < 0.34;

    int bonusType = 0;
    final bonusRoll = _rng.nextDouble();
    if (_score >= 3 && bonusRoll < 0.14) {
      bonusType = bonusRoll < 0.04 ? 2 : 1;
    }

    _platforms.add(
      _Platform(
        x: nx,
        z: nz,
        size: size,
        height: 40.0 + (_rng.nextDouble() * 8 - 4),
        colorIndex: colorIdx,
        isRound: isRound,
        bonusType: bonusType,
      ),
    );
  }

  void _updateCameraTarget({bool snap = false}) {
    final cur = _platforms[_currentIndex];
    final next = _platforms[_currentIndex + 1];
    _targetCamX = (cur.x + next.x) * 0.5;
    _targetCamZ = (cur.z + next.z) * 0.5;
    if (snap) {
      _camX = _targetCamX;
      _camZ = _targetCamZ;
    }
  }

  void _persistBoard() {
    // 只保留最近 4 个历史平台 + 当前 + 下一个，控制 JSON 极轻量
    final startIdx = math.max(0, _currentIndex - 3);
    final trimmed = _platforms.sublist(startIdx);
    final newCurrentIndex = _currentIndex - startIdx;
    _notifier.saveJumpState(
      JumpSavedState(
        score: _score,
        centerStreak: _centerStreak,
        playerX: _playerX,
        playerZ: _playerZ,
        currentIndex: newCurrentIndex,
        nextAlongX: _nextAlongX,
        platforms: trimmed.map((p) => p.toSnapshot()).toList(),
      ),
    );
  }

  void _beginCharge() {
    if (!_focusNode.hasFocus) {
      _focusNode.requestFocus();
    }
    if (_phase == _JumpPhase.gameOver) {
      if (_gameOverCooldown <= 0) {
        _startNewGame();
      }
      return;
    }
    if (_phase != _JumpPhase.idle) return;
    _phase = _JumpPhase.charging;
    _chargeTime = 0;
    HapticFeedback.selectionClick();
    setState(() {});
  }

  void _releaseCharge() {
    if (_phase != _JumpPhase.charging) return;
    final clampedCharge = _chargeTime.clamp(0.05, _maxChargeSec);
    final dist = clampedCharge * _distancePerSec;

    final cur = _platforms[_currentIndex];
    final next = _platforms[_currentIndex + 1];
    final alongX = (next.x - cur.x).abs() >= (next.z - cur.z).abs();

    _jumpStartX = _playerX;
    _jumpStartZ = _playerZ;
    _jumpTargetX = alongX ? _playerX + dist : _playerX;
    _jumpTargetZ = alongX ? _playerZ : _playerZ + dist;
    _jumpPeakH = 72.0 + dist * 0.24;
    _jumpTime = 0;
    _jumpRotation = 0;
    _phase = _JumpPhase.jumping;
    setState(() {});
  }

  bool _isPointOnPlatform(double x, double z, _Platform p, {double margin = 5}) {
    final half = p.size * 0.5 + margin;
    final dx = x - p.x;
    final dz = z - p.z;
    if (p.isRound) {
      return dx * dx + dz * dz <= half * half;
    }
    return dx.abs() <= half && dz.abs() <= half;
  }

  void _resolveLanding() {
    final cur = _platforms[_currentIndex];
    final next = _platforms[_currentIndex + 1];

    // 1. 成功跳到下一个平台
    if (_isPointOnPlatform(_playerX, _playerZ, next)) {
      final dxCenter = _playerX - next.x;
      final dzCenter = _playerZ - next.z;
      final distToCenter = math.sqrt(dxCenter * dxCenter + dzCenter * dzCenter);
      final isBullseye = distToCenter <= next.size * 0.19;

      int gained;
      if (isBullseye) {
        _centerStreak += 1;
        gained = _centerStreak * 2;
      } else {
        _centerStreak = 0;
        gained = 1;
      }

      if (next.bonusType == 1) {
        gained += 5;
      } else if (next.bonusType == 2) {
        gained += 10;
      }

      _score += gained;
      _currentIndex += 1;
      _playerY = 0;
      _jumpRotation = 0;
      _phase = _JumpPhase.idle;

      _ripples.add(
        _RippleEffect(
          worldX: _playerX,
          worldZ: _playerZ,
          topY: 0,
          color: isBullseye ? const Color(0xFFFFB703) : Colors.white,
        ),
      );

      _badges.add(
        _FloatBadge(
          text: isBullseye && _centerStreak > 1
              ? '+$gained  连击×$_centerStreak'
              : '+$gained',
          worldX: _playerX,
          worldZ: _playerZ,
          color: isBullseye
              ? const Color(0xFFFF9F1C)
              : (next.bonusType > 0
                  ? const Color(0xFF0EA5E9)
                  : const Color(0xFF2B2D42)),
        ),
      );

      // 补充新平台并裁剪过旧平台
      _spawnNextPlatform();
      if (_currentIndex > 5) {
        _platforms.removeAt(0);
        _currentIndex -= 1;
      }
      _updateCameraTarget();

      _notifier.reportJumpScore(_score, centerStreak: _centerStreak);
      _persistBoard();

      if (isBullseye) {
        HapticFeedback.mediumImpact();
      } else {
        HapticFeedback.lightImpact();
      }
      return;
    }

    // 2. 仍在当前平台上（蓄力太短）
    if (_isPointOnPlatform(_playerX, _playerZ, cur)) {
      _playerY = 0;
      _jumpRotation = 0;
      _phase = _JumpPhase.idle;
      HapticFeedback.selectionClick();
      return;
    }

    // 3. 踩空跌落
    final alongX = (next.x - cur.x).abs() >= (next.z - cur.z).abs();
    _fallTiltDir = alongX ? 1.0 : -1.0;
    _fallTime = 0;
    _phase = _JumpPhase.falling;
    _notifier.reportJumpScore(_score, centerStreak: _centerStreak);
    _notifier.saveJumpState(null);
    HapticFeedback.heavyImpact();
  }

  void _onTick(Duration elapsed) {
    final dt = _lastElapsed == Duration.zero
        ? 0.016
        : ((elapsed - _lastElapsed).inMicroseconds / 1e6).clamp(0.0, 0.045);
    _lastElapsed = elapsed;

    bool dirty = false;

    // 相机插值跟随
    final camLerp = (dt * 6.5).clamp(0.0, 1.0);
    if ((_camX - _targetCamX).abs() > 0.1 ||
        (_camZ - _targetCamZ).abs() > 0.1) {
      _camX += (_targetCamX - _camX) * camLerp;
      _camZ += (_targetCamZ - _camZ) * camLerp;
      dirty = true;
    }

    if (_phase == _JumpPhase.charging) {
      _chargeTime = (_chargeTime + dt).clamp(0.0, _maxChargeSec);
      dirty = true;
    } else if (_phase == _JumpPhase.jumping) {
      _jumpTime += dt;
      final t = (_jumpTime / _jumpDurationSec).clamp(0.0, 1.0);
      _playerX = _jumpStartX + (_jumpTargetX - _jumpStartX) * t;
      _playerZ = _jumpStartZ + (_jumpTargetZ - _jumpStartZ) * t;
      _playerY = 4.0 * _jumpPeakH * t * (1.0 - t);
      _jumpRotation = t * math.pi * 2.0;
      dirty = true;

      if (t >= 1.0) {
        _resolveLanding();
      }
    } else if (_phase == _JumpPhase.falling) {
      _fallTime += dt;
      final t = (_fallTime / _fallDurationSec).clamp(0.0, 1.0);
      _playerY = -t * t * 95.0;
      _jumpRotation = _fallTiltDir * t * 1.45;
      dirty = true;

      if (t >= 1.0) {
        _phase = _JumpPhase.gameOver;
        _gameOverCooldown = 0.28;
      }
    } else if (_phase == _JumpPhase.gameOver && _gameOverCooldown > 0) {
      _gameOverCooldown = (_gameOverCooldown - dt).clamp(0.0, 1.0);
      dirty = true;
    }

    // 飘字 & 涟漪
    if (_badges.isNotEmpty) {
      for (final b in _badges) {
        b.age += dt;
      }
      _badges.removeWhere((b) => b.age >= 0.85);
      dirty = true;
    }
    if (_ripples.isNotEmpty) {
      for (final r in _ripples) {
        r.age += dt;
      }
      _ripples.removeWhere((r) => r.age >= 0.55);
      dirty = true;
    }

    if (dirty && mounted) {
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final bestScore =
        ref.watch(miniGameProvider.select((s) => s.jumpBestScore));
    final bestStreak =
        ref.watch(miniGameProvider.select((s) => s.jumpBestStreak));
    final colorScheme = Theme.of(context).colorScheme;

    return Focus(
      focusNode: _focusNode,
      autofocus: false,
      onKeyEvent: (_, event) {
        if (event.logicalKey == LogicalKeyboardKey.space) {
          if (event is KeyDownEvent && !_spaceHeld) {
            _spaceHeld = true;
            _beginCharge();
            return KeyEventResult.handled;
          } else if (event is KeyUpEvent && _spaceHeld) {
            _spaceHeld = false;
            _releaseCharge();
            return KeyEventResult.handled;
          }
        }
        return KeyEventResult.ignored;
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onVerticalDragStart: (_) {},
        child: Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: (_) => _beginCharge(),
          onPointerUp: (_) => _releaseCharge(),
          onPointerCancel: (_) {
            if (_phase == _JumpPhase.charging) {
              setState(() {
                _chargeTime = 0;
                _phase = _JumpPhase.idle;
              });
            }
          },
          child: Stack(
            fit: StackFit.expand,
            children: [
              CustomPaint(
                painter: _JumpJumpPainter(
                  platforms: _platforms,
                  currentIndex: _currentIndex,
                  playerX: _playerX,
                  playerZ: _playerZ,
                  playerY: _playerY,
                  chargeProgress: (_chargeTime / _maxChargeSec).clamp(0.0, 1.0),
                  isCharging: _phase == _JumpPhase.charging,
                  isFalling: _phase == _JumpPhase.falling ||
                      _phase == _JumpPhase.gameOver,
                  jumpRotation: _jumpRotation,
                  camX: _camX,
                  camZ: _camZ,
                  score: _score,
                  badges: _badges,
                  ripples: _ripples,
                ),
              ),

              // 左上角当前分数
              Positioned(
                top: 10,
                left: 12,
                child: IgnorePointer(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '$_score',
                        style: const TextStyle(
                          fontSize: 26,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFF2B2D42),
                          height: 1.05,
                        ),
                      ),
                      if (bestScore > 0)
                        Text(
                          '最高 $bestScore',
                          style: TextStyle(
                            fontSize: 10.5,
                            color: const Color(0xFF2B2D42).withValues(alpha: 0.55),
                          ),
                        ),
                    ],
                  ),
                ),
              ),

              // 首次提示
              if (_score == 0 && _phase == _JumpPhase.idle)
                Positioned(
                  bottom: 12,
                  left: 0,
                  right: 0,
                  child: IgnorePointer(
                    child: Center(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 11, vertical: 4),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.24),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: const Text(
                          '按住蓄力 · 松手起跳',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),

              // 结束结算卡片
              if (_phase == _JumpPhase.gameOver)
                Center(
                  child: Container(
                    width: 210,
                    padding: const EdgeInsets.symmetric(
                        horizontal: 16, vertical: 14),
                    decoration: BoxDecoration(
                      color: colorScheme.surface.withValues(alpha: 0.95),
                      borderRadius: BorderRadius.circular(14),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.20),
                          blurRadius: 16,
                          offset: const Offset(0, 6),
                        ),
                      ],
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Text(
                          '本局结束',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 10),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                          children: [
                            _JumpStat(label: '本局', value: '$_score'),
                            Container(
                              width: 1,
                              height: 24,
                              color: colorScheme.outlineVariant,
                            ),
                            _JumpStat(label: '最高', value: '$bestScore'),
                            if (bestStreak > 1) ...[
                              Container(
                                width: 1,
                                height: 24,
                                color: colorScheme.outlineVariant,
                              ),
                              _JumpStat(label: '连击', value: '×$bestStreak'),
                            ],
                          ],
                        ),
                        const SizedBox(height: 12),
                        SizedBox(
                          width: double.infinity,
                          height: 32,
                          child: FilledButton(
                            style: FilledButton.styleFrom(
                              padding: EdgeInsets.zero,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(8),
                              ),
                            ),
                            onPressed: _gameOverCooldown <= 0
                                ? () => _startNewGame()
                                : null,
                            child: const Text(
                              '再来一局',
                              style: TextStyle(fontSize: 12.5),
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
      ),
    );
  }
}

class _JumpStat extends StatelessWidget {
  final String label;
  final String value;

  const _JumpStat({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          style: TextStyle(fontSize: 10.5, color: cs.onSurfaceVariant),
        ),
        const SizedBox(height: 2),
        Text(
          value,
          style: TextStyle(
            fontSize: 16.5,
            fontWeight: FontWeight.w700,
            color: cs.primary,
          ),
        ),
      ],
    );
  }
}

class _BlockPalette {
  final Color top;
  final Color left;
  final Color right;

  const _BlockPalette(this.top, this.left, this.right);
}

const List<_BlockPalette> _palette = [
  _BlockPalette(Color(0xFFF6F7FB), Color(0xFFDDE2EE), Color(0xFFC5CEE0)),
  _BlockPalette(Color(0xFF9BE7C4), Color(0xFF6BC69D), Color(0xFF4CA57D)),
  _BlockPalette(Color(0xFFFFD8A8), Color(0xFFF0B877), Color(0xFFD69A58)),
  _BlockPalette(Color(0xFFA5D8FF), Color(0xFF74B8F0), Color(0xFF5397D1)),
  _BlockPalette(Color(0xFFD8C8FF), Color(0xFFB39BE8), Color(0xFF9178CC)),
  _BlockPalette(Color(0xFFFFC9C9), Color(0xFFEFA0A0), Color(0xFFD67E7E)),
  _BlockPalette(Color(0xFFE9ECEF), Color(0xFFCED4DA), Color(0xFFADB5BD)),
  _BlockPalette(Color(0xFFFFEC99), Color(0xFFEAD069), Color(0xFFCFB147)),
];

class _JumpJumpPainter extends CustomPainter {
  static const double _cos30 = 0.8660254;
  static const double _sin30 = 0.5;

  final List<_Platform> platforms;
  final int currentIndex;
  final double playerX;
  final double playerZ;
  final double playerY;
  final double chargeProgress;
  final bool isCharging;
  final bool isFalling;
  final double jumpRotation;
  final double camX;
  final double camZ;
  final int score;
  final List<_FloatBadge> badges;
  final List<_RippleEffect> ripples;

  _JumpJumpPainter({
    required this.platforms,
    required this.currentIndex,
    required this.playerX,
    required this.playerZ,
    required this.playerY,
    required this.chargeProgress,
    required this.isCharging,
    required this.isFalling,
    required this.jumpRotation,
    required this.camX,
    required this.camZ,
    required this.score,
    required this.badges,
    required this.ripples,
  });

  Offset _project(
    double wx,
    double wz,
    double wy,
    Offset origin,
    double scale,
  ) {
    final rx = (wx - camX) * scale;
    final rz = (wz - camZ) * scale;
    final sy = wy * scale;
    final sx = origin.dx + (rx - rz) * _cos30;
    final screenY = origin.dy - (rx + rz) * _sin30 - sy;
    return Offset(sx, screenY);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;

    // 1. 柔和背景渐变（随分数微微变化色温）
    final hueShift = (score * 2.5) % 360;
    final topColor = HSLColor.fromAHSL(1.0, (205 + hueShift * 0.15) % 360, 0.35, 0.93).toColor();
    final bottomColor = HSLColor.fromAHSL(1.0, (195 + hueShift * 0.15) % 360, 0.32, 0.85).toColor();
    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [topColor, bottomColor],
        ).createShader(Offset.zero & size),
    );

    final scale = (math.min(w, h) / 315.0).clamp(0.58, 1.35);
    final origin = Offset(w * 0.50, h * 0.62);

    // 2. 按深度从后往前绘制平台（(x + z) 越大越靠画面后上方）
    final sortedIndices = List<int>.generate(platforms.length, (i) => i)
      ..sort((a, b) {
        final da = platforms[a].x + platforms[a].z;
        final db = platforms[b].x + platforms[b].z;
        return db.compareTo(da);
      });

    final currentPlatform = platforms[currentIndex];
    final depress = isCharging ? chargeProgress * 9.0 : 0.0;

    for (final idx in sortedIndices) {
      final p = platforms[idx];
      final yOffset = idx == currentIndex ? -depress : 0.0;
      _drawPlatform(canvas, p, yOffset, origin, scale);
    }

    // 3. 落地涟漪
    for (final r in ripples) {
      final t = (r.age / 0.55).clamp(0.0, 1.0);
      final center = _project(r.worldX, r.worldZ, r.topY, origin, scale);
      final rx = (12.0 + t * 38.0) * scale;
      final ry = rx * 0.56;
      canvas.drawOval(
        Rect.fromCenter(center: center, width: rx * 2, height: ry * 2),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = (2.5 * (1 - t)).clamp(0.6, 2.5)
          ..color = r.color.withValues(alpha: (1 - t) * 0.85),
      );
    }

    // 4. 蓄力汇聚粒子
    if (isCharging && chargeProgress > 0.04) {
      final base = _project(
        playerX,
        playerZ,
        -depress,
        origin,
        scale,
      );
      final pPaint = Paint()
        ..color = const Color(0xFF4F46E5).withValues(alpha: 0.45);
      for (int i = 0; i < 6; i++) {
        final angle = i * (math.pi / 3) + chargeProgress * 5.0;
        final dist = (1.0 - (chargeProgress * 1.4) % 1.0) * 28.0 * scale;
        final px = base.dx + math.cos(angle) * dist;
        final py = base.dy + math.sin(angle) * dist * 0.55;
        canvas.drawCircle(Offset(px, py), 2.4 * scale, pPaint);
      }
    }

    // 5. 棋子阴影（仅未跌落或刚离地时）
    final pawnBaseY = isCharging ? -depress : playerY;
    if (!isFalling) {
      final shadowCenter = _project(
        playerX,
        playerZ,
        isCharging ? -depress : 0,
        origin,
        scale,
      );
      final heightFactor = (1.0 - (playerY / 170.0)).clamp(0.35, 1.0);
      final shadowR = 13.0 * scale * heightFactor;
      canvas.drawOval(
        Rect.fromCenter(
          center: shadowCenter,
          width: shadowR * 2.1,
          height: shadowR * 1.15,
        ),
        Paint()..color = Colors.black.withValues(alpha: 0.22 * heightFactor),
      );
    }

    // 6. 绘制棋子本体
    final pawnPos = _project(playerX, playerZ, pawnBaseY, origin, scale);
    final squashY = isCharging ? (1.0 - chargeProgress * 0.38) : 1.0;
    final stretchX = isCharging ? (1.0 + chargeProgress * 0.22) : 1.0;

    // 蓄力条（棋子脚下微妙弧度，既美观又直观）
    if (isCharging) {
      final barW = 36.0 * scale;
      final barRect = Rect.fromCenter(
        center: Offset(pawnPos.dx, pawnPos.dy + 14 * scale),
        width: barW,
        height: 3.5 * scale,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(barRect, const Radius.circular(2)),
        Paint()..color = Colors.black.withValues(alpha: 0.14),
      );
      final fillRect = Rect.fromLTWH(
        barRect.left,
        barRect.top,
        barW * chargeProgress,
        barRect.height,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(fillRect, const Radius.circular(2)),
        Paint()..color = const Color(0xFF4F46E5),
      );
    }

    _drawPawn(
      canvas,
      pawnPos,
      scale: scale,
      squashY: squashY,
      stretchX: stretchX,
      rotation: jumpRotation,
    );

    // 7. 加分飘字
    for (final b in badges) {
      final t = (b.age / 0.85).clamp(0.0, 1.0);
      final alpha = (1.0 - t).clamp(0.0, 1.0);
      final pos = _project(
        b.worldX,
        b.worldZ,
        36.0 + t * 44.0,
        origin,
        scale,
      );
      final tp = TextPainter(
        text: TextSpan(
          text: b.text,
          style: TextStyle(
            color: b.color.withValues(alpha: alpha),
            fontSize: 13.5,
            fontWeight: FontWeight.w700,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(pos.dx - tp.width / 2, pos.dy - tp.height / 2));
    }

    // 避免未使用变量告警
    assert(currentPlatform.size > 0);
  }

  void _drawPlatform(
    Canvas canvas,
    _Platform p,
    double topOffsetY,
    Offset origin,
    double scale,
  ) {
    final pal = _palette[p.colorIndex % _palette.length];
    final half = p.size * 0.5;
    final h = p.height;

    // 地面投影
    final shadowCenter = _project(p.x - 10, p.z - 10, -h, origin, scale);
    canvas.drawOval(
      Rect.fromCenter(
        center: shadowCenter,
        width: p.size * 1.48 * scale,
        height: p.size * 0.86 * scale,
      ),
      Paint()..color = Colors.black.withValues(alpha: 0.08),
    );

    if (p.isRound) {
      final topCenter = _project(p.x, p.z, topOffsetY, origin, scale);
      final botCenter = _project(p.x, p.z, -h, origin, scale);
      final rx = half * 1.24 * scale;
      final ry = rx * 0.58;

      // 圆柱侧面
      final bodyPath = Path()
        ..moveTo(topCenter.dx - rx, topCenter.dy)
        ..lineTo(botCenter.dx - rx, botCenter.dy)
        ..arcTo(
          Rect.fromCenter(center: botCenter, width: rx * 2, height: ry * 2),
          math.pi,
          -math.pi,
          false,
        )
        ..lineTo(topCenter.dx + rx, topCenter.dy)
        ..close();

      final bodyGrad = LinearGradient(
        colors: [pal.left, pal.right],
      ).createShader(
        Rect.fromLTRB(
          topCenter.dx - rx,
          topCenter.dy,
          topCenter.dx + rx,
          botCenter.dy + ry,
        ),
      );
      canvas.drawPath(bodyPath, Paint()..shader = bodyGrad);

      // 顶面椭圆
      canvas.drawOval(
        Rect.fromCenter(center: topCenter, width: rx * 2, height: ry * 2),
        Paint()..color = pal.top,
      );
      _drawPlatformCenterMark(canvas, p, topCenter, scale);
      return;
    }

    // 立方体四个顶角
    final topN = _project(p.x + half, p.z + half, topOffsetY, origin, scale);
    final topE = _project(p.x + half, p.z - half, topOffsetY, origin, scale);
    final topS = _project(p.x - half, p.z - half, topOffsetY, origin, scale);
    final topW = _project(p.x - half, p.z + half, topOffsetY, origin, scale);

    final botE = _project(p.x + half, p.z - half, -h, origin, scale);
    final botS = _project(p.x - half, p.z - half, -h, origin, scale);
    final botW = _project(p.x - half, p.z + half, -h, origin, scale);

    // 左侧面 (W-S)
    final leftFace = Path()
      ..moveTo(topW.dx, topW.dy)
      ..lineTo(topS.dx, topS.dy)
      ..lineTo(botS.dx, botS.dy)
      ..lineTo(botW.dx, botW.dy)
      ..close();
    canvas.drawPath(leftFace, Paint()..color = pal.left);

    // 右侧面 (S-E)
    final rightFace = Path()
      ..moveTo(topS.dx, topS.dy)
      ..lineTo(topE.dx, topE.dy)
      ..lineTo(botE.dx, botE.dy)
      ..lineTo(botS.dx, botS.dy)
      ..close();
    canvas.drawPath(rightFace, Paint()..color = pal.right);

    // 顶面
    final topFace = Path()
      ..moveTo(topN.dx, topN.dy)
      ..lineTo(topE.dx, topE.dy)
      ..lineTo(topS.dx, topS.dy)
      ..lineTo(topW.dx, topW.dy)
      ..close();
    canvas.drawPath(topFace, Paint()..color = pal.top);

    final center = _project(p.x, p.z, topOffsetY, origin, scale);
    _drawPlatformCenterMark(canvas, p, center, scale);
  }

  void _drawPlatformCenterMark(
    Canvas canvas,
    _Platform p,
    Offset center,
    double scale,
  ) {
    // 中心基准点
    canvas.drawOval(
      Rect.fromCenter(
        center: center,
        width: 8.5 * scale,
        height: 5.0 * scale,
      ),
      Paint()..color = Colors.black.withValues(alpha: 0.09),
    );

    if (p.bonusType == 1) {
      // +5 环形徽记
      canvas.drawOval(
        Rect.fromCenter(
          center: center,
          width: 24 * scale,
          height: 14 * scale,
        ),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.8 * scale
          ..color = const Color(0xFF0EA5E9).withValues(alpha: 0.75),
      );
    } else if (p.bonusType == 2) {
      // +10 金色双环徽记
      canvas.drawOval(
        Rect.fromCenter(
          center: center,
          width: 26 * scale,
          height: 15 * scale,
        ),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.0 * scale
          ..color = const Color(0xFFF59E0B).withValues(alpha: 0.85),
      );
      canvas.drawOval(
        Rect.fromCenter(
          center: center,
          width: 14 * scale,
          height: 8 * scale,
        ),
        Paint()..color = const Color(0xFFF59E0B).withValues(alpha: 0.45),
      );
    }
  }

  void _drawPawn(
    Canvas canvas,
    Offset basePos, {
    required double scale,
    required double squashY,
    required double stretchX,
    required double rotation,
  }) {
    final bodyH = 34.0 * scale * squashY;
    final baseR = 10.5 * scale * stretchX;
    final headR = 7.4 * scale * ((stretchX + 1.0) * 0.5);

    canvas.save();
    canvas.translate(basePos.dx, basePos.dy - bodyH * 0.45);
    canvas.rotate(rotation);
    canvas.translate(0, bodyH * 0.45);

    // 棋子底座与锥身
    final bodyPath = Path()
      ..moveTo(-baseR, 0)
      ..quadraticBezierTo(-baseR * 0.85, -bodyH * 0.45, -headR * 0.62, -bodyH * 0.82)
      ..lineTo(headR * 0.62, -bodyH * 0.82)
      ..quadraticBezierTo(baseR * 0.85, -bodyH * 0.45, baseR, 0)
      ..arcToPoint(
        Offset(-baseR, 0),
        radius: Radius.elliptical(baseR, baseR * 0.45),
        clockwise: true,
      )
      ..close();

    final pawnShader = const LinearGradient(
      begin: Alignment.centerLeft,
      end: Alignment.centerRight,
      colors: [Color(0xFF4F5D8C), Color(0xFF2F385B), Color(0xFF1F2540)],
    ).createShader(
      Rect.fromLTRB(-baseR, -bodyH - headR, baseR, baseR * 0.5),
    );
    canvas.drawPath(bodyPath, Paint()..shader = pawnShader);

    // 棋子圆头
    final headCenter = Offset(0, -bodyH - headR * 0.22);
    canvas.drawCircle(headCenter, headR, Paint()..shader = pawnShader);

    // 柔和反光高光
    canvas.drawCircle(
      Offset(headCenter.dx - headR * 0.30, headCenter.dy - headR * 0.28),
      headR * 0.26,
      Paint()..color = Colors.white.withValues(alpha: 0.45),
    );

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _JumpJumpPainter oldDelegate) => true;
}
