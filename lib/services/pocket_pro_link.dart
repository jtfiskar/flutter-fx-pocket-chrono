import 'dart:async';

import 'package:flutter/foundation.dart';

import 'pocket_pro_gatt.dart';
import 'pocket_pro_weather.dart';

/// UUIDs on the Pocket Pro's Velocity Radar Service (VRS).
abstract final class PocketProVrs {
  /// Also advertised, so the scanner can recognise the unit before
  /// connecting.
  static const String serviceUuid = '5445883a-3cab-42e5-b625-ca4e243f5a2c';

  /// NOTIFY. ASCII `fps,angle,bc,bc_type`, NUL-terminated. One notification
  /// is one shot.
  static const String velocityCharUuid =
      '5445883a-3cab-42e5-b625-ca4e243f5a2d';

  /// WRITE (with response). ASCII commands; this app sends `WT:` `WH:` `WP:`
  /// and `REDISCOVER` (see `pocket_pro_weather.dart`).
  static const String commandCharUuid =
      '5445883a-3cab-42e5-b625-ca4e243f5a2e';
}

/// One connection to a Pocket Pro, from the moment the platform says it is
/// connected: discovering, the shot subscription, and the environmentals
/// (the air the unit uses, and the weather the phone sends it).
///
/// A new one for every connection; [close] it when the link goes.
///
/// ## The unit's table can change under a live link
///
/// A unit tells a bonded phone when its attribute table changed (Service
/// Changed): after a firmware update, and when asked with REDISCOVER. Every
/// handle may have moved, so the link lets go of what it subscribed and
/// attaches again, as on a fresh connection, without dropping it. At most
/// [maxTableChanges] times per connection, so a peer that announced a change
/// on every discovery cannot keep the radio busy with that instead of shots.
class PocketProLink {
  PocketProLink(
    this._gatt, {
    required this.onVelocityPacket,
    this.onChanged,
    this.onFailed,
    Duration inUseQuiet = inUseQuietBeforeRead,
    Duration afterSend = afterSendBeforeRead,
    Duration inUsePoll = inUsePollEvery,
  })  : _inUseQuiet = inUseQuiet,
        _afterSend = afterSend,
        _inUsePoll = inUsePoll;

  final PocketProGatt _gatt;

  /// Each velocity notification, as it came.
  final void Function(List<int> bytes) onVelocityPacket;

  /// Something the getters below report changed.
  final VoidCallback? onChanged;

  /// The link can no longer deliver shots: attaching again after a table
  /// change failed, or the unit changed its table more often than
  /// [maxTableChanges]. The link has closed itself; the owner should drop
  /// the connection, and the next one starts clean. Never called for the
  /// first attach: [start] throws instead.
  final void Function(Object error)? onFailed;

  /// How many of the unit's table changes one connection acts on. One
  /// more and the link gives up, rather than stay on a table the platform
  /// has thrown away, where nothing arrives any more.
  static const int maxTableChanges = 3;

  /// How long a subscribe waits for the unit's own weather-in-use record
  /// before reading it. See [_readWeatherInUseIfSilent].
  static const Duration inUseQuietBeforeRead = Duration(seconds: 3);

  /// How long after a send the record is read, where it is read rather than
  /// notified. The unit takes a value within about 50 ms of it arriving.
  static const Duration afterSendBeforeRead = Duration(milliseconds: 150);

  /// How often the record is read where the unit refused notifications, so
  /// the card still follows the estimate as the case warms, and fills in
  /// once a unit that was still booting has a record.
  static const Duration inUsePollEvery = Duration(seconds: 10);

  final Duration _inUseQuiet;
  final Duration _afterSend;
  final Duration _inUsePoll;

  bool _closed = false;
  bool _live = false;
  bool _attaching = false;
  bool _reattachWanted = false;

  /// Set when the unit says its table changed during an attach, so that
  /// attach does not go live on the table it read before.
  bool _tableChanged = false;
  int _tableChanges = 0;

  /// REDISCOVER goes once per connection, as the firmware asks. A table
  /// still stale after it stays so for this connection.
  bool _rediscoverSent = false;

