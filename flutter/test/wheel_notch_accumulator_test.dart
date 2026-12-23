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

  test('only a one-notch event, or one of far more, is left to the caller', () {
    expect(
        scroll([const Offset(0, 53), const Offset(0, -53)], 53), [null, null]);
    // Windows at three lines, after Flutter read a screen at a time: 2^31 px.
    expect(scroll([const Offset(0, -2147483648)], 100), [null]);
    expect(scroll([const Offset(0, 106)], 53), [(x: 0, y: 2)]);
    // Also one notch with part of a notch pending, which stays for the events
    // after it.
    const eighth = Offset(0, 53 / 8);
    final steps = scroll([
      ...List.filled(3, eighth),
      const Offset(0, 53),
      eighth,
      const Offset(0, 106),
    ], 53);
    expect(steps.map((s) => s == null ? null : (s.x, s.y)),
        [(0, 0), (0, 0), (0, 0), null, (0, 1), (0, 2)]);
  });

  test('with a bound of one notch, only parts of a notch add up', () {
    // Android: 64 dp a notch, and a wheel turned fast reports up to four.
    final acc = WheelNotchAccumulator(maxNotches: 1);
    final steps = [
      for (final d in [
        ...List.filled(8, const Offset(0, 8)),
        const Offset(0, 256)
      ])
        acc.add(d, 64)
    ];
    expect(steps.map((s) => s?.y), [0, 0, 0, 1, 0, 0, 0, 0, null]);
  });

  test('an event steps only on the axis it moves most', () {
    // A TrackPoint scrolling sideways also moves a little up or down.
    final steps = scroll(List.filled(8, const Offset(53 / 4, 53 / 16)), 53);
    expect(steps.fold(0, (sum, s) => sum + s!.x), 2);
    expect(steps.every((s) => s!.y == 0), isTrue);
  });

  test('a lost event costs no notch and adds no step', () {
    // libinput sends the first half notch of a scroll as one event, which GTK
    // drops when it is the first after the pointer enters the window.
    const half = Offset(0, 53 / 2);
    const eighth = Offset(0, 53 / 8);
    final steps = scroll([
      ...List.filled(4, eighth),
      const Offset(53, 0),
      -half,
      ...List.filled(4, -eighth),
    ], 53);
    expect(steps.map((s) => s == null ? null : (s.x, s.y)), [
      (0, 0), (0, 0), (0, 0), (0, 1), //
      null, // a whole notch: sent as before
      (0, -1), (0, 0), (0, 0), (0, 0), (0, 0),
    ]);
  });
}
