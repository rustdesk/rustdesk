import 'package:flutter_hbb/common/widgets/touch_scroll.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('equal drag distances send equal steps at different rates', () {
    for (final sign in [-1, 1]) {
      for (final parts in [
        List.filled(48, 1.0),
        List.filled(160, 0.3),
        List.filled(12, 4.0),
        [48.0],
        [0.0, 5.25, 7.5, 35.25],
      ]) {
        final scroll = TouchScroll();
        final steps = parts.map((dy) => scroll.add(sign * dy)).toList();
        expect(steps.reduce((a, b) => a + b), sign * 12);
      }
    }
  });

  test('long drags retain fractional motion', () {
    final scroll = TouchScroll();
    var steps = 0;
    for (var i = 0; i < 10000; i++) {
      steps += scroll.add(0.1);
    }
    expect(steps, 250);
  });

  test('small reversals cancel without scrolling', () {
    final scroll = TouchScroll();
    expect([2.0, -0.1, 2.0, -3.9].map(scroll.add).toList(), [0, 0, 0, 0]);
    expect([2.0, -2.0, 2.0, -2.0].map(scroll.add).toList(), [0, 0, 0, 0]);
  });

  test('crossing zero preserves signed motion at the step boundary', () {
    for (final sign in [-1, 1]) {
      final scroll = TouchScroll();
      expect(scroll.add(sign * 3.0), 0);
      expect(scroll.add(sign * -7.0), -sign);
      expect(scroll.add(sign * 3.999), 0);
      expect(scroll.add(sign * 0.001), sign);
      expect(scroll.add(sign * -4.0), -sign);
    }
  });

  test('coalesced motion and extreme deltas leave no backlog', () {
    final scroll = TouchScroll();
    expect(scroll.add(400), 100);
    expect(scroll.add(double.negativeInfinity), 0);
    expect(scroll.add(double.maxFinite), 10000);
    expect(scroll.add(-double.maxFinite), -10000);
    expect(scroll.add(1), 0);
  });

  test('partial steps stay in the current drag only', () {
    final scroll = TouchScroll();
    expect(scroll.add(7), 1);
    expect(scroll.add(1), 1);
    expect(scroll.add(-3), 0);
    expect(scroll.add(double.nan), 0);
    expect(scroll.add(double.infinity), 0);
    expect(scroll.add(8), 1);
    scroll.reset();
    expect(scroll.add(3), 0);
  });
}
