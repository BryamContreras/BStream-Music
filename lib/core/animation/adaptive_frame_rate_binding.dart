import 'dart:async';

import 'package:flutter/widgets.dart';

/// A stable vsync divisor for foreground Flutter frames. A 90 Hz (or slower)
/// display retains its native cadence; a 120 Hz display renders at 60 FPS
/// rather than producing uneven 8/16 ms frame intervals at an average of 90.
/// The display itself is free to change refresh rate independently.
abstract final class AdaptiveFrameRatePolicy {
  static const double maximumFps = 90;

  // Permit the small rounding error of a nominal hardware refresh rate.
  static const double _refreshEpsilon = 0.05;

  static int vsyncStride(double refreshRate) {
    if (!refreshRate.isFinite || refreshRate <= 0) return 0;
    final stride = ((refreshRate - _refreshEpsilon) / maximumFps).ceil();
    return stride < 1 ? 1 : stride;
  }

  /// Earliest time to request the next frame, relative to receipt of the
  /// previous begin-frame callback. For strides > 1, request between the
  /// last unwanted vsync and the next desired one. If a busy device misses
  /// the desired vsync, it renders later rather than trying to catch up.
  static Duration requestDelay(double refreshRate) {
    final stride = vsyncStride(refreshRate);
    if (stride == 1) return Duration.zero;
    if (stride == 0) {
      // A detached or unknown display cannot provide a trustworthy vsync
      // interval. Conservatively avoid requesting faster than 90 Hz.
      return const Duration(microseconds: 11112);
    }
    return Duration(
      microseconds: ((stride - 0.5) * 1000000 / refreshRate).ceil(),
    );
  }
}

/// Coalesces deferred *requests*, not animation ticks. Flutter keeps its
/// original frame timestamps and animations retain their elapsed duration.
/// There is never a repeating timer or an idle synthetic frame.
class AdaptiveFrameRequestGate {
  AdaptiveFrameRequestGate({
    required Duration Function() now,
    required double Function() refreshRate,
    required bool Function() canSchedule,
    required VoidCallback schedule,
  }) : // Keep descriptive, public injection names for the deterministic tests.
       // ignore: prefer_initializing_formals
       _now = now,
       // ignore: prefer_initializing_formals
       _refreshRate = refreshRate,
       // ignore: prefer_initializing_formals
       _canSchedule = canSchedule,
       // ignore: prefer_initializing_formals
       _schedule = schedule;

  final Duration Function() _now;
  final double Function() _refreshRate;
  final bool Function() _canSchedule;
  final VoidCallback _schedule;

  Duration? _lastFrame;
  Timer? _deferred;

  bool get hasDeferredFrame => _deferred != null;

  void request() {
    if (!_canSchedule()) {
      cancelDeferred();
      return;
    }
    final lastFrame = _lastFrame;
    final remaining = lastFrame == null
        ? Duration.zero
        : AdaptiveFrameRatePolicy.requestDelay(_refreshRate()) -
              (_now() - lastFrame);
    if (remaining <= Duration.zero) {
      cancelDeferred();
      _schedule();
      return;
    }
    // Multiple invalidations in the same display interval share one request.
    // Re-read the actual refresh rate when the timer fires (ARR can change).
    _deferred ??= Timer(remaining, () {
      _deferred = null;
      request();
    });
  }

  void beginFrame({required bool warmUp}) {
    cancelDeferred();
    _lastFrame = warmUp ? null : _now();
  }

  void cancelDeferred() {
    _deferred?.cancel();
    _deferred = null;
  }

  void reset() {
    cancelDeferred();
    _lastFrame = null;
  }
}

/// The production app binding caps its normal vsync-driven rendering requests,
/// including scrolling, transitions and ordinary animations. Forced geometry
/// frames and framework warm-up remain immediate; existing decorative ticker
/// limits (such as lyrics at 30 FPS) continue to request fewer frames.
class BStreamFrameRateBinding extends WidgetsFlutterBinding {
  final Stopwatch _frameClock = Stopwatch()..start();
  late final AdaptiveFrameRequestGate _frameGate = AdaptiveFrameRequestGate(
    now: () => _frameClock.elapsed,
    refreshRate: () {
      var refreshRate = 0.0;
      for (final view in platformDispatcher.views) {
        final rate = view.display.refreshRate;
        if (rate.isFinite && rate > refreshRate) refreshRate = rate;
      }
      return refreshRate;
    },
    canSchedule: () => framesEnabled && !super.hasScheduledFrame,
    schedule: super.scheduleFrame,
  );

  @override
  bool get hasScheduledFrame =>
      super.hasScheduledFrame || _frameGate.hasDeferredFrame;

  @override
  void scheduleFrame() => _frameGate.request();

  @override
  void handleBeginFrame(Duration? rawTimeStamp) {
    _frameGate.beginFrame(warmUp: rawTimeStamp == null);
    super.handleBeginFrame(rawTimeStamp);
  }

  @override
  void scheduleForcedFrame() {
    _frameGate.cancelDeferred();
    super.scheduleForcedFrame();
  }

  @override
  void handleAppLifecycleStateChanged(AppLifecycleState state) {
    if (state != lifecycleState &&
        (state == AppLifecycleState.resumed ||
            state == AppLifecycleState.hidden ||
            state == AppLifecycleState.paused ||
            state == AppLifecycleState.detached)) {
      _frameGate.reset();
    }
    super.handleAppLifecycleStateChanged(state);
  }
}
