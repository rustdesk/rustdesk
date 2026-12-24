import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/mcp/mcp_backend.dart';
import 'package:flutter_hbb/mcp/mcp_dispatcher.dart';
import 'package:flutter_hbb/mcp/mcp_manager.dart';
import 'package:flutter_hbb/mcp/mcp_remote_window.dart';
import 'package:flutter_hbb/mcp/mcp_terminal.dart';
import 'package:flutter_hbb/mcp/mcp_utils.dart';
import 'package:flutter_hbb/main.dart' show kWindowId;
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/utils/multi_window_manager.dart';
import 'package:uuid/uuid.dart';
import 'package:flutter_test/flutter_test.dart';

class _Binding extends Fake implements RustdeskImpl {
  final options = <String, String>{};
  final peerOptions = <String, String>{};

  @override
  String translate(
          {required String name, required String locale, dynamic hint}) =>
      name;

  @override
  String mainGetLocalOption({required String key, dynamic hint}) =>
      options[key] ?? '';

  String tab = '';
  String grant = '';

  @override
  String mainGetAppNameSync({dynamic hint}) => 'RustDesk';

  @override
  String mainGetPeerOptionSync(
          {required String id, required String key, dynamic hint}) =>
      peerOptions['$id/$key'] ?? '';

  @override
  String mainGetPeerSync({required String id, dynamic hint}) => '{"info":{}}';

  @override
  String sessionMcpConnectionId({required UuidValue sessionId, dynamic hint}) =>
      sessionId.toString() == tab ? 'connection' : '';

  @override
  String mcpSessionId({required String connectionId, dynamic hint}) => tab;

  @override
  bool sessionTrySetAgentControl(
      {required UuidValue sessionId,
      required String connectionId,
      required String grantId,
      required bool initial,
      dynamic hint}) {
    expect(initial, isTrue);
    expect(sessionId.toString(), tab);
    expect(connectionId, 'connection');
    grant = grantId;
    return true;
  }

  @override
  String sessionGetAgentControl({required UuidValue sessionId, dynamic hint}) =>
      grant;

  @override
  Future<String> sessionGetPlatform(
          {required UuidValue sessionId,
          required bool isRemote,
          dynamic hint}) async =>
      kPeerPlatformWindows;

  final terminal = StreamController<EventToUI>.broadcast(sync: true);
  int terminalInputs = 0;

  @override
  String sessionAddMcpTerminal(
          {required UuidValue sessionId,
          required String grantId,
          required UuidValue terminalSessionId,
          dynamic hint}) =>
      '';

  @override
  Stream<EventToUI> sessionStart(
          {required UuidValue sessionId, required String id, dynamic hint}) =>
      terminal.stream;

  @override
  Future<void> sessionSendTerminalInput(
          {required UuidValue sessionId,
          required int terminalId,
          required String data,
          dynamic hint}) async =>
      terminalInputs++;

  @override
  Future<void> sessionCloseTerminal(
      {required UuidValue sessionId,
      required int terminalId,
      dynamic hint}) async {}

  @override
  Future<void> sessionClose(
      {required UuidValue sessionId, dynamic hint}) async {}

  final replies = <(int, String)>[];

  @override
  bool isIncomingOnly({dynamic hint}) => false;

  @override
  Future<String> mainStartMcpServer({dynamic hint}) async => '';

  @override
  Future<void> mainStopMcpServer({dynamic hint}) async {}

  @override
  Future<void> mainMcpReply(
          {required int client, required String body, dynamic hint}) async =>
      replies.add((client, body));
}

class _Session extends Fake implements FFI {
  @override
  final sessionId = UuidValue('00000000-0000-4000-8000-000000000001');
  @override
  final dialogManager = OverlayDialogManager();
}

class _Backend extends RustDeskMcpBackend {
  _Backend(Future<bool?> Function(String) approveConnect)
      : super(
            approveConnect: approveConnect,
            approveCommand: (_, __, ___) async => false);

  int listings = 0;
  bool openedMeanwhile = false;

  @override
  Future<List<Map<String, dynamic>>> listSessions() async =>
      ++listings > 1 && openedMeanwhile
          ? [
              {'peer_id': '123'}
            ]
          : [];
}

class _HumanSession extends RustDeskMcpBackend {
  _HumanSession()
      : super(
            approveConnect: (_) async => false,
            approveCommand: (_, __, ___) async => false);

