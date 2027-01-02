import 'package:flutter/foundation.dart';

/// Whether the MCP server may reach this window: it was on when the window
/// opened, or it has called the window since and has not stopped. Otherwise
/// nothing of MCP runs in the window's sessions.
final mcpWindowActive = ValueNotifier(false);

/// OK of an MCP prompt does nothing this long after the prompt came up: a click
/// that was meant for the program it now covers must not approve it.
const Duration mcpApprovalDelay = Duration(seconds: 1);

const String mcpHumanControlMessage =
    'This session is under human control. Call request_control and wait for '
    'the user to approve first.';

const String mcpUnverifiedMessage =
    'The connection to this peer is not verified end to end (for example a '
    'direct IP address, or a server without a key), so the agent may not use '
    'it. Connect through an ID server with a key.';

/// Whether [evt] reports a connection that RustDesk did not verify. A command
/// uses a connection of its own, which has to be verified like its session.
bool mcpIsUnverifiedConnection(Map<String, dynamic> evt) =>
    evt['name'] == 'connection_ready' && evt['secure'] != 'true';

final List<RegExp> _kMcpDirectAddress = [
  RegExp(
      r'^(?:25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)\.(?:25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)\.(?:25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)\.(?:25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)(:\d+)?$'),
  RegExp(
      r'^((([a-fA-F0-9]{1,4}:{1,2})+[a-fA-F0-9]{1,4})|(\[([a-fA-F0-9]{1,4}:{1,2})+[a-fA-F0-9]{1,4}\]:\d+))$'),
  RegExp(
      r'^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z][a-z-]{0,61}[a-z]:\d{1,5}$',
      caseSensitive: false),
];

/// Ids RustDesk dials directly instead of through the ID server, as
/// `is_direct_ip_access` in src/common.rs decides.
bool mcpIsDirectAddress(String id) =>
    _kMcpDirectAddress.any((r) => r.hasMatch(id));

const String mcpInputDisabledMessage =
    'Input does not reach this peer: the session is in View Mode, or the '
    'remote side has turned off keyboard and mouse control. Ask the user to '
    'change that in the RustDesk window.';

const String mcpNotReadyMessage =
    'The session is not ready yet: it is still connecting or waiting for '
    'authentication. Check the RustDesk window, then call list_sessions and '
    'retry once `ready` is true.';

/// At most one in-flight operation per key.
///
/// A call that arrives while an operation is pending joins it instead of
/// starting a second one, and the entry is only removed by the operation that
/// created it, so a late completion cannot drop a newer one.
class McpSingleFlight<T> {
  final Map<String, Future<T>> _pending = {};

  /// The pending operation for [key], or null when there is none.
  Future<T>? pending(String key) => _pending[key];

  /// Joins the pending operation for [key], or starts [open] when there is
  /// none. [open] runs synchronously up to its first await, so two callers
  /// cannot both observe an empty slot.
  Future<T> start(String key, Future<T> Function() open) {
    final pending = _pending[key];
    if (pending != null) return pending;
    final created = open();
    _pending[key] = created;
    created.whenComplete(() {
      if (identical(_pending[key], created)) _pending.remove(key);
    }).ignore();
    return created;
  }
}

Map<String, String> mcpMouseMessage({
  String type = '',
  String buttons = '',
  required int x,
  required int y,
  List<String> modifiers = const [],
}) =>
    {
      'type': type,
      'buttons': buttons,
      'x': '$x',
      'y': '$y',
      for (final m in modifiers) m: 'true',
    };

/// One wheel notch toward [direction]. Positive y scrolls up and positive x
/// scrolls left, as the remote window sends them.
({int x, int y}) mcpWheelStep(String direction) => switch (direction) {
      'up' => (x: 0, y: 1),
      'down' => (x: 0, y: -1),
      'left' => (x: 1, y: 0),
      _ => (x: -1, y: 0),
    };

List<({int x, int y})> mcpDragPath(({int x, int y}) from, ({int x, int y}) to,
        {int steps = 10}) =>
    [
      for (var i = 1; i <= steps; i++)
        (
          x: from.x + (to.x - from.x) * i ~/ steps,
          y: from.y + (to.y - from.y) * i ~/ steps,
        )
    ];

