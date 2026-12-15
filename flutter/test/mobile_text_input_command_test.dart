import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_hbb/mobile/pages/remote_page.dart'
    show handleMobileCommandKey, hasMobileTouchCommandModifier;
import 'package:flutter_hbb/mobile/widgets/mobile_text_input.dart';
import 'package:flutter_hbb/models/input_model.dart';

import 'mobile_text_input_test.dart' show InputFixture;

class _CommandInput extends Fake implements InputModel {
  final events = <(LogicalKeyboardKey, Type)>[];
  @override
  bool alt = false;
  @override
  bool get ctrl => false;
  @override
  bool get command => false;

  @override
  KeyEventResult handleKeyEvent(KeyEvent event) {
    events.add((event.logicalKey, event.runtimeType));
    return KeyEventResult.handled;
  }
}

void main() {
  testWidgets('physical AltGr does not turn IME text into a touch shortcut',
      (tester) async {
    final input = _CommandInput()..alt = true;
    expect(hasMobileTouchCommandModifier(input), isTrue);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.altRight);
    expect(hasMobileTouchCommandModifier(input), isFalse);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.altRight);
    input.alt = false;
    expect(hasMobileTouchCommandModifier(input), isFalse);
  });
  testWidgets('touch shortcuts leave composition and restore normal input',
      verifyCommandMode,
      variant:
          TargetPlatformVariant({TargetPlatform.android, TargetPlatform.iOS}));
  testWidgets('View Mode shortcut remains usable after disabling mobile input',
      verifyViewModeShortcut,
      variant:
          TargetPlatformVariant({TargetPlatform.android, TargetPlatform.iOS}));
  testWidgets('physical right Alt combinations remain remote with input open',
      verifyAltGr,
      variant:
          TargetPlatformVariant({TargetPlatform.android, TargetPlatform.iOS}));
  testWidgets('Android forwards editing keys while predicting a word',
      (tester) async {
    final input = InputFixture();
    final commands = _CommandInput();
    await input.mount(tester,
        onRemoteKey: (event) =>
            handleMobileCommandKey(event, inputModel: commands));
    await input.type(tester, 'hello', composing: true);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    await tester.sendKeyEvent(LogicalKeyboardKey.f3);
    expect(commands.events, [
      (LogicalKeyboardKey.delete, KeyDownEvent),
      (LogicalKeyboardKey.delete, KeyUpEvent),
      (LogicalKeyboardKey.f3, KeyDownEvent),
      (LogicalKeyboardKey.f3, KeyUpEvent),
    ]);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  testWidgets('Android forwards Menu and honors Num Lock for keypad navigation',
      (tester) async {
    final input = InputFixture();
    final commands = _CommandInput();
    await input.mount(tester,
        onRemoteKey: (event) =>
            handleMobileCommandKey(event, inputModel: commands));
    await tester.sendKeyEvent(LogicalKeyboardKey.contextMenu);
    await tester.sendKeyEvent(LogicalKeyboardKey.numpad4);
    await tester.sendKeyEvent(LogicalKeyboardKey.numpad7);
    await input.type(tester, 'hello', composing: true);
    await tester.sendKeyEvent(LogicalKeyboardKey.numpadDecimal);
    expect(commands.events, [
      (LogicalKeyboardKey.contextMenu, KeyDownEvent),
      (LogicalKeyboardKey.contextMenu, KeyUpEvent),
      (LogicalKeyboardKey.numpad4, KeyDownEvent),
      (LogicalKeyboardKey.numpad4, KeyUpEvent),
      (LogicalKeyboardKey.numpad7, KeyDownEvent),
      (LogicalKeyboardKey.numpad7, KeyUpEvent),
      (LogicalKeyboardKey.numpadDecimal, KeyDownEvent),
      (LogicalKeyboardKey.numpadDecimal, KeyUpEvent),
    ]);
    commands.events.clear();
    // Num Lock was already on when Android launched the app.
    await tester.sendKeyEvent(LogicalKeyboardKey.numpad7, character: '7');
    await tester.sendKeyEvent(LogicalKeyboardKey.numpadDecimal, character: '.');
    await input.type(tester, 'hello7.');
    await tester.sendKeyEvent(LogicalKeyboardKey.numpad2, character: '2');
    expect(commands.events, isEmpty);
    await tester.sendKeyEvent(LogicalKeyboardKey.numLock);
    await tester.sendKeyEvent(LogicalKeyboardKey.numpadDecimal, character: '.');
    await input.type(tester, 'hello7.2.');
    await tester.sendKeyEvent(LogicalKeyboardKey.numpad7, character: '7');
    await tester.sendKeyEvent(LogicalKeyboardKey.numpad4, character: '4');
    await tester.sendKeyEvent(LogicalKeyboardKey.numLock);
    expect(commands.events, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  testWidgets('physical shortcuts work during Android predictive composition',
      (tester) async {
    final input = InputFixture();
    final events = <(LogicalKeyboardKey, Type)>[];
    await input.mount(tester, onRemoteKey: (event) {
      events.add((event.logicalKey, event.runtimeType));
      return KeyEventResult.handled;
    });
    await input.type(tester, 'hello', composing: true);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    final shiftDown =
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    expect(await tester.sendKeyDownEvent(LogicalKeyboardKey.altRight), isTrue);
    expect(await tester.sendKeyEvent(LogicalKeyboardKey.digit1), isTrue);
    expect(await tester.sendKeyUpEvent(LogicalKeyboardKey.altRight), isTrue);
    final shiftUp = await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    expect(shiftDown, isTrue);
    expect(shiftUp, isTrue);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    expect(events, [
      (LogicalKeyboardKey.shiftLeft, KeyDownEvent),
      (LogicalKeyboardKey.altRight, KeyDownEvent),
      (LogicalKeyboardKey.digit1, KeyDownEvent),
      (LogicalKeyboardKey.digit1, KeyUpEvent),
      (LogicalKeyboardKey.altRight, KeyUpEvent),
      (LogicalKeyboardKey.shiftLeft, KeyUpEvent),
      (LogicalKeyboardKey.altLeft, KeyDownEvent),
      (LogicalKeyboardKey.keyF, KeyDownEvent),
      (LogicalKeyboardKey.keyF, KeyUpEvent),
      (LogicalKeyboardKey.altLeft, KeyUpEvent),
      (LogicalKeyboardKey.controlLeft, KeyDownEvent),
      (LogicalKeyboardKey.keyA, KeyDownEvent),
      (LogicalKeyboardKey.keyA, KeyUpEvent),
      (LogicalKeyboardKey.controlLeft, KeyUpEvent),
    ]);
    await input.type(tester, 'hello!');
    expect(input.remoteText, 'hello!');
    expect(input.errors, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}

Future<void> verifyAltGr(WidgetTester tester) async {
  final input = InputFixture();
  final commands = _CommandInput();
  await input.mount(tester,
      onRemoteKey: (event) =>
          handleMobileCommandKey(event, inputModel: commands));
  final android = defaultTargetPlatform == TargetPlatform.android;
  final letter = android ? LogicalKeyboardKey.digit1 : LogicalKeyboardKey.keyL;
  final handled = await tester.sendKeyDownEvent(LogicalKeyboardKey.altRight);
  final letterDown = await tester.sendKeyDownEvent(letter);
  final letterUp = await tester.sendKeyUpEvent(letter);
  final released = await tester.sendKeyUpEvent(LogicalKeyboardKey.altRight);
  expect(handled, isTrue);
  expect(letterDown, isTrue);
  expect(letterUp, isTrue);
  expect(released, isTrue);
  expect(commands.events, [
    (LogicalKeyboardKey.altRight, KeyDownEvent),
    (letter, KeyDownEvent),
    (letter, KeyUpEvent),
    (LogicalKeyboardKey.altRight, KeyUpEvent),
  ]);
  expect(input.sent, isEmpty);
  await input.type(tester, 'a');
  expect(input.remoteText, 'a');
  expect(input.errors, isEmpty);
  await tester.pumpWidget(const SizedBox.shrink());
}

Future<void> verifyViewModeShortcut(WidgetTester tester) async {
  final input = InputFixture();
  final canvasFocus = FocusNode();
  final enabled = ValueNotifier(true);
  var closed = false;
  for (final state in [input.controller, input.focus, canvasFocus, enabled]) {
    addTearDown(state.dispose);
  }
  KeyEventResult handleKey(KeyEvent event) => toggleViewMode(enabled, event);

  await tester.pumpWidget(MaterialApp(
    home: ValueListenableBuilder<bool>(
      valueListenable: enabled,
      builder: (_, active, __) => Stack(children: [
        FocusScope(
          autofocus: true,
          child: Focus(
            autofocus: true,
            focusNode: canvasFocus,
            onKeyEvent: (_, event) => handleKey(event),
            child: Text(active ? 'Control mode' : 'View mode'),
          ),
        ),
        MobileTextInput(
          controller: input.controller,
          focusNode: input.focus,
          enabled: active,
          onSubmit: (text, enter) async => input.sent.add((text, enter)),
          onRemoteBackspace: () async {},
          onRemoteKey: handleKey,
          onClose: () {
            closed = true;
            canvasFocus.requestFocus();
          },
          onError: (error, _) => input.errors.add(error),
        ),
      ]),
    ),
  ));
  await tester.pump();
  input.focus.requestFocus();
  await tester.pump();
  input.focus.unfocus();
  await tester.pump();
  input.focus.requestFocus();
  await tester.pump();
  for (final mode in ['View mode', 'Control mode']) {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    await tester.pump();
    expect(find.text(mode), findsOneWidget);
    expect(closed, isTrue);
    expect(tester.testTextInput.hasAnyClients, isFalse);
  }
  expect(input.errors, isEmpty);
  await tester.pumpWidget(const SizedBox.shrink());
}

KeyEventResult toggleViewMode(ValueNotifier<bool> enabled, KeyEvent event) {
  if (event is KeyDownEvent &&
      event.logicalKey == LogicalKeyboardKey.keyS &&
      HardwareKeyboard.instance.isAltPressed) {
    enabled.value = !enabled.value;
  }
  return KeyEventResult.handled;
}

Future<void> verifyCommandMode(WidgetTester tester) async {
  final input = InputFixture();
  final commandMode = ValueNotifier(false);
  addTearDown(input.controller.dispose);
  addTearDown(input.focus.dispose);
  addTearDown(commandMode.dispose);
  await tester.pumpWidget(MaterialApp(
    home: ValueListenableBuilder<bool>(
      valueListenable: commandMode,
      builder: (_, active, __) => MobileTextInput(
        controller: input.controller,
        focusNode: input.focus,
        commandMode: active,
        onSubmit: (text, enter) async => input.sent.add((text, enter)),
        onRemoteBackspace: () async {},
        onError: (error, _) => input.errors.add(error),
      ),
    ),
  ));
  input.focus.requestFocus();
  await tester.pump();
  await input.type(tester, 'ni', composing: true);
  input.sent.clear();
  commandMode.value = true;
  await tester.pump();
  expect(tester.testTextInput.setClientArgs?['inputType']['name'],
      TextInputType.visiblePassword.toJson()['name']);
  expect(tester.testTextInput.setClientArgs?['enableSuggestions'], isFalse);
  expect(tester.testTextInput.editingState?['text'], ' ');
  await input.type(tester, 'a');
  expect(input.sent, [('a', false)]);
  input.controller.resetContext();
  await tester.pump();
  expect(tester.testTextInput.setClientArgs?['inputType']['name'],
      TextInputType.visiblePassword.toJson()['name']);
  commandMode.value = false;
  await tester.pump();
  expect(tester.testTextInput.setClientArgs?['inputType']['name'],
      TextInputType.text.toJson()['name']);
  expect(tester.testTextInput.setClientArgs?['enableSuggestions'], isTrue);
  await input.type(tester, 'ni', composing: true);
  if (defaultTargetPlatform == TargetPlatform.iOS) {
    expect(input.sent, [('a', false)]);
  }
  await input.type(tester, '你好');
  expect(input.sent.last, ('你好', false));
  expect(input.errors, isEmpty);
  await tester.pumpWidget(const SizedBox.shrink());
}
