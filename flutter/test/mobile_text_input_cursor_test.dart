import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/mobile/widgets/mobile_text_input.dart';
import 'package:flutter_test/flutter_test.dart';

import 'mobile_text_input_test.dart' show InputFixture;
import 'mobile_text_input_context_test.dart' show currentClient;

void main() {
  testWidgets('floating cursor moves remotely and retires its old text context',
      verifyFloatingCursor,
      variant: TargetPlatformVariant.only(TargetPlatform.iOS));
  testWidgets('native cursor movement edits the remote insertion point',
      verifyNativeCursor,
      variant: TargetPlatformVariant.only(TargetPlatform.android));
  testWidgets('swiping two spaces preserves the RTL paragraph after the caret',
      (tester) async {
    final input = InputFixture();
    const paragraph = 'שלום לכולם';
    final editor = RemoteEditor(rtl: true)..text = paragraph;
    await mount(tester, input, editor);
    await input.type(tester, '  ');
    await input.type(tester, '');
    expect(editor.text, ' $paragraph');
    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    expect(editor.text, paragraph);
    expect(input.errors, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  testWidgets('swiping away an indented line preserves surrounding text',
      (tester) async {
    final input = InputFixture();
    final editor = RemoteEditor()
      ..text = 'test\n.\nnext'
      ..cursor = 'test\n'.length;
    await mount(tester, input, editor);
    await input.type(tester, '    return 1');
    await input.type(tester, '');
    await input.type(tester, 'x');
    expect(editor.text, 'test\nx.\nnext');
    expect(input.errors, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  testWidgets('replacing mixed indentation preserves the preceding line',
      (tester) async {
    final input = InputFixture();
    final editor = RemoteEditor()
      ..text = 'test\n.\nnext'
      ..cursor = 'test\n'.length;
    await mount(tester, input, editor);
    await input.type(tester, '\t    pass');
    await input.type(tester, 'x');
    expect(editor.text, 'test\n    x.\nnext');
    expect(input.errors, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  testWidgets('replacing a tab-indented word twice keeps a single copy',
      (tester) async {
    final input = InputFixture();
    final editor = RemoteEditor()
      ..text = 'test\n.\nnext'
      ..cursor = 'test\n'.length;
    await mount(tester, input, editor);
    await input.type(tester, '\t\tpass');
    await input.type(tester, 'x');
    expect(editor.text, 'test\nx.\nnext');
    await input.type(tester, 'x');
    expect(editor.text, 'test\nx.\nnext');
    expect(editor.cursor, 'test\nx'.length);
    expect(input.errors, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  testWidgets('swiping a word after unindenting preserves the next line',
      (tester) async {
    final input = InputFixture();
    final editor = RemoteEditor()..text = '\nprint(2)';
    await mount(tester, input, editor);
    await input.type(tester, '    ');
    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    expect(editor.text, '\nprint(2)');
    final text = tester.testTextInput.editingState!['text'] as String;
    await input.type(tester, '${text.substring(1)}pass', composing: true);
    expect(editor.text, 'pass\nprint(2)');
    await input.type(tester, '');
    await input.type(tester, 'x');
    expect(editor.text, 'x\nprint(2)');
    expect(input.errors, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  final preservesPrefix = allOf(startsWith('test'), endsWith('x'));
  for (final (change, word, correction, expected) in [
    ('accent removal', 'Noe\u0308l', 'Noel', preservesPrefix),
    ('decomposed accent change', 'avo\u0301', 'avo\u0302', preservesPrefix),
    ('precomposed accent change', 'avó', 'avô', equals('testx')),
  ]) {
    testWidgets('replacing a word after $change preserves earlier text',
        (tester) async {
      final input = InputFixture();
      final editor = RemoteEditor()
        ..text = 'test'
        ..cursor = 'test'.length;
      await mount(tester, input, editor);
      await input.type(tester, word);
      await input.type(tester, correction);
      await input.type(tester, 'x');
      expect(editor.text, expected);
      expect(input.errors, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  }
  for (final (word, candidate) in [
    ('กิง', 'กิ่ง'),
    ('กิง', 'กิ่งไม้'),
    ('กิ่ง', 'กิง'),
    ('ป่า', 'ป้า'),
    ('ป่า', 'ป้าย'),
    ('เก่ง', 'แก่ง'),
    ('cafe\u0301', 'cafes'),
    ('café', 'cafes'),
    ('✌️', '✌🏿'),
    ('☝️', '☝🏼'),
  ]) {
    testWidgets('correcting $word to $candidate preserves the base and caret',
        (tester) async {
      final input = InputFixture();
      final editor = RemoteEditor();
      await mount(tester, input, editor);
      await input.type(tester, word, composing: true);
      await input.type(tester, candidate);
      expect(editor.text, candidate);
      expect(editor.cursor, candidate.length);
      await tester.pumpWidget(const SizedBox.shrink());
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  }

  testWidgets('Backspace during Thai composition keeps the remaining word',
      (tester) async {
    final input = InputFixture();
    final editor = RemoteEditor();
    await mount(tester, input, editor);
    for (final word in ['กิ่', 'กิ', 'ก', 'กิ', 'กิ่', 'กิ่ง']) {
      await input.type(tester, word, composing: true);
      expect(editor.text, word);
    }
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}

Future<void> verifyFloatingCursor(WidgetTester tester) async {
  final input = InputFixture();
  final editor = RemoteEditor();
  await mount(tester, input, editor);
  await input.type(tester, 'hello');
  await floating(tester, 'Start', Offset.zero);
  await floating(tester, 'Update', const Offset(-24, 0));
  await floating(tester, 'End', Offset.zero);
  expect(editor.cursor, 3);
  expect(editor.text, 'hello');
  await input.type(tester, 'X');
  expect(editor.text, 'helXlo');
  expect(input.errors, isEmpty);
  await tester.pumpWidget(const SizedBox.shrink());
}

Future<void> verifyNativeCursor(WidgetTester tester) async {
  final input = InputFixture();
  final editor = RemoteEditor();
  await mount(tester, input, editor);
  await input.type(tester, 'hello');
  await input.deltas(tester, [
    {
      'oldText': ' hello',
      'deltaStart': -1,
      'deltaEnd': -1,
      'deltaText': '',
      'selectionBase': 3,
      'selectionExtent': 3,
      'composingBase': -1,
      'composingExtent': -1,
    },
  ]);
  expect(editor.cursor, 2);
  expect(editor.text, 'hello');
  await input.deltas(tester, [
    {
      'oldText': ' hello',
      'deltaStart': 3,
      'deltaEnd': 3,
      'deltaText': 'X',
      'selectionBase': 4,
      'selectionExtent': 4,
      'composingBase': 3,
      'composingExtent': 4,
    },
  ]);
  expect(editor.text, 'heXllo');
  expect(editor.cursor, 3);
  expect(input.errors, isEmpty);
  await tester.pumpWidget(const SizedBox.shrink());
}

Future<void> floating(WidgetTester tester, String state, Offset offset) async {
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    SystemChannels.textInput.name,
    SystemChannels.textInput.codec.encodeMethodCall(MethodCall(
      'TextInputClient.updateFloatingCursor',
      [
        currentClient(tester),
        'FloatingCursorDragState.${state.toLowerCase()}',
        {'X': offset.dx, 'Y': offset.dy}
      ],
    )),
    (_) {},
  );
  await tester.pump();
}

class RemoteEditor {
  RemoteEditor({this.rtl = false});

  final bool rtl;
  String text = '';
  int cursor = 0;

  Future<void> insert(String value, bool enter) async {
    text = text.replaceRange(cursor, cursor, value);
    cursor += value.length;
  }

  Future<void> arrow(String key) async {
    final backwards = (key == 'VK_LEFT') != rtl;
    if (backwards && cursor == 0) return;
    // GTK moves by grapheme even when Backspace removes a single mark.
    cursor += backwards
        ? -text.substring(0, cursor).characters.last.length
        : text.substring(cursor).characters.first.length;
  }

  Future<void> backspace() async {
    // QGIS converts the remaining tab to spaces when unindenting.
    const indent = '    ';
    final prefix = text.substring(0, cursor);
    final line = prefix.substring(prefix.lastIndexOf('\n') + 1);
    if (line == indent || line == '\t$indent') {
      final remaining = line == indent ? '' : indent;
      text = text.replaceRange(cursor - line.length, cursor, remaining);
      cursor -= line.length - remaining.length;
      return;
    }
    // NSTextView removes the Thai mark alone but deletes a whole accented
    // Latin letter or emoji with a single Backspace.
    final last = prefix.characters.last;
    final start = cursor - (RegExp(r'[ก-ฮ]').hasMatch(last) ? 1 : last.length);
    text = text.replaceRange(start, cursor, '');
    cursor = start;
  }
}

Future<void> mount(
    WidgetTester tester, InputFixture input, RemoteEditor editor) async {
  addTearDown(input.controller.dispose);
  addTearDown(input.focus.dispose);
  await tester.pumpWidget(MaterialApp(
    home: MobileTextInput(
      controller: input.controller,
      focusNode: input.focus,
      onSubmit: editor.insert,
      onRemoteBackspace: editor.backspace,
      onRemoteArrow: editor.arrow,
      onError: (error, _) => input.errors.add(error),
    ),
  ));
  input.focus.requestFocus();
  await tester.pump();
}
