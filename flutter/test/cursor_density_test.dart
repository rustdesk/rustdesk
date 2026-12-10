import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:uuid/uuid.dart';

class _Session extends Fake implements FFI {
  @override
  String id = 'density';
  @override
  final sessionId = const Uuid().v4obj();
  @override
  late final ffiModel = FfiModel(WeakReference(this));
  @override
  late final cursorModel = CursorModel(WeakReference(this));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('only Web needs an encoded cursor for registration and resizing',
      () async {
    final session = _Session();
    final cursor = session.cursorModel;
    addTearDown(cursor.disposeImages);
    const size = 32;
    await session.ffiModel
        .handleCursorData('1', 0, 0, size, size, Uint8List(size * size * 4));
    final cache = cursor.cache!;
    if (kIsWeb) {
      expect(img.decodePng(cache.data!)!.width, size);
      cursor.nativeKey(cache, 0.5);
      expect(img.decodePng(cache.data!)!.width, size ~/ 2);
    } else {
      expect(cache.nativeImage.width, size);
      expect(cache.data, isNull);
    }
  });

  test('invalid density clears the selected image until a valid shape arrives',
      () async {
    final session = _Session();
    final cursor = session.cursorModel;
    addTearDown(cursor.disposeImages);
    final pixels = Uint8List(8 * 8 * 4);
    Future<void> receive(String id, double density) async =>
        await session.ffiModel
            .handleCursorData(id, 0, 0, 8, 8, pixels, density);
    await receive('1', 0);
    expect(cursor.image, isNotNull);
    await receive('2', -1);
    expect(cursor.image, isNull);
    expect(cursor.cache, isNull);
    await receive('2', 2);
    expect(cursor.image, isNotNull);
    expect(cursor.cache?.pixelRatio, 2);
  });
}
