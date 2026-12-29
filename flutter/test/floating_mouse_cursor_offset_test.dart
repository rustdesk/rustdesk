import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart' show isMobile;
import 'package:flutter_hbb/common/widgets/remote_input.dart';
import 'package:flutter_hbb/mobile/widgets/floating_mouse.dart';
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

class _FfiModel extends Fake implements FfiModel {
  @override
  bool get touchMode => false;

  @override
  late VirtualMouseMode virtualMouseMode = VirtualMouseMode(this);

  @override
  bool get isPeerAndroid => false;

  @override
  Rect? displaysRect() => null;
}

class _Canvas extends Fake implements CanvasModel {
  @override
  double get scale => 1.0;

  @override
  double getAdjustY() => 0;
}

class _Input extends Fake implements InputModel {
  final mouseOffsets = <Offset>[];
  final clicks = <(String, MouseButtons)>[];

  @override
  bool get keyboardPerm => true;

  @override
  bool get isViewCamera => false;

  @override
  Future<void> sendMouse(String type, MouseButtons button) async =>
      clicks.add((type, button));

  @override
  Future<void> tapDown(MouseButtons button) => sendMouse('down', button);

  @override
  Future<void> tapUp(MouseButtons button) => sendMouse('up', button);

  @override
  Map<String, dynamic>? handleMouse(
    Map<String, dynamic> evt,
    Offset offset, {
    bool onExit = false,
    bool moveCanvas = true,
    bool edgeScroll = false,
  }) {
    mouseOffsets.add(offset);
    return null;
  }
}

class _Cursor extends Fake implements CursorModel {
  @override
  bool isInRemoteRect(Offset offset) => false;

  @override
  Future<bool> move(double x, double y) async => false;

  @override
  set blockEvents(bool v) {}

  @override
  addBlockedRect(Rect rect) {}

  @override
  removeBlockedRect(Rect rect) {}

  @override
  double get hotx => 0;

  @override
  double get hoty => 0;

  @override
  ui.Image? get image => null;
}

class _Ffi extends Fake implements FFI {
  @override
  final ffiModel = _FfiModel();

  @override
  final canvasModel = _Canvas();

  @override
  InputModel get inputModel => input;

  final input = _Input();

  @override
  late CursorModel cursorModel = _Cursor();
}

void main() {
  // The cursor model is a ChangeNotifier in production, but a fake here, so the
  // provider check that asks for ChangeNotifierProvider would reject it.
  Provider.debugCheckInvalidValueType = null;

  testWidgets('cancelling a double-tap hold releases left', (tester) async {
    final wasMobile = isMobile;
    addTearDown(() => isMobile = wasMobile);
    isMobile = true;
    final ffi = _Ffi();
    await tester.pumpWidget(RawTouchGestureDetectorRegion(
        ffi: ffi, child: const ColoredBox(color: Colors.black)));

    await tester.tapAt(Offset.zero);
    await tester.pump(kDoubleTapMinTime);
    final finger = await tester.startGesture(Offset.zero);
    await tester.pump(kDoubleTapTimeout);
    const down = ('down', MouseButtons.left);
    expect(ffi.input.clicks, [down]);
    await finger.cancel();
    await tester.pump();
    expect(ffi.input.clicks, [down, ('up', MouseButtons.left)]);
  });

  // The handle draws its own arrow, and the canvas draws the peer cursor from
  // the offsets this widget reports. The two only line up while the reported
  // point is the handle position inside the canvas instead of the window.
  testWidgets('virtual mouse reports the handle in canvas coordinates',
      (tester) async {
    const safeArea = Offset(20, 40);
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(left: 20, top: 40);
    addTearDown(tester.view.reset);

    final ffi = _Ffi();
    ffi.ffiModel.virtualMouseMode.setShowVirtualMouse(true);
    await tester.pumpWidget(MaterialApp(
      home: Provider<CursorModel>.value(
        value: ffi.cursorModel,
        child: Padding(
          padding: EdgeInsets.only(left: safeArea.dx, top: safeArea.dy),
          child: Stack(children: [FloatingMouse(ffi: ffi)]),
        ),
      ),
    ));
    await tester.pump();

    final handle = find.byType(CursorPaint);
    expect(handle, findsOneWidget);
    final handleTopLeft = tester.getTopLeft(handle);

    final gesture = await tester.startGesture(
        tester.getCenter(find.byIcon(Icons.drag_indicator)));
    await tester.pump();
    await gesture.moveBy(const Offset(0, -20));
    await tester.pump();

    final reported = ffi.input.mouseOffsets.single;
    expect(reported.dx, moreOrLessEquals(handleTopLeft.dx - safeArea.dx));
    expect(reported.dy, moreOrLessEquals(handleTopLeft.dy - safeArea.dy));

    await gesture.up();
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  // The canvas fills the safe area, beside a cutout on the left.
  Future<_Ffi> pumpBesideCutout(WidgetTester tester) async {
    tester.view.physicalSize = const Size(900, 400);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(left: 44);
    addTearDown(tester.view.reset);

    final ffi = _Ffi();
    ffi.cursorModel = CursorModel(WeakReference(ffi));
    ffi.ffiModel.virtualMouseMode.setShowVirtualMouse(true);
    await tester.pumpWidget(MaterialApp(
      home: Provider<CursorModel>.value(
        value: ffi.cursorModel,
        child: SafeArea(child: Stack(children: [FloatingMouse(ffi: ffi)])),
      ),
    ));
    await tester.pump();
    return ffi;
  }

  // https://github.com/rustdesk/rustdesk/issues/17834
  testWidgets('the virtual mouse blocks the canvas only under itself',
      (tester) async {
    final ffi = await pumpBesideCutout(tester);
    bool blocks(Offset p) => ffi.cursorModel.shouldBlock(p.dx - 44, p.dy);

    final body = tester.getCenter(find.byIcon(Icons.drag_indicator));
    expect(blocks(body), isTrue);
    expect(blocks(body + const Offset(50, 0)), isFalse);
    await tester.tap(find.byIcon(Icons.close));
    await tester.pump();
    expect(blocks(body + const Offset(30, 0)), isFalse);
    expect(
        blocks(tester.getCenter(find.byIcon(Icons.drag_indicator))), isFalse);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a virtual button held for long is released', (tester) async {
    final ffi = await pumpBesideCutout(tester);

    final body = tester.getTopLeft(find.byType(MouseBody));
    final finger = await tester.startGesture(body + const Offset(12, 30));
    await tester.pump(const Duration(seconds: 8));
    await tester.pump();
    await finger.up();
    expect(ffi.input.clicks,
        [('down', MouseButtons.left), ('up', MouseButtons.left)]);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the small mouse stays on screen at the right edge',
      (tester) async {
    await pumpBesideCutout(tester);

    final body = find.byIcon(Icons.drag_indicator);
    await tester.drag(body, const Offset(900, 0));
    await tester.pump(const Duration(seconds: 8));
    await tester.pump();
    // The big mouse at the edge has its middle at 842.
    expect(tester.getCenter(body).dx, inExclusiveRange(850, 900));

    await tester.pumpWidget(const SizedBox());
  });
}
