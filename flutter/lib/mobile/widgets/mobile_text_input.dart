import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../utils/mobile_ime_input.dart';
import '../utils/mobile_floating_cursor.dart';

bool isMobileModifierKey(LogicalKeyboardKey key) =>
    key.keyId >= LogicalKeyboardKey.controlLeft.keyId &&
    key.keyId <= LogicalKeyboardKey.metaRight.keyId;

bool isKeypadEditingKey(LogicalKeyboardKey key) => const [
      LogicalKeyboardKey.numpad7,
      LogicalKeyboardKey.numpad1,
      LogicalKeyboardKey.numpad9,
      LogicalKeyboardKey.numpad3,
      LogicalKeyboardKey.numpad0,
      LogicalKeyboardKey.numpadDecimal,
    ].contains(key);

// Android predicts ordinary words. Keep arrows, Tab and Escape available
// for candidate selection, but let the remote editor handle these keys.
bool isMobileEditingCommand(LogicalKeyboardKey key) =>
    const [
      LogicalKeyboardKey.home,
      LogicalKeyboardKey.end,
      LogicalKeyboardKey.pageUp,
      LogicalKeyboardKey.pageDown,
      LogicalKeyboardKey.delete,
      LogicalKeyboardKey.insert,
    ].contains(key) ||
    (defaultTargetPlatform == TargetPlatform.android &&
        const [
          LogicalKeyboardKey.contextMenu,
          LogicalKeyboardKey.pause,
          LogicalKeyboardKey.scrollLock,
        ].contains(key)) ||
    (key.keyId >= LogicalKeyboardKey.f1.keyId &&
        key.keyId <= LogicalKeyboardKey.f12.keyId);

class MobileTextInputController extends ChangeNotifier {
  // Android IMEs also mark ordinary predictive English words as composing.
  final _ime = MobileImeInput(
      forwardComposing: defaultTargetPlatform == TargetPlatform.android);
  TextInputConnection? _connection;

  void resetContext() => notifyListeners();

  void prepareArrow(String key, {bool modified = false}) {
    final value = _ime.value;
    final caret = value.selection.extentOffset;
    final next = switch (key) {
      'VK_LEFT' => caret - 1,
      'VK_RIGHT' => caret + 1,
      _ => -1,
    };
    if (modified ||
        !_ime.composing ||
        !value.selection.isCollapsed ||
        next < MobileImeInput.boundary.length ||
        next > value.text.length ||
        !RegExp(r'^ [0-9]+$').hasMatch(value.text)) {
      clearHistory();
      return;
    }
    // SwiftKey composes digits. Mirror the toolbar move without ending that
    // composition. The toolbar itself sends the arrow to the remote editor.
    _ime.update([
      TextEditingDeltaNonTextUpdate(
          oldText: value.text,
          selection: TextSelection.collapsed(offset: next),
          composing: value.composing)
    ]);
    _connection?.setEditingState(_ime.value);
  }

  void clearHistory() {
    // Android restarts the IME anyway if the composing span changes. In that
    // case keep the new client ID so pending suggestions cannot cross the reset.
    if (kIsWeb ||
        defaultTargetPlatform != TargetPlatform.android ||
        _ime.composing) {
      resetContext();
      return;
    }
    if (_ime.value == MobileImeInput.initialValue) return;
    // Keep Gboard on the current number or symbol page.
    _ime.reset();
    if (_connection?.attached == true) _connection!.setEditingState(_ime.value);
  }

  void resetSentContext() {
    if (_ime.hasSentText) resetContext();
  }

  void _close() {
    _connection?.close();
    _connection = null;
  }
}

class MobileTextInput extends StatefulWidget {
  const MobileTextInput({
    super.key,
    required this.controller,
    required this.focusNode,
    this.validateText,
    required this.onSubmit,
    required this.onRemoteBackspace,
    this.onClose,
    required this.onError,
    this.onRemoteKey,
    this.onRemoteArrow,
    this.enabled = true,
    this.commandMode = false,
  });

  final MobileTextInputController controller;
  final FocusNode focusNode;
  final ValueChanged<String>? validateText;
  final Future<void> Function(String text, bool sendReturn) onSubmit;
  final Future<void> Function() onRemoteBackspace;
  final VoidCallback? onClose;
  final void Function(Object, StackTrace) onError;
  final KeyEventResult Function(KeyEvent)? onRemoteKey;
  final Future<void> Function(String key)? onRemoteArrow;
  final bool enabled;
  final bool commandMode;

  @override
  State<MobileTextInput> createState() => _MobileTextInputState();
}

