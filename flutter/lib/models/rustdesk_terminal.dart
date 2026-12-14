import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:xterm/xterm.dart';

enum TerminalClipboardWritePermission { denied, unconfigured, allowed }

class RustDeskTerminal extends Terminal {
  RustDeskTerminal({
    super.maxLines,
    required TerminalClipboardWritePermission Function()
        clipboardWritePermission,
    required Future<bool> Function(String) onClipboardWrite,
    ValueChanged<String>? onClipboardWriteBlocked,
    ValueChanged<String>? onClipboardWriteSucceeded,
  })  : _clipboardWritePermission = clipboardWritePermission,
        _onClipboardWrite = onClipboardWrite,
        _onClipboardWriteBlocked = onClipboardWriteBlocked,
        _onClipboardWriteSucceeded = onClipboardWriteSucceeded {
    onPrivateOSC = _handlePrivateOsc;
  }

  static const _clipboardOscCode = '52';
  static const _systemClipboardSelection = 'c';
  // Match the terminal helper's existing payload safety ceiling.
  static const _maxClipboardWriteBytes = 16 * 1024 * 1024;
  static const _base64InputBytesPerBlock = 3;
  static const _base64EncodedCharsPerBlock = 4;
  static final _osc52Selection = RegExp(r'^[cpqs0-7]*$');
  final TerminalClipboardWritePermission Function() _clipboardWritePermission;
  final Future<bool> Function(String) _onClipboardWrite;
  final ValueChanged<String>? _onClipboardWriteBlocked;
  final ValueChanged<String>? _onClipboardWriteSucceeded;

  bool get isClipboardWriteAllowed =>
      _clipboardWritePermission() == TerminalClipboardWritePermission.allowed;

  void _handlePrivateOsc(String code, List<String> args) {
    if (code != _clipboardOscCode) return;
    if (args.length != 2 || !_osc52Selection.hasMatch(args.first)) {
      debugPrint('[RustDeskTerminal] Rejected malformed OSC 52 command');
      return;
    }
    if (args.last == '?') {
      debugPrint('[RustDeskTerminal] Rejected OSC 52 clipboard query');
      return;
    }
    final permission = _clipboardWritePermission();
    if (permission == TerminalClipboardWritePermission.denied) {
      debugPrint('[RustDeskTerminal] Rejected unauthorized OSC 52 write');
      return;
    }
    final selection = args.first;
    if (selection.isNotEmpty &&
        !selection.contains(_systemClipboardSelection)) {
      debugPrint('[RustDeskTerminal] Ignored unsupported OSC 52 selection');
      return;
    }
    if (selection.replaceAll(_systemClipboardSelection, '').isNotEmpty) {
      debugPrint('[RustDeskTerminal] Ignored unsupported OSC 52 selections');
    }
    final text = _decodeClipboardPayload(args.last);
    if (text == null) return;
    if (permission == TerminalClipboardWritePermission.unconfigured) {
      debugPrint('[RustDeskTerminal] Blocked OSC 52 write pending consent');
      _onClipboardWriteBlocked?.call(text);
      return;
    }
    unawaited(_writeClipboard(text));
  }

  Future<void> _writeClipboard(String text) async {
    final succeeded = await _onClipboardWrite(text);
    if (succeeded) {
      _onClipboardWriteSucceeded?.call(text);
      return;
    }
    debugPrint(
        '[RustDeskTerminal] OSC 52 clipboard write requires interaction');
    _onClipboardWriteBlocked?.call(text);
  }

  String? _decodeClipboardPayload(String payload) {
    if (payload.length > _maxBase64EncodedLength(_maxClipboardWriteBytes)) {
      debugPrint('[RustDeskTerminal] Rejected oversized OSC 52 payload');
      return null;
    }
    try {
      final bytes = base64.decode(payload);
      if (bytes.length > _maxClipboardWriteBytes) {
        debugPrint('[RustDeskTerminal] Rejected oversized OSC 52 payload');
        return null;
      }
      return utf8.decode(bytes);
    } on FormatException {
      debugPrint('[RustDeskTerminal] Rejected malformed OSC 52 payload');
      return null;
    }
  }

  static int _maxBase64EncodedLength(int maxBytes) =>
      ((maxBytes + _base64InputBytesPerBlock - 1) ~/
          _base64InputBytesPerBlock) *
      _base64EncodedCharsPerBlock;

  @override
  void eraseScrollbackOnly() {
    final scrollBack = buffer.scrollBack;
    if (scrollBack == 0) return;

    // Selection anchors require retained buffer lines to be reindexed.
    buffer.lines.remove(0, scrollBack);
  }

  // xterm forwards one IME commit more than once, so every committed string
  // reaches the remote shell once per forwarding. On Linux the GTK embedder
  // sends the full editing value again from the following `preedit-end` and
  // from the async reset that lands after the commit; typing 为什么 then
  // produces 为什么为什么为什么.
  //
  // The repeats come from a race inside the embedder, so they arrive within
  // about a millisecond of each other, while a person typing the same word
  // twice is seconds apart. Outside the Linux GTK embedder the value is
  // forwarded once, so the window never applies there.
  static const _repeatedCommitWindow = Duration(milliseconds: 50);
  String? _lastCommit;
  DateTime? _lastCommitAt;

  /// Drops the copy of the last commit that the Linux GTK embedder forwards
  /// again after a race with the reset, without touching a later commit of the
  /// same text. Everything outside the window is ordinary typing. [now] is
  /// only overridden by tests.
  @visibleForTesting
  bool isRepeatedCommit(String text, DateTime now) {
    final lastCommit = _lastCommit;
    final lastCommitAt = _lastCommitAt;
    final isLinux = defaultTargetPlatform == TargetPlatform.linux;
    final isRepeat = isLinux &&
        text.isNotEmpty &&
        text == lastCommit &&
        lastCommitAt != null &&
        !now.isBefore(lastCommitAt) &&
        now.difference(lastCommitAt) < _repeatedCommitWindow;
    if (isLinux && text.isNotEmpty) {
      _lastCommit = text;
      _lastCommitAt = now;
    } else {
      _lastCommit = null;
      _lastCommitAt = null;
    }
    return isRepeat;
  }

  @override
  void textInput(String text) {
    if (isRepeatedCommit(text, DateTime.now())) return;
    super.textInput(text);
  }
}
