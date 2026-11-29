import 'dart:math';

import '../models/drag_model.dart';
import 'atmosphere.dart';
import 'drag_tables.dart';

/// Unit constants used by the ballistics code (all exact by definition,
/// except the ft·lbf/J factor which is exact to the digits given).
class BallisticUnits {
  BallisticUnits._();

  static const double metresPerYard = 0.9144;
  static const double metresPerFoot = 0.3048;
  static const double metresPerInch = 0.0254;
  static const double msPerMph = 0.44704;
  static const double kgPerGrain = 64.79891e-6;
  static const double joulesPerFtLb = 1.3558179483;

  /// 1 lb/in² expressed in kg/m², for converting a BC to SI.
  static const double kgM2PerLbIn2 = 0.45359237 / (0.0254 * 0.0254);

  /// One true minute of angle (1/60 degree), radians.
  static const double radiansPerMoa = pi / (180 * 60);
}

/// Input the solver rejects, with a message fit to show the user.
class BallisticsException implements Exception {
  final String message;
  const BallisticsException(this.message);

  @override
  String toString() => 'BallisticsException: $message';
}

/// Everything that defines one trajectory. SI units throughout, except the
/// BC (lb/in², as every manufacturer and chronograph quotes it) and the
/// projectile weight (grains, as the rest of this app stores it).
///
/// Drag comes from one of two sources:
/// * a BC against a standard drag function ([bc] + [dragModel]), the usual
///   case; or
/// * a constant drag coefficient ([constantCd] + [caliberM]), for
///   projectiles no standard function describes, such as flat-nosed match
///   wadcutter pellets at 10 m speeds. The weight then sets the drag too.
class TrajectoryInput {
  /// Muzzle velocity, m/s.
  final double muzzleVelocityMs;

  /// Ballistic coefficient against [dragModel], lb/in².
  final double bc;

  /// Ignored when [constantCd] is set.
  final DragModel dragModel;

  /// When set, drag uses this constant drag coefficient (referenced to the
  /// frontal area of a [caliberM] circle) instead of [bc] and [dragModel].
  final double? constantCd;

  /// Projectile diameter, m. Needed only with [constantCd].
  final double? caliberM;

  /// Projectile weight, grains. Only used for energy, except with
  /// [constantCd], where it also sets the drag deceleration.
  final double bulletWeightGrains;

  /// Height of the sight line above the bore axis at the muzzle, m.
  final double sightHeightM;

  /// Range at which the path crosses the line of sight (going down), m.
  final double zeroRangeM;

  /// Full-value crosswind, m/s. Positive pushes the projectile to the
  /// right (wind from 9 o'clock); drift then comes out positive.
  final double crosswindMs;

  final Atmosphere atmosphere;

  const TrajectoryInput({
    required this.muzzleVelocityMs,
    required this.bc,
    required this.dragModel,
    required this.bulletWeightGrains,
    required this.sightHeightM,
    required this.zeroRangeM,
    this.crosswindMs = 0,
    this.atmosphere = Atmosphere.icao,
    this.constantCd,
    this.caliberM,
  });

  bool get usesConstantCd => constantCd != null;

  /// Throws [BallisticsException] if the input cannot be solved.
  void validate() {
    if (!muzzleVelocityMs.isFinite || muzzleVelocityMs <= 0) {
      throw const BallisticsException('Muzzle velocity must be above zero.');
    }
    final cd = constantCd;
    if (cd != null) {
      if (!cd.isFinite || cd <= 0) {
        throw const BallisticsException('Cd must be above zero.');
      }
      final d = caliberM;
      if (d == null || !d.isFinite || d <= 0) {
        throw const BallisticsException('Caliber must be above zero.');
      }
    } else {
      if (!bc.isFinite || bc <= 0) {
        throw const BallisticsException('BC must be above zero.');
      }
      if (!hasDragTable(dragModel)) {
        throw BallisticsException(unsupportedDragModelReason(dragModel)!);
      }
    }
    if (!bulletWeightGrains.isFinite || bulletWeightGrains <= 0) {
      throw const BallisticsException('Projectile weight must be above zero.');
    }
    if (!sightHeightM.isFinite || sightHeightM < 0) {
      throw const BallisticsException('Sight height cannot be negative.');
    }
    if (!zeroRangeM.isFinite || zeroRangeM <= 0) {
      throw const BallisticsException('Zero range must be above zero.');
    }
    if (!crosswindMs.isFinite) {
      throw const BallisticsException('Wind speed must be a number.');
    }
    final a = atmosphere;
    if (!a.temperatureC.isFinite ||
        a.temperatureC <= -100 ||
        !a.pressureHpa.isFinite ||
        a.pressureHpa <= 0 ||
        !a.relativeHumidity.isFinite) {
      throw const BallisticsException('Atmosphere values are out of range.');
    }
  }
}

