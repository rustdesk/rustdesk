import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/models/rustdesk_terminal.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xterm/xterm.dart';

/// Mounts the terminal through xterm's real TerminalView, with the same key
/// hook TerminalMouseInteraction installs, so a regression that only shows up
/// through `TerminalView._onInsert` (it calls keyInput for single characters)
/// is caught too.
Future<(List<String>, RustDeskTerminal)> _mount(WidgetTester tester) async {
  final output = <String>[];
  final terminal = RustDeskTerminal(
    clipboardWritePermission: () => TerminalClipboardWritePermission.denied,
    onClipboardWrite: (_) async => false,
  )..onOutput = output.add;
  await tester.pumpWidget(
    MaterialApp(
      home: SizedBox(
        width: 400,
        height: 200,
        child: TerminalView(
          terminal,
          onKeyEvent: (node, event) {
            terminal.noteKeyEvent(event);
            return KeyEventResult.ignored;
          },
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.byType(TerminalView));
  await tester.pumpAndSettle();
  // xterm starts a 300 ms tap timer, so let it fire before the test ends.
  await tester.pump(const Duration(milliseconds: 400));
  return (output, terminal);
}

void _platform(TargetPlatform platform) {
  debugDefaultTargetPlatformOverride = platform;
}

void _commit(WidgetTester tester, String text) {
  tester.testTextInput.updateEditingValue(TextEditingValue(
    text: text,
    selection: TextSelection.collapsed(offset: text.length),
  ));
}

void main() {
  testWidgets('inserts one IME commit once, however often the embedder repeats it',
      (tester) async {
    _platform(TargetPlatform.linux);
    final (output, _) = await _mount(tester);
    for (final text in ['a', '你', '你好']) {
      output.clear();
      for (var i = 0; i < 3; i++) {
        _commit(tester, text);
      }
      await tester.pump();
      expect(output, [text], reason: 'one commit of "$text" must insert once');
    }
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('keeps the same word committed again after the window expires',
      (tester) async {
    _platform(TargetPlatform.linux);
    final (output, _) = await _mount(tester);
    _commit(tester, '你好');
    await tester.pump();
    // The latch reads DateTime.now(), which the fake test clock does not
    // advance, so wait for real time here.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    // No key event in between, so only the window can tell these apart.
    _commit(tester, '你好');
    await tester.pump();
    expect(output, ['你好', '你好']);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('keeps the same word typed again after a key press',
      (tester) async {
    _platform(TargetPlatform.linux);
    final (output, _) = await _mount(tester);
    _commit(tester, '你好');
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.keyN, character: 'n');
    _commit(tester, '你好');
    await tester.pump();
    expect(output, ['你好', '你好']);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('keeps the commit that follows an auto-repeat', (tester) async {
    _platform(TargetPlatform.linux);
    final (output, _) = await _mount(tester);
    // Auto repeat arrives as a KeyRepeatEvent, not a KeyDownEvent. Without
    // counting it, the second commit falls inside the window of the first and
    // is dropped, so a held key would insert once.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyK, character: 'k');
    await tester.pump();
    _commit(tester, 'k');
    await tester.pump();
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.keyK, character: 'k');
    await tester.pump();
    _commit(tester, 'k');
    await tester.pump();
    expect(output, ['k', 'k']);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('keeps two identical pastes', (tester) async {
    _platform(TargetPlatform.linux);
    final (output, terminal) = await _mount(tester);
    // xterm sends an unbracketed paste through textInput.
    terminal.paste('ls');
    terminal.paste('ls');
    expect(output, ['ls', 'ls']);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('keeps every commit outside the Linux GTK embedder',
      (tester) async {
    _platform(TargetPlatform.windows);
    final (output, _) = await _mount(tester);
    for (var i = 0; i < 2; i++) {
      _commit(tester, 'a');
    }
    await tester.pump();
    expect(output, ['a', 'a']);
    debugDefaultTargetPlatformOverride = null;
  });
}
