import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_hbb/mobile/widgets/android_mouse_capture_region.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
      'only physical mouse hover and click up on the canvas engage capture',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final interactions = <bool>[];
    await tester.pumpWidget(Align(
      alignment: Alignment.topLeft,
      child: AndroidMouseCaptureRegion(
        onMouseInteract: (_, {required clicked}) => interactions.add(clicked),
        onExit: (_) {},
        child: const SizedBox(width: 100, height: 100),
      ),
    ));

    const canvas = Offset(50, 50);
    const toolbar = Offset(150, 50);
    await tester.tapAt(canvas);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: toolbar);
    await mouse.moveTo(const Offset(160, 50));
    expect(interactions, isEmpty);

    await mouse.moveTo(canvas);
    expect(interactions, [false]);

    await mouse.down(canvas);
    expect(interactions, [false]);
    await mouse.up();
    expect(interactions, [false, true]);
    await mouse.removePointer();
  });
}
