import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/generated_bridge.dart'
    if (dart.library.html) 'package:flutter_hbb/web/bridge.dart';
import 'package:uuid/uuid.dart';

import 'mcp_command.dart';
import 'mcp_dispatcher.dart';
import 'mcp_utils.dart';

// Clear of the ids a terminal window numbers its tabs with, should the human
// open one on this connection while the command runs.
const int _kTerminalId = 1000;
const Duration _kOpenTimeout = Duration(seconds: 60);
const Duration _kControlCheckInterval = Duration(milliseconds: 500);

/// One `run_command` call. It runs in a terminal connection of its own,
/// which the native side opens with the remote session's login, and ends
/// when the shell exits.
class McpCommandJob {
  McpCommandJob(
      this.id, this.sessionId, this.peerId, this.grantId, this.command,
      {required this.windows})
      : output = McpCommandOutput(
            Random.secure().nextInt(1 << 32).toRadixString(16).padLeft(8, '0')) {
    // Control can also end in the native code, e.g. when the human closes the
    // session, which reports nothing here.
    _controlTimer =
        Timer.periodic(_kControlCheckInterval, (_) => _checkControl());
  }

  final String id;
  final UuidValue sessionId;
  final String peerId;

  /// The agent control the command belongs to. The command ends with it.
  final String grantId;
  final String command;
  final bool windows;
  final McpCommandOutput output;

  /// `waiting_for_approval`, `connecting`, `running`, `done`, `failed` or
  /// `stopped`.
  String state = 'waiting_for_approval';
  String? message;
  int? exitCode;

  final _done = Completer<void>();
  UuidValue? _terminal;
  StreamSubscription<EventToUI>? _events;
  Timer? _openTimer;
  late final Timer _controlTimer;
  bool _opening = false;
  bool _sent = false;

  bool get finished => _done.isCompleted;
  Future<void> get ended => _done.future;

  /// Opens the terminal connection with the login of the session [sessionId].
  void start() {
    if (finished) return;
    final terminal = Uuid().v4obj();
    final error = bind.sessionAddMcpTerminal(
        sessionId: sessionId,
        grantId: grantId,
        terminalSessionId: terminal);
    if (error.isNotEmpty) throw McpToolException(error);
    _terminal = terminal;
    state = 'connecting';
    _openTimer = Timer(_kOpenTimeout, () {
      _finish(
          'failed',
          state == 'running'
              ? 'The login shell did not take the command. It has to be a '
                  'POSIX shell, such as bash or zsh.'
              : 'The peer did not open a terminal. It may have the terminal '
                  'disabled, or the connection could not be made.');
    });
    _events = bind.sessionStart(sessionId: terminal, id: peerId).listen(
        _onEvent,
        onError: (e) =>
            _finish('failed', 'The terminal connection failed: $e'),
        onDone: () => _finish('failed', 'The terminal connection closed.'));
  }

  bool _checkControl() {
    if (bind.sessionGetAgentControl(sessionId: sessionId) == grantId) {
      return true;
    }
    stop('Agent control ended, so the command was stopped.');
    return false;
  }

  void fail(String reason) => _finish('failed', reason);

  void stop(String reason) => _finish('stopped', reason);

  /// Waits until the job ends or [deadline] passes.
  Future<void> wait(DateTime deadline) async {
    final left = deadline.difference(DateTime.now());
    if (finished || left <= Duration.zero) return;
    try {
      await _done.future.timeout(left);
    } on TimeoutException {
      // Still running; the caller reports its state.
    }
  }

  /// The job's state and the output produced since the previous snapshot.
  Map<String, dynamic> snapshot() {
    final out = output.take(finished: finished);
    return {
      'job_id': id,
      'state': state,
      if (exitCode != null) 'exit_code': exitCode,
      'output': out.text,
      if (out.truncated) 'truncated': true,
      if (message != null) 'message': message,
    };
  }

