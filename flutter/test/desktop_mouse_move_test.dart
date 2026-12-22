import 'dart:convert';
import 'dart:ui' show Rect;

import 'package:flutter/gestures.dart';
import 'package:flutter_hbb/common.dart'
    show SessionID, getWindowsWheelScrollLines, isLinuxGdkX11;
import 'package:flutter_hbb/consts.dart' show kPeerPlatformAndroid;
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

class _Mouse extends Fake implements RustdeskImpl {
  final events = <(String, String)>[];
  bool multipleWindows = false;

  @override
  bool sessionIsMultiUiSession({required SessionID sessionId, dynamic hint}) =>
      multipleWindows;

  @override
  Future<void> sessionSendPointer(
      {required SessionID sessionId, required String msg, dynamic hint}) async {
    final event = jsonDecode(msg)['v'];
    events.add((event['t'], event['v']['x'].toString()));
  }

  @override
  Future<void> sessionHandleFlutterRawKeyEvent(
      {required SessionID sessionId,
      required String name,
      required int platformCode,
      required int positionCode,
      required int lockModes,
      required bool downOrUp,
      dynamic hint}) async {
    events.add((downOrUp ? 'keyDown' : 'keyUp', name));
  }

  @override
  Future<void> sessionSendMouse(
      {required SessionID sessionId, required String msg, dynamic hint}) async {
    final event = jsonDecode(msg);
    if (event.containsKey('relative_mouse_mode')) return;
    events.add((event['type'] ?? '', event['x'] ?? '0'));
  }
}

class _Display extends FfiModel {
  _Display(super.parent);
  @override
  Rect get rect => const Rect.fromLTWH(0, 0, 800, 600);
}

class _Session extends Fake implements FFI {
  @override
  final id = '';
  @override
  final closed = false;
  @override
  final sessionId = const Uuid().v4obj();
  @override
  final connType = ConnType.defaultConn;
  @override
  late final ffiModel = _Display(WeakReference(this));
  @override
  late final cursorModel = CursorModel(WeakReference(this));
  @override
  late final canvasModel = CanvasModel(WeakReference(this));
  late final input = InputModel(WeakReference(this));
}

Offset _point(double x) => Offset(x + CanvasModel.leftToEdge, 100);

