import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/trackpad_scroll_accumulator.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const legacyUnitsPerPoint = 0.06;
  const highResolutionUnitsPerPoint =
      legacyUnitsPerPoint * kHighResolutionScrollUnitsPerStep;

  test('legacy scrolling carries a nearly full step to the next update', () {
    final scroll = TrackpadScrollAccumulator();
    var total = Offset.zero;
    for (var i = 0; i < 5; i++) {
      total += scroll.take(const Offset(10, -10), legacyUnitsPerPoint);
    }
    expect(total, const Offset(2, -2));
    expect(scroll.take(const Offset(1, -1), legacyUnitsPerPoint),
        const Offset(1, -1));
  });

  test('high-resolution units preserve a sub-detent delta', () {
    final legacy = TrackpadScrollAccumulator();
    final highResolution = TrackpadScrollAccumulator()
      ..mode = LinuxTrackpadScrollMode.highResolutionWheel;

    expect(legacy.take(const Offset(1, 0), legacyUnitsPerPoint), Offset.zero);
    expect(highResolution.take(const Offset(1, 0), highResolutionUnitsPerPoint),
        const Offset(7, 0));
  });

  test('high-resolution fling stops below one wheel step per tick', () {
    final scroll = TrackpadScrollAccumulator()
      ..mode = LinuxTrackpadScrollMode.highResolutionWheel;

    expect(
        scroll.takeHighResolutionFling(
            const Offset(-18, 3), legacyUnitsPerPoint),
        const Offset(-129, 21));
    expect(
        scroll.takeHighResolutionFling(const Offset(0, 3), legacyUnitsPerPoint),
        Offset.zero);
  });

  test('gestures in the same mode preserve fractional units on both axes', () {
    final accumulator = TrackpadScrollAccumulator();
    var emitted = Offset.zero;

    for (var i = 0; i < 5; i++) {
      accumulator.mode = LinuxTrackpadScrollMode.highResolutionWheel;
      emitted +=
          accumulator.take(const Offset(1, -1), highResolutionUnitsPerPoint);
    }

    expect(emitted, const Offset(36, -36));
  });

  test('the first scroll after a mode change follows the new gesture', () {
    final accumulator = TrackpadScrollAccumulator();

    expect(accumulator.take(const Offset(0, 15), legacyUnitsPerPoint),
        Offset.zero);
    accumulator.mode = LinuxTrackpadScrollMode.highResolutionWheel;
    expect(accumulator.take(const Offset(0, -2), highResolutionUnitsPerPoint),
        const Offset(0, -14));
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
