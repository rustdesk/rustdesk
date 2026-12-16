import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_hbb/common.dart' show SessionID;
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/mobile/utils/mobile_input_session.dart';
import 'package:flutter_hbb/mobile/pages/remote_page.dart'
    show handleMobileCommandKey, submitMobileText;
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/local_flutter_shortcuts.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/shortcut_model.dart';
import 'package:uuid/uuid.dart';

import 'mobile_text_input_test.dart' show InputFixture;

class _Session extends Fake implements FFI {
  @override
  bool closed = false;
  @override
  final String id = 'test-peer';
  @override
  final SessionID sessionId = const Uuid().v4obj();
  @override
  late final FfiModel ffiModel = FfiModel(WeakReference(this));
  @override
  late final shortcutModel = ShortcutModel(WeakReference(this));
  @override
  ConnType get connType => ConnType.defaultConn;
}

class _Binding extends Fake implements RustdeskImpl {
  _Binding(this.action, {this.keyName = 's', this.modifier = 'alt'});
  final String action;
  final String keyName;
  final String modifier;
  final keys = <(String, bool, bool)>[];

  @override
  int versionToNumber({required String v, dynamic hint}) =>
      int.parse(v.replaceAll('.', ''));
  @override
  String mainGetInputSource({dynamic hint}) => 'Input source 2';
  @override
  String mainGetBuildinOption({required String key, dynamic hint}) => '';
  @override
  bool mainCurrentIsWayland({dynamic hint}) => false;
  @override
  bool sessionGetToggleOptionSync(
          {required SessionID sessionId, required String arg, dynamic hint}) =>
      false;
  @override
  String mainGetLocalOption({required String key, dynamic hint}) =>
      '{"enabled":true,"bindings":[{"action":"$action",'
      '"key":"$keyName","mods":["$modifier"]}]}';
  @override
  Future<void> sessionInputKey(
      {required SessionID sessionId,
      required String name,
      required bool down,
      required bool press,
      required bool alt,
      required bool ctrl,
      required bool shift,
      required bool command,
      dynamic hint}) async {
    keys.add((name, down, alt));
  }

  @override
  Future<void> sessionSendMouse(
      {required SessionID sessionId,
      required String msg,
      dynamic hint}) async {}

  @override
  Future<void> sessionHandleFlutterKeyEvent(
      {required SessionID sessionId,
      required String character,
      required int usbHid,
      required int lockModes,
      required bool downOrUp,
      dynamic hint}) async {
    keys.add(('$usbHid', downOrUp, false));
  }
}

