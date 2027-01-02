import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/mobile/pages/remote_page.dart'
    show mobileTextValidator, submitMobileText;
import 'package:flutter_hbb/mobile/utils/mobile_ime_input.dart';
import 'package:flutter_hbb/mobile/utils/mobile_input_session.dart';
import 'package:flutter_test/flutter_test.dart';

import 'mobile_ime_input_test.dart' show replacement;
import 'mobile_shortcut_dispatch_test.dart' show mobileLinuxPeer;
import 'mobile_text_input_context_test.dart' show currentClient, lateEdit;
import 'mobile_text_input_test.dart' show InputFixture;

void main() {
  for (final (platform, version, text, sample) in [
    ('X11', '1.5.4', '12\t34', 'a Tab'),
    ('X11', '1.5.4', 'a\nb', 'a line feed'),
    ('X11', '1.5.4', 'a\rb', 'a carriage return'),
    ('X11', '1.5.4', 'a\r\nb', 'CRLF'),
    (kPeerPlatformLinux, '1.5.4', '25\n', 'a trailing line feed'),
    (kPeerPlatformLinux, '1.5.4', '25\r', 'a trailing carriage return'),
    (kPeerPlatformLinux, '1.5.4', '25\r\n', 'trailing CRLF'),
    (kPeerPlatformLinux, '1.5.4', '25\t', 'a trailing Tab'),
    (kPeerPlatformAndroid, '1.5.4', '25\n', 'a trailing line feed'),
    (kPeerPlatformAndroid, '1.5.4', '25\r', 'a trailing carriage return'),
    (kPeerPlatformAndroid, '1.5.4', '25\r\n', 'trailing CRLF'),
    (kPeerPlatformAndroid, '1.5.4', '25\t', 'a trailing Tab'),
    (kPeerPlatformWindows, '1.4.5', 'ab\ncd', 'a line break'),
    (kPeerPlatformWindows, '1.5.4', '25\t', 'a trailing Tab'),
    (kPeerPlatformWindows, '1.5.4', '25\r', 'a trailing carriage return'),
    (kPeerPlatformMacOS, '1.5.5', 'ab\ncd', 'a line feed'),
    (kPeerPlatformMacOS, '1.5.5', 'ab\rcd', 'a carriage return'),
    (kPeerPlatformMacOS, '1.5.5', 'ab\r\ncd', 'CRLF'),
    (kPeerPlatformLinux, '1.4.5', "it's", 'an apostrophe'),
    (kPeerPlatformLinux, '1.4.5', 'a@example.com', 'an email address'),
    (kPeerPlatformLinux, '1.4.9', "it's", 'an apostrophe'),
    (kPeerPlatformLinux, '1.5.4', 'x^2', 'a caret'),
  ]) {
    test(
        'Gboard replacement after $sample preserves text on $platform $version',
        () async {
      final peer = mobileLinuxPeer(version);
      if (platform != 'X11') peer.platform = platform;
      peer.platformAdditions[kPlatformAdditionsIsWayland] =
          platform == kPeerPlatformLinux;
      final sent = <String>[];
      Future<void> send(String value, [bool shift = false]) async =>
          sent.add(shift ? 'Shift+$value' : value);
      final session = MobileInputSession(canSend: () => true, sendText: send);
      final ime = MobileImeInput(forwardComposing: true);
      final edit = ime.update([
        replacement(oldText: ' ', start: 1, end: 1, text: text),
      ]);
      await submitMobileText(session, peer, edit.text,
          resetContext: ime.reset, sendKey: send);
      expect(sent.join(),
          text.replaceAll('@', 'Shift+2').replaceAll('\r\n', '\n'));

      final old = ime.value.text;
      ime.update([
        TextEditingDeltaNonTextUpdate(
            oldText: old,
            selection: TextSelection(baseOffset: 0, extentOffset: old.length),
            composing: TextRange.empty),
      ]);
      final paste = ime.update([
        ime.backspace(),
        replacement(oldText: '', start: 0, end: 0, text: 'x'),
      ]);
      expect((paste.backspaces, paste.text), (0, 'x'));
    });
  }

  for (final platform in [kPeerPlatformWindows, kPeerPlatformMacOS]) {
    test('$platform preserves single key input before 1.4.6', () async {
      final peer = mobileLinuxPeer('1.4.5')..platform = platform;
      final sent = <String>[];
      final input = MobileInputSession(
          canSend: () => true, sendText: (text) async => sent.add('seq:$text'));
      Future<void> submit(String text) => submitMobileText(input, peer, text,
          resetContext: () => sent.add('reset'),
          sendKey: (key, shift) async => sent.add('key:$key'));
      await submit('h');
      await submit('hello');
      await submit('😀');
      peer.version = '1.4.6';
      await submit('h');
      expect(sent, ['key:h', 'seq:hello', 'seq:😀', 'seq:h']);
    });
  }

  test('Linux text dispatch follows the receiver keyboard backend', () async {
    final sent = <String>[];
    final peer = mobileLinuxPeer('1.4.5');
    final input = MobileInputSession(
        canSend: () => true, sendText: (text) async => sent.add('seq:$text'));
    Future<void> submit(String text) => submitMobileText(input, peer, text,
        resetContext: () => sent.add('reset'),
        sendKey: (key, shift) async => sent.add(shift ? 'Shift+$key' : key));
    await submit('a');
    await submit('é');
    await submit('100₽');
    await submit('10—20');
    expect(sent, ['a', 'é', 'seq:100₽', 'seq:10—20']);
    sent.clear();
    peer.version = '1.4.6';
    // Correcting "teh" to "the" sends "he" after two Backspaces.
    await submit('he');
    await submit(' A!');
    await submit('\r');
    expect(sent, ['h', 'e', 'VK_SPACE', 'A', '!', 'reset', 'seq:\r']);
    sent.clear();
    await submit('\n');
    expect(sent, ['reset', 'seq:\n']);

    // Without libxdo, replacing a dropped paste would erase earlier text.
    for (final word in ['100₽', '你好', 'café', '안녕하세요']) {
      sent.clear();
      await submit(word);
      expect(sent, word.split(''));
    }
    sent.clear();
    await submit('e\u0301');
    await submit('a😀');
    await submit('👍🏽');
    await submit('🇨🇦');
    expect(sent, ['seq:e\u0301', 'a', '😀', 'seq:👍🏽', 'seq:🇨🇦']);

    sent.clear();
    peer.version = '1.2.3';
    peer.platformAdditions[kPlatformAdditionsIsWayland] = true;
    await submit('a');
    await submit('ow ');
    await expectLater(() => submit('Hello'), throwsStateError);
    await expectLater(() => submit('hello!'), throwsStateError);
    peer.version = '1.2.4';
    await submit('H!');
    expect(sent, ['a', 'o', 'w', 'VK_SPACE', 'Shift+h', 'Shift+1']);
    sent.clear();
    peer.version = '1.4.5';
    await submit('abcA');
    await expectLater(() => submit('é'), throwsStateError);
    expect(sent, ['a', 'b', 'c', 'Shift+a']);

    sent.clear();
    peer.version = '1.4.6';
    await submit("it's");
    await submit('é');
    peer.version = '1.5.4';
    await submit('é^');
    await submit('abc123');
    expect(sent, ["seq:it's", 'seq:é', 'seq:é^', 'seq:abc123']);
  });

  testWidgets('X11 replacement preserves existing text without libxdo',
      (tester) async {
    final peer = mobileLinuxPeer('1.5.4');
    final input = InputFixture();
    // An X11 receiver without libxdo drops text sequences.
    final session =
        MobileInputSession(canSend: () => true, sendText: (_) async {});
    await input.mount(tester,
        submit: (text, _) => submitMobileText(session, peer, text,
            resetContext: input.controller.resetContext,
            sendKey: (key, shift) async => input.remoteText += key));
    for (final sample in [
      'ok😀',
      '1\u202f000',
      'a\u00a0b',
      '中\u3000文',
      '\u200e-25',
      '\u061c-٢٥',
      '19\u200f/12\u200f/2026',
    ]) {
      input.controller.resetContext();
      input.remoteText = 'test';
      await input.type(tester, sample);
      final pasted = input.remoteText;
      await input.type(tester, 'x');
      expect((pasted, input.remoteText), ('test$sample', 'testx'));
    }
    expect(input.errors, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('Wayland 1.2.3 word deletion preserves the preceding text',
      (tester) async {
    final peer = mobileLinuxPeer('1.2.3');
    peer.platformAdditions[kPlatformAdditionsIsWayland] = true;
    final input = InputFixture()..remoteText = 'test';
    await input.mount(tester, validateText: mobileTextValidator(peer));
    for (final letter in 'Hello'.split('')) {
      final text = tester.testTextInput.editingState!['text'] as String;
      await input.type(tester, text.substring(1) + letter, composing: true);
    }
    await input.type(tester, '');
    expect(input.backspaces, 4);
    expect(input.remoteText, 'test');
    await input.type(tester, 'hello', composing: true);
    await input.type(tester, 'hello!');
    expect(input.remoteText, 'testhello');
    expect(input.errors, hasLength(2));
    expect(input.errors.last.toString(), contains('1.2.4'));
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('old Wayland rejects an IME edit before its Backspaces',
      (tester) async {
    final peer = mobileLinuxPeer('1.4.5');
    peer.platformAdditions[kPlatformAdditionsIsWayland] = true;
    final input = InputFixture()..remoteText = 'test';
    await input.mount(tester, validateText: mobileTextValidator(peer));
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