/// The trajectory at one range.
class TrajectoryRow {
  /// Horizontal distance from the muzzle, m.
  final double rangeM;

  /// Height relative to the line of sight, m. Negative = below.
  final double pathM;

  /// Lateral drift, m. Positive = in the direction the wind blows.
  final double windageM;

  final double velocityMs;
  final double mach;
  final double timeS;

  /// Kinetic energy, J.
  final double energyJ;

  const TrajectoryRow({
    required this.rangeM,
    required this.pathM,
    required this.windageM,
    required this.velocityMs,
    required this.mach,
    required this.timeS,
    required this.energyJ,
  });

  double get rangeYards => rangeM / BallisticUnits.metresPerYard;
  double get pathInches => pathM / BallisticUnits.metresPerInch;
  double get pathCm => pathM * 100;
  double get windageInches => windageM / BallisticUnits.metresPerInch;
  double get windageCm => windageM * 100;
  double get velocityFps => velocityMs / BallisticUnits.metresPerFoot;
  double get energyFtLbs => energyJ / BallisticUnits.joulesPerFtLb;

  /// Elevation hold, true MOA. Positive = hold (or dial) up. Null at the
  /// muzzle, where an angle is undefined.
  double? get holdMoa {
    final r = _holdRad(pathM);
    return r == null ? null : r / BallisticUnits.radiansPerMoa;
  }

  /// Elevation hold, mrad. Positive = hold (or dial) up.
  double? get holdMrad {
    final r = _holdRad(pathM);
    return r == null ? null : r * 1000;
  }

  /// Wind hold, true MOA, to be held into the wind. Null at the muzzle.
  double? get windageHoldMoa {
    final r = _holdRad(-windageM);
    return r == null ? null : r / BallisticUnits.radiansPerMoa;
  }

  /// Wind hold, mrad, to be held into the wind.
  double? get windageHoldMrad {
    final r = _holdRad(-windageM);
    return r == null ? null : r * 1000;
  }

  double? _holdRad(double offsetM) =>
      rangeM <= 0 ? null : -atan2(offsetM, rangeM);
}

/// Why a table has fewer rows than were asked for.
enum TrajectoryEnd {
  /// Every requested range was reached.
  complete,

  /// The projectile all but stopped moving downrange (horizontal speed
  /// under 1 m/s): it is falling rather than travelling.
  stalled,

  /// The 60 s flight-time cap was reached first (a very slow, very draggy
  /// projectile still creeping downrange).
  timeLimit,
}

/// A computed table plus what was needed to produce it.
class TrajectoryTable {
  final List<TrajectoryRow> rows;

  /// Bore elevation above the line of sight that puts the zero at
  /// [TrajectoryInput.zeroRangeM], radians.
  final double launchAngleRad;

  /// Whether every requested range was reached and, if not, why not;
  /// [rows] then ends early.
  final TrajectoryEnd end;

  const TrajectoryTable({
    required this.rows,
    required this.launchAngleRad,
    required this.end,
  });

  bool get complete => end == TrajectoryEnd.complete;

  double get launchAngleMoa => launchAngleRad / BallisticUnits.radiansPerMoa;
}

