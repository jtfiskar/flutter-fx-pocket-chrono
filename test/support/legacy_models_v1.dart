// Verbatim copy of upstream's Shot and Session models from before
// velocityFps became a double (`git show 93b27c5:lib/models/shot.dart`
// and `:lib/models/session.dart`), with the classes renamed to
// LegacyShot / LegacySession and the two files joined. Tests run JSON
// written by the current code through this parser to prove an older
// build can still read it.
//
// Do not edit to match the current models; it stands in for the old build.

import 'dart:math';

/// Represents a shooting session with multiple shots and statistics.
class LegacySession {
  /// Unique session identifier
  final String id;

  /// When the session was created
  final DateTime createdAt;

  /// Bullet weight in grains used for energy calculations
  final double bulletWeightGrains;

  /// List of shots in this session
  final List<LegacyShot> shots;

  /// Optional user-provided session name
  final String? name;

  const LegacySession({
    required this.id,
    required this.createdAt,
    required this.bulletWeightGrains,
    required this.shots,
    this.name,
  });

  /// Number of shots in session
  int get shotCount => shots.length;

  /// Whether session has any shots
  bool get isEmpty => shots.isEmpty;

  /// Whether session has enough shots for statistics (2+)
  bool get hasStatistics => shots.length >= 2;

  /// Most recent shot (null if empty)
  LegacyShot? get lastShot => shots.isEmpty ? null : shots.last;

  /// Average velocity in FPS
  double get averageFps {
    if (shots.isEmpty) return 0;
    final sum = shots.fold<int>(0, (sum, shot) => sum + shot.velocityFps);
    return sum / shots.length;
  }

  /// Average velocity in m/s
  double get averageMs => averageFps * 0.3048;

  /// Minimum velocity in FPS
  int get minFps {
    if (shots.isEmpty) return 0;
    return shots.map((s) => s.velocityFps).reduce(min);
  }

  /// Maximum velocity in FPS
  int get maxFps {
    if (shots.isEmpty) return 0;
    return shots.map((s) => s.velocityFps).reduce(max);
  }

  /// Extreme spread (max - min) in FPS
  int get extremeSpreadFps {
    if (shots.length < 2) return 0;
    return maxFps - minFps;
  }

  /// Median velocity in FPS (population median; averages the two middle
  /// values on even-length samples).
  double get medianFps {
    if (shots.isEmpty) return 0;
    final sorted = shots.map((s) => s.velocityFps).toList()..sort();
    final mid = sorted.length ~/ 2;
    if (sorted.length.isOdd) return sorted[mid].toDouble();
    return (sorted[mid - 1] + sorted[mid]) / 2.0;
  }

  /// Standard deviation in FPS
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

  /// Create a new session with an additional shot
  /// [timestamp] defaults to now. GATT chronographs pass the moment the
  /// shot notification arrived: rapid fire queues behind SharedPreferences
  /// writes, and stamping at persist time would record the storage delay
  /// as the shot interval.
  LegacySession addShot(int velocityFps, {DateTime? timestamp}) {
    final newShot = LegacyShot(
      number: shots.length + 1,
      velocityFps: velocityFps,
      timestamp: timestamp ?? DateTime.now(),
    );
    return LegacySession(
      id: id,
      createdAt: createdAt,
      bulletWeightGrains: bulletWeightGrains,
      shots: [...shots, newShot],
      name: name,
    );
  }

  /// Create a copy with updated fields
  LegacySession copyWith({
    String? id,
    DateTime? createdAt,
    double? bulletWeightGrains,
    List<LegacyShot>? shots,
    String? name,
  }) {
    return LegacySession(
      id: id ?? this.id,
      createdAt: createdAt ?? this.createdAt,
      bulletWeightGrains: bulletWeightGrains ?? this.bulletWeightGrains,
      shots: shots ?? this.shots,
      name: name ?? this.name,
    );
  }

  /// Create from JSON (for persistence)
  factory LegacySession.fromJson(Map<String, dynamic> json) {
    return LegacySession(
      id: json['id'] as String,
      createdAt: DateTime.parse(json['createdAt'] as String),
      bulletWeightGrains: (json['bulletWeightGrains'] as num).toDouble(),
      shots: (json['shots'] as List)
          .map((s) => LegacyShot.fromJson(s as Map<String, dynamic>))
          .toList(),
      name: json['name'] as String?,
    );
  }

  /// Convert to JSON (for persistence)
  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'createdAt': createdAt.toIso8601String(),
      'bulletWeightGrains': bulletWeightGrains,
      'shots': shots.map((s) => s.toJson()).toList(),
      'name': name,
    };
  }

  /// Format session for display in history list
  String get displayTitle {
    if (name != null && name!.isNotEmpty) return name!;
    return '${createdAt.day}/${createdAt.month}/${createdAt.year} ${createdAt.hour}:${createdAt.minute.toString().padLeft(2, '0')}';
  }

  @override
  String toString() {
    return 'LegacySession($id, $shotCount shots, avg: ${averageFps.toStringAsFixed(0)} fps)';
  }
}

/// Represents a single shot/velocity measurement in a session.
class LegacyShot {
  /// LegacyShot number within the session (1-based)
  final int number;

  /// Velocity in feet per second (raw measurement)
  final int velocityFps;

  /// Timestamp when shot was recorded
  final DateTime timestamp;

  const LegacyShot({
    required this.number,
    required this.velocityFps,
    required this.timestamp,
  });

  /// Velocity in meters per second
  double get velocityMs => velocityFps * 0.3048;

  /// Calculate energy in foot-pounds given bullet weight in grains
  double energyFtLbs(double grains) {
    return (grains * velocityFps * velocityFps) / 450240.0;
  }

  /// Calculate energy in Joules given bullet weight in grains
  double energyJoules(double grains) {
    final grams = grains * 0.0648;
    final ms = velocityMs;
    return (grams * ms * ms) / 2000.0;
  }

  /// Create from JSON (for persistence)
  factory LegacyShot.fromJson(Map<String, dynamic> json) {
    return LegacyShot(
      number: json['number'] as int,
      velocityFps: json['velocityFps'] as int,
      timestamp: DateTime.parse(json['timestamp'] as String),
    );
  }

  /// Convert to JSON (for persistence)
  Map<String, dynamic> toJson() {
    return {
      'number': number,
      'velocityFps': velocityFps,
      'timestamp': timestamp.toIso8601String(),
    };
  }

  @override
  String toString() {
    return 'LegacyShot(#$number: $velocityFps fps)';
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is LegacyShot &&
        other.number == number &&
        other.velocityFps == velocityFps &&
        other.timestamp == timestamp;
  }

  @override
  int get hashCode => Object.hash(number, velocityFps, timestamp);
}
