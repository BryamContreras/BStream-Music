// Run only as a debug QA target on a device, e.g.
// flutter run --debug -d emulator-5554 -t tool/adaptive_frame_rate_probe.dart
// This uses the production binding. IntegrationTestWidgetsFlutterBinding's
// live pump schedules frames directly and cannot measure this scheduler cap.
import 'dart:async';
import 'dart:convert';

import 'package:bstream_music/core/animation/adaptive_frame_rate_binding.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

void main() {
  BStreamFrameRateBinding();
  runApp(
    const Directionality(textDirection: TextDirection.ltr, child: _Probe()),
  );
}

class _Probe extends StatefulWidget {
  const _Probe();

  @override
  State<_Probe> createState() => _ProbeState();
}

class _ProbeState extends State<_Probe> with SingleTickerProviderStateMixin {
  late final AnimationController _animation;
  final _timestamps = <int>[];
  final _displayRates = <double>{};
  bool _measure = false;
  bool _measureIdle = false;
  int _idleFrames = 0;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _animation = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 1),
    )..addListener(_captureFrame);
    SchedulerBinding.instance.addPersistentFrameCallback((_) {
      if (mounted && _measureIdle) _idleFrames++;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _animation.repeat();
      // Exclude first-run debug shader/JIT warmup from the cadence sample.
      _timer = Timer(const Duration(seconds: 2), () {
        _measure = true;
        _timer = Timer(const Duration(seconds: 4), _finishAnimation);
      });
    });
  }

  void _captureFrame() {
    if (!_measure ||
        SchedulerBinding.instance.schedulerPhase !=
            SchedulerPhase.transientCallbacks) {
      return;
    }
    _timestamps.add(
      SchedulerBinding.instance.currentSystemFrameTimeStamp.inMicroseconds,
    );
    _displayRates.addAll(
      WidgetsBinding.instance.platformDispatcher.views.map(
        (view) => view.display.refreshRate,
      ),
    );
  }

  void _finishAnimation() {
    _measure = false;
    _animation.stop();
    _timer = Timer(const Duration(milliseconds: 500), () {
      _measureIdle = true;
      _timer = Timer(const Duration(seconds: 1), _report);
    });
  }

  void _report() {
    _measureIdle = false;
    final intervals = [
      for (var i = 1; i < _timestamps.length; i++)
        _timestamps[i] - _timestamps[i - 1],
    ];
    final duration = _timestamps.isEmpty
        ? 0
        : _timestamps.last - _timestamps.first;
    final fps = duration > 0
        ? (_timestamps.length - 1) * 1000000 / duration
        : null;
    final orderedIntervals = List<int>.of(intervals)..sort();
    final result = {
      'displayHz': _displayRates.toList(),
      'stableDivisor': {
        for (final rate in _displayRates)
          '$rate': AdaptiveFrameRatePolicy.vsyncStride(rate),
      },
      'actualFrameCount': _timestamps.length,
      'actualFps': fps,
      'intervalMedianUs': orderedIntervals.isEmpty
          ? null
          : orderedIntervals[orderedIntervals.length ~/ 2],
      'intervalMinUs': intervals.isEmpty
          ? null
          : intervals.reduce((a, b) => a < b ? a : b),
      'intervalMaxUs': intervals.isEmpty
          ? null
          : intervals.reduce((a, b) => a > b ? a : b),
      'idleFramesInOneSecond': _idleFrames,
      'exercisedAbove90Hz': _displayRates.any((rate) => rate > 90.05),
      'passed': fps != null && fps <= 90.5 && _idleFrames <= 1,
    };
    debugPrint('BSTREAM_ADAPTIVE_FPS_RESULT: ${jsonEncode(result)}');
  }

  @override
  void dispose() {
    _timer?.cancel();
    _animation.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: const Color(0xff101318),
    child: Center(
      child: AnimatedBuilder(
        animation: _animation,
        builder: (_, child) => Transform.rotate(
          angle: _animation.value * 6.283185307179586,
          child: child,
        ),
        child: const SizedBox.square(
          dimension: 112,
          child: ColoredBox(color: Color(0xffe2a853)),
        ),
      ),
    ),
  );
}