  Set<String> _vrsChars = const <String>{};
  Set<String> _environmentChars = const <String>{};

  /// Whether the unit's settings list the pressure and humidity sources,
  /// as last read. **The other way to know environmentals firmware**: a
  /// phone with a stale table does not see the Environment service, but
  /// reads the settings, which never moved, and the unit takes `WT:` `WH:`
  /// `WP:` whatever the phone can see.
  bool _airSettings = false;

  StreamSubscription<void>? _resetSub;
  StreamSubscription<List<int>>? _velocitySub;
  StreamSubscription<List<int>>? _inUseSub;

  PocketProWeatherInUse? _inUse;

  /// The bytes of [_inUse], to tell a repeat from a new record.
  List<int>? _inUseRaw;

  /// Records heard on the subscription, so a read after a subscribe can
  /// tell whether one arrived meanwhile.
  int _inUseHeard = 0;
  Timer? _inUseQuietTimer;

  /// Notifications for the weather in use were refused on this link, so
  /// the record is read instead: now, every [inUsePollEvery], and after
  /// every send.
  bool _inUsePolled = false;
  Timer? _inUsePollTimer;
  bool _inUsePolling = false;

  /// A read after a send was asked for while another read was out, which
  /// may have been answered before the send landed: once it ends, read
  /// again. Never set by the periodic read, which skips a tick instead: a
  /// unit whose reads time out would otherwise have one pending for good,
  /// holding every other operation behind it.
  bool _inUsePollAgain = false;

  /// Bumped whenever what the link knew of the unit's air is dropped: a
  /// read that started before then answers for a table that is gone, and
  /// is not applied.
  int _inUseGeneration = 0;

  PocketProStationWeather? _lastSent;
  DateTime? _lastSentAt;

  /// Discovered and subscribed: shots are arriving.
  bool get isLive => _live;

  /// Whether this phone sees the unit's record of the air it uses.
  bool get supportsWeatherInUse => _environmentChars
      .contains(PocketProEnvironment.weatherInUseCharUuid);

  /// Whether the unit takes the phone's weather (environmentals firmware):
  /// this phone sees the Environment service, or the unit's settings list
  /// the pressure and humidity sources.
  bool get supportsWeatherStation =>
      _vrsChars.contains(PocketProVrs.commandCharUuid) &&
      (supportsWeatherInUse || _airSettings);

  /// Environmentals firmware whose Environment service this phone cannot
  /// see: it cached the unit's table under older firmware. Sending still
  /// works; seeing what the unit uses needs the phone to read the table
  /// again, which REDISCOVER asks for once. Still true after that, only
  /// forgetting the unit in the phone's Bluetooth settings clears it.
  bool get tableStale => _airSettings && !supportsWeatherInUse;

  /// What the unit uses for the air now, as it last said, or null: before
  /// the first record, while the unit has none yet, and while the link
  /// attaches again.
  PocketProWeatherInUse? get weatherInUse => _inUse;

  /// What the last send on this connection put in the unit, and when.
  /// Kept no longer than the connection: a unit switched off in between
  /// has forgotten it.
  PocketProStationWeather? get lastSent => _lastSent;
  DateTime? get lastSentAt => _lastSentAt;

  /// Closed: by [close], or by a failure reported to [onFailed].
  bool get isClosed => _closed;

  /// Attach for the first time. Throws [StateError] for a device that is
  /// not a Pocket Pro (no VRS service, or no velocity characteristic), and
  /// whatever the platform threw for anything else.
  Future<void> start() async {
    _resetSub = _gatt.servicesReset.listen((_) => _onServicesReset());
    await _attach();
  }

  /// Let go of everything. The platform link is the owner's to drop.
  void close() {
    if (_closed) return;
    _closed = true;
    _live = false;
    _stopInUseQuiet();
    _inUsePollTimer?.cancel();
    _inUsePollTimer = null;
    unawaited(_resetSub?.cancel());
    _resetSub = null;
    unawaited(_velocitySub?.cancel());
    _velocitySub = null;
    unawaited(_inUseSub?.cancel());
    _inUseSub = null;
    _inUse = null;
    _inUseRaw = null;
  }

