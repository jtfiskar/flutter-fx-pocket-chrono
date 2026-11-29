import 'package:flutter_test/flutter_test.dart';
import 'package:chrono_lite/ballistics/atmosphere.dart';
import 'package:chrono_lite/ballistics/drag_tables.dart';
import 'package:chrono_lite/ballistics/trajectory_solver.dart';
import 'package:chrono_lite/models/drag_model.dart';

const _yd = BallisticUnits.metresPerYard;
const _in = BallisticUnits.metresPerInch;
const _fps = BallisticUnits.metresPerFoot;
const _mph = BallisticUnits.msPerMph;
const _hpaPerInHg = 33.8638866667;

double _fToC(double f) => (f - 32) * 5 / 9;

/// One row of a published JBM table: range (yd), drop (in), windage (in),
/// velocity (ft/s), energy (ft·lbf), time (s).
typedef _Ref = (int, double, double, double, double, double);

/// Compare against JBM's printed values. JBM rounds to 0.1 in, 0.1 ft/s,
/// 0.1 ft·lbf and 1 ms, so the tolerances are that rounding plus a little.
void _expectMatches(TrajectoryTable table, List<_Ref> refs) {
  for (final (range, drop, wind, vel, energy, time) in refs) {
    final row = table.rows
        .firstWhere((r) => (r.rangeYards - range).abs() < 1e-6);
    final at = '$range yd';
    expect(row.pathInches, closeTo(drop, 0.15), reason: 'drop @ $at');
    expect(row.windageInches, closeTo(wind, 0.15), reason: 'wind @ $at');
    expect(row.velocityFps, closeTo(vel, 0.3), reason: 'velocity @ $at');
    expect(row.energyFtLbs, closeTo(energy, 0.3), reason: 'energy @ $at');
    expect(row.timeS, closeTo(time, 0.0015), reason: 'time @ $at');
  }
}

/// Reference case G1: Berger 130 gr VLD .264, posted as a JBM
/// `jbmtraj-5.1.cgi` output (23-May-18) in
/// https://forum.nosler.com/threads/heavy-versus-lighter-to-1000.37807/
/// (post #1). JBM inputs: BC 0.562 G1, 130.0 gr, MV 3000.0 ft/s measured
/// 10 ft from the muzzle (JBM back-corrects this to the 3005.9 ft/s its
/// 0-yd row shows, which is what we feed in), sight height 1.50 in,
/// 100 yd zero, 10 mph wind at 90°, 59 °F, 29.92 inHg, 0 % RH, 0 ft.
/// JBM printed: elevation 3.343 MOA, density 0.07647 lb/ft³, speed of
/// sound 1116.4 ft/s.
const _g1Case = TrajectoryInput(
  muzzleVelocityMs: 3005.9 * _fps,
  bc: 0.562,
  dragModel: DragModel.g1,
  bulletWeightGrains: 130,
  sightHeightM: 1.5 * _in,
  zeroRangeM: 100 * _yd,
  crosswindMs: 10 * _mph,
);

const List<_Ref> _g1Refs = [
  (100, -0.0, 0.5, 2833.1, 2316.5, 0.103),
  (200, -2.8, 2.2, 2667.0, 2052.8, 0.212),
  (300, -10.6, 5.0, 2506.9, 1813.7, 0.328),
  (400, -23.8, 9.2, 2352.4, 1597.1, 0.452),
  (500, -43.4, 14.8, 2203.3, 1401.1, 0.583),
  (600, -70.1, 22.1, 2059.6, 1224.3, 0.724),
  (700, -105.0, 31.0, 1921.6, 1065.7, 0.875),
  (800, -149.4, 41.9, 1789.5, 924.3, 1.037),
  (900, -204.7, 55.0, 1664.2, 799.3, 1.211),
  (1000, -272.5, 70.3, 1546.2, 690.0, 1.398),
];

