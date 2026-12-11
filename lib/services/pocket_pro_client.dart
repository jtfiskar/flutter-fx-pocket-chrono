import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import 'pocket_pro_gatt.dart';
import 'pocket_pro_link.dart';
import 'pocket_pro_weather.dart';
import 'reconnect_backoff.dart';

/// One velocity reading parsed from a Pocket Pro VRS NOTIFY packet.
///
/// Firmware emits ASCII strings like `"3200.5,1.5,0.013,1"` =
/// `fps,angle,bc,bc_type`. Optional trailing null byte / whitespace is
/// tolerated by the parser. Mirrors the reference client in
/// `~/flutter/FXPocketFlutter/lib/services/pocket_pro_client.dart`.
@immutable
class PocketProVelocity {
  final double velocityFps;
  final double angle;

  /// BC and the firmware's drag-model enum, both PARSED BUT UNUSED —
  /// Chrono Lite only displays velocity/energy. Kept because the packet
  /// carries them and dropping fields at the parse layer makes the next
  /// person re-derive the format.
  ///
  /// If anything ever does consume [bcType]: the firmware enum is
  /// `0 = NONE, 1 = G1, 2 = G7, 3 = RA4, 4 = GA` (`session_sender.c`).
  final double bc;
  final int bcType;

  const PocketProVelocity({
    required this.velocityFps,
    required this.angle,
    required this.bc,
    required this.bcType,
  });

  /// Parse a raw VRS NOTIFY payload. Returns null on malformed input
  /// (never throws — bad packets shouldn't crash the app).
  static PocketProVelocity? tryParse(List<int> bytes) {
    if (bytes.isEmpty) return null;
    var end = bytes.length;
    while (end > 0 && bytes[end - 1] == 0) {
      end--;
    }
    if (end == 0) return null;
    String text;
    try {
      text = utf8.decode(bytes.sublist(0, end));
    } catch (_) {
      return null;
    }
    return tryParseString(text);
  }

  static PocketProVelocity? tryParseString(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return null;
    final parts = trimmed.split(',');
    if (parts.length < 4) return null;
    final fps = double.tryParse(parts[0].trim());
    final angle = double.tryParse(parts[1].trim());
    final bc = double.tryParse(parts[2].trim());
    final type = int.tryParse(parts[3].trim());
    if (fps == null || angle == null || bc == null || type == null) {
      return null;
    }
    // Semantic sanity: `double.tryParse` happily accepts "NaN",
    // "Infinity", "-5" and "0" — a corrupt / partial packet must not
    // reach the shot pipeline as a muzzle velocity. A real chronograph
    // reading is a finite, positive, plausible fps (fastest small-arms
    // projectiles are well under 5000 fps; 10000 is a generous garbage
    // ceiling). Angle / BC must be finite; BC can't be negative.
    if (!fps.isFinite || fps <= 0 || fps > 10000) return null;
    if (!angle.isFinite) return null;
    if (!bc.isFinite || bc < 0) return null;
    return PocketProVelocity(
      velocityFps: fps,
      angle: angle,
      bc: bc,
      bcType: type,
    );
  }
}

/// Owns the GATT connection to a single FX Pocket Pro chronograph and
/// re-emits parsed shot data, and on environmentals firmware the air the
/// unit uses.
///
/// Pocket Pro is connection-oriented (unlike V2/D1 which broadcast). This
/// class owns the platform connection; what happens on it (discovery, the
/// subscriptions, the weather) is a [PocketProLink], one per connection.
class PocketProClient {
  /// Velocity Radar Service UUID — also advertised so the scanner can
  /// recognize the device before connecting.
  static final Guid serviceUuid = Guid(PocketProVrs.serviceUuid);

  /// Velocity NOTIFY characteristic — ASCII "fps,angle,bc,bc_type".
  static final Guid velocityCharUuid = Guid(PocketProVrs.velocityCharUuid);

  /// Command WRITE characteristic. Carries the weather the phone sends
  /// (`WT:` `WH:` `WP:`) and `REDISCOVER`.
  static final Guid commandCharUuid = Guid(PocketProVrs.commandCharUuid);

  BluetoothDevice? _device;
  PocketProLink? _link;
  StreamSubscription<BluetoothConnectionState>? _connectionSub;
  bool _connecting = false;

  final ReconnectBackoff _backoff = ReconnectBackoff();

  /// A disconnect still waiting on the platform, if any, and a count of
  /// disconnects begun: a connect that waited out one can tell whether
  /// another came meanwhile.
  Future<void>? _disconnecting;
  int _disconnects = 0;

  /// Runs while the current link is up, and ends its device's run of
  /// failures once it has been up for [ReconnectBackoff.healthy].
  Timer? _healthyTimer;

