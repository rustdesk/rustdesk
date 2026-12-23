import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_hbb/common.dart' show SessionID;
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:uuid/uuid.dart';

class _Binding extends Fake implements RustdeskImpl {
  final mouseEvents = <Map<String, dynamic>>[];

  @override
  Future<void> sessionSendMouse(
      {required SessionID sessionId, required String msg, dynamic hint}) async {
    mouseEvents.add(jsonDecode(msg) as Map<String, dynamic>);
  }
}

class _Session extends Fake implements FFI {
  _Session() {
    inputModel = InputModel(WeakReference(this));
  }

  @override
  final SessionID sessionId = const Uuid().v4obj();
  @override
  ConnType connType = ConnType.defaultConn;
  @override
  bool closed = false;
  @override
  final _FfiModel ffiModel = _FfiModel();
  @override
  final _CanvasModel canvasModel = _CanvasModel();
  @override
  final _CursorModel cursorModel = _CursorModel();
  @override
  late final InputModel inputModel;
}

class _FfiModel extends Fake implements FfiModel {
  @override
  final PeerInfo pi = PeerInfo()..platform = kPeerPlatformWindows;
  @override
  final Rect? rect = const Rect.fromLTWH(0, 0, 1280, 720);
  @override
  bool get viewOnly => false;
  @override
  bool get showMyCursor => false;
  @override
  bool get keyboard => true;
}

class _CanvasModel extends Fake implements CanvasModel {
  @override
  double get x => 0;
  @override
  double get y => 0;
  @override
  double get scale => 1;
  @override
  double get scrollX => 0;
  @override
  double get scrollY => 0;
  @override
  ScrollStyle get scrollStyle => ScrollStyle.scrollauto;
  @override
  Size get size => const Size(1280, 720);
  @override
  double get devicePixelRatio => 1;
  @override
  void moveDesktopMouse(double x, double y) {}
  @override
  void updateLocalCursor(double x, double y) {}
}

class _CursorModel extends Fake implements CursorModel {
  @override
  bool get isPeerControlProtected => false;
  @override
  bool gotMouseControl = true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('mouse move recovers from touch mode and sends remote mouse event',
      () async {
    final binding = _Binding();
    platformFFI.setBindingForTesting(binding);
    final session = _Session();
    final input = session.inputModel;
    addTearDown(input.disposeRelativeMouseMode);

    input.onPointDownImage(PointerDownEvent(
      pointer: 1,
      kind: PointerDeviceKind.mouse,
      position: const Offset(100, 100),
      buttons: kPrimaryMouseButton,
    ));
    expect(input.isPhysicalMouse.value, isTrue);
    input.onPointUpImage(PointerUpEvent(
      pointer: 1,
      kind: PointerDeviceKind.mouse,
      position: const Offset(100, 100),
      buttons: 0,
    ));

    input.onPointDownImage(PointerDownEvent(
      pointer: 2,
      kind: PointerDeviceKind.touch,
      position: const Offset(200, 200),
    ));
    expect(input.isPhysicalMouse.value, isFalse);
    binding.mouseEvents.clear();

    input.onPointMoveImage(PointerMoveEvent(
      pointer: 1,
      kind: PointerDeviceKind.mouse,
      position: const Offset(250, 180),
      buttons: 0,
    ));

    expect(input.isPhysicalMouse.value, isTrue);
    expect(binding.mouseEvents, hasLength(1));
    expect(binding.mouseEvents.single['type'], '');
    expect(binding.mouseEvents.single['x'],
        '${(250 - CanvasModel.leftToEdge).toInt()}');
    expect(binding.mouseEvents.single['y'],
        '${(180 - CanvasModel.topToEdge).toInt()}');
  });
}
