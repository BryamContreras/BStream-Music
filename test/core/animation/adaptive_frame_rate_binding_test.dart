import 'package:bstream_music/core/animation/adaptive_frame_rate_binding.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'retains native rates up to 90 and uses even vsync divisors above it',
    () {
      for (final (refresh, expectedStride) in [
        (30.0, 1),
        (60.0, 1),
        (90.0, 1),
        (90.00001, 1),
        (120.0, 2),
        (144.0, 2),
        (165.0, 2),
        (180.0, 2),
        (240.0, 3),
      ]) {
        final stride = AdaptiveFrameRatePolicy.vsyncStride(refresh);
        expect(stride, expectedStride);
        expect(refresh / stride, lessThanOrEqualTo(90.05));
        final delay = AdaptiveFrameRatePolicy.requestDelay(refresh);
        if (stride == 1) {
          expect(delay, Duration.zero);
        } else {
          final period = 1000000 / refresh;
          expect(delay.inMicroseconds, greaterThan((stride - 1) * period));
          expect(delay.inMicroseconds, lessThan(stride * period));
        }
      }
    },
  );

  test('unknown refresh rate has a conservative time based fallback', () {
    for (final rate in [0.0, -1.0, double.nan, double.infinity]) {
      expect(AdaptiveFrameRatePolicy.vsyncStride(rate), 0);
      expect(
        AdaptiveFrameRatePolicy.requestDelay(rate),
        const Duration(microseconds: 11112),
      );
    }
  });

  testWidgets(
    'coalesces invalidations, waits for the selected vsync, then idles',
    (tester) async {
      final start = tester.binding.clock.now();
      var scheduled = 0;
      final gate = AdaptiveFrameRequestGate(
        now: () => tester.binding.clock.now().difference(start),
        refreshRate: () => 120,
        canSchedule: () => true,
        schedule: () => scheduled++,
      );
      // The first frame after idle has no artificial startup delay.
      gate.request();
      expect(scheduled, 1);
      gate.beginFrame(warmUp: false);
      gate.request();
      gate.request();
      gate.request();
      expect(gate.hasDeferredFrame, isTrue);
      await tester.pump(const Duration(microseconds: 8334));
      expect(scheduled, 1);
      await tester.pump(const Duration(microseconds: 4166));
      expect(scheduled, 2);
      expect(gate.hasDeferredFrame, isFalse);
      // No timer polls or requests frames when the scene has stopped updating.
      await tester.pump(const Duration(seconds: 1));
      expect(scheduled, 2);
      gate.reset();
    },
  );

  testWidgets('adapts to changed display rate and cancellation on lifecycle', (
    tester,
  ) async {
    var refreshRate = 120.0;
    var enabled = true;
    var scheduled = 0;
    final start = tester.binding.clock.now();
    final gate = AdaptiveFrameRequestGate(
      now: () => tester.binding.clock.now().difference(start),
      refreshRate: () => refreshRate,
      canSchedule: () => enabled,
      schedule: () => scheduled++,
    );
    gate.beginFrame(warmUp: false);
    gate.request();
    expect(gate.hasDeferredFrame, isTrue);

    // An adaptive panel can drop to 90 Hz; an ordinary frame request then
    // needs no delayed wake and cancels the previous high-rate timer.
    refreshRate = 90;
    gate.request();
    expect(scheduled, 1);
    expect(gate.hasDeferredFrame, isFalse);

    refreshRate = 120;
    gate.beginFrame(warmUp: false);
    gate.request();
    enabled = false;
    gate.reset();
    await tester.pump(const Duration(seconds: 1));
    expect(scheduled, 1);
    expect(gate.hasDeferredFrame, isFalse);

    enabled = true;
    gate.request();
    expect(scheduled, 2);
    gate.beginFrame(warmUp: true);
    gate.request();
    expect(scheduled, 3);
    gate.reset();
  });

  testWidgets('a forced frame consumes the existing deferred request', (
    tester,
  ) async {
    final start = tester.binding.clock.now();
    var scheduled = 0;
    final gate = AdaptiveFrameRequestGate(
      now: () => tester.binding.clock.now().difference(start),
      refreshRate: () => 120,
      canSchedule: () => true,
      schedule: () => scheduled++,
    );
    gate.beginFrame(warmUp: false);
    gate.request();
    gate.cancelDeferred();
    gate.beginFrame(warmUp: false);
    await tester.pump(const Duration(seconds: 1));
    expect(scheduled, 0);
    expect(gate.hasDeferredFrame, isFalse);
    gate.reset();
  });
}
