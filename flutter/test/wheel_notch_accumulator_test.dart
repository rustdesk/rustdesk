import 'package:flutter_hbb/models/wheel_notch_accumulator.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // Steps sent for each event of a scroll, null where the event is a whole
  // notch that the caller sends as before.
  List<({int x, int y})?> scroll(List<Offset> deltas, double notch) {
    final acc = WheelNotchAccumulator();
    return [for (final d in deltas) acc.add(d, notch)];
  }

  test('eight 15/120 events of a notch send one step', () {
    // Linux reports a notch as 53 px; Windows at 3 lines and 150 % as 100 / 1.5.
    for (final notch in [53.0, 100 / 1.5]) {
      final steps = scroll(List.filled(16, Offset(0, notch * 15 / 120)), notch);
      expect(steps.map((s) => s!.y),
          [0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0],
          reason: 'notch $notch');
      expect(steps.every((s) => s!.x == 0), isTrue);
    }
  });

  test('a whole-notch event is left to the caller', () {
    expect(
        scroll([const Offset(0, 53), const Offset(0, -53)], 53), [null, null]);
  });

  test('scrolling back a notch sends a step back after a lost event', () {
    // GTK drops the first scroll event after the pointer enters the window.
    const down = Offset(0, 53 * 15 / 120);
    const up = Offset(0, -53 * 15 / 120);
    final steps = scroll([...List.filled(7, down), ...List.filled(8, up)], 53);
    expect(
        steps.map((s) => s!.y), [0, 0, 0, 1, 0, 0, 0, 0, 0, -1, 0, 0, 0, 0, 0]);
  });
}
