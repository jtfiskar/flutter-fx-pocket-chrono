import 'package:flutter_test/flutter_test.dart';
import 'package:chrono_lite/models/session.dart';
import 'package:chrono_lite/models/shot.dart';

Session _withVelocities(List<num> values, {double grains = 18.0}) {
  return Session(
    id: 't',
    createdAt: DateTime(2024),
    bulletWeightGrains: grains,
    shots: [
      for (int i = 0; i < values.length; i++)
        Shot(
          number: i + 1,
          velocityFps: values[i].toDouble(),
          timestamp: DateTime(2024, 1, 1, 12, 0, i),
        ),
    ],
  );
}

Shot _shot(double fps) =>
    Shot(number: 1, velocityFps: fps, timestamp: DateTime(2024));

void main() {
  group('Session.medianFps', () {
    test('returns 0 for an empty session', () {
      expect(_withVelocities([]).medianFps, 0);
    });

    test('returns the single value when length is 1', () {
      expect(_withVelocities([900]).medianFps, 900.0);
    });

    test('returns the middle value on odd length', () {
      // sorted: [880, 890, 900, 910, 920], median = 900
      expect(_withVelocities([900, 880, 920, 890, 910]).medianFps, 900.0);
    });

    test('averages the two middle values on even length', () {
      // sorted: [880, 890, 900, 910], median = (890 + 900) / 2 = 895
      expect(_withVelocities([900, 880, 910, 890]).medianFps, 895.0);
    });

    test('handles duplicates correctly', () {
      // sorted: [900, 900, 900], median = 900
      expect(_withVelocities([900, 900, 900]).medianFps, 900.0);
    });
  });

  group('Session.averageFps', () {
    test('returns 0 for an empty session', () {
      expect(_withVelocities([]).averageFps, 0);
    });

    test('returns the single value when length is 1', () {
      expect(_withVelocities([900]).averageFps, 900.0);
    });

    test('is the arithmetic mean', () {
      // (880 + 890 + 900 + 910 + 920) / 5 = 4500 / 5 = 900
      expect(_withVelocities([900, 880, 920, 890, 910]).averageFps, 900.0);
    });

    test('keeps fractional velocities', () {
      // (900.5 + 901.25) / 2 = 900.875; an int field would have dropped
      // both fractions before averaging.
      expect(_withVelocities([900.5, 901.25]).averageFps, 900.875);
    });

    test('averageMs converts the mean to m/s', () {
      // 900 fps * 0.3048 = 274.32 m/s
      expect(_withVelocities([890, 910]).averageMs, closeTo(274.32, 1e-9));
    });
  });

  group('Session min / max / extremeSpreadFps', () {
    test('are 0 for an empty session', () {
      final s = _withVelocities([]);
      expect(s.minFps, 0);
      expect(s.maxFps, 0);
      expect(s.extremeSpreadFps, 0);
    });

    test('spread is 0 for a single shot (min and max are that shot)', () {
      final s = _withVelocities([900]);
      expect(s.minFps, 900);
      expect(s.maxFps, 900);
      expect(s.extremeSpreadFps, 0);
    });

    test('spread is max - min regardless of order', () {
      // max 920 - min 880 = 40
      final s = _withVelocities([900, 880, 920, 890, 910]);
      expect(s.minFps, 880);
      expect(s.maxFps, 920);
      expect(s.extremeSpreadFps, 40);
    });

    test('spread keeps fractional velocities', () {
      // 3200.5 - 3190.25 = 10.25
      expect(_withVelocities([3190.25, 3200.5]).extremeSpreadFps, 10.25);
    });
  });

  group('Session.standardDeviationFps (population, n divisor)', () {
    test('is 0 for an empty session', () {
      expect(_withVelocities([]).standardDeviationFps, 0);
    });

    test('is 0 for a single shot', () {
      expect(_withVelocities([900]).standardDeviationFps, 0);
    });

    test('is 0 when every shot is identical', () {
      expect(_withVelocities([900, 900, 900]).standardDeviationFps, 0);
    });

    test('two shots: divides by n, not n - 1', () {
      // mean 900, deviations ±10, sum of squares 200.
      // population: sqrt(200 / 2) = 10.0
      // sample:     sqrt(200 / 1) = 14.142 (must NOT be returned)
      expect(_withVelocities([890, 910]).standardDeviationFps, 10.0);
    });

    test('hand-worked eight-shot string', () {
      // 900 + [2, 4, 4, 4, 5, 5, 7, 9]: mean 905,
      // deviations [-3, -1, -1, -1, 0, 0, 2, 4],
      // sum of squares 9 + 1 + 1 + 1 + 0 + 0 + 4 + 16 = 32.
      // population: sqrt(32 / 8) = sqrt(4) = 2.0
      // sample:     sqrt(32 / 7) = 2.138 (the FX app does not use this)
      final s = _withVelocities([902, 904, 904, 904, 905, 905, 907, 909]);
      expect(s.standardDeviationFps, 2.0);
    });

    test('keeps fractional velocities', () {
      // mean 901, deviations ±0.5: sqrt((0.25 + 0.25) / 2) = 0.5
      expect(_withVelocities([900.5, 901.5]).standardDeviationFps, 0.5);
    });

    test('is order independent', () {
      final a = _withVelocities([902, 904, 904, 904, 905, 905, 907, 909]);
      final b = _withVelocities([909, 905, 902, 904, 907, 904, 905, 904]);
      expect(b.standardDeviationFps, closeTo(a.standardDeviationFps, 1e-12));
    });
  });

  group('Energy', () {
    test('Shot.energyFtLbs: grains * fps^2 / 450240', () {
      // 18 * 900^2 = 18 * 810,000 = 14,580,000; / 450,240 = 32.3827
      expect(_shot(900).energyFtLbs(18), closeTo(32.3827, 1e-4));
      // Exact: 4.5024 * 1000^2 = 4,502,400; / 450,240 = 10
      expect(_shot(1000).energyFtLbs(4.5024), closeTo(10.0, 1e-12));
    });

    test('Shot.energyJoules: grams * (m/s)^2 / 2000', () {
      // 18 gr * 0.0648 = 1.1664 g; 900 fps * 0.3048 = 274.32 m/s;
      // 274.32^2 = 75,251.4624; * 1.1664 = 87,773.306; / 2000 = 43.8867
      expect(_shot(900).energyJoules(18), closeTo(43.8867, 1e-4));
    });

    test('ft-lb and J agree to the unit-conversion factor', () {
      // 1 ft-lb = 1.35582 J. The ft-lb divisor 450240 uses g = 32.16 ft/s²;
      // standard g gives 2 * 7000 * 32.17405 = 450437, so the ratio sits
      // ~0.044% off. The 0.0648 g/gr rounding adds only ~0.0017%. Allow
      // 0.1%.
      final shot = _shot(900);
      final ratio = shot.energyJoules(18) / shot.energyFtLbs(18);
      expect(ratio, closeTo(1.35582, 1.35582 * 1e-3));
    });

    test('fractional velocity feeds energy unrounded', () {
      // 25.39 * 3200.5^2 / 450240 = 577.6360 (3200 would give 577.4556)
      expect(_shot(3200.5).energyFtLbs(25.39), closeTo(577.6360, 1e-4));
    });

    test('Session averages use energy at the mean velocity', () {
      // shots 890 / 910: mean 900 fps, so the hand-worked values above.
      final s = _withVelocities([890, 910]);
      expect(s.averageEnergyFtLbs, closeTo(32.3827, 1e-4));
      expect(s.averageEnergyJoules, closeTo(43.8867, 1e-4));
    });

    test('Session energy is 0 for an empty session', () {
      final s = _withVelocities([]);
      expect(s.averageEnergyFtLbs, 0);
      expect(s.averageEnergyJoules, 0);
    });
  });
}
