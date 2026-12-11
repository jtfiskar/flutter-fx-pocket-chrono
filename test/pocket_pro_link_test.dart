import 'dart:async';

import 'package:chrono_lite/services/pocket_pro_link.dart';
import 'package:chrono_lite/services/pocket_pro_weather.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_pocket_pro_gatt.dart';

/// What a Pocket Pro link does on a connection: shots, the air the unit
/// uses on environmentals firmware, sending it the weather, and the unit's
/// table changing under it.
void main() {
  late FakePocketProGatt gatt;
  late List<List<int>> shots;
  late int changes;
  late List<Object> failures;
  late PocketProLink link;

  /// The quiet before an unanswered subscribe is read, kept short.
  const quiet = Duration(milliseconds: 30);

  PocketProLink makeLink() => PocketProLink(
        gatt,
        onVelocityPacket: shots.add,
        onChanged: () => changes++,
        onFailed: failures.add,
        inUseQuiet: quiet,
        afterSend: Duration.zero,
      );

  setUp(() {
    shots = <List<int>>[];
    changes = 0;
    failures = <Object>[];
  });

  tearDown(() => link.close());

  Future<void> settle() => pumpEventQueue();

  group('shots', () {
    test('a unit without environmentals delivers shots and nothing else',
        () async {
      gatt = FakePocketProGatt(<String, Set<String>>{
        vrs: <String>{velocity, command},
      });
      link = makeLink();
      await link.start();

      expect(link.isLive, isTrue);
      gatt.latest(velocity).send('900,0,0,0\u0000'.codeUnits);
      await settle();
      expect(shots, hasLength(1));
      expect(link.supportsWeatherStation, isFalse);
      expect(link.supportsWeatherInUse, isFalse);
      expect(gatt.reads, isEmpty, reason: 'no settings to read');
      expect(gatt.writes, isEmpty);
    });

    test('a device without VRS or its velocity characteristic is refused',
        () async {
      gatt = FakePocketProGatt(<String, Set<String>>{
        environment: <String>{inUse},
      });
      link = makeLink();
      await expectLater(link.start(), throwsStateError);
      link.close();

      gatt = FakePocketProGatt(<String, Set<String>>{
        vrs: <String>{command},
      });
      link = makeLink();
      await expectLater(link.start(), throwsStateError);
    });
  });

  group('older firmware', () {
    test('settings without the air sources: no weather, no REDISCOVER',
        () async {
      gatt = FakePocketProGatt(staleTable())
        ..readValues[settings] = settingsSnapshot(air: false);
      link = makeLink();
      await link.start();
      await settle();

      expect(gatt.reads, <String>[settings]);
      expect(link.supportsWeatherStation, isFalse);
      expect(link.tableStale, isFalse);
      expect(gatt.writes, isEmpty, reason: 'REDISCOVER never to older firmware');
      expect(
        await link.sendStationWeather(
            const PocketProStationWeather(temperatureC: 20)),
        isNull,
      );
      expect(gatt.writes, isEmpty);
    });

    test('settings that cannot be read: nothing is assumed', () async {
      gatt = FakePocketProGatt(staleTable());
      link = makeLink();
      await link.start();
      await settle();
      expect(link.supportsWeatherStation, isFalse);
      expect(gatt.writes, isEmpty);
    });
  });

  group('weather in use', () {
    setUp(() {
      gatt = FakePocketProGatt(environmentalsTable());
    });

    test('the record the unit notifies on subscribe fills it in', () async {
      gatt.onSubscribe = (sub) {
        if (sub.characteristic == inUse) sub.send(inUseRecord());
      };
      link = makeLink();
      await link.start();
      await settle();

      expect(link.supportsWeatherStation, isTrue);
      expect(link.tableStale, isFalse);
      expect(link.weatherInUse!.temperatureC, closeTo(24.0, 1e-9));
      expect(link.weatherInUse!.temperatureIsEstimate, isTrue);
      expect(gatt.reads, isEmpty, reason: 'settings not needed with 5A37');

      await Future<void>.delayed(quiet * 3);
      expect(gatt.reads, isEmpty, reason: 'a record came: never read');
    });

    test('a change is followed; a repeat is not announced again', () async {
      link = makeLink();
      await link.start();
      final sub = gatt.latest(inUse);

      sub.send(inUseRecord());
      await settle();
      final afterFirst = changes;
      sub.send(inUseRecord());
      await settle();
      expect(changes, afterFirst, reason: 'same bytes, nothing new');

      sub.send(inUseRecord(flags: 0x83, tenthsC: 215));
      await settle();
      expect(changes, afterFirst + 1);
      expect(link.weatherInUse!.temperatureC, closeTo(21.5, 1e-9));
      expect(link.weatherInUse!.temperatureIsEstimate, isFalse);
    });

    test('empty is no record yet; a bad packet leaves the last one', () async {
      link = makeLink();
      await link.start();
      final sub = gatt.latest(inUse);

      sub.send(inUseRecord());
      await settle();
      sub.send(<int>[9, 9, 9]);
      await settle();
      expect(link.weatherInUse, isNotNull);

      sub.send(<int>[]);
      await settle();
      expect(link.weatherInUse, isNull);
    });

    test('a unit silent after the subscribe (1.10.149) is read once',
        () async {
      gatt.readValues[inUse] = inUseRecord();
      link = makeLink();
      await link.start();
      await settle();
      expect(gatt.reads, isEmpty, reason: 'not alongside the record');

      await Future<void>.delayed(quiet * 3);
      expect(gatt.reads, <String>[inUse]);
      expect(link.weatherInUse, isNotNull);
    });

    test('a record that comes during the quiet wins over the read', () async {
      gatt.readValues[inUse] = inUseRecord(tenthsC: 100);
      link = makeLink();
      await link.start();
      gatt.latest(inUse).send(inUseRecord(tenthsC: 240));
      await Future<void>.delayed(quiet * 3);

      expect(gatt.reads, isEmpty);
      expect(link.weatherInUse!.temperatureC, closeTo(24.0, 1e-9));
    });

    test("the unit's \"none yet\" counts as heard", () async {
      gatt.readValues[inUse] = inUseRecord();
      gatt.onSubscribe = (sub) {
        if (sub.characteristic == inUse) sub.send(<int>[]);
      };
      link = makeLink();
      await link.start();
      await Future<void>.delayed(quiet * 3);
      expect(gatt.reads, isEmpty);
      expect(link.weatherInUse, isNull);
    });

    test('a refused subscribe is read every so often, so a booting unit '
        'fills in', () async {
      gatt.refuseSubscribe.add(inUse);
      gatt.readValues[inUse] = <int>[]; // still on its boot screen
      link = PocketProLink(
        gatt,
        onVelocityPacket: shots.add,
        inUseQuiet: quiet,
        afterSend: Duration.zero,
        inUsePoll: quiet,
      );
      await link.start();
      expect(link.weatherInUse, isNull);

      gatt.readValues[inUse] = inUseRecord();
      await Future<void>.delayed(quiet * 4);
      expect(link.weatherInUse, isNotNull);

      link.close();
      final reads = gatt.reads.length;
      await Future<void>.delayed(quiet * 4);
      expect(gatt.reads.length, reads, reason: 'no reads after close');
    });

    test('a periodic read never queues behind one still out', () {
      // On fake time: what happens between ticks must not depend on how
      // loaded the machine running the test is.
      fakeAsync((async) {
        gatt.refuseSubscribe.add(inUse);
        gatt.readValues[inUse] = inUseRecord();
        link = PocketProLink(
          gatt,
          onVelocityPacket: shots.add,
          inUseQuiet: quiet,
          afterSend: Duration.zero,
          inUsePoll: const Duration(seconds: 10),
        );
        unawaited(link.start());
        async.flushMicrotasks();
        expect(link.isLive, isTrue);
        final gate = gatt.readGates[inUse] = Completer<void>();
        final before = gatt.reads.length;

        // The tick at 10 s reads, and the read hangs, as one that times
        // out does; the ticks at 20 and 30 s come while it is out.
        async.elapse(const Duration(seconds: 30));
        expect(gatt.reads.length, before + 1,
            reason: 'one out, ticks skipped');

        // It ends between ticks: nothing is read until the next one.
        gate.complete();
        async.flushMicrotasks();
        expect(gatt.reads.length, before + 1,
            reason: 'no read queued by the skipped ticks');
        async.elapse(const Duration(seconds: 10));
        expect(gatt.reads.length, before + 2, reason: 'reading as ever');
        link.close();
      });
    });

    test('a read answered for the old table is not applied after a change',
        () async {
      gatt.refuseSubscribe.add(inUse);
      gatt.readValues[inUse] = inUseRecord(tenthsC: 100);
      final seen = <double?>[];
      link = PocketProLink(
        gatt,
        onVelocityPacket: shots.add,
        onChanged: () => seen.add(link.weatherInUse?.temperatureC),
        inUseQuiet: quiet,
        afterSend: Duration.zero,
      );
      await link.start();

      // The read after a send is out when the table changes.
      final gate = gatt.readGates[inUse] = Completer<void>();
      final sending =
          link.sendStationWeather(const PocketProStationWeather(temperatureC: 5));
      await settle();
      seen.clear();
      gatt.readValues[inUse] = inUseRecord(tenthsC: 50);
      gatt.resets.add(null);
      await settle();
      gate.complete();
      await sending;
      await settle();

      expect(seen, isNot(contains(closeTo(10.0, 1e-9))),
          reason: "the old table's answer came back after the change");
      expect(link.weatherInUse!.temperatureC, closeTo(5.0, 1e-9));
    });

    test('a refused subscribe is read instead, and again after a send',
        () async {
      gatt.refuseSubscribe.add(inUse);
      gatt.readValues[inUse] = inUseRecord();
      link = makeLink();
      await link.start();

      expect(link.isLive, isTrue, reason: 'not fatal: shots still arrive');
      expect(gatt.reads, <String>[inUse]);
      expect(link.weatherInUse, isNotNull);

      gatt.readValues[inUse] = inUseRecord(flags: 0x83, tenthsC: 215);
      await link.sendStationWeather(
          const PocketProStationWeather(temperatureC: 21.5));
      expect(gatt.reads, <String>[inUse, inUse]);
      expect(link.weatherInUse!.temperatureC, closeTo(21.5, 1e-9));
    });
  });

  group('sending the weather', () {
    setUp(() {
      gatt = FakePocketProGatt(environmentalsTable());
    });

    test('one write per value, in order, and what landed is kept', () async {
      link = makeLink();
      await link.start();
      final sent = await link.sendStationWeather(const PocketProStationWeather(
        temperatureC: 21.44,
        humidityPercent: 56,
        stationPressureHpa: 1003.254,
      ));

      expect(gatt.writtenText, <String>['WT:21.4', 'WH:56.0', 'WP:1003.25']);
      // As they went on the wire, so the card says what the unit got.
      expect(sent!.temperatureC, 21.4);
      expect(sent.stationPressureHpa, 1003.25);
      expect(link.lastSent, same(sent));
      expect(link.lastSentAt, isNotNull);
    });

    test('a write that fails stops the send; what went before is reported',
        () async {
      link = makeLink();
      await link.start();
      gatt.failWriteAt = 1;
      final sent = await link.sendStationWeather(const PocketProStationWeather(
        temperatureC: 12,
        humidityPercent: 40,
        stationPressureHpa: 1003.2,
      ));

      expect(gatt.writtenText, <String>['WT:12.0']);
      expect(sent!.temperatureC, 12);
      expect(sent.humidityPercent, isNull);
      expect(sent.stationPressureHpa, isNull);
    });

    test('nothing that landed is null, and is not recorded', () async {
      link = makeLink();
      await link.start();
      gatt.failWriteAt = 0;
      expect(
        await link.sendStationWeather(
            const PocketProStationWeather(temperatureC: 12)),
        isNull,
      );
      expect(link.lastSent, isNull);
      expect(
        await link.sendStationWeather(
            const PocketProStationWeather(temperatureC: 99)),
        isNull,
        reason: 'out of range: nothing to send',
      );
    });

    test('what landed is still reported when the link goes mid-send',
        () async {
      link = makeLink();
      await link.start();
      gatt.onWrite = (_) => link.close();
      final sent = await link.sendStationWeather(const PocketProStationWeather(
        temperatureC: 12,
        humidityPercent: 40,
      ));

      expect(gatt.writtenText, <String>['WT:12.0']);
      expect(sent!.temperatureC, 12);
      expect(sent.humidityPercent, isNull);
    });

    test('nothing is sent once closed', () async {
      link = makeLink();
      await link.start();
      link.close();
      expect(
        await link.sendStationWeather(
            const PocketProStationWeather(temperatureC: 12)),
        isNull,
      );
      expect(gatt.writes, isEmpty);
    });
  });

  group('a stale table', () {
    setUp(() {
      gatt = FakePocketProGatt(staleTable())
        ..readValues[settings] = settingsSnapshot(air: true);
    });

    test('is known by the settings, and the weather still goes', () async {
      link = makeLink();
      await link.start();
      await settle();

      expect(link.supportsWeatherStation, isTrue);
      expect(link.supportsWeatherInUse, isFalse);
      expect(link.tableStale, isTrue);
      expect(gatt.writtenText, <String>['REDISCOVER']);

      await link.sendStationWeather(
          const PocketProStationWeather(temperatureC: 18));
      expect(gatt.writtenText, <String>['REDISCOVER', 'WT:18.0']);
    });

    test('iOS: the Service Changed that follows REDISCOVER attaches again',
        () async {
      link = makeLink();
      await link.start();
      await settle();
      final oldShots = gatt.latest(velocity);

      gatt.table = environmentalsTable();
      gatt.onSubscribe = (sub) {
        if (sub.characteristic == inUse) sub.send(inUseRecord());
      };
      gatt.resets.add(null);
      await settle();

      expect(gatt.discovers, 2);
      expect(oldShots.cancelled, isTrue);
      expect(gatt.live(velocity), hasLength(1));
      expect(link.tableStale, isFalse);
      expect(link.supportsWeatherInUse, isTrue);
      expect(link.weatherInUse, isNotNull);
      expect(link.isLive, isTrue);

      gatt.latest(velocity).send('900,0,0,0'.codeUnits);
      await settle();
      expect(shots, hasLength(1), reason: 'heard once, not twice');
      expect(gatt.writtenText, <String>['REDISCOVER'], reason: 'once only');
    });

    test('Android: the cache is cleared and the link attaches by itself',
        () async {
      gatt.canRefresh = true;
      gatt.onRefresh = () => gatt.table = environmentalsTable();
      link = makeLink();
      await link.start();
      await settle();

      expect(gatt.refreshes, 1);
      expect(gatt.discovers, 2);
      expect(link.supportsWeatherInUse, isTrue);
      expect(gatt.live(velocity), hasLength(1));
      expect(gatt.live(inUse), hasLength(1));
    });

    test('still stale after REDISCOVER: never asked again', () async {
      gatt.canRefresh = true;
      link = makeLink();
      await link.start();
      await settle();

      expect(gatt.discovers, 2, reason: 'attached again on the same table');
      expect(link.tableStale, isTrue);
      expect(gatt.writtenText, <String>['REDISCOVER']);
      expect(link.isLive, isTrue);
    });
  });

  group('the table changing under the link', () {
    setUp(() {
      gatt = FakePocketProGatt(environmentalsTable());
    });

    test('during the first attach: one more attach, one listener each',
        () async {
      gatt.subscribeGates[velocity] = Completer<void>();
      link = makeLink();
      final started = link.start();
      await settle();
      gatt.resets.add(null);
      gatt.subscribeGates.remove(velocity)!.complete();
      await started;
      await settle();

      expect(gatt.discovers, 2);
      expect(gatt.live(velocity), hasLength(1));
      expect(gatt.live(inUse), hasLength(1));
      expect(link.isLive, isTrue);
    });

    test('during the settings read: what was subscribed is let go',
        () async {
      gatt = FakePocketProGatt(staleTable())
        ..readValues[settings] = settingsSnapshot(air: false)
        ..readGates[settings] = Completer<void>();
      link = makeLink();
      final gate = gatt.readGates[settings]!;
      final started = link.start();
      await settle();
      expect(gatt.live(velocity), hasLength(1));
      gatt.resets.add(null);
      gate.complete();
      await started;
      await settle();

      expect(gatt.discovers, 2);
      expect(gatt.live(velocity), hasLength(1), reason: 'not one per attach');
      expect(link.isLive, isTrue);
    });

    test('a failure the change caused is tried once more', () async {
      gatt.discoverGate = Completer<void>();
      gatt.discoverError = StateError('handles moved');
      link = makeLink();
      final started = link.start();
      await settle();
      gatt.resets.add(null);
      gatt.discoverGate!.complete();
      gatt.discoverGate = null;
      await started;

      expect(link.isLive, isTrue);
      expect(gatt.discovers, 2);
    });

    test('a failure without a change is the first attach\'s', () async {
      gatt.discoverError = StateError('gone');
      link = makeLink();
      await expectLater(link.start(), throwsStateError);
    });

    test('the weather the unit used is dropped until it says again',
        () async {
      gatt.onSubscribe = (sub) {
        if (sub.characteristic == inUse && gatt.discovers == 1) {
          sub.send(inUseRecord());
        }
      };
      link = makeLink();
      await link.start();
      await settle();
      expect(link.weatherInUse, isNotNull);

      gatt.resets.add(null);
      await settle();
      expect(link.weatherInUse, isNull);
      expect(gatt.discovers, 2);
    });

    test('one change past the cap: the link gives up, it does not linger',
        () async {
      link = makeLink();
      await link.start();
      for (var i = 0; i < PocketProLink.maxTableChanges; i++) {
        gatt.resets.add(null);
        await settle();
      }
      expect(gatt.discovers, 1 + PocketProLink.maxTableChanges);
      expect(link.isLive, isTrue);
      expect(failures, isEmpty);

      // The platform has thrown this table away: nothing would arrive on
      // it any more.
      gatt.resets.add(null);
      await settle();
      expect(gatt.discovers, 1 + PocketProLink.maxTableChanges);
      expect(failures, hasLength(1));
      expect(link.isLive, isFalse);
      expect(gatt.live(velocity), isEmpty);
    });

    test('attaching again failing is reported, not thrown', () async {
      link = makeLink();
      await link.start();
      gatt.table = <String, Set<String>>{};
      gatt.resets.add(null);
      await settle();

      expect(failures, hasLength(1));
      expect(link.isLive, isFalse);
    });
  });

  test('close lets go of every subscription and says nothing after',
      () async {
    gatt = FakePocketProGatt(environmentalsTable())
      ..readValues[inUse] = inUseRecord();
    link = makeLink();
    await link.start();
    link.close();
    final before = changes;
    await Future<void>.delayed(quiet * 3);

    expect(gatt.live(velocity), isEmpty);
    expect(gatt.live(inUse), isEmpty);
    expect(gatt.reads, isEmpty, reason: 'the quiet read was called off');
    expect(changes, before);
    expect(link.weatherInUse, isNull);
  });
}
