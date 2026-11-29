import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:chrono_lite/models/chronograph_device.dart';
import 'package:chrono_lite/providers/app_state.dart';
import 'package:chrono_lite/services/session_storage.dart';

/// Covers the GATT (Pocket Pro / True Ballistic) shot pipeline, which
/// differs from the broadcast path: one notify equals one shot, shots
/// persist on a serial chain, and each carries the session and arrival
/// time captured when its notification landed.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppState appState;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    appState = AppState();
  });

  tearDown(() {
    appState.dispose();
  });

  void sendGattShot(
    AppState state, {
    double fps = 900,
    String remoteId = 'AA:BB:CC:DD:EE:FF',
    ChronographDeviceType kind = ChronographDeviceType.pocketPro,
  }) {
    state.processGattVelocity(
      remoteId: remoteId,
      name: 'FX Pocket Pro',
      fps: fps,
      deviceType: kind,
    );
  }

  group('GATT shot recording', () {
    test('a notify records exactly one shot', () async {
      await appState.startNewSession();
      sendGattShot(appState, fps: 900);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(appState.shotCount, 1);
      expect(appState.lastVelocityFps, 900);
    });

    test('a fractional velocity is recorded and persisted unrounded',
        () async {
      // Pocket Pro sends ASCII fps like "3200.5"; this used to be rounded
      // to an int before it reached the session.
      await appState.startNewSession();
      sendGattShot(appState, fps: 3200.5);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(appState.lastVelocityFps, 3200.5);
      final stored =
          await SessionStorage.getSession(appState.currentSession!.id);
      expect(stored!.shots.single.velocityFps, 3200.5);
    });

    test('rapid notifies are all persisted, none dropped', () async {
      await appState.startNewSession();
      for (var i = 0; i < 5; i++) {
        sendGattShot(appState, fps: 900.0 + i);
      }
      await Future<void>.delayed(const Duration(milliseconds: 200));

      expect(appState.shotCount, 5);
      expect(
        appState.currentSession!.shots.map((s) => s.velocityFps),
        [900, 901, 902, 903, 904],
      );
    });

    test('zero or negative velocity is ignored', () async {
      await appState.startNewSession();
      sendGattShot(appState, fps: 0);
      sendGattShot(appState, fps: -5);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(appState.shotCount, 0);
    });

    test('shot timestamp reflects arrival, not persistence delay', () async {
      await appState.startNewSession();
      final before = DateTime.now();
      // Queue several shots at once so the later ones wait behind the
      // earlier SharedPreferences writes on the persistence chain.
      for (var i = 0; i < 4; i++) {
        sendGattShot(appState, fps: 900.0 + i);
      }
      final afterArrival = DateTime.now();
      await Future<void>.delayed(const Duration(milliseconds: 200));

      expect(appState.shotCount, 4);
      for (final shot in appState.currentSession!.shots) {
        // Every shot must be stamped inside the arrival window, not
        // after it. Persistence necessarily finishes later than
        // `afterArrival`, so a persist-time stamp lands outside — no
        // tolerance is allowed here or the assertion loses its teeth.
        expect(
          shot.timestamp.isBefore(before),
          isFalse,
          reason: 'timestamp precedes the arrival window',
        );
        expect(
          shot.timestamp.isAfter(afterArrival),
          isFalse,
          reason: 'timestamp reflects persistence delay, not shot time',
        );
      }
    });

    test('a queued shot lands in the session it arrived under', () async {
      await appState.startNewSession();
      final firstSessionId = appState.currentSession!.id;

      // The 2 ms gap keeps the two session ids distinct — they're
      // derived from millisecondsSinceEpoch, which a test can collide
      // but a tapping user cannot.
      await Future<void>.delayed(const Duration(milliseconds: 2));

      sendGattShot(appState, fps: 900);
      // No await between the shot and the switch: the shot's storage
      // write is still queued on the persistence chain when the session
      // swaps, which is the case that used to misfile it.
      final switching = appState.startNewSession();
      final secondSessionId = appState.currentSession!.id;
      expect(secondSessionId, isNot(firstSessionId));
      await switching;

      await Future<void>.delayed(const Duration(milliseconds: 200));

      // The shot belongs to the session that was current when it fired.
      final firstSession = await SessionStorage.getSession(firstSessionId);
      expect(firstSession, isNotNull);
      expect(firstSession!.shots.length, 1);
      expect(firstSession.shots.first.velocityFps, 900);
      // ...and must not have leaked into the new one.
      expect(appState.currentSession!.shots, isEmpty);
    });

    test('consecutive queued shots stack in their arrival session',
        () async {
      await appState.startNewSession();
      final firstSessionId = appState.currentSession!.id;

      await Future<void>.delayed(const Duration(milliseconds: 2));
      sendGattShot(appState, fps: 900);
      sendGattShot(appState, fps: 901);
      sendGattShot(appState, fps: 902);
      // Switch with all three still queued (see the test above).
      await appState.startNewSession();

      await Future<void>.delayed(const Duration(milliseconds: 250));

      final firstSession = await SessionStorage.getSession(firstSessionId);
      expect(firstSession, isNotNull);
      // All three stack — a later shot must not overwrite an earlier
      // one by re-appending to a stale snapshot.
      expect(
        firstSession!.shots.map((s) => s.velocityFps),
        [900, 901, 902],
      );
      expect(appState.currentSession!.shots, isEmpty);
    });
  });

  group('GATT ballistic data', () {
    Future<void> settle() =>
        Future<void>.delayed(const Duration(milliseconds: 50));

    void tbShot(double fps, {double? bc, int? dragModelId}) {
      appState.processGattVelocity(
        remoteId: 'E6:33:74:3B:CE:00',
        name: 'vXfS3c6k',
        fps: fps,
        deviceType: ChronographDeviceType.trueBallistic,
        bc: bc,
        dragModelId: dragModelId,
      );
    }

    test('a True Ballistic shot keeps its BC and drag model', () async {
      await appState.startNewSession();
      tbShot(1030.0, bc: 0.123981, dragModelId: 6);
      await settle();

      final shot = appState.currentSession!.shots.single;
      expect(shot.bc, 0.123981);
      expect(shot.dragModelId, 6);
      final stored =
          await SessionStorage.getSession(appState.currentSession!.id);
      expect(stored!.shots.single.bc, 0.123981);
      expect(stored.shots.single.dragModelId, 6);
    });

    test('a Pocket Pro shot keeps its BC and raw bc_type', () async {
      await appState.startNewSession();
      appState.processGattVelocity(
        remoteId: 'AA:BB:CC:DD:EE:FF',
        name: 'FX Pocket Pro',
        fps: 3200.5,
        bc: 0.213,
        pocketProBcType: 1,
      );
      await settle();

      final shot = appState.currentSession!.shots.single;
      expect(shot.bc, 0.213);
      expect(shot.pocketProBcType, 1);
      expect(shot.dragModelId, isNull);
    });

    test('an implausible BC is dropped with its drag model', () async {
      await appState.startNewSession();
      tbShot(1030, bc: 0, dragModelId: 6);
      tbShot(1031, bc: double.nan, dragModelId: 6);
      tbShot(1032, bc: 2.5, dragModelId: 6);
      tbShot(1033, bc: 0.0000004, dragModelId: 6); // rounds to 0
      await settle();

      for (final shot in appState.currentSession!.shots) {
        expect(shot.bc, isNull);
        expect(shot.dragModelId, isNull);
      }
    });

    test('downrange velocities attach to the shot just recorded', () async {
      await appState.startNewSession();
      tbShot(1030.0, bc: 0.123981, dragModelId: 6);
      // The 162B string follows the shot packet; no await in between, as
      // on the wire.
      appState.processGattDownrange(
        muzzleFps: 1029.7,
        velocity50mFps: 1001.2,
        velocity100mFps: 974.6,
      );
      await settle();

      final shot = appState.currentSession!.shots.single;
      expect(shot.velocity50mFps, 1001.2);
      expect(shot.velocity100mFps, 974.6);
      expect(shot.bc, 0.123981, reason: 'attaching keeps the BC');
      final stored =
          await SessionStorage.getSession(appState.currentSession!.id);
      expect(stored!.shots.single.velocity50mFps, 1001.2);
      expect(stored.shots.single.velocity100mFps, 974.6);
    });

    test('a replay string (only the 0 m field) stores nothing', () async {
      // What the real unit reported after a replay: "10297-00000-00000".
      await appState.startNewSession();
      tbShot(1030.0, bc: 0.123981, dragModelId: 6);
      appState.processGattDownrange(muzzleFps: 1029.7);
      await settle();

      final shot = appState.currentSession!.shots.single;
      expect(shot.velocity50mFps, isNull);
      expect(shot.velocity100mFps, isNull);
    });

    test('a string whose muzzle speed does not match is not attached',
        () async {
      await appState.startNewSession();
      tbShot(1030.0, bc: 0.12, dragModelId: 6);
      appState.processGattDownrange(
        muzzleFps: 2043.4,
        velocity50mFps: 2044.1,
        velocity100mFps: 2062.3,
      );
      await settle();

      expect(appState.currentSession!.shots.single.velocity50mFps, isNull);
    });

    test('the 0 m match is max(2 fps, 0.5 %)', () async {
      // At 1030 fps the tolerance is 5.15 fps.
      await appState.startNewSession();
      tbShot(1030.0, bc: 0.12, dragModelId: 6);
      appState.processGattDownrange(
        muzzleFps: 1024.0, // 6 fps off: rejected
        velocity50mFps: 1001.2,
        velocity100mFps: 974.6,
      );
      await settle();
      expect(appState.currentSession!.shots.single.velocity50mFps, isNull);

      appState.processGattDownrange(
        muzzleFps: 1025.0, // 5 fps off: accepted
        velocity50mFps: 1001.2,
        velocity100mFps: 974.6,
      );
      await settle();
      expect(appState.currentSession!.shots.single.velocity50mFps, 1001.2);

      // Slow projectile: the 2 fps floor applies (0.5 % of 300 is 1.5).
      await appState.startNewSession();
      tbShot(300.0, bc: 0.02, dragModelId: 6);
      appState.processGattDownrange(muzzleFps: 297.9, velocity50mFps: 280);
      await settle();
      expect(appState.currentSession!.shots.single.velocity50mFps, isNull);
      appState.processGattDownrange(muzzleFps: 298.1, velocity50mFps: 280);
      await settle();
      expect(appState.currentSession!.shots.single.velocity50mFps, 280);
    });

    test('a string with no shot before it is dropped', () async {
      await appState.startNewSession();
      appState.processGattDownrange(
        muzzleFps: 1029.7,
        velocity50mFps: 1001.2,
        velocity100mFps: 974.6,
      );
      await settle();
      expect(appState.currentSession!.shots, isEmpty);
    });

    test('a string arriving after the attach window is dropped', () async {
      await appState.startNewSession();
      tbShot(1030.0, bc: 0.12, dragModelId: 6);
      await Future<void>.delayed(
        AppState.downrangeAttachWindow + const Duration(milliseconds: 100),
      );
      appState.processGattDownrange(
        muzzleFps: 1029.7,
        velocity50mFps: 1001.2,
        velocity100mFps: 974.6,
      );
      await settle();

      expect(appState.currentSession!.shots.single.velocity50mFps, isNull);
    });

    test('a second string does not overwrite the first', () async {
      await appState.startNewSession();
      tbShot(1030.0, bc: 0.12, dragModelId: 6);
      appState.processGattDownrange(
        muzzleFps: 1029.7,
        velocity50mFps: 1001.2,
        velocity100mFps: 974.6,
      );
      appState.processGattDownrange(
        muzzleFps: 1030.1,
        velocity50mFps: 999.0,
        velocity100mFps: 970.0,
      );
      await settle();

      final shot = appState.currentSession!.shots.single;
      expect(shot.velocity50mFps, 1001.2);
      expect(shot.velocity100mFps, 974.6);
    });

    test('a string attaches to the latest of several shots', () async {
      await appState.startNewSession();
      tbShot(1048.8, bc: 0.144, dragModelId: 6);
      tbShot(1030.0, bc: 0.124, dragModelId: 6);
      appState.processGattDownrange(
        muzzleFps: 1029.7,
        velocity50mFps: 1001.2,
        velocity100mFps: 974.6,
      );
      await settle();

      final shots = appState.currentSession!.shots;
      expect(shots[0].velocity50mFps, isNull);
      expect(shots[1].velocity50mFps, 1001.2);
    });
  });

  group('GATT connection state', () {
    test('isConnected follows the link, not the lastSeen clock', () {
      appState.setGattConnected(
        true,
        remoteId: 'AA:BB:CC:DD:EE:FF',
        name: 'FX True Ballistic',
        deviceType: ChronographDeviceType.trueBallistic,
      );
      expect(appState.isConnected, isTrue);
      expect(appState.isDeviceLost, isFalse);
      expect(appState.connectedDevice!.deviceType,
          ChronographDeviceType.trueBallistic);

      // Dropping the link is authoritative immediately — no waiting for
      // the 3 s broadcast staleness window.
      appState.setGattConnected(false);
      expect(appState.isConnected, isFalse);
      expect(appState.isDeviceLost, isTrue);
    });

    test('reconnecting the same device clears the stale lost state', () {
      appState.setGattConnected(
        true,
        remoteId: 'AA:BB:CC:DD:EE:FF',
        name: 'FX Pocket Pro',
      );
      appState.setGattConnected(false);
      expect(appState.isDeviceLost, isTrue);

      appState.setGattConnected(
        true,
        remoteId: 'AA:BB:CC:DD:EE:FF',
        name: 'FX Pocket Pro',
      );
      expect(appState.isConnected, isTrue);
      expect(appState.connectedDevice!.isLost, isFalse);
    });

    test('True Ballistic telemetry reaches the device card', () {
      appState.setGattConnected(
        true,
        remoteId: 'AA:BB:CC:DD:EE:FF',
        name: 'FX True Ballistic',
        deviceType: ChronographDeviceType.trueBallistic,
      );
      appState.updateGattDeviceInfo(batteryPercent: 76, firmwareVersion: '1.4');

      expect(appState.connectedDevice!.batteryPercent, 76);
      expect(appState.connectedDevice!.firmwareVersion, '1.4');
    });
  });

  group('AppState velocity formatting', () {
    test('velocity display keeps whole-unit precision', () {
      // Shots are doubles now, but readouts show the same whole numbers
      // they did when shots were ints.
      expect(appState.formatVelocity(892), '892');
      expect(appState.formatVelocity(3200.4), '3200');
      expect(appState.formatVelocity(3200.6), '3201');
      expect(appState.formatExtremeSpread(13), '13');
      expect(appState.formatExtremeSpread(10.3), '10');
      expect(appState.formatAverageVelocity(885.3333), '885');
      expect(appState.formatStandardDeviation(5.3125), '5.3');
    });
  });
}
