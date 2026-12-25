import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/utils/multi_window_manager.dart';
import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:uuid/uuid.dart';

import 'mcp_dispatcher.dart';
import 'mcp_display.dart';
import 'mcp_input.dart';
import 'mcp_terminal.dart';
import 'mcp_utils.dart';

const Duration _kSessionWaitTimeout = Duration(seconds: 20);
const Duration _kWindowCallTimeout = Duration(seconds: 3);
const Duration _kControlRequestTimeout = Duration(seconds: 70);
// Longest a tool call blocks, kept under common MCP client request timeouts.
// Approvals that take longer keep running and later calls pick them up.
const Duration _kCallBudget = Duration(seconds: 25);
const Duration _kScreenshotTimeout = Duration(seconds: 15);

/// The remote window did not answer, usually because it is still starting.
class McpWindowBusy extends McpToolException {
  McpWindowBusy()
      : super('The RustDesk window did not respond. If it was just opened, '
            'try again in a moment.');
}

enum _ControlApproval { newConnection, prompt }

class RustDeskMcpBackend implements McpBackend {
  /// True grants initial control too; false denies, null means approval expired.
  final Future<bool?> Function(String peerId) approveConnect;

  /// Asks the user to run a command; null means the approval expired. The
  /// question is withdrawn when [ended] completes.
  final Future<bool?> Function(
      String peerId, String command, Future<void> ended) approveCommand;

  RustDeskMcpBackend(
      {required this.approveConnect, required this.approveCommand});

  bool _stopped = false;

  void _checkRunning() {
    if (_stopped) throw McpToolException('The MCP server has stopped.');
  }

  final Map<String, int> _windowOf = {};

  Future<dynamic> _callWindowId(
      int windowId, String method, Object? args, Duration timeout) async {
    // A call still running when the server stops must not reach a window
    // after `mcp_stop`, which would mark it as in use again.
    if (method != kWindowEventMcpStop) _checkRunning();
    // A call made before the new window registers its handler is never
    // answered, so it must not wait forever.
    try {
      return await DesktopMultiWindow.invokeMethod(
              windowId, method, args == null ? null : jsonEncode(args))
          .timeout(timeout);
    } on TimeoutException {
      throw McpWindowBusy();
    }
  }

  Future<dynamic> _callWindow(String method, Map<String, dynamic> args,
      [Duration timeout = _kWindowCallTimeout]) async {
    final sessionId = args['session_id'] as String;
    var windowId = _windowOf[sessionId];
    if (windowId == null) {
      await listSessions();
      windowId = _windowOf[sessionId];
    }
    if (windowId == null) {
      throw McpToolException('Unknown session_id: $sessionId');
    }
    if (method == kWindowEventMcpRequestControl) {
      _checkRunning();
    }
    return _callWindowId(windowId, method, args, timeout);
  }

  @override
  Future<List<Map<String, dynamic>>> listAgentSessions() async => [
        for (final s in await listSessions())
          if (_input.containsKey(bind.sessionMcpConnectionId(
              sessionId: UuidValue(s['session_id'] as String))))
            s
      ];

  /// Every open session, including those the agent may not see.
  Future<List<Map<String, dynamic>>> listSessions() async {
    final windows = rustDeskWinManager.remoteDesktopWindows;
    final answers = await Future.wait(windows.map((id) async {
      try {
        final raw = await _callWindowId(
            id, kWindowEventMcpListSessions, null, _kWindowCallTimeout);
        return raw is String ? jsonDecode(raw) as List : const [];
      } catch (_) {
        return null;
      }
    }));
    if (windows.isNotEmpty && answers.every((a) => a == null)) {
      throw McpWindowBusy();
    }
    // Keep the sessions of a window that did not answer this time, so they
    // are reported as busy instead of unknown.
    _windowOf.removeWhere((_, w) {
      final i = windows.indexOf(w);
      return i < 0 || answers[i] != null;
    });
    final sessions = <Map<String, dynamic>>[];
    final byConnection = <String, List<Map<String, dynamic>>>{};
    for (var i = 0; i < windows.length; i++) {
      for (final s in (answers[i] ?? const []).cast<Map<String, dynamic>>()) {
        final id = s['session_id'] as String;
        _windowOf[id] = windows[i];
        final connection =
            bind.sessionMcpConnectionId(sessionId: UuidValue(id));
        final session = _withNextStep({
          ...s,
          'mode': _holds(id, _input[connection]) ? 'agent' : 'human',
        });
        sessions.add(session);
        if (connection.isNotEmpty && session['ready'] == true) {
          (byConnection[connection] ??= []).add(session);
        }
      }
    }
    byConnection.values.forEach(mcpShareScreenshotDisplays);
    _input.removeWhere((id, _) => bind.mcpSessionId(connectionId: id).isEmpty);
    _controlRequests
        .removeWhere((id, _) => bind.mcpSessionId(connectionId: id).isEmpty);
    return sessions;
  }

