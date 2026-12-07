import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:chrono_lite/models/drag_model.dart';
import 'package:chrono_lite/models/session.dart';
import 'package:chrono_lite/models/shot.dart';
import 'package:chrono_lite/services/session_storage.dart';

import 'support/legacy_models_v1.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    // Reset SharedPreferences before each test
    SharedPreferences.setMockInitialValues({});
  });

  group('SessionStorage', () {
    Session createTestSession({
      String id = 'test-session-1',
      int shotCount = 3,
      double bulletWeight = 18.0,
    }) {
      final shots = List.generate(
        shotCount,
        (i) => Shot(
          number: i + 1,
          velocityFps: 890 + i * 5,
          timestamp: DateTime(2024, 1, 1, 12, 0, i),
        ),
      );
      return Session(
        id: id,
        createdAt: DateTime(2024, 1, 1, 12, 0, 0),
        bulletWeightGrains: bulletWeight,
        shots: shots,
      );
    }

    group('saveSession', () {
      test('saves a new session', () async {
        final session = createTestSession();
        await SessionStorage.saveSession(session);

        final loaded = await SessionStorage.loadAllSessions();
        expect(loaded.length, 1);
        expect(loaded.first.id, session.id);
        expect(loaded.first.shotCount, session.shotCount);
      });

      test('updates existing session with same ID', () async {
        final session1 = createTestSession(shotCount: 2);
        await SessionStorage.saveSession(session1);

        final session2 = session1.addShot(900);
        await SessionStorage.saveSession(session2);

        final loaded = await SessionStorage.loadAllSessions();
        expect(loaded.length, 1);
        expect(loaded.first.shotCount, 3);
      });

      test('adds new sessions at the beginning', () async {
        final session1 = createTestSession(id: 'session-1');
        final session2 = createTestSession(id: 'session-2');

        await SessionStorage.saveSession(session1);
        await SessionStorage.saveSession(session2);

        final loaded = await SessionStorage.loadAllSessions();
        expect(loaded.length, 2);
        expect(loaded[0].id, 'session-2'); // Most recent first
        expect(loaded[1].id, 'session-1');
      });
    });

    group('loadAllSessions', () {
      test('returns empty list when no sessions exist', () async {
        final loaded = await SessionStorage.loadAllSessions();
        expect(loaded, isEmpty);
      });

      test('returns empty list on corrupted data', () async {
        SharedPreferences.setMockInitialValues({
          'chrono_sessions': 'not valid json',
        });

        final loaded = await SessionStorage.loadAllSessions();
        expect(loaded, isEmpty);
      });

      test('preserves session data through save/load cycle', () async {
        final session = createTestSession(
          id: 'preserve-test',
          shotCount: 5,
          bulletWeight: 25.4,
        );
        await SessionStorage.saveSession(session);

        final loaded = await SessionStorage.loadAllSessions();
        final loadedSession = loaded.first;

        expect(loadedSession.id, session.id);
        expect(loadedSession.bulletWeightGrains, session.bulletWeightGrains);
        expect(loadedSession.shotCount, session.shotCount);
        expect(loadedSession.shots[0].velocityFps, session.shots[0].velocityFps);
      });
    });

    group('deleteSession', () {
      test('removes session by ID', () async {
        final session1 = createTestSession(id: 'keep');
        final session2 = createTestSession(id: 'delete');

        await SessionStorage.saveSession(session1);
        await SessionStorage.saveSession(session2);

        await SessionStorage.deleteSession('delete');

        final loaded = await SessionStorage.loadAllSessions();
        expect(loaded.length, 1);
        expect(loaded.first.id, 'keep');
      });

      test('does nothing if ID not found', () async {
        final session = createTestSession();
        await SessionStorage.saveSession(session);

        await SessionStorage.deleteSession('nonexistent');

        final loaded = await SessionStorage.loadAllSessions();
        expect(loaded.length, 1);
      });
    });

    group('deleteAllSessions', () {
      test('removes all sessions', () async {
        await SessionStorage.saveSession(createTestSession(id: '1'));
        await SessionStorage.saveSession(createTestSession(id: '2'));
        await SessionStorage.saveSession(createTestSession(id: '3'));

        await SessionStorage.deleteAllSessions();

        final loaded = await SessionStorage.loadAllSessions();
        expect(loaded, isEmpty);
      });
    });

    group('getSession', () {
      test('returns session by ID', () async {
        final session = createTestSession(id: 'find-me');
        await SessionStorage.saveSession(session);

        final found = await SessionStorage.getSession('find-me');
        expect(found, isNotNull);
        expect(found!.id, 'find-me');
      });

      test('returns null if not found', () async {
        final found = await SessionStorage.getSession('nonexistent');
        expect(found, isNull);
      });
    });

    group('exportToCsv', () {
      test('generates valid CSV format', () {
        final session = createTestSession(id: 'csv-test', shotCount: 2);
        final csv = SessionStorage.exportToCsv(session);

        expect(csv, contains('Chrono Lite - Session Export'));
        expect(csv, contains('Shot Count,2'));
        expect(csv, contains('Shot #,Velocity (fps),Time'));
        expect(csv, contains('1,890'));
        expect(csv, contains('2,895'));
      });
    });
  });

  group('Session model', () {
    test('calculates average velocity correctly', () {
      final session = Session(
        id: 'test',
        createdAt: DateTime.now(),
        bulletWeightGrains: 18.0,
        shots: [
          Shot(number: 1, velocityFps: 880, timestamp: DateTime.now()),
          Shot(number: 2, velocityFps: 900, timestamp: DateTime.now()),
          Shot(number: 3, velocityFps: 920, timestamp: DateTime.now()),
        ],
      );

      expect(session.averageFps, 900.0);
    });

    test('calculates extreme spread correctly', () {
      final session = Session(
        id: 'test',
        createdAt: DateTime.now(),
        bulletWeightGrains: 18.0,
        shots: [
          Shot(number: 1, velocityFps: 880, timestamp: DateTime.now()),
          Shot(number: 2, velocityFps: 920, timestamp: DateTime.now()),
        ],
      );

      expect(session.extremeSpreadFps, 40);
    });

    test('calculates standard deviation correctly', () {
      final session = Session(
        id: 'test',
        createdAt: DateTime.now(),
        bulletWeightGrains: 18.0,
        shots: [
          Shot(number: 1, velocityFps: 890, timestamp: DateTime.now()),
          Shot(number: 2, velocityFps: 900, timestamp: DateTime.now()),
          Shot(number: 3, velocityFps: 910, timestamp: DateTime.now()),
        ],
      );

      // SD = sqrt(((890-900)^2 + (900-900)^2 + (910-900)^2) / 3)
      // SD = sqrt((100 + 0 + 100) / 3) = sqrt(66.67) = ~8.16
      expect(session.standardDeviationFps, closeTo(8.16, 0.01));
    });

    test('returns zero statistics for empty session', () {
      final session = Session(
        id: 'test',
        createdAt: DateTime.now(),
        bulletWeightGrains: 18.0,
        shots: [],
      );

      expect(session.averageFps, 0);
      expect(session.extremeSpreadFps, 0);
      expect(session.standardDeviationFps, 0);
      expect(session.minFps, 0);
      expect(session.maxFps, 0);
    });

    test('returns zero SD for single shot', () {
      final session = Session(
        id: 'test',
        createdAt: DateTime.now(),
        bulletWeightGrains: 18.0,
        shots: [
          Shot(number: 1, velocityFps: 900, timestamp: DateTime.now()),
        ],
      );

      expect(session.standardDeviationFps, 0);
      expect(session.extremeSpreadFps, 0);
    });

    test('addShot creates new session with additional shot', () {
      final session = Session(
        id: 'test',
        createdAt: DateTime.now(),
        bulletWeightGrains: 18.0,
        shots: [],
      );

      final withShot = session.addShot(900);

      expect(session.shotCount, 0); // Original unchanged
      expect(withShot.shotCount, 1);
      expect(withShot.shots.first.velocityFps, 900);
      expect(withShot.shots.first.number, 1);
    });

    test('JSON serialization round-trip preserves data', () {
      final original = Session(
        id: 'json-test',
        createdAt: DateTime(2024, 6, 15, 10, 30, 0),
        bulletWeightGrains: 21.5,
        shots: [
          Shot(number: 1, velocityFps: 885, timestamp: DateTime(2024, 6, 15, 10, 30, 1)),
          Shot(number: 2, velocityFps: 892, timestamp: DateTime(2024, 6, 15, 10, 30, 5)),
        ],
        name: 'Test Session',
      );

      final json = original.toJson();
      final restored = Session.fromJson(json);

      expect(restored.id, original.id);
      expect(restored.createdAt, original.createdAt);
      expect(restored.bulletWeightGrains, original.bulletWeightGrains);
      expect(restored.name, original.name);
      expect(restored.shotCount, original.shotCount);
      expect(restored.shots[0].velocityFps, original.shots[0].velocityFps);
      expect(restored.shots[1].timestamp, original.shots[1].timestamp);
    });
  });

  group('Stored-format compatibility (int velocityFps)', () {
    // Exactly what the int-velocity build wrote under 'chrono_sessions':
    // generated by running upstream's original Session/Shot toJson through
    // jsonEncode, as SessionStorage.saveSession does. One session with
    // shots and a name, one empty unnamed session.
    const legacyStored =
        '[{"id":"1718447400000","createdAt":"2024-06-15T10:30:00.000",'
        '"bulletWeightGrains":18.0,"shots":['
        '{"number":1,"velocityFps":885,"timestamp":"2024-06-15T10:30:01.000"},'
        '{"number":2,"velocityFps":892,"timestamp":"2024-06-15T10:30:05.000"},'
        '{"number":3,"velocityFps":879,"timestamp":"2024-06-15T10:30:09.000"}'
        '],"name":"Old FX Impact"},'
        '{"id":"1718360000000","createdAt":"2024-06-14T09:00:00.000",'
        '"bulletWeightGrains":25.39,"shots":[],"name":null}]';

    test('sessions saved with int velocities still load', () async {
      SharedPreferences.setMockInitialValues({'chrono_sessions': legacyStored});

      final sessions = await SessionStorage.loadAllSessions();

      expect(sessions.length, 2);
      final s = sessions[0];
      expect(s.id, '1718447400000');
      expect(s.name, 'Old FX Impact');
      expect(s.bulletWeightGrains, 18.0);
      expect(s.shots.map((x) => x.velocityFps), [885.0, 892.0, 879.0]);
      expect(s.shots.first.velocityFps, isA<double>());
      expect(s.shots[1].timestamp, DateTime(2024, 6, 15, 10, 30, 5));
      // Same statistics the int build computed for this session.
      expect(s.averageFps, closeTo(885.3333, 1e-4));
      expect(s.extremeSpreadFps, 13);
      expect(s.standardDeviationFps, closeTo(5.3125, 1e-4));

      expect(sessions[1].shots, isEmpty);
      expect(sessions[1].name, isNull);
      expect(sessions[1].bulletWeightGrains, 25.39);
    });

    test('getSession restores a legacy session by id', () async {
      SharedPreferences.setMockInitialValues({'chrono_sessions': legacyStored});

      final s = await SessionStorage.getSession('1718447400000');
      expect(s, isNotNull);
      expect(s!.shotCount, 3);
    });

    test('re-saving a legacy session leaves the stored JSON unchanged',
        () async {
      SharedPreferences.setMockInitialValues({'chrono_sessions': legacyStored});

      final sessions = await SessionStorage.loadAllSessions();
      expect(await SessionStorage.saveSession(sessions[0]), isTrue);

      final prefs = await SharedPreferences.getInstance();
      // Whole-number velocities are still written as JSON ints, so the
      // bytes match what the int build wrote (and an older build can
      // still read them).
      expect(prefs.getString('chrono_sessions'), legacyStored);
    });

    // Pocket Pro sends ASCII fps; True Ballistic converts m/s to fps.
    const tbFps = 900.02 / 0.3048; // 2952.8215223097113
    Session fractionalSession() => Session(
          id: 'fractional',
          createdAt: DateTime(2024, 6, 15, 10, 30),
          bulletWeightGrains: 25.39,
          shots: [
            Shot(number: 1, velocityFps: 3200.5, timestamp: DateTime(2024)),
            Shot(number: 2, velocityFps: tbFps, timestamp: DateTime(2024)),
            Shot(number: 3, velocityFps: 2950, timestamp: DateTime(2024)),
          ],
        );

    test('fractional velocities round-trip through storage to 0.01 fps',
        () async {
      await SessionStorage.saveSession(fractionalSession());

      final loaded = (await SessionStorage.loadAllSessions()).single;
      expect(loaded.shots.map((x) => x.velocityFps), [3200.5, 2952.82, 2950.0]);
    });

    test('stored shots keep an int velocityFps plus velocityFpsExact',
        () async {
      await SessionStorage.saveSession(fractionalSession());

      final prefs = await SharedPreferences.getInstance();
      final stored = jsonDecode(prefs.getString('chrono_sessions')!) as List;
      final shots = (stored.single as Map<String, dynamic>)['shots'] as List;
      expect(shots[0], {
        'number': 1,
        'velocityFps': 3201,
        'velocityFpsExact': 3200.5,
        'timestamp': '2024-01-01T00:00:00.000',
      });
      expect(shots[1]['velocityFps'], 2953);
      expect(shots[1]['velocityFpsExact'], 2952.82);
      // Whole numbers carry no velocityFpsExact: the old format, unchanged.
      expect(shots[2], {
        'number': 3,
        'velocityFps': 2950,
        'timestamp': '2024-01-01T00:00:00.000',
      });
    });

    test('an older build can still read what this build writes', () async {
      // The int build's loadAllSessions skips any entry whose
      // Session.fromJson throws, and its next save drops that entry from
      // storage. Run the stored JSON through a verbatim copy of that
      // build's parser: it must get the session back, with the velocities
      // rounded to whole fps.
      await SessionStorage.saveSession(fractionalSession());
      await SessionStorage.saveSession(Session(
        id: 'whole',
        createdAt: DateTime(2024, 6, 16),
        bulletWeightGrains: 18.0,
        shots: [Shot(number: 1, velocityFps: 892, timestamp: DateTime(2024))],
        name: 'Pocket V2',
      ));

      final prefs = await SharedPreferences.getInstance();
      final stored = jsonDecode(prefs.getString('chrono_sessions')!) as List;
      final legacy = [
        for (final j in stored)
          LegacySession.fromJson(j as Map<String, dynamic>),
      ];

      expect(legacy.map((s) => s.id), ['whole', 'fractional']);
      expect(legacy[0].shots.single.velocityFps, 892);
      expect(legacy[0].name, 'Pocket V2');
      expect(legacy[1].shots.map((s) => s.velocityFps), [3201, 2953, 2950]);
      expect(legacy[1].bulletWeightGrains, 25.39);
    });

    test('Shot JSON: velocityFpsExact preferred, velocityFps as fallback',
        () {
      final legacy = Shot.fromJson({
        'number': 1,
        'velocityFps': 892,
        'timestamp': '2024-06-15T10:30:05.000',
      });
      expect(legacy.velocityFps, 892.0);
      expect(legacy.toJson(), {
        'number': 1,
        'velocityFps': 892,
        'timestamp': '2024-06-15T10:30:05.000',
      });
      expect(legacy.toJson()['velocityFps'], isA<int>());

      final fractional = Shot.fromJson({
        'number': 2,
        'velocityFps': 3201,
        'velocityFpsExact': 3200.5,
        'timestamp': '2024-06-15T10:30:05.000',
      });
      expect(fractional.velocityFps, 3200.5);
      expect(fractional.toJson()['velocityFps'], 3201);
      expect(fractional.toJson()['velocityFpsExact'], 3200.5);

      // Rounds to 0.01 fps; a value that rounds to whole drops the field.
      Shot shot(double v) =>
          Shot(number: 1, velocityFps: v, timestamp: DateTime(2024));
      expect(shot(tbFps).toJson()['velocityFpsExact'], 2952.82);
      expect(shot(899.996).toJson(), isNot(contains('velocityFpsExact')));
      expect(shot(899.996).toJson()['velocityFps'], 900);

      // A whole-valued double (other encoders may write 892.0) loads too.
      final wholeDouble = Shot.fromJson(
        jsonDecode('{"number":3,"velocityFps":892.0,'
            '"timestamp":"2024-06-15T10:30:05.000"}') as Map<String, dynamic>,
      );
      expect(wholeDouble.velocityFps, 892.0);
    });

    test('CSV export of a legacy session is byte-identical', () async {
      SharedPreferences.setMockInitialValues({'chrono_sessions': legacyStored});
      final s = (await SessionStorage.loadAllSessions()).first;

      // Output of the int build's exportToCsv for this same session.
      const legacyCsv = 'Chrono Lite - Session Export\n'
          'Date,2024-06-15T10:30:00.000\n'
          'Bullet Weight (grains),18.0\n'
          'Shot Count,3\n'
          'Average (fps),885.3\n'
          'ES (fps),13\n'
          'SD (fps),5.3\n'
          '\n'
          'Shot #,Velocity (fps),Time\n'
          '1,885,2024-06-15T10:30:01.000\n'
          '2,892,2024-06-15T10:30:05.000\n'
          '3,879,2024-06-15T10:30:09.000\n';
      expect(SessionStorage.exportToCsv(s), legacyCsv);
    });

    test('CSV export keeps its shape with fractional velocities', () {
      final session = Session(
        id: 'csv-fractional',
        createdAt: DateTime(2024, 6, 15, 10, 30),
        bulletWeightGrains: 25.39,
        shots: [
          Shot(
              number: 1,
              velocityFps: 3200.5,
              timestamp: DateTime(2024, 6, 15, 10, 30, 1)),
          Shot(
              number: 2,
              velocityFps: 3190.2,
              timestamp: DateTime(2024, 6, 15, 10, 30, 5)),
        ],
      );
      final lines = SessionStorage.exportToCsv(session).split('\n');
      expect(lines[5], 'ES (fps),10.3'); // 3200.5 - 3190.2
      expect(lines[8], 'Shot #,Velocity (fps),Time');
      expect(lines[9], '1,3200.5,2024-06-15T10:30:01.000');
      expect(lines[10], '2,3190.2,2024-06-15T10:30:05.000');
    });

    test('CSV rounds to 0.1 fps before choosing the integer form', () {
      Session csvSession(List<double> v) => Session(
            id: 'csv-rounding',
            createdAt: DateTime(2024, 6, 15, 10, 30),
            bulletWeightGrains: 18.0,
            shots: [
              for (var i = 0; i < v.length; i++)
                Shot(
                    number: i + 1,
                    velocityFps: v[i],
                    timestamp: DateTime(2024, 6, 15, 10, 30, i)),
            ],
          );

      var lines = SessionStorage.exportToCsv(csvSession([899.96, 901.75, 892]))
          .split('\n');
      expect(lines[9], startsWith('1,900,')); // 899.96 rounds to 900.0
      expect(lines[10], startsWith('2,901.8,'));
      expect(lines[11], startsWith('3,892,'));

      // 912.1000000000003 - 900.1 = 12.000000000000227: prints as 12.
      lines = SessionStorage.exportToCsv(csvSession([900.1, 900.1 + 12.000000000000227]))
          .split('\n');
      expect(lines[5], 'ES (fps),12');
    });
  });

  group('Stored-format compatibility (ballistic fields)', () {
    // A True Ballistic session: two shots with a BC fit (GA, as on the
    // captured unit) and fitted downrange velocities, one 0x0C shot with
    // neither. Plus a Pocket Pro shot with its own bc_type.
    Session ballisticSession() => Session(
          id: 'tb-session',
          createdAt: DateTime(2026, 11, 29, 2, 39),
          bulletWeightGrains: 18.13,
          name: 'TB',
          shots: [
            Shot(
              number: 1,
              velocityFps: 313.935 / 0.3048, // captured_40
              timestamp: DateTime(2026, 11, 29, 2, 39, 32),
              bc: 0.12398099899291992, // float32 0x3DFDE991 as a double
              dragModelId: 6,
              velocity50mFps: 1001.2,
              velocity100mFps: 974.6,
            ),
            Shot(
              number: 2,
              velocityFps: 1043,
              timestamp: DateTime(2026, 11, 29, 2, 39, 40),
            ),
            Shot(
              number: 3,
              velocityFps: 3200.5,
              timestamp: DateTime(2026, 11, 29, 2, 40),
              bc: 0.213,
              pocketProBcType: 1,
            ),
          ],
        );

    Future<List<dynamic>> storedShots() async {
      final prefs = await SharedPreferences.getInstance();
      final stored = jsonDecode(prefs.getString('chrono_sessions')!) as List;
      return (stored.single as Map<String, dynamic>)['shots'] as List;
    }

    test('fields are written only when present', () async {
      await SessionStorage.saveSession(ballisticSession());
      final shots = await storedShots();

      expect(shots[0], {
        'number': 1,
        'velocityFps': 1030,
        'velocityFpsExact': 1029.97,
        'timestamp': '2026-11-29T02:39:32.000',
        'bc': 0.123981,
        'dragModelId': 6,
        'velocity50mFps': 1001.2,
        'velocity100mFps': 974.6,
      });
      // A shot without a fit serialises exactly as before.
      expect(shots[1], {
        'number': 2,
        'velocityFps': 1043,
        'timestamp': '2026-11-29T02:39:40.000',
      });
      expect(shots[2], {
        'number': 3,
        'velocityFps': 3201,
        'velocityFpsExact': 3200.5,
        'timestamp': '2026-11-29T02:40:00.000',
        'bc': 0.213,
        'pocketProBcType': 1,
      });
    });

    test('round-trips through storage', () async {
      await SessionStorage.saveSession(ballisticSession());
      final loaded = (await SessionStorage.loadAllSessions()).single;

      final tb = loaded.shots[0];
      expect(tb.bc, 0.123981);
      expect(tb.dragModelId, 6);
      expect(tb.dragModel, DragModel.ga);
      expect(tb.pocketProBcType, isNull);
      expect(tb.velocity50mFps, 1001.2);
      expect(tb.velocity100mFps, 974.6);

      final plain = loaded.shots[1];
      expect(plain.bc, isNull);
      expect(plain.dragModelId, isNull);
      expect(plain.velocity50mFps, isNull);
      expect(plain.velocity100mFps, isNull);

      final pp = loaded.shots[2];
      expect(pp.bc, 0.213);
      expect(pp.pocketProBcType, 1);
      expect(pp.dragModel, DragModel.g1);

      // A second save writes the same bytes: the rounding is stable.
      final prefs = await SharedPreferences.getInstance();
      final first = prefs.getString('chrono_sessions');
      await SessionStorage.saveSession(loaded);
      expect(prefs.getString('chrono_sessions'), first);
    });

    test('an older build reads, re-saves and keeps the session', () async {
      // The pre-U2 build (verbatim copy in support/legacy_models_v1.dart)
      // ignores keys it does not know. Run this build's JSON through it,
      // re-save with it, and load the result here: the session and every
      // shot survive; only the ballistic fields the old build never knew
      // are gone, and the velocities are rounded as U2 documents.
      await SessionStorage.saveSession(ballisticSession());
      final prefs = await SharedPreferences.getInstance();
      final stored = jsonDecode(prefs.getString('chrono_sessions')!) as List;

      final legacy = [
        for (final j in stored)
          LegacySession.fromJson(j as Map<String, dynamic>),
      ];
      expect(legacy.single.id, 'tb-session');
      expect(legacy.single.name, 'TB');
      expect(legacy.single.shots.map((s) => s.velocityFps), [1030, 1043, 3201]);

      // What the old build's saveSession would write back.
      await prefs.setString(
        'chrono_sessions',
        jsonEncode(legacy.map((s) => s.toJson()).toList()),
      );

      final reloaded = (await SessionStorage.loadAllSessions()).single;
      expect(reloaded.id, 'tb-session');
      expect(reloaded.shotCount, 3);
      expect(reloaded.shots.map((s) => s.velocityFps), [1030, 1043, 3201]);
      expect(reloaded.shots.every((s) => s.bc == null), isTrue);
      expect(reloaded.ballisticSummary, isNull);
    });

    test('zero, missing or junk values read as null, never as zero', () {
      final shot = Shot.fromJson({
        'number': 1,
        'velocityFps': 1030,
        'timestamp': '2026-11-29T02:39:32.000',
        'bc': 0,
        'dragModelId': 6,
        'velocity50mFps': 0,
        'velocity100mFps': 'n/a',
      });
      expect(shot.bc, isNull);
      // A drag model without a BC describes nothing and is dropped.
      expect(shot.dragModelId, isNull);
      expect(shot.velocity50mFps, isNull);
      expect(shot.velocity100mFps, isNull);
      expect(shot.toJson(), {
        'number': 1,
        'velocityFps': 1030,
        'timestamp': '2026-11-29T02:39:32.000',
      });
    });

    test('an implausible BC is never written, nor its drag model', () {
      for (final bad in [0.0000004, 2.5, double.nan, double.infinity, -0.1]) {
        final json = Shot(
          number: 1,
          velocityFps: 1030,
          timestamp: DateTime(2026, 11, 29),
          bc: bad,
          dragModelId: 6,
          pocketProBcType: 1,
        ).toJson();
        expect(json.containsKey('bc'), isFalse, reason: '$bad');
        expect(json.containsKey('dragModelId'), isFalse, reason: '$bad');
        expect(json.containsKey('pocketProBcType'), isFalse, reason: '$bad');
      }
      // ...and one read back from storage is dropped too.
      final read = Shot.fromJson({
        'number': 1,
        'velocityFps': 1030,
        'timestamp': '2026-11-29T00:00:00.000',
        'bc': 3.1,
        'dragModelId': 6,
      });
      expect(read.bc, isNull);
      expect(read.dragModelId, isNull);
    });

    test('legacy JSON (no ballistic keys) reads as no data', () async {
      SharedPreferences.setMockInitialValues({
        'chrono_sessions': '[{"id":"1","createdAt":"2024-06-15T10:30:00.000",'
            '"bulletWeightGrains":18.0,"shots":[{"number":1,"velocityFps":885,'
            '"timestamp":"2024-06-15T10:30:01.000"}],"name":null}]',
      });
      final s = (await SessionStorage.loadAllSessions()).single;
      expect(s.shots.single.bc, isNull);
      expect(s.ballisticSummary, isNull);
      expect(s.ballisticHint, isNull);
    });

    test('CSV export is unchanged by ballistic fields', () {
      final csv = SessionStorage.exportToCsv(ballisticSession());
      final lines = csv.split('\n');
      expect(lines[8], 'Shot #,Velocity (fps),Time');
      expect(lines[9], '1,1030,2026-11-29T02:39:32.000');
      expect(lines[11], '3,3200.5,2026-11-29T02:40:00.000');
    });
  });
}
