import 'dart:async';
import 'dart:convert';

import 'package:dash_chat_2/dash_chat_2.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_hbb/common.dart' show SessionID;
import 'package:flutter_hbb/common/widgets/keyboard_shortcuts/shortcut_constants.dart';
import 'package:flutter_hbb/common/widgets/toolbar.dart';
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/chat_model.dart';
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/local_flutter_shortcuts.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/shortcut_model.dart';
import 'package:uuid/uuid.dart';

class _ChatBinding extends Fake implements RustdeskImpl {
  final sent = <(SessionID, String)>[];
  final cmSent = <(int, String)>[];

  @override
  String translate(
          {required String name, required String locale, dynamic hint}) =>
      name;

  @override
  Future<void> sessionSendChat(
      {required SessionID sessionId,
      required String text,
      dynamic hint}) async {
    sent.add((sessionId, text));
  }

  @override
  Future<void> cmSendChat(
      {required int connId, required String msg, dynamic hint}) async {
    cmSent.add((connId, msg));
  }
}

class _ToolbarBinding extends _ChatBinding {
  String option = '';
  int voiceCallRequests = 0;
  @override
  Future<void> sessionRequestVoiceCall(
      {required SessionID sessionId, dynamic hint}) async {
    voiceCallRequests++;
  }

  @override
  String mainGetBuildinOption({required String key, dynamic hint}) =>
      key == option ? 'Y' : '';
  @override
  bool isDisableAccount({dynamic hint}) => false;
  @override
  int versionToNumber({required String v, dynamic hint}) => 1;
  @override
  int peerGetSessionsCount(
          {required String id, required int connType, dynamic hint}) =>
      1;
  @override
  String? sessionGetCommonSync(
          {required SessionID sessionId,
          required String key,
          required String param,
          dynamic hint}) =>
      key == 'is_screenshot_supported' ? 'true' : null;
}

class _Chat extends ChatModel {
  _Chat(FFI session) : super(WeakReference(session));

  final opened = <MessageKey>[];

  @override
  void toggleChatOverlay(
      {Offset? chatInitPos, bool requestSoftKeyboard = true}) {
    opened.add(currentKey);
  }
}

class _LegacyBinding extends _ChatBinding {
  @override
  String mainGetBuildinOption({required String key, dynamic hint}) => '';

  final keys = <(String, bool, bool)>[];

  @override
  bool sessionGetToggleOptionSync(
          {required SessionID sessionId, required String arg, dynamic hint}) =>
      false;

  @override
  String mainGetInputSource({dynamic hint}) => 'Input source 2';
  @override
  bool mainCurrentIsWayland({dynamic hint}) => false;
  @override
  String mainGetLocalOption({required String key, dynamic hint}) =>
      '{"enabled":true,"bindings":[{"action":"toggle_mute",'
      '"key":"s","mods":["alt"]}]}';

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
    expect([press, ctrl, shift, command], [false, false, false, false]);
    keys.add((name, down, alt));
  }

  @override
  Future<void> sessionSendMouse(
      {required SessionID sessionId, required String msg, dynamic hint}) async {
    expect(jsonDecode(msg)['relative_mouse_mode'], '0');
  }
}

class _SuperBinding extends _LegacyBinding {
  final keyLog = <String>[];

  @override
  Future<void> sessionHandleFlutterRawKeyEvent(
      {required SessionID sessionId,
      required String name,
      required int platformCode,
      required int positionCode,
      required int lockModes,
      required bool downOrUp,
      dynamic hint}) async {
    keyLog.add('$positionCode ${downOrUp ? 'down' : 'up'}');
  }

  @override
  Future<void> sessionHandleFlutterKeyEvent(
      {required SessionID sessionId,
      required String character,
      required int usbHid,
      required int lockModes,
      required bool downOrUp,
      dynamic hint}) async {
    keyLog.add('hid $usbHid ${downOrUp ? 'down' : 'up'}');
  }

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
    // Meta keeps the peer from releasing Win before Ctrl.
    if (press) expect(command, isTrue);
    keyLog.add('$name ${press ? 'tap' : (down ? 'down' : 'up')}');
  }
}