final Set<String> kMcpKeyNames = {
  for (final c in 'ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789'.split('')) 'VK_$c',
  for (var i = 1; i <= 12; i++) 'VK_F$i',
  for (var i = 0; i <= 9; i++) 'VK_NUMPAD$i',
  ...('VK_COMMA VK_SLASH VK_SEMICOLON VK_QUOTE VK_LBRACKET VK_RBRACKET '
          'VK_BACKSLASH VK_MINUS VK_PLUS VK_DIVIDE VK_MULTIPLY VK_SUBTRACT '
          'VK_ADD VK_DECIMAL VK_ENTER VK_CANCEL VK_BACK VK_TAB VK_CLEAR '
          'VK_RETURN VK_SHIFT VK_CONTROL VK_MENU VK_PAUSE VK_CAPITAL VK_KANA '
          'VK_HANGUL VK_JUNJA VK_FINAL VK_HANJA VK_KANJI VK_ESCAPE VK_CONVERT '
          'VK_SPACE VK_PRIOR VK_NEXT VK_END VK_HOME VK_LEFT VK_UP VK_RIGHT '
          'VK_DOWN VK_SELECT VK_PRINT VK_EXECUTE VK_SNAPSHOT VK_SCROLL '
          'VK_INSERT VK_DELETE VK_HELP VK_SLEEP VK_SEPARATOR Meta')
      .split(' '),
};

String mcpKeyName(String key) =>
    const {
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
    }[key] ??
    key;

bool isValidMcpKey(String key) => key.length == 1 || kMcpKeyNames.contains(key);

({int width, int height})? pngSize(List<int> bytes) {
  const signature = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];
  if (bytes.length < 24) return null;
  for (var i = 0; i < signature.length; i++) {
    if (bytes[i] != signature[i]) return null;
  }
  int be32(int o) =>
      (bytes[o] << 24) |
      (bytes[o + 1] << 16) |
      (bytes[o + 2] << 8) |
      bytes[o + 3];
  return (width: be32(16), height: be32(20));
}

const Set<String> kMcpBlockedStates = {
  'needs_password',
  'wrong_password',
  'needs_2fa',
  'error',
  'unverified',
};

typedef McpConnectionStatus = ({String state, String? message});

McpConnectionStatus? mcpConnectionDialog(Map<String, dynamic> evt) {
  switch (evt['type']) {
    case 'restarting':
    case 'restarting-show':
      return (state: 'connecting', message: null);
    case 'input-password':
      return (state: 'needs_password', message: null);
    case 're-input-password':
      return (state: 'wrong_password', message: null);
    case 'input-2fa':
      // LOGIN_MSG_2FA_WRONG in src/client.rs.
      return (
        state: 'needs_2fa',
        message:
            evt['title'] == 'Wrong 2FA Code' ? 'The 2FA code was rejected.' : null
      );
    case 'wait-remote-accept-nook':
      return (state: 'waiting_for_remote_accept', message: null);
  }
  if (evt['type'] == 'error' || evt['title'] == 'Connection Error') {
    return (state: 'error', message: evt['text']?.toString());
  }
  return null;
}

String? mcpNextStep(String state) {
  switch (state) {
    case 'needs_password':
      return 'Ask the user to type the password in the RustDesk window. When '
          'they have, call get_session.';
    case 'wrong_password':
      return 'The password was rejected. Ask the user to type the correct '
          'password in the RustDesk window. When they have, call get_session.';
    case 'needs_2fa':
      return 'Ask the user to enter the two-factor code in the RustDesk '
          'window. When they have, call get_session.';
    case 'unverified':
      return 'The agent may not use this session; it stays open for the user.';
    case 'error':
      return 'The connection failed. The user can retry or close it in the '
          'RustDesk window; call get_session to see the result.';
    case 'waiting_for_remote_accept':
      return 'Waiting for the person at the remote computer to accept the '
          'request. Ask them to accept it, then call get_session with wait_ms.';
    case 'connecting':
      return 'Still connecting. Call get_session with wait_ms to wait longer.';
  }
  return null;
}

/// Text runs and Enter markers, or one normalized Wayland Unicode batch.
Iterable<String> mcpTextChunks(String text,
    {required bool delayed, bool batchUnicode = false}) sync* {
  if (batchUnicode && text.runes.any((c) => c > 0x7f)) {
    // Wayland peers paste Unicode through one shared clipboard. A later text
    // chunk can replace it before the application reads the preceding paste.
    yield text.replaceAll(RegExp(r'\r\n|\r'), '\n');
    return;
  }
  final lines = text.split(RegExp(r'\r\n|\r|\n'));
  for (var i = 0; i < lines.length; i++) {
    if (i > 0) yield '\n';
    if (delayed) {
      yield* lines[i].runes.map(String.fromCharCode);
    } else if (lines[i].isNotEmpty) {
      yield lines[i];
    }
  }
}