  /// **Single-flight.** A table change during an attach is answered by
  /// that attach running again once it ends, never by a second one beside
  /// it.
  Future<void> _attach() async {
    if (_attaching) {
      _reattachWanted = true;
      return;
    }
    _attaching = true;
    try {
      do {
        _reattachWanted = false;
        _tableChanged = false;
        try {
          await _attachOnce();
        } catch (_) {
          // What failed may be what moved: once more, on the new table. A
          // failure without a table change is the link's to report.
          if (_closed || !_tableChanged) rethrow;
          _reattachWanted = true;
        }
      } while (_reattachWanted && !_closed);
    } finally {
      _attaching = false;
    }
  }

  Future<void> _attachOnce() async {
    final Map<String, Set<String>> found = await _gatt.discover();
    if (_closed) return;
    final Set<String>? vrs = found[PocketProVrs.serviceUuid];
    if (vrs == null) {
      throw StateError('Pocket Pro VRS service not found');
    }
    if (!vrs.contains(PocketProVrs.velocityCharUuid)) {
      throw StateError('Pocket Pro velocity characteristic not found');
    }
    _vrsChars = Set<String>.unmodifiable(vrs);
    _environmentChars = Set<String>.unmodifiable(
      found[PocketProEnvironment.serviceUuid] ?? const <String>{},
    );

    final Stream<List<int>> shots = await _gatt.subscribe(
      PocketProVrs.serviceUuid,
      PocketProVrs.velocityCharUuid,
    );
    // Closed, or the table changed, while the subscribe was out: what it
    // returned is let go here, because the cancellations that ran then did
    // not include it.
    if (_closed || _tableChanged) {
      await shots.listen(null).cancel();
      return;
    }
    unawaited(_velocitySub?.cancel());
    _velocitySub = shots.listen(onVelocityPacket);

    if (supportsWeatherInUse) {
      await _subscribeWeatherInUse();
    } else if (_vrsChars.contains(PocketProEnvironment.settingsCharUuid)) {
      // No Environment service: older firmware, or a stale table. The
      // settings tell those apart.
      await _readAirSettings();
    }

    if (_closed) return;
    if (_tableChanged) {
      // The notice cancelled what existed when it came; anything this
      // attach subscribed after it is let go now, or it would hear each
      // shot again beside the next attach's.
      unawaited(_velocitySub?.cancel());
      _velocitySub = null;
      _dropWeatherInUse();
      return;
    }
    _live = true;
    _changed();
    if (tableStale) unawaited(_askToRediscover());
  }

  Future<void> _readAirSettings() async {
    try {
      final bool? air = PocketProEnvironment.settingsListAirSources(
        await _gatt.read(
          PocketProVrs.serviceUuid,
          PocketProEnvironment.settingsCharUuid,
        ),
      );
      if (air != null) _airSettings = air;
    } catch (_) {
      // Unread is unknown: whatever the last read said stands.
    }
  }

  /// The unit said its attribute table changed, or this link cleared the
  /// platform's copy. **Handled like a drop that kept the connection**:
  /// whatever rode on the old table is let go, and the link attaches again.
  void _onServicesReset() {
    if (_closed) return;
    if (_tableChanges >= maxTableChanges) {
      _fail(StateError('the unit changed its table more than '
          '$maxTableChanges times on one connection'));
      return;
    }
    _tableChanges++;
    _tableChanged = true;
    _live = false;
    unawaited(_velocitySub?.cancel());
    _velocitySub = null;
    _dropWeatherInUse();
    _changed();
    if (_attaching) {
      _reattachWanted = true;
      return;
    }
    _attach().catchError((Object e) {
      debugPrint('PocketProLink: attaching again failed: $e');
      _fail(e);
    });
  }

  /// Shots can no longer arrive on this link: close it, and say so.
  void _fail(Object error) {
    if (_closed) return;
    close();
    onFailed?.call(error);
  }

