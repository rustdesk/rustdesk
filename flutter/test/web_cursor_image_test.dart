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

  test('a Retina hand at 250% fits the CSS limit after trimming', () {
    final hand = img.Image(width: 64, height: 64, numChannels: 4)
      ..setPixelRgba(49, 57, 255, 255, 255, 255);
    final cursor =
        encodeWebCursor(resizeWebCursor(hand, 160, 160), hotX: 65, hotY: 40);
    final png = img.decodePng(cursor.png)!;
    expect((png.width, png.height), (110, 128));
    expect((cursor.hotX.round(), cursor.hotY.round()), (57, 35));
  });

  test('CSS cursors retain the last visible pixel with or without padding', () {
    for (final (width, height, x, y) in [
      (32, 48, 31, 47),
      (8, 4, 2, 3),
      (4, 8, 3, 2),
      (1, 1, 0, 0),
    ]) {
      final image = img.Image(width: width, height: height, numChannels: 4)
        ..setPixelRgba(x, y, 10, 20, 30, 255);
      final cursor = encodeWebCursor(image, hotX: 0, hotY: 0);

      expect((cursor.width, cursor.height), (x + 1, y + 1));
      expect(img.decodePng(cursor.png)!.getPixel(x, y).toList(),
          [10, 20, 30, 255]);
    }
  });
}
