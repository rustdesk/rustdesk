import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter_hbb/common.dart' show SessionID;
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

class _Binding extends Fake implements RustdeskImpl {
  final motion = <int>[];

  @override
  Future<void> sessionSendMouse(
      {required SessionID sessionId, required String msg, dynamic hint}) async {
    final delta = int.parse(jsonDecode(msg)['y']);
    // Let a concurrent finish overtake the last motion.
    if (delta != 0) await Future<void>.value();
    motion.add(delta);
  }

  @override
  Future<void> sessionSendPointer(
      {required SessionID sessionId,
      required String msg,
      dynamic hint}) async {}

  @override
  String mainGetInputSource({dynamic hint}) => 'Input source 2';
}

class _Session extends Fake implements FFI {
  @override
  final String id = 'test-peer';
  @override
  final SessionID sessionId = const Uuid().v4obj();
  @override
  final ConnType connType = ConnType.defaultConn;
  @override
  final bool closed = false;
  @override
  late final FfiModel ffiModel = FfiModel(WeakReference(this));
  @override
  late final InputModel inputModel = InputModel(WeakReference(this));
}

void main() {
  const frame = Duration(milliseconds: 16);
  const flick = Offset(0, 32);
  const actions = ['down', 'leave', 'cancel', 'image exit', 'smooth release'];
  for (final action in actions) {
    testWidgets('trackpad finishes once after $action', (tester) async {
      final binding = _Binding();
      platformFFI.setBindingForTesting(binding);
      final session = _Session();
      final capability = action == 'smooth release'
          ? kPlatformAdditionsSupportsSmoothScroll
          : kPlatformAdditionsSupportsHighResolutionScroll;
      session.ffiModel.pi
        ..platform = kPeerPlatformLinux
        ..platformAdditions = {capability: true};
      addTearDown(() => session.inputModel.waitLastFlingDone());
      final input = session.inputModel;
      input.onPointerPanZoomStart(const PointerPanZoomStartEvent());
      input.onPointerPanZoomUpdate(const PointerPanZoomUpdateEvent(
          timeStamp: frame, pan: flick, panDelta: flick));
      if (action == 'down') input.onPointDownImage(const PointerDownEvent());
      if (action == 'leave') input.enterOrLeave(false);
      input.onPointerPanZoomEnd(PointerPanZoomEndEvent(timeStamp: frame * 2));
      if (action == 'cancel' || action == 'image exit') {
        await tester.pump(frame * 3);
        expect(binding.motion.length, greaterThan(1));
        if (action == 'image exit') {
          input.interruptEnhancedTrackpadScroll();
        } else {
          input.onPointerSignalImage(const PointerScrollInertiaCancelEvent());
        }
      }
      await tester.pump();
      expect(binding.motion.first, greaterThan(0));
      expect(binding.motion.last, 0);
      final count = binding.motion.length;
      await tester.pump(const Duration(seconds: 2));
      expect(binding.motion, hasLength(count));
      expect(binding.motion.where((delta) => delta == 0), hasLength(1));
    });
  }
}
