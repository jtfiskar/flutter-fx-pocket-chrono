import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:chrono_lite/models/group_analysis.dart';

/// Group geometry, scale and angles against hand-worked cases.
void main() {
  const inch = 0.0254;
  const yard = 0.9144;
  TargetPoint p(double x, double y) => TargetPoint(x, y);

  group('GroupGeometry', () {
    test('no impacts: nothing to measure', () {
      expect(GroupGeometry.centroid([]), isNull);
      expect(GroupGeometry.extremeSpread([]), isNull);
      expect(GroupGeometry.meanRadius([]), isNull);
      expect(GroupGeometry.width([]), isNull);
      expect(GroupGeometry.height([]), isNull);
    });

    test('one impact: mean radius 0, spread undefined', () {
      final one = [p(12, 34)];
      expect(GroupGeometry.centroid(one), p(12, 34));
      expect(GroupGeometry.meanRadius(one), 0);
      expect(GroupGeometry.extremeSpread(one), isNull);
      expect(GroupGeometry.width(one), isNull);
      expect(GroupGeometry.height(one), isNull);
    });

    test('two impacts on a 3-4-5 triangle', () {
      final two = [p(0, 0), p(3, 4)];
      expect(GroupGeometry.extremeSpread(two), 5);
      expect(GroupGeometry.centroid(two), p(1.5, 2));
      // Each is half the spread from the centre.
      expect(GroupGeometry.meanRadius(two), 2.5);
      expect(GroupGeometry.width(two), 3);
      expect(GroupGeometry.height(two), 4);
    });

    test('three impacts: spread is the widest pair, centre to centre', () {
      final three = [p(0, 0), p(4, 0), p(0, 3)];
      expect(GroupGeometry.extremeSpread(three), 5); // (4,0)-(0,3)
      expect(GroupGeometry.centroid(three)!.x, closeTo(4 / 3, 1e-12));
      expect(GroupGeometry.centroid(three)!.y, closeTo(1, 1e-12));
      // Distances from (4/3, 1): 5/3, √73/3, √52/3.
      expect(GroupGeometry.meanRadius(three),
          closeTo((5 + sqrt(73) + sqrt(52)) / 9, 1e-12));
      expect(GroupGeometry.width(three), 4);
      expect(GroupGeometry.height(three), 3);
    });

    test('identical impacts: zero spread, zero radius', () {
      final same = [p(5, 5), p(5, 5), p(5, 5)];
      expect(GroupGeometry.extremeSpread(same), 0);
      expect(GroupGeometry.meanRadius(same), 0);
    });
  });

  group('TargetAngle', () {
    test('true MOA: 1.047 in at 100 yd is 1 MOA', () {
      expect(TargetAngle.moa(1.047 * inch, 100 * yard), closeTo(1.0, 1e-3));
      // Exactly: 3600 in × tan(1/60°) = 1.04720 in.
      expect(TargetAngle.moa(1.0472 * inch, 100 * yard), closeTo(1.0, 1e-4));
      // Shooter's MOA (1.000 in) is not what this measures.
      expect(TargetAngle.moa(1.0 * inch, 100 * yard), closeTo(0.955, 1e-3));
    });

    test('mrad: 10 cm at 100 m is 1 mil; 3.6 in at 100 yd is 1 mil', () {
      expect(TargetAngle.mrad(0.1, 100), closeTo(1.0, 1e-6));
      expect(TargetAngle.mrad(3.6 * inch, 100 * yard), closeTo(1.0, 1e-6));
    });

    test('reproduces the FX app summary: 1.8 in at 50 yd = 3.4 MOA', () {
      // 1.8 in / 1800 in = 1 mrad = 3.4377 MOA.
      final moa = TargetAngle.moa(1.8 * inch, 50 * yard);
      expect(moa.toStringAsFixed(1), '3.4');
      expect(TargetAngle.mrad(1.8 * inch, 50 * yard), closeTo(1.0, 1e-6));
    });

    test('signed like the length', () {
      expect(TargetAngle.moa(-1.0472 * inch, 100 * yard), closeTo(-1.0, 1e-4));
    });
  });

  group('GroupAnalysis', () {
    // 100 px per inch: A and B 1000 px apart, 10 in reference.
    GroupAnalysis base({
      int turns = 0,
      TargetPoint? aim,
      List<TargetPoint> impacts = const [],
      double? rangeM = 50 * yard,
      bool scaled = true,
    }) =>
        GroupAnalysis(
          imagePath: 'target_images/t.jpg',
          imageWidth: 2000,
          imageHeight: 1500,
          quarterTurns: turns,
          aimPoint: aim,
          scaleA: scaled ? p(100, 100) : null,
          scaleB: scaled ? p(1100, 100) : null,
          referenceLengthM: scaled ? 10 * inch : null,
          rangeM: rangeM,
          impacts: impacts,
        );

    test('scale from two points and a known distance', () {
      expect(base().pixelsPerMetre, closeTo(100 / inch, 1e-9));
      // Diagonal: 600-800-1000 px over 5 in = 200 px/in.
      final diag = base().copyWith(
        scaleA: p(0, 0),
        scaleB: p(600, 800),
        referenceLengthM: 5 * inch,
      );
      expect(diag.pixelsPerMetre, closeTo(200 / inch, 1e-9));
    });

    test('no scale until both points and a length, and never for one point',
        () {
      expect(base(scaled: false).pixelsPerMetre, isNull);
      expect(
          base(scaled: false).copyWith(scaleA: p(1, 1)).pixelsPerMetre, isNull);
      final coincident = base().copyWith(scaleB: p(100, 100));
      expect(coincident.pixelsPerMetre, isNull);
      // Under 10 px apart is refused; 10 px is the minimum accepted.
      expect(base().copyWith(scaleB: p(106, 108)).pixelsPerMetre, isNotNull);
      expect(base().copyWith(scaleB: p(109.9, 100)).pixelsPerMetre, isNull);
      expect(base().copyWith(scaleB: p(110, 100)).pixelsPerMetre,
          closeTo(10 / (10 * inch), 1e-9));
    });

    test('results in metres: the FX app 2-shot case (0.825 in → MR 0.4)', () {
      final r = base(impacts: [p(1000, 700), p(1082.5, 700)]).result;
      expect(r.shots, 2);
      expect(r.extremeSpreadM! / inch, closeTo(0.825, 1e-9));
      expect(r.meanRadiusM! / inch, closeTo(0.4125, 1e-9));
      expect((r.meanRadiusM! / inch).toStringAsFixed(1), '0.4');
      expect(r.widthM! / inch, closeTo(0.825, 1e-9));
      expect(r.heightM, 0);
    });

    test('offset of the centre from the aim point, with corrections', () {
      // Centre (650, 500); aim (600, 600): 0.5 in right, 1.0 in high.
      final r = base(
        aim: p(600, 600),
        impacts: [p(600, 450), p(700, 550)],
      ).result;
      expect(r.windageM! / inch, closeTo(0.5, 1e-9));
      expect(r.elevationM! / inch, closeTo(1.0, 1e-9));
      expect(r.elevationCorrection, ScopeCorrection.down);
      expect(r.windageCorrection, ScopeCorrection.left);
      // 1.0 in at 50 yd = 1.0/1800 rad.
      expect(r.mrad(r.elevationM), closeTo(1000 / 1800, 1e-6));
      expect(r.moa(r.elevationM), closeTo(1.9099, 1e-4));

      final low = base(aim: p(600, 600), impacts: [p(500, 700)]).result;
      expect(low.elevationCorrection, ScopeCorrection.up);
      expect(low.windageCorrection, ScopeCorrection.right);
      expect(low.meanRadiusM, 0);
      expect(low.extremeSpreadM, isNull);
    });

    test('aim point on the centre: no correction', () {
      final r =
          base(aim: p(650, 500), impacts: [p(600, 450), p(700, 550)]).result;
      expect(r.elevationM, 0);
      expect(r.windageM, 0);
      expect(r.elevationCorrection, isNull);
      expect(r.windageCorrection, isNull);
    });

    test('without aim, scale or range the dependent values are null', () {
      final noAim = base(impacts: [p(1, 1), p(2, 2)]).result;
      expect(noAim.elevationM, isNull);
      expect(noAim.elevationCorrection, isNull);

      final noScale =
          base(scaled: false, aim: p(0, 0), impacts: [p(1, 1), p(2, 2)]).result;
      expect(noScale.shots, 2);
      expect(noScale.extremeSpreadM, isNull);
      expect(noScale.meanRadiusM, isNull);
      expect(noScale.elevationM, isNull);

      final noRange = base(rangeM: null, impacts: [p(1, 1), p(2, 2)]).result;
      expect(noRange.extremeSpreadM, isNotNull);
      expect(noRange.moa(noRange.extremeSpreadM), isNull);
      expect(noRange.mrad(noRange.extremeSpreadM), isNull);
    });

    test('empty analysis', () {
      final r = base(aim: p(5, 5)).result;
      expect(r.shots, 0);
      expect(r.extremeSpreadM, isNull);
      expect(r.meanRadiusM, isNull);
      expect(r.elevationM, isNull);
    });

    test('toView / fromView are inverse for every rotation', () {
      for (var q = 0; q < 4; q++) {
        final a = base(turns: q);
        for (final pt in [p(0, 0), p(2000, 1500), p(123.5, 987.25)]) {
          final back = a.fromView(a.toView(pt));
          expect(back.x, closeTo(pt.x, 1e-9), reason: 'q=$q');
          expect(back.y, closeTo(pt.y, 1e-9), reason: 'q=$q');
        }
        expect(a.viewWidth, q.isOdd ? 1500 : 2000);
        expect(a.viewHeight, q.isOdd ? 2000 : 1500);
      }
    });

    test('rotation turns the elevation / windage axes, not the size', () {
      // Impact 100 px towards the top of the photo as decoded.
      final up = [p(1000, 600)];
      final aim = p(1000, 700);
      expect(base(aim: aim, impacts: up).result.elevationM! / inch,
          closeTo(1, 1e-9));
      // Turned clockwise, the photo's top is on the right.
      final cw = base(turns: 1, aim: aim, impacts: up).result;
      expect(cw.windageM! / inch, closeTo(1, 1e-9));
      expect(cw.elevationM!, closeTo(0, 1e-12));
      // Half a turn: it is now below.
      expect(base(turns: 2, aim: aim, impacts: up).result.elevationM! / inch,
          closeTo(-1, 1e-9));
      // A quarter turn back: on the left.
      expect(base(turns: 3, aim: aim, impacts: up).result.windageM! / inch,
          closeTo(-1, 1e-9));

      final pts = [p(0, 0), p(300, 400), p(100, 50)];
      final r0 = base(impacts: pts).result;
      final r1 = base(turns: 1, impacts: pts).result;
      expect(r1.extremeSpreadM, closeTo(r0.extremeSpreadM!, 1e-12));
      expect(r1.meanRadiusM, closeTo(r0.meanRadiusM!, 1e-12));
      expect(r1.widthM, closeTo(r0.heightM!, 1e-12));
      expect(r1.heightM, closeTo(r0.widthM!, 1e-12));
    });

    test('JSON round trip, optional fields omitted when unset', () {
      final full = base(
        turns: 3,
        aim: p(600.04, 600.06),
        impacts: [p(1, 2), p(3.333, 4)],
      ).copyWith(markerDiameterM: 0.22 * inch);
      final json = full.toJson();
      expect(json['aim'], {'x': 600.0, 'y': 600.1});
      expect(json['quarterTurns'], 3);
      final back = GroupAnalysis.tryParse(json)!;
      expect(back.imagePath, full.imagePath);
      expect(back.imageWidth, 2000);
      expect(back.imageHeight, 1500);
      expect(back.quarterTurns, 3);
      expect(back.scaleA, full.scaleA);
      expect(back.scaleB, full.scaleB);
      expect(back.referenceLengthM, full.referenceLengthM);
      expect(back.rangeM, full.rangeM);
      expect(back.markerDiameterM, full.markerDiameterM);
      expect(back.impacts, [p(1, 2), p(3.3, 4)]);

      final bare = const GroupAnalysis(
        imagePath: 'target_images/x.png',
        imageWidth: 10,
        imageHeight: 20,
      ).toJson();
      expect(bare, {
        'image': 'target_images/x.png',
        'imageWidth': 10,
        'imageHeight': 20,
        'impacts': [],
      });
    });

    test('tryParse rejects a missing image, keeps going past bad fields', () {
      expect(GroupAnalysis.tryParse(null), isNull);
      expect(GroupAnalysis.tryParse('x'), isNull);
      expect(
          GroupAnalysis.tryParse({'imageWidth': 1, 'imageHeight': 1}), isNull);
      expect(
          GroupAnalysis.tryParse({
            'image': 'target_images/a.jpg',
            'imageWidth': 0,
            'imageHeight': 1
          }),
          isNull);
      final lenient = GroupAnalysis.tryParse({
        'image': 'target_images/a.jpg',
        'imageWidth': 100,
        'imageHeight': 50,
        'quarterTurns': 'sideways',
        'aim': {'x': 'left'},
        'scaleA': [1, 2],
        'rangeM': -5,
        'referenceLengthM': double.nan,
        'impacts': [
          {'x': 1, 'y': 2},
          'junk',
          {'x': 3},
          {'x': 4.5, 'y': 6},
        ],
      })!;
      expect(lenient.quarterTurns, 0);
      expect(lenient.aimPoint, isNull);
      expect(lenient.scaleA, isNull);
      expect(lenient.rangeM, isNull);
      expect(lenient.referenceLengthM, isNull);
      expect(lenient.impacts, [p(1, 2), p(4.5, 6)]);
    });

    test('only images in target_images/ are accepted from JSON', () {
      GroupAnalysis? parse(String image) => GroupAnalysis.tryParse(
          {'image': image, 'imageWidth': 10, 'imageHeight': 10});
      expect(parse('target_images/a.jpg'), isNotNull);
      for (final bad in [
        '',
        'a.jpg',
        '/etc/hosts',
        '../a.jpg',
        'target_images/../a.jpg',
        'target_images/..',
        'target_images/',
        'target_images/sub/a.jpg',
        r'target_images/..\a.jpg',
        'other/a.jpg',
      ]) {
        expect(parse(bad), isNull, reason: bad);
        expect(GroupAnalysis.isStoredImagePath(bad), isFalse, reason: bad);
      }
    });
  });
}
