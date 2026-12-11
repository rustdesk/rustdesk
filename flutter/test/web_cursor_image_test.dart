import 'dart:typed_data';

import 'package:flutter_hbb/web/cursor_image.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

void main() {
  test('shrinking an X11 cursor preserves its translucent edge', () {
    // Four adjacent pixels from the redglass watch cursor captured with XFixes.
    final rgba = Uint8List.fromList(
        [126, 126, 126, 126, 121, 121, 121, 131, 9, 9, 9, 246, 0, 0, 0, 254]);
    final image = decodeWebCursor(rgba, 2, 2, premultiplied: true);
    final cursor =
        encodeWebCursor(resizeWebCursor(image, 1, 1), hotX: 0, hotY: 0);

    expect(
        img.decodePng(cursor.png)!.getPixel(0, 0).toList(), [86, 86, 86, 189]);
  });

  test('shrinking a cursor preserves translucent edge colors', () {
    final image = img.Image(width: 6, height: 1, numChannels: 4)
      ..setPixelRgba(0, 0, 255, 255, 255, 255)
      ..setPixelRgba(2, 0, 120, 60, 30, 128)
      ..setPixelRgba(3, 0, 0, 0, 0, 64);
    final resized = resizeWebCursor(image, 3, 1);

    expect(resized.getPixel(0, 0).toList(), [255, 255, 255, 127]);
    expect(resized.getPixel(1, 0).toList(), [80, 40, 20, 96]);
    expect(resized.getPixel(2, 0).toList(), [0, 0, 0, 0]);
  });

  test('DRM padding does not enlarge the CSS cursor or alter its pixels', () {
    final image = img.Image(width: 256, height: 256, numChannels: 4)
      ..setPixelRgba(0, 0, 10, 20, 30, 255)
      ..setPixelRgba(48, 48, 128, 64, 32, 96);
    final cursor = encodeWebCursor(image, hotX: 23, hotY: 23);

    expect((cursor.width, cursor.height), (49, 49));
    final decoded = img.decodePng(cursor.png)!;
    expect(decoded.getPixel(0, 0).toList(), [10, 20, 30, 255]);
    expect(decoded.getPixel(48, 48).toList(), [128, 64, 32, 96]);
  });

  test('transparent pixels containing the hotspot remain in the cursor', () {
    final image = img.Image(width: 256, height: 256, numChannels: 4);
    final cursor = encodeWebCursor(image, hotX: 31, hotY: 22);

    expect((cursor.width, cursor.height), (32, 23));
    expect(img.decodePng(cursor.png)!.getPixel(31, 22).a, 0);
  });

  test('a cursor without trailing padding keeps its size and edge pixel', () {
    final image = img.Image(width: 32, height: 48, numChannels: 4)
      ..setPixelRgba(31, 47, 20, 40, 60, 255);
    final cursor = encodeWebCursor(image, hotX: 5, hotY: 7);

    expect((cursor.width, cursor.height), (32, 48));
    expect(img.decodePng(cursor.png)!.getPixel(31, 47).toList(),
        [20, 40, 60, 255]);
  });

  test('single-axis padding and one-pixel cursors retain visible pixels', () {
    for (final size in [(8, 4, 3, 4), (4, 8, 4, 3), (1, 1, 1, 1)]) {
      final image = img.Image(width: size.$1, height: size.$2, numChannels: 4)
        ..setPixelRgba(size.$3 - 1, size.$4 - 1, 10, 20, 30, 255);
      final cursor = encodeWebCursor(image, hotX: 0, hotY: 0);

      expect((cursor.width, cursor.height), (size.$3, size.$4));
      expect(
          img
              .decodePng(cursor.png)!
              .getPixel(size.$3 - 1, size.$4 - 1)
              .toList(),
          [10, 20, 30, 255]);
    }
  });
}