  /// Ask the unit to announce its whole table to this phone, once per
  /// connection, and only to a unit whose settings say it has the
  /// Environment service this phone cannot see.
  ///
  /// **After the link is live**: shots arrive on the stale table meanwhile,
  /// its handles being the ones that did not move. iOS hears the unit's
  /// Service Changed and reports it ([PocketProGatt.servicesReset]).
  /// Android's stack seldom passes it on, so the platform's copy is cleared
  /// here and the link attaches again by itself.
  Future<void> _askToRediscover() async {
    if (_rediscoverSent) return;
    _rediscoverSent = true;
    if (!await _sendCommand(PocketProEnvironment.rediscoverCommand())) return;
    if (_closed || !_live) return;
    if (await _gatt.refreshCache() && !_closed) _onServicesReset();
  }

  Future<bool> _sendCommand(List<int> value) async {
    if (_closed ||
        !_live ||
        !_vrsChars.contains(PocketProVrs.commandCharUuid)) {
      return false;
    }
    try {
      await _gatt.write(
        PocketProVrs.serviceUuid,
        PocketProVrs.commandCharUuid,
        value,
      );
      return true;
    } catch (e) {
      debugPrint('PocketProLink: command write failed: $e');
      return false;
    }
  }

  /// Send [weather] as one write per value, and return what landed, or
  /// null when nothing did (nothing in range, a unit that does not take
  /// the weather, or a link that is not live).
  ///
  /// **What landed, not whether all of it did.** The writes stop at the
  /// first that fails, and the ones before it are in the unit.
  ///
  /// **Landed is not used.** The unit acknowledges a value it then ignores
  /// because that quantity's source is not Weather Station;
  /// [weatherInUse] says what it uses.
  Future<PocketProStationWeather?> sendStationWeather(
    PocketProStationWeather weather,
  ) async {
    if (!supportsWeatherStation) return null;
    int landed = 0;
    for (final List<int> w in weather.commands()) {
      if (!await _sendCommand(w)) break;
      landed++;
    }
    if (landed == 0) return null;
    final PocketProStationWeather sent = weather.leading(landed);
    // Gone meanwhile: what was acknowledged still landed, and is still
    // the answer; there is just no link left to remember it on.
    if (_closed) return sent;
    _lastSent = sent;
    _lastSentAt = DateTime.now();
    _changed();
    if (_inUsePolled) {
      await Future<void>.delayed(_afterSend);
      if (!_closed && _inUsePolled) await _pollWeatherInUse();
    }
    return sent;
  }

  /// Subscribe to the air the unit uses. **Not fatal**: a link without it
  /// still delivers shots. A subscribe the unit refuses is answered with a
  /// read instead, and another after every send.
  Future<void> _subscribeWeatherInUse() async {
    _stopInUseQuiet();
    _inUsePollTimer?.cancel();
    _inUsePollTimer = null;
    unawaited(_inUseSub?.cancel());
    _inUseSub = null;
    _inUsePolled = false;
    try {
      final Stream<List<int>> s = await _gatt.subscribe(
        PocketProEnvironment.serviceUuid,
        PocketProEnvironment.weatherInUseCharUuid,
      );
      if (_closed || _tableChanged) {
        await s.listen(null).cancel();
        return;
      }
      final StreamSubscription<List<int>> sub = s.listen((List<int> raw) {
        // Heard is a record or the unit's "none yet", not a bad packet:
        // after one of those, a read may still be what fills the card.
        if (raw.isEmpty || PocketProWeatherInUse.decode(raw) != null) {
          _inUseHeard++;
          _stopInUseQuiet();
        }
        _onWeatherInUse(raw);
      });
      _inUseSub = sub;
      _readWeatherInUseIfSilent(sub);
    } catch (e) {
      // A subscribe the changed table made fail is the next attach's.
      if (_closed || _tableChanged) return;
      debugPrint('PocketProLink: weather-in-use subscribe refused: $e');
      _inUsePolled = true;
      await _pollWeatherInUse();
      if (_closed || !_inUsePolled) return;
      _inUsePollTimer = Timer.periodic(
        _inUsePoll,
        (_) => unawaited(_pollWeatherInUse(followUp: false)),
      );
    }
  }