class _AltBinding extends _SuperBinding {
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
    // Alt keeps the peer from releasing Alt before Ctrl.
    if (press) expect([alt, command], [true, false]);
    keyLog.add('$name ${press ? 'tap' : (down ? 'down' : 'up')}');
  }
}

Future<void> _rawKey(InputModel input,
    {required int scan,
    required int key,
    bool down = true,
    bool alt = true}) async {
  final data = RawKeyEventDataLinux(
      keyHelper: GtkKeyHelper(),
      scanCode: scan,
      keyCode: key,
      unicodeScalarValues: key < 256 ? key : 0,
      modifiers: alt ? GtkKeyHelper.modifierMod1 : 0,
      isDown: down);
  final event = down ? RawKeyDownEvent(data: data) : RawKeyUpEvent(data: data);
  RawKeyboard.instance.handleRawKeyEvent(event);
  input.handleRawKeyEvent(event);
}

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
  late final _Chat chatModel = _Chat(this);
  @override
  late final ElevationModel elevationModel = ElevationModel(WeakReference(this));
  @override
  late ShortcutModel shortcutModel;
  @override
  ConnType connType = ConnType.defaultConn;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Session session;
  late ShortcutModel model;

  setUp(() {
    session = _Session();
    model = ShortcutModel(WeakReference(session));
    session.shortcutModel = model;
  });

  tearDown(() => model.clear());

  test('View Only hides virtual display controls until it is turned off', () {
    platformFFI.setBindingForTesting(_ToolbarBinding());
    final ffiModel = session.ffiModel;
    ffiModel.pi
      ..platform = kPeerPlatformWindows
      ..version = '1.3.0';
    ffiModel.pi.platformAdditions.addAll({
      kPlatformAdditionsIsInstalled: true,
      kPlatformAdditionsIddImpl: 'rustdesk_idd',
    });
    expect(showVirtualDisplayMenu(session), isTrue);
    ffiModel.setViewOnly(session.id, true);
    expect(showVirtualDisplayMenu(session), isFalse);
    ffiModel.setViewOnly(session.id, false);
    expect(showVirtualDisplayMenu(session), isTrue);
  });

  for (final peer in [
    kPeerPlatformWindows,
    kPeerPlatformLinux,
    kPeerPlatformMacOS
  ]) {
    for (final alt in [(64, 0xffe9, 'VK_MENU'), (108, 0xffea, 'RAlt')]) {
      test('Legacy $peer ${alt.$3} shortcut releases modifiers before dispatch',
          () async {
        final binding = _LegacyBinding();
        platformFFI.setBindingForTesting(binding);
        session.ffiModel.pi.platform = peer;
        final input = InputModel(WeakReference(session))
          ..keyboardMode = kKeyLegacyMode;
        addTearDown(() {
          session.closed = true;
          input.resetModifiers();
          input.disposeRelativeMouseMode();
          RawKeyboard.instance.clearKeysPressed();
          LocalFlutterShortcutDispatcher.resetFiredKeys();
          session.ffiModel.dispose();
        });
        final firedAt = <int>[];
        model.register(
            kShortcutActionToggleMute, () => firedAt.add(binding.keys.length));
        await _rawKey(input, scan: alt.$1, key: alt.$2);
        await _rawKey(input, scan: 39, key: 0x73);
        await pumpEventQueue();

        expect(binding.keys, [
          (alt.$3, true, true),
          if (peer == kPeerPlatformWindows) ('VK_CONTROL', true, true),
          // GTK reports Alt without a side on the letter event.
          ('VK_MENU', false, false),
          ('RAlt', false, false),
          if (peer == kPeerPlatformWindows) ('VK_CONTROL', false, false),
        ]);
        expect(firedAt, [binding.keys.length]);
        await _rawKey(input, scan: 39, key: 0x73, down: false);
        await _rawKey(input, scan: 38, key: 0x61);
        expect(binding.keys.last, ('VK_A', true, true));
        await _rawKey(input, scan: 38, key: 0x61, down: false);
        await _rawKey(input,
            scan: alt.$1, key: alt.$2, down: false, alt: false);
        await _rawKey(input, scan: 38, key: 0x61, alt: false);
        expect(binding.keys.last, ('VK_A', true, false));
        await _rawKey(input, scan: 38, key: 0x61, down: false, alt: false);
        expect(binding.keys.where((key) => key.$1 == 'VK_S'), isEmpty);
      });
    }
  }

  // Super's release is lost when a compositor shortcut such as Super+1 moves
  // focus; the release replayed on leave must not be a lone Win tap.
  for (final (mode, pressBoth, winUp) in [
    (kKeyMapMode, false, '133 up'),
    (kKeyLegacyMode, false, 'Meta up'),
    (kKeyMapMode, true, '134 up'),
    (kKeyLegacyMode, true, 'RWin up'),
  ]) {
    final keys = pressBoth ? 'both Win keys, left released' : 'left Win held';
    test('Windows $mode masks the replayed Win release ($keys)', () async {
      final binding = _SuperBinding();
      platformFFI.setBindingForTesting(binding);
      session.ffiModel.pi.platform = kPeerPlatformWindows;
      final input = InputModel(WeakReference(session))..keyboardMode = mode;
      addTearDown(() {
        session.closed = true;
        input.resetModifiers();
        input.disposeRelativeMouseMode();
        RawKeyboard.instance.clearKeysPressed();
        session.ffiModel.dispose();
      });
      await _rawKey(input, scan: 133, key: 0xffeb, alt: false);
      if (pressBoth) {
        await _rawKey(input, scan: 134, key: 0xffec, alt: false);
        await _rawKey(input, scan: 133, key: 0xffeb, down: false, alt: false);
      }
      binding.keyLog.clear();
      input.enterOrLeave(false);
      expect(binding.keyLog, ['VK_CONTROL tap', winUp]);
    });
  }

  // Alt+Tab takes focus before Alt is released; the release replayed on blur
  // must not be a lone Alt tap on Windows.
  for (final (peer, mode, scan, key, perm, sent) in [
    (kPeerPlatformLinux, kKeyMapMode, 37, 0xffe3, true, ['37 up']),
    (
      kPeerPlatformWindows,
      kKeyMapMode,
      64,
      0xffe9,
      true,
      ['VK_CONTROL tap', '64 up']
    ),
    (
      kPeerPlatformWindows,
      kKeyLegacyMode,
      64,
      0xffe9,
      true,
      ['VK_CONTROL tap', 'VK_MENU up']
    ),
    (kPeerPlatformWindows, kKeyLegacyMode, 64, 0xffe9, false, <String>[]),
  ]) {
    test('$peer $mode blur releases key $scan (keyboard permission $perm)',
        () async {
      final binding = _AltBinding();
      platformFFI.setBindingForTesting(binding);
      session.ffiModel.pi.platform = peer;
      session.ffiModel.setPermissions({'keyboard': perm});
      final input = InputModel(WeakReference(session))..keyboardMode = mode;
      addTearDown(() {
        session.closed = true;
        input.resetModifiers();
        input.disposeRelativeMouseMode();
        RawKeyboard.instance.clearKeysPressed();
        session.ffiModel.dispose();
      });
      await _rawKey(input, scan: scan, key: key, alt: scan == 64);
      binding.keyLog.clear();
      input.releaseHeldKeys();
      expect(binding.keyLog, sent);
    });
  }

  // Auto-type sends a capital as Shift down, the letter and Shift up in one
  // batch. The Windows engine then puts a synthesized Shift up before the
  // letter in its KeyEvent stream and drops the real one; its raw stream keeps
  // all four messages.
  test('Windows map mode keeps Shift down for a capital typed in one batch',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    final binding = _SuperBinding();
    platformFFI.setBindingForTesting(binding);
    final input = InputModel(WeakReference(session))
      ..keyboardMode = kKeyMapMode;
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      session.closed = true;
      input.resetModifiers();
      input.disposeRelativeMouseMode();
      RawKeyboard.instance.clearKeysPressed();
      session.ffiModel.dispose();
    });
    // One engine message: its key events, then its raw event.
    void message(bool shift, bool down, {bool raw = true, bool key = true}) {
      final (p, l) = shift
          ? (PhysicalKeyboardKey.shiftLeft, LogicalKeyboardKey.shiftLeft)
          : (PhysicalKeyboardKey.keyA, LogicalKeyboardKey.keyA);
      if (key) {
        input.handleKeyEvent(down
            ? KeyDownEvent(
                physicalKey: p, logicalKey: l, timeStamp: Duration.zero)
            : KeyUpEvent(
                physicalKey: p,
                logicalKey: l,
                timeStamp: Duration.zero,
                synthesized: !raw));
      }
      if (!raw) return;
      final data = RawKeyEventDataWindows(
          keyCode: shift ? 0xA0 : 0x41,
          scanCode: shift ? 0x2A : 0x1E,
          modifiers: shift && down ? RawKeyEventDataWindows.modifierShift : 0);
      final event =
          down ? RawKeyDownEvent(data: data) : RawKeyUpEvent(data: data);
      RawKeyboard.instance.handleRawKeyEvent(event);
      input.handleRawKeyEvent(event);
    }

    message(true, true);
    message(true, false, raw: false);
    message(false, true);
    message(false, false);
    message(true, false, key: false);
    await pumpEventQueue();
    expect(binding.keyLog, ['42 down', '30 down', '30 up', '42 up']);
  });

  for (final (option, label) in [
    (kOptionHideToolbarOsPassword, 'OS Password'),
    (kOptionHideToolbarSendClipboardKeystrokes, 'Send clipboard keystrokes'),
    (kOptionHideToolbarViewCamera, 'View camera'),
    (kOptionHideToolbarTerminal, 'Terminal (beta)'),
    (kOptionHideToolbarTcpTunneling, 'TCP tunneling'),
    (kOptionHideViewCameraMenu, 'View camera'),
    (kOptionHideTerminalMenu, 'Terminal (beta)'),
    (kOptionHideTcpTunnelingMenu, 'TCP tunneling'),
  ]) {
    testWidgets('$option hides $label', (tester) async {
      final binding = _ToolbarBinding();
      platformFFI.setBindingForTesting(binding);
      Future<void> showControls() => tester.pumpWidget(MaterialApp(
            home: Builder(builder: (context) {
              return Column(children: [
                for (final item in toolbarControls(context, session.id, session))
                  item.getChild(),
              ]);
            }),
          ));

      await showControls();
      expect(find.text(label), findsOneWidget);
      binding.option = option;
      await showControls();
      expect(find.text(label), findsNothing);
      expect(find.text('Transfer file'), findsOneWidget);
    });
  }

  for (final (option, action) in [
    (kOptionHideToolbarSwitchSides, kShortcutActionSwitchSides),
    (kOptionHideToolbarScreenshot, kShortcutActionScreenshot),
  ]) {
    testWidgets('hiding $action removes its menu entry', (tester) async {
      final binding = _ToolbarBinding();
      platformFFI.setBindingForTesting(binding);
      await tester.pumpWidget(const SizedBox());
      final context = tester.element(find.byType(SizedBox));
      bool hasEntry() => toolbarControls(context, session.id, session)
          .any((item) => item.actionId == action);

      expect(hasEntry(), isTrue);
      binding.option = option;
      expect(hasEntry(), isFalse);
      if (action == kShortcutActionScreenshot) {
        session.connType = ConnType.viewCamera;
        expect(hasEntry(), isFalse);
        binding.option = '';
        expect(hasEntry(), isTrue);
      }
    });
  }

  for (final (option, action) in [
    (kOptionHideToolbarDisplaySettings, kShortcutActionToggleMute),
    (kOptionHideToolbarKeyboardSettings, kShortcutActionKeyboardModeMap),
  ]) {
    test('$option blocks $action but allows text chat',
        () async {
      final binding = _ToolbarBinding();
      platformFFI.setBindingForTesting(binding);
      final calls = <String>[];
      model.register(action, () => calls.add(action));
      model.register(kShortcutActionToggleChat, () => calls.add('chat'));
      model.onTriggered(action);
      await pumpEventQueue();
      binding.option = option;
      model.onTriggered(action);
      model.onTriggered(kShortcutActionToggleChat);
      await pumpEventQueue();
      expect(calls, [action, 'chat']);
    });
  }

  test('the voice call shortcut respects the toolbar option', () async {
    final binding = _ToolbarBinding();
    platformFFI.setBindingForTesting(binding);
    registerSessionShortcutActions(session);
    model.onTriggered(kShortcutActionToggleVoiceCall);
    await pumpEventQueue();
    expect(binding.voiceCallRequests, 1);
    binding.option = kOptionHideToolbarVoiceCall;
    model.onTriggered(kShortcutActionToggleVoiceCall);
    await pumpEventQueue();
    expect(binding.voiceCallRequests, 1);
  });

  test('fresh Chat shortcut sends through its outgoing session', () async {
    final binding = _ChatBinding();
    platformFFI.setBindingForTesting(binding);
    final chat = session.chatModel;
    addTearDown(() {
      chat.dispose();
      chat.inputNode.dispose();
      session.ffiModel.dispose();
    });
    expect(chat.currentKey.isOut, isFalse);
    expect(chat.messages, isEmpty);
    registerSessionShortcutActions(session);

    model.onTriggered(kShortcutActionToggleChat);
    await pumpEventQueue();
    chat.send(ChatMessage(
        text: 'first message', user: chat.me, createdAt: DateTime.now()));
    await pumpEventQueue();

    expect(binding.sent, [(session.sessionId, 'first message')]);
    expect(binding.cmSent, isEmpty);
    expect(chat.opened, [MessageKey(session.id, ChatModel.clientModeID)]);
    expect(
        chat.messages.keys, [MessageKey(session.id, ChatModel.clientModeID)]);
  });

  test('a removed menu action cannot run its cached callback', () async {
    var calls = 0;
    model.register('mute', () => calls++);
    model.registerRefresher(['mute'], () => model.unregister('mute'));

    model.onTriggered('mute');
    await pumpEventQueue();

    expect(calls, 0);
  });

  test('an action becomes available without reopening its menu', () async {
    var calls = 0;
    model.registerRefresher(['screenshot'], () {
      model.register('screenshot', () => calls++);
    });

    model.onTriggered('screenshot');
    await pumpEventQueue();

    expect(calls, 1);
  });

  test('refresh finishes before invoking the current callback', () async {
    final ready = Completer<void>();
    final calls = <String>[];
    model.register('cursor', () => calls.add('stale'));
    model.registerRefresher(['cursor'], () async {
      await ready.future;
      model.register('cursor', () => calls.add('current'));
    });

    model.onTriggered('cursor');
    expect(calls, isEmpty);
    ready.complete();
    await pumpEventQueue();

    expect(calls, ['current']);
  });

  test('closing during a refresh prevents late registration and dispatch',
      () async {
    final ready = Completer<void>();
    var calls = 0;
    model.registerRefresher(['mute'], () async {
      await ready.future;
      model.register('mute', () => calls++);
    });

    model.onTriggered('mute');
    session.closed = true;
    model.clear();
    ready.complete();
    await pumpEventQueue();
    model.onTriggered('mute');
    await pumpEventQueue();

    expect(calls, 0);
  });
}
