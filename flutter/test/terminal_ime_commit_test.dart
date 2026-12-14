import 'package:flutter/foundation.dart';
import 'package:flutter_hbb/models/rustdesk_terminal.dart';
import 'package:flutter_test/flutter_test.dart';

RustDeskTerminal _terminal() => RustDeskTerminal(
      clipboardWritePermission: () => TerminalClipboardWritePermission.denied,
      onClipboardWrite: (_) async => false,
    );

void main() {
  late RustDeskTerminal terminal;

  setUp(() {
    terminal = _terminal();
  });

  tearDown(() => debugDefaultTargetPlatformOverride = null);

  test('drops the copy forwarded again for one Linux IME commit', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    // The GTK embedder forwards the committed value again from preedit-end and
    // from the async reset, all within the same millisecond.
    final commit = DateTime(2026);
    expect(terminal.isRepeatedCommit('为什么', commit), isFalse);
    expect(terminal.isRepeatedCommit('为什么',
        commit.add(const Duration(milliseconds: 1))), isTrue);
    expect(terminal.isRepeatedCommit('为什么',
        commit.add(const Duration(milliseconds: 2))), isTrue);
  });

  test('keeps a later commit of the same text', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    final commit = DateTime(2026);
    terminal.isRepeatedCommit('为什么', commit);
    // A person types the same word again a second later.
    expect(terminal.isRepeatedCommit('为什么', commit.add(const Duration(seconds: 1))),
        isFalse);
  });

  test('keeps every commit outside the Linux GTK embedder', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    final commit = DateTime(2026);
    expect(terminal.isRepeatedCommit('a', commit), isFalse);
    expect(terminal.isRepeatedCommit('a',
        commit.add(const Duration(milliseconds: 1))), isFalse);
  });
}
