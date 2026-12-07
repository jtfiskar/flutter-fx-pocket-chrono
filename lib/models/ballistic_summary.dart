import 'dart:math';

import 'drag_model.dart';
import 'shot.dart';

/// Mean, SD and ES of a set of velocities, in fps.
///
/// SD is the population SD (divide by n), the same convention as
/// `Session.standardDeviationFps`, so the downrange rows read the same way
/// as the muzzle statistics above them. SD and ES are 0 below two values.
class VelocityStats {
  final int count;
  final double meanFps;
  final double sdFps;
  final double esFps;

  const VelocityStats({
    required this.count,
    required this.meanFps,
    required this.sdFps,
    required this.esFps,
  });

  /// Stats over [values]. Must not be empty.
  factory VelocityStats.of(List<double> values) {
    assert(values.isNotEmpty);
    final n = values.length;
    final mean = values.reduce((a, b) => a + b) / n;
    if (n < 2) {
      return VelocityStats(count: n, meanFps: mean, sdFps: 0, esFps: 0);
    }
    final ss = values.fold<double>(0, (s, v) => s + pow(v - mean, 2));
    return VelocityStats(
      count: n,
      meanFps: mean,
      sdFps: sqrt(ss / n),
      esFps: values.reduce(max) - values.reduce(min),
    );
  }
}

/// What a session's shots say about the projectile beyond the muzzle:
/// the chronograph's BC fits and its fitted downrange velocities.
///
/// Built by [BallisticSummary.of], which returns null when no shot carries
/// either, so callers can render the block only when there is data.
class BallisticSummary {
  /// Shots whose BC counts here (see [isMeasuredBc]).
  final int bcShotCount;

  /// True when those shots disagree on the canonical drag model. Their
  /// BCs are in different units then, so no mean is given. The True
  /// Ballistic's legacy G1/G7 tables count as G1/G7, so they do not make
  /// a session mixed.
  final bool mixedDragModels;

  /// The drag model every counted BC shares. Null when there is no BC or
  /// the models are mixed.
  final DragModel? dragModel;

  /// Mean of the counted BCs. Null when there is none or the drag models
  /// are mixed.
  final double? meanBc;

  /// Downrange velocity stats keyed by distance in metres, ascending,
  /// holding only the distances at which at least one shot has a value.
  final Map<int, VelocityStats> downrange;

  const BallisticSummary({
    required this.bcShotCount,
    required this.mixedDragModels,
    required this.dragModel,
    required this.meanBc,
    required this.downrange,
  });

  /// Whether [shot]'s BC is a measurement the summary and
  /// [BallisticHint] use: a True Ballistic fit with a known drag model.
  ///
  /// Pocket Pro BCs are stored but left out until someone confirms the
  /// packet's BC field is a per-shot measurement rather than the BC the
  /// user configured on the device. A BC with no drag model (True
  /// Ballistic Basic) or an unknown id has no units this app can name.
  static bool isMeasuredBc(Shot shot) =>
      shot.bc != null && shot.dragModelId != null && shot.dragModel != null;

  static BallisticSummary? of(List<Shot> shots) {
    final bcShots = shots.where(isMeasuredBc).toList();
    final downrange = <int, VelocityStats>{};
    for (final d in Shot.downrangeDistancesM) {
      final values = [
        for (final s in shots)
          if (s.downrangeFps(d) != null) s.downrangeFps(d)!,
      ];
      if (values.isNotEmpty) downrange[d] = VelocityStats.of(values);
    }
    if (bcShots.isEmpty && downrange.isEmpty) return null;

    final models = bcShots.map((s) => s.dragModel!).toSet();
    final single = models.length == 1;
    return BallisticSummary(
      bcShotCount: bcShots.length,
      mixedDragModels: models.length > 1,
      dragModel: single ? models.single : null,
      meanBc: single
          ? bcShots.fold<double>(0, (s, x) => s + x.bc!) / bcShots.length
          : null,
      downrange: downrange,
    );
  }
}

/// A BC and drag model to prefill a ballistics calculator with, taken
/// from a session's shots. See [BallisticHint.of].
class BallisticHint {
  /// Mean BC of the shots fitted against [dragModel].
  final double bc;

  /// The session's most common canonical drag model.
  final DragModel dragModel;

  /// Number of shots [bc] is the mean of.
  final int shotCount;

  const BallisticHint({
    required this.bc,
    required this.dragModel,
    required this.shotCount,
  });

  /// The most common canonical drag model among [shots] with a measured
  /// BC ([BallisticSummary.isMeasuredBc]), and the mean BC of the shots
  /// fitted against it. A tie goes to the model of the latest such shot,
  /// i.e. what the chronograph was last set to. Returns null when no shot
  /// qualifies.
  static BallisticHint? of(List<Shot> shots) {
    final byModel = <DragModel, List<double>>{};
    final lastSeen = <DragModel, int>{};
    for (var i = 0; i < shots.length; i++) {
      final s = shots[i];
      if (!BallisticSummary.isMeasuredBc(s)) continue;
      final m = s.dragModel!;
      (byModel[m] ??= []).add(s.bc!);
      lastSeen[m] = i;
    }
    if (byModel.isEmpty) return null;

    DragModel? best;
    for (final m in byModel.keys) {
      if (best == null) {
        best = m;
        continue;
      }
      final n = byModel[m]!.length;
      final bestN = byModel[best]!.length;
      if (n > bestN || (n == bestN && lastSeen[m]! > lastSeen[best]!)) {
        best = m;
      }
    }
    final bcs = byModel[best]!;
    return BallisticHint(
      bc: bcs.reduce((a, b) => a + b) / bcs.length,
      dragModel: best!,
      shotCount: bcs.length,
    );
  }

  @override
  String toString() =>
      'BallisticHint(BC ${bc.toStringAsFixed(4)} ${dragModel.label}, '
      '$shotCount shots)';
}
