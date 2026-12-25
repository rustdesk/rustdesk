import 'dart:convert';
import 'dart:math';

const int kMcpMaxCommandChars = 8000;

/// Output kept for a command between two reads. Older output is dropped.
const int kMcpMaxCommandOutput = 64 * 1024;

/// Control and invisible characters, a lone carriage return, and characters
/// that change the direction of text. With them the prompt could show another
/// command than the one that runs.
final mcpHiddenChars = RegExp(
    r'\r(?!\n)|[\x00-\x08\x0B\x0C\x0E-\x1F\x7F-\x9F\u00AD\u061C\u200B-\u200F'
    r'\u2028-\u202E\u2060-\u206F\uFEFF]');

const String _kMarker = 'RDMCP_';

// One line, so PSReadLine cannot run part of a multi-line command early.
// `{S}` is the command as base64 UTF-8, `{N}` the marker nonce and `{E}`
// [_kPowerShellChild] encoded for -EncodedCommand. The command runs in a
// child PowerShell, so an `exit` in it ends only the child and its code is
// reported: the Windows terminal does not tell when the shell itself exits.
// -NonInteractive makes a prompt fail instead of waiting for input that never
// comes. The ESC \ before the end marker ends an escape sequence that the
// command left open and that would hide the marker.
const String _kPowerShell = r"""$__n='{N}';"RDMCP_${__n}_B";"""
    r"""$env:RDMCP_S=[Text.Encoding]::UTF8.GetString("""
    r"""[Convert]::FromBase64String('{S}'));"""
    r"""& (Get-Process -Id $PID).Path -NoProfile -NonInteractive"""
    r""" -EncodedCommand {E};$__c=$LASTEXITCODE;"""
    r""""$([char]27)\RDMCP_${__n}_E${__c}_";exit $__c""";

// Runs the command from RDMCP_S, which it removes so that programs the command
// starts do not inherit it. The child is new, so $Error holds only what the
// command wrote: an error makes the exit code 1 unless a native command or
// `exit` set its own.
const String _kPowerShellChild = r"""$__s=$env:RDMCP_S;"""
    r"""Remove-Item Env:RDMCP_S;$global:LASTEXITCODE=0;$__ok=$true;"""
    r"""try{& ([ScriptBlock]::Create($__s));$__ok=$?}"""
    r"""catch{$_|Out-String|Write-Host;$__ok=$false};"""
    r"""exit $(if($global:LASTEXITCODE){$global:LASTEXITCODE}"""
    r"""elseif($__ok -and !$Error.Count){0}else{1})""";

// -EncodedCommand takes base64 of UTF-16LE.
String _utf16Base64(String text) {
  final bytes = <int>[];
  for (final unit in text.codeUnits) {
    bytes
      ..add(unit & 0xff)
      ..add(unit >> 8);
  }
  return base64Encode(bytes);
}

final String _kPowerShellChildEncoded = _utf16Base64(_kPowerShellChild);

// The leading spaces keep the line out of shell history where that is set up.
// They are several because zsh without a startup file first asks a question,
// which takes one. The command is not part of the line: macOS drops characters
// of a long line. After the ready marker dd reads the {L} bytes of
// [mcpCommandText] from the terminal. The subshell keeps an `exit` or `exec` in
// the command from ending the shell that prints the end marker, and `set +e`
// undoes a `set -e` of a startup file, which would end it as well.
const String _kPosix = r"""    set +e; __n={N}; stty -echo -icanon min 1 time 0; """
    r"""printf 'RDMCP_%s_R\n' "$__n"; """
    r"""__s=$(printf '%b' "$(dd bs=1 count={L} 2>/dev/null)"); """
    r"""stty echo icanon; printf 'RDMCP_%s_B\n' "$__n"; """
    r"""(eval "$__s") </dev/null; __c=$?; """
    r"""printf '\033\\RDMCP_%s_E%s_\n' "$__n" "$__c"; exit $__c""";