  @override
  Future<List<Map<String, dynamic>>> listSessions() async => [
        {
          'peer_id': '123',
          'session_id': '00000000-0000-4000-8000-000000000001',
          'mode': 'human',
          'ready': true,
          'state': 'ready',
          'screenshot_supported': true,
          'screenshot_displays': [0],
          'displays': [
            {'index': 0, 'x': 0, 'y': 0, 'width': 800, 'height': 600}
          ],
        }
      ];
}

Matcher toolError(String message) => throwsA(isA<McpToolException>()
    .having((error) => error.message, 'message', message));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Binding binding;

  setUp(() {
    binding = _Binding();
    platformFFI.setBindingForTesting(binding);
  });

  test('connect refuses direct addresses and automatic OS login unasked',
      () async {
    binding.peerOptions['123/auto-login'] = 'Y';
    final backend = _Backend((_) async {
      fail('A refused peer must not ask the user.');
    });
    for (final peer in [
      '192.168.1.2',
      '192.168.1.2:21118',
      'host.example:21118'
    ]) {
      await expectLater(backend.connect(peer), toolError(mcpUnverifiedMessage));
    }
    await expectLater(
        backend.connect('123'),
        toolError('Automatic OS login is set for 123, so the agent may not '
            'open it. Ask the user to connect it in RustDesk, then call '
            'request_control.'));
    for (final peer in [
      '123/r',
      r'123\r',
      '192.168.1.2/r',
      '123@host.example',
      '12}34',
      '12{34'
    ]) {
      await expectLater(backend.connect(peer),
          toolError('Use the plain RustDesk ID, without "/r" or "@server".'));
    }
    await expectLater(backend.connect(' \t'),
        toolError('Missing or invalid argument: peer_id'));
  });

  test('requests of rustdesk --mcp get their answer back', () async {
    final manager = McpServerManager.instance;
    binding.options[kOptionEnableMcpServer] = 'Y';
    await manager.sync();
    expect(manager.running, isTrue);
    final ping = {
      'name': 'mcp_request',
      'client': 3,
      'body': jsonEncode({'jsonrpc': '2.0', 'id': 1, 'method': 'ping'}),
    };
    await platformFFI.tryHandle(ping);
    expect(binding.replies.single.$1, 3);
    expect(jsonDecode(binding.replies.single.$2)['id'], 1);
    binding.options[kOptionEnableMcpServer] = 'N';
    await manager.sync();
    expect(manager.running, isFalse);
    expect(await platformFFI.tryHandle(ping), isFalse);
  });

  test('a session under human control returns no screenshot', () async {
    binding.tab = '00000000-0000-4000-8000-000000000001';
    final backend = _HumanSession();
    await expectLater(
        backend.screenshot(binding.tab), toolError(mcpHumanControlMessage));
  });

  for (final reuse in [false, true]) {
    test(
        reuse
            ? 'a tab reused by the window stays under human control'
            : 'the launched tab receives initial control', () async {
      binding.options[kOptionOpenNewConnInTabs] = 'Y';
      final backend = RustDeskMcpBackend(
          approveConnect: (_) async => true,
          approveCommand: (_, command, ended) async {
            if (command == 'wait') await ended;
            return false;
          });
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const windows = MethodChannel('mixin.one/flutter_multi_window');
      const events = MethodChannel('mixin.one/flutter_multi_window_channel');
      messenger.setMockMethodCallHandler(windows, (call) async {
        return call.method == 'createWindow' ? 1 : null;
      });
      final humanTab = Uuid().v4();
      var inputAllowed = true;
      messenger.setMockMethodCallHandler(events, (call) async {
        if (call.method == kWindowEventNewRemoteDesktop) {
          final args = jsonDecode(call.arguments['arguments']);
          binding.tab = reuse ? humanTab : args['session_id'] as String;
        } else if (call.method == kWindowEventMcpListSessions) {
          if (binding.tab.isEmpty) return '[]';
          return jsonEncode([
            {
              'peer_id': '123',
              'session_id': binding.tab,
              'ready': true,
              'state': 'ready',
              'input_allowed': inputAllowed,
            }
          ]);
        }
        return null;
      });
      addTearDown(() {
        rustDeskWinManager.clearWindowType(WindowType.RemoteDesktop);
        messenger.setMockMethodCallHandler(windows, null);
        messenger.setMockMethodCallHandler(events, null);
      });
      // The window is registered before its human tab has mounted.
      await rustDeskWinManager.newRemoteDesktop(reuse ? '123' : '456');
      if (reuse) {
        await expectLater(
            backend.connect('123'),
            toolError(
                'The user opened 123 meanwhile. Call connect again to get that session.'));
        expect(binding.grant, isEmpty);
        // The user's own session is not listed to the agent.
        expect(await backend.listAgentSessions(), isEmpty);
        expect((await backend.connect('123'))['mode'], 'human');
      } else {
        final session = await backend.connect('123');
        expect(session['session_id'], binding.tab);
        expect(session['mode'], 'agent');
        expect(binding.grant, isNotEmpty);
        expect((await backend.listAgentSessions()).single['session_id'],
            binding.tab);
        // Without approval no terminal is opened: _Binding has none.
        expect(
            await backend.runCommand(binding.tab, 'dir', timeoutMs: 1000), {
          'job_id': 'j1',
          'state': 'failed',
          'output': '',
          'message': 'The user denied the command.',
        });
        // Stopping one that waits for approval withdraws the question.
        expect((await backend.runCommand(binding.tab, 'wait'))['state'],
            'waiting_for_approval');
        expect((await backend.commandOutput('j2', stop: true))['state'],
            'stopped');
        expect(
            (await backend.runCommand(binding.tab, 'dir',
                timeoutMs: 1000))['message'],
            'The user denied the command.');
        // View Mode, or the remote side turned off keyboard and mouse.
        inputAllowed = false;
        await expectLater(backend.pressKey(binding.tab, 'a', const []),
            toolError(mcpInputDisabledMessage));
        // RustDesk ended the grant, e.g. after an unverified reconnect.
        binding.grant = '';
        expect((await backend.connect('123'))['mode'], 'human');
      }
    });
  }

  group('a command', () {
    McpCommandJob start() {
      binding.grant = 'grant';
      binding.terminalInputs = 0;
      final job = McpCommandJob(
          'j1', _Session().sessionId, '123', 'grant', 'dir',
          windows: true)
        ..start();
      addTearDown(() => job.stop('Test ended.'));
      return job;
    }

    void send(Map<String, Object> response) =>
        binding.terminal.add(EventToUI.event(
            jsonEncode({'name': 'terminal_response', ...response})));
    const opened = {'type': 'opened', 'terminal_id': 1000, 'success': true};

    test('is not sent when control ended while the terminal opened', () {
      final job = start();
      binding.grant = '';
      send(opened);
      expect(job.state, 'stopped');
      expect(binding.terminalInputs, 0);
    });

    test('fails on a terminal error, which has no terminal id', () {
      final job = start();
      send(opened);
      expect((job.state, binding.terminalInputs), ('running', 1));
      send({'type': 'error', 'terminal_id': 0, 'message': 'no pty'});
      expect(job.state, 'failed');
      expect(job.message, contains('no pty'));
    });

    test('fails when the shell exits before running it', () {
      final job = start();
      send(opened);
      send({'type': 'closed', 'terminal_id': 1000, 'exit_code': 0});
      expect(job.state, 'failed');
    });
  });

  testWidgets(
      'closing the last session keeps the main window a connect prompt reopened',
      (tester) async {
    const main = MethodChannel('window_manager');
    const window = MethodChannel('org.rustdesk.rustdesk/window');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <String>[];
    messenger.setMockMethodCallHandler(main, (call) async {
      calls.add(call.method);
      return call.method == 'isMinimized' ? false : null;
    });
    messenger.setMockMethodCallHandler(window, (_) async => null);
    rustDeskWinManager.registerActiveWindowListener(onActiveWindowChanged);
    const sessionWindow = 1;
    final manager = McpServerManager.instance;
    addTearDown(() async {
      rustDeskWinManager.unregisterActiveWindowListener(onActiveWindowChanged);
      await rustDeskWinManager.unregisterActiveWindow(kWindowMainId);
      binding.options[kOptionEnableMcpServer] = 'N';
      await manager.sync();
      messenger.setMockMethodCallHandler(main, null);
      messenger.setMockMethodCallHandler(window, null);
    });
    await tester.pumpWidget(MaterialApp(
        navigatorKey: globalKey, home: const Scaffold(body: SizedBox())));
    binding.options[kOptionEnableMcpServer] = 'Y';
    // The manager keeps its queue, which must not belong to this test's fake clock.
    await tester.runAsync(manager.sync);

    await rustDeskWinManager.registerActiveWindow(kWindowMainId);
    await rustDeskWinManager.registerActiveWindow(sessionWindow);
    // The user closes the main window, which only hides it.
    await rustDeskWinManager.unregisterActiveWindow(kWindowMainId);
    final connect = platformFFI.tryHandle({
      'name': 'mcp_request',
      'client': 3,
      'body': jsonEncode({
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'tools/call',
        'params': {
          'name': 'connect',
          'arguments': {'peer_id': '123'},
        },
      }),
    });
    await tester.pumpAndSettle();
    expect(calls, contains('show'));
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    await connect;

    await rustDeskWinManager.unregisterActiveWindow(sessionWindow);
    expect(calls, isNot(contains('close')));
  });

  testWidgets('control approval, cancellation and expiry differ',
      (tester) async {
    const channel = MethodChannel('mixin.one/flutter_multi_window');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const window = MethodChannel('org.rustdesk.rustdesk/window');
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    messenger.setMockMethodCallHandler(window, (_) async => null);
    kWindowId = 1;
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      messenger.setMockMethodCallHandler(window, null);
      kWindowId = null;
    });
    final session = _Session();
    await tester.pumpWidget(MaterialApp(
        navigatorKey: globalKey, home: const Scaffold(body: SizedBox())));
    Future<dynamic> request() => handleMcpWindowCall(
        kWindowEventMcpRequestControl,
        jsonEncode({
          'session_id': session.sessionId.toString(),
          'request_id': 'request',
        }),
        {'123': () => session},
        (_) {},
        (_) {});

    final cancelled = request();
    await tester.pump();
    await tester.tap(find.text('Cancel'));
    await tester.pump();
    expect(await cancelled, isFalse);

    final approved = request();
    await tester.pump();
    // This click was meant for the program the prompt has just covered.
    await tester.tap(find.text('OK'));
    await tester.pump();
    expect(find.text('Agent control request'), findsOneWidget);
    await tester.runAsync(() => Future.delayed(mcpApprovalDelay));
    await tester.tap(find.text('OK'));
    await tester.pump();
    expect(await approved, isTrue);

    final expired = request();
    await tester.pump();
    await tester.pump(const Duration(seconds: 60));
    expect(await expired, isNull);
    await tester.pump();
    expect(find.text('Agent control request'), findsNothing);
  });

  testWidgets('a denial between two connect calls reaches the next call',
      (tester) async {
    var asked = 0;
    final answer = Completer<bool?>();
    final backend = _Backend((_) {
      asked++;
      return answer.future;
    });
    final first = backend.connect('123');
    await tester.pump();
    await tester.pump(const Duration(seconds: 25));
    expect((await first)['state'], 'opening');
    answer.complete(false);
    await tester.pump();
    const denied = 'The user denied the connection to 123.';
    await expectLater(backend.connect('123'), toolError(denied));
    expect(asked, 1);
    // Once reported, the next call asks the user again.
    await expectLater(backend.connect('123'), toolError(denied));
    expect(asked, 2);
  });

  testWidgets('a repeated connect reports approval expiry as a tool error',
      (tester) async {
    var asked = 0;
    final backend = _Backend((_) {
      asked++;
      return Future<bool?>.delayed(const Duration(seconds: 60), () => null);
    });
    final dispatcher = McpDispatcher(backend);
    Future<Map<String, dynamic>> connect() async {
      final raw = await dispatcher.handleRaw(jsonEncode({
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'tools/call',
        'params': {
          'name': 'connect',
          'arguments': {'peer_id': '123'},
        },
      }));
      return jsonDecode(raw!) as Map<String, dynamic>;
    }

    final first = connect();
    await tester.pump();
    await tester.pump(const Duration(seconds: 25));
    final pending = (await first)['result'];
    expect(pending['isError'], isNot(true));
    expect(jsonDecode(pending['content'][0]['text'])['state'], 'opening');

    final second = connect();
    await tester.pump();
    await tester.pump(const Duration(seconds: 25));
    await second;
    final retry = connect();
    await tester.pump();
    await tester.pump(const Duration(seconds: 10));
    final expired = (await retry)['result'];
    expect(expired['isError'], isTrue);
    expect(expired['content'][0]['text'],
        'Connection approval timed out for 123.');
    expect(asked, 1);
  });
}