  Map<String, dynamic> _withNextStep(Map<String, dynamic> s) {
    final hint = s['ready'] == true ? null : mcpNextStep(s['state'] as String);
    return hint == null ? s : {...s, 'next_step': hint};
  }

  Future<Map<String, dynamic>> _find(String sessionId) async {
    final sessions = await listSessions();
    _checkRunning();
    for (final s in sessions) {
      if (s['session_id'] == sessionId) return s;
    }
    if (_windowOf.containsKey(sessionId)) throw McpWindowBusy();
    throw McpToolException('Unknown session_id: $sessionId');
  }

  Future<Map<String, dynamic>> _ready(String sessionId) async {
    final s = await _find(sessionId);
    if (s['ready'] != true) {
      final message = s['message'];
      throw McpToolException(
          'The session is not ready (${s['state']}${message == null ? '' : ': $message'}). ${s['next_step'] ?? mcpNotReadyMessage}');
    }
    return s;
  }

  Future<Map<String, dynamic>> _writable(String sessionId) async {
    final s = await _ready(sessionId);
    if (s['mode'] != 'agent') {
      throw McpToolException(mcpHumanControlMessage);
    }
    if (s['input_allowed'] == false) {
      throw McpToolException(mcpInputDisabledMessage);
    }
    return s;
  }

  /// Connections still waiting for approval or for their window, by peer id.
  /// They outlive the call that started them, so a late answer is kept.
  final _opening = McpSingleFlight<({String sessionId, McpInputState input})>();

  /// Why an opening failed while no connect call was waiting for it, by peer
  /// id. The next connect call reports it instead of asking the user again.
  final Map<String, McpToolException> _openFailures = {};

  /// Pending control requests, by native connection id.
  final Map<String, ({String id, Future<McpInputState?> result})>
      _controlRequests = {};

  /// The last screenshot request. Screenshots run one at a time because a
  /// peer keeps one pending request per display and drops the older one.
  Future<void>? _lastScreenshot;

  final Map<String, McpInputState> _input = {};

  String _connectionId(String sessionId) {
    final id = bind.sessionMcpConnectionId(sessionId: UuidValue(sessionId));
    if (id.isEmpty) throw McpToolException('Unknown session_id: $sessionId');
    return id;
  }

  McpInputState? _inputFor(String sessionId) =>
      _input[bind.sessionMcpConnectionId(sessionId: UuidValue(sessionId))];

  // RustDesk can end a grant on its own, e.g. when a reconnect is not verified.
  bool _holds(String sessionId, McpInputState? input) =>
      input != null &&
      input.active &&
      bind.sessionGetAgentControl(sessionId: UuidValue(sessionId)) ==
          input.grantId;

  void _checkGrant(String sessionId, McpInputState input) {
    _checkRunning();
    input.checkActive();
    if (!identical(_inputFor(sessionId), input) ||
        bind.sessionGetAgentControl(sessionId: UuidValue(sessionId)) !=
            input.grantId) {
      throw McpToolException('Control changed; this operation was cancelled.');
    }
  }

  /// Runs one input call on a connection at a time. Each call awaits between its
  /// events, so two calls would otherwise interleave them.
  Future<T> _serialized<T>(
      String sessionId, Future<T> Function(McpInputState input) body) async {
    _checkRunning();
    final input = _inputFor(sessionId);
    if (input == null) throw McpToolException(mcpHumanControlMessage);
    return input.run(() => body(input));
  }

