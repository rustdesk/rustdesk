import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_hbb/common.dart' show SessionID;
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

class _Binding extends Fake implements RustdeskImpl {
  final buttons = <String>[];

  @override
  Future<void> sessionSendMouse(
      {required SessionID sessionId, required String msg, dynamic hint}) async {
    final event = jsonDecode(msg);
    if (event['type'] == 'up' || event['type'] == 'down') {
      buttons.add("${event['type']} ${event['buttons']}");
    }
  }
}

class _Display extends FfiModel {
  _Display(FFI session) : super(WeakReference(session));

  @override
  Rect get rect => const Rect.fromLTWH(0, 0, 800, 600);
}

class _Cursor extends Fake implements CursorModel {
  @override
  bool isPeerControlProtected = false;

  @override
  bool gotMouseControl = true;
}

class _Session extends Fake implements FFI {
  @override
  final id = '';
  @override
  final SessionID sessionId = const Uuid().v4obj();
  @override
  final connType = ConnType.defaultConn;
  @override
  late final ffiModel = _Display(this);
  @override
  late final canvasModel = CanvasModel(WeakReference(this));
  @override
  final _Cursor cursorModel = _Cursor();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('mouse cancel releases only the buttons forwarded to the peer', () {
    final binding = _Binding();
    platformFFI.setBindingForTesting(binding);
    final session = _Session();
    final input = InputModel(WeakReference(session));
    const inside = Offset(200, 200);
    const cancel = PointerCancelEvent(
        kind: PointerDeviceKind.mouse, position: Offset(1200, 1200));

    input.onPointDownImage(const PointerDownEvent(
        kind: PointerDeviceKind.mouse,
        buttons: kPrimaryMouseButton,
        position: inside));
    input.onPointDownImage(const PointerDownEvent(
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
        position: inside));
    input.onPointDownImage(const PointerDownEvent(position: inside));
    session.cursorModel.isPeerControlProtected = true;
    input.onPointCancelImage(cancel);
    input.onPointCancelImage(cancel);
    input.onPointDownImage(const PointerDownEvent(
        kind: PointerDeviceKind.mouse,
        buttons: kPrimaryMouseButton,
        position: inside));
    input.onPointCancelImage(cancel);

    expect(binding.buttons, ['down left', 'down right', 'up left', 'up right']);
  });
}
