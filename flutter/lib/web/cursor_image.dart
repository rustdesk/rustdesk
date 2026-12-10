import 'dart:math';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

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

({Uint8List png, int width, int height}) trimWebCursor(Uint8List png,
    {required int hotX, required int hotY}) {
  final image = img.decodePng(png);
  if (image == null) {
    throw const FormatException('Invalid PNG for Web cursor');
  }
  // DRM buffers can exceed CSS cursor limits despite containing small artwork.
  // Keep the origin and hotspot; remove only transparent right/bottom padding.
  var width = hotX.clamp(0, image.width - 1) + 1;
  var height = hotY.clamp(0, image.height - 1) + 1;
  for (final pixel in image) {
    if (pixel.a == 0) continue;
    width = max(width, pixel.x + 1);
    height = max(height, pixel.y + 1);
  }
  if (width == image.width && height == image.height) {
    return (png: png, width: width, height: height);
  }
  final cropped = img.copyCrop(image, x: 0, y: 0, width: width, height: height);
  return (
    png: Uint8List.fromList(img.encodePng(cropped)),
    width: width,
    height: height,
  );
}