  /// Releases the buttons and keys the agent left down. Queued behind the
  /// input call in progress, so a press it is sending cannot land after the
  /// release.
  Future<void> releaseHeld(String sessionId) =>
      _releaseConnection(_connectionId(sessionId));

  Future<void> _releaseConnection(String connectionId) async {
    final input = _input[connectionId];
    if (input == null) return;
    await _releaseInput(connectionId, input);
  }

  Future<void> _releaseInput(String connectionId, McpInputState input) =>
      input.release(() async => _clearHeld(connectionId, input));

  void _clearHeld(String connectionId, McpInputState input,
      {bool revoke = true}) {
    bind.mcpReleaseInput(
        connectionId: connectionId, grantId: input.grantId, revoke: revoke);
  }

  // Notifications only refresh UI from native state. A late notification
  // cannot grant/revoke control, and a frozen window cannot block restart.
  Future<void> _notifyWindow(int id, String method, Object? args) async {
    try {
      await _callWindowId(id, method, args, _kWindowCallTimeout);
    } catch (e) {
      debugPrint('Failed to notify window $id of MCP state: $e');
    }
  }

  Future<void> _refreshControl({String? cancelledRequest}) async {
    await Future.wait(rustDeskWinManager.remoteDesktopWindows.map((window) =>
        _notifyWindow(window, kWindowEventMcpRefreshControl,
            {'cancelled_request': cancelledRequest})));
  }

  Future<void> takeOver(String sessionId, String grantId) async {
    final input = _inputFor(sessionId);
    if (input == null || input.grantId != grantId) return;
    _controlRequests.remove(_connectionId(sessionId));
    await releaseHeld(sessionId);
    await _refreshControl();
  }

  Future<void> stop() async {
    _stopped = true;
    final cancelled = _controlRequests.values.map((r) => r.id).toList();
    _controlRequests.clear();
    _openFailures.clear();
    for (final job in _jobs.values) {
      job.stop('The MCP server has stopped.');
    }
    // Start every release before awaiting so all session queues are cancelled.
    try {
      await Future.wait(_input.keys.toList().map(_releaseConnection));
    } finally {
      await Future.wait(rustDeskWinManager.remoteDesktopWindows.map((id) =>
          _notifyWindow(
              id, kWindowEventMcpStop, {'cancelled_requests': cancelled})));
    }
  }

  @override
  Future<Map<String, dynamic>> connect(String peerId) async {
    peerId = peerId.replaceAll(RegExp(r'\s'), '');
    if (peerId.isEmpty) {
      throw McpToolException('Missing or invalid argument: peer_id');
    }
    final deadline = DateTime.now().add(_kCallBudget);
    var opening = _opening.pending(peerId);
    if (opening == null) {
      final failure = _openFailures.remove(peerId);
      if (failure != null) throw failure;
      for (final s in await listSessions()) {
        if (s['peer_id'] == peerId) return s;
      }
      // Listing sessions may have taken long enough for another call to
      // register its own opening; join that one instead of starting a second
      // approval flow. Nothing can interleave between this check and the
      // registration it guards, and only the operation that registered an
      // entry can remove it.
      opening = _opening.start(peerId, () => _openRecordingFailure(peerId));
    }
    final ({String sessionId, McpInputState input}) opened;
    try {
      opened = await opening.timeout(deadline.difference(DateTime.now()));
    } on McpToolException {
      _openFailures.remove(peerId);
      rethrow;
    } on TimeoutException {
      return {
        'peer_id': peerId,
        'ready': false,
        'state': 'opening',
        'next_step': 'The user has not answered the connection request yet, '
            'or the window is still opening. Call connect again with the '
            'same peer_id to keep waiting.',
      };
    }
    final sessionId = opened.sessionId;
    final input = opened.input;
    _checkGrant(sessionId, input);
    final settled = await _waitForSettled(
        sessionId, deadline.difference(DateTime.now()),
        input: input);
    _checkGrant(sessionId, input);
    return settled;
  }

  // Records the failure before any caller sees it, so a caller that receives
  // it directly can clear it again.
  Future<({String sessionId, McpInputState input})> _openRecordingFailure(
      String peerId) async {
    try {
      return await _open(peerId);
    } on McpToolException catch (e) {
      _openFailures[peerId] = e;
      rethrow;
    }
  }

