import 'dart:ui';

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
  Offset _remainder = Offset.zero;

  Offset take(Offset delta, double unitsPerPoint) {
    final total = _remainder + delta;
    final scaled = total * unitsPerPoint;
    final emitted = Offset(
      _truncateToInteger(scaled.dx),
      _truncateToInteger(scaled.dy),
    );
    _remainder = total - emitted / unitsPerPoint;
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
