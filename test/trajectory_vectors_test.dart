import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:chrono_lite/ballistics/atmosphere.dart';
import 'package:chrono_lite/ballistics/drag_tables.dart';
import 'package:chrono_lite/ballistics/trajectory_solver.dart';
import 'package:chrono_lite/models/drag_model.dart';

/// Runs the language-neutral vectors in `test/vectors/` (see the
/// "conventions" block of each file), so a port of the solver can be
/// checked against exactly the same cases and tables.
void main() {
  final drag = jsonDecode(File('test/vectors/drag_tables.json')
      .readAsStringSync()) as Map<String, dynamic>;
  final traj = jsonDecode(File('test/vectors/trajectories.json')
      .readAsStringSync()) as Map<String, dynamic>;

  DragModel modelOf(String label) =>
      DragModel.values.firstWhere((m) => m.label == label);

  group('drag_tables.json', () {
    final models = drag['models'] as Map<String, dynamic>;
    test('lists every DragModel', () {
      expect(models.keys.toSet(),
          DragModel.values.map((m) => m.label).toSet());
    });
    for (final entry in models.entries) {
      test('${entry.key} equals the Dart table point for point', () {
        final points = (entry.value['points'] as List)
            .expand((p) => (p as List).map((x) => (x as num).toDouble()))
            .toList();
        expect(dragTableFor(modelOf(entry.key)), points);
        expect(entry.value['source'], isA<String>());
        expect(entry.value['licence'], isA<String>());
      });
    }
  });

  group('trajectories.json', () {
    // Unit factors to SI for the row-field suffixes.
    const toSi = <String, double>{
      'yd': BallisticUnits.metresPerYard,
      'm': 1,
      'in': BallisticUnits.metresPerInch,
      'mm': 0.001,
      'fps': BallisticUnits.metresPerFoot,
      'ms': 1,
      'ftlbf': BallisticUnits.joulesPerFtLb,
      'j': 1,
      's': 1,
    };

    for (final c in (traj['cases'] as List).cast<Map<String, dynamic>>()) {
      test(c['id'] as String, () {
        expect(c['source'], isA<String>(), reason: 'every case is sourced');
        final input = _input(c, modelOf);
        final solver = TrajectorySolver(input);
        final expectBlock = c['expect'] as Map<String, dynamic>;
        final angle = expectBlock['launchAngleMoa'] as Map<String, dynamic>?;
        if (angle != null) {
          expect(solver.launchAngleRad / BallisticUnits.radiansPerMoa,
              closeTo((angle['value'] as num).toDouble(),
                  (angle['tol'] as num).toDouble()),
              reason: 'launch angle');
        }
        final tolerance = (expectBlock['tolerance'] as Map<String, dynamic>)
            .map((k, v) => MapEntry(k, (v as num).toDouble()));
        final rows = (expectBlock['rows'] as List).cast<Map<String, dynamic>>();
        final ranges = <double>[];
        for (final r in rows) {
          final key = r.keys.firstWhere((k) => k.startsWith('range_'));
          ranges.add((r[key] as num).toDouble() * toSi[key.substring(6)]!);
        }
        final got = solver.solveAt(ranges).rows;
        expect(got, hasLength(rows.length));
        for (var i = 0; i < rows.length; i++) {
          final r = rows[i];
          final row = got[i];
          final tol = {
            ...tolerance,
            ...((r['tol'] as Map<String, dynamic>?) ?? const {})
                .map((k, v) => MapEntry(k, (v as num).toDouble())),
          };
          for (final field in r.keys) {
            if (field.startsWith('range_') || field == 'tol') continue;
            final sep = field.indexOf('_');
            final quantity = field.substring(0, sep);
            final unit = field.substring(sep + 1);
            final si = switch (quantity) {
              'path' => row.pathM,
              'windage' => row.windageM,
              'velocity' => row.velocityMs,
              'energy' => row.energyJ,
              'time' => row.timeS,
              _ => throw StateError('unknown field $field'),
            };
            final value = quantity == 'time' ? si : si / toSi[unit]!;
            expect(value, closeTo((r[field] as num).toDouble(), tol[field]!),
                reason: '$field @ ${r.values.first}');
          }
        }
      });
    }
  });
}

TrajectoryInput _input(
    Map<String, dynamic> c, DragModel Function(String) modelOf) {
  final d = c['drag'] as Map<String, dynamic>;
  final i = c['input'] as Map<String, dynamic>;
  final a = i['atmosphere'] as Map<String, dynamic>;
  double n(Map<String, dynamic> m, String k) => (m[k] as num).toDouble();
  final atmosphere = a['pressureIs'] == 'seaLevel'
      ? Atmosphere.fromSeaLevelPressure(
          temperatureC: n(a, 'temperatureC'),
          seaLevelPressureHpa: n(a, 'pressureHpa'),
          altitudeM: n(a, 'altitudeM'),
          relativeHumidity: n(a, 'relativeHumidity'),
        )
      : Atmosphere(
          temperatureC: n(a, 'temperatureC'),
          pressureHpa: n(a, 'pressureHpa'),
          relativeHumidity: n(a, 'relativeHumidity'),
        );
  final constantCd = d['constantCd'] as num?;
  var bc = (d['bc'] as num?)?.toDouble() ?? 1;
  if (d['bcReference'] == 'ArmyStandardMetro') {
    bc = Atmosphere.bcFromArmyStandardMetro(bc);
  }
  return TrajectoryInput(
    muzzleVelocityMs: n(i, 'muzzleVelocityMs'),
    bc: bc,
    dragModel: constantCd == null ? modelOf(d['model'] as String) : DragModel.g1,
    constantCd: constantCd?.toDouble(),
    caliberM: (d['caliberM'] as num?)?.toDouble(),
    bulletWeightGrains: n(i, 'bulletWeightGrains'),
    sightHeightM: n(i, 'sightHeightM'),
    zeroRangeM: n(i, 'zeroRangeM'),
    crosswindMs: n(i, 'crosswindMs'),
    atmosphere: atmosphere,
  );
}