  Future<({String sessionId, McpInputState input})> _open(String peerId) async {
    _checkRunning();
    // RustDesk rewrites `id/r` and `id@server` before it loads the peer's
    // settings, so the checks below would read another peer's. A brace would
    // garble the ID that the approval dialog shows.
    if (peerId.contains(RegExp(r'[@/\\{}]'))) {
      throw McpToolException('Use the plain RustDesk ID, without "/r" or '
          '"@server".');
    }
    if (mcpIsDirectAddress(peerId)) {
      throw McpToolException(mcpUnverifiedMessage);
    }
    // Automatic OS login may type the saved OS password when the session starts.
    if (bind.mainGetPeerOptionSync(id: peerId, key: 'auto-login').isNotEmpty) {
      throw McpToolException('Automatic OS login is set for $peerId, so the '
          'agent may not open it. Ask the user to connect it in RustDesk, '
          'then call request_control.');
    }
    final allowed = await approveConnect(peerId);
    if (allowed == null) {
      throw McpToolException('Connection approval timed out for $peerId.');
    }
    if (!allowed) {
      throw McpToolException('The user denied the connection to $peerId.');
    }
    // The human may have opened this peer while the prompt was up. That
    // session stays theirs; the next connect call returns it unchanged.
    final List<Map<String, dynamic>> open;
    try {
      open = await listSessions();
    } on McpWindowBusy {
      throw McpToolException('A RustDesk window is still opening. Call '
          'connect again.');
    }
    if (open.any((s) => s['peer_id'] == peerId)) {
      throw McpToolException('The user opened $peerId meanwhile. Call '
          'connect again to get that session.');
    }
    _checkRunning();
    final sessionId = Uuid().v4();
    await rustDeskWinManager
        .newRemoteDesktop(peerId, sessionId: sessionId)
        .timeout(_kSessionWaitTimeout, onTimeout: () => throw McpWindowBusy());
    final deadline = DateTime.now().add(_kSessionWaitTimeout);
    while (true) {
      _checkRunning();
      Iterable<Map<String, dynamic>> sessions = const [];
      try {
        sessions = (await listSessions()).where((s) => s['peer_id'] == peerId);
      } on McpWindowBusy {
        // The window is still starting; poll again.
      }
      if (!DateTime.now().isBefore(deadline)) {
        throw McpToolException(
            'Timed out waiting for the session window to open.');
      }
      if (sessions.any((s) => s['session_id'] == sessionId)) break;
      if (sessions.isNotEmpty) {
        throw McpToolException('The user opened $peerId meanwhile. Call '
            'connect again to get that session.');
      }
      await Future.delayed(const Duration(milliseconds: 250));
    }
    // A new tab can still be attached to an existing native connection.
    final input =
        await _requestControl(sessionId, _ControlApproval.newConnection);
    return (sessionId: sessionId, input: input);
  }

  @override
  Future<String> requestControl(String sessionId) async {
    final s = await _find(sessionId);
    if (s['state'] == 'unverified') {
      throw McpToolException(mcpUnverifiedMessage);
    }
    try {
      await _requestControl(sessionId, _ControlApproval.prompt);
      return 'Granted. The connection is now under agent control.';
    } on TimeoutException {
      return 'Not granted yet: the user has not answered the request in the '
          'RustDesk window. Call request_control again to keep waiting.';
    }
  }

  Future<McpInputState> _requestControl(
      String sessionId, _ControlApproval approval) async {
    _checkRunning();
    final connectionId = _connectionId(sessionId);
    var request = _controlRequests[connectionId];
    final current = _input[connectionId];
    if (approval == _ControlApproval.newConnection &&
        (request != null || current?.active == true)) {
      throw McpToolException('Control has already been requested for this '
          'connection. Call connect again to get its current state.');
    }
    if (request == null && _holds(sessionId, current)) return current!;
    if (request == null) {
      final id = Uuid().v4();
      request = (
        id: id,
        result: _grantControl(sessionId, connectionId, id, approval)
      );
      _controlRequests[connectionId] = request;
    }
    try {
      final input = await request.result.timeout(_kCallBudget);
      if (_controlRequests[connectionId]?.id == request.id) {
        _controlRequests.remove(connectionId);
      }
      if (input == null) {
        throw McpToolException('The user did not grant control.');
      }
      _checkGrant(sessionId, input);
      return input;
    } on TimeoutException {
      rethrow;
    } catch (_) {
      if (_controlRequests[connectionId]?.id == request.id) {
        _controlRequests.remove(connectionId);
      }
      rethrow;
    }
  }

