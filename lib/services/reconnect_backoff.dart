import 'dart:math' as math;

/// How long to wait before connecting by itself to a chronograph whose
/// link failed, as opposed to one that merely went out of range.
///
/// A link that fails drops the connection so the next one starts clean.
/// Reconnecting at the next advertisement is right for a one-off, and wrong
/// for a device that fails the same way every time: the radio would spend
/// itself connecting. So each failure in a row doubles the wait, from
/// [first] up to [longest]. A link that had been live for [healthy] before
/// it failed starts the count again, and so does the shooter picking the
/// device by hand ([clear]).
class ReconnectBackoff {
  ReconnectBackoff({DateTime Function()? now}) : _now = now ?? DateTime.now;

  final DateTime Function() _now;

  static const Duration first = Duration(seconds: 10);
  static const Duration longest = Duration(minutes: 5);
  static const Duration healthy = Duration(minutes: 1);

  String? _id;
  int _failures = 0;
  DateTime? _until;

  /// The link to [id] failed after being live for [liveFor].
  void failed(String id, {required Duration liveFor}) {
    if (id != _id || liveFor >= healthy) _failures = 0;
    _id = id;
    _failures++;
    final int steps = math.min(_failures - 1, 10);
    final Duration wait = first * (1 << steps);
    _until = _now().add(wait > longest ? longest : wait);
  }

  /// Whether connecting to [id] without being asked is due.
  bool mayConnect(String id) {
    final DateTime? until = _until;
    return id != _id || until == null || !_now().isBefore(until);
  }

  /// Forget the failures: the shooter asked for this device.
  void clear() {
    _id = null;
    _failures = 0;
    _until = null;
  }
}
