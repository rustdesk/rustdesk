import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart' show isMobile;
import 'package:flutter_hbb/common/widgets/remote_input.dart';
import 'package:flutter_hbb/mobile/widgets/floating_mouse.dart';
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:provider/provider.dart';

class _FfiModel extends Fake implements FfiModel {
  @override
  bool touchMode = false;

  @override
  late VirtualMouseMode virtualMouseMode = VirtualMouseMode(this);

  @override
  bool get isPeerAndroid => false;

  @override
  bool get isPeerMobile => false;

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
  final cursor = _Cursor();
  Offset? pressedAt;

  @override
  bool shouldIgnoreTouchDown = false;

  @override
  final relativeMouseMode = false.obs;

  @override
  bool shouldIgnoreTouchTap(Offset pos) => false;

  @override
  Future<void> tapDown(MouseButtons button) => sendMouse('down', button);

  @override
  Future<void> tapUp(MouseButtons button) => sendMouse('up', button);

  @override
  Future<void> tap(MouseButtons button) async {
    await tapDown(button);
    await tapUp(button);
  }

  @override
  bool get keyboardPerm => true;

  @override
  bool get isViewCamera => false;

  @override
  Future<void> sendMouse(String type, MouseButtons button) async {
    if (type == 'down') pressedAt = cursor.moves.lastOrNull;
    clicks.add((type, button));
  }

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
  Rect remoteRect = Rect.zero;
  final moves = <Offset>[];

  @override
  bool shouldBlock(double x, double y) => false;

  @override
  void trySetRemoteWindowCoords() {}

  @override
  void clearRemoteWindowCoords() {}

  @override
  Future<void> updatePan(
      Offset delta, Offset localPosition, bool touchMode) async {
    if (touchMode) moves.add(moves.last + delta);
  }

  @override
  bool isInRemoteRect(Offset offset) => remoteRect.contains(offset);

  @override
  Future<bool> move(double x, double y) async {
    final position = Offset(x, y);
    if (!isInRemoteRect(position)) return false;
    moves.add(position);
    return true;
  }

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
  final _FfiModel ffiModel = _FfiModel();

  @override
  final canvasModel = _Canvas();

  @override
  InputModel get inputModel => input;

  final input = _Input();

  @override
  _Cursor get cursorModel => input.cursor;
}

void main() {
  // The cursor model is a ChangeNotifier in production, but a fake here, so the
  // provider check that asks for ChangeNotifierProvider would reject it.
  Provider.debugCheckInvalidValueType = null;

  const mousePosition = Offset(112, 42);
  const quickDelay = Duration(milliseconds: 125);
  // #14515 recorded a touch 537 ms after mouse down, 494 px away.
  const displaced = Offset(606, 42);
  const loggedDelay = Duration(milliseconds: 537);
  const filterWindow = Duration(milliseconds: 700);
  const step = Offset(0, kTouchSlop + 2);
  const leftClick = [('down', MouseButtons.left), ('up', MouseButtons.left)];

  Future<_Ffi> afterMouseClick(WidgetTester tester, Duration delay) async {
    final ffi = _Ffi();
    ffi.ffiModel.touchMode = true;
    ffi.cursorModel.remoteRect = Rect.largest;
    await tester.pumpWidget(RawTouchGestureDetectorRegion(
        ffi: ffi, child: const ColoredBox(color: Colors.black)));
    await tester.tapAt(mousePosition, kind: PointerDeviceKind.mouse);
    await tester.pump(delay);
    ffi.input.shouldIgnoreTouchDown = true;
    return ffi;
  }

  testWidgets('iPad ignores a mouse echo that lifts after the filter expires',
      (tester) async {
    final ffi = await afterMouseClick(tester, loggedDelay);
    final echo = await tester.startGesture(displaced);
    await tester.pump(filterWindow - loggedDelay + kPressTimeout);
    ffi.input.shouldIgnoreTouchDown = false;
    await echo.up();
    await tester.pump(kDoubleTapTimeout);
    expect(ffi.input.clicks, isEmpty);
    expect(ffi.cursorModel.moves, isEmpty);

    await tester.dragFrom(mousePosition, step * 2, touchSlopY: step.dy);
    await tester.pump(kDoubleTapTimeout);
    expect(ffi.input.pressedAt, mousePosition);
    expect(ffi.cursorModel.moves, isNot(contains(displaced)));
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('iPad ignores a drifting echo and accepts the next tap',
      (tester) async {
    final ffi = await afterMouseClick(tester, quickDelay);
    // Drift past tap slop without reaching the pan threshold.
    await tester.dragFrom(displaced, const Offset(0, 24), touchSlopY: step.dy);
    ffi.input.shouldIgnoreTouchDown = false;
    await tester.pump(kDoubleTapTimeout);
    expect(ffi.input.clicks, isEmpty);

    await tester.tapAt(mousePosition);
    await tester.pump(kDoubleTapTimeout);
    expect(ffi.input.clicks, leftClick);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('iPad drags from the finger when a stationary echo lifts first',
      (tester) async {
    final ffi = await afterMouseClick(tester, loggedDelay);
    const origin = Offset(350, 42);
    final echo = TestPointer(2);
    final finger = TestPointer(3);
    final send = tester.binding.handlePointerEvent;
    send(echo.down(displaced));
    send(finger.down(origin));
    send(echo.up());
    await tester.pump(kPressTimeout);
    send(finger.move(origin + step));
    await tester.pump();

    // Flutter can deliver a final synthetic move and up in one packet.
    final last = finger.move(origin.translate(0, 2 * kPanSlop));
    send(last.copyWith(synthesized: true));
    send(finger.up());
    await tester.pump(kDoubleTapTimeout);
    expect(ffi.input.clicks, leftClick);
    expect(ffi.input.pressedAt, origin);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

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
}