  Future<McpInputState?> _grantControl(String sessionId, String connectionId,
      String grantId, _ControlApproval approval) async {
    void checkCurrent() {
      _checkRunning();
      if (_controlRequests[connectionId]?.id != grantId ||
          _connectionId(sessionId) != connectionId) {
        throw McpToolException('The control request was cancelled.');
      }
    }

    // Yield before checking the request so the caller can register it.
    await _releaseConnection(connectionId);
    checkCurrent();
    if (approval == _ControlApproval.prompt) {
      final granted = await _callWindow(
          kWindowEventMcpRequestControl,
          {'session_id': sessionId, 'request_id': grantId},
          _kControlRequestTimeout);
      checkCurrent();
      if (granted == null) {
        throw McpToolException('Control approval timed out.');
      }
      if (granted != true) return null;
    }
    await _find(sessionId);
    checkCurrent();
    final input = McpInputState(grantId);
    if (!bind.sessionTrySetAgentControl(
        sessionId: UuidValue(sessionId),
        connectionId: connectionId,
        grantId: input.grantId,
        initial: approval == _ControlApproval.newConnection)) {
      throw McpToolException('Control was not granted. Call connect again to '
          'get the current session, then use request_control.');
    }
    _input[connectionId] = input;
    try {
      await _refreshControl();
      _checkGrant(sessionId, input);
      return input;
    } catch (_) {
      await _releaseInput(connectionId, input);
      rethrow;
    }
  }

  Future<Map<String, dynamic>> _waitForSettled(
      String sessionId, Duration timeout,
      {McpInputState? input}) async {
    final deadline = DateTime.now().add(timeout);
    while (true) {
      Map<String, dynamic> s;
      try {
        s = await _find(sessionId);
      } on McpWindowBusy {
        if (!DateTime.now().isBefore(deadline)) rethrow;
        await Future.delayed(const Duration(milliseconds: 500));
        continue;
      }
      final state = s['state'] as String;
      // RustDesk has ended any agent control of an unverified connection.
      if (state == 'unverified') throw McpToolException(mcpUnverifiedMessage);
      if (input != null) _checkGrant(sessionId, input);
      if (state == 'error') {
        final reason = s['message'] ?? 'unknown error';
        throw McpToolException('Connection failed: $reason. ${s['next_step']}');
      }
      if (s['ready'] == true ||
          kMcpBlockedStates.contains(state) ||
          !DateTime.now().isBefore(deadline)) {
        return s;
      }
      await Future.delayed(const Duration(milliseconds: 500));
    }
  }

  @override
  Future<Map<String, dynamic>> getSession(String sessionId,
      {int waitMs = 0}) async {
    if (waitMs <= 0) return _find(sessionId);
    await _find(sessionId);
    return _waitForSettled(sessionId,
        Duration(milliseconds: waitMs.clamp(0, _kCallBudget.inMilliseconds)));
  }

  @override
  Future<String> releaseControl(String sessionId) async {
    await _find(sessionId);
    final cancelled = _controlRequests.remove(_connectionId(sessionId));
    await releaseHeld(sessionId);
    await _refreshControl(cancelledRequest: cancelled?.id);
    return 'Released. The human is in control; call request_control to '
        'continue.';
  }

  @override
  Future<McpImage> screenshot(String sessionId, {int display = 0}) async {
    final input = _inputFor(sessionId);
    if (input == null) throw McpToolException(mcpHumanControlMessage);
    _checkGrant(sessionId, input);
    Future<void> checkDisplay() async =>
        mcpCheckScreenshotDisplay(await _ready(sessionId), display);
    await checkDisplay();
    final previous = _lastScreenshot;
    final done = Completer<void>();
    _lastScreenshot = done.future;
    try {
      if (previous != null) {
        await previous;
        await checkDisplay();
      }
      _checkGrant(sessionId, input);
      final image = await _screenshot(sessionId, display);
      // The human may have taken over while the peer was capturing.
      _checkGrant(sessionId, input);
      return image;
    } finally {
      done.complete();
      if (_lastScreenshot == done.future) _lastScreenshot = null;
    }
  }

