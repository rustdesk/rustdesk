import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_hbb/consts.dart' show kPeerPlatformAndroid;
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_test/flutter_test.dart';

import 'mobile_shortcut_dispatch_test.dart' show mobileTestSession;
import 'mobile_text_input_test.dart' show InputFixture;

void main() {
  final platforms =
      TargetPlatformVariant({TargetPlatform.android, TargetPlatform.iOS});
  testWidgets('tap confirmation clears only text sent to the previous field',
      (tester) async {
    final input = InputFixture();
    await input.mount(tester);
    final client = currentClient(tester);
    final android = defaultTargetPlatform == TargetPlatform.android;
    if (!android) await input.type(tester, 'n', composing: true);
    input.controller.resetSentContext();
    await tester.pump();
    // Reattaching here also cancels Gboard Shift and the numeric layout.
    expect(currentClient(tester), client);
    if (!android) expect(tester.testTextInput.editingState?['text'], ' n');

    await input.type(tester, 'g', composing: android);
    input.controller.resetSentContext();
    await input.type(tester, 'hello');
    expect(input.backspaces, 0);
    expect(input.sent, [('g', false), ('hello', false)]);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: platforms);

  for (final (key, composing) in [
    ('VK_LEFT', true),
    ('VK_LEFT', false),
    ('VK_HOME', false),
    ('VK_C', false),
  ]) {
    testWidgets('$key keeps the number layout active, composing=$composing',
        (tester) async {
      final input = InputFixture();
      await input.mount(tester);
      await input.type(tester, '12', composing: composing);
      final client = currentClient(tester);
      input.controller.prepareToolbarKey(key, modified: key == 'VK_C');
      await tester.pump();
      expect(currentClient(tester), client);
      if (composing) {
        expect(tester.testTextInput.editingState?['selectionBase'], 2);
        await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
        expect(tester.testTextInput.editingState?['text'], ' 2');
      } else {
        await input.type(tester, '3');
        expect(input.sent, [('12', false), ('3', false)]);
      }
      expect(input.backspaces, composing ? 1 : 0);
      expect(input.errors, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    },
        variant: composing
            ? TargetPlatformVariant.only(TargetPlatform.android)
            : platforms);
  }

  testWidgets('a suggestion cannot follow a toolbar arrow to a new position',
      (tester) async {
    final input = InputFixture();
    await input.mount(tester);
    await input.type(tester, 'teh', composing: true);
    final client = currentClient(tester);
    input.controller.prepareToolbarKey('VK_LEFT');
    await lateEdit(tester, client,
        insertion: true, replace: 'teh', text: 'the');
    expect(input.remoteText, 'teh');
    expect(input.errors, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('Android Back cannot apply a dialog correction to the old field',
      (tester) async {
    final session = mobileTestSession();
    session.ffiModel.pi
      ..platform = kPeerPlatformAndroid
      ..version = '1.5.5';
    final input = InputModel(WeakReference(session));
    addTearDown(() => session.ffiModel.dispose());
    addTearDown(input.disposeRelativeMouseMode);
    final editor = InputFixture();
    await editor.mount(tester);
    input.onBeforeMobileNavigation = editor.controller.resetSentContext;
    await editor.type(tester, 'teh', composing: true);
    final client = currentClient(tester);
    input.onMobileBack();
    editor.remoteText = 'test';
    await lateEdit(tester, client,
        insertion: true, replace: 'teh', text: 'the');
    expect(editor.remoteText, 'test');
    await editor.type(tester, 'x');
    expect(editor.remoteText, 'testx');
    expect(editor.errors, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets(
      'context reset keeps web input active without reopening native IME',
      (tester) async {
    final input = InputFixture();
    await input.mount(tester);
    tester.testTextInput.log.clear();
    input.controller.resetContext();
    await tester.pump();
    expect(
        tester.testTextInput.log.any((call) => call.method == 'TextInput.show'),
        kIsWeb);
    expect(tester.testTextInput.isVisible, isTrue);
    tester.testTextInput.hide();
    input.controller.resetContext();
    await tester.pump();
    final visible = tester.testTextInput.isVisible;
    await tester.pumpWidget(const SizedBox.shrink());
    expect(visible, kIsWeb);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('Android Return stays a key without clearing the native editor',
      (tester) async {
    final input = InputFixture();
    await input.mount(tester);
    expect(tester.testTextInput.setClientArgs?['inputAction'],
        TextInputAction.done.toString());
    tester.testTextInput.log.clear();
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(tester.testTextInput.log.map((call) => call.method),
        isNot(contains('TextInput.clearClient')));
    await input.type(tester, 'he', composing: true);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(input.sent, [('', true), ('he', false), ('', true)]);
    expect(input.errors, isEmpty);
    expect(tester.testTextInput.hasAnyClients, isTrue);
    await input.type(tester, 'x');
    expect(input.sent.last, ('x', false));
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('iOS native Return stays distinct from composition and paste',
      (tester) async {
    final input = InputFixture();
    await input.mount(tester);
    expect(tester.testTextInput.setClientArgs?['inputAction'],
        TextInputAction.newline.toString());
    for (final composing in [false, true]) {
      await input.type(tester, 'he', composing: composing);
      final client = currentClient(tester);
      await tester.testTextInput.receiveAction(TextInputAction.newline);
      await lateEdit(tester, client, insertion: true, text: '\n');
      expect(input.sent, [('he', false), if (!composing) ('', true)]);
      await input.type(tester, '\nfirst\r\nsecond');
      expect(input.sent.last, ('\nfirst\r\nsecond', false));
      expect(input.errors, isEmpty);
      input.controller.resetContext();
      input.sent.clear();
    }
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('Return retires callbacks from the preceding native editor',
      (tester) async {
    final input = InputFixture();
    await input.mount(tester);
    await input.type(tester, 'he', composing: true);
    final client = currentClient(tester);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    await lateEdit(tester, client, insertion: false);
    final afterFirstReturn = [
      ('he', false),
      if (defaultTargetPlatform == TargetPlatform.android) ('', true),
    ];
    expect(input.sent, afterFirstReturn);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(input.sent, [...afterFirstReturn, ('', true)]);
    expect(input.errors, isEmpty);
    await input.type(tester, 'x');
    expect(input.sent.last, ('x', false));
    expect(tester.testTextInput.hasAnyClients, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: platforms);

  for (final sendReturn in [false, true]) {
    testWidgets(
        'old send failure preserves new composition, Return=$sendReturn',
        (tester) async {
      final input = InputFixture();
      final oldSend = Completer<void>();
      await input.mount(tester, submit: (text, enter) {
        if (text == 'old' || enter) return oldSend.future;
        return Future.value();
      });
      if (sendReturn) {
        await tester.testTextInput.receiveAction(TextInputAction.done);
      } else {
        await input.type(tester, 'old');
        input.controller.resetContext();
      }
      await input.type(tester, 'ni', composing: true);
      expect(tester.testTextInput.editingState?['text'], ' ni');
      oldSend.completeError(StateError('Previous submission failed'));
      await tester.pump();
      expect(input.errors, hasLength(1));
      final textAfterFailure = tester.testTextInput.editingState?['text'];
      await tester.pumpWidget(const SizedBox.shrink());
      expect(textAfterFailure, ' ni',
          reason: 'The new composition belongs to a different input context');
    }, variant: platforms);
  }

  for (final nativeClose in [false, true]) {
    testWidgets('resume restores input unless dismissed, native=$nativeClose',
        (tester) async {
      final input = InputFixture();
      await input.mount(tester);
      await input.type(tester, 'he', composing: true);
      final client = currentClient(tester);
      final sent = [
        if (defaultTargetPlatform == TargetPlatform.android) ('he', false)
      ];
      addTearDown(() => tester.binding
          .handleAppLifecycleStateChanged(AppLifecycleState.resumed));
      if (nativeClose) {
        tester.testTextInput.closeConnection();
        await tester.pump();
      }
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      if (!nativeClose) expect(tester.testTextInput.hasAnyClients, isFalse);
      await lateEdit(tester, client, insertion: false);
      expect(input.sent, sent);
      expect(input.errors, isEmpty);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(input.focus.hasFocus, !nativeClose);
      if (nativeClose) input.focus.requestFocus();
      await input.type(tester, '你好');
      expect(input.sent, [...sent, ('你好', false)]);
      await tester.pumpWidget(const SizedBox.shrink());
    },
        variant: nativeClose
            ? platforms
            : TargetPlatformVariant.only(TargetPlatform.iOS));
  }

  testWidgets('navigation retires text queued by the preceding native editor',
      (tester) async {
    final input = InputFixture();
    await input.mount(tester);
    await input.type(tester, 'he');
    final client = currentClient(tester);
    input.controller.resetContext();
    await tester.pump();
    await lateEdit(tester, client, insertion: true);
    expect(input.errors, isEmpty);
    expect(input.sent, [('he', false)]);
    await input.type(tester, 'x');
    expect(input.sent, [('he', false), ('x', false)]);
    expect(input.backspaces, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: platforms);
}

int currentClient(WidgetTester tester) => tester.testTextInput.log
    .lastWhere((call) => call.method == 'TextInput.setClient')
    .arguments[0] as int;

Future<void> lateEdit(WidgetTester tester, int client,
    {required bool insertion, String text = 'y', String? replace}) async {
  final oldText = ' ${replace ?? 'he'}';
  final start = replace == null ? oldText.length : 1;
  final caret = insertion ? start + text.length : oldText.length;
  final delta = {
    'oldText': oldText,
    'deltaStart': insertion ? start : -1,
    'deltaEnd': insertion ? oldText.length : -1,
    'deltaText': insertion ? text : '',
    'selectionBase': caret,
    'selectionExtent': caret,
    'composingBase': -1,
    'composingExtent': -1,
  };
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    SystemChannels.textInput.name,
    SystemChannels.textInput.codec.encodeMethodCall(MethodCall(
      'TextInputClient.updateEditingStateWithDeltas',
      [
        client,
        {
          'deltas': [delta, if (!insertion) delta]
        }
      ],
    )),
    (_) {},
  );
  await tester.pump();
}
