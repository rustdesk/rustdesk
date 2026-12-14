import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_hbb/common.dart' show SessionID;
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

class _Session extends Fake implements FFI {
  @override
  final SessionID sessionId = const Uuid().v4obj();
  @override
  final String id = '';
  @override
  final ConnType connType = ConnType.defaultConn;
  @override
  late final FfiModel ffiModel = FfiModel(WeakReference(this));
}

class _Bridge extends Fake implements RustdeskImpl {
  final steps = <(String, String)>[];

  @override
  Future<void> sessionSendMouse(
      {required SessionID sessionId, required String msg, dynamic hint}) async {
    final packet = jsonDecode(msg);
    if (packet['type'] == 'wheel') steps.add((packet['x'], packet['y']));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('Android sends whole wheel steps from fractional deltas', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final bridge = _Bridge();
    platformFFI.setBindingForTesting(bridge);
    final session = _Session();
    final input = InputModel(WeakReference(session));
    addTearDown(() {
      input.disposeRelativeMouseMode();
      session.ffiModel.dispose();
    });

    void scroll(int ms, double x, double y, {int device = 1}) {
      input.onPointerSignalImage(PointerScrollEvent(
        device: device,
        timeStamp: Duration(milliseconds: ms),
        scrollDelta: Offset(x, y),
      ));
    }

    // A pause, a new device or a change of axis starts a fresh sequence.
    scroll(0, .75, 0);
    scroll(300, .75, 0);
    scroll(310, .75, 0, device: 2);
    scroll(320, 0, .75, device: 2);
    expect(bridge.steps, isEmpty);
    scroll(330, 0, .75, device: 2);
    scroll(340, 0, .5, device: 2);
    scroll(350, -.5, 0, device: 2);
    scroll(360, -.5, 0, device: 2);
    expect(bridge.steps, [('0', '-1'), ('0', '-1'), ('1', '0')]);
  });
}
