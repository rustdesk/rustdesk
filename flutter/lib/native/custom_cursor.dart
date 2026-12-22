import 'dart:async';

import 'package:flutter_custom_cursor/cursor_manager.dart'
    as custom_cursor_manager;
import 'package:flutter_custom_cursor/flutter_custom_cursor.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show WidgetsBinding;

import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/models/model.dart';

deleteCustomCursor(String key) =>
    custom_cursor_manager.CursorManager.instance.deleteCursor(key);
resetSystemCursor() {}

MouseCursor buildCursorOfCache(
    CursorModel cursor, double scale, CursorData? cache) {
  if (cache == null) {
    return _shownCursor(cursor);
  } else {
    // Include the live DPR so moving between monitors rebuilds the native
    // bitmap even when the remote view scale has not changed.
    final dpr = WidgetsBinding
        .instance.platformDispatcher.views.single.devicePixelRatio;
    final key = cursor.nativeKey(cache, scale, devicePixelRatio: dpr);
    if (key == null) return MouseCursor.defer;
    if (!cursor.cachedKeys.contains(key)) {
      if (!cache.hasPixels) {
        cursor.restorePixels(cache.id);
        return _shownCursor(cursor);
      }
      debugPrint(
          "Register custom cursor with key $key (${cache.hotx},${cache.hoty})");
      unawaited(custom_cursor_manager.CursorManager.instance
          .registerCursorImage(
        name: key,
        image: cache.nativeImage,
        hotSpot: Offset(cache.hotxOrigin, cache.hotyOrigin),
        // Windows callers already express scale in physical pixels.
        // The plugin takes logical scale and applies DPR during rasterization.
        scale: isWindows ? cache.scale / dpr : cache.scale,
        devicePixelRatio: dpr,
      )
          .then<void>((_) => cursor.registered(cache, key),
              onError: (Object error, StackTrace stack) {
        cursor.cachedKeys.remove(key);
        if (cursor.shownKey == key) cursor.shownKey = null;
        FlutterError.reportError(FlutterErrorDetails(
            exception: error,
            stack: stack,
            library: 'native cursor',
            context: ErrorDescription('registering cursor $key')));
      }));
      cursor.addKey(key);
    }
    cursor.shown(cache, key);
    return _registeredCursor(key);
  }
}

// The last shape's cursor stays while the one in use is made, rather than the system one.
MouseCursor _shownCursor(CursorModel cursor) {
  final key = cursor.shownKey;
  return key == null ? MouseCursor.defer : _registeredCursor(key);
}

MouseCursor _registeredCursor(String key) => FlutterCustomMemoryImageCursor(
    key: key,
    // Let rebuilds restore the cursor if AppKit resets it without a pointer exit.
    registrationToken: isMacOS
        ? null
        : custom_cursor_manager.CursorManager.instance
            .registrationTokenFor(key));
