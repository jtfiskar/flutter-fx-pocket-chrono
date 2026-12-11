import 'package:chrono_lite/services/reconnect_backoff.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late DateTime now;
  late ReconnectBackoff backoff;

  setUp(() {
    now = DateTime(2026, 12, 11, 12);
    backoff = ReconnectBackoff(now: () => now);
  });

  /// How long after a failure [id] may be connected to again by itself.
  Duration waitAfterFailure(String id, {Duration liveFor = Duration.zero}) {
    backoff.failed(id, liveFor: liveFor);
    var waited = Duration.zero;
    while (!backoff.mayConnect(id)) {
      now = now.add(const Duration(seconds: 1));
      waited += const Duration(seconds: 1);
    }
    return waited;
  }

  test('nothing failed: connect whenever', () {
    expect(backoff.mayConnect('A'), isTrue);
  });

  test('each failure in a row doubles the wait, up to five minutes', () {
    final waits = <int>[
      for (var i = 0; i < 8; i++) waitAfterFailure('A').inSeconds,
    ];
    expect(waits, <int>[10, 20, 40, 80, 160, 300, 300, 300]);
  });

  test('another device is not held back', () {
    backoff.failed('A', liveFor: Duration.zero);
    expect(backoff.mayConnect('A'), isFalse);
    expect(backoff.mayConnect('B'), isTrue);
  });

  test('a link that had been working starts the count again', () {
    waitAfterFailure('A');
    waitAfterFailure('A');
    expect(
      waitAfterFailure('A', liveFor: ReconnectBackoff.healthy).inSeconds,
      10,
    );
  });

  test('a failure on another device starts its own count', () {
    waitAfterFailure('A');
    waitAfterFailure('A');
    expect(waitAfterFailure('B').inSeconds, 10);
  });

  test('picked by hand: no wait, and the count starts again', () {
    waitAfterFailure('A');
    backoff.failed('A', liveFor: Duration.zero);
    expect(backoff.mayConnect('A'), isFalse);
    backoff.clear();
    expect(backoff.mayConnect('A'), isTrue);
    expect(waitAfterFailure('A').inSeconds, 10);
  });

  test('a long run of failures does not overflow the wait', () {
    for (var i = 0; i < 100; i++) {
      backoff.failed('A', liveFor: Duration.zero);
    }
    now = now.add(ReconnectBackoff.longest);
    expect(backoff.mayConnect('A'), isTrue);
  });
}