/// [command] as macOS and Linux get it once [McpCommandOutput.ready]: on one
/// line, with the escapes of `printf %b`.
String mcpCommandText(String command) => command
    .replaceAll(RegExp(r'\r\n?'), '\n')
    .replaceAll(r'\', r'\\')
    .replaceAll('\t', r'\t')
    .replaceAll('\n', r'\n');

/// The terminal input that runs [command] and prints markers around its
/// output. The markers are built from a variable at run time, so the echo of
/// this input never contains them. The shell then exits with the command's
/// exit code.
String mcpWrapCommand(String command, String nonce, {required bool windows}) {
  if (windows) {
    final script = base64Encode(utf8.encode(command));
    final line = _kPowerShell
        .replaceFirst('{N}', nonce)
        .replaceFirst('{S}', script)
        .replaceFirst('{E}', _kPowerShellChildEncoded);
    return '$line\r';
  }
  final line = _kPosix
      .replaceFirst('{N}', nonce)
      .replaceFirst('{L}', '${utf8.encode(mcpCommandText(command)).length}');
  return '$line\r';
}

// The last alternative is a two-character sequence. It leaves out the
// introducers of the longer ones, so an unfinished one is not taken for it.
// A string that the next escape character cuts off ends there.
final _ansi = RegExp(r'\x1B(?:\[([0-?]*)[ -/]*([@-~])'
    r'|\][^\x07\x1B]*(?:\x07|\x1B\\|(?=\x1B)|$)'
    r'|[PX^_][^\x1B]*(?:\x1B\\|(?=\x1B)|$)|[()*+].'
    r'|[0-OQ-WYZ\\`-~])');
// The start of a sequence that the next chunk may complete.
final _unfinished = RegExp(r'\x1B(?:\[[0-?]*[ -/]*'
    r'|\][^\x07\x1B]*\x1B?|[PX^_][^\x1B]*\x1B?|[()*+])?$');
final _controls = RegExp(r'[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]');

/// Removes terminal escape sequences. Cursor positioning becomes a line
/// break and cursor-forward becomes spaces, which is how ConPTY writes them.
String mcpStripAnsi(String text) => text.replaceAllMapped(_ansi, (m) {
      switch (m[2]) {
        case 'C':
          return ' ' * (int.tryParse(m[1] ?? '') ?? 1).clamp(1, 1000);
        case 'H':
        case 'f':
          return '\n';
      }
      return '';
    }).replaceAll(_controls, '');

/// Applies carriage returns the way a terminal shows them: the text after the
/// last one on a line replaces the line.
String mcpTerminalText(String text) => text
    .replaceAll('\r\n', '\n')
    .split('\n')
    .map((line) =>
        line.split('\r').lastWhere((s) => s.isNotEmpty, orElse: () => ''))
    .join('\n');

/// Collects a command's output from the terminal stream, between the markers
/// [mcpWrapCommand] prints.
class McpCommandOutput {
  McpCommandOutput(this.nonce, {this.maxChars = kMcpMaxCommandOutput});

  final String nonce;
  final int maxChars;
  final _decoded = StringBuffer();
  late final _utf8 = const Utf8Decoder(allowMalformed: true)
      .startChunkedConversion(StringConversionSink.fromStringSink(_decoded));
  String _escape = '';
  String _before = '';
  String _body = '';
  bool _ready = false;
  bool _started = false;
  bool _lead = true;
  bool _truncated = false;
  int? _exitCode;

  /// The code the end marker reported, once it has arrived.
  int? get exitCode => _exitCode;
  bool get started => _started;

  /// Whether a POSIX shell waits for [mcpCommandText].
  bool get ready => _ready;

  String get _begin => '$_kMarker${nonce}_B';
  String get _end => '$_kMarker${nonce}_E';

  /// Adds terminal data, which can end in the middle of a character.
  void addBytes(List<int> data) {
    _utf8.add(data);
    final text = _decoded.toString();
    _decoded.clear();
    add(text);
  }

  void add(String chunk) {
    if (_exitCode != null) return;
    var text = _escape + chunk;
    _escape = '';
    // Keep a sequence split across chunks for the next one.
    final split = _unfinished.firstMatch(text)?.start;
    if (split != null) {
      _escape = text.substring(split);
      text = text.substring(0, split);
      // The content of a long one is dropped either way.
      if (_escape.length > 256) {
        _escape = _escape.substring(0, 2) +
            (_escape.endsWith('\x1B') ? '\x1B' : '');
      }
    }
    text = mcpStripAnsi(text);
    if (!_started) {
      _before += text;
      _ready |= _before.contains('$_kMarker${nonce}_R');
      final i = _before.indexOf(_begin);
      if (i < 0) {
        if (_before.length > 4096) {
          _before = _before.substring(_before.length - 4096);
        }
        return;
      }
      _started = true;
      text = _before.substring(i + _begin.length);
      _before = '';
    }
    _body += text;
    // The rest of the line of the begin marker.
    if (_lead && _body.contains('\n')) {
      _body = _body.substring(_body.indexOf('\n') + 1);
      _lead = false;
    }
    final end =
        RegExp('${RegExp.escape(_end)}(-?\\d{1,10})_').firstMatch(_body);
    if (end != null) {
      _exitCode = int.parse(end[1]!);
      _body = _body.substring(0, end.start);
    }
    if (_body.length > maxChars) {
      _body = _body.substring(_body.length - maxChars);
      _truncated = true;
    }
  }

  /// Returns the output not read yet. Text that may be the start of the end
  /// marker is held back until it is complete. If the command never started,
  /// a [finished] stream returns what the shell printed instead.
  ({String text, bool truncated}) take({bool finished = false}) {
    if (!_started) {
      final text = finished ? _before : '';
      if (finished) _before = '';
      return (text: mcpTerminalText(text).trim(), truncated: false);
    }
    final keep = _exitCode != null || finished
        ? 0
        : _lead
            ? _body.length
            : _heldBack();
    final text = _body.substring(0, _body.length - keep);
    _body = _body.substring(_body.length - keep);
    final truncated = _truncated;
    _truncated = false;
    return (text: mcpTerminalText(text), truncated: truncated);
  }

  int _heldBack() {
    final i = _body.lastIndexOf(_end);
    if (i >= 0) return _body.length - i;
    for (var n = min(_end.length - 1, _body.length); n > 0; n--) {
      if (_body.endsWith(_end.substring(0, n))) return n;
    }
    return 0;
  }
}
