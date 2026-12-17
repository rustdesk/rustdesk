import 'package:flutter_hbb/models/trackpad_scroll_accumulator.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const stepsPerPoint = 0.06;

  test('high-resolution units preserve a sub-detent delta', () {
    final scroll = TrackpadScrollAccumulator.highResolution(stepsPerPoint);

    expect(scroll.take(const Offset(1, 0)), const Offset(7, 0));
  });

  test('high-resolution fling stops below one wheel step per tick', () {
    final scroll = TrackpadScrollAccumulator.highResolution(stepsPerPoint);

    expect(scroll.takeHighResolutionFling(const Offset(-18, 3)),
        const Offset(-129, 21));
    expect(scroll.takeHighResolutionFling(const Offset(0, 3)), Offset.zero);
  });

  test('high-resolution updates preserve fractional units on both axes', () {
    final accumulator = TrackpadScrollAccumulator.highResolution(stepsPerPoint);
    var emitted = Offset.zero;

    for (var i = 0; i < 5; i++) {
      emitted += accumulator.take(const Offset(1, -1));
    }

    expect(emitted, const Offset(36, -36));
  });

  test('smooth scrolling sends fractional points on both axes', () {
    final scroll = TrackpadScrollAccumulator.smooth();

    expect(scroll.take(const Offset(0.5, -0.25)), const Offset(60, -30));
  });

  testSmoothFlingOwnership();
  testWheelFlingPolicy();
}

void testSmoothFlingOwnership() {
  test('smooth gestures leave inertia to the receiving application', () {
    expect(
        shouldStartTrackpadFling(
          scrollMode: LinuxTrackpadScrollMode.smooth,
          isViewOnly: false,
          delta: const Offset(3, -2),
          minimumDelta: 2,
          timeSinceLastUpdate: Duration.zero,
        ),
        isFalse);
  });
}

void testWheelFlingPolicy() {
  test('holding a high-resolution scroll still before release stops inertia',
      () {
    expect(
        shouldStartTrackpadFling(
          scrollMode: LinuxTrackpadScrollMode.highResolutionWheel,
          isViewOnly: false,
          delta: const Offset(0, 3),
          minimumDelta: 2,
          timeSinceLastUpdate: const Duration(seconds: 1),
        ),
        isFalse);
  });

  for (final mode in [
    LinuxTrackpadScrollMode.legacy,
    LinuxTrackpadScrollMode.highResolutionWheel,
  ]) {
    test('${mode.name} gestures retain client inertia', () {
      expect(
          shouldStartTrackpadFling(
            scrollMode: mode,
            isViewOnly: false,
            delta: const Offset(3, -2),
            minimumDelta: 2,
            timeSinceLastUpdate: const Duration(milliseconds: 16),
          ),
          isTrue);
    });
    test('${mode.name} gestures at the fling threshold do not start inertia',
        () {
      expect(
          shouldStartTrackpadFling(
            scrollMode: mode,
            isViewOnly: false,
            delta: const Offset(2, -2),
            minimumDelta: 2,
            timeSinceLastUpdate: Duration.zero,
          ),
          isFalse);
    });
    test('${mode.name} gestures in view-only mode do not start inertia', () {
      expect(
          shouldStartTrackpadFling(
            scrollMode: mode,
            isViewOnly: true,
            delta: const Offset(3, -2),
            minimumDelta: 2,
            timeSinceLastUpdate: Duration.zero,
          ),
          isFalse);
    });
  }
}
