import 'dart:math';
import 'ballistic_summary.dart';
import 'group_analysis.dart';
import 'session_setup.dart';
import 'shot.dart';

/// Represents a shooting session with multiple shots and statistics.
class Session {
  /// Unique session identifier
  final String id;

  /// When the session was created
  final DateTime createdAt;

  /// Bullet weight in grains used for energy calculations
  final double bulletWeightGrains;

  /// List of shots in this session
  final List<Shot> shots;

  /// Optional user-provided session name
  final String? name;

  /// Target photo and group measured on it, if the user attached one.
  final GroupAnalysis? groupAnalysis;

  /// Rifle, ammunition and lot shot in this session ([SessionSetup.none]
  /// when the user entered none).
  final SessionSetup setup;

  const Session({
    required this.id,
    required this.createdAt,
    required this.bulletWeightGrains,
    required this.shots,
    this.name,
    this.groupAnalysis,
    this.setup = SessionSetup.none,
  });

  /// Number of shots in session
  int get shotCount => shots.length;

  /// Whether session has any shots
  bool get isEmpty => shots.isEmpty;

  /// Whether session has enough shots for statistics (2+)
  bool get hasStatistics => shots.length >= 2;

  /// Most recent shot (null if empty)
  Shot? get lastShot => shots.isEmpty ? null : shots.last;

  /// Average velocity in FPS
  double get averageFps {
    if (shots.isEmpty) return 0;
    final sum = shots.fold<double>(0, (sum, shot) => sum + shot.velocityFps);
    return sum / shots.length;
  }

  /// Average velocity in m/s
  double get averageMs => averageFps * 0.3048;

  /// Minimum velocity in FPS
  double get minFps {
    if (shots.isEmpty) return 0;
    return shots.map((s) => s.velocityFps).reduce(min);
  }

  /// Maximum velocity in FPS
  double get maxFps {
    if (shots.isEmpty) return 0;
    return shots.map((s) => s.velocityFps).reduce(max);
  }

  /// Extreme spread (max - min) in FPS
  double get extremeSpreadFps {
    if (shots.length < 2) return 0;
    return maxFps - minFps;
  }

  /// Median velocity in FPS (population median; averages the two middle
  /// values on even-length samples).
  double get medianFps {
    if (shots.isEmpty) return 0;
    final sorted = shots.map((s) => s.velocityFps).toList()..sort();
    final mid = sorted.length ~/ 2;
    if (sorted.length.isOdd) return sorted[mid];
    return (sorted[mid - 1] + sorted[mid]) / 2.0;
  }

  /// Population standard deviation in FPS: sqrt(Σ(v - mean)² / n).
  ///
  /// Divides by n, not n - 1. This is deliberate: it matches the official
  /// FX Blue app, which showed 13.2 fps for a 42-shot string whose
  /// population SD is 13.2-13.3 and whose sample SD is 13.4-13.5 (across
  /// raw, truncated and rounded fps). Returns 0 below two shots.
  double get standardDeviationFps {
    if (shots.length < 2) return 0;
    final avg = averageFps;
    final sumSquaredDiff = shots.fold<double>(
      0,
      (sum, shot) => sum + pow(shot.velocityFps - avg, 2),
    );
    return sqrt(sumSquaredDiff / shots.length);
  }

  /// Average energy in ft-lbs
  double get averageEnergyFtLbs {
    if (shots.isEmpty) return 0;
    return (bulletWeightGrains * averageFps * averageFps) / 450240.0;
  }

  /// Average energy in Joules
  double get averageEnergyJoules {
    if (shots.isEmpty) return 0;
    final grams = bulletWeightGrains * 0.0648;
    final ms = averageMs;
    return (grams * ms * ms) / 2000.0;
  }

  /// BC and downrange-velocity statistics for the session's detail page,
  /// or null when no shot carries either (most chronographs send neither).
  BallisticSummary? get ballisticSummary => BallisticSummary.of(shots);

  /// The session's most common drag model and its mean BC, for
  /// prefilling a ballistics calculator. Null when no shot has a usable
  /// BC. See [BallisticHint.of].
  BallisticHint? get ballisticHint => BallisticHint.of(shots);

