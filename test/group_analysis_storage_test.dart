import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:chrono_lite/models/group_analysis.dart';
import 'package:chrono_lite/models/session.dart';
import 'package:chrono_lite/models/shot.dart';
import 'package:chrono_lite/providers/app_state.dart';
import 'package:chrono_lite/services/session_storage.dart';
import 'package:chrono_lite/services/target_image_store.dart';

import 'support/legacy_models_v1.dart';

/// The session JSON's optional `groupAnalysis` key, and the target photo's
/// life cycle: copied in on import, deleted with its session and when
/// replaced or removed.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  GroupAnalysis analysis(String image, {List<TargetPoint>? impacts}) =>
      GroupAnalysis(
        imagePath: image,
        imageWidth: 400,
        imageHeight: 300,
        aimPoint: const TargetPoint(200, 150),
        scaleA: const TargetPoint(10, 10),
        scaleB: const TargetPoint(110, 10),
        referenceLengthM: 0.0254,
        rangeM: 45.72,
        impacts:
            impacts ?? const [TargetPoint(190, 140), TargetPoint(215, 145)],
      );

  Session session(String id, {GroupAnalysis? group}) => Session(
        id: id,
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
              timestamp: DateTime(2026, 11, 28, 10, 0, 9)),
        ],
        name: 'Group',
        groupAnalysis: group,
      );

  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('Session JSON', () {
    test('no groupAnalysis key when there is none', () {
      expect(session('a').toJson().containsKey('groupAnalysis'), isFalse);
    });

    test('round-trips through storage', () async {
      await SessionStorage.saveSession(
          session('a', group: analysis('target_images/a_1.jpg')));
      final loaded = (await SessionStorage.loadAllSessions()).single;
      final g = loaded.groupAnalysis!;
      expect(g.imagePath, 'target_images/a_1.jpg');
      expect(g.impacts, const [TargetPoint(190, 140), TargetPoint(215, 145)]);
      expect(g.result.extremeSpreadM,
          closeTo(analysis('x').result.extremeSpreadM!, 1e-12));
    });

    test('an older build still reads the session (and ignores the key)',
        () async {
      await SessionStorage.saveSession(
          session('a', group: analysis('target_images/a_1.jpg')));
      final prefs = await SharedPreferences.getInstance();
      final stored = jsonDecode(prefs.getString('chrono_sessions')!) as List;
      final legacy =
          LegacySession.fromJson(stored.single as Map<String, dynamic>);
      expect(legacy.id, 'a');
      expect(legacy.shots.map((s) => s.velocityFps), [892, 897]);
      expect(legacy.name, 'Group');
    });

    test('a malformed analysis costs only the analysis, not the session',
        () async {
      final json = session('a').toJson()
        ..['groupAnalysis'] = {'image': 42, 'impacts': 'nope'};
      SharedPreferences.setMockInitialValues({
        'chrono_sessions': jsonEncode([json]),
      });
      final loaded = (await SessionStorage.loadAllSessions()).single;
      expect(loaded.shotCount, 2);
      expect(loaded.groupAnalysis, isNull);
    });

    test('addShot and copyWith keep the analysis; withGroupAnalysis clears',
        () {
      final s = session('a', group: analysis('target_images/a_1.jpg'));
      expect(s.addShot(900).groupAnalysis, same(s.groupAnalysis));
      expect(s.copyWith(bulletWeightGrains: 25).groupAnalysis,
          same(s.groupAnalysis));
      expect(s.withGroupAnalysis(null).groupAnalysis, isNull);
      expect(s.withGroupAnalysis(null).shotCount, 2);
    });
  });

  group('SessionStorage writes', () {
    test('overlapping saves do not lose each other', () async {
      // Not awaited one by one: each save is a read-modify-write of the
      // whole list, so without the write queue the second would load the
      // list before the first had written it.
      await Future.wait([
        SessionStorage.saveSession(session('a')),
        SessionStorage.saveSession(session('b')),
        SessionStorage.saveSession(
            session('a', group: analysis('target_images/a_1.jpg'))),
      ]);
      final loaded = await SessionStorage.loadAllSessions();
      expect(loaded.map((s) => s.id), unorderedEquals(['a', 'b']));
      expect(loaded.firstWhere((s) => s.id == 'a').groupAnalysis, isNotNull);
    });
  });

  group('TargetImageStore', () {
    late Directory root;
    late TargetImageStore store;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('target_images_test');
      store = TargetImageStore(root: () async => root);
    });
    tearDown(() async {
      if (await root.exists()) await root.delete(recursive: true);
    });

    Future<File> png(String name, int w, int h) async {
      final recorder = ui.PictureRecorder();
      ui.Canvas(recorder).drawRect(
        ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
        ui.Paint()..color = const ui.Color(0xFFFFFFFF),
      );
      final image = await recorder.endRecording().toImage(w, h);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      final f = File('${root.path}/$name');
      await f.writeAsBytes(bytes!.buffer.asUint8List());
      return f;
    }

    test('import copies the photo in and reads its size', () async {
      final src = await png('picked.PNG', 64, 48);
      final stored = await store.import(src.path, 'sess/1');
      expect(stored.width, 64);
      expect(stored.height, 48);
      expect(stored.relativePath, startsWith('target_images/sess_1_'));
      expect(stored.relativePath, endsWith('.png'));
      expect(TargetImageStore.isStorePath(stored.relativePath), isTrue);
      final copy = await store.file(stored.relativePath);
      expect(await copy.exists(), isTrue);
      expect(await copy.length(), await src.length());
    });

    test('import of something that is not an image fails and stores nothing',
        () async {
      final junk = File('${root.path}/notes.jpg')..writeAsStringSync('hello');
      await expectLater(store.import(junk.path, 's'), throwsA(anything));
      expect(Directory('${root.path}/target_images').existsSync(), isFalse);
    });

    test('file() and image() refuse paths outside the store', () async {
      await expectLater(store.file('../keep.jpg'), throwsArgumentError);
      await expectLater(store.file('keep.jpg'), throwsArgumentError);
      await expectLater(store.image('/etc/hosts'), throwsArgumentError);
      expect((await store.file('target_images/a.jpg')).path,
          '${root.path}/target_images/a.jpg');
    });

    test('picker output is discarded only inside a temp directory', () async {
      final temp = Directory('${root.path}/cache')..createSync();
      final picker = TargetImageStore(
        root: () async => root,
        tempDirs: () async => [temp],
      );
      final scratch = File('${temp.path}/image_picker_1.jpg')
        ..writeAsStringSync('x');
      final original = File('${root.path}/Pictures/target.jpg')
        ..createSync(recursive: true);
      final sneaky = '${temp.path}/../Pictures/target.jpg';

      await picker.discardPickerOutput(original.path);
      await picker.discardPickerOutput(sneaky);
      expect(original.existsSync(), isTrue);

      await picker.discardPickerOutput(scratch.path);
      expect(scratch.existsSync(), isFalse);
      // Already gone, or never existed: no throw.
      await picker.discardPickerOutput(scratch.path);
      await picker.discardPickerOutput('/no/such/file.jpg');
    });

    test('delete only touches files inside the store', () async {
      final outside = File('${root.path}/keep.jpg')..writeAsStringSync('x');
      final inside = File('${root.path}/target_images/a.jpg')
        ..createSync(recursive: true);
      for (final bad in [
        'keep.jpg',
        '../keep.jpg',
        'target_images/../keep.jpg',
        'target_images/sub/a.jpg',
        '/etc/hosts',
        'target_images/',
      ]) {
        expect(TargetImageStore.isStorePath(bad), isFalse, reason: bad);
        await store.delete(bad);
      }
      expect(outside.existsSync(), isTrue);
      await store.delete('target_images/a.jpg');
      expect(inside.existsSync(), isFalse);
      // Already gone, and null: both fine.
      await store.delete('target_images/a.jpg');
      await store.delete(null);
    });
  });

  group('AppState image life cycle', () {
    late Directory root;
    late AppState appState;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('target_images_state');
      appState = AppState(imageStore: TargetImageStore(root: () async => root));
    });
    tearDown(() async {
      appState.dispose();
      if (await root.exists()) await root.delete(recursive: true);
    });

    File image(String name) =>
        File('${root.path}/target_images/$name')..createSync(recursive: true);

    test('deleting a session deletes its photo, and only its photo', () async {
      final mine = image('a_1.jpg');
      final other = image('b_1.jpg');
      await SessionStorage.saveSession(
          session('a', group: analysis('target_images/a_1.jpg')));
      await SessionStorage.saveSession(
          session('b', group: analysis('target_images/b_1.jpg')));
      await appState.initialize();

      await appState.deleteSession('a');

      expect(mine.existsSync(), isFalse);
      expect(other.existsSync(), isTrue);
      expect(appState.savedSessions.map((s) => s.id), ['b']);
    });

    test('deleting a session reads its photo from storage, not memory',
        () async {
      await SessionStorage.saveSession(session('a'));
      await appState.initialize();
      // Saved behind AppState's back: its in-memory list has no analysis.
      final f = image('a_9.jpg');
      await SessionStorage.saveSession(
          session('a', group: analysis('target_images/a_9.jpg')));
      expect(appState.getSavedSession('a')!.groupAnalysis, isNull);

      await appState.deleteSession('a');
      expect(f.existsSync(), isFalse);
    });

    test('deleting a session without a photo is unchanged', () async {
      final unrelated = image('x.jpg');
      await SessionStorage.saveSession(session('a'));
      await appState.initialize();
      await appState.deleteSession('a');
      expect(appState.savedSessions, isEmpty);
      expect(unrelated.existsSync(), isTrue);
    });

    test('attach, edit, replace, remove', () async {
      await SessionStorage.saveSession(session('a'));
      await appState.initialize();

      final first = image('a_1.jpg');
      expect(
          await appState.setGroupAnalysis(
              'a', analysis('target_images/a_1.jpg')),
          isTrue);
      expect(appState.getSavedSession('a')!.groupAnalysis!.imagePath,
          'target_images/a_1.jpg');
      expect((await SessionStorage.getSession('a'))!.groupAnalysis, isNotNull);

      // Editing the marks on the same photo keeps the file.
      final edited =
          analysis('target_images/a_1.jpg', impacts: const [TargetPoint(1, 1)]);
      expect(await appState.setGroupAnalysis('a', edited), isTrue);
      expect(first.existsSync(), isTrue);
      expect(appState.getSavedSession('a')!.groupAnalysis!.impacts.length, 1);

      // A new photo replaces the analysis and deletes the old file.
      final second = image('a_2.jpg');
      expect(
          await appState.setGroupAnalysis(
              'a', analysis('target_images/a_2.jpg')),
          isTrue);
      expect(first.existsSync(), isFalse);
      expect(second.existsSync(), isTrue);

      // Removing deletes the photo and the key.
      expect(await appState.setGroupAnalysis('a', null), isTrue);
      expect(second.existsSync(), isFalse);
      expect(appState.getSavedSession('a')!.groupAnalysis, isNull);
      final prefs = await SharedPreferences.getInstance();
      expect(
          prefs.getString('chrono_sessions'), isNot(contains('groupAnalysis')));
    });

    test('unknown session: false, nothing deleted', () async {
      final f = image('z.jpg');
      await appState.initialize();
      expect(
          await appState.setGroupAnalysis(
              'nope', analysis('target_images/z.jpg')),
          isFalse);
      expect(f.existsSync(), isTrue);
    });

    test('the current session keeps its analysis when the next shot lands',
        () async {
      await appState.initialize();
      await appState.startNewSession();
      expect(await appState.recordShot(900), isTrue);
      final id = appState.currentSession!.id;

      image('c_1.jpg');
      expect(
          await appState.setGroupAnalysis(
              id, analysis('target_images/c_1.jpg')),
          isTrue);
      expect(await appState.recordShot(905), isTrue);

      final stored = (await SessionStorage.getSession(id))!;
      expect(stored.shotCount, 2);
      expect(stored.groupAnalysis?.imagePath, 'target_images/c_1.jpg');

      // Deleting it while current: the photo goes, and a later shot does
      // not bring back a reference to it.
      await appState.deleteSession(id);
      expect(File('${root.path}/target_images/c_1.jpg').existsSync(), isFalse);
      expect(appState.currentSession!.groupAnalysis, isNull);
    });
  });
}