class _MobileTextInputState extends State<MobileTextInput>
    with TextInputClient, DeltaTextInputClient, WidgetsBindingObserver {
  MobileImeInput get _ime => widget.controller._ime;
  final _commandKeys = <PhysicalKeyboardKey>{};
  final _floatingCursor = MobileFloatingCursor();
  TextInputConnection? get _connection => widget.controller._connection;

  @override
  TextEditingValue get currentTextEditingValue => _ime.value;

  @override
  AutofillScope? get currentAutofillScope => null;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.focusNode.addListener(_focusChanged);
    widget.controller.addListener(_reset);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (defaultTargetPlatform == TargetPlatform.iOS) _focusChanged();
  }

  @override
  void didUpdateWidget(MobileTextInput oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focusNode != widget.focusNode) {
      oldWidget.focusNode.removeListener(_focusChanged);
      widget.focusNode.addListener(_focusChanged);
    }
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_reset);
      oldWidget.controller._close();
      widget.controller.addListener(_reset);
    }
    if ((oldWidget.controller != widget.controller ||
            oldWidget.commandMode != widget.commandMode) &&
        widget.enabled &&
        widget.focusNode.hasFocus) {
      _reset();
    }
    if (oldWidget.enabled && !widget.enabled && widget.focusNode.hasFocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !widget.enabled) widget.onClose?.call();
      });
    }
    _focusChanged();
  }

  void _focusChanged() {
    // Retire pending iOS marked text during interruptions, but keep focus
    // so a system prompt does not dismiss the keyboard permanently.
    final state = WidgetsBinding.instance.lifecycleState;
    final interrupted = defaultTargetPlatform == TargetPlatform.iOS &&
        state != null &&
        state != AppLifecycleState.resumed;
    if (!widget.enabled || !widget.focusNode.hasFocus || interrupted) {
      widget.controller._close();
      _commandKeys.clear();
      _reset();
      return;
    }
    if (_connection?.attached == true) return;
    // The canvas may have sent key-down before focus moved to the IME.
    _commandKeys.addAll(HardwareKeyboard.instance.physicalKeysPressed);
    _reset();
    _attach();
  }

  void _attach({bool showKeyboard = true}) {
    widget.controller._connection = TextInput.attach(
      this,
      TextInputConfiguration(
        inputType: widget.commandMode
            ? TextInputType.visiblePassword
            : TextInputType.text,
        enableSuggestions: !widget.commandMode,
        inputAction: defaultTargetPlatform == TargetPlatform.iOS
            ? TextInputAction.newline
            : TextInputAction.done,
        enableDeltaModel: true,
        autocorrect: false,
        smartDashesType: SmartDashesType.disabled,
        smartQuotesType: SmartQuotesType.disabled,
      ),
    );
    _connection!.setEditingState(_ime.value);
    if (showKeyboard) _connection!.show();
  }

  void _reset() {
    _floatingCursor.reset();
    _ime.reset();
    if (_connection?.attached != true) return;
    // A new native client lets Flutter reject callbacks queued before reset.
    // Clearing the client first gives Gboard a null editor and hides the IME.
    // Web setClient disables DOM editing until show reactivates it.
    _attach(
        showKeyboard:
            kIsWeb || defaultTargetPlatform != TargetPlatform.android);
  }

  @override
  void updateEditingValue(TextEditingValue value) => _reportError(
      StateError('Expected an IME delta update'), StackTrace.current);

  @override
  void updateEditingValueWithDeltas(List<TextEditingDelta> deltas) =>
      _edit(deltas, fromPlatform: true);

  void _edit(List<TextEditingDelta> deltas, {bool fromPlatform = false}) {
    if (!widget.enabled || !widget.focusNode.hasFocus) return;
    final onError = _contextErrorHandler();
    try {
      final edit = _ime.update(deltas);
      // Reject the whole replacement before moving the caret or deleting text.
      if (edit.text.isNotEmpty) widget.validateText?.call(edit.text);
      if (edit.resetContext) {
        _reset();
      } else if (!fromPlatform || edit.syncPlatform) {
        _connection?.setEditingState(_ime.value);
      }
      final pending = <Future<void>>[
        ..._moveCursor(edit.moveBefore),
        for (var index = 0; index < edit.backspaces; index++)
          widget.onRemoteBackspace(),
        if (edit.text.isNotEmpty) widget.onSubmit(edit.text, false),
        ..._moveCursor(edit.moveAfter),
      ];
      unawaited(Future.wait(pending).then<void>((_) {}).catchError(onError));
    } catch (error, stack) {
      _reportError(error, stack);
    }
  }

  Iterable<Future<void>> _moveCursor(int steps) sync* {
    for (var index = 0; index < steps.abs(); index++) {
      yield _arrow(steps < 0 ? 'VK_LEFT' : 'VK_RIGHT');
    }
  }

  Future<void> _arrow(String key) =>
      widget.onRemoteArrow?.call(key) ??
      Future.error(StateError('Remote cursor input is unavailable'));

  void _reportError(Object error, StackTrace stack,
      {bool resetContext = true}) {
    if (!mounted) return;
    if (resetContext) _reset();
    widget.onError(error, stack);
  }

  void Function(Object, StackTrace) _contextErrorHandler() {
    // Reset attaches a new client; a previous send must not clear its input.
    final connection = _connection;
    return (error, stack) => _reportError(error, stack,
        resetContext: identical(connection, _connection));
  }

  void _return() {
    if (!widget.enabled) return;
    final sendReturn = !_ime.composing || _ime.forwardComposing;
    if (_ime.composing) _edit([_ime.commit()]);
    if (sendReturn) {
      final onError = _contextErrorHandler();
      unawaited(widget.onSubmit('', true).catchError(onError));
    }
    _reset();
  }

  @override
  void performAction(TextInputAction action) {
    switch (action) {
      case TextInputAction.newline:
        if (defaultTargetPlatform == TargetPlatform.iOS) _return();
        break;
      case TextInputAction.done:
      case TextInputAction.go:
      case TextInputAction.send:
      case TextInputAction.search:
        _return();
        break;
      default:
        break;
    }
  }

  KeyEventResult _keyEvent(FocusNode node, KeyEvent event) {
    if (!widget.enabled) return KeyEventResult.skipRemainingHandlers;
    final remote = widget.onRemoteKey;
    final modifier = isMobileModifierKey(event.logicalKey);
    final owned = event is KeyUpEvent && _commandKeys.remove(event.physicalKey);
    if (event is KeyUpEvent && (owned || modifier)) {
      final result = remote?.call(event);
      return owned
          ? result ?? KeyEventResult.handled
          : KeyEventResult.skipRemainingHandlers;
    }
    final keyboard = HardwareKeyboard.instance;
    final forwardDuringComposition = _ime.forwardComposing &&
        (modifier ||
            keyboard.isShiftPressed ||
            keyboard.isControlPressed ||
            keyboard.isMetaPressed ||
            keyboard.isAltPressed ||
            isMobileEditingCommand(event.logicalKey) ||
            isKeypadEditingKey(event.logicalKey));
    if ((!_ime.composing || forwardDuringComposition) &&
        remote != null &&
        event is! KeyUpEvent) {
      final result = remote(event);
      if (result == KeyEventResult.handled) {
        _commandKeys.add(event.physicalKey);
        return result;
      }
    }
    // Releasing a modifier must not turn a held shortcut into IME input.
    if (event is KeyRepeatEvent && _commandKeys.contains(event.physicalKey)) {
      return KeyEventResult.handled;
    }
    final android = defaultTargetPlatform == TargetPlatform.android;
    if (android && event.logicalKey == LogicalKeyboardKey.backspace) {
      if (event is! KeyUpEvent) _edit([_ime.backspace()]);
      return KeyEventResult.handled;
    }
    if (android &&
        (event.logicalKey == LogicalKeyboardKey.enter ||
            event.logicalKey == LogicalKeyboardKey.numpadEnter)) {
      if (event is! KeyUpEvent) _return();
      return KeyEventResult.handled;
    }
    return KeyEventResult.skipRemainingHandlers;
  }

  @override
  void connectionClosed() {
    if (_connection?.attached == true) {
      _connection?.connectionClosedReceived();
    }
    widget.controller._connection = null;
    _reset();
    widget.focusNode.unfocus();
    widget.onClose?.call();
  }

  @override
  void performPrivateCommand(String action, Map<String, dynamic> data) {}

  @override
  void updateFloatingCursor(RawFloatingCursorPoint point) {
    if (!widget.enabled || !widget.focusNode.hasFocus || _ime.composing) return;
    final onError = _contextErrorHandler();
    final pending = [
      for (final key in _floatingCursor.update(point)) _arrow(key)
    ];
    unawaited(Future.wait(pending).then<void>((_) {}).catchError(onError));
    if (point.state == FloatingCursorDragState.End) _reset();
  }

  @override
  void showAutocorrectionPromptRect(int start, int end) {}

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.focusNode.removeListener(_focusChanged);
    widget.controller.removeListener(_reset);
    widget.controller._close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Focus(
        focusNode: widget.focusNode,
        canRequestFocus: widget.enabled,
        onKeyEvent: _keyEvent,
        child: const SizedBox.shrink(),
      );
}
