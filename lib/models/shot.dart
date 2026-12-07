import 'drag_model.dart';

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

  /// Ballistic coefficient the chronograph reported for this shot, in the
  /// units of its drag model: the True Ballistic's per-shot fit, or the
  /// BC field of a Pocket Pro packet. Null when the device sent none:
  /// broadcast devices never do, and a True Ballistic shot whose BC fit
  /// failed (a 0x0C packet) has none either. Only a [plausibleBc] is ever
  /// stored.
  final double? bc;

  /// True Ballistic drag-model id (0x0B byte 8, `TrueBallisticDragModel`),
  /// stored raw so the legacy tables and ids this app does not know yet
  /// survive. Set only together with [bc]. See [dragModel] for the
  /// canonical value.
  final int? dragModelId;

  /// Pocket Pro `bc_type`, stored raw: its firmware numbers drag models
  /// differently from the True Ballistic (see
  /// [DragModel.fromPocketProBcType]). Set only together with [bc].
  final int? pocketProBcType;

  /// Fitted velocity at 50 m, fps, from the True Ballistic's "3rd party
  /// interface" string. Null when absent or when the device sent `00000`
  /// (no BC fit): never a real zero velocity.
  final double? velocity50mFps;

  /// Fitted velocity at 100 m, fps. Same source and rules as
  /// [velocity50mFps].
  final double? velocity100mFps;

  const Shot({
    required this.number,
    required this.velocityFps,
    required this.timestamp,
    this.bc,
    this.dragModelId,
    this.pocketProBcType,
    this.velocity50mFps,
    this.velocity100mFps,
  });

  /// Canonical drag model of [bc], whichever chronograph sent it. Null
  /// when there is no BC, the device reported no model (True Ballistic
  /// Basic, Pocket Pro NONE), or an id this app does not know.
  DragModel? get dragModel {
    if (bc == null) return null;
    if (dragModelId != null) {
      return DragModel.fromTrueBallisticId(dragModelId!);
    }
    if (pocketProBcType != null) {
      return DragModel.fromPocketProBcType(pocketProBcType!);
    }
    return null;
  }

  /// Largest BC accepted as a measurement. Real G1/G7/RA4/GA BCs sit well
  /// below 1.0; anything above 2.0 is a corrupt or misread value.
  static const double maxPlausibleBc = 2.0;

  /// [v] as a BC worth storing, or null: it must be finite, positive, no
  /// more than [maxPlausibleBc], and not round to zero at the 1e-6 it is
  /// stored to. An implausible value is dropped, never clamped.
  static double? plausibleBc(Object? v) {
    if (v is! num || !v.isFinite || v <= 0 || v > maxPlausibleBc) {
      return null;
    }
    if (_roundToMillionth(v.toDouble()) == 0) return null;
    return v.toDouble();
  }

  static double _roundToMillionth(double v) => (v * 1e6).round() / 1e6;

  /// Fitted velocity at [metres] downrange, or null when this shot has
  /// none. Only the distances in [downrangeDistancesM] are ever set.
  double? downrangeFps(int metres) => switch (metres) {
        50 => velocity50mFps,
        100 => velocity100mFps,
        _ => null,
      };

  /// Distances, in metres, at which a shot can carry a fitted velocity.
  /// Fixed by the True Ballistic's firmware.
  static const List<int> downrangeDistancesM = [50, 100];

  /// This shot with fitted downrange velocities attached. The True
  /// Ballistic sends them on a separate characteristic just after the
  /// shot packet, so they arrive after the shot is already recorded.
  Shot withDownrange({double? velocity50mFps, double? velocity100mFps}) {
    return Shot(
      number: number,
      velocityFps: velocityFps,
      timestamp: timestamp,
      bc: bc,
      dragModelId: dragModelId,
      pocketProBcType: pocketProBcType,
      velocity50mFps: velocity50mFps,
      velocity100mFps: velocity100mFps,
    );
  }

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
  ///
  /// The ballistic fields are all optional and absent from sessions saved
  /// before they existed. A missing, non-numeric or non-positive value
  /// (or a BC that fails [plausibleBc]) reads as null rather than failing
  /// the whole session, and never as a real zero.
  factory Shot.fromJson(Map<String, dynamic> json) {
    final exact = json['velocityFpsExact'] as num?;
    final bc = plausibleBc(json['bc']);
    return Shot(
      number: json['number'] as int,
      velocityFps: (exact ?? json['velocityFps'] as num).toDouble(),
      timestamp: DateTime.parse(json['timestamp'] as String),
      bc: bc,
      // A drag model without a BC describes nothing; drop it.
      dragModelId: bc == null ? null : _int(json['dragModelId']),
      pocketProBcType: bc == null ? null : _int(json['pocketProBcType']),
      velocity50mFps: _positive(json['velocity50mFps']),
      velocity100mFps: _positive(json['velocity100mFps']),
    );
  }

  static double? _positive(Object? v) =>
      v is num && v.isFinite && v > 0 ? v.toDouble() : null;

  static int? _int(Object? v) => v is int ? v : null;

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
  ///
  /// The ballistic fields follow the same rule: each key is written only
  /// when the shot has a value, so a shot without them serialises exactly
  /// as before. Older builds ignore keys they do not know, so they still
  /// load these shots (and drop the extra fields if they re-save).
  /// [bc] is rounded to 1e-6, well inside the float32 the devices send,
  /// and is written (with its drag model) only if it passes [plausibleBc];
  /// downrange velocities are rounded to 0.01 fps like `velocityFpsExact`.
  Map<String, dynamic> toJson() {
    final exact = _roundToHundredth(velocityFps);
    final bc = plausibleBc(this.bc);
    return {
      'number': number,
      'velocityFps': velocityFps.round(),
      if (exact != exact.roundToDouble()) 'velocityFpsExact': exact,
      'timestamp': timestamp.toIso8601String(),
      if (bc != null) 'bc': _roundToMillionth(bc),
      if (bc != null && dragModelId != null) 'dragModelId': dragModelId,
      if (bc != null && pocketProBcType != null)
        'pocketProBcType': pocketProBcType,
      if (velocity50mFps != null)
        'velocity50mFps': _roundToHundredth(velocity50mFps!),
      if (velocity100mFps != null)
        'velocity100mFps': _roundToHundredth(velocity100mFps!),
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
        other.timestamp == timestamp &&
        other.bc == bc &&
        other.dragModelId == dragModelId &&
        other.pocketProBcType == pocketProBcType &&
        other.velocity50mFps == velocity50mFps &&
        other.velocity100mFps == velocity100mFps;
  }

  @override
  int get hashCode => Object.hash(number, velocityFps, timestamp, bc,
      dragModelId, pocketProBcType, velocity50mFps, velocity100mFps);
}
