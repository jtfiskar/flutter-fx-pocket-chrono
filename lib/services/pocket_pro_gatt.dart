import 'dart:async';
import 'dart:io';

import 'package:flutter_blue_plus/flutter_blue_plus.dart';

/// The GATT operations a [PocketProLink] needs from a connected unit, by
/// service and characteristic UUID (lowercase, 128-bit).
///
/// [FbpPocketProGatt] is the real one. The link's behaviour (attaching
/// again when the unit's table changes, the weather-in-use subscription and
/// its fallbacks, REDISCOVER) is tested against a fake of this.
abstract class PocketProGatt {
  /// Discover the unit's services: service UUID → its characteristic UUIDs.
  /// Every other call here works on what the last discover found.
  Future<Map<String, Set<String>>> discover();

  /// Turn notifications on and return what the characteristic sends.
  ///
  /// **Nothing is lost between the subscribe and the first listen**: what
  /// arrives meanwhile is held for the listener. Cancelling the
  /// subscription to the stream lets go of the platform's.
  Future<Stream<List<int>>> subscribe(String service, String characteristic);

  Future<List<int>> read(String service, String characteristic);

  /// A write with response.
  Future<void> write(String service, String characteristic, List<int> value);

  /// The unit said its attribute table changed (Service Changed). Every
  /// characteristic may have moved: discover again before using any.
  Stream<void> get servicesReset;

  /// Make the platform forget the table it holds for this unit, so the next
  /// [discover] reads it from the unit. True when that was done: only
  /// Android can be asked.
  Future<bool> refreshCache();
}

/// [PocketProGatt] on flutter_blue_plus, for a device that is connected.
class FbpPocketProGatt implements PocketProGatt {
  FbpPocketProGatt(this._device);

  final BluetoothDevice _device;
  final Map<String, BluetoothCharacteristic> _chars =
      <String, BluetoothCharacteristic>{};

  static String _key(String service, String characteristic) =>
      '${service.toLowerCase()}|${characteristic.toLowerCase()}';

  BluetoothCharacteristic _need(String service, String characteristic) {
    final BluetoothCharacteristic? c = _chars[_key(service, characteristic)];
    if (c == null) {
      throw StateError('no characteristic $characteristic on $service');
    }
    return c;
  }

  @override
  Future<Map<String, Set<String>>> discover() async {
    final List<BluetoothService> services = await _device.discoverServices();
    final Map<String, Set<String>> found = <String, Set<String>>{};
    _chars.clear();
    for (final BluetoothService s in services) {
      final String su = s.uuid.str128.toLowerCase();
      final Set<String> cs = found.putIfAbsent(su, () => <String>{});
      for (final BluetoothCharacteristic c in s.characteristics) {
        final String cu = c.uuid.str128.toLowerCase();
        cs.add(cu);
        _chars[_key(su, cu)] = c;
      }
    }
    return found;
  }

  @override
  Future<Stream<List<int>>> subscribe(
    String service,
    String characteristic,
  ) async {
    final BluetoothCharacteristic c = _need(service, characteristic);
    // `onValueReceived`, not `lastValueStream`: the latter replays the value
    // already held, which on the velocity characteristic would deliver the
    // previous shot again on every resubscribe.
    //
    // Listened to BEFORE the CCCD write and buffered: a unit that notifies
    // the moment notifications are on (the weather-in-use record does
    // exactly that) would otherwise notify into nothing.
    final StreamController<List<int>> out = StreamController<List<int>>();
    final StreamSubscription<List<int>> src =
        c.onValueReceived.listen(out.add, onError: out.addError);
    out.onCancel = src.cancel;
    try {
      await c.setNotifyValue(true);
    } catch (_) {
      await src.cancel();
      // Not awaited: a controller nobody listened to never finishes
      // closing.
      unawaited(out.close());
      rethrow;
    }
    return out.stream;
  }

  @override
  Future<List<int>> read(String service, String characteristic) =>
      _need(service, characteristic).read();

  @override
  Future<void> write(String service, String characteristic, List<int> value) =>
      _need(service, characteristic).write(value);

  // iOS: didModifyServices. Android: flutter_blue_plus subscribes to the
  // Service Changed characteristic itself during discovery, and passes it on
  // only where the Android stack does.
  @override
  Stream<void> get servicesReset => _device.onServicesReset;

  @override
  Future<bool> refreshCache() async {
    // iOS has no such call: it keeps a bonded unit's table and drops it on
    // the unit's Service Changed.
    if (!Platform.isAndroid) return false;
    try {
      await _device.clearGattCache();
      // The refresh is queued in the stack, not done when the call returns;
      // a discover issued at once can still be answered from the old table.
      await Future<void>.delayed(const Duration(milliseconds: 300));
      return true;
    } catch (_) {
      // Not connected, or a vendor build without the hidden refresh method.
      return false;
    }
  }
}
