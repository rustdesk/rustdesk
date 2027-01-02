import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_hbb/common.dart' show AccessibilityListener;
import 'package:flutter_hbb/models/android_mouse_wheel.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('wheel signals survive the accessibility listener',
      (tester) async {
    const origin = Offset(100, 100);
    final halfSteps = {
      1.0: 32.0,
      1.912500023841858: 31.89542443898239,
      2.25: 32.0,
      2.5875: 32.07729468599034,
      3.5: 32.0,
    };
    final signals = <Offset>[];
    final touches = <PointerDownEvent>[];
    tester.view.physicalSize = const Size(1600, 1200);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(AccessibilityListener(
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerSignal: (event) {
          if (event is PointerScrollEvent) signals.add(event.scrollDelta);
        },
        onPointerDown: (event) {
          if (event.kind == PointerDeviceKind.touch) touches.add(event);
        },
        child: const Stack(textDirection: TextDirection.ltr, children: [
          Positioned.fill(
              child: MetaData(
                  metaData: AndroidMouseWheel,
                  behavior: HitTestBehavior.opaque)),
          SizedBox.expand(),
        ]),
      ),
    ));
    await tester.sendEventToBinding(const PointerAddedEvent(
        kind: PointerDeviceKind.mouse, position: origin));
    await tester.sendEventToBinding(const PointerHoverEvent(
        kind: PointerDeviceKind.mouse, position: origin));
    for (final sample in halfSteps.entries) {
      tester.view.devicePixelRatio = sample.key;
      await tester.pump();
      final halfStep = sample.value;
      for (final direction in [1, -1]) {
        await tester.sendEventToBinding(PointerDownEvent(
            pointer: 1,
            kind: PointerDeviceKind.unknown,
            buttons: kPrimaryButton,
            size: 1,
            position: origin));
        for (final distance in [halfStep, halfStep * 2]) {
          await tester.sendEventToBinding(PointerMoveEvent(
              pointer: 1,
              kind: PointerDeviceKind.unknown,
              buttons: kPrimaryButton,
              size: 1,
              position: origin + Offset(0, distance * direction.toDouble()),
              delta: Offset(0, halfStep * direction.toDouble())));
        }
        await tester.sendEventToBinding(PointerUpEvent(
            pointer: 1,
            kind: PointerDeviceKind.unknown,
            size: 1,
            position: origin + Offset(0, halfStep * 2 * direction.toDouble())));
      }
    }
    expect(signals, [
      for (var i = 0; i < halfSteps.length; i++) ...[
        const Offset(0, -64),
        const Offset(0, 64),
      ]
    ]);
    expect(touches, isEmpty);

    // Unmatched accessibility input must retain the existing touch workaround.
    await tester.sendEventToBinding(const PointerDownEvent(
        pointer: 2,
        kind: PointerDeviceKind.unknown,
        buttons: kPrimaryButton,
        size: 1,
        position: Offset(300, 100)));
    await tester.sendEventToBinding(const PointerUpEvent(
        pointer: 2,
        kind: PointerDeviceKind.unknown,
        size: 1,
        position: Offset(300, 100)));
    expect(touches, hasLength(1));
  });

  const start = Offset(400, 600);
  PointerHoverEvent hover() => const PointerHoverEvent(
      kind: PointerDeviceKind.mouse,
      position: start,
      timeStamp: Duration(milliseconds: 100));
  PointerDownEvent down(
          {PointerDeviceKind kind = PointerDeviceKind.unknown,
          Offset position = start,
          int milliseconds = 105}) =>
      PointerDownEvent(
          pointer: 1,
          kind: kind,
          buttons: kPrimaryButton,
          position: position,
          timeStamp: Duration(milliseconds: milliseconds));
  PointerMoveEvent move(double y,
          {PointerDeviceKind kind = PointerDeviceKind.unknown}) =>
      PointerMoveEvent(
          pointer: 1,
          kind: kind,
          buttons: kPrimaryButton,
          position: start + Offset(0, y));

  testWidgets('local lists retain their original notch distance',
      (tester) async {
    final controller = ScrollController(initialScrollOffset: 480);
    addTearDown(controller.dispose);
    tester.view.devicePixelRatio = 2.25;
    tester.view.physicalSize = const Size(1800, 2250);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(AccessibilityListener(
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: Stack(children: [
          const Positioned.fill(
              child: MetaData(
                  metaData: AndroidMouseWheel,
                  behavior: HitTestBehavior.opaque)),
          Positioned(
            left: 0,
            right: 300,
            top: 0,
            bottom: 0,
            child: ListView.builder(
              controller: controller,
              itemExtent: 80,
              itemCount: 30,
              itemBuilder: (_, __) => const SizedBox(height: 80),
            ),
          ),
        ]),
      ),
    ));
    await tester.sendEventToBinding(const PointerAddedEvent(
        kind: PointerDeviceKind.mouse, position: start));
    await tester.sendEventToBinding(hover());
    for (final direction in [1, -1]) {
      controller.jumpTo(480);
      await tester.sendEventToBinding(down(milliseconds: 0).copyWith(size: 1));
      for (final distance in [32.0, 64.0]) {
        await tester.sendEventToBinding(move(distance * direction)
            .copyWith(size: 1, delta: Offset(0, 32.0 * direction)));
      }
      await tester.sendEventToBinding(PointerUpEvent(
          pointer: 1,
          kind: PointerDeviceKind.unknown,
          size: 1,
          position: start + Offset(0, 64.0 * direction)));
      await tester.pump();
      expect(controller.offset, closeTo(480 - 64.0 * direction, 0.01));
    }
    const canvasStart = Offset(600, 600);
    for (final interruption in [
      hover(),
      hover().copyWith(position: canvasStart, buttons: kBackMouseButton),
    ]) {
      controller.jumpTo(480);
      await tester.pump();
      await tester.sendEventToBinding(hover().copyWith(position: canvasStart));
      await tester
          .sendEventToBinding(down(position: canvasStart).copyWith(size: 1));
      await tester.sendEventToBinding(move(32).copyWith(
          position: canvasStart + const Offset(0, 32),
          delta: const Offset(0, 32),
          size: 1));
      await tester.sendEventToBinding(interruption);
      await tester.sendEventToBinding(move(64).copyWith(
          position: canvasStart + const Offset(0, 64),
          delta: const Offset(0, 32),
          size: 1));
      await tester.sendEventToBinding(PointerUpEvent(
          pointer: 1,
          kind: PointerDeviceKind.unknown,
          size: 1,
          position: canvasStart + const Offset(0, 64)));
      await tester.pump();
      expect(controller.offset, 480);
    }
  });

  test('fast movement accumulates ticks without duplicates', () {
    final wheel = AndroidMouseWheel();
    wheel.handle(hover());
    wheel.handle(down());
    expect(wheel.handle(move(64)), 1);
    expect(wheel.handle(move(64)), 0);
    expect(wheel.handle(move(256)), 3);
  });

  test('finger swipes and mouse drags remain outside wheel conversion', () {
    for (final kind in [PointerDeviceKind.touch, PointerDeviceKind.mouse]) {
      final wheel = AndroidMouseWheel();
      wheel.handle(hover());
      expect(wheel.handle(down(kind: kind)), isNull);
      expect(wheel.handle(move(64, kind: kind)), isNull);
    }
  });

  test('wheel input survives a finger tap without another mouse hover', () {
    final wheel = AndroidMouseWheel();
    wheel.handle(hover());
    expect(wheel.handle(down(kind: PointerDeviceKind.touch)), isNull);
    expect(
        wheel.handle(const PointerUpEvent(
            pointer: 1, kind: PointerDeviceKind.touch, position: start)),
        isNull);
    expect(wheel.handle(down()), 0);
    expect(wheel.handle(move(32)), 0);
    expect(wheel.handle(move(64)), 1);
  });

  test(
      'uses the last mouse position while stationary and stops on cancellation or another down',
      () {
    final wheel = AndroidMouseWheel();
    expect(wheel.handle(down()), isNull);
    wheel.handle(hover());
    expect(wheel.handle(down(position: start + const Offset(1, 0))), isNull);
    wheel.handle(hover());
    expect(wheel.handle(down(milliseconds: 1627)), 0);
    expect(wheel.handle(move(64)), 1);
    expect(wheel.handle(const PointerUpEvent(pointer: 1)), 0);
    wheel.handle(hover());
    expect(wheel.handle(down()), 0);
    expect(wheel.handle(const PointerCancelEvent(pointer: 1)), 0);
    expect(wheel.handle(move(64)), isNull);
    wheel.handle(
        const PointerUpEvent(kind: PointerDeviceKind.mouse, position: start));
    expect(wheel.handle(down()), 0);
    expect(wheel.handle(move(64)), 1);
    wheel.handle(hover());
    expect(wheel.handle(down()), 0);
    expect(wheel.handle(const PointerDownEvent(pointer: 2)), isNull);
    expect(wheel.handle(move(64)), isNull);
  });
}
