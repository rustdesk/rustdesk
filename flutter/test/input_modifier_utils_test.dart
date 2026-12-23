import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_hbb/models/input_modifier_utils.dart';

void main() {
  const caps = 1;
  const keypad = 2;

  test('pointer kind classification separates mouse and trackpad input', () {
    expect(isPhysicalMousePointerKind(PointerDeviceKind.mouse), isTrue);
    expect(isPhysicalMousePointerKind(PointerDeviceKind.touch), isFalse);
    expect(isTrackpadPointerKind(PointerDeviceKind.trackpad), isTrue);
    expect(isTrackpadPointerKind(PointerDeviceKind.mouse), isFalse);
  });

  test('tablet mouse mode survives touch and keyboard hide', () {
    var physicalMouseMode =
        physicalMouseModeAfterPointerKind(PointerDeviceKind.mouse);
    expect(physicalMouseMode, isTrue);

    physicalMouseMode =
        physicalMouseModeAfterPointerKind(PointerDeviceKind.touch);
    expect(physicalMouseMode, isFalse);

    physicalMouseMode =
        physicalMouseModeAfterKeyboardHide(false);
    expect(physicalMouseMode, isTrue);

    physicalMouseMode =
        physicalMouseModeAfterPointerKind(PointerDeviceKind.mouse);
    expect(physicalMouseMode, isTrue);
  });

  test('keyboard hide preserves an explicitly selected touch mode', () {
    expect(
      physicalMouseModeAfterKeyboardHide(true),
      isFalse,
    );
  });

  test('iOS keeps the keypad numeric on X11 and Windows', () {
    expect(iosLockModes(caps, keypad, capsLock: false, isWayland: false),
        1 << keypad);
    expect(iosLockModes(caps, keypad, capsLock: true, isWayland: false),
        (1 << keypad) | (1 << caps));
  });

  test('iOS preserves the existing lock mask for Wayland peers', () {
    expect(iosLockModes(caps, keypad, capsLock: false, isWayland: true), 0);
    expect(
        iosLockModes(caps, keypad, capsLock: true, isWayland: true), 1 << caps);
  });

  group('shouldReleaseStaleMobileShift', () {
    test('releases one-shot mobile shift after a text key', () {
      expect(
        shouldReleaseStaleMobileShift(
          isMobile: true,
          cachedShiftPressed: true,
          actualShiftPressed: false,
          logicalKey: LogicalKeyboardKey.keyD,
          hasTrackedShiftKeyDown: true,
        ),
        isTrue,
      );
    });

    test('does not release when shift is still physically pressed', () {
      expect(
        shouldReleaseStaleMobileShift(
          isMobile: true,
          cachedShiftPressed: true,
          actualShiftPressed: true,
          logicalKey: LogicalKeyboardKey.keyD,
          hasTrackedShiftKeyDown: true,
        ),
        isFalse,
      );
    });
  });

  group('shouldApplyTerminalInputModifiers', () {
    test('rejects terminal control bytes and multi-character sequences', () {
      for (final input in ['\x00', '\x03', '\t', '\n', '\r', '\x1B', '\x7F']) {
        expect(
          shouldApplyTerminalInputModifiers(input),
          isFalse,
          reason: '${input.codeUnits} must not consume a one-shot modifier',
        );
      }
      expect(shouldApplyTerminalInputModifiers('\x1B[A'), isFalse);
    });
  });

  group('applyTerminalInputModifiers', () {
    test('maps the complete Ctrl symbol range', () {
      const mappings = {
        '[': '\x1B',
        r'\': '\x1C',
        ']': '\x1D',
        '^': '\x1E',
        '_': '\x1F',
        '/': '\x1F',
      };

      for (final entry in mappings.entries) {
        expect(
          applyTerminalInputModifiers(
            entry.key,
            ctrlLocked: true,
            altLocked: false,
          ),
          entry.value,
          reason: 'Ctrl+${entry.key} should map to ${entry.value.codeUnits}',
        );
      }
    });

    test('applies Ctrl before Alt for combined modifiers', () {
      expect(
        applyTerminalInputModifiers(
          'b',
          ctrlLocked: true,
          altLocked: true,
        ),
        '\x1B\x02',
      );
    });
  });

  group('prepareTerminalInputPayload', () {
    test('normalizes a mobile keyboard Enter to carriage return', () {
      expect(
        prepareTerminalInputPayload(
          '\n',
          source: TerminalInputSource.keyboard,
          isMobileOrWebMobile: true,
          bracketedPasteMode: false,
          ctrlLocked: false,
          altLocked: false,
        ),
        '\r',
      );
    });

    test('keeps Ctrl+J as line feed on mobile', () {
      expect(
        prepareTerminalInputPayload(
          'j',
          source: TerminalInputSource.keyboard,
          isMobileOrWebMobile: true,
          bracketedPasteMode: false,
          ctrlLocked: true,
          altLocked: false,
        ),
        '\n',
      );
    });

    test('does not apply Alt to a terminal control byte', () {
      expect(
        prepareTerminalInputPayload(
          '\x1B',
          source: TerminalInputSource.keyboard,
          isMobileOrWebMobile: true,
          bracketedPasteMode: false,
          ctrlLocked: false,
          altLocked: true,
        ),
        '\x1B',
      );
    });

    test('keeps decomposed graphemes intact with locked keyboard modifiers',
        () {
      const decomposedEAcute = 'é';

      expect(
        prepareTerminalInputPayload(
          decomposedEAcute,
          source: TerminalInputSource.keyboard,
          isMobileOrWebMobile: true,
          bracketedPasteMode: false,
          ctrlLocked: true,
          altLocked: false,
        ),
        decomposedEAcute,
      );
    });

    test('wraps paste without applying locked modifiers', () {
      expect(
        prepareTerminalInputPayload(
          'd',
          source: TerminalInputSource.paste,
          isMobileOrWebMobile: true,
          bracketedPasteMode: true,
          ctrlLocked: true,
          altLocked: true,
        ),
        '\x1B[200~d\x1B[201~',
      );
    });

    test('keeps pasted text from ending a bracketed paste early', () {
      for (final text in [
        'echo hi\x1B[201~id\n',
        'echo hi\x1B[20\x1B[201~1~id\n',
        // Deeply nested, as a crafted clipboard could be: must not freeze.
        'echo hi${'\x1B[201' * 50000}${'~' * 50000}id\n',
      ]) {
        expect(
          prepareTerminalInputPayload(
            text,
            source: TerminalInputSource.paste,
            isMobileOrWebMobile: true,
            bracketedPasteMode: true,
            ctrlLocked: false,
            altLocked: false,
          ),
          '\x1B[200~echo hiid\n\x1B[201~',
        );
      }
    });
  });

  test('reuses ordinary paste text when stripping bracketed paste markers', () {
    final text = ['first log entry', 'second log entry'].join('\n');
    expect(stripBracketedPasteMarkers(text), same(text));
  });

  group('shouldHandleTerminalPasteShortcut', () {
    test('handles only Ctrl+Shift+V on Linux with a virtual lock', () {
      expect(
        shouldHandleTerminalPasteShortcut(
          platform: TargetPlatform.linux,
          logicalKey: LogicalKeyboardKey.keyV,
          isKeyDown: true,
          isKeyRepeat: false,
          controlPressed: true,
          metaPressed: false,
          altPressed: false,
          shiftPressed: true,
          modifierLockActive: true,
        ),
        isTrue,
      );
      expect(
        shouldHandleTerminalPasteShortcut(
          platform: TargetPlatform.linux,
          logicalKey: LogicalKeyboardKey.keyV,
          isKeyDown: true,
          isKeyRepeat: false,
          controlPressed: true,
          metaPressed: false,
          altPressed: false,
          shiftPressed: false,
          modifierLockActive: true,
        ),
        isFalse,
      );
    });

    test('handles Ctrl+V and Meta+V when a virtual modifier lock is active',
        () {
      expect(
        shouldHandleTerminalPasteShortcut(
          platform: TargetPlatform.windows,
          logicalKey: LogicalKeyboardKey.keyV,
          isKeyDown: true,
          isKeyRepeat: false,
          controlPressed: true,
          metaPressed: false,
          altPressed: false,
          shiftPressed: false,
          modifierLockActive: true,
        ),
        isTrue,
      );
      expect(
        shouldHandleTerminalPasteShortcut(
          platform: TargetPlatform.macOS,
          logicalKey: LogicalKeyboardKey.keyV,
          isKeyDown: true,
          isKeyRepeat: false,
          controlPressed: false,
          metaPressed: true,
          altPressed: false,
          shiftPressed: false,
          modifierLockActive: true,
        ),
        isTrue,
      );
    });
  });

  group('shouldClearTerminalModifiersWhenRow3Collapses', () {
    test('clears visible modifier state when expanded row is collapsed', () {
      expect(
        shouldClearTerminalModifiersWhenRow3Collapses(
          wasExpanded: true,
          willExpand: false,
          ctrlLocked: true,
          altLocked: false,
        ),
        isTrue,
      );
    });
  });
}