  final StreamController<PocketProVelocity> _velocityController =
      StreamController.broadcast();
  final StreamController<BluetoothConnectionState> _connectionStateController =
      StreamController.broadcast();
  final StreamController<void> _airController = StreamController.broadcast();

  Stream<PocketProVelocity> get velocityStream => _velocityController.stream;
  Stream<BluetoothConnectionState> get connectionStateStream =>
      _connectionStateController.stream;

  /// Fires whenever one of the air getters below may have changed: a new
  /// record from the unit, a send, a link attached or gone.
  Stream<void> get airChanges => _airController.stream;

  bool get isConnected => _device != null && _device!.isConnected;

  /// True while [connect] is in flight — the GATT link is being
  /// established but isn't usable yet.
  bool get isConnecting => _connecting;

  String? get remoteId => _device?.remoteId.str;

  /// Whether the connected unit takes the phone's weather (environmentals
  /// firmware). See [PocketProLink.supportsWeatherStation].
  bool get supportsWeatherStation => _link?.supportsWeatherStation ?? false;

  /// Whether this phone sees what the unit uses for the air.
  bool get supportsWeatherInUse => _link?.supportsWeatherInUse ?? false;

  /// Environmentals firmware whose Environment service this phone cannot
  /// see. See [PocketProLink.tableStale].
  bool get tableStale => _link?.tableStale ?? false;

  /// What the unit uses for the air now, or null.
  PocketProWeatherInUse? get weatherInUse => _link?.weatherInUse;

  /// What the last send on this connection put in the unit, and when.
  PocketProStationWeather? get lastSentWeather => _link?.lastSent;
  DateTime? get lastSentWeatherAt => _link?.lastSentAt;

  /// Whether to connect to [remoteId] by itself, at its next
  /// advertisement. False for a while after its link failed (see
  /// [ReconnectBackoff]); the shooter picking it connects regardless.
  bool mayAutoConnect(String remoteId) => _backoff.mayConnect(remoteId);

  /// The shooter picked a device: connect now, whatever failed before.
  void clearReconnectBackoff() => _backoff.clear();

  /// Send [weather] to the unit. What landed, or null when nothing did.
  /// See [PocketProLink.sendStationWeather].
  Future<PocketProStationWeather?> sendStationWeather(
    PocketProStationWeather weather,
  ) async {
    final PocketProLink? link = _link;
    if (link == null) return null;
    return link.sendStationWeather(weather);
  }

  /// Connect to the given device, discover the VRS service, and
  /// subscribe to velocity notifications. No-op if already connected
  /// to the same device; releases the previous link first if connected
  /// to a different one.
  Future<void> connect(BluetoothDevice device) async {
    if (_connecting) {
      // Repeat scan results would otherwise spawn overlapping connects
      // that disconnect each other mid-setup.
      return;
    }
    if (_device?.remoteId == device.remoteId && _device!.isConnected) {
      return;
    }
    if (_device != null) {
      await disconnect();
    }
    // One the owner began without waiting for it. Until the platform has
    // let go, the old link's last events reach a new listener on the same
    // device (a replayed `connected`, then the drop that was asked for),
    // which would take that drop for its own setup failing.
    final pending = _disconnecting;
    if (pending != null) {
      final disconnects = _disconnects;
      await pending;
      // Called off meanwhile, or another connect got in first.
      if (disconnects != _disconnects || _connecting || _device != null) {
        return;
      }
    }
    _device = device;
    _connecting = true;
    try {
      await _doConnect(device);
    } finally {
      _connecting = false;
    }
  }

