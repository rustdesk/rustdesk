import 'dart:convert';
import 'dart:ui' show Rect;

import 'package:flutter/gestures.dart';
import 'package:flutter_hbb/common.dart' show SessionID;
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

class _Mouse extends Fake implements RustdeskImpl {
  final events = <(String, String)>[];
  bool delayMoves = false;

  @override
  Future<void> sessionSendMouse(
      {required SessionID sessionId, required String msg, dynamic hint}) async {
    final event = jsonDecode(msg);
    if (delayMoves && event['type'] == '') {
      await Future<void>.delayed(Duration.zero);
    }
    events.add((event['type'], event['x']));
  }
}

class _Display extends FfiModel {
  _Display(super.parent);
  @override
  Rect get rect => const Rect.fromLTWH(0, 0, 800, 600);
}

class _Session extends Fake implements FFI {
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

  testWidgets('a burst of hover events sends the first and last positions',
      (tester) async {
    for (final x in [10.0, 20.0, 30.0, 100.0]) {
      session.input.onPointHoverImage(PointerHoverEvent(
          kind: PointerDeviceKind.mouse, position: _point(x)));
    }
    expect(mouse.events, [('', '10')]);
    await tester.pump(const Duration(milliseconds: 20));
    expect(mouse.events, [('', '10'), ('', '100')]);
  });

  testWidgets('a drag waits for the last move before releasing the button',
      (tester) async {
    mouse.delayMoves = true;
    final input = session.input;
    input.onPointHoverImage(
        PointerHoverEvent(kind: PointerDeviceKind.mouse, position: _point(10)));
    for (final x in [10.0, 20.0, 30.0, 40.0]) {
      input.onPointMoveImage(PointerMoveEvent(
          kind: PointerDeviceKind.mouse,
          buttons: kPrimaryMouseButton,
          position: _point(x)));
    }
    input.onPointUpImage(
        PointerUpEvent(kind: PointerDeviceKind.mouse, position: _point(40)));
    await tester.pump(const Duration(milliseconds: 20));
    expect(mouse.events,
        [('', '10'), ('down', '0'), ('', '20'), ('', '40'), ('up', '0')]);
  });
}
