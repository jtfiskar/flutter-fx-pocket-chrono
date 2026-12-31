/// Represents a single shot/velocity measurement in a session.
class Shot {
  /// Shot number within the session (1-based)
  final int number;

  /// Velocity in feet per second (raw measurement).
  ///
  /// A double because the GATT chronographs report fractions: the Pocket
  /// Pro sends ASCII fps (e.g. `3200.5`) and the True Ballistic's value is
  /// converted from m/s. Broadcast devices (Pocket V2 / D1) report whole
  /// fps, which simply land here as `892.0`.
  final double velocityFps;

  /// Timestamp when shot was recorded
  final DateTime timestamp;

  const Shot({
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

  /// Create from JSON (for persistence).
  ///
  /// Prefers `velocityFpsExact` (written only for fractional readings) and
  /// falls back to `velocityFps`, which every session ever saved has: ints
  /// (`892`) from older versions, the rounded int from this one.
  factory Shot.fromJson(Map<String, dynamic> json) {
    final exact = json['velocityFpsExact'] as num?;
    return Shot(
      number: json['number'] as int,
      velocityFps: (exact ?? json['velocityFps'] as num).toDouble(),
      timestamp: DateTime.parse(json['timestamp'] as String),
    );
  }

  /// Convert to JSON (for persistence).
  ///
  /// `velocityFps` is always the rounded int, exactly what versions before
  /// the double field expect: their `as int` cast would throw on `3200.5`,
  /// they would skip the whole session, and their next save would drop it
  /// from storage for good. The fraction goes in a separate
  /// `velocityFpsExact`, rounded to 0.01 fps (finer than any supported
  /// chronograph resolves) so the True Ballistic's m/s-derived values do
  /// not store 17 significant digits. It is written only when the value is
  /// fractional, so whole-number sessions keep the old format byte for
  /// byte.
  Map<String, dynamic> toJson() {
    final exact = _roundToHundredth(velocityFps);
    return {
      'number': number,
      'velocityFps': velocityFps.round(),
      if (exact != exact.roundToDouble()) 'velocityFpsExact': exact,
      'timestamp': timestamp.toIso8601String(),
    };
  }

  static double _roundToHundredth(double fps) => (fps * 100).round() / 100;

  @override
  String toString() {
    return 'Shot(#$number: $velocityFps fps)';
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is Shot &&
        other.number == number &&
        other.velocityFps == velocityFps &&
        other.timestamp == timestamp;
  }

  @override
  int get hashCode => Object.hash(number, velocityFps, timestamp);
}
