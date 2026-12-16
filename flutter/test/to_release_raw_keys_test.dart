// ignore_for_file: deprecated_member_use

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show KeyEventResult;
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_hbb/models/input_model.dart';

// GDK keyvals.
const int _ctrlL = 0xffe3;
const int _ctrlR = 0xffe4;
const int _shiftL = 0xffe1;
const int _altL = 0xffe9;
const int _superL = 0xffeb;

// X11 hardware keycodes (evdev + 8).
const Map<int, int> _scanCodes = {
  _ctrlL: 37,
  _ctrlR: 105,
  _shiftL: 50,
  _altL: 64,
  _superL: 133,
};

// GDK modifier masks.
const int _shiftMask = 1 << 0;
const int _ctrlMask = 1 << 2;
const int _altMask = 1 << 3;

RawKeyEventDataLinux _data(int keyCode, int modifiers, bool isDown) =>
    RawKeyEventDataLinux(
      keyHelper: KeyHelper('gtk'),
      keyCode: keyCode,
      scanCode: _scanCodes[keyCode]!,
      unicodeScalarValues: 0,
      modifiers: modifiers,
      isDown: isDown,
    );

RawKeyDownEvent _down(int keyCode, {int modifiers = 0}) =>
    RawKeyDownEvent(data: _data(keyCode, modifiers, true));

RawKeyUpEvent _up(int keyCode, {int modifiers = 0}) =>
    RawKeyUpEvent(data: _data(keyCode, modifiers, false));

// isAltPressed/isControlPressed/... read RawKeyboard's pressed-key state, so
// feed it first, as the framework does before the app's handler runs.
void _press(ToReleaseRawKeys keys, RawKeyDownEvent e) {
  RawKeyboard.instance.handleRawKeyEvent(e);
  keys.updateKeyDown(e.logicalKey, e);
}

void _release(ToReleaseRawKeys keys, RawKeyUpEvent e) {
  RawKeyboard.instance.handleRawKeyEvent(e);
  keys.updateKeyUp(e.logicalKey, e);
}

// Super_L may decode to metaLeft or superKey; accept either slot.
RawKeyEvent? _superSlot(ToReleaseRawKeys keys) =>
    keys.lastLCommandKeyEvent ?? keys.lastSuperKeyEvent;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ToReleaseRawKeys', () {
    setUp(RawKeyboard.instance.clearKeysPressed);

    test('records Super pressed while Ctrl is held and replays both releases',
        () {
      final keys = ToReleaseRawKeys();
      _press(keys, _down(_ctrlL));
      final superDown = _down(_superL, modifiers: _ctrlMask);
      expect(superDown.isControlPressed, isTrue);
      _press(keys, superDown);

      expect(keys.lastLCtrlKeyEvent, isNotNull);
      expect(_superSlot(keys), isNotNull);

      final replayed = <RawKeyEvent>[];
      keys.release((e) {
        replayed.add(e);
        return KeyEventResult.handled;
      });

      expect(replayed, everyElement(isA<RawKeyUpEvent>()));
      final replayedKeys = replayed.map((e) => e.logicalKey).toList();
      expect(replayedKeys, contains(LogicalKeyboardKey.controlLeft));
      expect(
        replayedKeys,
        anyOf(
          contains(LogicalKeyboardKey.metaLeft),
          contains(LogicalKeyboardKey.superKey),
        ),
      );
    });

    test('records every modifier in an Alt, Ctrl, Shift chord', () {
      final keys = ToReleaseRawKeys();
      _press(keys, _down(_altL));
      _press(keys, _down(_ctrlR, modifiers: _altMask));
      _press(keys, _down(_shiftL, modifiers: _altMask | _ctrlMask));

      expect(keys.lastLAltKeyEvent, isNotNull);
      expect(keys.lastRCtrlKeyEvent, isNotNull);
      expect(keys.lastLShiftKeyEvent, isNotNull);
    });

    test('clears Super on release while Ctrl stays held', () {
      final keys = ToReleaseRawKeys();
      _press(keys, _down(_ctrlL));
      _press(keys, _down(_superL, modifiers: _ctrlMask));
      expect(_superSlot(keys), isNotNull);

      _release(keys, _up(_superL, modifiers: _ctrlMask));

      expect(_superSlot(keys), isNull);
      expect(keys.lastLCtrlKeyEvent, isNotNull);
    });

    test('clears Super released after Ctrl was pressed on top of it', () {
      final keys = ToReleaseRawKeys();
      _press(keys, _down(_superL));
      expect(_superSlot(keys), isNotNull);
      _press(keys, _down(_ctrlL));

      _release(keys, _up(_superL, modifiers: _ctrlMask));

      expect(_superSlot(keys), isNull);
      expect(keys.lastLCtrlKeyEvent, isNotNull);
    });

    test('clears Shift on release', () {
      final keys = ToReleaseRawKeys();
      _press(keys, _down(_shiftL));
      expect(keys.lastLShiftKeyEvent, isNotNull);

      _release(keys, _up(_shiftL, modifiers: _shiftMask));

      expect(keys.lastLShiftKeyEvent, isNull);
    });
  });
}
