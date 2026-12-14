import 'dart:convert';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/repositories/settings_repository.dart';
import 'providers.dart';

enum MiniGameType {
  flappyBird('flappy_bird', 'Flappy Bird'),
  jumpJump('jump_jump', '跳一跳');

  final String id;
  final String label;

  const MiniGameType(this.id, this.label);

  static MiniGameType fromId(String? id) {
    for (final v in values) {
      if (v.id == id) return v;
    }
    return MiniGameType.flappyBird;
  }
}

/// Flappy Bird 管道快照（使用归一化坐标，适配任意悬浮窗宽高）
class FlappyPipeSnapshot {
  final double x; // 0..1.5 相对宽度
  final double gapCenterY; // 0.22..0.72 相对游戏区高度
  final bool scored;

  const FlappyPipeSnapshot({
    required this.x,
    required this.gapCenterY,
    required this.scored,
  });

  Map<String, dynamic> toJson() => {
        'x': x,
        'gy': gapCenterY,
        's': scored,
      };

  factory FlappyPipeSnapshot.fromJson(Map<String, dynamic> json) {
    return FlappyPipeSnapshot(
      x: (json['x'] as num?)?.toDouble() ?? 1.1,
      gapCenterY: (json['gy'] as num?)?.toDouble() ?? 0.5,
      scored: json['s'] as bool? ?? false,
    );
  }
}

/// Flappy Bird 暂存残局
class FlappySavedState {
  final double birdY;
  final double birdVelocity;
  final int score;
  final List<FlappyPipeSnapshot> pipes;

  const FlappySavedState({
    required this.birdY,
    required this.birdVelocity,
    required this.score,
    required this.pipes,
  });

  Map<String, dynamic> toJson() => {
        'by': birdY,
        'bv': birdVelocity,
        'sc': score,
        'pipes': pipes.map((e) => e.toJson()).toList(),
      };

  static FlappySavedState? tryFromJson(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      final rawPipes = (map['pipes'] as List<dynamic>?) ?? const [];
      return FlappySavedState(
        birdY: (map['by'] as num?)?.toDouble() ?? 0.45,
        birdVelocity: (map['bv'] as num?)?.toDouble() ?? 0.0,
        score: (map['sc'] as num?)?.toInt() ?? 0,
        pipes: rawPipes
            .whereType<Map<String, dynamic>>()
            .map(FlappyPipeSnapshot.fromJson)
            .toList(),
      );
    } catch (_) {
      return null;
    }
  }
}

/// 跳一跳单个平台快照
class JumpPlatformSnapshot {
  final double x;
  final double z;
  final double size;
  final double height;
  final int colorIndex;
  final bool isRound;
  final int bonusType; // 0 普通, 1 额外+5, 2 额外+10

  const JumpPlatformSnapshot({
    required this.x,
    required this.z,
    required this.size,
    required this.height,
    required this.colorIndex,
    required this.isRound,
    this.bonusType = 0,
  });

  Map<String, dynamic> toJson() => {
        'x': x,
        'z': z,
        'sz': size,
        'h': height,
        'c': colorIndex,
        'r': isRound,
        'b': bonusType,
      };

  factory JumpPlatformSnapshot.fromJson(Map<String, dynamic> json) {
    return JumpPlatformSnapshot(
      x: (json['x'] as num?)?.toDouble() ?? 0.0,
      z: (json['z'] as num?)?.toDouble() ?? 0.0,
      size: (json['sz'] as num?)?.toDouble() ?? 78.0,
      height: (json['h'] as num?)?.toDouble() ?? 40.0,
      colorIndex: (json['c'] as num?)?.toInt() ?? 0,
      isRound: json['r'] as bool? ?? false,
      bonusType: (json['b'] as num?)?.toInt() ?? 0,
    );
  }
}

/// 跳一跳暂存残局
class JumpSavedState {
  final int score;
  final int centerStreak;
  final double playerX;
  final double playerZ;
  final int currentIndex;
  final bool nextAlongX;
  final List<JumpPlatformSnapshot> platforms;

  const JumpSavedState({
    required this.score,
    required this.centerStreak,
    required this.playerX,
    required this.playerZ,
    required this.currentIndex,
    required this.nextAlongX,
    required this.platforms,
  });

