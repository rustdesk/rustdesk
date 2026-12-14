import 'dart:io';
import 'dart:ui';

import 'package:flutter/foundation.dart';

/// The scroll delta of a wheel event on a Windows client, with the direction
/// Flutter's embedder loses when a notch scrolls one screen at a time.
Offset windowsWheelDelta(Offset delta) => !kIsWeb && Platform.isWindows
    ? pageScrollTurnedBack(
        delta,
        PlatformDispatcher.instance.implicitView?.devicePixelRatio ?? 1,
        Platform.version.contains('"windows_x64"'))
    : delta;

/// flutter_window.cc reads lines per notch as float(lines) * 100 / 3 and passes
/// it on as an int. One screen at a time (WHEEL_PAGESCROLL, UINT_MAX) does not
/// fit: x64 makes it INT_MIN, which turns the delta around, while arm64
/// saturates to INT_MAX. A setting of 1 to 100 lines never comes close: one
/// event carries at most 273 notches of 3,333 physical pixels.
@visibleForTesting
Offset pageScrollTurnedBack(Offset delta, double pixelRatio, bool x64) {
  // A 120th of a notch at a multiplier of 2^31, in physical pixels.
  const overflowed = 2147483648 / 120;
  return x64 && (delta * pixelRatio).distance >= overflowed ? -delta : delta;
}