/// Point-mass (3-DOF) trajectory solver.
///
/// The projectile is a point acted on by gravity and by drag along its
/// velocity relative to the air: a = -ρ·Cd(M)·π/(8·BC)·|v_rel|·v_rel − g,
/// where Cd(M) is the standard drag function of the BC's model, ρ the air
/// density and BC is in kg/m². With a constant Cd the same law is used with
/// BC replaced by the projectile's sectional density m/d² (form factor 1)
/// and Cd(M) by the constant, i.e. a = -ρ·Cd·(π·d²/4)/(2·m)·|v_rel|·v_rel.
/// Mach is always v_rel over the speed of sound at the air temperature. The equations are integrated in time with
/// classic fourth-order Runge-Kutta at a small fixed step. Values at each
/// requested range are taken by cubic Hermite interpolation inside the
/// integration step that crosses that range (positions with their
/// velocities, velocities with their accelerations), so every row is exact
/// to the integrator's accuracy whatever the table step.
///
/// The line of sight is horizontal (no incline), and spin drift, Coriolis
/// and aerodynamic jump are not modelled.
class TrajectorySolver {
  static const double _g = 9.80665;

  /// Integration stops once horizontal speed falls below this.
  static const double _minDownrangeSpeedMs = 1.0;

  /// Integration stops after this long in flight.
  static const double _maxTimeS = 60.0;

  final TrajectoryInput input;
  final double _dt;
  final double _rho;
  final double _sound;
  /// BC in kg/m², or the sectional density m/d² in constant-Cd mode.
  final double _bcSi;

  /// [timeStepS] defaults to the time the projectile takes to fly 0.5 m at
  /// muzzle velocity, kept within 20 µs..5 ms. Tests pass a smaller one to
  /// check convergence.
  TrajectorySolver(this.input, {double? timeStepS})
      : _dt = timeStepS ??
            (input.muzzleVelocityMs > 0
                ? (0.5 / input.muzzleVelocityMs).clamp(2e-5, 5e-3)
                : 1e-3),
        _rho = input.atmosphere.densityKgM3,
        _sound = input.atmosphere.speedOfSoundMs,
        _bcSi = input.constantCd != null
            ? _sectionalDensity(input)
            : input.bc * BallisticUnits.kgM2PerLbIn2 {
    input.validate();
  }

  static double _sectionalDensity(TrajectoryInput input) {
    final d = input.caliberM ?? 0;
    final m = input.bulletWeightGrains * BallisticUnits.kgPerGrain;
    // Validation (run next) rejects d <= 0; avoid a division by zero first.
    return d > 0 ? m / (d * d) : double.nan;
  }

  double? _launchAngle;

  /// Bore elevation that zeroes the trajectory at the zero range, radians.
  double get launchAngleRad => _launchAngle ??= _solveZero();

  /// Flight-time cap, s; [TrajectoryEnd.timeLimit] reports hitting it.
  static double get maxTimeS => _maxTimeS;

  /// Rows at every multiple of [stepM] from 0 to [maxRangeM], plus a row at
  /// exactly [maxRangeM] when it is not a multiple of the step, and a row
  /// at the zero range when that is off the grid but within [maxRangeM].
  TrajectoryTable table({required double stepM, required double maxRangeM}) {
    if (!stepM.isFinite || stepM <= 0) {
      throw const BallisticsException('Range step must be above zero.');
    }
    if (!maxRangeM.isFinite || maxRangeM <= 0) {
      throw const BallisticsException('Maximum range must be above zero.');
    }
    // Index-based ranges (k * step, not an accumulated sum) so a 1-unit
    // table and a 10-unit table ask for distances identical to rounding
    // (<= 1e-9).
    final count = (maxRangeM / stepM + 1e-9).floor();
    if (count > 20000) {
      throw const BallisticsException('Too many rows: use a larger step.');
    }
    final ranges = [for (var k = 0; k <= count; k++) k * stepM];
    void addOffGrid(double r) {
      if (r > maxRangeM * (1 + 1e-12)) return;
      final k = r / stepM;
      if ((k - k.round()).abs() < 1e-9) return; // already a grid row
      // Already added (e.g. the zero sits exactly at an off-grid max).
      if (ranges.any((x) => (x - r).abs() <= 1e-9 * stepM)) return;
      ranges.add(r);
    }

    addOffGrid(maxRangeM);
    addOffGrid(input.zeroRangeM);
    ranges.sort();
    return solveAt(ranges);
  }

