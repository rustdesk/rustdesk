import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_hbb/common/widgets/gestures.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

class _PointerBinding extends Fake implements RustdeskImpl {
  final events = <Object?>[];

  @override
  Future<void> sessionSendPointer(
      {required UuidValue sessionId, required String msg, dynamic hint}) async {
    final event = jsonDecode(msg)['v'];
    if (event['t'] != kMouseEventTypePanEnd) {
      // Model native workers that enqueue START and UPDATE later than END.
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    events.add(event);
  }
}

class _AndroidPeer extends Fake implements FFI {
  @override
  final sessionId = const Uuid().v4obj();
  @override
  final connType = ConnType.defaultConn;
  @override
  late final ffiModel = _AndroidPeerModel(WeakReference(this));
  @override
  late final cursorModel = CursorModel(WeakReference(this));
  @override
  late final canvasModel = CanvasModel(WeakReference(this));
}

class _AndroidPeerModel extends FfiModel {
  _AndroidPeerModel(super.parent) {
    pi.platform = kPeerPlatformAndroid;
  }

  @override
  Rect get rect => const Rect.fromLTWH(0, 0, 800, 600);
}

void main() {
  testWidgets('Android peer receives moving trackpad pans in order',
      (tester) async {
    final binding = _PointerBinding();
    platformFFI.setBindingForTesting(binding);
    final peer = _AndroidPeer();
    final input = InputModel(WeakReference<FFI>(peer));
    final anchor =
        Offset(200 + CanvasModel.leftToEdge, 250 + CanvasModel.topToEdge);
    final start = PointerPanZoomStartEvent(position: anchor);
    final end = PointerPanZoomEndEvent(position: anchor);

    input.onPointerPanZoomStart(start);
    input.onPointerPanZoomEnd(end);
    expect(binding.events, isEmpty);

    input.onPointerPanZoomStart(start);
    input.onPointerPanZoomUpdate(PointerPanZoomUpdateEvent(position: anchor));
    expect(binding.events, isEmpty);
    input.onPointerPanZoomUpdate(PointerPanZoomUpdateEvent(
        position: anchor,
        pan: const Offset(0, 12),
        panDelta: const Offset(0, 12)));
    input.onPointerPanZoomUpdate(PointerPanZoomUpdateEvent(
        position: anchor,
        pan: const Offset(8, 12),
        panDelta: const Offset(8, 0)));
    input.onPointerPanZoomUpdate(
        PointerPanZoomUpdateEvent(position: anchor, pan: const Offset(8, 12)));
    input.onPointerPanZoomEnd(end);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 10));
    await tester.pump(const Duration(milliseconds: 10));
    await tester.pump(const Duration(milliseconds: 10));
    expect(binding.events, [
      {'t': kMouseEventTypePanStart, 'v': {'x': 200, 'y': 250}},
      {'t': kMouseEventTypePanUpdate, 'v': {'x': 0, 'y': 12}},
      {'t': kMouseEventTypePanUpdate, 'v': {'x': 8, 'y': 0}},
      {'t': kMouseEventTypePanEnd, 'v': {'x': 200, 'y': 250}},
    ]);

    binding.events.clear();
    input.onPointerPanZoomStart(start);
    input.onPointerPanZoomEnd(end);
    await tester.pump(const Duration(milliseconds: 10));
    expect(binding.events, isEmpty);
  }, variant: const TargetPlatformVariant({TargetPlatform.android}));

  testWidgets(
      'trackpad pan bypasses touch scaling and leaves mouse drag intact',
      (tester) async {
    final panDeltas = <Offset>[];
    final mouseButtons = <int>[];
    var touchScaleEnds = 0;

    void recordMouseButtons(PointerEvent event) {
      if (event.kind == PointerDeviceKind.mouse) {
        mouseButtons.add(event.buttons);
      }
    }

    await tester.pumpWidget(Listener(
      onPointerPanZoomUpdate: (event) => panDeltas.add(event.panDelta),
      onPointerDown: recordMouseButtons,
      onPointerMove: recordMouseButtons,
      onPointerUp: recordMouseButtons,
      child: RawGestureDetector(
        behavior: HitTestBehavior.opaque,
        gestures: {
          CustomTouchGestureRecognizer: GestureRecognizerFactoryWithHandlers<
              CustomTouchGestureRecognizer>(
            () => CustomTouchGestureRecognizer(allowTrackpadPanZoom: false),
            (recognizer) =>
                recognizer.onTwoFingerScaleEnd = (_) => touchScaleEnds++,
          ),
        },
        child: const SizedBox.expand(),
      ),
    ));

    const center = Offset(200, 200);
    final firstFinger = await tester.startGesture(center);
    final secondFinger =
        await tester.startGesture(center + const Offset(40, 0));
    await secondFinger.moveBy(const Offset(40, 0));
    await secondFinger.moveBy(const Offset(40, 0));
    await secondFinger.up();
    await firstFinger.up();
    await tester.pump(const Duration(milliseconds: 250));
    expect(touchScaleEnds, 1);

    final trackpad =
        await tester.startGesture(center, kind: PointerDeviceKind.trackpad);
    await trackpad.panZoomUpdate(center, pan: const Offset(40, 0));
    await trackpad.panZoomUpdate(center, pan: const Offset(40, 40));
    await trackpad.panZoomEnd();
    expect(panDeltas, [const Offset(40, 0), const Offset(0, 40)]);
    expect(touchScaleEnds, 1);
    expect(mouseButtons, isEmpty);

    final mouse =
        await tester.startGesture(center, kind: PointerDeviceKind.mouse);
    await mouse.moveBy(const Offset(40, 0));
    await mouse.up();
    expect(mouseButtons, [kPrimaryMouseButton, kPrimaryMouseButton, 0]);
    await tester.pump(const Duration(milliseconds: 250));
  });
}
