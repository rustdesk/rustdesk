import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter_hbb/mcp/mcp_command.dart';
import 'package:flutter_hbb/mcp/mcp_utils.dart';
import 'package:flutter_hbb/mcp/mcp_dispatcher.dart';
import 'package:flutter_test/flutter_test.dart';

// Signature and IHDR of a 1920x1080 PNG; enough for the size reader.
final png1920x1080 = <int>[
  0x89,
  0x50,
  0x4e,
  0x47,
  0x0d,
  0x0a,
  0x1a,
  0x0a,
  0,
  0,
  0,
  13,
  0x49,
  0x48,
  0x44,
  0x52,
  0,
  0,
  0x07,
  0x80,
  0,
  0,
  0x04,
  0x38,
];

class _FakeBackend implements McpBackend {
  final calls = <String>[];
  List<int>? screenshotBytes;

  @override
  Future<Map<String, dynamic>> connect(String peerId) async {
    calls.add('connect $peerId');
    return {'session_id': 'abc', 'peer_id': peerId};
  }

  @override
  Future<List<Map<String, dynamic>>> listAgentSessions() async => [
        {'session_id': 's', 'peer_id': '1', 'mode': 'agent'}
      ];

  @override
  Future<String> requestControl(String sessionId) async {
    if (sessionId == 'denied') {
      throw McpToolException('The user did not grant control.');
    }
    calls.add('request_control $sessionId');
    return 'Granted.';
  }

  @override
  Future<Map<String, dynamic>> getSession(String sessionId,
      {int waitMs = 0}) async {
    calls.add('get_session $sessionId $waitMs');
    return {'session_id': sessionId, 'state': 'ready'};
  }

  @override
  Future<String> releaseControl(String sessionId) async {
    calls.add('release_control $sessionId');
    return 'Released.';
  }

  @override
  Future<McpImage> screenshot(String sessionId, {int display = 0}) async {
    calls.add('screenshot $sessionId $display');
    if (sessionId == 'shot-timeout') {
      throw McpToolException('Timed out waiting for the screenshot.');
    }
    return McpImage(screenshotBytes ?? png1920x1080);
  }

  @override
  Future<void> mouse(String sessionId, String action, int x, int y,
          {int display = 0,
          String button = 'left',
          int? toX,
          int? toY,
          List<String> modifiers = const []}) async =>
      calls.add('mouse $sessionId $action $x $y d$display'
          '${toX == null ? '' : ' $button to $toX $toY'}'
          '${modifiers.isEmpty ? '' : ' +${modifiers.join('+')}'}');

  @override
  Future<void> scroll(
          String sessionId, int x, int y, String direction, int amount,
          {int display = 0, List<String> modifiers = const []}) async =>
      calls.add('scroll $sessionId $x $y $direction $amount d$display'
          '${modifiers.isEmpty ? '' : ' +${modifiers.join('+')}'}');

  @override
  Future<void> typeText(String sessionId, String text,
      {int delayMs = 0}) async {
    if (sessionId == 'bad') throw McpToolException('Unknown session_id: bad');
    calls.add('type $sessionId $text');
  }

  @override
  Future<void> pasteText(String sessionId, String text,
          {bool paste = true}) async =>
      calls.add('paste $sessionId $text $paste');

  @override
  Future<void> remoteAction(String sessionId, String action) async =>
      calls.add('action $sessionId $action');

  @override
  Future<void> pressKey(String sessionId, String key, List<String> modifiers,
          {String action = 'press'}) async =>
      calls.add('key $sessionId $key ${modifiers.join('+')} $action');

  @override
  Future<void> disconnect(String sessionId) async =>
      calls.add('disconnect $sessionId');

  @override
  Future<Map<String, dynamic>> runCommand(String sessionId, String command,
      {int timeoutMs = 0}) async {
    calls.add('run $sessionId $command $timeoutMs');
    return {'job_id': 'j1', 'state': 'running', 'output': 'partial'};
  }