// Raw events exercise the Legacy path shared by mobile Android peers.
void _key(InputModel input,
    {required int scan, required int key, bool alt = true}) {
  final event = RawKeyDownEvent(
      data: RawKeyEventDataLinux(
          keyHelper: GtkKeyHelper(),
          scanCode: scan,
          keyCode: key,
          unicodeScalarValues: key < 256 ? key : 0,
          modifiers: alt ? GtkKeyHelper.modifierMod1 : 0,
          isDown: true));
  RawKeyboard.instance.handleRawKeyEvent(event);
  input.handleRawKeyEvent(event);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('only old Wayland needs keys for printable ASCII edits', () async {
    platformFFI.setBindingForTesting(_Binding(''));
    final sent = <String>[];
    final peer = PeerInfo()..platform = kPeerPlatformLinux;
    final input = MobileInputSession(
        canSend: () => true, sendText: (text) async => sent.add('seq:$text'));
    Future<void> submit(String text) => submitMobileText(input, peer, text,
        sendKey: (key) async => sent.add(key));
    peer.version = '1.4.5';
    await submit('x');
    peer.platformAdditions[kPlatformAdditionsIsWayland] = true;
    await submit('a');
    await submit('ow ');
    await expectLater(() => submit('é'), throwsStateError);
    peer.version = '1.4.6';
    await submit('é');
    await submit('b');
    expect(sent, ['seq:x', 'a', 'o', 'w', 'VK_SPACE', 'seq:é', 'seq:b']);
  });
  testWidgets('peer keyboard permission does not disable mobile shortcuts',
      (tester) async {
    final session = _Session();
    final binding = _Binding(kShortcutActionToggleChat);
    platformFFI.setBindingForTesting(binding);
    session.ffiModel.pi.platform = kPeerPlatformLinux;
    final input = InputModel(WeakReference(session));
    addTearDown(() => _disposeInput(session, input));
    input.mobileKeyboardDispatcher =
        (send, {isKeyRelease = false, preserveContext = false}) => send();
    var toggles = 0;
    session.shortcutModel.register(kShortcutActionToggleChat, () => toggles++);
    await tester.pumpWidget(Focus(
      autofocus: true,
      onKeyEvent: (_, event) => input.handleKeyEvent(event),
      child: const SizedBox.shrink(),
    ));
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyA);
    session.ffiModel.setPermissions({'keyboard': false});
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyA);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    await tester.pump();
    expect(toggles, 1);
    final a = '${PhysicalKeyboardKey.keyA.usbHidUsage & 0xFFFF}';
    expect(binding.keys.where((key) => key.$2 || key.$1 == a),
        [(a, true, false), (a, false, false)]);
  });

  testWidgets('physical Shift preserves whole-word candidate correction',
      verifyShiftContext,
      variant:
          TargetPlatformVariant({TargetPlatform.android, TargetPlatform.iOS}));
  for (final (name, key) in [
    ('enter', LogicalKeyboardKey.enter),
    ('backspace', LogicalKeyboardKey.backspace),
  ]) {
    testWidgets('bound Shift+$name reaches the shortcut handler before the IME',
        (tester) async {
      final session = _Session();
      final binding =
          _Binding(kShortcutActionToggleChat, keyName: name, modifier: 'shift');
      platformFFI.setBindingForTesting(binding);
      final input = InputModel(WeakReference(session));
      addTearDown(() => _disposeInput(session, input));
      final editor = InputFixture();
      await editor.mount(tester,
          onRemoteKey: (e) => handleMobileCommandKey(e, inputModel: input));
      await editor.type(tester, 'a', composing: true);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(key);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();
      expect(editor.sent, [('a', false)]);
      expect(editor.backspaces, 0);
      expect(binding.keys.map((key) => key.$2), [true, true, false, false]);
      await tester.pumpWidget(const SizedBox.shrink());
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  }
  for (final scenario in [
    (kPeerPlatformAndroid, false),
    (kPeerPlatformWindows, false),
    (kPeerPlatformAndroid, true),
  ]) {
    test(
        'mobile ${scenario.$1} cleanup follows text, held letter=${scenario.$2}',
        () => verifyShortcutOrder(peer: scenario.$1, holdLetter: scenario.$2));
  }
}

Future<void> verifyShiftContext(WidgetTester tester) async {
  final session = _Session();
  final binding = _Binding(kShortcutActionToggleMute);
  platformFFI.setBindingForTesting(binding);
  session.ffiModel.pi.platform = kPeerPlatformLinux;
  final input = InputModel(WeakReference(session));
  final editor = InputFixture();
  final mobile = MobileInputSession(
      canSend: () => !session.closed, sendText: (_) async {});
  input.mobileKeyboardDispatcher =
      (send, {isKeyRelease = false, preserveContext = false}) {
    if (!isKeyRelease && !preserveContext) editor.controller.resetContext();
    return mobile.dispatch(send, isKeyRelease: isKeyRelease);
  };
  addTearDown(() => _disposeInput(session, input));
  await editor.mount(tester,
      onRemoteKey: (event) => handleMobileCommandKey(event, inputModel: input));
  final composing = defaultTargetPlatform == TargetPlatform.android;
  await editor.type(tester, 'hel', composing: composing);
  await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyEvent(LogicalKeyboardKey.keyL);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  await tester.pump();
  expect(binding.keys.map((key) => key.$2), [true, false]);
  await editor.type(tester, 'helLo', composing: composing);
  for (final shift in ['VK_SHIFT', 'RShift']) {
    input.inputKey(shift, down: true, press: false);
    input.inputKey(shift, down: false, press: false);
  }
  await tester.pump();
  await editor.type(tester, 'hello');
  expect(editor.remoteText, 'hello');
  expect(editor.errors, isEmpty);
  await editor.type(tester, 'hello', composing: composing);
  await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyEvent(LogicalKeyboardKey.tab);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  await tester.pump();
  final tab = '${PhysicalKeyboardKey.tab.usbHidUsage & 0xFFFF}';
  expect(binding.keys,
      containsAllInOrder([(tab, true, false), (tab, false, false)]));
  await tester.pumpWidget(const SizedBox.shrink());
}

Future<void> verifyShortcutOrder(
    {required String peer, required bool holdLetter}) async {
  final session = _Session();
  final action =
      holdLetter ? kShortcutActionToggleViewOnly : kShortcutActionToggleMute;
  final binding = _Binding(action);
  platformFFI.setBindingForTesting(binding);
  session.ffiModel.pi.platform = peer;
  final input = InputModel(WeakReference(session))
    ..keyboardMode = kKeyLegacyMode;
  final accepted = Completer<void>();
  final mobile = MobileInputSession(
      canSend: () => !session.closed, sendText: (_) => accepted.future);
  input.mobileKeyboardDispatcher = (send,
          {isKeyRelease = false, preserveContext = false}) =>
      mobile.dispatch(send, isKeyRelease: isKeyRelease);
  addTearDown(() => _disposeInput(session, input));
  final firedAt = <int>[];
  session.shortcutModel
      .register(action, () => firedAt.add(binding.keys.length));
  final text = mobile.submit('pending text');
  if (holdLetter) _key(input, scan: 38, key: 0x61, alt: false);
  _key(input, scan: 64, key: 0xffe9);
  _key(input, scan: 39, key: 0x73);
  await pumpEventQueue();
  final earlyKeys = List.of(binding.keys);
  final earlyActions = List.of(firedAt);
  accepted.complete();
  await text;
  await pumpEventQueue();
  expect(earlyKeys, isEmpty,
      reason: 'Shortcut cleanup must wait for queued input');
  expect(earlyActions, isEmpty);
  expect(binding.keys, [
    if (holdLetter) ('VK_A', true, false),
    ('VK_MENU', true, true),
    if (peer == kPeerPlatformWindows) ('VK_CONTROL', true, true),
    ('VK_MENU', false, false),
    ('RAlt', false, false),
    if (peer == kPeerPlatformWindows) ('VK_CONTROL', false, false),
    if (holdLetter) ('VK_A', false, false),
  ]);
  expect(firedAt, [binding.keys.length]);
}

void _disposeInput(_Session session, InputModel input) {
  session.closed = true;
  input.mobileKeyboardDispatcher = null;
  input.resetModifiers();
  input.disposeRelativeMouseMode();
  RawKeyboard.instance.clearKeysPressed();
  LocalFlutterShortcutDispatcher.resetFiredKeys();
  session.shortcutModel.clear();
  session.ffiModel.dispose();
}
