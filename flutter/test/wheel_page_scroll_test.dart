import 'package:flutter_hbb/models/wheel_page_scroll.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a notch at one screen at a time keeps its direction', () {
    // One notch down at 150 %: x64 reports 2^31 physical pixels up.
    const x64Down = Offset(0, -2147483648 / 1.5);
    expect(pageScrollTurnedBack(x64Down, 1.5, true), -x64Down);
    // arm64 reports 2^31 - 1 down, already the right way.
    const arm64Down = Offset(0, 2147483647);
    expect(pageScrollTurnedBack(arm64Down, 1, false), arm64Down);
    // 100 lines, the most Windows offers, with the largest wheel delta.
    const most = Offset(0, -273 * 3333.0);
    expect(pageScrollTurnedBack(most, 1, true), most);
  });
}
