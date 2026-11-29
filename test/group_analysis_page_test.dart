import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:chrono_lite/models/group_analysis.dart';
import 'package:chrono_lite/models/session.dart';
import 'package:chrono_lite/models/shot.dart';
import 'package:chrono_lite/pages/group_analysis_page.dart';
import 'package:chrono_lite/pages/session_detail_page.dart';
import 'package:chrono_lite/providers/app_state.dart';
import 'package:chrono_lite/services/session_storage.dart';
import 'package:chrono_lite/services/target_image_store.dart';
import 'package:chrono_lite/widgets/group_analysis_card.dart';

/// 1×1 PNG: the page draws whatever it is given; geometry comes from the
/// analysis' stored image size, so the pixels never matter here.
final _png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==');

/// Stands in for the file store: no disk, records what it was asked.
class _FakeStore implements TargetImageStore {
  final imported = <String>[];
  final deleted = <String?>[];
  final discarded = <String>[];
  var failImage = false;
  var _n = 0;

  @override
  Future<void> discardPickerOutput(String path) async => discarded.add(path);

  @override
  Future<StoredTargetImage> import(String sourcePath, String sessionId) async {
    final path = 'target_images/${sessionId}_${++_n}.png';
    imported.add(path);
    return StoredTargetImage(path, 1000, 800);
  }

  @override
  Future<ImageProvider> image(String relativePath) async {
    if (failImage) throw const FileSystemException('gone');
    return MemoryImage(_png);
  }

  @override
  Future<void> delete(String? relativePath) async => deleted.add(relativePath);

  @override
  Future<File> file(String relativePath) => throw UnimplementedError();
}

/// Tap view pixel ([x], [y]) on the wizard's target. [viewWidth] is the
/// rotated view's width in image pixels (1000 for the unrotated test
/// image). The target's on-screen rect already includes any zoom and pan,
/// so this lands on the right pixel at any zoom.
Future<void> _tapImage(WidgetTester tester, double x, double y,
    {bool long = false, double viewWidth = 1000}) async {
  final target = find.byKey(const Key('group-target'));
  final box = tester.getRect(target);
  final s = box.width / viewWidth;
  final at = box.topLeft + Offset(x * s, y * s);
  if (long) {
    await tester.longPressAt(at);
  } else {
    await tester.tapAt(at);
  }
  await tester.pumpAndSettle();
}

Future<void> _enterNumber(WidgetTester tester, String value) async {
  await tester.enterText(find.byType(TextField), value);
  await tester.tap(find.text('OK'));
  await tester.pumpAndSettle();
}

Future<void> _next(WidgetTester tester) async {
  await tester.tap(find.text('NEXT'));
  await tester.pumpAndSettle();
}

/// Aim (500, 400); scale A (100, 100) – B (600, 100) = 5 in, so 100 px/in;
/// 50 yd; impacts (450, 300) and (550, 300): a 1.00 in group centred 1 in
/// above the aim point.
Future<void> _markGroup(WidgetTester tester) async {
  await _tapImage(tester, 500, 400);
  await _next(tester);
  await _tapImage(tester, 100, 100);
  await _tapImage(tester, 600, 100);
  await tester.tap(find.byKey(const Key('group-reference')));
  await tester.pumpAndSettle();
  await _enterNumber(tester, '5');
  await _next(tester);
  await tester.tap(find.byKey(const Key('group-range')));
  await tester.pumpAndSettle();
  await _enterNumber(tester, '50');
  await _next(tester);
  await _tapImage(tester, 450, 300);
  await _tapImage(tester, 550, 300);
}

