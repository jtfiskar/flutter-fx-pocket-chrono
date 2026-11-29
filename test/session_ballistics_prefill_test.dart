import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:chrono_lite/models/drag_model.dart';
import 'package:chrono_lite/models/session.dart';
import 'package:chrono_lite/models/shot.dart';
import 'package:chrono_lite/pages/ballistics_table_page.dart';
import 'package:chrono_lite/pages/session_detail_page.dart';
import 'package:chrono_lite/providers/app_state.dart';

/// Session detail → Ballistics table: the session's `ballisticHint` (True
/// Ballistic BC fits) prefills the table for that visit only.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// [tb] is a True Ballistic drag-model id, [pp] a Pocket Pro bc_type.
  Shot shot(int n, double fps, {double? bc, int? tb, int? pp}) => Shot(
        number: n,
        velocityFps: fps,
        timestamp: DateTime(2026, 11, 29, 2, 39, n),
        bc: bc,
        dragModelId: tb,
        pocketProBcType: pp,
      );

  /// Open the session's detail page, then its ballistics table.
  Future<void> openTable(WidgetTester tester, List<Shot> shots) async {
    final session = Session(
      id: 'prefill',
      createdAt: DateTime(2026, 11, 29, 2, 39),
      bulletWeightGrains: 18.13,
      shots: shots,
    );
    SharedPreferences.setMockInitialValues({
      'chrono_sessions': jsonEncode([session.toJson()]),
    });
    final appState = AppState();
    await tester.runAsync(appState.initialize);
    addTearDown(appState.dispose);

    tester.view.physicalSize = const Size(1080, 4000);
    // Same viewport as session_detail_ballistic_test.dart (wide enough for
    // the stats cells with the test font).
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ChangeNotifierProvider<AppState>.value(
        value: appState,
        child: const MaterialApp(home: SessionDetailPage(sessionId: 'prefill')),
      ),
    );
    await tester.pump();
    final entry = find.text('BALLISTICS TABLE');
    await tester.scrollUntilVisible(entry, 300,
        scrollable: find.byType(Scrollable).first);
    await tester.tap(entry);
    // Route transition, then the async settings load.
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<Map<String, dynamic>?> savedSettings() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('ballistics_table_settings');
    return raw == null ? null : jsonDecode(raw) as Map<String, dynamic>;
  }

  testWidgets('True Ballistic GA shots: solved directly with their GA BC',
      (tester) async {
    await openTable(tester, [
      shot(1, 880, bc: 0.031, tb: 6),
      shot(2, 884, bc: 0.033, tb: 6),
    ]);
    expect(find.textContaining('From the chronograph: BC 0.032 GA from 2 '
        'shots'), findsOneWidget);
    expect(find.text('0.032'), findsOneWidget); // BC cell
    expect(find.textContaining('tables are not included'), findsNothing);
    expect(find.textContaining('set it to G1'), findsNothing);
    expect(find.text('RANGE'), findsOneWidget);
    // Nothing was saved: the prefill is for this visit only.
    expect(await savedSettings(), isNull);
  });

  testWidgets('True Ballistic G1 shots: table prefilled with their BC',
      (tester) async {
    await openTable(tester, [
      shot(1, 880.4, bc: 0.030, tb: 3),
      shot(2, 883.0, bc: 0.034, tb: 3),
      shot(3, 881.0), // no BC fit: does not count
    ]);
    expect(find.textContaining('From the chronograph: BC 0.032 G1 from 2 '
        'shots'), findsOneWidget);
    expect(find.text('0.032'), findsOneWidget); // BC cell
    expect(find.text('RANGE'), findsOneWidget);
    // The page gets the unrounded average: (880.4 + 883.0 + 881.0) / 3.
    final page =
        tester.widget<BallisticsTablePage>(find.byType(BallisticsTablePage));
    expect(page.muzzleVelocityFps, closeTo(2644.4 / 3, 1e-9));
    expect(page.initialBc, closeTo(0.032, 1e-12));
    expect(page.initialDragModel, DragModel.g1);
    expect(page.prefillShotCount, 2);
    expect(await savedSettings(), isNull);
  });

  testWidgets('Pocket Pro BCs only: no prefill', (tester) async {
    await openTable(tester, [
      shot(1, 880, bc: 0.045, pp: 1),
      shot(2, 884, bc: 0.045, pp: 1),
    ]);
    expect(find.textContaining('From the chronograph'), findsNothing);
    expect(find.text('0.030'), findsOneWidget); // the saved/default BC
    expect(find.text('RANGE'), findsOneWidget);
  });
}
