import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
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
  // sends the full editing value: the reset that follows the insertion is a
  // platform message, so values queued for the same commit arrive after it and
  // are inserted again; typing 为什么 then produces 为什么为什么为什么.
  //
  // A copy arrives within about a millisecond of the one before it and no key
  // press happened since. Both are needed: key auto-repeat re-sends the same
  // character every ~30 ms, and a user repeating a word is seconds away. The
  // key evidence must come from the real key event, because xterm synthesizes a
  // `keyInput` call for every single character it inserts.
  static const _repeatedCommitWindow = Duration(milliseconds: 50);
  String? _lastCommit;
  DateTime? _lastCommitAt;
  bool _keySinceCommit = false;

  /// Called from the keyboard handler for a key event the platform delivered,
  /// which is what separates a new commit from a copy of the previous one. Auto
  /// repeat arrives as [KeyRepeatEvent], not [KeyDownEvent].
  void noteKeyEvent(KeyEvent event) {
    if (event is KeyDownEvent || event is KeyRepeatEvent) {
      _keySinceCommit = true;
    }
  }

  @override
  void textInput(String text) {
    final now = DateTime.now();
    final isLinux =
        defaultTargetPlatform == TargetPlatform.linux && !kIsWeb;
    final isCommit = isLinux && text.isNotEmpty;
    final lastCommitAt = _lastCommitAt;
    final isRepeat = isCommit &&
        text == _lastCommit &&
        !_keySinceCommit &&
        lastCommitAt != null &&
        !now.isBefore(lastCommitAt) &&
        now.difference(lastCommitAt) < _repeatedCommitWindow;
    _lastCommit = isCommit ? text : null;
    _lastCommitAt = isCommit ? now : null;
    _keySinceCommit = false;
    if (isRepeat) return;
    super.textInput(text);
  }

  /// Paste is not a commit, so it must reach the shell every time: xterm routes
  /// a paste through [textInput] when bracketed paste is off, and two identical
  /// pastes can follow each other without a key press in between.
  @override
  void paste(String text) {
    _lastCommit = null;
    _lastCommitAt = null;
    _keySinceCommit = false;
    super.paste(text);
  }
}