  void _onEvent(EventToUI message) {
    if (finished || message is! EventToUI_Event) return;
    if (message.field0 == 'close') {
      _finish('failed', 'The terminal connection closed.');
      return;
    }
    final Map<String, dynamic> evt;
    try {
      evt = jsonDecode(message.field0) as Map<String, dynamic>;
    } catch (_) {
      return;
    }
    if (mcpIsUnverifiedConnection(evt)) {
      _finish('failed', mcpUnverifiedMessage);
      return;
    }
    switch (evt['name']) {
      case 'msgbox':
        final status = mcpConnectionDialog(evt);
        switch (status?.state) {
          case 'needs_password':
          case 'wrong_password':
          case 'needs_2fa':
            _finish(
                'failed',
                'The terminal connection was asked for credentials. It reuses '
                    'the login of the remote session, which is not possible '
                    'when that session was accepted on the remote side.');
          case 'error':
            _finish(
                'failed',
                'The terminal connection failed: '
                    '${status?.message ?? 'unknown error'}.');
          case 'waiting_for_remote_accept':
            this.message = 'Waiting for the person at the remote computer to '
                'accept the terminal connection.';
        }
      case 'peer_info':
        if (_opening) return;
        _opening = true;
        bind
            .sessionOpenTerminal(
                sessionId: _terminal!,
                terminalId: _kTerminalId,
                rows: 50,
                cols: 250)
            .catchError(
                (e) => _finish('failed', 'Could not open a terminal: $e'));
      case 'terminal_response':
        // The peer sends errors without a terminal id.
        if (evt['type'] == 'error') {
          _finish('failed', 'The terminal failed: ${evt['message']}');
        } else if (evt['terminal_id'] == _kTerminalId) {
          _onTerminal(evt);
        }
    }
  }

  void _onTerminal(Map<String, dynamic> evt) {
    switch (evt['type']) {
      case 'opened':
        if (evt['success'] != true) {
          _finish('failed', 'Could not open a terminal: ${evt['message']}');
          return;
        }
        if (state == 'running' || !_checkControl()) return;
        state = 'running';
        message = null;
        if (windows) _openTimer?.cancel();
        _send(mcpWrapCommand(command, output.nonce, windows: windows));
      case 'data':
        final data = evt['data'];
        if (data is! String) return;
        try {
          output.add(utf8.decode(base64Decode(data), allowMalformed: true));
        } on FormatException {
          return;
        }
        if (output.ready && !_sent) {
          _sent = true;
          _openTimer?.cancel();
          if (_checkControl()) _send(mcpCommandText(command));
        }
        if (output.exitCode != null) {
          exitCode = output.exitCode;
          _finish('done', null);
        }
      case 'closed':
        final code = evt['exit_code'];
        exitCode = output.exitCode ?? (code is int ? code : null);
        if (output.started) {
          _finish(
              'done',
              'The shell exited before the command finished; the exit code '
                  'may be wrong.');
        } else {
          _finish('failed', 'The shell exited before running the command.');
        }
    }
  }

  void _send(String data) => bind
      .sessionSendTerminalInput(
          sessionId: _terminal!, terminalId: _kTerminalId, data: data)
      .catchError((e) => _finish('failed', 'Could not send the command: $e'));

  void _finish(String state, String? reason) {
    if (finished) return;
    this.state = state;
    if (reason != null) message = reason;
    _openTimer?.cancel();
    _controlTimer.cancel();
    _done.complete();
    _events?.cancel();
    final terminal = _terminal;
    if (terminal == null) return;
    () async {
      try {
        // A shell that is still running is ended with the connection too, but
        // closing it first does not depend on the peer's service cleanup.
        try {
          if (state != 'done') {
            await bind.sessionCloseTerminal(
                sessionId: terminal, terminalId: _kTerminalId);
          }
        } finally {
          await bind.sessionClose(sessionId: terminal);
        }
      } catch (e) {
        debugPrint('Failed to close the MCP terminal connection: $e');
      }
    }();
  }
}
