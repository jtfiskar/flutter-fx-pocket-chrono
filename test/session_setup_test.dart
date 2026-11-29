import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:chrono_lite/main.dart';
import 'package:chrono_lite/models/session.dart';
import 'package:chrono_lite/models/session_setup.dart';
import 'package:chrono_lite/models/shot.dart';
import 'package:chrono_lite/pages/session_detail_page.dart';
import 'package:chrono_lite/providers/app_state.dart';
import 'package:chrono_lite/services/session_storage.dart';

/// Rifle, ammo and lot per session: the model and its JSON, the CSV rows,
/// carrying the last entry into new sessions, and editing it from the home
/// page and from a saved session.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final anschutz =
      SessionSetup(rifle: 'Anschutz 1827', ammo: 'Eley Match', lot: '307654');

  Session session(String id, {SessionSetup setup = SessionSetup.none}) =>
      Session(
        id: id,
        createdAt: DateTime(2026, 11, 29, 9),
        bulletWeightGrains: 40,
        shots: [
          Shot(
              number: 1,
              velocityFps: 1065,
              timestamp: DateTime(2026, 11, 29, 9, 0, 1)),
          Shot(
              number: 2,
              velocityFps: 1071,
              timestamp: DateTime(2026, 11, 29, 9, 0, 9)),
        ],
        setup: setup,
      );

  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('SessionSetup', () {
    test('trims, and stores blank fields as absent', () {
      final s = SessionSetup(rifle: '  Anschutz 1827 ', ammo: '   ', lot: '');
      expect(s.rifle, 'Anschutz 1827');
      expect(s.ammo, isNull);
      expect(s.lot, isNull);
      expect(SessionSetup(rifle: ' ', ammo: '').isEmpty, isTrue);
      expect(SessionSetup(rifle: ' '), SessionSetup.none);
    });

    test('summary leaves out what was not entered', () {
      expect(anschutz.summary, 'Anschutz 1827 · Eley Match · Lot 307654');
      expect(SessionSetup(ammo: 'Eley Match', lot: '307654').summary,
          'Eley Match · Lot 307654');
      expect(SessionSetup.none.summary, '');
    });
  });

  group('Session JSON', () {
    test('no setup keys when none was entered', () {
      final json = session('a').toJson();
      expect(json.keys, isNot(contains('rifle')));
      expect(json.keys, isNot(contains('ammo')));
      expect(json.keys, isNot(contains('ammoLot')));
    });

    test('round-trips, writing only the fields that are set', () {
      final json = session('a', setup: SessionSetup(rifle: 'FX Impact'))
          .toJson();
      expect(json['rifle'], 'FX Impact');
      expect(json.keys, isNot(contains('ammo')));

      final back = Session.fromJson(
          jsonDecode(jsonEncode(session('a', setup: anschutz).toJson()))
              as Map<String, dynamic>);
      expect(back.setup, anschutz);
    });

    test('a session saved before setups existed, or a bad value, reads '
        'as none', () {
      final json = session('a').toJson()..remove('rifle');
      expect(Session.fromJson(json).setup, SessionSetup.none);
      json['rifle'] = 42;
      json['ammoLot'] = '307654';
      expect(Session.fromJson(json).setup, SessionSetup(lot: '307654'));
    });

    test('adding a shot, a group or a weight keeps the setup', () {
      final s = session('a', setup: anschutz);
      expect(s.addShot(1068).setup, anschutz);
      expect(s.withGroupAnalysis(null).setup, anschutz);
      expect(s.copyWith(bulletWeightGrains: 42).setup, anschutz);
      expect(s.copyWith(setup: SessionSetup.none).setup, SessionSetup.none);
    });
  });

  group('CSV export', () {
    test('header lists the setup after the weight', () {
      final lines =
          SessionStorage.exportToCsv(session('a', setup: anschutz)).split('\n');
      expect(lines.sublist(2, 6), [
        'Bullet Weight (grains),40.0',
        'Rifle,Anschutz 1827',
        'Ammo,Eley Match',
        'Ammo Lot,307654',
      ]);
    });

    test('quotes a value holding a comma or quote', () {
      final csv = SessionStorage.exportToCsv(session('a',
          setup: SessionSetup(ammo: 'Eley Match, "Red" box')));
      expect(csv, contains('Ammo,"Eley Match, ""Red"" box"\n'));
    });

    test('no setup rows when none was entered', () {
      final csv = SessionStorage.exportToCsv(session('a'));
      expect(csv, isNot(contains('Rifle')));
      expect(csv, isNot(contains('Ammo')));
    });
  });

  group('AppState', () {
    late AppState appState;
    setUp(() => appState = AppState());
    tearDown(() => appState.dispose());

    test('setSetup applies to the current session and new ones, and '
        'survives a restart', () async {
      await appState.initialize();
      await appState.recordShot(1065);
      await appState.setSetup(anschutz);

      expect(appState.currentSession!.setup, anschutz);
      final firstId = appState.currentSession!.id;
      expect(appState.getSavedSession(firstId)!.setup, anschutz);

      // Distinct millisecond ids for the next session.
      await Future<void>.delayed(const Duration(milliseconds: 2));
      await appState.startNewSession();
      expect(appState.currentSession!.id, isNot(firstId));
      expect(appState.currentSession!.setup, anschutz);

      final restarted = AppState();
      addTearDown(restarted.dispose);
      await restarted.initialize();
      expect(restarted.setup, anschutz);
    });

    test('clearing a field forgets it', () async {
      await appState.initialize();
      await appState.setSetup(anschutz);
      await appState.setSetup(SessionSetup(rifle: 'Anschutz 1827'));

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('setup_rifle'), 'Anschutz 1827');
      expect(prefs.containsKey('setup_ammo'), isFalse);
      expect(prefs.containsKey('setup_ammo_lot'), isFalse);
    });

    test('correcting an old session changes only that session', () async {
      await SessionStorage.saveSession(session('old'));
      await appState.initialize();
      await appState.setSetup(SessionSetup(rifle: 'FX Impact'));

      expect(await appState.setSessionSetup('old', anschutz), isTrue);
      expect(appState.getSavedSession('old')!.setup, anschutz);
      expect((await SessionStorage.getSession('old'))!.setup, anschutz);
      expect(appState.setup, SessionSetup(rifle: 'FX Impact'));

      expect(await appState.setSessionSetup('missing', anschutz), isFalse);
    });

    test('correcting the current session is setSetup', () async {
      await appState.initialize();
      await appState.recordShot(1065);
      final id = appState.currentSession!.id;

      expect(await appState.setSessionSetup(id, anschutz), isTrue);
      expect(appState.setup, anschutz);
      expect(appState.currentSession!.setup, anschutz);
    });
  });

  group('UI', () {
    testWidgets('home strip: dashes until entered, then the values',
        (tester) async {
      await tester.pumpWidget(const ChronoLiteApp());
      await tester.pumpAndSettle();

      expect(find.text('RIFLE'), findsOneWidget);
      expect(find.text('—'), findsWidgets);

      await tester.tap(find.text('RIFLE'));
      await tester.pumpAndSettle();
      expect(find.text('Rifle & Ammo'), findsOneWidget);
      await tester.enterText(find.widgetWithText(TextField, 'Rifle'),
          'Anschutz 1827');
      await tester.enterText(
          find.widgetWithText(TextField, 'Ammo'), 'Eley Match');
      await tester.enterText(find.widgetWithText(TextField, 'Lot'), '307654');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      expect(find.text('Anschutz 1827'), findsOneWidget);
      expect(find.text('Eley Match'), findsOneWidget);
      expect(find.text('307654'), findsOneWidget);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('setup_ammo'), 'Eley Match');
    });

    testWidgets('detail page: add a setup to a saved session', (tester) async {
      SharedPreferences.setMockInitialValues({
        'chrono_sessions': jsonEncode([session('old').toJson()]),
      });
      final appState = AppState();
      await tester.runAsync(appState.initialize);
      addTearDown(appState.dispose);

      await tester.pumpWidget(
        ChangeNotifierProvider<AppState>.value(
          value: appState,
          child: const MaterialApp(home: SessionDetailPage(sessionId: 'old')),
        ),
      );
      await tester.pump();

      await tester.tap(find.text('Rifle & ammo'));
      await tester.pumpAndSettle();
      expect(find.text('Changes this session only.'), findsOneWidget);
      await tester.enterText(
          find.widgetWithText(TextField, 'Ammo'), 'Eley Match');
      await tester.runAsync(() async {
        await tester.tap(find.text('Save'));
        // Let the storage write and reload finish.
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pumpAndSettle();

      expect(find.text('Eley Match'), findsOneWidget);
      expect(find.text('Rifle & ammo'), findsNothing);
      expect(appState.getSavedSession('old')!.setup,
          SessionSetup(ammo: 'Eley Match'));
      expect(appState.setup, SessionSetup.none);
    });
  });
}