  /// Rows at the given ranges, m, which must be ascending and >= 0.
  TrajectoryTable solveAt(List<double> rangesM) {
    final angle = launchAngleRad;
    final rows = <TrajectoryRow>[];
    final end = _integrate(angle, rangesM, (s, t) {
      rows.add(_row(s, t));
    });
    return TrajectoryTable(rows: rows, launchAngleRad: angle, end: end);
  }

  TrajectoryRow _row(_State s, double t) {
    final v = sqrt(s.vx * s.vx + s.vy * s.vy + s.vz * s.vz);
    final mass = input.bulletWeightGrains * BallisticUnits.kgPerGrain;
    return TrajectoryRow(
      rangeM: s.x,
      pathM: s.y - input.sightHeightM,
      windageM: s.z,
      velocityMs: v,
      mach: v / _sound,
      timeS: t,
      energyJ: 0.5 * mass * v * v,
    );
  }

  /// Find the launch angle at which the bore-frame height at the zero
  /// range equals the sight height (path = 0). Secant iteration; each
  /// evaluation integrates only out to the zero range.
  double _solveZero() {
    final xz = input.zeroRangeM;
    final h = input.sightHeightM;
    double? err(double angle) {
      double? y;
      _integrate(angle, [xz], (s, _) => y = s.y);
      return y == null ? null : y! - h;
    }

    // Vacuum estimate, then nudge for the second secant point.
    final tFlat = xz / input.muzzleVelocityMs;
    var a0 = atan2(h + 0.5 * _g * tFlat * tFlat, xz);
    var a1 = a0 + 1e-3;
    var e0 = err(a0);
    var e1 = err(a1);
    if (e0 == null || e1 == null) throw _unreachable();
    for (var i = 0; i < 50; i++) {
      if (e1!.abs() < 1e-7) return a1;
      final denom = e1 - e0!;
      if (denom == 0) break;
      var a2 = a1 - e1 * (a1 - a0) / denom;
      if (a2 > pi / 4) a2 = (a1 + pi / 4) / 2;
      if (a2 < -pi / 4) a2 = (a1 - pi / 4) / 2;
      a0 = a1;
      e0 = e1;
      a1 = a2;
      e1 = err(a1);
      if (e1 == null) throw _unreachable();
    }
    if (e1!.abs() < 1e-5) return a1;
    throw _unreachable();
  }

  BallisticsException _unreachable() => const BallisticsException(
      'Cannot zero at that range: the projectile does not reach it with '
      'these inputs.');

  /// Integrate from the muzzle at [angle] and call [emit] with the
  /// interpolated state at each of [targets] (ascending) as it is crossed.
  /// Stops after the last target, or when the projectile stalls or the
  /// flight-time cap is hit, and says which.
  TrajectoryEnd _integrate(
    double angle,
    List<double> targets,
    void Function(_State s, double t) emit,
  ) {
    if (targets.isEmpty) return TrajectoryEnd.complete;
    final v0 = input.muzzleVelocityMs;
    var s = _State(0, 0, 0, v0 * cos(angle), v0 * sin(angle), 0);
    var t = 0.0;
    var next = 0;
    // A target exactly at the muzzle (or before it) is the initial state.
    while (next < targets.length && targets[next] <= 0) {
      emit(s, 0);
      next++;
    }
    var d = _deriv(s);
    final h = _dt;
    while (next < targets.length) {
      final s1 = _rk4(s, d, h);
      final d1 = _deriv(s1);
      while (next < targets.length && targets[next] <= s1.x) {
        final tau = _solveTau(s, d, s1, d1, h, targets[next]);
        emit(_hermite(s, d, s1, d1, h, tau), t + tau * h);
        next++;
      }
      s = s1;
      d = d1;
      t += h;
      if (next >= targets.length) break;
      if (s.vx < _minDownrangeSpeedMs) return TrajectoryEnd.stalled;
      if (t > _maxTimeS) return TrajectoryEnd.timeLimit;
    }
    return TrajectoryEnd.complete;
  }

