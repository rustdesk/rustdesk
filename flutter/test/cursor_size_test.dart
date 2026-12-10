import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart' show kPrimaryMouseButton;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_custom_cursor/cursor_manager.dart' show CursorManager;
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/pages/remote_page.dart';
import 'package:flutter_hbb/main.dart' show kWindowId;
import 'package:flutter_hbb/mobile/widgets/floating_mouse.dart' as floating;
import 'package:flutter_hbb/models/desktop_render_texture.dart';
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/native/custom_cursor.dart';
import 'package:flutter_hbb/utils/image.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:image/image.dart' as img;
import 'package:provider/provider.dart';
import 'package:uuid/uuid.dart';

class _Canvas extends ChangeNotifier implements CanvasModel {
  _Canvas(String style)
      : viewStyle = ViewStyle(
            style: style,
            width: 200,
            height: 160,
            displayWidth: 400,
            displayHeight: 320);
  @override
  final ViewStyle viewStyle;
  @override
  late WeakReference<FFI> parent;
  @override
  final devicePixelRatio = 1.0;
  @override
  double scale = 0.25;
  @override
  final imageOverflow = false.obs;
  @override
  bool get cursorEmbedded => false;
  @override
  Size get size => const Size(200, 160);
  @override
  double get x => 0;
  @override
  double get y => 0;
  @override
  double get scrollX => 0;
  @override
  double get scrollY => 0;
  @override
  ScrollStyle get scrollStyle => ScrollStyle.scrollauto;
  int localCursorUpdates = 0;
  @override
  void updateLocalCursor(double x, double y) => localCursorUpdates++;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Image extends ChangeNotifier implements ImageModel {
  @override
  bool get useTextureRender => false;
  @override
  ui.Image? get image => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Input extends Fake implements InputModel {
  @override
  final relativeMouseMode = false.obs;
  @override
  final localCursorDisplayScale = Rxn<double>();
}

class _Display extends Display {
  @override
  double scale = 1.0;
}

class _Peer extends Fake implements FfiModel {
  @override
  final pi = PeerInfo();
  @override
  Rect? rect;
  @override
  bool get isPeerLinux => pi.platform == kPeerPlatformLinux;
  @override
  bool get isPeerWindows => pi.platform == kPeerPlatformWindows;
}

class _FFI extends Fake implements FFI {
  _FFI(this.canvasModel) {
    canvasModel.parent = WeakReference(this);
  }
  @override
  final sessionId = UuidValue('00000000-0000-0000-0000-000000000000');
  @override
  final _Canvas canvasModel;
  @override
  final imageModel = _Image();
  @override
  late final textureModel = TextureModel(WeakReference(this));
  @override
  final ffiModel = _Peer();
  @override
  final inputModel = _Input();
  @override
  var id = '';
  @override
  late final cursorModel = CursorModel(WeakReference(this));
}

class _RoutingInput extends InputModel {
  _RoutingInput(super.parent);
  @override
  bool get isViewOnly => false;
  @override
  bool get isViewCamera => false;
  Map<String, dynamic>? lastEvent;
  @override
  Map<String, dynamic>? handleMouse(Map<String, dynamic> evt, Offset offset,
          {bool onExit = false,
          bool moveCanvas = true,
          bool edgeScroll = false}) =>
      lastEvent = processEventToPeer(evt, offset,
          onExit: onExit, moveCanvas: false, edgeScroll: edgeScroll);
}

class _Cursor extends CursorModel {
  _Cursor(this.cache, FFI ffi) : super(WeakReference(ffi));
  @override
  final CursorData cache;
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final view = binding.platformDispatcher.views.single;
  final channel = Platform.isWindows
      ? SystemChannels.mouseCursor
      : const MethodChannel('flutter_custom_cursor');
  final registrations = <Map<dynamic, dynamic>>[];
  setUp(() {
    view.devicePixelRatio = 1;
    registrations.clear();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel,
        (call) async {
      if (!call.method.startsWith('createCustomCursor')) return null;
      final args = call.arguments as Map<dynamic, dynamic>;
      registrations.add(args);
      return args['name'];
    });
  });
  tearDown(() {
    view.resetDevicePixelRatio();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
  });
  for (final scenario in [
    ((4, 64), 0.5, (2, 32)),
    ((64, 16), 0.5, (32, 8)),
    ((64, 1), 0.5, (32, 1)),
    ((64, 1), 0.25, (16, 1)),
    ((8, 8), 0.5, (12, 12)),
    ((4, 64), 1.0, (4, 64)),
    ((1, 256), 2.0, (2, 512)),
  ]) {
    test('native cursor size $scenario',
        () => _checkSize(scenario, registrations));
  }
  test('native raster boundaries rebuild buffers and distinguish cache keys',
      () => _checkRasterTransitions(registrations));
  test('oversized cursor stays visible with a bounded raster and hotspot',
      () async {
    for (final size in [(64, 64), (30, 20), (20, 30)]) {
      await _checkResizeLimits(size, registrations);
      registrations.clear();
    }
  });
  for (final pattern in [
    ([128, 0, 0, 128], 128),
    ([255, 0, 0, 255, 0, 0, 0, 0], 127),
  ]) {
    test('Windows peer cursor alpha survives resizing $pattern',
        () => _checkWindowsPeerAlpha(pattern, registrations));
  }
  for (final (style, zoom) in [
    (kRemoteViewStyleOriginal, false),
    (kRemoteViewStyleAdaptive, false),
    (kRemoteViewStyleAdaptive, true),
    (kRemoteViewStyleCustom, false),
    (kRemoteViewStyleCustom, true),
  ]) {
    for (final density
        in style == kRemoteViewStyleAdaptive ? [0.0, 2.0] : [0.0]) {
      testWidgets(
          '$style zoom=$zoom density=$density uses live DPR and peer display scale',
          (tester) => tester.runAsync(() => _checkView(
              tester, (style, zoom), registrations,
              density: density)));
    }
  }
  testWidgets(
      'unzoomed predefined cursors keep their native size on HiDPI',
      (tester) => tester.runAsync(() async {
            final ffi = _FFI(_Canvas(kRemoteViewStyleAdaptive));
            final cursor = ffi.cursorModel;
            addTearDown(() => _dispose(cursor));
            addTearDown(ffi.canvasModel.dispose);
            tester.view.devicePixelRatio = 2;
            while (preDefaultCursor.cache == null ||
                preForbiddenCursor.cache == null) {
              await Future<void>.delayed(Duration.zero);
            }
            for (final (peer, keyboard, pixels) in [
              (kPeerPlatformAndroid, true, 32),
              (kPeerPlatformWindows, false, 32),
              (kPeerPlatformMacOS, false, 64),
            ]) {
              ffi.ffiModel.pi.platform = peer;
              await _pumpCursor(tester, cursor, keyboard: keyboard);
              await _ensureRegistered(cursor);
              _expectSize(registrations.last, (pixels, pixels));
            }
            await tester.pumpWidget(const SizedBox.shrink());
          }));
  testWidgets(
      'passive hover resizes the native cursor across Linux displays',
      (tester) => tester.runAsync(() async {
            final canvas = _Canvas(kRemoteViewStyleOriginal)..scale = 1;
            final ffi = _FFI(canvas);
            (ffi.ffiModel as _Peer).rect = const Rect.fromLTWH(0, 0, 200, 160);
            ffi.ffiModel.pi
              ..platform = kPeerPlatformLinux
              ..currentDisplay = kAllDisplayValue
              ..displays.addAll([
                Display()..width = 100,
                _Display()
                  ..x = 100
                  ..width = 200
                  ..scale = 2,
              ]);
            final data = await _data((32, 32));
            final cursor = _Cursor(data, ffi);
            addTearDown(() => _dispose(cursor));
            addTearDown(data.releasePixels);
            addTearDown(canvas.dispose);
            await _pumpCursor(tester, cursor);
            final mouse =
                await tester.createGesture(kind: ui.PointerDeviceKind.mouse);
            await mouse.addPointer(location: const Offset(20, 20));
            await tester.pump();
            await _ensureRegistered(cursor);
            _expectSize(registrations.last, (32, 32));
            await mouse.moveTo(const Offset(150, 20));
            await tester.pump();
            await _ensureRegistered(cursor);
            _expectSize(registrations.last, (16, 16));
            await mouse.removePointer();
            await tester.pumpWidget(const SizedBox.shrink());
          }));
  testWidgets(
      'Retina overlay and floating mouse keep logical size and hotspot',
      (tester) => tester.runAsync(() async {
            final canvas = _Canvas(kRemoteViewStyleAdaptive)..scale = 0.5;
            final ffi = _FFI(canvas);
            ffi.ffiModel.pi
              ..platform = kPeerPlatformMacOS
              ..currentDisplay = 0
              ..displays.add(_Display()..scale = 2);
            final cursor = ffi.cursorModel;
            addTearDown(canvas.dispose);
            addTearDown(cursor.disposeImages);
            await cursor
                .updateCursorPosition({'x': '40', 'y': '24'}, 'overlay');
            for (final (side, density) in [(32, 0.0), (64, 2.0)]) {
              cursor.id = '$side';
              final hotspot = side ~/ 4;
              await cursor.updateCursorData('$side', hotspot, hotspot, side,
                  side, Uint8List(side * side * 4),
                  pixelRatio: density);
              await tester.pumpWidget(MediaQuery(
                data: const MediaQueryData(devicePixelRatio: 2),
                child: MultiProvider(providers: [
                  ChangeNotifierProvider<CanvasModel>.value(value: canvas),
                  ChangeNotifierProvider<CursorModel>.value(value: cursor),
                ], child: CursorPaint(id: 'overlay', zoomCursor: false.obs)),
              ));
              final paint = tester
                  .widget<CustomPaint>(find.byType(CustomPaint))
                  .painter as ImagePainter;
              expect(paint.image!.width * paint.scale, 32);
              expect(Offset(paint.x + hotspot, paint.y + hotspot) * paint.scale,
                  const Offset(20, 12));
              await tester.pumpWidget(ChangeNotifierProvider<CursorModel>.value(
                  value: cursor, child: floating.CursorPaint(scale: 1.5)));
              final handle = tester
                  .widget<CustomPaint>(find.byType(CustomPaint))
                  .painter as ImagePainter;
              expect(handle.image!.width * handle.scale, 48);
              expect(Offset(handle.x, handle.y) * handle.scale,
                  const Offset(-12, -12));
            }
          }));
  test('display refresh discards the pointer scale without a geometry update',
      () async {
    final canvas = _Canvas(kRemoteViewStyleOriginal);
    final ffi = _FFI(canvas);
    final peer = FfiModel(WeakReference(ffi));
    addTearDown(canvas.dispose);
    addTearDown(peer.dispose);
    peer.pi.platform = kPeerPlatformLinux;
    // Empty geometry exercises the early return without resizing a native session.
    for (final display in [kAllDisplayValue, 0, kAllDisplayValue]) {
      ffi.inputModel.localCursorDisplayScale.value = 2;
      peer.switchToNewDisplay(display, ffi.sessionId, 'size');
      expect(ffi.inputModel.localCursorDisplayScale.value, isNull);
    }
    ffi.inputModel.localCursorDisplayScale.value = 2;
    await peer.updateCurDisplay(ffi.sessionId);
    expect(ffi.inputModel.localCursorDisplayScale.value, isNull);
  });
  testWidgets(
      'routed drag remembers the destination without moving the canvas',
      (tester) => tester.runAsync(() async {
            final canvas = _Canvas(kRemoteViewStyleAdaptive)..scale = 1;
            final ffi = _FFI(canvas);
            (ffi.ffiModel as _Peer).rect = const Rect.fromLTWH(0, 0, 800, 320);
            ffi.ffiModel.pi
              ..platform = kPeerPlatformLinux
              ..currentDisplay = kAllDisplayValue
              ..displays.addAll([
                Display()..width = 400,
                _Display()
                  ..x = 400
                  ..width = 800
                  ..scale = 2,
              ]);
            final input = _RoutingInput(WeakReference(ffi));
            // Relative mode never starts; close its observer without native teardown.
            addTearDown(input.relativeMouseMode.close);
            addTearDown(ffi.cursorModel.dispose);
            addTearDown(canvas.dispose);
            _mockRoutingWindow(tester);
            final origin =
                Offset(CanvasModel.leftToEdge, CanvasModel.topToEdge);
            final start = origin + const Offset(10, 10);
            input.onPointHoverImage(PointerHoverEvent(
                kind: ui.PointerDeviceKind.mouse, position: start));
            input.onPointDownImage(PointerDownEvent(
                kind: ui.PointerDeviceKind.mouse,
                position: start,
                buttons: kPrimaryMouseButton));
            input.onPointMoveImage(PointerMoveEvent(
                kind: ui.PointerDeviceKind.mouse,
                position: start,
                buttons: kPrimaryMouseButton));
            await Future<void>.delayed(Duration.zero);
            final localUpdates = canvas.localCursorUpdates;
            input.onPointMoveImage(PointerMoveEvent(
                kind: ui.PointerDeviceKind.mouse,
                position: origin + const Offset(325, 30),
                buttons: kPrimaryMouseButton));
            expect(
                (input.lastEvent?['x'], input.lastEvent?['y']), ('450', '60'));
            expect(input.localCursorDisplayScale.value, 2);
            expect(canvas.localCursorUpdates, localUpdates);
          }));
}

void _mockRoutingWindow(WidgetTester tester) {
  const windows = MethodChannel('mixin.one/flutter_multi_window');
  const events = MethodChannel('mixin.one/flutter_multi_window_channel');
  final previousWindowId = kWindowId;
  kWindowId = 1;
  final destination = RemoteWindowCoords(
      const Rect.fromLTWH(300, 0, 200, 160),
      CanvasCoords()
        ..scale = 0.5
        ..size = const Size(200, 160),
      CursorCoords(),
      const Rect.fromLTWH(400, 0, 400, 320));
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(events, (call) async {
    expect(call.method, kWindowEventRemoteWindowCoords);
    return jsonEncode([jsonEncode(destination.toJson())]);
  });
  messenger.setMockMethodCallHandler(windows, (call) async {
    expect(call.method, 'getFrame');
    return {'x': 0.0, 'y': 0.0, 'width': 200.0, 'height': 160.0};
  });
  addTearDown(() {
    kWindowId = previousWindowId;
    messenger.setMockMethodCallHandler(windows, null);
    messenger.setMockMethodCallHandler(events, null);
  });
}

Future<CursorData> _data((int, int) size,
    {Offset hotspot = Offset.zero, double density = 0}) async {
  final image = img.Image(width: size.$1, height: size.$2, numChannels: 4);
  for (final pixel in image) {
    pixel.setRgba(64, 32, 16, 255);
  }
  image.getPixel(0, 0).setRgba(255, 0, 0, 128);
  final codec =
      await ui.instantiateImageCodec(Uint8List.fromList(img.encodePng(image)));
  final nativeImage = (await codec.getNextFrame()).image;
  codec.dispose();
  return CursorData(
      peerId: 'size',
      id: '$size-$density',
      nativeImage: nativeImage,
      scale: 1,
      hotxOrigin: hotspot.dx,
      hotyOrigin: hotspot.dy,
      width: size.$1,
      height: size.$2,
      pixelRatio: density);
}

Future<void> _dispose(CursorModel cursor) async {
  for (final key in cursor.cachedKeys) {
    await deleteCustomCursor(key);
  }
  cursor.dispose();
}

Future<void> _ensureRegistered(CursorModel cursor) => Future.wait(
    cursor.cachedKeys.map(CursorManager.instance.ensureCursorRegistered));

Future<void> _checkWindowsPeerAlpha(
    (List<int>, int) pattern, List<Map<dynamic, dynamic>> registrations) async {
  const sourceSize = 64;
  const dpr = 2.0;
  const channels = 4;
  final ffi = _FFI(_Canvas(kRemoteViewStyleAdaptive));
  ffi.ffiModel.pi.platform = kPeerPlatformWindows;
  final cursor = CursorModel(WeakReference<FFI>(ffi))..id = 'alpha';
  addTearDown(() => _dispose(cursor));
  addTearDown(cursor.disposeImages);
  addTearDown(ffi.canvasModel.dispose);
  await cursor.updateCursorData(
      'alpha',
      0,
      0,
      sourceSize,
      sourceSize,
      Uint8List.fromList(List.generate(sourceSize * sourceSize * channels,
          (i) => pattern.$1[i % pattern.$1.length])));
  buildCursorOfCache(cursor, 1.0 / dpr, cursor.cache);
  await _ensureRegistered(cursor);
  final args = registrations.single;
  final targetSize = (sourceSize / dpr).ceil();
  _expectSize(args, (targetSize, targetSize));
  final bytes = args['buffer'] as Uint8List;
  if (Platform.isWindows) {
    expect(bytes.sublist(0, channels), [0, 0, pattern.$1.first, pattern.$2]);
  } else {
    final pixel = img.decodePng(bytes)!.getPixel(0, 0);
    expect([pixel.r, pixel.g, pixel.b, pixel.a],
        [pattern.$1.first, 0, 0, pattern.$2]);
  }
}

Future<void> _checkSize(((int, int), double, (int, int)) scenario,
    List<Map<dynamic, dynamic>> registrations) async {
  final ffi = _FFI(_Canvas(kRemoteViewStyleAdaptive));
  final source = scenario.$1;
  final data = await _data(source,
      hotspot: Offset((source.$1 - 1).toDouble(), (source.$2 - 1).toDouble()));
  final cursor = _Cursor(data, ffi);
  addTearDown(() => _dispose(cursor));
  addTearDown(data.nativeImage.dispose);
  addTearDown(ffi.canvasModel.dispose);
  buildCursorOfCache(cursor, scenario.$2, cursor.cache);
  await _ensureRegistered(cursor);
  final (width, height) = scenario.$3;
  final args = registrations.single;
  final padded = Platform.isLinux && width != height;
  final side = width > height ? width : height;
  _expectSize(args, padded ? (side, side) : (width, height));
  if (padded) {
    final bitmap = img.decodePng(args['buffer'] as Uint8List)!;
    expect(bitmap.getPixel(width - 1, height - 1).a, 255);
    expect(args['hotY'], lessThan(height));
    expect(bitmap.where((p) => p.x >= width || p.y >= height).map((p) => p.a),
        everyElement(0));
  }
}

void _expectSize(Map<dynamic, dynamic> args, (int, int) expected) {
  expect((args['width'], args['height']), expected);
  final bytes = args['buffer'] as Uint8List;
  if (Platform.isWindows) {
    const channels = 4;
    expect(bytes.length, expected.$1 * expected.$2 * channels);
  } else {
    final bitmap = img.decodePng(bytes)!;
    expect((bitmap.width, bitmap.height), expected);
  }
}

Future<void> _checkRasterTransitions(
    List<Map<dynamic, dynamic>> registrations) async {
  const delta = 3e-8;
  const scaleBelowHalfPixel = 32.5 / 64 - delta;
  const scaleAboveHalfPixel = 32.5 / 64 + delta;
  const scaleAboveOne = 64.5 / 64 + delta;
  final ffi = _FFI(_Canvas(kRemoteViewStyleAdaptive));
  final data = await _data((64, 64));
  final cursor = _Cursor(data, ffi);
  addTearDown(() => _dispose(cursor));
  addTearDown(data.nativeImage.dispose);
  addTearDown(ffi.canvasModel.dispose);
  for (final (scale, expected) in [
    (scaleAboveOne, (65, 65)),
    (scaleBelowHalfPixel, (32, 32)),
    (scaleAboveHalfPixel, (33, 33)),
    (1.0, (64, 64)),
    (scaleAboveOne, (65, 65)),
    (1.0, (64, 64)),
  ]) {
    buildCursorOfCache(cursor, scale, cursor.cache);
    await _ensureRegistered(cursor);
    final key = cursor.nativeKey(cursor.cache, scale, devicePixelRatio: 1.0);
    _expectSize(
        registrations.singleWhere((args) => args['name'] == key), expected);
  }
  expect(registrations.length, 4);
}

Future<void> _checkResizeLimits(
    (int, int) size, List<Map<dynamic, dynamic>> registrations) async {
  const maxSide = 512;
  final sourceLongEdge = size.$1 > size.$2 ? size.$1 : size.$2;
  final validScale = maxSide / sourceLongEdge;
  final ffi = _FFI(_Canvas(kRemoteViewStyleAdaptive));
  const hotspot = Offset(4, 7);
  final data = await _data(size, hotspot: hotspot);
  final cursor = _Cursor(data, ffi);
  addTearDown(() => _dispose(cursor));
  addTearDown(data.nativeImage.dispose);
  addTearDown(ffi.canvasModel.dispose);
  expect(buildCursorOfCache(cursor, validScale * 1.25, cursor.cache),
      isNot(MouseCursor.defer));
  await _ensureRegistered(cursor);
  final raster =
      ((size.$1 * validScale).round(), (size.$2 * validScale).round());
  final cacheHotspot = (hotspot.dx * validScale, hotspot.dy * validScale);
  final encodedHotspot =
      (hotspot.dx * raster.$1 / size.$1, hotspot.dy * raster.$2 / size.$2);
  final nativeHotspot = Platform.isWindows || Platform.isLinux
      ? (encodedHotspot.$1.roundToDouble(), encodedHotspot.$2.roundToDouble())
      : encodedHotspot;
  _expectSize(
      registrations.single, Platform.isLinux ? (maxSide, maxSide) : raster);
  expect((registrations.single['hotX'], registrations.single['hotY']),
      nativeHotspot);
  // Fail on a small allocation before reaching unsafe sizes without the guard.
  for (final scale in [
    (maxSide + 1) / sourceLongEdge,
    double.maxFinite,
    double.infinity,
    double.nan,
    0.0,
    -1.0,
  ]) {
    buildCursorOfCache(cursor, scale, cursor.cache);
    await _ensureRegistered(cursor);
    expect(cursor.cache.scale, validScale);
    expect((
      (cursor.cache.width * cursor.cache.scale).round(),
      (cursor.cache.height * cursor.cache.scale).round()
    ), raster);
    expect((cursor.cache.hotx, cursor.cache.hoty), cacheHotspot);
  }
  buildCursorOfCache(cursor, 1.0, cursor.cache);
  await _ensureRegistered(cursor);
  expect(cursor.cache.scale, 1.0);
  _expectSize(registrations.last,
      Platform.isLinux ? (sourceLongEdge, sourceLongEdge) : size);
}

const _viewCases = [
  (1.0, kPeerPlatformMacOS, 2.0),
  (1.25, kPeerPlatformLinux, 2.0),
  (2.0, kPeerPlatformMacOS, 1.0),
  (2.0, kPeerPlatformWindows, 1.0),
];

Future<void> _pumpCursor(WidgetTester tester, CursorModel cursor,
    {bool zoom = false, bool keyboard = true}) {
  final ffi = cursor.parent.target!;
  return tester.pumpWidget(MediaQuery(
    data: MediaQueryData(devicePixelRatio: tester.view.devicePixelRatio),
    child: Directionality(
      textDirection: TextDirection.ltr,
      child: MultiProvider(
          providers: [
            ChangeNotifierProvider<ImageModel>.value(value: ffi.imageModel),
            ChangeNotifierProvider<CanvasModel>.value(value: ffi.canvasModel),
            ChangeNotifierProvider<CursorModel>.value(value: cursor),
          ],
          child: ImagePaint(
              ffi: ffi,
              id: 'size',
              zoomCursor: zoom.obs,
              cursorOverImage: true.obs,
              keyboardEnabled: keyboard.obs,
              remoteCursorMoved: false.obs)),
    ),
  ));
}

Future<void> _checkView(WidgetTester tester, (String, bool) mode,
    List<Map<dynamic, dynamic>> registrations,
    {required double density}) async {
  const sourceSize = 64, customScale = 4.0;
  final canvas = _Canvas(mode.$1);
  final ffi = _FFI(canvas);
  final display = _Display();
  ffi.ffiModel.pi.displays.addAll([Display(), display]);
  ffi.ffiModel.pi.currentDisplay = 1;
  final data = await _data((sourceSize, sourceSize), density: density);
  final cursor = _Cursor(data, ffi);
  addTearDown(() => _dispose(cursor));
  addTearDown(data.nativeImage.dispose);
  addTearDown(canvas.dispose);
  addTearDown(tester.view.resetDevicePixelRatio);
  for (final (dpr, peer, peerScale) in _viewCases) {
    ffi.ffiModel.pi.platform = peer;
    display.scale = peerScale;
    canvas.scale = mode.$1 == kRemoteViewStyleCustom
        ? customScale / dpr
        : mode.$1 == kRemoteViewStyleOriginal
            ? 1.0 / dpr
            : canvas.viewStyle.scale;
    tester.view.devicePixelRatio = dpr;
    await _pumpCursor(tester, cursor, zoom: mode.$2);
    await _ensureRegistered(cursor);
    final video = tester.widget<CustomPaint>(find.byType(CustomPaint)).painter
        as ImagePainter;
    var expectedScale = Platform.isWindows
        ? mode.$2 || mode.$1 == kRemoteViewStyleOriginal
            ? video.scale * dpr
            : 1.0
        : mode.$2 || mode.$1 == kRemoteViewStyleOriginal
            ? video.scale
            : 1.0;
    if (density == 0 && peer == kPeerPlatformMacOS) {
      expectedScale = mode.$1 == kRemoteViewStyleOriginal
          ? peerScale / (Platform.isWindows ? 1 : dpr)
          : !mode.$2
              ? (Platform.isWindows ? dpr : 1.0)
              : expectedScale * peerScale;
    } else if (density == 0 &&
        (peer == kPeerPlatformLinux || peer == kPeerPlatformWindows) &&
        !mode.$2 &&
        mode.$1 != kRemoteViewStyleOriginal) {
      expectedScale = 1.0 / peerScale / (Platform.isWindows ? 1 : dpr);
    } else if (density > 0 && !mode.$2 && mode.$1 != kRemoteViewStyleOriginal) {
      expectedScale = (Platform.isWindows ? dpr : 1.0) / density;
    }
    const minimumScale = kMinCursorSize / sourceSize;
    if (expectedScale != 1 && expectedScale < minimumScale) {
      expectedScale = minimumScale;
    }
    expect(cursor.cache.scale, closeTo(expectedScale, 1e-9));
    final w = Platform.isWindows
        ? (sourceSize * expectedScale).round()
        : Platform.isLinux
            ? (sourceSize * expectedScale).round() * dpr.ceil()
            : (sourceSize * expectedScale * dpr).round();
    final key = cursor.nativeKey(cursor.cache, cursor.cache.scale,
        devicePixelRatio: dpr);
    _expectSize(registrations.singleWhere((v) => v['name'] == key), (w, w));
  }
  await tester.pumpWidget(const SizedBox.shrink());
}