  Future<McpImage> _screenshot(String sessionId, int display) async {
    final sid = UuidValue(sessionId);
    // The result carries this id back, so a late result of an earlier
    // request is never taken for this one.
    final requestId = Uuid().v4();
    final file =
        File('${Directory.systemTemp.path}/rustdesk_mcp_$requestId.png');
    try {
      await bind.sessionTakeMcpScreenshot(
          sessionId: sid, display: display, requestId: requestId);
      final deadline = DateTime.now().add(_kScreenshotTimeout);
      while (DateTime.now().isBefore(deadline)) {
        final error = await bind.sessionSaveMcpScreenshot(
            sessionId: sid, requestId: requestId, path: file.path);
        if (error != null) {
          if (error.isNotEmpty) {
            throw McpToolException('Screenshot failed: $error');
          }
          return McpImage(await file.readAsBytes());
        }
        await Future.delayed(const Duration(milliseconds: 100));
      }
      throw McpToolException('Timed out waiting for the screenshot.');
    } finally {
      try {
        await file.delete();
      } catch (_) {}
    }
  }

  Future<void> _sendMouse(
      McpInputState input, UuidValue sid, Map<String, String> msg) async {
    _checkGrant(sid.toString(), input);
    await bind.sessionSendMcpMouse(
        sessionId: sid, grantId: input.grantId, msg: jsonEncode(msg));
  }

  /// Holds [modifiers] as real key presses around [body]. The remote side
  /// only keeps a modifier down for the single mouse-down event that carries
  /// it, so a click or wheel would otherwise lose it before it completes.
  Future<void> _holding(McpInputState input, UuidValue sid,
      List<String> modifiers, Future<void> Function() body) async {
    // The peer can apply a key event sent right behind the mouse events before
    // them, so give them time before a modifier is released or text follows.
    Future<void> settle() => Future.delayed(const Duration(milliseconds: 50));
    if (modifiers.isEmpty) {
      await body();
      return settle();
    }
    Future<void> key(String m, bool down) async =>
        _checkInputResult(await bind.sessionInputMcpKey(
          sessionId: sid,
          grantId: input.grantId,
          name: kMcpModifierKeyNames[m]!,
          down: down,
          press: false,
          alt: down && modifiers.contains('alt'),
          ctrl: down && modifiers.contains('ctrl'),
          shift: down && modifiers.contains('shift'),
          command: down && modifiers.contains('command'),
        ));
    try {
      for (final m in modifiers) {
        input.checkActive();
        await key(m, true);
      }
      await body();
      await settle();
    } finally {
      for (final m in modifiers.reversed) {
        await key(m, false);
      }
    }
  }

  @override
  Future<void> mouse(String sessionId, String action, int x, int y,
          {int display = 0,
          String button = 'left',
          int? toX,
          int? toY,
          List<String> modifiers = const []}) =>
      _serialized(sessionId, (input) async {
        final s = await _writable(sessionId);
        final sid = UuidValue(sessionId);
        final p = mcpRemotePoint(s, display, x, y);
        final end =
            action == 'drag' ? mcpRemotePoint(s, display, toX!, toY!) : null;
        return _holding(input, sid, modifiers, () async {
          input.checkActive();
          await _sendMouse(input, sid,
              mcpMouseMessage(x: p.x, y: p.y, modifiers: modifiers));
          if (action == 'move') return;
          final buttons = switch (action) {
            'right_click' => 'right',
            'middle_click' => 'wheel',
            'down' || 'up' || 'drag' => kMcpMouseButtons[button]!,
            _ => 'left',
          };
          Future<void> press(String type, ({int x, int y}) at) async {
            input.checkActive();
            await _sendMouse(
                input,
                sid,
                mcpMouseMessage(
                    type: type,
                    buttons: buttons,
                    x: at.x,
                    y: at.y,
                    modifiers: modifiers));
          }

          if (action == 'down' || action == 'up') {
            return press(action, p);
          }
          if (end != null) {
            await press('down', p);
            for (final point in mcpDragPath(p, end)) {
              await Future.delayed(const Duration(milliseconds: 20));
              input.checkActive();
              await _sendMouse(
                  input,
                  sid,
                  mcpMouseMessage(
                      x: point.x, y: point.y, modifiers: modifiers));
            }
            await press('up', end);
            return;
          }
          final times = action == 'double_click' ? 2 : 1;
          for (var i = 0; i < times; i++) {
            await press('down', p);
            await press('up', p);
          }
        });
      });

