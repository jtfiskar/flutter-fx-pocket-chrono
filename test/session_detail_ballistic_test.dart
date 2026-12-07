import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:chrono_lite/models/session.dart';
import 'package:chrono_lite/models/shot.dart';
import 'package:chrono_lite/pages/session_detail_page.dart';
import 'package:chrono_lite/providers/app_state.dart';

/// The session detail page's "Downrange / ballistic" block: rendered only
/// when shots carry BC or downrange data, with the summary's numbers.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Shot shot(int n, double fps, {double? bc, int? tb, double? v50}) => Shot(
        number: n,
        velocityFps: fps,
        timestamp: DateTime(2026, 11, 29, 2, 39, n),
        bc: bc,
        dragModelId: tb,
        velocity50mFps: v50,
      );

  Future<void> pumpDetail(WidgetTester tester, List<Shot> shots) async {
    final session = Session(
      id: 'detail',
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

    // Tall enough that the ListView builds the block below the stats.
    tester.view.physicalSize = const Size(1080, 4000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ChangeNotifierProvider<AppState>.value(
        value: appState,
        child: const MaterialApp(home: SessionDetailPage(sessionId: 'detail')),
      ),
    );
    await tester.pump();
  }

  testWidgets('hidden when no shot has ballistic data', (tester) async {
    await pumpDetail(tester, [shot(1, 892), shot(2, 897)]);
    expect(find.text('ALL SHOTS'), findsOneWidget);
    expect(find.text('DOWNRANGE / BALLISTIC'), findsNothing);
  });

  testWidgets('shows mean BC, drag model and downrange stats',
      (tester) async {
    await pumpDetail(tester, [
      shot(1, 1030, bc: 0.120, tb: 6, v50: 1000),
      shot(2, 1040, bc: 0.130, tb: 6, v50: 1010),
      shot(3, 1050), // no fit
    ]);
    expect(find.text('DOWNRANGE / BALLISTIC'), findsOneWidget);
    expect(find.text('BC 2/3 shots'), findsOneWidget);
    expect(find.text('0.125'), findsOneWidget);
    expect(find.text('GA'), findsOneWidget);
    expect(find.text('50 M AVG'), findsOneWidget);
    expect(find.text('1005'), findsOneWidget); // mean of 1000 and 1010
    expect(find.text('5.0'), findsOneWidget); // population SD
    expect(find.text('100 M AVG'), findsNothing); // no 100 m data
  });

  testWidgets('says Mixed rather than averaging across drag models',
      (tester) async {
    await pumpDetail(tester, [
      shot(1, 2950, bc: 0.315, tb: 3),
      shot(2, 2952, bc: 0.160, tb: 4),
    ]);
    expect(find.text('Mixed'), findsOneWidget);
    expect(find.text('0.238'), findsNothing); // the meaningless mean
  });

  testWidgets('legacy G1 and G1 average together', (tester) async {
    await pumpDetail(tester, [
      shot(1, 2950, bc: 0.300, tb: 1),
      shot(2, 2952, bc: 0.320, tb: 3),
    ]);
    expect(find.text('Mixed'), findsNothing);
    expect(find.text('0.310'), findsOneWidget);
    expect(find.text('G1'), findsOneWidget);
  });
}
