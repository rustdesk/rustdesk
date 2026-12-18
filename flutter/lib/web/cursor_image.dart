import 'dart:math';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

// Chromium and Firefox ignore CSS cursor images larger than 128 x 128.
const _maxCssCursorSize = 128;

img.Image cursorImageFromRgba(Uint8List rgba, int width, int height) =>
    img.Image.fromBytes(
        width: width,
        height: height,
        bytes: rgba.buffer,
        bytesOffset: rgba.offsetInBytes,
        order: img.ChannelOrder.rgba);

img.Image decodeWebCursor(Uint8List rgba, int width, int height,
    {required bool premultiplied}) {
  final image = cursorImageFromRgba(rgba, width, height);
  if (premultiplied) {
    // XFixes and DRM supply premultiplied channels. PNG uses straight alpha.
    for (final pixel in image) {
      final alpha = pixel.a;
      final maxValue = pixel.maxChannelValue;
      if (alpha == 0 || alpha == maxValue) continue;
      num straight(num channel) =>
          min(maxValue, (channel * maxValue / alpha).round());
      pixel.setRgba(
          straight(pixel.r), straight(pixel.g), straight(pixel.b), alpha);
    }
  }
  return image;
}

img.Image resizeWebCursor(img.Image image, int width, int height) {
  if (width >= image.width && height >= image.height) {
    return img.copyResize(image,
        width: width, height: height, interpolation: img.Interpolation.average);
  }
  final resized = img.Image(width: width, height: height, numChannels: 4);
  // Weight colors by alpha so transparent pixels do not darken the PNG.
  for (final pixel in resized) {
    final x = pixel.x * image.width ~/ width;
    final y = pixel.y * image.height ~/ height;
    final sampleWidth = max(1, (pixel.x + 1) * image.width ~/ width - x);
    final sampleHeight = max(1, (pixel.y + 1) * image.height ~/ height - y);
    final samples = image.getRange(x, y, sampleWidth, sampleHeight);
    num r = 0;
    num g = 0;
    num b = 0;
    num a = 0;
    while (samples.moveNext()) {
      final sample = samples.current;
      r += sample.r * sample.a;
      g += sample.g * sample.a;
      b += sample.b * sample.a;
      a += sample.a;
    }
    if (a > 0) {
      pixel.setRgba(r / a, g / a, b / a, a / (sampleWidth * sampleHeight));
    }
  }
  return resized;
}

img.Image trimCursorPadding(img.Image image,
    {required int hotX, required int hotY}) {
  // Keep the origin and hotspot; remove only transparent right/bottom padding.
  var width = hotX.clamp(0, image.width - 1) + 1;
  var height = hotY.clamp(0, image.height - 1) + 1;
  for (final pixel in image) {
    if (pixel.a == 0) continue;
    width = max(width, pixel.x + 1);
    height = max(height, pixel.y + 1);
  }
  return width == image.width && height == image.height
      ? image
      : img.copyCrop(image, x: 0, y: 0, width: width, height: height);
}

({Uint8List png, int width, int height, double hotX, double hotY})
    encodeWebCursor(img.Image image, {required num hotX, required num hotY}) {
  final cropped =
      trimCursorPadding(image, hotX: hotX.round(), hotY: hotY.round());
  final longEdge = max(cropped.width, cropped.height);
  int fit(int side) => max(1, (side * _maxCssCursorSize / longEdge).round());
  final raster = longEdge > _maxCssCursorSize
      ? resizeWebCursor(cropped, fit(cropped.width), fit(cropped.height))
      : cropped;
  return (
    png: img.encodePng(raster),
    width: raster.width,
    height: raster.height,
    hotX: hotX * (raster.width / cropped.width),
    hotY: hotY * (raster.height / cropped.height),
  );
}