  @override
  Future<void> scroll(
          String sessionId, int x, int y, String direction, int amount,
          {int display = 0, List<String> modifiers = const []}) =>
      _serialized(sessionId, (input) async {
        final s = await _writable(sessionId);
        final sid = UuidValue(sessionId);
        final p = mcpRemotePoint(s, display, x, y);
        return _holding(input, sid, modifiers, () async {
          input.checkActive();
          await _sendMouse(input, sid,
              mcpMouseMessage(x: p.x, y: p.y, modifiers: modifiers));
          final step = mcpWheelStep(direction);
          for (var i = 0; i < amount.clamp(0, 50); i++) {
            input.checkActive();
            await _sendMouse(
                input,
                sid,
                mcpMouseMessage(
                    type: 'wheel', x: step.x, y: step.y, modifiers: modifiers));
          }
        });
      });

  @override
  Future<void> typeText(String sessionId, String text, {int delayMs = 0}) =>
      _serialized(sessionId, (input) async {
        final session = await _writable(sessionId);
        final sid = UuidValue(sessionId);
        final chunks = mcpTextChunks(text,
                delayed: delayMs > 0,
                batchUnicode: session['is_wayland'] == true)
            .toList();
        for (var i = 0; i < chunks.length; i++) {
          input.checkActive();
          if (chunks[i] == '\n') {
            // Unicode LF is not an Enter key on Windows.
            await _pressKey(input, sessionId, 'VK_RETURN', const [], 'press');
          } else {
            _checkInputResult(await bind.sessionInputMcpString(
                sessionId: sid, grantId: input.grantId, value: chunks[i]));
          }
          if (delayMs > 0 && i < chunks.length - 1) {
            await Future.delayed(Duration(milliseconds: delayMs));
          }
        }
      });

  @override
  Future<void> pasteText(String sessionId, String text, {bool paste = true}) =>
      _serialized(sessionId, (input) async {
        await _writable(sessionId);
        final sid = UuidValue(sessionId);
        input.checkActive();
        _checkInputResult(await bind.sessionSetMcpClipboard(
            sessionId: sid, grantId: input.grantId, value: text));
        if (!paste) return;
        // The peer sets its clipboard on another thread than the one that
        // injects keys, so a shortcut sent right away can paste the old text.
        await Future.delayed(const Duration(milliseconds: 300));
        final mac =
            await bind.sessionGetPlatform(sessionId: sid, isRemote: true) ==
                kPeerPlatformMacOS;
        await _pressKey(
            input, sessionId, 'VK_V', [mac ? 'command' : 'ctrl'], 'press');
      });

  @override
  Future<void> remoteAction(String sessionId, String action) =>
      _serialized(sessionId, (input) async {
        await _writable(sessionId);
        input.checkActive();
        _checkInputResult(await bind.sessionMcpRemoteAction(
            sessionId: UuidValue(sessionId),
            grantId: input.grantId,
            action: action));
      });

  @override
  Future<void> pressKey(String sessionId, String key, List<String> modifiers,
          {String action = 'press'}) =>
      _serialized(sessionId, (input) async {
        await _writable(sessionId);
        // A Linux peer turns a modifier key's press into a lone key up.
        if (action == 'press' && kMcpModifierKeys.contains(key)) {
          await _pressKey(input, sessionId, key, modifiers, 'down');
          return _pressKey(input, sessionId, key, modifiers, 'up');
        }
        return _pressKey(input, sessionId, key, modifiers, action);
      });

