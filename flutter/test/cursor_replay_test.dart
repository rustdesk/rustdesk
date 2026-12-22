import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_custom_cursor/flutter_custom_cursor.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/generated_bridge.dart' show CursorShape;
import 'package:flutter_hbb/mobile/widgets/floating_mouse.dart' as floating;
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/native/custom_cursor.dart';
import 'package:flutter_hbb/utils/image.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:uuid/uuid.dart';

/// Stands in for the core, which keeps every shape the peer sent.
class _Cursor extends CursorModel {
  _Cursor(FFI ffi) : super(WeakReference(ffi));
  final core = <String, CursorShape>{};
  final fetched = <String>[];
  @override
  Future<CursorShape?> fetchCursorShape(String id) {
    fetched.add(id);
    return Future.value(core[id]);
  }

  Future<void> get nextUpdate {
    final ready = Completer<void>();
    addListener(ready.complete);
    return ready.future.whenComplete(() => removeListener(ready.complete));
  }

  @override
  bool get showsRemoteCursor => false;
}

String? _key(MouseCursor cursor) =>
    cursor is FlutterCustomMemoryImageCursor ? cursor.key : null;

class _FFI extends Fake implements FFI {
  _FFI() {
    ffiModel = FfiModel(WeakReference(this));
    cursorModel = _Cursor(this);
  }
  @override
  final SessionID sessionId = const Uuid().v4obj();
  @override
  late final FfiModel ffiModel;
  @override
  late final CursorModel cursorModel;
  @override
  final canvasModel = _Canvas();
  _Cursor get cursor => cursorModel as _Cursor;
}

class _Canvas extends Fake implements CanvasModel {
  @override
  final ViewStyle viewStyle = ViewStyle.defaultViewStyle();
}

class _WindowPeer extends FfiModel {
  _WindowPeer(FFI ffi) : super(WeakReference(ffi));

  @override
  handleMsgBox(Map<String, dynamic> evt, SessionID sessionId, String peerId) {}

  @override
  handlePeerInfo(Map<String, dynamic> evt, String peerId, bool isCache) async {}
}

Uint8List _pixels(int size, int seed) =>
    Uint8List.fromList(List.generate(size * size * 4, (i) => (i + seed) % 256));

/// A shape as the core delivers it, and keeps it.
Future<void> _feed(_FFI ffi, String id,
    {int size = 8, int seed = 0, double scale = 0}) {
  final pixels = _pixels(size, seed);
  ffi.cursor.core[id] = CursorShape(
      hotx: 0,
      hoty: 0,
      width: size,
      height: size,
      scale: scale,
      colors: pixels);
  return ffi.ffiModel.handleCursorData(id, 0, 0, size, size, pixels, scale);
}

void _select(_FFI ffi, String id) {
  final evt = {'id': id};
  ffi.ffiModel.updateLastCursorId(evt);
  ffi.ffiModel.handleCursorId(evt);
}

