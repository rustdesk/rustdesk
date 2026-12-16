import 'package:flutter/widgets.dart';
import 'package:flutter_hbb/mobile/pages/remote_page.dart'
    show checkMobileAsciiText;
import 'package:flutter_test/flutter_test.dart';

import 'mobile_text_input_context_test.dart' show currentClient, lateEdit;
import 'mobile_text_input_test.dart' show InputFixture;

void main() {
  testWidgets('old Wayland rejects an IME edit before its Backspaces',
      (tester) async {
    final input = InputFixture()..remoteText = 'test';
    await input.mount(tester, validateText: checkMobileAsciiText);
    for (final word in ['ㄱ', '가', '각', 'a', 'â', 'ấ']) {
      await input.type(tester, word, composing: true);
    }
    expect(input.remoteText, 'testa');
    expect(input.backspaces, 0);
    expect(input.errors.last.toString(), contains('1.4.6'));
    await input.type(tester, 'b');
    await input.type(tester, '');
    expect(input.backspaces, 1);
    expect(input.remoteText, 'testa');
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('appending Thai marks sends only new text without Backspace',
      (tester) async {
    final input = InputFixture();
    await input.mount(tester);
    for (final word in ['ก', 'กิ', 'กิ่', 'กิ่ง']) {
      await input.type(tester, word, composing: true);
    }
    expect(input.backspaces, 0);
    expect(input.remoteText, 'กิ่ง');
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  final platforms =
      TargetPlatformVariant({TargetPlatform.android, TargetPlatform.iOS});
  for (final (name, initial, remaining) in [
    ('family emoji', 'he👨‍👩‍👧‍👦', 'he'),
    ('combining accent', 'hee\u0301', 'he'),
    ('partial emoji', 'he👨‍👩‍👧‍👦', 'he👨‍👩‍👧'),
  ]) {
    testWidgets(
        'deleting $name retires old text without retyping its remainder',
        (tester) async {
      final input = InputFixture();
      await input.mount(tester);
      await input.type(tester, initial);
      final client = currentClient(tester);
      await input.type(tester, remaining);
      expect(input.sent, [(initial, false)]);
      await lateEdit(tester, client, insertion: true);
      expect(input.errors, isEmpty);
      await input.type(tester, 'x');
      expect(input.sent, [(initial, false), ('x', false)]);
      expect(input.backspaces, 1);
      expect(tester.testTextInput.hasAnyClients, isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
    }, variant: platforms);
  }
}
