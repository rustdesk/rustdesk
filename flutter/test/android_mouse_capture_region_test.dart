import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_hbb/mobile/widgets/android_mouse_capture_region.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
      'only a completed physical mouse click on the canvas reengages capture',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final clicks = <Offset>[];
    await tester.pumpWidget(Align(
      alignment: Alignment.topLeft,
      child: AndroidMouseCaptureRegion(
        onMouseClick: clicks.add,
        child: const SizedBox(width: 100, height: 100),
      ),
    ));

    const canvas = Offset(50, 50);
    const toolbar = Offset(150, 50);
    await tester.tapAt(canvas);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: toolbar);
    await mouse.moveTo(const Offset(160, 50));
    await mouse.down(toolbar);
    await mouse.up();
    expect(clicks, isEmpty);

    await mouse.moveTo(canvas);
    expect(clicks, isEmpty);

    await mouse.down(canvas);
    expect(clicks, isEmpty);
    await mouse.up();
    expect(clicks, [canvas]);
    await mouse.removePointer();
  });

  testWidgets('a local overlay receives clicks over the canvas', (tester) async {
    final clicks = <Offset>[];
    var overlayClicks = 0;
    await tester.pumpWidget(Stack(
      alignment: Alignment.topLeft,
      children: [
        AndroidMouseCaptureRegion(
          onMouseClick: clicks.add,
          child: const SizedBox(width: 100, height: 100),
        ),
        Listener(
          behavior: HitTestBehavior.opaque,
          onPointerUp: (_) => overlayClicks++,
          child: const SizedBox(width: 100, height: 100),
        ),
      ],
    ));
    await tester.tapAt(const Offset(50, 50), kind: PointerDeviceKind.mouse);
    expect(overlayClicks, 1);
    expect(clicks, isEmpty);
  });
}
