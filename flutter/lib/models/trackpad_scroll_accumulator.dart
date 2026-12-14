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
  final LinuxTrackpadScrollMode mode;
  final double _unitsPerPoint;
  Offset _remainder = Offset.zero;

  TrackpadScrollAccumulator.highResolution(double stepsPerPoint)
      : mode = LinuxTrackpadScrollMode.highResolutionWheel,
        _unitsPerPoint = stepsPerPoint * kHighResolutionScrollUnitsPerStep;

  TrackpadScrollAccumulator.smooth()
      : mode = LinuxTrackpadScrollMode.smooth,
        _unitsPerPoint = kSmoothScrollUnitsPerPoint.toDouble();

  Offset takeHighResolutionFling(Offset delta) {
    final units = delta * _unitsPerPoint;
    if (units.dx.abs() < kHighResolutionScrollUnitsPerStep &&
        units.dy.abs() < kHighResolutionScrollUnitsPerStep) {
      return Offset.zero;
    }
    return _accumulate(units);
  }

  Offset take(Offset delta) => _accumulate(delta * _unitsPerPoint);

  Offset _accumulate(Offset units) {
    final scaled = _remainder + units;
    final emitted = Offset(
      _truncateToInteger(scaled.dx),
      _truncateToInteger(scaled.dy),
    );
    _remainder = scaled - emitted;
    return emitted;
  }

  static double _truncateToInteger(double value) {
    final nearestInteger = value.roundToDouble();
    if ((value - nearestInteger).abs() <= _integerPrecisionTolerance) {
      return nearestInteger;
    }
    return value.truncateToDouble();
  }
}
