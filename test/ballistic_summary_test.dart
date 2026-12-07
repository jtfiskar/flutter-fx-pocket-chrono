import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:chrono_lite/models/ballistic_summary.dart';
import 'package:chrono_lite/models/drag_model.dart';
import 'package:chrono_lite/models/session.dart';
import 'package:chrono_lite/models/shot.dart';
import 'package:chrono_lite/services/true_ballistic_client.dart';

void main() {
  var n = 0;
  Shot shot({
    double fps = 1040,
    double? bc,
    int? tb,
    int? pp,
    double? v50,
    double? v100,
  }) =>
      Shot(
        number: ++n,
        velocityFps: fps,
        timestamp: DateTime(2026, 11, 29, 2, 39, n),
        bc: bc,
        dragModelId: tb,
        pocketProBcType: pp,
        velocity50mFps: v50,
        velocity100mFps: v100,
      );

  Session session(List<Shot> shots) => Session(
        id: 's',
        createdAt: DateTime(2026, 11, 29),
        bulletWeightGrains: 18.13,
        shots: shots,
      );

  group('DragModel (canonical)', () {
    test('has only the four real models', () {
      expect(DragModel.values.map((m) => m.label), ['G1', 'G7', 'RA4', 'GA']);
    });

    test('maps every TrueBallisticDragModel; legacy tables fold in', () {
      const expected = {
        TrueBallisticDragModel.basic: null,
        TrueBallisticDragModel.g1Legacy: DragModel.g1,
        TrueBallisticDragModel.g7Legacy: DragModel.g7,
        TrueBallisticDragModel.g1: DragModel.g1,
        TrueBallisticDragModel.g7: DragModel.g7,
        TrueBallisticDragModel.ra4: DragModel.ra4,
        TrueBallisticDragModel.ga: DragModel.ga,
      };
      expect(expected.keys.toSet(), TrueBallisticDragModel.values.toSet());
      expected.forEach((tb, canonical) {
        expect(tb.canonical, canonical, reason: '$tb');
        expect(DragModel.fromTrueBallisticId(tb.id), canonical,
            reason: '$tb');
      });
      expect(DragModel.fromTrueBallisticId(9), isNull);
    });
  });

  group('Shot.dragModel', () {
    test('decodes the True Ballistic id or the Pocket Pro bc_type', () {
      expect(shot(bc: 0.12, tb: 6).dragModel, DragModel.ga);
      expect(shot(bc: 0.12, pp: 4).dragModel, DragModel.ga);
      expect(shot(bc: 0.12, tb: 3).dragModel, DragModel.g1);
      expect(shot(bc: 0.12, tb: 1).dragModel, DragModel.g1);
      expect(shot(bc: 0.12, pp: 3).dragModel, DragModel.ra4);
    });

    test('is null without a BC, for Basic/NONE, or for an unknown id', () {
      expect(shot(tb: 6).dragModel, isNull);
      expect(shot(bc: 0.12, tb: 0).dragModel, isNull);
      expect(shot(bc: 0.12, pp: 0).dragModel, isNull);
      expect(shot(bc: 0.12, tb: 9).dragModel, isNull);
      expect(shot(bc: 0.12).dragModel, isNull);
    });
  });

  group('Shot.plausibleBc', () {
    test('keeps real BCs', () {
      expect(Shot.plausibleBc(0.123981), 0.123981);
      expect(Shot.plausibleBc(2.0), 2.0);
    });

    test('drops, never clamps, anything else', () {
      for (final bad in <Object?>[
        null,
        0,
        0.0,
        -0.1,
        0.0000004, // rounds to 0 at 1e-6
        2.0001,
        double.nan,
        double.infinity,
        'x',
      ]) {
        expect(Shot.plausibleBc(bad), isNull, reason: '$bad');
      }
    });
  });

  group('BallisticSummary', () {
    test('is null for a session with no BC or downrange data', () {
      expect(session([shot(), shot()]).ballisticSummary, isNull);
      expect(session([]).ballisticSummary, isNull);
    });

    test('averages BC under a single drag model', () {
      final s = session([
        shot(bc: 0.144240, tb: 6),
        shot(bc: 0.136568, tb: 6),
        shot(), // a 0x0C shot: no fit
        shot(bc: 0.123981, tb: 6),
      ]).ballisticSummary!;
      expect(s.bcShotCount, 3);
      expect(s.mixedDragModels, isFalse);
      expect(s.dragModel, DragModel.ga);
      expect(s.meanBc, closeTo((0.144240 + 0.136568 + 0.123981) / 3, 1e-12));
      expect(s.downrange, isEmpty);
    });

    test('says mixed instead of averaging BCs in different units', () {
      final s = session([
        shot(bc: 0.315, tb: 3),
        shot(bc: 0.160, tb: 4),
      ]).ballisticSummary!;
      expect(s.bcShotCount, 2);
      expect(s.mixedDragModels, isTrue);
      expect(s.meanBc, isNull);
      expect(s.dragModel, isNull);
    });

    test('legacy G1 and G1 are the same model, not mixed', () {
      final s = session([
        shot(bc: 0.30, tb: 1), // G1 (legacy)
        shot(bc: 0.32, tb: 3), // G1
      ]).ballisticSummary!;
      expect(s.mixedDragModels, isFalse);
      expect(s.dragModel, DragModel.g1);
      expect(s.meanBc, closeTo(0.31, 1e-12));
    });

    test('Pocket Pro BCs are left out until confirmed as measurements', () {
      final pp = session([shot(bc: 0.213, pp: 1)]);
      expect(pp.ballisticSummary, isNull);

      final both = session([
        shot(bc: 0.30, tb: 3),
        shot(bc: 0.50, pp: 2), // would make it "mixed" if counted
      ]).ballisticSummary!;
      expect(both.bcShotCount, 1);
      expect(both.mixedDragModels, isFalse);
      expect(both.meanBc, 0.30);
    });

    test('a BC with Basic or an unknown id is not counted', () {
      final s = session([
        shot(bc: 0.2, tb: 0),
        shot(bc: 0.2, tb: 9),
        shot(bc: 0.13, tb: 6),
      ]).ballisticSummary!;
      expect(s.bcShotCount, 1);
      expect(s.dragModel, DragModel.ga);
    });

    test('downrange stats per distance: mean, population SD, ES', () {
      final s = session([
        shot(bc: 0.13, tb: 6, v50: 1000, v100: 960),
        shot(bc: 0.13, tb: 6, v50: 1010),
        shot(bc: 0.13, tb: 6, v50: 1020),
      ]).ballisticSummary!;
      expect(s.downrange.keys, [50, 100]);

      final at50 = s.downrange[50]!;
      expect(at50.count, 3);
      expect(at50.meanFps, closeTo(1010, 1e-9));
      // Population SD, matching Session.standardDeviationFps.
      expect(at50.sdFps, closeTo(sqrt(200 / 3), 1e-9));
      expect(at50.esFps, closeTo(20, 1e-9));

      // One value: a mean but no spread.
      final at100 = s.downrange[100]!;
      expect(at100.count, 1);
      expect(at100.meanFps, 960);
      expect(at100.sdFps, 0);
      expect(at100.esFps, 0);
    });

    test('a distance with no data is left out', () {
      final s = session([shot(bc: 0.13, tb: 6, v100: 960)]).ballisticSummary!;
      expect(s.downrange.keys, [100]);
    });

    test('downrange without any BC still gives a summary', () {
      final s = session([shot(v50: 1000)]).ballisticSummary!;
      expect(s.bcShotCount, 0);
      expect(s.meanBc, isNull);
      expect(s.mixedDragModels, isFalse);
      expect(s.downrange[50]!.meanFps, 1000);
    });

    test('downrange SD agrees with the session SD on the same numbers', () {
      final values = [1048.8, 1043.2, 1043.8, 1050.2, 1050.0];
      final s = session([for (final v in values) shot(fps: v, v50: v)]);
      expect(
        s.ballisticSummary!.downrange[50]!.sdFps,
        closeTo(s.standardDeviationFps, 1e-9),
      );
      expect(
        s.ballisticSummary!.downrange[50]!.esFps,
        closeTo(s.extremeSpreadFps, 1e-9),
      );
    });
  });

  group('Session.ballisticHint', () {
    test('is null without a usable BC', () {
      expect(session([shot(), shot(v50: 1000)]).ballisticHint, isNull);
      // Basic (no model), unknown ids and Pocket Pro BCs do not count.
      expect(session([shot(bc: 0.2, tb: 0)]).ballisticHint, isNull);
      expect(session([shot(bc: 0.2, tb: 9)]).ballisticHint, isNull);
      expect(session([shot(bc: 0.031, pp: 4)]).ballisticHint, isNull);
    });

    test('most common drag model and the mean BC of that model only', () {
      final hint = session([
        shot(bc: 0.30, tb: 3),
        shot(bc: 0.12, tb: 6),
        shot(bc: 0.14, tb: 6),
        shot(bc: 0.13, tb: 6),
        shot(bc: 0.2, tb: 9), // unknown: ignored
        shot(bc: 0.5, pp: 3), // Pocket Pro: ignored
      ]).ballisticHint!;
      expect(hint.dragModel, DragModel.ga);
      expect(hint.bc, closeTo(0.13, 1e-12));
      expect(hint.shotCount, 3);
    });

    test('legacy and current G1 shots pool into one model', () {
      final hint = session([
        shot(bc: 0.30, tb: 1),
        shot(bc: 0.32, tb: 3),
        shot(bc: 0.16, tb: 4),
      ]).ballisticHint!;
      expect(hint.dragModel, DragModel.g1);
      expect(hint.shotCount, 2);
      expect(hint.bc, closeTo(0.31, 1e-12));
    });

    test('a tie goes to the model of the latest shot', () {
      final hint = session([
        shot(bc: 0.30, tb: 3),
        shot(bc: 0.15, tb: 4),
        shot(bc: 0.32, tb: 3),
        shot(bc: 0.16, tb: 4),
      ]).ballisticHint!;
      expect(hint.dragModel, DragModel.g7);
      expect(hint.bc, closeTo(0.155, 1e-12));
    });

    test('matches BallisticHint.of', () {
      final shots = [shot(bc: 0.12, tb: 6), shot(bc: 0.14, tb: 6)];
      final a = session(shots).ballisticHint!;
      final b = BallisticHint.of(shots)!;
      expect((a.bc, a.dragModel, a.shotCount), (b.bc, b.dragModel, b.shotCount));
    });
  });
}
