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
const int _superR = 0xffec;

// X11 hardware keycodes (evdev + 8).
const Map<int, int> _scanCodes = {
  _ctrlL: 37,
  _ctrlR: 105,
  _shiftL: 50,
  _altL: 64,
  _superL: 133,
  _superR: 134,
};

// GDK modifier masks.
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

// Super_L may decode to metaLeft or superKey.
bool _isSuper(LogicalKeyboardKey k) =>
    k == LogicalKeyboardKey.metaLeft || k == LogicalKeyboardKey.superKey;

// The key-ups release() sends to the peer.
List<LogicalKeyboardKey> _replayed(ToReleaseRawKeys keys) {
  final replayed = <LogicalKeyboardKey>[];
  keys.release((e) {
    expect(e, isA<RawKeyUpEvent>());
    replayed.add(e.logicalKey);
    return KeyEventResult.handled;
  });
  return replayed;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ToReleaseRawKeys.release', () {
    setUp(RawKeyboard.instance.clearKeysPressed);

    test('releases Super pressed while Ctrl is held', () {
      final keys = ToReleaseRawKeys();
      _press(keys, _down(_ctrlL));
      _press(keys, _down(_superL, modifiers: _ctrlMask));

      final replayed = _replayed(keys);
      expect(replayed, hasLength(2));
      expect(replayed, contains(LogicalKeyboardKey.controlLeft));
      expect(replayed.where(_isSuper), hasLength(1));
    });

    test('releases every key of an Alt, Ctrl, Shift chord', () {
      final keys = ToReleaseRawKeys();
      _press(keys, _down(_altL));
      _press(keys, _down(_ctrlR, modifiers: _altMask));
      _press(keys, _down(_shiftL, modifiers: _altMask | _ctrlMask));

      expect(
        _replayed(keys),
        unorderedEquals([
          LogicalKeyboardKey.altLeft,
          LogicalKeyboardKey.controlRight,
          LogicalKeyboardKey.shiftLeft,
        ]),
      );
    });

    test('does not release modifiers that were already released', () {
      final plain = ToReleaseRawKeys();
      _press(plain, _down(_superL));
      _release(plain, _up(_superL));
      expect(_replayed(plain), isEmpty);

      final keys = ToReleaseRawKeys();
      _press(keys, _down(_superL));
      _press(keys, _down(_ctrlL));
      _release(keys, _up(_superL, modifiers: _ctrlMask));
      expect(_replayed(keys), [LogicalKeyboardKey.controlLeft]);
    });

    test('releases both Win keys held together', () {
      List<PhysicalKeyboardKey> replayed(ToReleaseRawKeys keys) {
        final sent = <PhysicalKeyboardKey>[];
        keys.release((e) {
          sent.add(e.physicalKey);
          return KeyEventResult.handled;
        });
        return sent;
      }

      final both = ToReleaseRawKeys();
      _press(both, _down(_superR));
      _press(both, _down(_superL));
      expect(
        replayed(both),
        unorderedEquals(
            [PhysicalKeyboardKey.metaLeft, PhysicalKeyboardKey.metaRight]),
      );

      final one = ToReleaseRawKeys();
      _press(one, _down(_superL));
      _press(one, _down(_superR));
      _release(one, _up(_superR));
      expect(replayed(one), [PhysicalKeyboardKey.metaLeft]);
    });
  });
}
