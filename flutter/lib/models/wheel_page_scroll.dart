import 'dart:io';
import 'dart:ui';

import 'package:flutter/foundation.dart';

/// The scroll delta of a wheel event on a Windows client, with the direction
/// Flutter's embedder loses when a notch scrolls one screen at a time.
Offset windowsWheelDelta(Offset delta) => !kIsWeb && Platform.isWindows
    ? pageScrollTurnedBack(delta, Platform.version.contains('"windows_x64"'))
    : delta;

/// flutter_window.cc reads lines per notch as float(lines) * 100 / 3 and passes
/// it on as an int. One screen at a time (WHEEL_PAGESCROLL, UINT_MAX) does not
/// fit: the x64 build makes it INT_MIN, which turns the delta around, and the
/// arm64 build INT_MAX. A notch then measures 2^31 physical pixels, while at
/// 100 lines, the most Windows Settings offers, one event of at most
/// 32768 / 120 notches measures under a million.
@visibleForTesting
Offset pageScrollTurnedBack(Offset delta, bool x64) {
  // A 120th of a notch at 2^31 pixels, in logical pixels at 800 % scaling.
  const overflowed = 2147483648 / 120 / 8;
  return x64 && delta.distance >= overflowed ? -delta : delta;
}
