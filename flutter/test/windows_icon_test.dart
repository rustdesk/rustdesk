import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;

void main() {
  const iconPaths = [
    'windows/runner/resources/app_icon.ico',
    '../res/icon.ico',
  ];

  for (final path in iconPaths) {
    test('$path supplies native Windows icon sizes', () {
      final decoder = image.IcoDecoder();
      final icon = decoder.startDecode(File(path).readAsBytesSync())!;
      final sizes = <int>{};

      for (var i = 0; i < icon.numFrames; i++) {
        final frame = decoder.decodeFrame(i)!;
        expect(frame.width, frame.height);
        sizes.add(frame.width);
      }

      expect(
        sizes,
        containsAll([16, 20, 24, 30, 32, 36, 40, 48, 60, 64, 72, 80, 96, 256]),
      );
    });
  }
}
