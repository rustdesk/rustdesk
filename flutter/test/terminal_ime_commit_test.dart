import 'package:flutter/foundation.dart';
import 'package:flutter_hbb/models/rustdesk_terminal.dart';
import 'package:flutter_test/flutter_test.dart';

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

  test('keeps the same word typed a second time later', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    final terminal = _terminal(output);
    terminal.textInput('为什么');
    // A person types the same word again, well outside the 50 ms window.
    await Future<void>.delayed(const Duration(milliseconds: 80));
    terminal.textInput('为什么');
    expect(output, ['为什么', '为什么']);
  });

  test('keeps every commit outside the Linux GTK embedder', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    final terminal = _terminal(output);
    terminal.textInput('a');
    terminal.textInput('a');
    expect(output, ['a', 'a']);
  });

  test('keeps two identical pastes with unbracketed paste mode', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    final terminal = _terminal(output);
    // xterm sends an unbracketed paste through textInput.
    terminal.paste('ls');
    terminal.paste('ls');
    expect(output, ['ls', 'ls']);
  });
}
