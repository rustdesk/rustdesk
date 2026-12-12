import 'dart:ui' show Offset;

/// Adds up the parts of a wheel notch that a high-resolution wheel reports.
///
/// Such a wheel reports one notch in several events (eight of 15/120 each on
/// a Logitech wheel), while the peer takes whole wheel steps. Sending each event
/// as a step scrolled the peer that many times too far.
class WheelNotchAccumulator {
  // Absorbs floating-point error, so the parts of a notch add up to a notch.
  static const double _epsilon = 1e-6;

  var _unsent = Offset.zero;

  /// Returns null for an event of at least one whole notch, which the caller
  /// sends as before, and drops the remainder. Otherwise returns the whole
  /// notches, in the direction of [delta], that are now complete.
  ({int x, int y})? add(Offset delta, double notch) {
    if (delta.dx.abs() >= notch * (1 - _epsilon) ||
        delta.dy.abs() >= notch * (1 - _epsilon)) {
      _unsent = Offset.zero;
      return null;
    }
    _unsent += delta;
    final x = _whole(_unsent.dx / notch);
    final y = _whole(_unsent.dy / notch);
    _unsent -= Offset(x * notch, y * notch);
    return (x: x, y: y);
  }

  static int _whole(double notches) =>
      (notches + (notches < 0 ? -_epsilon : _epsilon)).truncate();
}
