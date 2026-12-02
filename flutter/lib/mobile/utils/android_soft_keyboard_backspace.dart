import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

class AndroidSoftKeyboardBackspaceHandler {
  bool _handledDown = false;

  KeyEventResult handle(KeyEvent event, TextEditingController controller,
      ValueChanged<String> onChanged,
      {bool shortcutModifierPressed = false, bool inputAllowed = true}) {
    if (event.logicalKey != LogicalKeyboardKey.backspace) {
      return KeyEventResult.ignored;
    }
    if (event is KeyUpEvent) {
      final handled = _handledDown;
      _handledDown = false;
      return handled ? KeyEventResult.handled : KeyEventResult.ignored;
    }
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (event is KeyRepeatEvent && !_handledDown) {
      return KeyEventResult.ignored;
    }
    if (!inputAllowed) {
      if (event is KeyRepeatEvent && _handledDown) {
        return KeyEventResult.handled;
      }
      _handledDown = false;
      return KeyEventResult.ignored;
    }
    if (shortcutModifierPressed) {
      if (event is KeyRepeatEvent && _handledDown) {
        return KeyEventResult.handled;
      }
      _handledDown = false;
      return KeyEventResult.ignored;
    }
    final value = controller.value;
    final selection = value.selection;
    if (!selection.isValid ||
        !selection.isCollapsed ||
        selection.start == 0 ||
        !value.composing.isCollapsed) {
      if (event is KeyRepeatEvent && _handledDown) {
        return KeyEventResult.handled;
      }
      _handledDown = false;
      return KeyEventResult.ignored;
    }
    final before =
        value.text.substring(0, selection.start).characters.skipLast(1).string;
    final next = before + value.text.substring(selection.start);
    controller.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: before.length),
    );
    onChanged(next);
    _handledDown = true;
    return KeyEventResult.handled;
  }
}