/// Reference case G7 (non-standard atmosphere, altitude): 140 gr .264,
/// JBM output posted in "Help with drop chart", LongRangeHunting
/// (https://www.longrangehunting.com/threads/help-with-drop-chart.308504/,
/// read via https://web.archive.org/web/2024id_/ of that URL). JBM inputs:
/// BC 0.307 G7, 140 gr, MV 3170 ft/s (chronograph distance 0), sight
/// height 2.05 in, 100 yd zero, 10 mph at 90°, 71 °F, 29.92 inHg
/// sea-level-corrected, 40 % RH, altitude 409 ft. JBM printed: density
/// 0.07335 lb/ft³, elevation 3.669 MOA.
final _g7AltitudeCase = TrajectoryInput(
  muzzleVelocityMs: 3170 * _fps,
  bc: 0.307,
  dragModel: DragModel.g7,
  bulletWeightGrains: 140,
  sightHeightM: 2.05 * _in,
  zeroRangeM: 100 * _yd,
  crosswindMs: 10 * _mph,
  atmosphere: Atmosphere.fromSeaLevelPressure(
    temperatureC: _fToC(71),
    seaLevelPressureHpa: 29.92 * _hpaPerInHg,
    altitudeM: 409 * _fps,
    relativeHumidity: 0.40,
  ),
);

const List<_Ref> _g7AltitudeRefs = [
  (500, -34.5, 11.8, 2431.8, 1838.0, 0.540),
  (800, -120.8, 33.0, 2039.9, 1293.4, 0.944),
];

/// Reference case G7 with an Army Standard Metro BC: Nosler 175 gr
/// AccuBond Long Range 7 mm, JBM output published at
/// https://www.nhrifleman.com/browning-x-bolt-speed-175-grain-nosler-accubond-long-range-tests-begin/
/// JBM inputs: library BC 0.364 G7 tagged "(ASM)", 175.0 gr, MV 2950.0
/// ft/s (chronograph distance 0), sight height 1.50 in, 100 yd zero,
/// 10 mph at 90°, 40 °F, 29.92 inHg, 50 % RH, 0 ft. JBM printed: density
/// 0.07925 lb/ft³, speed of sound 1095.8 ft/s, elevation 3.400 MOA.
final _g7MetroCase = TrajectoryInput(
  muzzleVelocityMs: 2950 * _fps,
  bc: Atmosphere.bcFromArmyStandardMetro(0.364),
  dragModel: DragModel.g7,
  bulletWeightGrains: 175,
  sightHeightM: 1.5 * _in,
  zeroRangeM: 100 * _yd,
  crosswindMs: 10 * _mph,
  atmosphere: Atmosphere(
    temperatureC: _fToC(40),
    pressureHpa: 29.92 * _hpaPerInHg,
    relativeHumidity: 0.50,
  ),
);

const List<_Ref> _g7MetroRefs = [
  (100, -0.0, 0.4, 2812.8, 3073.8, 0.104),
  (200, -2.9, 1.8, 2678.7, 2787.7, 0.213),
  (300, -10.6, 4.1, 2547.9, 2522.1, 0.328),
  (400, -23.7, 7.4, 2420.7, 2276.5, 0.449),
  (500, -42.8, 11.9, 2297.0, 2049.9, 0.576),
  (600, -68.4, 17.7, 2177.2, 1841.6, 0.710),
];

/// A typical .22 airgun pellet, for behaviour checks (no reference data).
const _pellet = TrajectoryInput(
  muzzleVelocityMs: 880 * _fps,
  bc: 0.030,
  dragModel: DragModel.g1,
  bulletWeightGrains: 18.13,
  sightHeightM: 2.0 * _in,
  zeroRangeM: 30 * _yd,
);

TrajectoryTable _yards(TrajectoryInput input, double step, double max,
        {double? dt}) =>
    TrajectorySolver(input, timeStepS: dt)
        .table(stepM: step * _yd, maxRangeM: max * _yd);

