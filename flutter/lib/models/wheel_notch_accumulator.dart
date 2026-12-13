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
  // The direction each axis last moved in.
  var _last = Offset.zero;

  /// Returns null for an event of one notch, or of more while no part of a
  /// notch is pending on the axis it moves, which the caller sends as one step,
  /// as before (with its burst acceleration toward macOS peers); what is pending
  /// stays. Otherwise returns the steps to send now.
  ///
  /// As the kernel's hid-logitech-hidpp does for REL_WHEEL, a step is sent at
  /// half a notch, and what is pending is dropped when the wheel turns back.
  /// libinput merges the first half notch of a scroll into one event, and GTK
  /// drops the first scroll event after the pointer enters a window: a notch
  /// must not need that event, and the half notch it leaves pending must not
  /// make every turn back send two steps.
  ({int x, int y})? add(Offset delta, double notch) {
    // As the old path does, an event scrolls only the axis it moves most.
    final notches = (delta.dx.abs() > delta.dy.abs()
            ? Offset(delta.dx, 0)
            : Offset(0, delta.dy)) /
        notch;
    _unsent = Offset(_kept(_unsent.dx, notches.dx, _last.dx),
        _kept(_unsent.dy, notches.dy, _last.dy));
    _last = Offset(notches.dx == 0 ? _last.dx : notches.dx,
        notches.dy == 0 ? _last.dy : notches.dy);
    // With part of a notch pending, one notch still makes exactly one step.
    if ((notches.dx.abs() + notches.dy.abs() - 1).abs() < _epsilon ||
        ((notches.dx == 0 || _unsent.dx == 0) &&
            (notches.dy == 0 || _unsent.dy == 0) &&
            (notches.dx.abs() >= 1 - _epsilon ||
                notches.dy.abs() >= 1 - _epsilon))) {
      return null;
    }
    _unsent += notches;
    final x = _steps(_unsent.dx, notches.dx);
    final y = _steps(_unsent.dy, notches.dy);
    _unsent = Offset(_rest(_unsent.dx - x), _rest(_unsent.dy - y));
    return (x: x, y: y);
  }

  /// Drops what is pending, for the pointer entering the view: GTK drops the
  /// first scroll event after that, so a pending half notch would cost a notch.
  void reset() {
    _unsent = Offset.zero;
    _last = Offset.zero;
  }

  static double _kept(double unsent, double notches, double last) =>
      notches * last < 0 ? 0 : unsent;

  // Only the way the axis turns, so the half notch pending after a step is not
  // sent back by an event on the other axis.
  static int _steps(double unsent, double notches) => unsent * notches > 0
      ? (unsent + (unsent < 0 ? -_epsilon : _epsilon)).round()
      : 0;

  static double _rest(double notches) => notches.abs() < _epsilon ? 0 : notches;
}
