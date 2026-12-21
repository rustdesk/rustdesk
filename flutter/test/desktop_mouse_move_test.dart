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
  bool delayMoves = false;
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
  Future<void> sessionSendMouse(
      {required SessionID sessionId, required String msg, dynamic hint}) async {
    final event = jsonDecode(msg);
    if (event.containsKey('relative_mouse_mode')) return;
    final type = event['type'] ?? '';
    if (delayMoves && type == '') {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    events.add((type, event['x'] ?? '0'));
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

  testWidgets('a slow bridge catches up after 125 Hz motion stops',
      (tester) async {
    mouse.delayMoves = true;
    for (var x = 10; x <= 34; x++) {
      hover(x.toDouble());
      await tester.pump(const Duration(milliseconds: 8));
    }
    await tester.pump(const Duration(milliseconds: 20));
    expect(mouse.events.last, ('', '34'));
  });

  final corner =
      Offset(CanvasModel.leftToEdge + 808, CanvasModel.topToEdge + 607);
  for (final exit in [_point(800), corner]) {
    testWidgets('an exit at $exit cannot undo a move in another window',
        (tester) async {
      mouse.delayMoves = true;
      mouse.multipleWindows = true;
      hover(797);
      session.input.onPointerSignalImage(
          const PointerScrollEvent(scrollDelta: Offset(0, 100)));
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
    mouse.delayMoves = true;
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

  testWidgets('a buffered hover yields when the peer moves the cursor',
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
    await tester.pump(const Duration(milliseconds: 20));
    expect(mouse.events, sent);
  });

  testWidgets('peer takeover cancels a click still waiting behind a move',
      (tester) async {
    mouse.delayMoves = true;
    hover(10);
    drag(10);
    release(10);
    session.cursorModel.gotMouseControl = false;
    await tester.pump(const Duration(milliseconds: 20));
    expect(mouse.events, [('', '10')]);
  });

  testWidgets(
      'peer takeover drops the queued drag point but releases the press',
      (tester) async {
    hover(10);
    drag(10);
    await tester.pump();
    mouse.delayMoves = true;
    drag(20);
    drag(40);
    release(40);
    session.cursorModel.gotMouseControl = false;
    await tester.pump(const Duration(milliseconds: 30));
    expect(mouse.events, [('', '10'), ('down', '0'), ('', '20'), ('up', '0')]);
  });

  testWidgets('three-finger scroll uses the latest hover position',
      (tester) async {
    mouse.delayMoves = true;
    hover(10);
    hover(20);
    final scroll = session.input.scroll(1);
    await tester.pump(const Duration(milliseconds: 30));
    await scroll;
    expect(mouse.events, [('', '10'), ('', '20'), ('wheel', '0')]);
  });

  testWidgets('peer takeover cancels scrolling queued behind a hover',
      (tester) async {
    mouse.delayMoves = true;
    hover(10);
    hover(100);
    final input = session.input;
    input.onPointerSignalImage(
        const PointerScrollEvent(scrollDelta: Offset(0, 100)));
    input.onPointerPanZoomStart(const PointerPanZoomStartEvent());
    input.onPointerPanZoomUpdate(
        const PointerPanZoomUpdateEvent(panDelta: Offset(0, 10)));
    final scroll = input.scroll(1);
    session.cursorModel.gotMouseControl = false;
    await tester.pump(const Duration(milliseconds: 30));
    await scroll;
    expect(mouse.events, [('', '10')]);
  });

  testWidgets('switching to relative mode keeps a queued press before release',
      (tester) async {
    mouse.delayMoves = true;
    final input = session.input;
    hover(10);
    input.onPointDownImage(PointerDownEvent(
        kind: PointerDeviceKind.mouse,
        buttons: kPrimaryMouseButton,
        position: _point(10)));
    input.relativeMouseMode.value = true;
    release(10);
    await tester.pump(const Duration(milliseconds: 20));
    expect(mouse.events, [('', '10'), ('down', '0'), ('up', '0')]);
  });

  testWidgets('a touch tap uses its own position after mouse hover',
      (tester) async {
    hover(10);
    hover(20);
    await session.input.moveMouse(100, 100);
    await session.input.tap(MouseButtons.left);
    await tester.pump(const Duration(milliseconds: 20));
    expect(mouse.events, [('', '10'), ('', '100'), ('down', '0'), ('up', '0')]);
  });

  testWidgets('a drag waits for the last move before releasing the button',
      (tester) async {
    mouse.delayMoves = true;
    hover(10);
    for (final x in [10.0, 20.0, 30.0, 40.0]) {
      drag(x);
    }
    release(40);
    await tester.pump(const Duration(milliseconds: 40));
    expect(mouse.events,
        [('', '10'), ('down', '0'), ('', '20'), ('', '40'), ('up', '0')]);
  });
}
