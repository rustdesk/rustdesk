import 'dart:ui' show Offset;

/// Adds up the parts of a wheel notch that a high-resolution wheel reports.
///
/// Such a wheel reports one notch in several events (eight of 15/120 each on
/// a Logitech wheel), while the peer takes whole wheel steps. Sending each event
/// as a step scrolled the peer that many times too far.
class WheelNotchAccumulator {
  // Absorbs floating-point error, so the parts of a notch add up to a notch.
  static const double _epsilon = 1e-6;

  // In notches, so a pixel ratio change does not rescale what is pending.
  var _unsent = Offset.zero;
  var _last = Offset.zero;

  /// Returns null for an event of at least one whole notch while no part of a
  /// notch is pending, which the caller sends as before. Otherwise returns the
  /// steps to send now.
  ///
  /// As the kernel's hid-logitech-hidpp does for REL_WHEEL, a step is sent at
  /// half a notch, and what is pending is dropped when the wheel turns back.
  /// libinput merges the first half notch of a scroll into one event, and GTK
  /// drops the first scroll event after the pointer enters a window: a notch
  /// must not need that event, and the half notch it leaves pending must not
  /// make every turn back send two steps.
  ({int x, int y})? add(Offset delta, double notch) {
    final notches = delta / notch;
    if (notches.dx * _last.dx < 0 || notches.dy * _last.dy < 0) {
      _unsent = Offset.zero;
    }
    _last = notches;
    if (_unsent == Offset.zero &&
        (notches.dx.abs() >= 1 - _epsilon ||
            notches.dy.abs() >= 1 - _epsilon)) {
      return null;
    }
    _unsent += notches;
    final x = _rounded(_unsent.dx);
    final y = _rounded(_unsent.dy);
    _unsent = Offset(_rest(_unsent.dx - x), _rest(_unsent.dy - y));
    return (x: x, y: y);
  }

  static int _rounded(double notches) =>
      (notches + (notches < 0 ? -_epsilon : _epsilon)).round();

  static double _rest(double notches) => notches.abs() < _epsilon ? 0 : notches;
}