void main() {
  late _Session session;
  late _Mouse mouse;
  setUp(() {
    session = _Session();
    mouse = _Mouse();
    platformFFI.setBindingForTesting(mouse);
  });

  void hover(double x) => session.input.onPointHoverImage(
      PointerHoverEvent(kind: PointerDeviceKind.mouse, position: _point(x)));

  void drag(double x) => session.input.onPointMoveImage(PointerMoveEvent(
      kind: PointerDeviceKind.mouse,
      buttons: kPrimaryMouseButton,
      position: _point(x)));

  void release(double x) => session.input.onPointUpImage(
      PointerUpEvent(kind: PointerDeviceKind.mouse, position: _point(x)));

  testWidgets('a burst of hover events sends the first and last positions',
      (tester) async {
    for (final x in [10.0, 20.0, 30.0, 100.0]) {
      hover(x);
    }
    expect(mouse.events, [('', '10')]);
    await tester.pump(const Duration(milliseconds: 20));
    expect(mouse.events, [('', '10'), ('', '100')]);
  });

  testWidgets('a small wheel delta commits a hover only if it scrolls',
      (tester) async {
    hover(10);
    hover(20);
    session.input.onPointerSignalImage(
        const PointerScrollEvent(scrollDelta: Offset(0, 1)));
    hover(30);
    await tester.pump(const Duration(milliseconds: 20));
    final lines = isWindows ? getWindowsWheelScrollLines() : 0;
    final partial =
        (isLinux && isLinuxGdkX11()) || (lines >= 1 && lines <= 100);
    expect(mouse.events, [
      ('', '10'),
      if (!partial) ...[('', '20'), ('wheel', '0')],
      ('', '30'),
    ]);
  });

  final corner =
      Offset(CanvasModel.leftToEdge + 808, CanvasModel.topToEdge + 607);
  for (final exit in [_point(800), corner]) {
    testWidgets('an exit at $exit cannot undo a move in another window',
        (tester) async {
      mouse.multipleWindows = true;
      hover(796);
      session.input.onPointerSignalImage(
          const PointerScrollEvent(scrollDelta: Offset(0, 100)));
      hover(797);
      hover(798);
      session.input.tryMoveEdgeOnExit(exit);
      final next = _Session();
      next.input.onPointHoverImage(PointerHoverEvent(
          kind: PointerDeviceKind.mouse, position: _point(10)));
      await tester.pump(const Duration(milliseconds: 40));
      expect(mouse.events.last, ('', '10'));
    });
  }

  testWidgets('a prior hover cannot overwrite an Android pan', (tester) async {
    session.ffiModel.pi.platform = kPeerPlatformAndroid;
    hover(10);
    hover(100);
    session.input
      ..onPointerPanZoomStart(PointerPanZoomStartEvent(position: _point(100)))
      ..onPointerPanZoomUpdate(
          const PointerPanZoomUpdateEvent(panDelta: Offset(5, 0)));
    await tester.pump(const Duration(milliseconds: 30));
    expect(mouse.events.last, ('pan_update', '5'));
  });

  testWidgets('a buffered hover and click yield to peer takeover',
      (tester) async {
    final cursor = session.cursorModel;
    await cursor.updateCursorPosition({'x': '10', 'y': '100'}, session.id);
    // Peer cursor changes during the initial two-second grace period are ignored.
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(seconds: 2)));
    hover(10);
    hover(100);
    final sent = List.of(mouse.events);
    await cursor.updateCursorPosition({'x': '600', 'y': '300'}, session.id);
    drag(100);
    release(100);
    await tester.pump(const Duration(milliseconds: 20));
    expect(mouse.events, sent);
  });

  testWidgets('peer takeover drops the buffered point but releases the press',
      (tester) async {
    hover(10);
    drag(10);
    await tester.pump();
    drag(20);
    drag(40);
    session.cursorModel.gotMouseControl = false;
    release(40);
    await tester.pump(const Duration(milliseconds: 30));
    expect(mouse.events, [('', '10'), ('down', '0'), ('', '20'), ('up', '0')]);
  });

  testWidgets('three-finger scroll uses the latest hover position',
      (tester) async {
    hover(10);
    hover(20);
    await session.input.scroll(1);
    session.cursorModel.gotMouseControl = false;
    await tester.pump(const Duration(milliseconds: 20));
    expect(mouse.events, [('', '10'), ('', '20'), ('wheel', '0')]);
  });

  for (final relative in [false, true]) {
    testWidgets('releasing after a mode switch, initial relative=$relative',
        (tester) async {
      final input = session.input;
      hover(10);
      input.relativeMouseMode.value = relative;
      input.onPointDownImage(PointerDownEvent(
          kind: PointerDeviceKind.mouse,
          buttons: kPrimaryMouseButton,
          position: _point(10)));
      input.relativeMouseMode.value = !relative;
      release(10);
      await tester.pump(const Duration(milliseconds: 20));
      expect(mouse.events, [('', '10'), ('down', '0'), ('up', '0')]);
    });
  }

  testWidgets('a touch tap uses its own position after mouse hover',
      (tester) async {
    hover(10);
    hover(20);
    await session.input.moveMouse(100, 100);
    await session.input.tap(MouseButtons.left);
    expect(mouse.events, [('', '10'), ('', '100'), ('down', '0'), ('up', '0')]);
  });

  testWidgets('typing during a selection drag uses the last position',
      (tester) async {
    const key = 'a';
    const gtkScanCodeA = 38;
    hover(4);
    drag(4);
    drag(54);
    mouse.events.clear();

    drag(55);
    drag(56);
    session.input
        .inputRawKey(key, key.codeUnitAt(0), gtkScanCodeA, true, false);
    release(56);
    await tester.pump(const Duration(milliseconds: 20));
    expect(mouse.events, [('', '56'), ('keyDown', 'a'), ('up', '0')]);
  });

  testWidgets('a drag ends at its last point before the next window moves',
      (tester) async {
    hover(760);
    for (final x in [760.0, 796.0, 797.0, 798.0]) {
      drag(x);
    }
    release(798);
    expect(mouse.events,
        [('', '760'), ('down', '0'), ('', '796'), ('', '798'), ('up', '0')]);
    final next = _Session();
    next.input.onPointHoverImage(
        PointerHoverEvent(kind: PointerDeviceKind.mouse, position: _point(10)));
    await tester.pump(const Duration(milliseconds: 20));
    expect(mouse.events.last, ('', '10'));
  });
}
