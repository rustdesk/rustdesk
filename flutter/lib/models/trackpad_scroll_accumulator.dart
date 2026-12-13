import 'dart:ui';

import '../consts.dart';

enum LinuxTrackpadScrollMode { legacy, highResolutionWheel, smooth }

// Match the pause threshold used by Flutter's VelocityTracker.
const _maxHighResolutionFlingPause = Duration(milliseconds: 40);

bool shouldStartTrackpadFling({
  required LinuxTrackpadScrollMode scrollMode,
  required bool isViewOnly,
  required Offset delta,
  required double minimumDelta,
  required Duration timeSinceLastUpdate,
}) =>
    !isViewOnly &&
    (delta.dx.abs() > minimumDelta || delta.dy.abs() > minimumDelta) &&
    switch (scrollMode) {
      LinuxTrackpadScrollMode.legacy => true,
      LinuxTrackpadScrollMode.highResolutionWheel =>
        timeSinceLastUpdate <= _maxHighResolutionFlingPause,
      // Finger-sequence completion lets the receiving application start inertia.
      LinuxTrackpadScrollMode.smooth => false,
    };

class TrackpadScrollAccumulator {
  static const _integerPrecisionTolerance = 1e-9;
  var _mode = LinuxTrackpadScrollMode.legacy;
  Offset _remainder = Offset.zero;

  LinuxTrackpadScrollMode get mode => _mode;
  set mode(LinuxTrackpadScrollMode value) {
    if (_mode == value) return;
    _mode = value;
    _remainder = Offset.zero;
  }

  Offset takeHighResolutionFling(Offset delta, double stepsPerPoint) {
    final steps = delta * stepsPerPoint;
    if (steps.dx.abs() < 1 && steps.dy.abs() < 1) return Offset.zero;
    return take(delta, stepsPerPoint * kHighResolutionScrollUnitsPerStep);
  }

  Offset take(Offset delta, double unitsPerPoint) {
    final scaled = _remainder + delta * unitsPerPoint;
    final emitted = Offset(
      _truncateToInteger(scaled.dx),
      _truncateToInteger(scaled.dy),
    );
    _remainder = scaled - emitted;
    return emitted;
  }

  double _truncateToInteger(double value) {
    if (_mode == LinuxTrackpadScrollMode.legacy) {
      return value.truncateToDouble();
    }
    final nearestInteger = value.roundToDouble();
    if ((value - nearestInteger).abs() <= _integerPrecisionTolerance) {
      return nearestInteger;
    }
    return value.truncateToDouble();
  }
}
