import 'dart:async';

import 'package:chrono_lite/services/pocket_pro_gatt.dart';
import 'package:chrono_lite/services/pocket_pro_link.dart';
import 'package:chrono_lite/services/pocket_pro_weather.dart';

const String vrs = PocketProVrs.serviceUuid;
const String velocity = PocketProVrs.velocityCharUuid;
const String command = PocketProVrs.commandCharUuid;
const String settings = PocketProEnvironment.settingsCharUuid;
const String environment = PocketProEnvironment.serviceUuid;
const String inUse = PocketProEnvironment.weatherInUseCharUuid;

/// The table of a unit on environmentals firmware, as a phone that read it
/// fresh sees it.
Map<String, Set<String>> environmentalsTable() => <String, Set<String>>{
      vrs: <String>{velocity, command, settings},
      environment: <String>{inUse},
    };

/// The same unit through a phone that cached its table under older
/// firmware: no Environment service.
Map<String, Set<String>> staleTable() => <String, Set<String>>{
      vrs: <String>{velocity, command, settings},
    };

/// A settings snapshot. [air] lists the pressure and humidity sources, as
/// environmentals firmware does.
List<int> settingsSnapshot({required bool air}) => <int>[
      1, 0, 0, air ? 3 : 1, //
      0x04, 1, 0,
      if (air) ...<int>[0x15, 1, 0, 0x16, 1, 0],
    ];

/// A weather-in-use record: estimate, on-board, on-board unless [flags]
/// says otherwise.
List<int> inUseRecord({int flags = 0x81, int tenthsC = 240}) => <int>[
      1,
      flags,
      tenthsC & 0xFF,
      (tenthsC >> 8) & 0xFF,
      0x30, 0x02, // 56.0 %
      0x30, 0x27, // 1003.2 hPa
    ];

/// One subscription the link holds.
class FakeSubscription {
  FakeSubscription(this.characteristic);

  final String characteristic;
  final StreamController<List<int>> controller =
      StreamController<List<int>>();
  bool cancelled = false;

  bool get listened => controller.hasListener;

  void send(List<int> value) => controller.add(value);
}

/// A [PocketProGatt] that records what the link does with it.
class FakePocketProGatt implements PocketProGatt {
  FakePocketProGatt(this.table);

  /// What the next [discover] finds.
  Map<String, Set<String>> table;

  int discovers = 0;

  /// Held open while set: the discover waits on it.
  Completer<void>? discoverGate;

  /// Thrown by the next discover, then cleared.
  Object? discoverError;

  final List<FakeSubscription> subscriptions = <FakeSubscription>[];

  /// Characteristics whose subscribe the unit refuses.
  final Set<String> refuseSubscribe = <String>{};

  /// Characteristics whose subscribe waits on a gate.
  final Map<String, Completer<void>> subscribeGates =
      <String, Completer<void>>{};

  /// Called as a subscription is made, as a unit that notifies the moment
  /// notifications are on would.
  void Function(FakeSubscription sub)? onSubscribe;

  final Map<String, List<int>> readValues = <String, List<int>>{};
  final List<String> reads = <String>[];

  /// Characteristics whose next read waits on a gate. Used once.
  final Map<String, Completer<void>> readGates = <String, Completer<void>>{};

  final List<List<int>> writes = <List<int>>[];

  /// The 0-based index of the write that fails, or null for none.
  int? failWriteAt;

  /// Called after each write lands.
  void Function(List<int> value)? onWrite;

  final StreamController<void> resets = StreamController<void>.broadcast();

  /// Whether [refreshCache] can clear the platform's copy (Android).
  bool canRefresh = false;
  int refreshes = 0;

  /// Called when the platform's copy is cleared: the next discover reads
  /// the unit, so this is where the table the unit really has comes in.
  void Function()? onRefresh;

  /// Subscriptions to [characteristic] still listened to.
  List<FakeSubscription> live(String characteristic) => subscriptions
      .where((s) => s.characteristic == characteristic && s.listened)
      .toList();

  FakeSubscription latest(String characteristic) =>
      subscriptions.lastWhere((s) => s.characteristic == characteristic);

  List<String> get writtenText =>
      writes.map((w) => String.fromCharCodes(w)).toList();

  @override
  Future<Map<String, Set<String>>> discover() async {
    discovers++;
    final gate = discoverGate;
    if (gate != null) await gate.future;
    final error = discoverError;
    if (error != null) {
      discoverError = null;
      throw error;
    }
    return <String, Set<String>>{
      for (final e in table.entries) e.key: Set<String>.of(e.value),
    };
  }

  @override
  Future<Stream<List<int>>> subscribe(
    String service,
    String characteristic,
  ) async {
    final gate = subscribeGates[characteristic];
    if (gate != null) await gate.future;
    if (refuseSubscribe.contains(characteristic)) {
      throw StateError('subscribe refused');
    }
    final sub = FakeSubscription(characteristic);
    sub.controller.onCancel = () => sub.cancelled = true;
    subscriptions.add(sub);
    onSubscribe?.call(sub);
    return sub.controller.stream;
  }

  @override
  Future<List<int>> read(String service, String characteristic) async {
    reads.add(characteristic);
    // The unit answers with what it had when the read went out, however
    // long the answer takes to come back.
    final v = readValues[characteristic];
    final gate = readGates.remove(characteristic);
    if (gate != null) await gate.future;
    if (v == null) throw StateError('read refused');
    return List<int>.of(v);
  }

  @override
  Future<void> write(
    String service,
    String characteristic,
    List<int> value,
  ) async {
    if (characteristic != command) {
      throw StateError('only the command characteristic is written');
    }
    if (failWriteAt == writes.length) throw StateError('write refused');
    writes.add(List<int>.of(value));
    onWrite?.call(value);
  }

  @override
  Stream<void> get servicesReset => resets.stream;

  @override
  Future<bool> refreshCache() async {
    refreshes++;
    if (canRefresh) onRefresh?.call();
    return canRefresh;
  }
}