  Map<String, dynamic> toJson() => {
        'sc': score,
        'st': centerStreak,
        'px': playerX,
        'pz': playerZ,
        'ci': currentIndex,
        'nx': nextAlongX,
        'pl': platforms.map((e) => e.toJson()).toList(),
      };

  static JumpSavedState? tryFromJson(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      final rawPlatforms = (map['pl'] as List<dynamic>?) ?? const [];
      final platforms = rawPlatforms
          .whereType<Map<String, dynamic>>()
          .map(JumpPlatformSnapshot.fromJson)
          .toList();
      if (platforms.length < 2) return null;
      final ci = ((map['ci'] as num?)?.toInt() ?? 0)
          .clamp(0, platforms.length - 2);
      return JumpSavedState(
        score: (map['sc'] as num?)?.toInt() ?? 0,
        centerStreak: (map['st'] as num?)?.toInt() ?? 0,
        playerX: (map['px'] as num?)?.toDouble() ?? platforms[ci].x,
        playerZ: (map['pz'] as num?)?.toDouble() ?? platforms[ci].z,
        currentIndex: ci,
        nextAlongX: map['nx'] as bool? ?? true,
        platforms: platforms,
      );
    } catch (_) {
      return null;
    }
  }
}

class MiniGameState {
  final bool enabled;
  final bool isGameOpen;
  final int openRequestNonce;
  /// 为 null 时展示游戏选择大厅；非 null 时直接进入对应游戏
  final MiniGameType? activeGame;
  final int flappyBestScore;
  final int jumpBestScore;
  final int jumpBestStreak;
  final FlappySavedState? flappySaved;
  final JumpSavedState? jumpSaved;

  const MiniGameState({
    this.enabled = true,
    this.isGameOpen = false,
    this.openRequestNonce = 0,
    this.activeGame,
    this.flappyBestScore = 0,
    this.jumpBestScore = 0,
    this.jumpBestStreak = 0,
    this.flappySaved,
    this.jumpSaved,
  });

  static const _sentinel = Object();

  MiniGameState copyWith({
    bool? enabled,
    bool? isGameOpen,
    int? openRequestNonce,
    Object? activeGame = _sentinel,
    int? flappyBestScore,
    int? jumpBestScore,
    int? jumpBestStreak,
    Object? flappySaved = _sentinel,
    Object? jumpSaved = _sentinel,
  }) {
    return MiniGameState(
      enabled: enabled ?? this.enabled,
      isGameOpen: isGameOpen ?? this.isGameOpen,
      openRequestNonce: openRequestNonce ?? this.openRequestNonce,
      activeGame: identical(activeGame, _sentinel)
          ? this.activeGame
          : activeGame as MiniGameType?,
      flappyBestScore: flappyBestScore ?? this.flappyBestScore,
      jumpBestScore: jumpBestScore ?? this.jumpBestScore,
      jumpBestStreak: jumpBestStreak ?? this.jumpBestStreak,
      flappySaved: identical(flappySaved, _sentinel)
          ? this.flappySaved
          : flappySaved as FlappySavedState?,
      jumpSaved: identical(jumpSaved, _sentinel)
          ? this.jumpSaved
          : jumpSaved as JumpSavedState?,
    );
  }
}

final miniGameProvider =
    StateNotifierProvider<MiniGameNotifier, MiniGameState>((ref) {
  return MiniGameNotifier(ref.read(settingsRepositoryProvider));
});

class MiniGameNotifier extends StateNotifier<MiniGameState> {
  static const _kEnabled = 'lab_mini_games_enabled';
  static const _kFlappyBest = 'lab_mini_game_flappy_best';
  static const _kJumpBest = 'lab_mini_game_jump_best';
  static const _kJumpBestStreak = 'lab_mini_game_jump_best_streak';
  static const _kFlappySaved = 'lab_mini_game_flappy_saved';
  static const _kJumpSaved = 'lab_mini_game_jump_saved';

  final SettingsRepository _repo;

  MiniGameNotifier(this._repo) : super(const MiniGameState()) {
    _load();
  }

