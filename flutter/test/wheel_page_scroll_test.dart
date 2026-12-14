import 'package:flutter_hbb/models/wheel_page_scroll.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a notch at one screen at a time keeps its direction', () {
    // One notch down at 150 %: x64 reports 2^31 physical pixels up.
    const x64Down = Offset(0, -2147483648 / 1.5);
    expect(pageScrollTurnedBack(x64Down, true), -x64Down);
    // A 120th of a notch right at 800 %, reported left.
    const x64Right = Offset(-2147483648 / 120 / 8, 0);
    expect(pageScrollTurnedBack(x64Right, true), -x64Right);
    // arm64 reports 2^31 - 1 down, already the right way.
    const arm64Down = Offset(0, 2147483647);
    expect(pageScrollTurnedBack(arm64Down, false), arm64Down);
    // 100 lines, the most Windows Settings offers, and the largest wheel delta.
    const most = Offset(0, -32768 / 120 * 3333);
    expect(pageScrollTurnedBack(most, true), most);
  });
}