void main() {
  group('drag tables', () {
    test('table points are returned exactly', () {
      expect(standardDragCoefficient(DragModel.g1, 1.0), 0.4805);
      expect(standardDragCoefficient(DragModel.g7, 1.0), 0.3803);
      expect(standardDragCoefficient(DragModel.g1, 2.0), 0.5934);
      expect(standardDragCoefficient(DragModel.g7, 0.9), 0.1464);
    });

    test('interpolates linearly between points and clamps at the ends', () {
      expect(standardDragCoefficient(DragModel.g1, 0.65),
          closeTo((0.2034 + 0.2165) / 2, 1e-12));
      expect(standardDragCoefficient(DragModel.g1, -1), 0.2629);
      expect(standardDragCoefficient(DragModel.g7, 9), 0.1618);
    });

    test('every DragModel has a table, so none is refused', () {
      expect(dragTableFor(DragModel.g1), hasLength(79 * 2));
      expect(dragTableFor(DragModel.g7), hasLength(84 * 2));
      expect(dragTableFor(DragModel.ra4), hasLength(87 * 2));
      expect(dragTableFor(DragModel.ga), hasLength(41 * 2));
      for (final m in DragModel.values) {
        expect(hasDragTable(m), isTrue, reason: m.label);
        expect(unsupportedDragModelReason(m), isNull, reason: m.label);
      }
    });

    test('RA4 points match JBM ra4.txt', () {
      expect(standardDragCoefficient(DragModel.ra4, 0), 0.2283);
      expect(standardDragCoefficient(DragModel.ra4, 0.9), 0.2604);
      expect(standardDragCoefficient(DragModel.ra4, 1.0), 0.3975);
      expect(standardDragCoefficient(DragModel.ra4, 1.15), 0.5943);
      expect(standardDragCoefficient(DragModel.ra4, 4.0), 0.4969);
      expect(standardDragCoefficient(DragModel.ra4, 6), 0.4969); // clamped
    });

    test('GA points match ChairGun Pro 4.x built-in GA, not the Strelok export', () {
      expect(standardDragCoefficient(DragModel.ga, 0), 0.2442);
      expect(standardDragCoefficient(DragModel.ga, 0.5), 0.1880);
      // The Strelok export has 0.241 here; ChairGun 4.x's built-in GA 0.2601.
      expect(standardDragCoefficient(DragModel.ga, 0.8), 0.2601);
      expect(standardDragCoefficient(DragModel.ga, 1.0), 0.4901);
      expect(standardDragCoefficient(DragModel.ga, 0.45),
          closeTo((0.1928 + 0.1880) / 2, 1e-12));
    });

    test('tables are strictly increasing in Mach', () {
      for (final m in DragModel.values) {
        final t = dragTableFor(m)!;
        for (var i = 2; i < t.length; i += 2) {
          expect(t[i], greaterThan(t[i - 2]), reason: '${m.label} @ $i');
        }
      }
    });
  });

  group('atmosphere', () {
    test('ICAO sea level matches the standard and JBM', () {
      expect(Atmosphere.icao.densityKgM3, closeTo(1.2250, 0.0002));
      expect(Atmosphere.icao.densityLbFt3, closeTo(0.07647, 0.00001));
      expect(Atmosphere.icao.speedOfSoundMs / _fps, closeTo(1116.4, 0.1));
    });

    test('humid, cold and high air match JBM densities', () {
      expect(_g7MetroCase.atmosphere.densityLbFt3, closeTo(0.07925, 0.00002));
      expect(_g7MetroCase.atmosphere.speedOfSoundMs / _fps,
          closeTo(1095.8, 0.1));
      expect(_g7AltitudeCase.atmosphere.densityLbFt3,
          closeTo(0.07335, 0.00002));
    });

    test('standard atmosphere at altitude follows the ICAO lapse', () {
      final a = Atmosphere.standardAtAltitude(1000);
      expect(a.temperatureC, closeTo(8.5, 1e-9));
      expect(a.pressureHpa, closeTo(898.75, 0.1));
    });
  });

  group('reference cases (JBM)', () {
    test('G1, standard atmosphere, 10 mph crosswind, 100-1000 yd', () {
      final table = _yards(_g1Case, 100, 1000);
      expect(table.launchAngleMoa, closeTo(3.343, 0.002));
      _expectMatches(table, _g1Refs);
      final last = table.rows.last;
      // JBM: drop -26.0 MOA, windage 6.7 MOA at 1000 yd.
      expect(last.holdMoa, closeTo(26.0, 0.06));
      expect(last.windageHoldMoa, closeTo(6.7, 0.06));
    });

    test('G7, humid sea-level-corrected pressure at 409 ft', () {
      final table = _yards(_g7AltitudeCase, 100, 800);
      expect(table.launchAngleMoa, closeTo(3.669, 0.005));
      _expectMatches(table, _g7AltitudeRefs);
    });

    test('G7, Army Standard Metro BC, 40 °F 50 % RH', () {
      final table = _yards(_g7MetroCase, 100, 600);
      expect(table.launchAngleMoa, closeTo(3.400, 0.002));
      _expectMatches(table, _g7MetroRefs);
    });
  });

  group('zeroing', () {
    for (final (input, zeroYd, label) in [
      (_g1Case, 100.0, 'G1 100 yd'),
      (_g1Case, 300.0, 'G1 300 yd'),
      (_pellet, 30.0, 'pellet 30 yd'),
      (_pellet, 13.0, 'pellet 13 yd'),
    ]) {
      test('path crosses the line of sight at the zero range ($label)', () {
        final zeroed = TrajectoryInput(
          muzzleVelocityMs: input.muzzleVelocityMs,
          bc: input.bc,
          dragModel: input.dragModel,
          bulletWeightGrains: input.bulletWeightGrains,
          sightHeightM: input.sightHeightM,
          zeroRangeM: zeroYd * _yd,
        );
        final rows = _yards(zeroed, 1, zeroYd + 20).rows;
        final z = zeroYd.round();
        expect(rows[0].pathM, closeTo(-zeroed.sightHeightM, 1e-12));
        expect(rows[z].pathInches.abs(), lessThan(1e-4));
        // A genuine crossing, not a touch: opposite sides of the line one
        // yard either side. (Falling through a far zero, or rising through
        // a near one when the zero is short of the apex.)
        expect(rows[z - 1].pathM * rows[z + 1].pathM, lessThan(0));
      });
    }

    test('zero range beyond the table still zeroes there', () {
      final short = _yards(_g1Case, 1, 50);
      final long = _yards(_g1Case, 1, 100);
      expect(short.rows, hasLength(51));
      expect(short.complete, isTrue);
      expect(short.launchAngleRad, long.launchAngleRad);
      expect(short.rows.last.pathM, long.rows[50].pathM);
      expect(long.rows[100].pathInches.abs(), lessThan(1e-4));
    });

    test('an unreachable zero is reported, not guessed', () {
      const weak = TrajectoryInput(
        muzzleVelocityMs: 30,
        bc: 0.01,
        dragModel: DragModel.g1,
        bulletWeightGrains: 8,
        sightHeightM: 0.05,
        zeroRangeM: 2000,
      );
      expect(() => TrajectorySolver(weak).launchAngleRad,
          throwsA(isA<BallisticsException>()));
    });
  });

  group('table steps', () {
    test('1, 2 and 5 yd tables sampled at 10 yd equal the 10 yd table', () {
      final ten = _yards(_g1Case, 10, 300).rows;
      for (final step in [1, 2, 5]) {
        final fine = _yards(_g1Case, step.toDouble(), 300).rows;
        expect(fine, hasLength(300 ~/ step + 1));
        for (var i = 0; i < ten.length; i++) {
          final f = fine[i * 10 ~/ step];
          final c = ten[i];
          expect(f.rangeM, closeTo(c.rangeM, 1e-9));
          expect(f.pathM, closeTo(c.pathM, 1e-9));
          expect(f.windageM, closeTo(c.windageM, 1e-9));
          expect(f.velocityMs, closeTo(c.velocityMs, 1e-9));
          expect(f.timeS, closeTo(c.timeS, 1e-12));
        }
      }
    });

    test('rows land on exact ranges, not on integration steps', () {
      final rows = _yards(_pellet, 1, 100).rows;
      for (var k = 0; k < rows.length; k++) {
        expect(rows[k].rangeYards, closeTo(k.toDouble(), 1e-9));
      }
    });

    test('metre steps work the same way', () {
      final rows = TrajectorySolver(_pellet).table(stepM: 2, maxRangeM: 100);
      // 0..100 m every 2 m, plus the 30 yd (27.432 m) zero, off the grid.
      expect(rows.rows, hasLength(52));
      expect(rows.rows.last.rangeM, closeTo(100, 1e-9));
    });

    test('an off-grid max range gets its own final row', () {
      final t = _yards(_pellet, 5, 103);
      final ranges = t.rows.map((r) => r.rangeYards).toList();
      expect(ranges.last, closeTo(103, 1e-9));
      expect(ranges[ranges.length - 2], closeTo(100, 1e-9));
      expect(t.complete, isTrue);
    });

    test('a zero at an off-grid max range gives one row, not two', () {
      final zero103 = TrajectoryInput(
        muzzleVelocityMs: _pellet.muzzleVelocityMs,
        bc: _pellet.bc,
        dragModel: _pellet.dragModel,
        bulletWeightGrains: _pellet.bulletWeightGrains,
        sightHeightM: _pellet.sightHeightM,
        zeroRangeM: 103 * _yd,
      );
      final t = _yards(zero103, 5, 103);
      // 0, 5, ... 100, 103: 21 grid rows + one row for max and zero.
      expect(t.rows, hasLength(22));
      expect(t.rows[20].rangeYards, closeTo(100, 1e-9));
      expect(t.rows[21].rangeYards, closeTo(103, 1e-9));
      expect(t.rows[21].pathInches.abs(), lessThan(1e-4));
    });

    test('an off-grid zero gets its own row, at path zero', () {
      final zero17 = TrajectoryInput(
        muzzleVelocityMs: _pellet.muzzleVelocityMs,
        bc: _pellet.bc,
        dragModel: _pellet.dragModel,
        bulletWeightGrains: _pellet.bulletWeightGrains,
        sightHeightM: _pellet.sightHeightM,
        zeroRangeM: 17 * _yd,
      );
      final t = _yards(zero17, 5, 50);
      // 0, 5, 10, 15, 17, 20 ... 50
      expect(t.rows, hasLength(12));
      final zeroRow = t.rows[4];
      expect(zeroRow.rangeYards, closeTo(17, 1e-9));
      expect(zeroRow.pathInches.abs(), lessThan(1e-4));
      // Rows stay in range order.
      for (var i = 1; i < t.rows.length; i++) {
        expect(t.rows[i].rangeM, greaterThan(t.rows[i - 1].rangeM));
      }
      // On-grid max and zero add nothing.
      expect(_yards(_pellet, 5, 100).rows, hasLength(21));
    });

    test('results are converged with respect to the time step', () {
      final coarse = _yards(_g1Case, 100, 1000).rows.last;
      final fine = _yards(_g1Case, 100, 1000, dt: 2.5e-5).rows.last;
      expect(coarse.pathInches, closeTo(fine.pathInches, 0.01));
      expect(coarse.windageInches, closeTo(fine.windageInches, 0.01));
      expect(coarse.velocityFps, closeTo(fine.velocityFps, 0.01));
    });

    test('says why a table ended early: stalled vs flight-time cap', () {
      // Slow but low-drag: still moving downrange (~20 m/s) when the 60 s
      // cap hits, around 1200 m short of a 3000 m table.
      const lob = TrajectoryInput(
        muzzleVelocityMs: 20,
        bc: 2.0,
        dragModel: DragModel.g1,
        bulletWeightGrains: 100,
        sightHeightM: 0,
        zeroRangeM: 5,
      );
      final capped =
          TrajectorySolver(lob).table(stepM: 100, maxRangeM: 3000);
      expect(capped.end, TrajectoryEnd.timeLimit);
      expect(capped.rows.last.timeS,
          lessThanOrEqualTo(TrajectorySolver.maxTimeS));
      // Barely moving: horizontal speed drops under 1 m/s first.
      const crawl = TrajectoryInput(
        muzzleVelocityMs: 3,
        bc: 0.001,
        dragModel: DragModel.g1,
        bulletWeightGrains: 8,
        sightHeightM: 0,
        zeroRangeM: 0.5,
      );
      final stalled = TrajectorySolver(crawl).table(stepM: 1, maxRangeM: 50);
      expect(stalled.end, TrajectoryEnd.stalled);
      expect(stalled.complete, isFalse);
      expect(_yards(_g1Case, 10, 300).end, TrajectoryEnd.complete);
    });

    test('a 1 yd table to 2000 yd computes quickly', () {
      final sw = Stopwatch()..start();
      final rows = _yards(_g1Case, 1, 2000).rows;
      sw.stop();
      expect(rows, hasLength(2001));
      expect(sw.elapsedMilliseconds, lessThan(2000));
    });
  });

  group('physical sanity', () {
    test('velocity and energy fall, time rises, monotonically', () {
      for (final input in [_g1Case, _g7MetroCase, _pellet]) {
        final rows = _yards(input, 1, 300).rows;
        for (var i = 1; i < rows.length; i++) {
          expect(rows[i].velocityMs, lessThan(rows[i - 1].velocityMs));
          expect(rows[i].energyJ, lessThan(rows[i - 1].energyJ));
          expect(rows[i].timeS, greaterThan(rows[i - 1].timeS));
        }
      }
    });

    test('no wind means no drift; drift grows with wind', () {
      final calm = _yards(_pellet, 10, 100).rows;
      expect(calm.every((r) => r.windageM == 0), isTrue);
      final windy = TrajectoryInput(
        muzzleVelocityMs: _pellet.muzzleVelocityMs,
        bc: _pellet.bc,
        dragModel: _pellet.dragModel,
        bulletWeightGrains: _pellet.bulletWeightGrains,
        sightHeightM: _pellet.sightHeightM,
        zeroRangeM: _pellet.zeroRangeM,
        crosswindMs: 10 * _mph,
      );
      final rows = _yards(windy, 10, 100).rows;
      for (var i = 1; i < rows.length; i++) {
        expect(rows[i].windageM, greaterThan(rows[i - 1].windageM));
      }
    });

    test('muzzle row has no hold angle', () {
      final row = _yards(_pellet, 10, 50).rows.first;
      expect(row.rangeM, 0);
      expect(row.holdMoa, isNull);
      expect(row.holdMrad, isNull);
    });

    test('MOA and mrad holds agree', () {
      final row = _yards(_g1Case, 100, 500).rows.last;
      expect(row.holdMrad! / row.holdMoa!, closeTo(0.290888, 1e-5));
      expect(row.pathCm, closeTo(row.pathInches * 2.54, 1e-9));
    });
  });

  group('input validation', () {
    TrajectoryInput withChange({
      double? v,
      double? bc,
      DragModel? model,
      double? zero,
      double? weight,
    }) =>
        TrajectoryInput(
          muzzleVelocityMs: v ?? _pellet.muzzleVelocityMs,
          bc: bc ?? _pellet.bc,
          dragModel: model ?? _pellet.dragModel,
          bulletWeightGrains: weight ?? _pellet.bulletWeightGrains,
          sightHeightM: _pellet.sightHeightM,
          zeroRangeM: zero ?? _pellet.zeroRangeM,
        );

    final bad = <String, TrajectoryInput>{
      'zero velocity': withChange(v: 0),
      'negative velocity': withChange(v: -100),
      'zero BC': withChange(bc: 0),
      'negative BC': withChange(bc: -0.1),
      'NaN BC': withChange(bc: double.nan),
      'zero weight': withChange(weight: 0),
      'zero zero range': withChange(zero: 0),
    };
    bad.forEach((label, input) {
      test('rejects $label', () {
        expect(() => TrajectorySolver(input),
            throwsA(isA<BallisticsException>()));
      });
    });

    test('GA and RA4 BCs now solve', () {
      for (final m in [DragModel.ga, DragModel.ra4]) {
        final rows = TrajectorySolver(withChange(model: m))
            .table(stepM: 10, maxRangeM: 20)
            .rows;
        expect(rows, hasLength(3), reason: m.label);
        expect(rows.last.velocityMs, lessThan(rows.first.velocityMs));
      }
    });

    TrajectoryInput cd({double? cd = 0.56, double? caliber = 0.0045}) =>
        TrajectoryInput(
          muzzleVelocityMs: 150,
          bc: 0, // ignored in constant-Cd mode
          dragModel: DragModel.g1,
          constantCd: cd,
          caliberM: caliber,
          bulletWeightGrains: 7.7,
          sightHeightM: 0.015,
          zeroRangeM: 10,
        );

    test('constant-Cd mode ignores BC and checks Cd and caliber', () {
      expect(() => TrajectorySolver(cd()), returnsNormally);
      for (final bad in [
        cd(cd: 0),
        cd(cd: -1),
        cd(cd: double.nan),
        cd(caliber: null),
        cd(caliber: 0),
      ]) {
        expect(() => TrajectorySolver(bad),
            throwsA(isA<BallisticsException>()));
      }
    });

    test('rejects a non-positive step or max range', () {
      final s = TrajectorySolver(_pellet);
      expect(() => s.table(stepM: 0, maxRangeM: 100),
          throwsA(isA<BallisticsException>()));
      expect(() => s.table(stepM: 1, maxRangeM: 0),
          throwsA(isA<BallisticsException>()));
    });
  });

  group('.22 LR at 50 m and 10 m pellets', () {
    // ELEY's published .22 LR BC: 0.112 RA4, 40 gr.
    TrajectoryInput rimfire(
            {double mv = 335, double tempC = -10, double wind = 0}) =>
        TrajectoryInput(
          muzzleVelocityMs: mv,
          bc: 0.112,
          dragModel: DragModel.ra4,
          bulletWeightGrains: 40,
          sightHeightM: 0.040,
          zeroRangeM: 50,
          crosswindMs: wind,
          atmosphere: Atmosphere(temperatureC: tempC, pressureHpa: 1013.25),
        );

    test('Mach uses the air temperature', () {
      final cold = TrajectorySolver(rimfire()).solveAt([0]).rows.first;
      final warm =
          TrajectorySolver(rimfire(tempC: 20)).solveAt([0]).rows.first;
      // Speed of sound: 325.2 m/s at -10 °C, 343.2 m/s at +20 °C.
      expect(cold.mach, closeTo(335 / 325.2, 0.001));
      expect(warm.mach, closeTo(335 / 343.2, 0.001));
    });

    test('crossing Mach 1 in cold air is smooth', () {
      // 335 m/s at -10 °C starts at Mach 1.03 and is subsonic by ~10 m.
      final rows = TrajectorySolver(rimfire())
          .table(stepM: 0.25, maxRangeM: 50)
          .rows;
      expect(rows.first.mach, greaterThan(1));
      expect(rows.last.mach, lessThan(1));
      // Velocity loss per 0.25 m changes gradually: no jump at Mach 1.
      final loss = [
        for (var i = 1; i < rows.length; i++)
          rows[i - 1].velocityMs - rows[i].velocityMs
      ];
      for (var i = 1; i < loss.length; i++) {
        expect(loss[i], greaterThan(0));
        expect((loss[i] - loss[i - 1]).abs(), lessThan(0.02),
            reason: 'at ${rows[i].rangeM} m');
      }
    });

    test('cold air drifts more: wind drift at 50 m', () {
      double drift(double tempC) => TrajectorySolver(
              rimfire(tempC: tempC, wind: 4, mv: 327))
          .solveAt([50])
          .rows
          .first
          .windageM;
      // Denser air and a higher Mach both add drag in the cold.
      expect(drift(-10), greaterThan(drift(20)));
    });

    test('drift is to the right, linear in wind, held into the wind', () {
      final one = TrajectorySolver(rimfire(wind: 1)).solveAt([50]).rows.first;
      final four = TrajectorySolver(rimfire(wind: 4)).solveAt([50]).rows.first;
      expect(one.windageM, greaterThan(0));
      expect(four.windageM / one.windageM, closeTo(4, 0.01));
      expect(one.windageHoldMrad!, closeTo(one.windageM / 50 * 1000, 1e-3));
    });

    test('constant Cd: drag scales with Cd·d²/m', () {
      TrajectoryInput pellet({double cd = 0.56, double gr = 7.716}) =>
          TrajectoryInput(
            muzzleVelocityMs: 150,
            bc: 0,
            dragModel: DragModel.g1,
            constantCd: cd,
            caliberM: 0.0045,
            bulletWeightGrains: gr,
            sightHeightM: 0.015,
            zeroRangeM: 10,
          );
      double v10(TrajectoryInput i) =>
          TrajectorySolver(i).solveAt([10]).rows.first.velocityMs;
      // Doubling Cd and doubling mass cancel.
      expect(v10(pellet(cd: 1.12, gr: 2 * 7.716)), closeTo(v10(pellet()), 1e-9));
      expect(v10(pellet(cd: 0.63)), lessThan(v10(pellet())));
    });

    test('at 10 m the drag model hardly matters: GA vs constant Cd', () {
      // A 0.50 g wadcutter at 150 m/s, 15 mm sight, 10 m zero. GA BC 0.012
      // gives nearly the same 10 m velocity as Cd 0.56; the path at 5 m
      // then agrees to 0.01 mm, so the curve's shape is irrelevant here.
      const grains = 0.5 / 0.06479891;
      final cd = TrajectorySolver(const TrajectoryInput(
        muzzleVelocityMs: 150,
        bc: 0,
        dragModel: DragModel.g1,
        constantCd: 0.56,
        caliberM: 0.0045,
        bulletWeightGrains: grains,
        sightHeightM: 0.015,
        zeroRangeM: 10,
      )).table(stepM: 1, maxRangeM: 10);
      final ga = TrajectorySolver(const TrajectoryInput(
        muzzleVelocityMs: 150,
        bc: 0.012,
        dragModel: DragModel.ga,
        bulletWeightGrains: grains,
        sightHeightM: 0.015,
        zeroRangeM: 10,
      )).table(stepM: 1, maxRangeM: 10);
      expect(cd.rows.last.velocityMs, closeTo(ga.rows.last.velocityMs, 0.1));
      for (var i = 0; i <= 10; i++) {
        expect(cd.rows[i].pathM, closeTo(ga.rows[i].pathM, 0.00002));
      }
    });
  });
}
