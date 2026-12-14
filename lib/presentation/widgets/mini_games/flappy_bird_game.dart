import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../providers/mini_game_provider.dart';

enum _FlappyPhase { ready, playing, paused, gameOver }

class _Pipe {
  double x;
  double gapCenterY;
  bool scored;

  _Pipe({required this.x, required this.gapCenterY, this.scored = false});
}

class _ScorePop {
  double x;
  double y;
  double age = 0;

  _ScorePop({required this.x, required this.y});
}

class FlappyBirdGame extends ConsumerStatefulWidget {
  const FlappyBirdGame({super.key});

  @override
  ConsumerState<FlappyBirdGame> createState() => _FlappyBirdGameState();
}

class _FlappyBirdGameState extends ConsumerState<FlappyBirdGame>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  static const double _groundRatio = 0.14;
  static const double _birdX = 0.28;
  static const double _gravity = 2.05;
  static const double _flapVelocity = -0.64;
  static const double _maxFallSpeed = 1.15;
  static const double _pipeSpeed = 0.40;
  static const double _pipeWidthRatio = 0.135;
  static const double _pipeGapRatio = 0.31;
  static const double _pipeSpacing = 0.56;

  final _rng = math.Random();
  final _focusNode = FocusNode();

  late final Ticker _ticker;
  Duration _lastElapsed = Duration.zero;

  _FlappyPhase _phase = _FlappyPhase.ready;
  double _birdY = 0.42; // 相对可飞行区域高度 [0..1]
  double _birdVel = 0.0;
  double _wingPhase = 0.0;
  double _groundScroll = 0.0;
  double _cloudScroll = 0.0;
  double _idleBobTime = 0.0;
  double _deathCooldown = 0.0;
  int _score = 0;

  final List<_Pipe> _pipes = [];
  final List<_ScorePop> _pops = [];
  late final MiniGameNotifier _notifier;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _notifier = ref.read(miniGameProvider.notifier);

    final saved = ref.read(miniGameProvider).flappySaved;
    if (saved != null && saved.pipes.isNotEmpty) {
      _birdY = saved.birdY.clamp(0.08, 0.90);
      _birdVel = saved.birdVelocity;
      _score = saved.score;
      _pipes.addAll(
        saved.pipes.map(
          (p) => _Pipe(x: p.x, gapCenterY: p.gapCenterY, scored: p.scored),
        ),
      );
      _phase = _FlappyPhase.paused;
    }

    _ticker = createTicker(_onTick)..start();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      _pauseAndPersist();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _persistOnExit();
    _ticker.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _pauseAndPersist() {
    if (_phase == _FlappyPhase.playing) {
      setState(() => _phase = _FlappyPhase.paused);
      _saveSnapshot();
    }
  }

  void _persistOnExit() {
    if (_phase == _FlappyPhase.playing || _phase == _FlappyPhase.paused) {
      _saveSnapshot();
    }
  }

  void _saveSnapshot() {
    if (_pipes.isEmpty) return;
    _notifier.saveFlappyState(
      FlappySavedState(
        birdY: _birdY,
        birdVelocity: _birdVel,
        score: _score,
        pipes: _pipes
            .map((p) => FlappyPipeSnapshot(
                  x: p.x,
                  gapCenterY: p.gapCenterY,
                  scored: p.scored,
                ))
            .toList(),
      ),
    );
  }

  void _resetAndStart() {
    _pipes.clear();
    _pops.clear();
    _birdY = 0.44;
    _birdVel = _flapVelocity;
    _score = 0;
    _wingPhase = 1.0;
    _deathCooldown = 0.0;
    _spawnPipe(1.18);
    _spawnPipe(1.18 + _pipeSpacing);
    _spawnPipe(1.18 + _pipeSpacing * 2);
    _phase = _FlappyPhase.playing;
    _notifier.saveFlappyState(null);
    HapticFeedback.selectionClick();
    setState(() {});
  }

  void _spawnPipe(double x) {
    final minGapY = _pipeGapRatio / 2 + 0.11;
    final maxGapY = 1.0 - _pipeGapRatio / 2 - 0.11;
    final gapY = minGapY + _rng.nextDouble() * (maxGapY - minGapY);
    _pipes.add(_Pipe(x: x, gapCenterY: gapY));
  }

  void _handleAction() {
    if (!_focusNode.hasFocus) {
      _focusNode.requestFocus();
    }
    switch (_phase) {
      case _FlappyPhase.ready:
        _resetAndStart();
        break;
      case _FlappyPhase.paused:
        _birdVel = _flapVelocity;
        _wingPhase = 1.0;
        _phase = _FlappyPhase.playing;
        HapticFeedback.selectionClick();
        setState(() {});
        break;
      case _FlappyPhase.playing:
        _birdVel = _flapVelocity;
        _wingPhase = 1.0;
        HapticFeedback.selectionClick();
        break;
      case _FlappyPhase.gameOver:
        if (_deathCooldown <= 0) {
          _resetAndStart();
        }
        break;
    }
  }

  void _triggerGameOver() {
    if (_phase == _FlappyPhase.gameOver) return;
    _phase = _FlappyPhase.gameOver;
    _deathCooldown = 0.35;
    _notifier.reportFlappyScore(_score);
    _notifier.saveFlappyState(null);
    HapticFeedback.heavyImpact();
  }

  void _onTick(Duration elapsed) {
    final dt = _lastElapsed == Duration.zero
        ? 0.016
        : ((elapsed - _lastElapsed).inMicroseconds / 1e6).clamp(0.0, 0.045);
    _lastElapsed = elapsed;

    bool needsRepaint = false;

    if (_phase == _FlappyPhase.ready) {
      _idleBobTime += dt;
      _cloudScroll = (_cloudScroll + dt * 0.03) % 1.0;
      _groundScroll = (_groundScroll + dt * _pipeSpeed) % 1.0;
      _birdY = 0.44 + math.sin(_idleBobTime * 4.5) * 0.03;
      needsRepaint = true;
    } else if (_phase == _FlappyPhase.playing) {
      _cloudScroll = (_cloudScroll + dt * 0.04) % 1.0;
      _groundScroll = (_groundScroll + dt * _pipeSpeed) % 1.0;
      if (_wingPhase > 0) {
        _wingPhase = (_wingPhase - dt * 4.5).clamp(0.0, 1.0);
      }

      _birdVel = (_birdVel + _gravity * dt).clamp(-1.0, _maxFallSpeed);
      _birdY += _birdVel * dt;

      if (_birdY < 0.03) {
        _birdY = 0.03;
        _birdVel = 0;
      }

      // 触地判定
      if (_birdY >= 0.96) {
        _birdY = 0.96;
        _triggerGameOver();
      }

      // 移动管道与碰撞判定
      const birdHitRadiusX = 0.032;
      const birdHitRadiusY = 0.034;

      for (final pipe in _pipes) {
        pipe.x -= _pipeSpeed * dt;

        // 过关加分
        if (!pipe.scored && pipe.x + _pipeWidthRatio / 2 < _birdX) {
          pipe.scored = true;
          _score += 1;
          _notifier.reportFlappyScore(_score);
          _pops.add(_ScorePop(x: _birdX, y: _birdY - 0.08));
          HapticFeedback.lightImpact();
        }

        // 碰撞检测
        final pipeLeft = pipe.x;
        final pipeRight = pipe.x + _pipeWidthRatio;
        if (_birdX + birdHitRadiusX > pipeLeft &&
            _birdX - birdHitRadiusX < pipeRight) {
          final gapTop = pipe.gapCenterY - _pipeGapRatio / 2;
          final gapBottom = pipe.gapCenterY + _pipeGapRatio / 2;
          if (_birdY - birdHitRadiusY < gapTop ||
              _birdY + birdHitRadiusY > gapBottom) {
            _triggerGameOver();
          }
        }
      }

      // 回收并补充管道
      _pipes.removeWhere((p) => p.x + _pipeWidthRatio < -0.1);
      if (_pipes.isNotEmpty) {
        final rightmost = _pipes.map((p) => p.x).reduce(math.max);
        if (rightmost < 1.25) {
          _spawnPipe(rightmost + _pipeSpacing);
        }
      }

      // 飘字动画
      for (final pop in _pops) {
        pop.age += dt;
        pop.y -= dt * 0.22;
      }
      _pops.removeWhere((p) => p.age >= 0.7);

      needsRepaint = true;
    } else if (_phase == _FlappyPhase.gameOver) {
      if (_deathCooldown > 0) {
        _deathCooldown = (_deathCooldown - dt).clamp(0.0, 1.0);
        needsRepaint = true;
      }
      if (_birdY < 0.96) {
        _birdVel = (_birdVel + _gravity * 1.3 * dt).clamp(-1.0, 1.4);
        _birdY = (_birdY + _birdVel * dt).clamp(0.0, 0.96);
        needsRepaint = true;
      }
    }

    if (needsRepaint && mounted) {
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final bestScore =
        ref.watch(miniGameProvider.select((s) => s.flappyBestScore));
    final colorScheme = Theme.of(context).colorScheme;

    return Focus(
      focusNode: _focusNode,
      autofocus: false,
      onKeyEvent: (_, event) {
        if (event is KeyDownEvent &&
            (event.logicalKey == LogicalKeyboardKey.space ||
                event.logicalKey == LogicalKeyboardKey.arrowUp)) {
          _handleAction();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => _handleAction(),
        onVerticalDragStart: (_) {},
        child: Stack(
          fit: StackFit.expand,
          children: [
            CustomPaint(
              painter: _FlappyPainter(
                birdY: _birdY,
                birdVel: _birdVel,
                wingPhase: _wingPhase,
                groundScroll: _groundScroll,
                cloudScroll: _cloudScroll,
                groundRatio: _groundRatio,
                birdX: _birdX,
                pipeWidthRatio: _pipeWidthRatio,
                pipeGapRatio: _pipeGapRatio,
                pipes: _pipes,
                pops: _pops,
              ),
            ),

            // 顶部实时分数
            Positioned(
              top: 10,
              left: 0,
              right: 0,
              child: IgnorePointer(
                child: Center(
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.28),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Text(
                      '$_score',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                        height: 1.1,
                      ),
                    ),
                  ),
                ),
              ),
            ),

            // 右上角暂停按钮（仅游戏中）
            if (_phase == _FlappyPhase.playing)
              Positioned(
                top: 8,
                right: 8,
                child: Material(
                  color: Colors.black.withValues(alpha: 0.25),
                  borderRadius: BorderRadius.circular(8),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(8),
                    onTap: _pauseAndPersist,
                    child: const Padding(
                      padding: EdgeInsets.all(5),
                      child: Icon(
                        Icons.pause_rounded,
                        size: 16,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
              ),

            // 就绪 / 暂停轻提示
            if (_phase == _FlappyPhase.ready || _phase == _FlappyPhase.paused)
              Center(
                child: IgnorePointer(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 8),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.42),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          _phase == _FlappyPhase.paused ? '已暂停 · 点击继续' : '点击起跳',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        if (bestScore > 0) ...[
                          const SizedBox(height: 2),
                          Text(
                            '最高 $bestScore',
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.82),
                              fontSize: 11,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),

            // 结束结算卡片
            if (_phase == _FlappyPhase.gameOver)
              Center(
                child: Container(
                  width: 196,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                  decoration: BoxDecoration(
                    color: colorScheme.surface.withValues(alpha: 0.94),
                    borderRadius: BorderRadius.circular(14),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.22),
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
                          _ScoreStat(label: '本局', value: '$_score'),
                          Container(
                            width: 1,
                            height: 26,
                            color: colorScheme.outlineVariant,
                          ),
                          _ScoreStat(label: '最高', value: '$bestScore'),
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
                          onPressed: _deathCooldown <= 0 ? _resetAndStart : null,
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
    );
  }
}

class _ScoreStat extends StatelessWidget {
  final String label;
  final String value;

  const _ScoreStat({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
        ),
        const SizedBox(height: 2),
        Text(
          value,
          style: TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w700,
            color: cs.primary,
          ),
        ),
      ],
    );
  }
}

class _FlappyPainter extends CustomPainter {
  final double birdY;
  final double birdVel;
  final double wingPhase;
  final double groundScroll;
  final double cloudScroll;
  final double groundRatio;
  final double birdX;
  final double pipeWidthRatio;
  final double pipeGapRatio;
  final List<_Pipe> pipes;
  final List<_ScorePop> pops;

  _FlappyPainter({
    required this.birdY,
    required this.birdVel,
    required this.wingPhase,
    required this.groundScroll,
    required this.cloudScroll,
    required this.groundRatio,
    required this.birdX,
    required this.pipeWidthRatio,
    required this.pipeGapRatio,
    required this.pipes,
    required this.pops,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final groundH = h * groundRatio;
    final playH = h - groundH;

    // 1. 天空渐变
    final skyPaint = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Color(0xFF7CC8F8), Color(0xFFC8ECFF)],
      ).createShader(Rect.fromLTWH(0, 0, w, playH));
    canvas.drawRect(Rect.fromLTWH(0, 0, w, playH), skyPaint);

    // 2. 漂浮云朵
    final cloudPaint = Paint()..color = Colors.white.withValues(alpha: 0.72);
    for (int i = 0; i < 4; i++) {
      final cx = ((i * 0.32 - cloudScroll) % 1.28 - 0.14) * w;
      final cy = playH * (0.16 + (i % 2) * 0.14);
      final r = 14.0 + (i % 3) * 4.0;
      canvas.drawCircle(Offset(cx, cy), r, cloudPaint);
      canvas.drawCircle(Offset(cx + r * 0.9, cy + 3), r * 0.78, cloudPaint);
      canvas.drawCircle(Offset(cx - r * 0.85, cy + 4), r * 0.72, cloudPaint);
    }

    // 3. 远景小山
    final hillPaint = Paint()..color = const Color(0xFF9AD6B6).withValues(alpha: 0.55);
    final hillPath = Path()..moveTo(0, playH);
    for (double x = 0; x <= w + 40; x += 40) {
      final y = playH - 18 - math.sin(x * 0.02 + cloudScroll * 6.28) * 10;
      hillPath.lineTo(x, y);
    }
    hillPath
      ..lineTo(w, playH)
      ..close();
    canvas.drawPath(hillPath, hillPaint);

    // 4. 管道
    final pipeW = w * pipeWidthRatio;
    final gapH = playH * pipeGapRatio;
    final capH = 14.0;
    final capExtra = 3.5;

    for (final pipe in pipes) {
      final px = pipe.x * w;
      if (px > w + 20 || px + pipeW < -20) continue;

      final gapTop = (pipe.gapCenterY * playH) - gapH / 2;
      final gapBottom = (pipe.gapCenterY * playH) + gapH / 2;

      _drawPipeBody(canvas, Rect.fromLTWH(px, 0, pipeW, math.max(0, gapTop)));
      if (gapTop > 2) {
        _drawPipeBody(
          canvas,
          Rect.fromLTWH(
            px - capExtra,
            gapTop - capH,
            pipeW + capExtra * 2,
            capH,
          ),
          isCap: true,
        );
      }

      final bottomH = math.max(0.0, playH - gapBottom);
      _drawPipeBody(canvas, Rect.fromLTWH(px, gapBottom, pipeW, bottomH));
      if (bottomH > 2) {
        _drawPipeBody(
          canvas,
          Rect.fromLTWH(
            px - capExtra,
            gapBottom,
            pipeW + capExtra * 2,
            capH,
          ),
          isCap: true,
        );
      }
    }

    // 5. 地面与滚动条纹
    final groundRect = Rect.fromLTWH(0, playH, w, groundH);
    canvas.drawRect(groundRect, Paint()..color = const Color(0xFFDED3A6));
    const grassH = 7.0;
    canvas.drawRect(
      Rect.fromLTWH(0, playH, w, grassH),
      Paint()..color = const Color(0xFF6DBE45),
    );
    final stripePaint = Paint()..color = const Color(0xFF53A332);
    const stripeW = 22.0;
    final offset = (groundScroll * w) % stripeW;
    for (double sx = -stripeW; sx < w + stripeW; sx += stripeW) {
      final p = Path()
        ..moveTo(sx - offset, playH + grassH)
        ..lineTo(sx - offset + 8, playH)
        ..lineTo(sx - offset + 15, playH)
        ..lineTo(sx - offset + 7, playH + grassH)
        ..close();
      canvas.drawPath(p, stripePaint);
    }

    // 6. 小鸟
    final bx = birdX * w;
    final by = birdY * playH;
    final r = (playH * 0.044).clamp(10.0, 15.0);
    final angle = (birdVel * 0.85).clamp(-0.48, 1.15);

    canvas.save();
    canvas.translate(bx, by);
    canvas.rotate(angle);

    // 身体
    canvas.drawOval(
      Rect.fromCenter(center: Offset.zero, width: r * 2.25, height: r * 1.85),
      Paint()..color = const Color(0xFFFFC53D),
    );
    // 轮廓描边
    canvas.drawOval(
      Rect.fromCenter(center: Offset.zero, width: r * 2.25, height: r * 1.85),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..color = const Color(0xFF8C5A00),
    );
    // 肚皮高光
    canvas.drawOval(
      Rect.fromCenter(
        center: Offset(-r * 0.1, r * 0.28),
        width: r * 1.35,
        height: r * 0.78,
      ),
      Paint()..color = const Color(0xFFFFE7A0),
    );
    // 翅膀
    final wingOffsetY = -wingPhase * r * 0.45;
    canvas.drawOval(
      Rect.fromCenter(
        center: Offset(-r * 0.35, r * 0.05 + wingOffsetY),
        width: r * 1.05,
        height: r * 0.65,
      ),
      Paint()..color = const Color(0xFFFFF4D2),
    );
    // 眼睛
    canvas.drawCircle(
      Offset(r * 0.45, -r * 0.22),
      r * 0.34,
      Paint()..color = Colors.white,
    );
    canvas.drawCircle(
      Offset(r * 0.56, -r * 0.22),
      r * 0.15,
      Paint()..color = const Color(0xFF222222),
    );
    // 鸟喙
    final beak = Path()
      ..moveTo(r * 0.92, -r * 0.06)
      ..lineTo(r * 1.52, r * 0.12)
      ..lineTo(r * 0.92, r * 0.34)
      ..close();
    canvas.drawPath(beak, Paint()..color = const Color(0xFFFF6B35));

    canvas.restore();

    // 7. +1 飘字
    for (final pop in pops) {
      final alpha = (1.0 - pop.age / 0.7).clamp(0.0, 1.0);
      final tp = TextPainter(
        text: TextSpan(
          text: '+1',
          style: TextStyle(
            color: Colors.white.withValues(alpha: alpha),
            fontSize: 13,
            fontWeight: FontWeight.w700,
            shadows: [
              Shadow(
                color: Colors.black.withValues(alpha: alpha * 0.45),
                blurRadius: 3,
              ),
            ],
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(pop.x * w - tp.width / 2, pop.y * playH));
    }
  }

  void _drawPipeBody(Canvas canvas, Rect rect, {bool isCap = false}) {
    if (rect.width <= 0 || rect.height <= 0) return;
    final rrect = RRect.fromRectAndRadius(
      rect,
      Radius.circular(isCap ? 3.5 : 1.5),
    );
    final shader = const LinearGradient(
      colors: [
        Color(0xFF5FB844),
        Color(0xFF8BE067),
        Color(0xFF5FB844),
        Color(0xFF428B2E),
      ],
      stops: [0.0, 0.28, 0.65, 1.0],
    ).createShader(rect);
    canvas.drawRRect(rrect, Paint()..shader = shader);
    canvas.drawRRect(
      rrect,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4
        ..color = const Color(0xFF2D651E),
    );
  }

  @override
  bool shouldRepaint(covariant _FlappyPainter oldDelegate) => true;
}
