import 'dart:math' as math;

/// How long to wait before connecting by itself to a chronograph whose
/// link failed, as opposed to one that merely went out of range.
///
/// A link that fails drops the connection so the next one starts clean.
/// Reconnecting at the next advertisement is right for a one-off, and wrong
/// for a device that fails the same way every time: the radio would spend
/// itself connecting. So each failure in a row doubles the wait, from
/// [first] up to [longest]. A link that stays up for [healthy] ends the run
/// ([recovered]), however it ends later, and so does the shooter picking
/// the device by hand ([clear]).
///
/// **Measured on a monotonic clock**, not the wall clock: a phone whose
/// clock is set back during a wait must not hold the reconnect for hours,
/// nor one set forward skip it.
class ReconnectBackoff {
  /// [elapsed]: a monotonic clock, for tests. By default, time since this
  /// was made.
  ReconnectBackoff({Duration Function()? elapsed})
      : _elapsed = elapsed ?? _stopwatch();

  static Duration Function() _stopwatch() {
    final Stopwatch watch = Stopwatch()..start();
    return () => watch.elapsed;
  }

  final Duration Function() _elapsed;

  static const Duration first = Duration(seconds: 10);
  static const Duration longest = Duration(minutes: 5);
  static const Duration healthy = Duration(minutes: 1);

  String? _id;
  int _failures = 0;
  Duration? _until;

  /// The link to [id] failed.
  void failed(String id) {
    if (id != _id) _failures = 0;
    _id = id;
    _failures++;
    final int steps = math.min(_failures - 1, 10);
    final Duration wait = first * (1 << steps);
    _until = _elapsed() + (wait > longest ? longest : wait);
  }

  /// The link to [id] has been up for [healthy]: whatever failed before
  /// is over.
  void recovered(String id) {
    if (id == _id) clear();
  }

  /// Whether connecting to [id] without being asked is due.
  bool mayConnect(String id) {
    final Duration? until = _until;
    return id != _id || until == null || _elapsed() >= until;
  }

  /// Forget the failures: the shooter asked for this device.
  void clear() {
    _id = null;
    _failures = 0;
    _until = null;
  }
}
