import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter_custom_cursor/cursor_manager.dart'
    as custom_cursor_manager;
import 'package:flutter_custom_cursor/flutter_custom_cursor.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show WidgetsBinding;

import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/consts.dart';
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
    // Keep Original and older peers' pixel units and scale-1 behavior.
    // Resizing uses a long-edge minimum regardless of source density.
    final legacyMinimum = cache.pixelRatio == 0 ||
        cursor.parent.target?.canvasModel.viewStyle.style ==
            kRemoteViewStyleOriginal;
    // The minimum is logical, while Windows callers pass a physical scale.
    final effectiveScale = !legacyMinimum && isWindows
        ? math.max(
            scale, kMinCursorSize * dpr / math.max(cache.width, cache.height))
        : scale;
    final key = cursor.nativeKey(cache, effectiveScale,
        useLegacyMinimum: legacyMinimum,
        rasterScale: isWindows ? 1 : (isLinux ? dpr.ceilToDouble() : dpr),
        devicePixelRatio: dpr);
    if (key == null) return MouseCursor.defer;
    if (!cursor.cachedKeys.contains(key)) {
      if (!cache.hasPixels) {
        cursor.restorePixels(cache.id);
        return _shownCursor(cursor);
      }
      debugPrint(
          "Register custom cursor with key $key (${cache.hotx},${cache.hoty})");
      final padded = isLinux && cache.width > cache.height
          ? _padWideCursor(cache, dpr.ceil())
          : null;
      unawaited(custom_cursor_manager.CursorManager.instance
          .registerCursorImage(
            name: key,
            image: padded?.image ?? cache.nativeImage,
            hotSpot:
                padded?.hotSpot ?? Offset(cache.hotxOrigin, cache.hotyOrigin),
            // Windows callers already express scale in physical pixels.
            // The plugin takes logical scale and applies DPR during rasterization.
            scale:
                padded?.scale ?? (isWindows ? cache.scale / dpr : cache.scale),
            devicePixelRatio: dpr,
          )
          .whenComplete(() => padded?.image.dispose())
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
    return FlutterCustomMemoryImageCursor(
        key: key,
        registrationToken: custom_cursor_manager.CursorManager.instance
            .registrationTokenFor(key));
  }
}

// Pad at the final GTK buffer size so transparent rows cannot dilute thin artwork.
({ui.Image image, Offset hotSpot, double scale}) _padWideCursor(
    CursorData cache, int pixelRatio) {
  final image = cache.nativeImage;
  final width = (cache.width * cache.scale).round();
  final height = math.max(1, (cache.height * cache.scale).round());
  final side = width * pixelRatio;
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawImageRect(
      image,
      Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      Rect.fromLTWH(0, 0, side.toDouble(), (height * pixelRatio).toDouble()),
      ui.Paint()..filterQuality = ui.FilterQuality.medium);
  final picture = recorder.endRecording();
  try {
    return (
      image: picture.toImageSync(side, side),
      hotSpot: Offset(
          cache.hotxOrigin * side / cache.width,
          math.min(cache.hotyOrigin * height / cache.height, height - 1.0) *
              pixelRatio),
      scale: 1 / pixelRatio,
    );
  } finally {
    picture.dispose();
  }
}

MouseCursor _shownCursor(CursorModel cursor) {
  final key = cursor.shownKey;
  return key == null
      ? MouseCursor.defer
      : FlutterCustomMemoryImageCursor(
          key: key,
          registrationToken: custom_cursor_manager.CursorManager.instance
              .registrationTokenFor(key));
}
