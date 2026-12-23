import 'dart:ffi' hide Size;

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart' show debugPrint;

import 'package:win32/win32.dart' as win32;

final _hasDpiMetrics =
    DynamicLibrary.open('user32.dll').providesSymbol('GetSystemMetricsForDpi');

// Match the host's discrete cursor sizes, which need not follow display DPR.
double getWindowsCursorScale(double dpr) {
  if (dpr == 1 || !dpr.isFinite || !_hasDpiMetrics) return dpr;
  const baseDpi = 96;
  const metric = win32.SYSTEM_METRICS_INDEX.SM_CXCURSOR;
  final base = win32.GetSystemMetricsForDpi(metric, baseDpi);
  final width = win32.GetSystemMetricsForDpi(metric, (baseDpi * dpr).round());
  if (base <= 0 || width <= 0) {
    debugPrint('Windows cursor metric failed at DPR $dpr ($base, $width)');
    return dpr;
  }
  return width / base;
}

/// Get windows target build number.
///
/// [Note]
/// Please use this function wrapped with `Platform.isWindows`.
int getWindowsTargetBuildNumber_() {
  final rtlGetVersion = DynamicLibrary.open('ntdll.dll').lookupFunction<
      Void Function(Pointer<win32.OSVERSIONINFOEX>),
      void Function(Pointer<win32.OSVERSIONINFOEX>)>('RtlGetVersion');
  final osVersionInfo = _getOSVERSIONINFOEXPointer();
  rtlGetVersion(osVersionInfo);
  int buildNumber = osVersionInfo.ref.dwBuildNumber;
  calloc.free(osVersionInfo);
  return buildNumber;
}

/// Get the lines a wheel notch scrolls, as Flutter's Windows embedder reads them.
///
/// [Note]
/// Please use this function wrapped with `Platform.isWindows`.
int getWheelScrollLines_() {
  const spiGetWheelScrollLines = 0x0068;
  final lines = calloc<Uint32>()..value = 3;
  win32.SystemParametersInfo(spiGetWheelScrollLines, 0, lines, 0);
  final value = lines.value;
  calloc.free(lines);
  return value;
}

/// Get Windows OS version pointer
///
/// [Note]
/// Please use this function wrapped with `Platform.isWindows`.
Pointer<win32.OSVERSIONINFOEX> _getOSVERSIONINFOEXPointer() {
  final pointer = calloc<win32.OSVERSIONINFOEX>();
  pointer.ref
    ..dwOSVersionInfoSize = sizeOf<win32.OSVERSIONINFOEX>()
    ..dwBuildNumber = 0
    ..dwMajorVersion = 0
    ..dwMinorVersion = 0
    ..dwPlatformId = 0
    ..szCSDVersion = ''
    ..wServicePackMajor = 0
    ..wServicePackMinor = 0
    ..wSuiteMask = 0
    ..wProductType = 0
    ..wReserved = 0;
  return pointer;
}