  Future<void> _load() async {
    final enabledRaw = await _repo.get(_kEnabled);
    final flappyBestRaw = await _repo.get(_kFlappyBest);
    final jumpBestRaw = await _repo.get(_kJumpBest);
    final jumpStreakRaw = await _repo.get(_kJumpBestStreak);
    final flappySavedRaw = await _repo.get(_kFlappySaved);
    final jumpSavedRaw = await _repo.get(_kJumpSaved);

    if (!mounted) return;
    state = state.copyWith(
      enabled: enabledRaw == null ? true : enabledRaw == 'true',
      flappyBestScore: int.tryParse(flappyBestRaw ?? '') ?? 0,
      jumpBestScore: int.tryParse(jumpBestRaw ?? '') ?? 0,
      jumpBestStreak: int.tryParse(jumpStreakRaw ?? '') ?? 0,
      flappySaved: FlappySavedState.tryFromJson(flappySavedRaw),
      jumpSaved: JumpSavedState.tryFromJson(jumpSavedRaw),
    );
  }

  Future<void> setEnabled(bool enabled) async {
    state = state.copyWith(
      enabled: enabled,
      isGameOpen: enabled ? state.isGameOpen : false,
      activeGame: enabled ? state.activeGame : null,
    );
    await _repo.set(_kEnabled, enabled ? 'true' : 'false');
  }

  /// 打开游戏中心。不传 [game] 时进入游戏选择大厅；传具体游戏时直接进入该游戏。
  void openGame([MiniGameType? game]) {
    if (!state.enabled) return;
    state = state.copyWith(
      isGameOpen: true,
      activeGame: game,
      openRequestNonce: state.openRequestNonce + 1,
    );
  }

  void returnToLobby() {
    if (state.activeGame == null) return;
    state = state.copyWith(activeGame: null);
  }

  void closeGame() {
    if (!state.isGameOpen && state.activeGame == null) return;
    state = state.copyWith(isGameOpen: false, activeGame: null);
  }

  void selectGame(MiniGameType game) {
    if (state.activeGame == game) return;
    state = state.copyWith(activeGame: game);
  }

  Future<void> reportFlappyScore(int score) async {
    if (score <= state.flappyBestScore) return;
    state = state.copyWith(flappyBestScore: score);
    await _repo.set(_kFlappyBest, score.toString());
  }

  Future<void> saveFlappyState(FlappySavedState? saved) async {
    state = state.copyWith(flappySaved: saved);
    if (saved == null) {
      await _repo.delete(_kFlappySaved);
    } else {
      await _repo.set(_kFlappySaved, jsonEncode(saved.toJson()));
    }
  }

  Future<void> reportJumpScore(int score, {int? centerStreak}) async {
    final nextBest =
        score > state.jumpBestScore ? score : state.jumpBestScore;
    final nextStreak = (centerStreak ?? 0) > state.jumpBestStreak
        ? (centerStreak ?? 0)
        : state.jumpBestStreak;
    if (nextBest == state.jumpBestScore &&
        nextStreak == state.jumpBestStreak) {
      return;
    }
    state = state.copyWith(
      jumpBestScore: nextBest,
      jumpBestStreak: nextStreak,
    );
    await _repo.set(_kJumpBest, nextBest.toString());
    await _repo.set(_kJumpBestStreak, nextStreak.toString());
  }

  Future<void> saveJumpState(JumpSavedState? saved) async {
    state = state.copyWith(jumpSaved: saved);
    if (saved == null) {
      await _repo.delete(_kJumpSaved);
    } else {
      await _repo.set(_kJumpSaved, jsonEncode(saved.toJson()));
    }
  }

  Future<void> clearAllRecords() async {
    state = state.copyWith(
      flappyBestScore: 0,
      jumpBestScore: 0,
      jumpBestStreak: 0,
      flappySaved: null,
      jumpSaved: null,
    );
    await _repo.delete(_kFlappyBest);
    await _repo.delete(_kJumpBest);
    await _repo.delete(_kJumpBestStreak);
    await _repo.delete(_kFlappySaved);
    await _repo.delete(_kJumpSaved);
  }
}
