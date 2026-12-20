import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_hbb/common/widgets/gestures.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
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
