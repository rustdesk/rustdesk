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

class _Bridge extends Fake implements RustdeskImpl {
  final events = <String>[];
  @override
  Future<void> sessionSendMouse(
      {required SessionID sessionId, required String msg, dynamic hint}) async {
    final event = jsonDecode(msg);
    if (event['buttons'] == 'right') events.add(event['type']);
  }
}

class _Display extends FfiModel {
  _Display(FFI session) : super(WeakReference(session));
  @override
  Rect get rect => const Rect.fromLTWH(0, 0, 80, 80);
}

class _Session extends Fake implements FFI {
  @override
  final sessionId = const Uuid().v4obj();
  @override
  late final _Display ffiModel = _Display(this);
  @override
  late final canvasModel = CanvasModel(WeakReference(this));
  @override
  late final cursorModel = CursorModel(WeakReference(this));
  @override
  final connType = ConnType.defaultConn;
  @override
  final id = '';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('right button released outside the remote image sends one up', () {
    final bridge = _Bridge();
    platformFFI.setBindingForTesting(bridge);
    final session = _Session();
    final input = InputModel(WeakReference(session));
    addTearDown(input.disposeRelativeMouseMode);
    void send(String type, Offset position) => input.handleMouse(
        {'type': type, 'buttons': kSecondaryMouseButton}, position);
    final image = session.ffiModel.rect
        .shift(Offset(CanvasModel.leftToEdge, CanvasModel.topToEdge));
    // Leave the 5-pixel edge tolerance used for snapping.
    final outside = image.centerRight + const Offset(20, 0);
    send('mousedown', image.center);
    expect(bridge.events, ['down']);
    send('mouseup', outside);
    expect(bridge.events, ['down', 'up']);

    send('mouseup', outside);
    expect(bridge.events, ['down', 'up']);
  });
}