Future<void> _settle() async {
  for (var i = 0; i < 2; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final channel = Platform.isWindows
      ? SystemChannels.mouseCursor
      : const MethodChannel('flutter_custom_cursor');
  final registered = <String>[];
  final deleted = <String>[];
  late _FFI ffi;
  setUp(() {
    binding.platformDispatcher.views.single.devicePixelRatio = 1;
    registered.clear();
    deleted.clear();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel,
        (call) async {
      final args = call.arguments as Map<dynamic, dynamic>;
      if (call.method.startsWith('createCustomCursor')) {
        registered.add(args['name'] as String);
        return args['name'];
      }
      if (call.method.startsWith('deleteCustomCursor')) {
        deleted.add(args['name'] as String);
      }
      return null;
    });
    ffi = _FFI();
  });
  tearDown(() {
    binding.platformDispatcher.views.single.resetDevicePixelRatio();
    ffi.cursorModel.disposeImages();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
  });

  test(
      'only the shape in use keeps an image, and a shape its native cursor holds '
      'keeps no pixels', () async {
    final cursor = ffi.cursorModel;
    for (var round = 0; round < 3; round++) {
      for (final (id, seed) in [('1', 1), ('2', 2), ('3', 3)]) {
        await _feed(ffi, id, seed: seed);
        buildCursorOfCache(cursor, 1.0, cursor.cache);
        await _settle();
      }
    }
    expect(ffi.cursorModel.shapeIds, ['3']);
    for (final id in ['1', '2']) {
      expect(ffi.cursorModel.cachedShape(id)!.hasPixels, isFalse);
    }
    expect(ffi.cursor.fetched, isEmpty);
  });

  test('the shape in use keeps its pixels, and a new raster is made at once',
      () async {
    final cursor = ffi.cursorModel;
    await _feed(ffi, '1', size: 32);
    buildCursorOfCache(cursor, 1.0, cursor.cache);
    await _settle();
    expect(cursor.cache!.hasPixels, isTrue);
    expect(buildCursorOfCache(cursor, 0.5, cursor.cache),
        isNot(MouseCursor.defer));
    await _settle();
    expect(ffi.cursor.fetched, isEmpty, reason: 'nothing had to be decoded');
    expect(registered.length, 2);
    expect(cursor.cache!.scale, 0.5);

    await _feed(ffi, '2');
    expect(cursor.cachedShape('1')!.hasPixels, isFalse,
        reason: 'switched away from, a shape keeps no pixels');
    _select(ffi, '1');
    expect(buildCursorOfCache(cursor, 0.5, cursor.cache),
        isNot(MouseCursor.defer));
    await _settle();
    expect(registered.length, 2, reason: 'its native cursor is still there');
    expect(ffi.cursor.fetched, isEmpty);
  });

  test('native cursors stay for the session, every raster of every shape',
      () async {
    // A delete frees nothing on Windows, so none is deleted before the session ends.
    final cursor = ffi.cursorModel;
    for (var i = 0; i < 100; i++) {
      await _feed(ffi, '$i', size: 32);
      buildCursorOfCache(cursor, 1.0, cursor.cache);
      await _settle();
    }
    expect(deleted, isEmpty);
    expect(cursor.cachedKeys.length, 100);

    _select(ffi, '0');
    expect(_key(buildCursorOfCache(cursor, 1.0, cursor.cache)),
        cursor.nativeKey(cursor.cache!, 1.0, devicePixelRatio: 1.0));
    await _settle();
    expect(ffi.cursor.fetched, isEmpty, reason: 'its cursor is still there');
    expect(registered.length, 100);
  });

  test('invalid density clears the cursor until a valid shape arrives',
      () async {
    final cursor = ffi.cursorModel;
    await _feed(ffi, '1');
    expect(cursor.image, isNotNull);
    await _feed(ffi, '2', scale: -1);
    expect(cursor.image, isNull);
    expect(cursor.cache, isNull);
    await _feed(ffi, '2', size: 16, scale: 2);
    expect(cursor.image?.width, 16);
    expect(cursor.cache?.pixelRatio, 2);
  });

  test('a new raster of a shape without pixels keeps the cursor shown before',
      () async {
    final cursor = ffi.cursorModel;
    await _feed(ffi, '1', size: 32, scale: 2.0);
    buildCursorOfCache(cursor, 1.0, cursor.cache);
    await _settle();
    await _feed(ffi, '2', size: 32);
    final shown = _key(buildCursorOfCache(cursor, 1.0, cursor.cache));
    await _settle();
    _select(ffi, '1'); // its native cursor held its pixels, so they went
    expect(_key(buildCursorOfCache(cursor, 0.5, cursor.cache)), shown);
    await ffi.cursor.nextUpdate;
    expect(ffi.cursor.fetched, ['1']);
    expect(cursor.cache!.pixelRatio, 2.0);
    expect(cursor.cache!.width, 32);
    expect(_key(buildCursorOfCache(cursor, 0.5, cursor.cache)),
        cursor.nativeKey(cursor.cache!, 0.5, devicePixelRatio: 1.0));
  });

  testWidgets(
      'the floating cursor keeps its size while a 2x shape reloads',
      (tester) => tester.runAsync(() async {
            await _feed(ffi, '1', size: 64, scale: 2);
            await _feed(ffi, '2', size: 32, scale: 1);
            _select(ffi, '1');
            final restored = ffi.cursor.nextUpdate;
            await tester.pumpWidget(ChangeNotifierProvider<CursorModel>.value(
                value: ffi.cursorModel, child: floating.CursorPaint(scale: 1)));

            void expectCursor(int width) {
              final paint = tester
                  .widget<CustomPaint>(find.byType(CustomPaint))
                  .painter as ImagePainter;
              expect(paint.image!.width, width);
              expect(width * paint.scale, 32);
            }

            expectCursor(32);
            await restored;
            await tester.pump();
            expect(ffi.cursor.fetched, ['1']);
            expectCursor(64);
            expect(ffi.cursorModel.shapeIds, ['1']);
          }));

  test('a moved tab carries the id in use, and its window asks the core',
      () async {
    await _feed(ffi, '1', size: 16);
    await _feed(ffi, '2');
    await _feed(ffi, '1', size: 16);
    final carried = ffi.ffiModel.cachedPeerData.toString();
    expect(carried, isNot(contains('colors')));
    final snapshot = CachedPeerData.fromString(carried)!;
    expect(snapshot.lastCursorId['id'], '1',
        reason: 'a shape arriving is the shape in use');

    for (final live in [false, true]) {
      final moved = _FFI();
      addTearDown(moved.cursorModel.disposeImages);
      moved.cursor.core.addAll(ffi.cursor.core);
      final peer = _WindowPeer(moved);
      if (live) peer.cachedPeerData.lastCursorId = {'id': '2'};
      await peer.handleCachedPeerData(snapshot, 'peer');
      if (moved.cursor.image == null) await moved.cursor.nextUpdate;
      expect(moved.cursor.fetched, [live ? '2' : '1']);
      expect(moved.cursorModel.image?.width, live ? 8 : 16);
    }
  });

  test('a tab closing does not delete the cursors of another tab', () async {
    final other = _FFI();
    addTearDown(other.cursorModel.disposeImages);
    while (preDefaultCursor.cache == null) {
      await _settle();
    }
    buildCursorOfCache(ffi.cursorModel, 1.0, preDefaultCursor.cache);
    buildCursorOfCache(other.cursorModel, 1.0, preDefaultCursor.cache);
    await _settle();
    expect(registered.toSet().length, 2, reason: 'each tab has its own');

    ffi.cursorModel.clear();
    await _settle();
    expect(other.cursorModel.cachedKeys.single, isNot(isIn(deleted)));
  });
}
