import 'package:chrono_lite/services/reconnect_backoff.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Duration clock;
  late ReconnectBackoff backoff;

  setUp(() {
    clock = Duration.zero;
    backoff = ReconnectBackoff(elapsed: () => clock);
  });

  /// How long after a failure [id] may be connected to again by itself.
  Duration waitAfterFailure(String id) {
    backoff.failed(id);
    var waited = Duration.zero;
    while (!backoff.mayConnect(id)) {
      clock += const Duration(seconds: 1);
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
    backoff.failed('A');
    expect(backoff.mayConnect('A'), isFalse);
    expect(backoff.mayConnect('B'), isTrue);
  });

  test('a link that stayed up ends the run, however it ends after', () {
    waitAfterFailure('A');
    waitAfterFailure('A');
    backoff.recovered('A');
    expect(backoff.mayConnect('A'), isTrue);
    expect(waitAfterFailure('A').inSeconds, 10);
  });

  test("one device's link staying up does not end another's run", () {
    waitAfterFailure('A');
    backoff.failed('A');
    backoff.recovered('B');
    expect(backoff.mayConnect('A'), isFalse);
  });

  test('a failure on another device starts its own count', () {
    waitAfterFailure('A');
    waitAfterFailure('A');
    expect(waitAfterFailure('B').inSeconds, 10);
  });

  test('picked by hand: no wait, and the count starts again', () {
    waitAfterFailure('A');
    backoff.failed('A');
    expect(backoff.mayConnect('A'), isFalse);
    backoff.clear();
    expect(backoff.mayConnect('A'), isTrue);
    expect(waitAfterFailure('A').inSeconds, 10);
  });

  test('a long run of failures does not overflow the wait', () {
    for (var i = 0; i < 100; i++) {
      backoff.failed('A');
    }
    clock += ReconnectBackoff.longest;
    expect(backoff.mayConnect('A'), isTrue);
  });

  test('by default, on a clock of its own', () {
    final real = ReconnectBackoff();
    real.failed('A');
    expect(real.mayConnect('A'), isFalse);
    expect(real.mayConnect('B'), isTrue);
  });
}