  /// Create a new session with an additional shot
  /// [timestamp] defaults to now. GATT chronographs pass the moment the
  /// shot notification arrived: rapid fire queues behind SharedPreferences
  /// writes, and stamping at persist time would record the storage delay
  /// as the shot interval. [bc], [dragModelId] and [pocketProBcType] are
  /// what the chronograph reported for this shot (see [Shot]); a BC that
  /// fails [Shot.plausibleBc] is dropped together with its drag model.
  Session addShot(
    double velocityFps, {
    DateTime? timestamp,
    double? bc,
    int? dragModelId,
    int? pocketProBcType,
  }) {
    final keptBc = Shot.plausibleBc(bc);
    final newShot = Shot(
      number: shots.length + 1,
      velocityFps: velocityFps,
      timestamp: timestamp ?? DateTime.now(),
      bc: keptBc,
      dragModelId: keptBc == null ? null : dragModelId,
      pocketProBcType: keptBc == null ? null : pocketProBcType,
    );
    return Session(
      id: id,
      createdAt: createdAt,
      bulletWeightGrains: bulletWeightGrains,
      shots: [...shots, newShot],
      name: name,
      groupAnalysis: groupAnalysis,
      setup: setup,
    );
  }

  /// Create a copy with updated fields
  Session copyWith({
    String? id,
    DateTime? createdAt,
    double? bulletWeightGrains,
    List<Shot>? shots,
    String? name,
    SessionSetup? setup,
  }) {
    return Session(
      id: id ?? this.id,
      createdAt: createdAt ?? this.createdAt,
      bulletWeightGrains: bulletWeightGrains ?? this.bulletWeightGrains,
      shots: shots ?? this.shots,
      name: name ?? this.name,
      groupAnalysis: groupAnalysis,
      setup: setup ?? this.setup,
    );
  }

  /// This session with [analysis] attached, or with none when null.
  Session withGroupAnalysis(GroupAnalysis? analysis) {
    return Session(
      id: id,
      createdAt: createdAt,
      bulletWeightGrains: bulletWeightGrains,
      shots: shots,
      name: name,
      groupAnalysis: analysis,
      setup: setup,
    );
  }

  /// Create from JSON (for persistence).
  ///
  /// `groupAnalysis` is optional (sessions saved before it existed have
  /// none) and lenient: a malformed one reads as null instead of failing
  /// the whole session. The setup keys (`rifle`, `ammo`, `ammoLot`) are
  /// optional and lenient too; see [SessionSetup.fromJson].
  factory Session.fromJson(Map<String, dynamic> json) {
    return Session(
      id: json['id'] as String,
      createdAt: DateTime.parse(json['createdAt'] as String),
      bulletWeightGrains: (json['bulletWeightGrains'] as num).toDouble(),
      shots: (json['shots'] as List)
          .map((s) => Shot.fromJson(s as Map<String, dynamic>))
          .toList(),
      name: json['name'] as String?,
      groupAnalysis: GroupAnalysis.tryParse(json['groupAnalysis']),
      setup: SessionSetup.fromJson(json),
    );
  }

  /// Convert to JSON (for persistence).
  ///
  /// `groupAnalysis` and the setup keys are written only when present, so
  /// a session without them serialises exactly as before. Older builds ignore the
  /// key: they still load the session, but drop the analysis (and leave
  /// its image file behind) if they re-save it.
  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'createdAt': createdAt.toIso8601String(),
      'bulletWeightGrains': bulletWeightGrains,
      'shots': shots.map((s) => s.toJson()).toList(),
      'name': name,
      if (groupAnalysis != null) 'groupAnalysis': groupAnalysis!.toJson(),
      ...setup.toJson(),
    };
  }

  /// Format session for display in history list
  String get displayTitle {
    if (name != null && name!.isNotEmpty) return name!;
    return '${createdAt.day}/${createdAt.month}/${createdAt.year} ${createdAt.hour}:${createdAt.minute.toString().padLeft(2, '0')}';
  }

  @override
  String toString() {
    return 'Session($id, $shotCount shots, avg: ${averageFps.toStringAsFixed(0)} fps)';
  }
}
