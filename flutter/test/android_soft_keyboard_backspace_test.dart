import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_hbb/mobile/utils/android_soft_keyboard_backspace.dart';

void main() {
  KeyEvent backspace({bool up = false}) => up
      ? KeyUpEvent(
          physicalKey: PhysicalKeyboardKey.backspace,
          logicalKey: LogicalKeyboardKey.backspace,
          timeStamp: Duration.zero,
        )
      : KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.backspace,
          logicalKey: LogicalKeyboardKey.backspace,
          timeStamp: Duration.zero,
        );

  test('IME Backspace keeps hidden field aligned with remote deletion', () {
    final handler = AndroidSoftKeyboardBackspaceHandler();
    final padding = '1' * 1024;
    final controller = TextEditingController.fromValue(TextEditingValue(
      text: '${padding}abxdef',
      selection: TextSelection.collapsed(offset: padding.length + 6),
    ));
    final edits = <String>[];
    for (var i = 0; i < 6; i++) {
      expect(handler.handle(backspace(), controller, edits.add),
          KeyEventResult.handled);
      expect(handler.handle(backspace(up: true), controller, edits.add),
          KeyEventResult.handled);
    }
    expect(controller.text, padding);
    expect(edits, [
      '${padding}abxde',
      '${padding}abxd',
      '${padding}abx',
      '${padding}ab',
      '${padding}a',
      padding,
    ]);
    controller.dispose();
  });

  test('leaves composing text and unrelated keys to existing handlers', () {
    final handler = AndroidSoftKeyboardBackspaceHandler();
    final controller = TextEditingController.fromValue(const TextEditingValue(
      text: 'word',
      selection: TextSelection.collapsed(offset: 4),
      composing: TextRange(start: 0, end: 4),
    ));
    final edits = <String>[];
    expect(handler.handle(backspace(), controller, edits.add),
        KeyEventResult.ignored);
    expect(handler.handle(backspace(up: true), controller, edits.add),
        KeyEventResult.ignored);
    expect(controller.text, 'word');
    expect(edits, isEmpty);
    controller.dispose();
  });

  test('Backspace immediately after opening consumes one filler character', () {
    final handler = AndroidSoftKeyboardBackspaceHandler();
    final padding = '1' * 1024;
    final controller = TextEditingController.fromValue(TextEditingValue(
      text: padding,
      selection: TextSelection.collapsed(offset: padding.length),
    ));
    final edits = <String>[];
    expect(handler.handle(backspace(), controller, edits.add),
        KeyEventResult.handled);
    expect(controller.text, '1' * 1023);
    expect(edits, ['1' * 1023]);
    controller.dispose();
  });
}