void _tallView(WidgetTester tester) {
  tester.view.physicalSize = const Size(1080, 4000);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('GroupAnalysisPage', () {
    Future<List<GroupAnalysis?>> open(WidgetTester tester) async {
      _tallView(tester);
      final results = <GroupAnalysis?>[];
      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              results.add(await Navigator.push<GroupAnalysis>(
                context,
                MaterialPageRoute(
                  builder: (_) => GroupAnalysisPage(
                    initial: const GroupAnalysis(
                      imagePath: 'target_images/t.png',
                      imageWidth: 1000,
                      imageHeight: 800,
                    ),
                    image: MemoryImage(_png),
                    units: const GroupUnits(imperial: true),
                  ),
                ),
              ));
            },
            child: const Text('open'),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      return results;
    }

    testWidgets('marks a group and saves it', (tester) async {
      final results = await open(tester);
      await _markGroup(tester);

      expect(find.text('1.00 in'), findsOneWidget); // group
      expect(find.text('0.50 in'), findsOneWidget); // mean radius
      // 1 in high at 50 yd = 1/1800 rad = 1.91 MOA.
      expect(find.text('1.9 MOA DOWN'), findsOneWidget);
      expect(find.text('0.0 MOA'), findsOneWidget); // windage, on the line

      // Long-press removes the nearest marker; tap puts it back.
      await _tapImage(tester, 551, 301, long: true);
      expect(find.text('0.00 in'), findsOneWidget); // one shot: MR 0
      expect(find.text('1.00 in'), findsNothing);
      await _tapImage(tester, 550, 300);
      expect(find.text('1.00 in'), findsOneWidget);

      await tester.tap(find.text('SAVE'));
      await tester.pumpAndSettle();

      final a = results.single!;
      expect(a.aimPoint!.x, closeTo(500, 1e-6));
      expect(a.aimPoint!.y, closeTo(400, 1e-6));
      expect(a.pixelsPerMetre, closeTo(100 / 0.0254, 1e-3));
      expect(a.rangeM, closeTo(50 * 0.9144, 1e-9));
      expect(a.impacts.length, 2);
      expect(a.result.extremeSpreadM! / 0.0254, closeTo(1.0, 1e-6));
      expect(a.result.elevationCorrection, ScopeCorrection.down);
    });

    testWidgets('lays out on a small phone without overflow', (tester) async {
      final results = await open(tester);
      // 360 × 780 logical, after open() set the tall test view.
      tester.view.physicalSize = const Size(1080, 2340);
      tester.view.devicePixelRatio = 3.0;
      await tester.pumpAndSettle();
      await _markGroup(tester);
      await tester.tap(find.text('BACK'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('1 AIM'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('4 IMPACTS'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('SAVE'));
      await tester.pumpAndSettle();
      expect(results.single!.impacts.length, 2);
    });

    testWidgets('taps map to image pixels under rotation and zoom',
        (tester) async {
      final results = await open(tester);
      // Rotate clockwise: the 1000 × 800 image shows as 800 × 1000.
      await tester.tap(find.byIcon(Icons.rotate_right));
      await tester.pumpAndSettle();

      // Pinch out around the centre of the target.
      final c = tester.getCenter(find.byKey(const Key('group-target')));
      final f1 = await tester.startGesture(c - const Offset(30, 0), pointer: 7);
      final f2 = await tester.startGesture(c + const Offset(30, 0), pointer: 8);
      for (var i = 0; i < 6; i++) {
        await f1.moveBy(const Offset(-20, 0));
        await f2.moveBy(const Offset(20, 0));
        await tester.pump();
      }
      await f1.up();
      await f2.up();
      await tester.pumpAndSettle();
      final zoom = tester
          .widget<InteractiveViewer>(find.byType(InteractiveViewer))
          .transformationController!
          .value
          .getMaxScaleOnAxis();
      expect(zoom, greaterThan(2));
      // The pinch placed nothing.
      expect(find.text('CLEAR AIM'), findsOneWidget);
      expect(
          tester
              .widget<OutlinedButton>(find.ancestor(
                  of: find.text('CLEAR AIM'),
                  matching: find.byWidgetPredicate((w) => w is OutlinedButton)))
              .onPressed,
          isNull);

      // Image pixel (540, 360) is view pixel (800 - 360, 540) = (440, 540)
      // after a clockwise quarter turn: close enough to the zoomed centre
      // (400, 500) to be on screen at ~3.75×.
      await _tapImage(tester, 440, 540, viewWidth: 800);
      await tester.tap(find.text('NEXT'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('NEXT'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('NEXT'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('SAVE'));
      await tester.pumpAndSettle();

      final a = results.single!;
      expect(a.quarterTurns, 1);
      expect(a.aimPoint!.x, closeTo(540, 1e-6));
      expect(a.aimPoint!.y, closeTo(360, 1e-6));
    });

    testWidgets('a stationary two-finger tap places nothing', (tester) async {
      final results = await open(tester);
      for (var i = 0; i < 3; i++) {
        await _next(tester);
      }
      final c = tester.getCenter(find.byKey(const Key('group-target')));
      final f1 = await tester.startGesture(c - const Offset(40, 0), pointer: 3);
      final f2 = await tester.startGesture(c + const Offset(40, 0), pointer: 4);
      await tester.pump(const Duration(milliseconds: 50));
      await f1.up();
      await f2.up();
      await tester.pumpAndSettle();
      // One finger after that still works.
      await _tapImage(tester, 500, 400);
      await tester.tap(find.text('SAVE'));
      await tester.pumpAndSettle();
      expect(results.single!.impacts.length, 1);
    });

    testWidgets('refuses scale points under 10 px apart', (tester) async {
      final results = await open(tester);
      await _next(tester);
      await _tapImage(tester, 100, 100);
      await _tapImage(tester, 105, 104); // 6.4 px from A
      expect(find.textContaining('Too close'), findsOneWidget);
      Future<void> letMessageGo() async {
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
        expect(find.textContaining('Too close'), findsNothing);
      }

      await letMessageGo();
      await _tapImage(tester, 115, 100); // 15 px: accepted as B
      expect(find.textContaining('Too close'), findsNothing);
      // With both set the nearer point moves: A (6 px away) would land
      // 9 px from B, so that is refused too.
      await _tapImage(tester, 106, 100);
      expect(find.textContaining('Too close'), findsOneWidget);
      await letMessageGo();
      for (var i = 0; i < 2; i++) {
        await _next(tester);
      }
      await tester.tap(find.text('SAVE'));
      await tester.pumpAndSettle();
      final a = results.single!;
      expect(a.scaleA!.x, closeTo(100, 1e-6));
      expect(a.scaleB!.x, closeTo(115, 1e-6));
    });

    testWidgets('no overflow with the keyboard up for a number',
        (tester) async {
      await open(tester);
      // 360 × 640 logical with a 280 dp keyboard.
      tester.view.physicalSize = const Size(1080, 1920);
      tester.view.devicePixelRatio = 3.0;
      await tester.pumpAndSettle();
      await _next(tester);
      await tester.tap(find.byKey(const Key('group-reference')));
      await tester.pumpAndSettle();
      tester.view.viewInsets = const FakeViewPadding(bottom: 840);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byType(TextField), findsOneWidget);
      await _enterNumber(tester, '5');
      tester.view.resetViewInsets();
      await tester.pumpAndSettle();
      expect(find.text('5 in'), findsOneWidget);
    });

    testWidgets('closing without changes returns nothing', (tester) async {
      final results = await open(tester);
      await tester.tap(find.byIcon(Icons.close).first);
      await tester.pumpAndSettle();
      expect(results, [null]);
    });

    testWidgets('closing with changes asks first', (tester) async {
      final results = await open(tester);
      await _tapImage(tester, 500, 400);
      await tester.tap(find.byIcon(Icons.close).first);
      await tester.pumpAndSettle();
      expect(find.text('Discard changes?'), findsOneWidget);
      await tester.tap(find.text('Keep editing'));
      await tester.pumpAndSettle();
      expect(results, isEmpty);
      await tester.tap(find.byIcon(Icons.close).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Discard'));
      await tester.pumpAndSettle();
      expect(results, [null]);
    });
  });

  group('Session detail', () {
    Future<(AppState, _FakeStore, List<TargetImageSource>)> pumpDetail(
        WidgetTester tester,
        {PickTargetImage? picker}) async {
      final session = Session(
        id: 'grp',
        createdAt: DateTime(2026, 11, 28, 10),
        bulletWeightGrains: 18.13,
        shots: [
          Shot(
              number: 1,
              velocityFps: 892,
              timestamp: DateTime(2026, 11, 28, 10, 0, 1)),
          Shot(
              number: 2,
              velocityFps: 897,
              timestamp: DateTime(2026, 11, 28, 10, 0, 5)),
        ],
      );
      SharedPreferences.setMockInitialValues({
        'chrono_sessions': jsonEncode([session.toJson()]),
      });
      final store = _FakeStore();
      final appState = AppState(imageStore: store);
      await tester.runAsync(appState.initialize);
      addTearDown(appState.dispose);
      _tallView(tester);

      final picks = <TargetImageSource>[];
      await tester.pumpWidget(ChangeNotifierProvider<AppState>.value(
        value: appState,
        child: MaterialApp(
          home: SessionDetailPage(
            sessionId: 'grp',
            pickImage: picker ??
                (source) async {
                  picks.add(source);
                  return '/picked/target.jpg';
                },
          ),
        ),
      ));
      await tester.pump();
      return (appState, store, picks);
    }

    Future<void> showSection(WidgetTester tester, Finder f) async {
      await tester.scrollUntilVisible(f, 200,
          scrollable: find.byType(Scrollable).first);
      await tester.pumpAndSettle();
    }

    testWidgets('attach a photo, mark the group, see the results card',
        (tester) async {
      final (appState, store, picks) = await pumpDetail(tester);
      await showSection(tester, find.text('CAMERA'));
      await tester.tap(find.text('CAMERA'));
      await tester.pumpAndSettle();
      expect(picks, [TargetImageSource.camera]);
      expect(find.byType(GroupAnalysisPage), findsOneWidget);

      await _markGroup(tester);
      await tester.tap(find.text('SAVE'));
      await tester.pumpAndSettle();

      expect(find.byType(GroupAnalysisPage), findsNothing);
      final saved = appState.getSavedSession('grp')!.groupAnalysis!;
      expect(saved.imagePath, store.imported.single);
      expect(store.deleted, isEmpty);
      expect(store.discarded, ['/picked/target.jpg']);
      final stored =
          await tester.runAsync(() => SessionStorage.getSession('grp'));
      expect(stored!.groupAnalysis!.impacts.length, 2);

      await showSection(tester, find.text('MEAN RADIUS'));
      expect(find.text('@ 50 yd'), findsOneWidget);
      expect(find.text('1.00'), findsNWidgets(2)); // group and width, in
      expect(find.text('0.50'), findsOneWidget); // mean radius, in
      expect(find.text('1.9 MOA · 0.56 MIL'), findsOneWidget); // group angle
      expect(find.text('0.56 MIL · 1.00 in · SCOPE DOWN'), findsOneWidget);

      // Remove: confirms, deletes the photo, back to the entry tile.
      await showSection(tester, find.text('REMOVE'));
      await tester.tap(find.text('REMOVE'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove'));
      await tester.pumpAndSettle();
      expect(store.deleted, [saved.imagePath]);
      expect(appState.getSavedSession('grp')!.groupAnalysis, isNull);
      expect(find.text('PHOTOS'), findsOneWidget);
    });

    testWidgets('a picker already open: a sentence, not an exception',
        (tester) async {
      final (appState, store, _) = await pumpDetail(tester,
          picker: (_) async => throw PlatformException(
              code: 'already_active',
              message: 'Image picker is already active'));
      await showSection(tester, find.text('PHOTOS'));
      await tester.tap(find.text('PHOTOS'));
      await tester.pumpAndSettle();
      expect(find.text('The photo picker is already open.'), findsOneWidget);
      expect(find.byType(GroupAnalysisPage), findsNothing);
      expect(store.imported, isEmpty);
      expect(appState.getSavedSession('grp')!.groupAnalysis, isNull);
    });

    testWidgets('a photo that will not open is cleaned up', (tester) async {
      final (appState, store, _) = await pumpDetail(tester);
      store.failImage = true;
      await showSection(tester, find.text('PHOTOS'));
      await tester.tap(find.text('PHOTOS'));
      await tester.pumpAndSettle();
      expect(find.text('Could not open the photo.'), findsOneWidget);
      expect(find.byType(GroupAnalysisPage), findsNothing);
      expect(store.deleted, store.imported);
      expect(appState.getSavedSession('grp')!.groupAnalysis, isNull);
    });

    testWidgets('backing out of the wizard keeps nothing', (tester) async {
      final (appState, store, _) = await pumpDetail(tester);
      await showSection(tester, find.text('PHOTOS'));
      await tester.tap(find.text('PHOTOS'));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.close).first);
      await tester.pumpAndSettle();

      expect(find.byType(GroupAnalysisPage), findsNothing);
      expect(store.deleted, store.imported); // the copied photo is removed
      expect(appState.getSavedSession('grp')!.groupAnalysis, isNull);
    });
  });
}