  void _checkInputResult(String error) {
    if (error.isNotEmpty) throw McpToolException(error);
  }

  Future<void> _pressKey(McpInputState input, String sessionId, String key,
      List<String> modifiers, String action) async {
    input.checkActive();
    _checkInputResult(await bind.sessionInputMcpKey(
      sessionId: UuidValue(sessionId),
      grantId: input.grantId,
      name: key,
      down: action == 'down',
      press: action == 'press',
      alt: modifiers.contains('alt'),
      ctrl: modifiers.contains('ctrl'),
      shift: modifiers.contains('shift'),
      command: modifiers.contains('command'),
    ));
  }

  @override
  Future<void> disconnect(String sessionId) async {
    final input = _inputFor(sessionId);
    if (input == null) throw McpToolException(mcpHumanControlMessage);
    final connectionId = _connectionId(sessionId);
    await _find(sessionId);
    _checkGrant(sessionId, input);
    _controlRequests.remove(connectionId);
    late Future<dynamic> closing;
    await input.release(() async {
      try {
        // Drain/cancel input before closing the last tab, but keep its grant
        // until the window has accepted the close.
        _clearHeld(connectionId, input, revoke: false);
        closing = _callWindow(kWindowEventMcpClose,
            {'session_id': sessionId, 'grant_id': input.grantId});
        // A window error belongs to disconnect, not to the cached input-release
        // result that takeover and shutdown also await. Rethrow it below.
        await closing.catchError((Object _) => null);
      } finally {
        _clearHeld(connectionId, input);
      }
    });
    final result = await closing;
    await _refreshControl();
    if (result is String) throw McpToolException(result);
    if (result != true) {
      throw McpToolException('Control changed or the session was closed.');
    }
  }

  final Map<String, McpCommandJob> _jobs = {};
  int _jobCount = 0;
  bool _askingCommand = false;

  @override
  Future<Map<String, dynamic>> runCommand(String sessionId, String command,
      {int timeoutMs = 0}) async {
    final deadline = DateTime.now().add(Duration(
        milliseconds: timeoutMs.clamp(0, _kCallBudget.inMilliseconds)));
    final s = await _writable(sessionId);
    final input = _inputFor(sessionId);
    if (input == null) throw McpToolException(mcpHumanControlMessage);
    final platform = await bind.sessionGetPlatform(
        sessionId: UuidValue(sessionId), isRemote: true);
    _checkGrant(sessionId, input);
    final peerId = s['peer_id'] as String;
    if (_askingCommand ||
        _jobs.values.any((job) => !job.finished && job.peerId == peerId)) {
      throw McpToolException('Another command is still waiting for approval or '
          'running. Wait for it or stop it with get_command_output.');
    }
    // Forget the oldest finished jobs, so the map does not grow for the
    // lifetime of the server.
    for (final id in _jobs.keys.toList()) {
      if (_jobs.length < 20) break;
      if (_jobs[id]!.finished) _jobs.remove(id);
    }
    final job = McpCommandJob(
        'j${++_jobCount}',
        UuidValue(sessionId),
        peerId,
        input.grantId,
        command,
        windows: platform == kPeerPlatformWindows);
    _jobs[job.id] = job;
    () async {
      try {
        _askingCommand = true;
        final allowed = await approveCommand(peerId, command, job.ended)
            .whenComplete(() => _askingCommand = false);
        if (allowed == null) {
          throw McpToolException('Command approval timed out.');
        }
        if (!allowed) throw McpToolException('The user denied the command.');
        _checkGrant(sessionId, input);
        job.start();
      } on McpToolException catch (e) {
        job.fail(e.message);
      } catch (e) {
        job.fail('$e');
      }
    }();
    await job.wait(deadline);
    return job.snapshot();
  }

  @override
  Future<Map<String, dynamic>> commandOutput(String jobId,
      {int waitMs = 0, bool stop = false}) async {
    final job = _jobs[jobId];
    if (job == null) throw McpToolException('Unknown job_id: $jobId');
    if (stop) {
      job.stop('Stopped.');
    } else {
      await job.wait(DateTime.now().add(Duration(
          milliseconds: waitMs.clamp(0, _kCallBudget.inMilliseconds))));
    }
    return job.snapshot();
  }
}