  /// **Read when the unit stays silent after a subscribe it accepted.**
  ///
  /// Firmware 1.10.149 sends the record only when the subscription goes
  /// from off to on. A bonded phone's subscription is restored by the unit
  /// when the link comes back, and the record goes out at that moment,
  /// before anything here listens; the subscribe that follows changes
  /// nothing on the unit, which then sends nothing. 1.10.154 and later send
  /// it on every subscribe, and are never read here.
  ///
  /// **Only after a quiet, never alongside the record.** On Android,
  /// flutter_blue_plus ends a read at the first value it gets for the
  /// characteristic, a notification included, and lets the next operation
  /// start while the platform's read is still out; that one is then refused
  /// as busy.
  ///
  /// The read's reply also arrives on the subscription: counted as heard
  /// there, it is not applied twice.
  void _readWeatherInUseIfSilent(StreamSubscription<List<int>> sub) {
    _stopInUseQuiet();
    final int heard = _inUseHeard;
    _inUseQuietTimer = Timer(_inUseQuiet, () {
      _inUseQuietTimer = null;
      unawaited(_readWeatherInUseNow(sub, heard));
    });
  }

  Future<void> _readWeatherInUseNow(
    StreamSubscription<List<int>> sub,
    int heard,
  ) async {
    bool stillWanted() =>
        !_closed && identical(_inUseSub, sub) && _inUseHeard == heard;
    if (!stillWanted()) return;
    try {
      final List<int> raw = await _gatt.read(
        PocketProEnvironment.serviceUuid,
        PocketProEnvironment.weatherInUseCharUuid,
      );
      // A record notified meanwhile is newer than what the read saw.
      if (!stillWanted()) return;
      _onWeatherInUse(raw);
    } catch (_) {
      // Unread: the subscription still brings the next change.
    }
  }

  void _stopInUseQuiet() {
    _inUseQuietTimer?.cancel();
    _inUseQuietTimer = null;
  }

  /// Read the record. [followUp]: if a read is already out, read again
  /// once it ends, because this one wants a sample newer than that read.
  Future<void> _pollWeatherInUse({bool followUp = true}) async {
    if (_inUsePolling) {
      if (followUp) _inUsePollAgain = true;
      return;
    }
    _inUsePolling = true;
    final int generation = _inUseGeneration;
    try {
      final List<int> raw = await _gatt.read(
        PocketProEnvironment.serviceUuid,
        PocketProEnvironment.weatherInUseCharUuid,
      );
      if (!_closed && generation == _inUseGeneration) _onWeatherInUse(raw);
    } catch (_) {
      // Unread: the last record stands.
    } finally {
      _inUsePolling = false;
      if (_inUsePollAgain && !_closed) {
        _inUsePollAgain = false;
        unawaited(_pollWeatherInUse());
      }
    }
  }

  void _onWeatherInUse(List<int> raw) {
    if (_closed) return;
    // **Empty is no record yet**: the unit is on its boot screen, and what
    // it used before is not what it uses now. Anything else that does not
    // decode is a bad packet, and the last good record stands.
    final PocketProWeatherInUse? w = PocketProWeatherInUse.decode(raw);
    if (w == null && raw.isNotEmpty) {
      debugPrint('PocketProLink: malformed weather-in-use record: $raw');
      return;
    }
    if (w == null && _inUse == null) return;
    // The same record again: a read's reply, delivered both as the read's
    // answer and on the subscription.
    if (w != null && _inUse != null && listEquals(raw, _inUseRaw)) return;
    _inUse = w;
    _inUseRaw = w == null ? null : List<int>.of(raw);
    _changed();
  }

  void _dropWeatherInUse() {
    _inUseGeneration++;
    _stopInUseQuiet();
    _inUsePollTimer?.cancel();
    _inUsePollTimer = null;
    _inUsePollAgain = false;
    unawaited(_inUseSub?.cancel());
    _inUseSub = null;
    _inUsePolled = false;
    _inUse = null;
    _inUseRaw = null;
  }

  void _changed() {
    if (!_closed) onChanged?.call();
  }
}