  Future<void> _doConnect(BluetoothDevice device) async {
    final String id = device.remoteId.str;
    // This connection's failure, counted toward the reconnect pause
    // once. Not when the attempt was called off: [disconnect] lets go of
    // [_device] before anything else, which is how a setup still under
    // way tells being called off from the unit dropping the connection.
    var counted = false;
    void countFailure() {
      if (counted || !identical(_device, device)) return;
      counted = true;
      _healthyTimer?.cancel();
      _healthyTimer = null;
      _backoff.failed(id);
    }

    // Set up: the link is live. A drop before then is a failed setup.
    var setUp = false;

    // BluetoothDevice.connectionState replays its current value on
    // subscribe, which is `disconnected` before connect() completes. Only
    // a drop after `connected` ends the link.
    var everConnected = false;
    _connectionSub = device.connectionState.listen((state) {
      if (state == BluetoothConnectionState.connected) {
        everConnected = true;
      } else if (state == BluetoothConnectionState.disconnected &&
          everConnected) {
        // Dropped before it was set up, wherever setup had got to (on
        // Android that can be inside device.connect() itself, which asks
        // for a larger MTU once connected): counted as a failed setup.
        if (!setUp) countFailure();
        // Gone, so is everything that rode on it: the weather the unit
        // used, and what this phone last sent it.
        _dropLink();
      }
      _connectionStateController.add(state);
    });

    // flutter_blue_plus throws on platforms that don't support GATT
    // (e.g. macOS without entitlements) — let it bubble up, but release
    // the connection-state listener and _device first so a failed
    // attempt doesn't leave a half-tracked handle behind.
    try {
      await device.connect(autoConnect: false);
    } catch (_) {
      await disconnect();
      rethrow;
    }

    // From here on, any failure leaves a half-set-up GATT link. We must
    // release it before rethrowing, otherwise [isConnected] stays true
    // and external retry logic thinks we're already connected.
    try {
      // CoreBluetooth quirk: device.connect() can resolve before
      // CBPeripheral.state has fully transitioned to .connected.
      // Without waiting, discoverServices / setNotifyValue
      // intermittently throw "device is disconnected" right after a
      // tap or auto-reconnect. Wait for the platform-confirmed
      // connected state with a generous timeout.
      if (!device.isConnected) {
        await device.connectionState
            .firstWhere((s) => s == BluetoothConnectionState.connected)
            .timeout(const Duration(seconds: 8));
      }
      late final PocketProLink link;
      link = PocketProLink(
        FbpPocketProGatt(device),
        onVelocityPacket: _onVelocityPacket,
        onChanged: () {
          if (identical(_link, link) && !_airController.isClosed) {
            _airController.add(null);
          }
        },
        onFailed: (_) {
          // No shots arrive on this link any more. Drop the platform link
          // and keep listening to it: the drop reaches the owner like any
          // other, and its reconnect starts clean, once the backoff says
          // so.
          if (!identical(_link, link)) return;
          countFailure();
          unawaited(_disconnectQuietly(device));
        },
      );
      _link = link;
      try {
        await link.start();
      } on StateError {
        // Not a Pocket Pro: the owner forgets the device rather than
        // trying it again, so there is nothing to wait for.
        rethrow;
      } catch (_) {
        // Connected, then could not attach, or the unit dropped the
        // connection while it did. Counted like a link that failed: a
        // unit that does this every time must not be connected to at
        // every advertisement.
        countFailure();
        rethrow;
      }
      if (link.isClosed) {
        // Let go of before it was up, without an error: the unit dropped
        // the connection during setup (the drop reaches the owner like any
        // other), or the link failed and has said so.
        countFailure();
      } else if (identical(_link, link)) {
        setUp = true;
        _healthyTimer?.cancel();
        _healthyTimer =
            Timer(ReconnectBackoff.healthy, () => _backoff.recovered(id));
      }
    } catch (e) {
      debugPrint(
        'PocketProClient: post-connect setup failed, '
        'releasing GATT link: $e',
      );
      await disconnect();
      rethrow;
    }
  }

  void _onVelocityPacket(List<int> bytes) {
    final velocity = PocketProVelocity.tryParse(bytes);
    if (velocity != null) {
      _velocityController.add(velocity);
    } else {
      debugPrint('PocketProClient: malformed VRS payload: $bytes');
    }
  }

  void _dropLink() {
    // Down before it had been up a minute: not over yet.
    _healthyTimer?.cancel();
    _healthyTimer = null;
    final link = _link;
    if (link == null) return;
    _link = null;
    link.close();
    if (!_airController.isClosed) _airController.add(null);
  }

  static Future<void> _disconnectQuietly(BluetoothDevice device) async {
    try {
      await device.disconnect();
    } catch (e) {
      debugPrint('PocketProClient: disconnect error (ignored): $e');
    }
  }

  /// Tear down the link and disconnect the GATT connection.
  /// Safe to call repeatedly; safe to call when not connected.
  Future<void> disconnect() async {
    // Snapshot _connecting before clearing — if the user disconnects
    // during an in-flight connect, we need to bypass FBP's default
    // disconnect queue which would otherwise wait behind the ongoing
    // connect for up to its 35 s timeout.
    final wasConnecting = _connecting;
    _connecting = false;
    _disconnects++;
    // Before anything that waits: a setup still under way reads this as
    // called off, not failed (see _doConnect), and a connect made while
    // this waits installs its own handles, which are not this one's to
    // clear; it waits for this one to finish ([_disconnecting]) first.
    final device = _device;
    _device = null;
    final connectionSub = _connectionSub;
    _connectionSub = null;
    _dropLink();
    final done = () async {
      await connectionSub?.cancel();
      if (device == null) return;
      try {
        await device.disconnect(queue: !wasConnecting);
      } catch (e) {
        debugPrint('PocketProClient: disconnect error (ignored): $e');
      }
    }();
    _disconnecting = done;
    await done;
    if (identical(_disconnecting, done)) _disconnecting = null;
  }

  /// Release all resources. Call from the owning widget's `dispose`.
  Future<void> dispose() async {
    await disconnect();
    await _velocityController.close();
    await _connectionStateController.close();
    await _airController.close();
  }
}
