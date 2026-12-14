import 'package:flutter/foundation.dart';
import 'package:flutter_hbb/models/rustdesk_terminal.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xterm/xterm.dart';

RustDeskTerminal _terminal(List<String> output) => RustDeskTerminal(
      clipboardWritePermission: () => TerminalClipboardWritePermission.denied,
      onClipboardWrite: (_) async => false,
    )..onOutput = output.add;

void main() {
  late List<String> output;

  setUp(() => output = <String>[]);
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  test('inserts one Linux IME commit once, however often the embedder repeats it',
      () {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    final terminal = _terminal(output);
    // The GTK embedder forwards the committed value again from the queued
    // update of the same commit; the copies land within the same millisecond.
    for (var i = 0; i < 3; i++) {
      terminal.textInput('为什么');
    }
    expect(output, ['为什么']);
  });

  test('keeps the same word typed again after a key press', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    final terminal = _terminal(output);
    terminal.textInput('你好');
    // A second composition consumes its own keys, so only the commit is left.
    terminal.keyInput(TerminalKey.keyN);
    terminal.textInput('你好');
    expect(output, ['你好', '你好']);
  });

  test('keeps auto-repeat of the same character every 30 ms', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    final terminal = _terminal(output);
    for (var i = 0; i < 5; i++) {
      terminal.keyInput(TerminalKey.keyK);
      terminal.textInput('k');
      await Future<void>.delayed(const Duration(milliseconds: 30));
    }
    expect(output, List.filled(5, 'k'));
  });

  test('keeps two identical pastes even with no key press in between', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    final terminal = _terminal(output);
    // xterm sends an unbracketed paste through textInput.
    terminal.paste('ls');
    terminal.paste('ls');
    expect(output, ['ls', 'ls']);
  });

  test('keeps every commit outside the Linux GTK embedder', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    final terminal = _terminal(output);
    terminal.textInput('a');
    terminal.textInput('a');
    expect(output, ['a', 'a']);
  });
}