  @override
  Future<Map<String, dynamic>> commandOutput(String jobId,
      {int waitMs = 0, bool stop = false}) async {
    calls.add('output $jobId $waitMs $stop');
    return {'job_id': jobId, 'state': 'done', 'exit_code': 0, 'output': 'x'};
  }
}

Future<Map<String, dynamic>> _rpc(
    McpDispatcher d, Map<String, dynamic> msg) async {
  final raw = await d.handleRaw(jsonEncode(msg));
  return jsonDecode(raw!) as Map<String, dynamic>;
}

Map<String, dynamic> _call(String tool, Map<String, dynamic> args) => {
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'tools/call',
      'params': {'name': tool, 'arguments': args},
    };

void main() {
  test('a command connection must be verified', () {
    bool unverified(String name, String? secure) => mcpIsUnverifiedConnection(
        {'name': name, if (secure != null) 'secure': secure});
    expect(unverified('connection_ready', 'true'), isFalse);
    expect(unverified('connection_ready', 'false'), isTrue);
    expect(unverified('connection_ready', null), isTrue);
    expect(unverified('peer_info', null), isFalse);
  });

  late _FakeBackend backend;
  late McpDispatcher dispatcher;

  setUp(() {
    backend = _FakeBackend();
    dispatcher = McpDispatcher(backend);
  });

  group('protocol', () {
    test('initialize negotiates version and advertises tools', () async {
      final r = await _rpc(dispatcher, {
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'initialize',
        'params': {'protocolVersion': '2024-11-05'},
      });
      expect(r['result']['protocolVersion'], '2024-11-05');
      expect(r['result']['capabilities']['tools'], isNotNull);
      final fallback = await _rpc(dispatcher, {
        'jsonrpc': '2.0',
        'id': 2,
        'method': 'initialize',
        'params': {'protocolVersion': '1999-01-01'},
      });
      expect(fallback['result']['protocolVersion'], kMcpProtocolVersion);
    });

    test('notifications produce no response', () async {
      final raw = await dispatcher.handleRaw(jsonEncode(
          {'jsonrpc': '2.0', 'method': 'notifications/initialized'}));
      expect(raw, isNull);
    });

    test('unknown method and parse errors', () async {
      final r =
          await _rpc(dispatcher, {'jsonrpc': '2.0', 'id': 7, 'method': 'nope'});
      expect(r['error']['code'], -32601);
      final bad = jsonDecode((await dispatcher.handleRaw('{oops'))!);
      expect(bad['error']['code'], -32700);
    });

    test('batches answer only requests', () async {
      final raw = await dispatcher.handleRaw(jsonEncode([
        {'jsonrpc': '2.0', 'id': 1, 'method': 'ping'},
        {'jsonrpc': '2.0', 'method': 'notifications/initialized'},
      ]));
      final list = jsonDecode(raw!) as List;
      expect(list, hasLength(1));
      expect(list.first['id'], 1);
    });

    test('tools/list exposes every tool with a schema', () async {
      final r = await _rpc(
          dispatcher, {'jsonrpc': '2.0', 'id': 1, 'method': 'tools/list'});
      final names =
          (r['result']['tools'] as List).map((t) => t['name']).toSet();
      expect(names, {
        'connect',
        'list_sessions',
        'request_control',
        'release_control',
        'get_session',
        'screenshot',
        'mouse',
        'scroll',
        'type_text',
        'paste_text',
        'press_key',
        'remote_action',
        'disconnect',
        'run_command',
        'get_command_output',
      });
      for (final t in r['result']['tools']) {
        expect(t['inputSchema']['type'], 'object');
        expect(t['annotations']['readOnlyHint'], isA<bool>());
        if (['press_key', 'mouse', 'scroll'].contains(t['name'])) {
          expect(
              t['inputSchema']['properties']['modifiers']['items']['enum'],
              unorderedEquals(['ctrl', 'shift', 'alt', 'command', 'win', 'meta']),
              reason: '${t['name']} must advertise all accepted modifiers');
        }
      }
    });
  });

  group('tools', () {
    test('screenshot returns base64 png', () async {
      final r = await _rpc(
          dispatcher, _call('screenshot', {'session_id': 's', 'display': 1}));
      final c = r['result']['content'][0];
      expect(c['type'], 'image');
      expect(c['mimeType'], 'image/png');
      expect(base64Decode(c['data']), png1920x1080);
      expect(r['result']['content'][1]['text'], contains('1920x1080'));
      expect(backend.calls, ['screenshot s 1']);
    });

    test('scaled screenshot reports original coordinate mapping', () async {
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder);
      canvas.drawColor(const ui.Color(0xffff0000), ui.BlendMode.src);
      final picture = recorder.endRecording();
      final original = await picture.toImage(7, 5);
      picture.dispose();
      final bytes = await original.toByteData(format: ui.ImageByteFormat.png);
      original.dispose();
      backend.screenshotBytes = bytes!.buffer.asUint8List();
      final r = await _rpc(
          dispatcher, _call('screenshot', {'session_id': 's', 'scale': 0.5}));
      final result = r['result'];
      final png = base64Decode(result['content'][0]['data']);
      expect(pngSize(png), (width: 4, height: 3));
      expect(result['structuredContent'], {
        'display': 0,
        'width': 4,
        'height': 3,
        'remote_width': 7,
        'remote_height': 5,
        'coordinate_scale_x': 7 / 4,
        'coordinate_scale_y': 5 / 3,
      });
      expect(result['content'][1]['text'],
          contains('Mouse coordinates use remote pixels'));
      final codec = await ui.instantiateImageCodec(png);
      final frame = await codec.getNextFrame();
      final pixel = await frame.image.toByteData();
      expect(pixel!.buffer.asUint8List().take(4), [255, 0, 0, 255]);
      frame.image.dispose();
      codec.dispose();
      await _rpc(
          dispatcher,
          _call('mouse', {
            'session_id': 's',
            'action': 'click',
            'x': 6,
            'y': 4,
          }));
      expect(backend.calls.last, startsWith('mouse s click 6 4'));
    });

    test('invalid screenshot scales fail before capturing', () async {
      for (final scale in [0, -0.5, 1.1, '0.5', true]) {
        final r = await _rpc(dispatcher,
            _call('screenshot', {'session_id': 's', 'scale': scale}));
        expect(r['result']['isError'], true);
      }
      expect(backend.calls, isEmpty);
    });

    test('mouse validates action and coordinates', () async {
      var r = await _rpc(
          dispatcher,
          _call(
              'mouse', {'session_id': 's', 'action': 'fling', 'x': 1, 'y': 2}));
      expect(r['result']['isError'], true);
      r = await _rpc(
          dispatcher,
          _call('mouse',
              {'session_id': 's', 'action': 'click', 'x': 'a', 'y': 2}));
      expect(r['result']['isError'], true);
      r = await _rpc(
          dispatcher,
          _call('mouse',
              {'session_id': 's', 'action': 'click', 'x': 10.0, 'y': 2}));
      expect(r['result']['isError'], false);
      expect(backend.calls, ['mouse s click 10 2 d0']);
      await _rpc(
          dispatcher,
          _call('mouse', {
            'session_id': 's',
            'action': 'move',
            'x': 1,
            'y': 2,
            'display': 1
          }));
      expect(backend.calls.last, 'mouse s move 1 2 d1');
    });

    test('press_key rejects unknown key names', () async {
      final r = await _rpc(dispatcher,
          _call('press_key', {'session_id': 's', 'key': 'UnknownKey'}));
      expect(r['result']['isError'], true);
      expect(r['result']['content'][0]['text'], contains('VK_RETURN'));
      expect(backend.calls, isEmpty);
    });

    test('get_session passes the wait', () async {
      await _rpc(dispatcher,
          _call('get_session', {'session_id': 's', 'wait_ms': 5000}));
      expect(backend.calls, ['get_session s 5000']);
    });

    test('release_control hands the session back', () async {
      final r =
          await _rpc(dispatcher, _call('release_control', {'session_id': 's'}));
      expect(r['result']['isError'], false);
      expect(backend.calls, ['release_control s']);
    });

    test('press_key rejects unknown modifiers', () async {
      var r = await _rpc(
          dispatcher,
          _call('press_key', {
            'session_id': 's',
            'key': 'VK_C',
            'modifiers': ['super']
          }));
      expect(r['result']['isError'], true);
      r = await _rpc(
          dispatcher,
          _call('press_key', {
            'session_id': 's',
            'key': 'VK_C',
            'modifiers': ['ctrl', 'shift']
          }));
      expect(r['result']['isError'], false);
      expect(backend.calls, ['key s VK_C ctrl+shift press']);
    });

    test('Windows modifier aliases normalize across keyboard, mouse and scroll',
        () async {
      for (final alias in ['win', 'meta']) {
        backend.calls.clear();
        for (final tool in ['press_key', 'mouse', 'scroll']) {
          final r = await _rpc(
              dispatcher,
              _call(tool, {
                'session_id': 's',
                if (tool == 'press_key') 'key': 'VK_C',
                if (tool == 'mouse') 'action': 'click',
                if (tool != 'press_key') ...{'x': 10, 'y': 20},
                if (tool == 'scroll') ...{'direction': 'down', 'amount': 1},
                'modifiers': [alias, 'command']
              }));
          expect(r['result']['isError'], false);
        }
        expect(backend.calls, [
          'key s VK_C command press',
          'mouse s click 10 20 d0 +command',
          'scroll s 10 20 down 1 d0 +command',
        ]);
      }
    });

    test('request_control reports grant and denial', () async {
      var r =
          await _rpc(dispatcher, _call('request_control', {'session_id': 's'}));
      expect(r['result']['isError'], false);
      expect(backend.calls, ['request_control s']);
      r = await _rpc(
          dispatcher, _call('request_control', {'session_id': 'denied'}));
      expect(r['result']['isError'], true);
    });

    test('list_sessions returns structured content and matching text',
        () async {
      final r = await _rpc(dispatcher, _call('list_sessions', {}));
      final structured = r['result']['structuredContent'];
      expect(structured['sessions'].single['mode'], 'agent');
      expect(jsonDecode(r['result']['content'][0]['text']), structured);
    });

    test('drag needs an end point and forwards the button', () async {
      var r = await _rpc(
          dispatcher,
          _call(
              'mouse', {'session_id': 's', 'action': 'drag', 'x': 1, 'y': 2}));
      expect(r['result']['isError'], true);
      r = await _rpc(
          dispatcher,
          _call('mouse', {
            'session_id': 's',
            'action': 'drag',
            'x': 1,
            'y': 2,
            'to_x': 30,
            'to_y': 40,
            'button': 'right',
          }));
      expect(r['result']['isError'], false);
      expect(backend.calls, ['mouse s drag 1 2 d0 right to 30 40']);
    });

    test('scroll takes a direction and a positive amount', () async {
      var r = await _rpc(
          dispatcher,
          _call('scroll', {
            'session_id': 's',
            'x': 1,
            'y': 2,
            'direction': 'left',
            'amount': 0
          }));
      expect(r['result']['isError'], true);
      r = await _rpc(
          dispatcher,
          _call('scroll', {
            'session_id': 's',
            'x': 1,
            'y': 2,
            'direction': 'left',
            'amount': 3
          }));
      expect(r['result']['isError'], false);
      expect(backend.calls, ['scroll s 1 2 left 3 d0']);
    });

    test('mouse and scroll take modifiers, held keys must not be modifiers',
        () async {
      var r = await _rpc(
          dispatcher,
          _call('mouse', {
            'session_id': 's',
            'action': 'click',
            'x': 1,
            'y': 2,
            'modifiers': ['shift'],
          }));
      expect(r['result']['isError'], false);
      r = await _rpc(
          dispatcher,
          _call('scroll', {
            'session_id': 's',
            'x': 1,
            'y': 2,
            'direction': 'up',
            'amount': 1,
            'modifiers': ['ctrl'],
          }));
      expect(r['result']['isError'], false);
      expect(backend.calls,
          ['mouse s click 1 2 d0 +shift', 'scroll s 1 2 up 1 d0 +ctrl']);
      r = await _rpc(
          dispatcher,
          _call('mouse', {
            'session_id': 's',
            'action': 'click',
            'x': 1,
            'y': 2,
            'modifiers': ['hyper'],
          }));
      expect(r['result']['isError'], true);
      r = await _rpc(
          dispatcher,
          _call('mouse', {
            'session_id': 's',
            'action': 'click',
            'x': 1,
            'y': 2,
            'modifiers': 'shift',
          }));
      expect(r['result']['isError'], true);
      r = await _rpc(
          dispatcher,
          _call('press_key',
              {'session_id': 's', 'key': 'VK_SHIFT', 'action': 'down'}));
      expect(r['result']['isError'], true);
      r = await _rpc(dispatcher,
          _call('press_key', {'session_id': 's', 'key': 'VK_SHIFT'}));
      expect(r['result']['isError'], false);
    });

    test('screenshot_after_ms appends a screenshot to an input', () async {
      final r = await _rpc(
          dispatcher,
          _call('press_key', {
            'session_id': 's',
            'key': 'VK_RETURN',
            'action': 'down',
            'screenshot_after_ms': 0,
          }));
      final content = r['result']['content'] as List;
      expect(content[0]['text'], 'ok');
      expect(content[1]['type'], 'image');
      expect(backend.calls, ['key s VK_RETURN  down', 'screenshot s 0']);
    });

    test('invalid screenshot arguments fail before any input is sent',
        () async {
      for (final tool in ['type_text', 'paste_text', 'press_key']) {
        final r = await _rpc(
            dispatcher,
            _call(tool, {
              'session_id': 's',
              if (tool == 'press_key') 'key': 'VK_RETURN' else 'text': 'hello',
              'screenshot_after_ms': 0,
              'display': '0',
            }));
        expect(r['result']['isError'], isTrue);
        expect(backend.calls, isEmpty);
      }
    });

    test('a failed screenshot does not hide that the input was sent', () async {
      final r = await _rpc(
          dispatcher,
          _call('press_key', {
            'session_id': 'shot-timeout',
            'key': 'Meta',
            'screenshot_after_ms': 0,
          }));
      expect(r['result']['isError'], isNot(true));
      final content = r['result']['content'] as List;
      expect(content[0]['text'], 'ok');
      expect(content[1]['text'], contains('screenshot failed'));
    });

    test('text chunks preserve blank lines and normalize CRLF', () {
      expect(mcpTextChunks('\na\r\n\r\nb\n', delayed: false),
          ['\n', 'a', '\n', '\n', 'b', '\n']);
      expect(mcpTextChunks('plain text', delayed: false), ['plain text']);
    });

    test('Wayland Unicode text is one batch while ASCII retains pacing', () {
      const text = 'あいう\r\n\r\n日本語 Ω\r';
      for (final delayed in [false, true]) {
        expect(mcpTextChunks(text, delayed: delayed, batchUnicode: true),
            ['あいう\n\n日本語 Ω\n']);
      }
      expect(mcpTextChunks('a\r\nb', delayed: true, batchUnicode: true),
          ['a', '\n', 'b']);
      expect(mcpTextChunks('日本', delayed: true), ['日', '本']);
    });

    test('type_text accepts the limit and rejects longer text', () async {
      final ok = await _rpc(
          dispatcher,
          _call('type_text', {
            'session_id': 's',
            'text': 'a' * kMcpMaxTypeChars,
            'delay_ms': 20
          }));
      expect(ok['result']['isError'], isNot(true));
      final long = await _rpc(
          dispatcher,
          _call('type_text', {
            'session_id': 's',
            'text': 'a' * (kMcpMaxTypeChars + 1),
            'delay_ms': 20
          }));
      expect(long['result']['isError'], true);
      expect(long['result']['content'][0]['text'], contains('split'));
      final slow = await _rpc(
          dispatcher,
          _call('type_text', {
            'session_id': 's',
            'text': 'a' * kMcpMaxTypeChars,
            'delay_ms': 100
          }));
      expect(slow['result']['isError'], true);
      expect(slow['result']['content'][0]['text'], contains('60 seconds'));
    });

    test('paste_text pastes by default and can only set the clipboard',
        () async {
      final r = await _rpc(dispatcher,
          _call('paste_text', {'session_id': 's', 'text': 'Get-Date'}));
      expect(r['result']['content'][0]['text'], 'ok');
      await _rpc(
          dispatcher,
          _call('paste_text',
              {'session_id': 's', 'text': 'dir', 'paste': false}));
      final bad = await _rpc(
          dispatcher,
          _call(
              'paste_text', {'session_id': 's', 'text': 'dir', 'paste': 'no'}));
      expect(bad['result']['isError'], true);
      expect(backend.calls, ['paste s Get-Date true', 'paste s dir false']);
    });

    test('common navigation key names reach the backend as native names',
        () async {
      for (final entry in {
        'End': 'VK_END',
        'Home': 'VK_HOME',
        'PageUp': 'VK_PRIOR',
        'PageDown': 'VK_NEXT',
        'ArrowLeft': 'VK_LEFT',
        'ArrowRight': 'VK_RIGHT',
        'ArrowUp': 'VK_UP',
        'ArrowDown': 'VK_DOWN',
        'Enter': 'VK_RETURN',
        'Escape': 'VK_ESCAPE',
        'Tab': 'VK_TAB',
        'Backspace': 'VK_BACK',
        'Delete': 'VK_DELETE',
        'Insert': 'VK_INSERT',
        'Space': 'VK_SPACE',
      }.entries) {
        final r = await _rpc(dispatcher,
            _call('press_key', {'session_id': 's', 'key': entry.key}));
        expect(r['result']['isError'], isFalse, reason: entry.key);
        expect(backend.calls.last, 'key s ${entry.value}  press');
      }
    });

    test('remote_action sends known actions only and can capture the result',
        () async {
      for (final action in kMcpRemoteActions) {
        final r = await _rpc(dispatcher,
            _call('remote_action', {'session_id': 's', 'action': action}));
        expect(r['result']['content'][0]['text'], 'ok');
      }
      final bad = await _rpc(dispatcher,
          _call('remote_action', {'session_id': 's', 'action': 'reboot'}));
      expect(bad['result']['isError'], true);
      expect(backend.calls,
          kMcpRemoteActions.map((action) => 'action s $action').toList());
      final shot = await _rpc(
          dispatcher,
          _call('remote_action', {
            'session_id': 's',
            'action': 'lock_screen',
            'display': 1,
            'screenshot_after_ms': 0,
          }));
      expect(shot['result']['content'][1]['type'], 'image');
      expect(backend.calls.sublist(kMcpRemoteActions.length),
          ['action s lock_screen', 'screenshot s 1']);
    });

    test('backend failures become tool errors', () async {
      final r = await _rpc(
          dispatcher, _call('type_text', {'session_id': 'bad', 'text': 'x'}));
      expect(r['result']['isError'], true);
      expect(r['result']['content'][0]['text'], contains('Unknown session_id'));
    });

    test('missing arguments and unknown tools', () async {
      final r = await _rpc(dispatcher, _call('connect', {}));
      expect(r['result']['isError'], true);
      final u = await _rpc(dispatcher, _call('rm_rf', {}));
      expect(u['error']['code'], -32602);
    });

    test('run_command validates the command and returns the job', () async {
      for (final command in [
        null,
        '',
        7,
        'x' * (kMcpMaxCommandChars + 1),
        'dir \u202Etxt.exe',
        'dir\x1B[2K',
        'dir #\rdel x',
      ]) {
        final r = await _rpc(dispatcher,
            _call('run_command', {'session_id': 's', 'command': command}));
        expect(r['result']['isError'], true);
      }
      expect(backend.calls, isEmpty);
      final r = await _rpc(dispatcher,
          _call('run_command', {'session_id': 's', 'command': 'Get-Date'}));
      expect(r['result']['structuredContent'],
          {'job_id': 'j1', 'state': 'running', 'output': 'partial'});
      await _rpc(
          dispatcher,
          _call('run_command',
              {'session_id': 's', 'command': 'ls', 'timeout_ms': 90000}));
      expect(backend.calls, ['run s Get-Date 20000', 'run s ls 20000']);
    });

    test('get_command_output passes the wait and stop', () async {
      final bad = await _rpc(dispatcher,
          _call('get_command_output', {'job_id': 'j1', 'stop': 'yes'}));
      expect(bad['result']['isError'], true);
      final r = await _rpc(dispatcher,
          _call('get_command_output', {'job_id': 'j1', 'wait_ms': 5000}));
      expect(r['result']['structuredContent']['exit_code'], 0);
      await _rpc(dispatcher,
          _call('get_command_output', {'job_id': 'j1', 'stop': true}));
      expect(backend.calls, ['output j1 5000 false', 'output j1 0 true']);
    });
  });

  group('command output', () {
    const nonce = 'abcd1234';

    test('the echoed input never contains the markers', () {
      for (final windows in [true, false]) {
        final input = mcpWrapCommand("echo 'a'\nexit", nonce, windows: windows);
        expect(input, isNot(contains('RDMCP_${nonce}_')));
        expect(input, endsWith('\r'));
        expect('\r'.allMatches(input), hasLength(1));
      }
    });

    test('on macOS and Linux the shell reads the command as counted bytes', () {
      expect(mcpCommandText("echo 'a\tb'\r\nprintf '\\n'"),
          r"echo 'a\tb'\nprintf '\\n'");
      final input = mcpWrapCommand('echo \u{1F600}', nonce, windows: false);
      expect(input, contains('count=9 '));
      expect(input, isNot(contains('echo \u{1F600}')));
      // macOS cuts a line at 1024 bytes.
      expect(input.length, lessThan(1000));
      final output = McpCommandOutput(nonce)..add('$input\r\n');
      expect(output.ready, isFalse);
      output.add('RDMCP_${nonce}_R\r\n');
      expect(output.ready, isTrue);
      output.add('RDMCP_${nonce}_B\r\nhi\r\nRDMCP_${nonce}_E0_\r\n');
      expect((output.take().text, output.exitCode), ('hi\n', 0));
    });

    test('on Windows the command runs in a child PowerShell', () {
      final input = mcpWrapCommand('exit 3', nonce, windows: true);
      final encoded =
          RegExp(r'-EncodedCommand ([A-Za-z0-9+/=]+);').firstMatch(input)![1]!;
      final bytes = base64Decode(encoded);
      final child = String.fromCharCodes([
        for (var i = 0; i < bytes.length; i += 2) bytes[i] | bytes[i + 1] << 8
      ]);
      // An `exit` in the command ends only the child; the parent then prints
      // the end marker with the child's exit code.
      expect(input, contains('-NonInteractive'));
      expect(input, contains(r'$__c=$LASTEXITCODE'));
      expect(child, startsWith(r'$__s=$env:RDMCP_S;Remove-Item Env:RDMCP_S;'));
      expect(child, contains(r'[ScriptBlock]::Create($__s)'));
    });

    test('takes the output between the markers from a split stream', () {
      const stream = '\x1b[HPS> \x1b[93m\$__n\x1b[m="RDMCP_\${__n}_B"\r\n'
          'RDMCP_${nonce}_B\r\nline one\r\n\x1b[31mred\x1b[m\x1b[3Cgap\r\n'
          '10%\r20%\r\n\x1b]0;title\x07\x1b]0;title\x1b\\RDMCP_${nonce}_E3_\r\nPS> ';
      for (var i = 0; i <= stream.length; i++) {
        final output = McpCommandOutput(nonce)
          ..add(stream.substring(0, i))
          ..add(stream.substring(i));
        expect(output.exitCode, 3, reason: 'split at $i');
        expect(output.take().text, 'line one\nred   gap\n20%\n',
            reason: 'split at $i');
      }
    });

    test('keeps blank lines and spaces of the output, read at any time', () {
      const stream =
          'RDMCP_${nonce}_B\r\n\r\nhello  \r\n\r\nRDMCP_${nonce}_E0_\r\n';
      for (var i = 0; i <= stream.length; i++) {
        final output = McpCommandOutput(nonce)..add(stream.substring(0, i));
        final first = output.take().text;
        output.add(stream.substring(i));
        expect(first + output.take().text, '\nhello  \n\n',
            reason: 'split at $i');
      }
    });

    test('a character split between two packets stays whole', () {
      final bytes = utf8.encode('RDMCP_${nonce}_B\r\nč漢\u{1F600}'
          'RDMCP_${nonce}_E0_');
      for (var i = 0; i <= bytes.length; i++) {
        final output = McpCommandOutput(nonce)
          ..addBytes(bytes.sublist(0, i))
          ..addBytes(bytes.sublist(i));
        expect(output.take().text, 'č漢\u{1F600}', reason: 'split at $i');
      }
    });

    test('drops a long escape sequence that comes in several packets', () {
      final output = McpCommandOutput(nonce)
        ..add('RDMCP_${nonce}_B\r\na\x1b]0;${'t' * 300}')
        ..add('${'t' * 300}\x1b')
        ..add('\\b');
      expect(output.take(finished: true).text, 'ab');
    });

    test('an escape sequence left open does not hide the end marker', () {
      for (final windows in [true, false]) {
        expect(mcpWrapCommand('dir', nonce, windows: windows),
            contains(windows ? r'$([char]27)\RDMCP_' : r'\033\\RDMCP_%s_E'));
      }
      final output = McpCommandOutput(nonce)
        ..add('RDMCP_${nonce}_B\r\n\x1b]0;hello\r\n')
        ..add('\x1b\\RDMCP_${nonce}_E0_\r\n');
      expect((output.take().text, output.exitCode), ('', 0));
    });

    test('a string that another escape sequence cuts off is dropped', () {
      const stream = 'RDMCP_${nonce}_B\r\na\x1b]0;hello\x1b]0;title\x1b\\b'
          '\x1bPhello\x1b[31mc\x1b\\RDMCP_${nonce}_E0_\r\n';
      for (var i = 0; i <= stream.length; i++) {
        final output = McpCommandOutput(nonce)
          ..add(stream.substring(0, i))
          ..add(stream.substring(i));
        expect((output.take().text, output.exitCode), ('abc', 0),
            reason: 'split at $i');
      }
    });

    test('a lone escape character does not hide the end marker', () {
      final output = McpCommandOutput(nonce)
        ..add('RDMCP_${nonce}_B\r\na\x1b\r\nRDMCP_${nonce}_E0_\r\n');
      expect((output.take().text, output.exitCode), ('a\n', 0));
    });

    test('holds back a partial end marker until it completes', () {
      final output = McpCommandOutput(nonce)
        ..add('RDMCP_${nonce}_B\r\nabc\r\nRDMCP_abcd');
      expect(output.take().text, 'abc\n');
      output.add('1234_E0_\r\n');
      expect(output.exitCode, 0);
      expect(output.take().text, '');
    });
  });

  group('backend helpers', () {
    test('recognizes connection dialogs from the native session', () {
      String? state(String type, {String? title}) =>
          mcpConnectionDialog({'type': type, 'title': title})?.state;
      expect(state('input-password'), 'needs_password');
      expect(state('re-input-password'), 'wrong_password');
      expect(state('input-2fa'), 'needs_2fa');
      expect(state('wait-remote-accept-nook'), 'waiting_for_remote_accept');
      expect(state('error'), 'error');
      expect(state('custom-error', title: 'Privacy mode'), isNull);
      expect(state('restarting-show'), 'connecting');
      expect(state('relay-hint', title: 'Connection Error'), 'error');
      expect(mcpConnectionDialog({'type': 'error', 'text': 'Offline'})?.message,
          'Offline');
      expect(
          mcpConnectionDialog({'type': 'input-2fa', 'title': 'Wrong 2FA Code'})
              ?.message,
          'The 2FA code was rejected.');
    });
  });
}