  /// Time derivative of [s]: velocities, then accelerations.
  _State _deriv(_State s) {
    final rx = s.vx;
    final ry = s.vy;
    final rz = s.vz - input.crosswindMs;
    final speed = sqrt(rx * rx + ry * ry + rz * rz);
    final cd = input.constantCd ??
        standardDragCoefficient(input.dragModel, speed / _sound);
    final k = _rho * cd * pi / (8 * _bcSi) * speed;
    return _State(s.vx, s.vy, s.vz, -k * rx, -k * ry - _g, -k * rz);
  }

  _State _rk4(_State s, _State k1, double h) {
    final k2 = _deriv(s.addScaled(k1, h / 2));
    final k3 = _deriv(s.addScaled(k2, h / 2));
    final k4 = _deriv(s.addScaled(k3, h));
    return _State(
      s.x + h / 6 * (k1.x + 2 * k2.x + 2 * k3.x + k4.x),
      s.y + h / 6 * (k1.y + 2 * k2.y + 2 * k3.y + k4.y),
      s.z + h / 6 * (k1.z + 2 * k2.z + 2 * k3.z + k4.z),
      s.vx + h / 6 * (k1.vx + 2 * k2.vx + 2 * k3.vx + k4.vx),
      s.vy + h / 6 * (k1.vy + 2 * k2.vy + 2 * k3.vy + k4.vy),
      s.vz + h / 6 * (k1.vz + 2 * k2.vz + 2 * k3.vz + k4.vz),
    );
  }

  /// Fraction of the step at which the Hermite x(τ) reaches [x].
  static double _solveTau(
      _State a, _State da, _State b, _State db, double h, double x) {
    final span = b.x - a.x;
    var tau = span > 0 ? ((x - a.x) / span).clamp(0.0, 1.0) : 0.0;
    for (var i = 0; i < 8; i++) {
      final f = _h(a.x, da.x, b.x, db.x, h, tau) - x;
      final df = _dh(a.x, da.x, b.x, db.x, h, tau);
      if (df == 0) break;
      final step = f / df;
      tau = (tau - step).clamp(0.0, 1.0);
      if (step.abs() < 1e-14) break;
    }
    return tau;
  }

  static _State _hermite(
      _State a, _State da, _State b, _State db, double h, double tau) {
    return _State(
      _h(a.x, da.x, b.x, db.x, h, tau),
      _h(a.y, da.y, b.y, db.y, h, tau),
      _h(a.z, da.z, b.z, db.z, h, tau),
      _h(a.vx, da.vx, b.vx, db.vx, h, tau),
      _h(a.vy, da.vy, b.vy, db.vy, h, tau),
      _h(a.vz, da.vz, b.vz, db.vz, h, tau),
    );
  }

  /// Cubic Hermite value on one step: endpoints p0, p1 with time
  /// derivatives m0, m1, step length h, τ in [0, 1].
  static double _h(
      double p0, double m0, double p1, double m1, double h, double t) {
    final t2 = t * t;
    final t3 = t2 * t;
    return (2 * t3 - 3 * t2 + 1) * p0 +
        (t3 - 2 * t2 + t) * h * m0 +
        (-2 * t3 + 3 * t2) * p1 +
        (t3 - t2) * h * m1;
  }

  /// d/dτ of [_h].
  static double _dh(
      double p0, double m0, double p1, double m1, double h, double t) {
    final t2 = t * t;
    return (6 * t2 - 6 * t) * p0 +
        (3 * t2 - 4 * t + 1) * h * m0 +
        (-6 * t2 + 6 * t) * p1 +
        (3 * t2 - 2 * t) * h * m1;
  }
}

/// Position (m) and velocity (m/s); also reused for their derivatives.
class _State {
  final double x, y, z, vx, vy, vz;
  const _State(this.x, this.y, this.z, this.vx, this.vy, this.vz);

  _State addScaled(_State d, double h) => _State(
        x + d.x * h,
        y + d.y * h,
        z + d.z * h,
        vx + d.vx * h,
        vy + d.vy * h,
        vz + d.vz * h,
      );
}
