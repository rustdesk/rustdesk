import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'dart:ui' as ui;

import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_hbb/main.dart';
import 'package:flutter_hbb/utils/multi_window_manager.dart';
import 'package:get/get.dart';

import '../../models/model.dart';
import '../../models/platform_model.dart';
import '../../models/shortcut_model.dart';
import '../../models/state_model.dart';
import '../common/widgets/keyboard_shortcuts/shortcut_utils.dart';
import 'input_modifier_utils.dart';
import 'local_flutter_shortcuts.dart';
import 'wheel_page_scroll.dart';
import 'relative_mouse_model.dart';
import 'wheel_notch_accumulator.dart';
import '../common.dart';
import '../consts.dart';

/// Mouse button enum.
enum MouseButtons { left, right, wheel, back, forward }

const _kMouseEventDown = 'mousedown';
const _kMouseEventUp = 'mouseup';
const _kMouseEventMove = 'mousemove';

class CanvasCoords {
  double x = 0;
  double y = 0;
  double scale = 1.0;
  double scrollX = 0;
  double scrollY = 0;
  ScrollStyle scrollStyle = ScrollStyle.scrollauto;
  Size size = Size.zero;

  CanvasCoords();

  Map<String, dynamic> toJson() {
    return {
      'x': x,
      'y': y,
      'scale': scale,
      'scrollX': scrollX,
      'scrollY': scrollY,
      'scrollStyle': scrollStyle.toJson(),
      'size': {
        'w': size.width,
        'h': size.height,
      }
    };
  }

  static CanvasCoords fromJson(Map<String, dynamic> json) {
    final model = CanvasCoords();
    model.x = json['x'];
    model.y = json['y'];
    model.scale = json['scale'];
    model.scrollX = json['scrollX'];
    model.scrollY = json['scrollY'];
    model.scrollStyle =
        ScrollStyle.fromJson(json['scrollStyle'], ScrollStyle.scrollauto);
    model.size = Size(json['size']['w'], json['size']['h']);
    return model;
  }

  static CanvasCoords fromCanvasModel(CanvasModel model) {
    final coords = CanvasCoords();
    coords.x = model.x;
    coords.y = model.y;
    coords.scale = model.scale;
    coords.scrollX = model.scrollX;
    coords.scrollY = model.scrollY;
    coords.scrollStyle = model.scrollStyle;
    coords.size = model.size;
    return coords;
  }
}

class CursorCoords {
  Offset offset = Offset.zero;

  CursorCoords();

  Map<String, dynamic> toJson() {
    return {
      'offset_x': offset.dx,
      'offset_y': offset.dy,
    };
  }

  static CursorCoords fromJson(Map<String, dynamic> json) {
    final model = CursorCoords();
    model.offset = Offset(json['offset_x'], json['offset_y']);
    return model;
  }

  static CursorCoords fromCursorModel(CursorModel model) {
    final coords = CursorCoords();
    coords.offset = model.offset;
    return coords;
  }
}

class RemoteWindowCoords {
  RemoteWindowCoords(
      this.windowRect, this.canvas, this.cursor, this.remoteRect);
  Rect windowRect;
  CanvasCoords canvas;
  CursorCoords cursor;
  Rect remoteRect;
  Offset relativeOffset = Offset.zero;

  Map<String, dynamic> toJson() {
    return {
      'canvas': canvas.toJson(),
      'cursor': cursor.toJson(),
      'windowRect': rectToJson(windowRect),
      'remoteRect': rectToJson(remoteRect),
    };
  }

  static Map<String, dynamic> rectToJson(Rect r) {
    return {
      'l': r.left,
      't': r.top,
      'w': r.width,
      'h': r.height,
    };
  }

  static Rect rectFromJson(Map<String, dynamic> json) {
    return Rect.fromLTWH(
      json['l'],
      json['t'],
      json['w'],
      json['h'],
    );
  }

  RemoteWindowCoords.fromJson(Map<String, dynamic> json)
      : windowRect = rectFromJson(json['windowRect']),
        canvas = CanvasCoords.fromJson(json['canvas']),
        cursor = CursorCoords.fromJson(json['cursor']),
        remoteRect = rectFromJson(json['remoteRect']);
}

extension ToString on MouseButtons {
  String get value {
    switch (this) {
      case MouseButtons.left:
        return 'left';
      case MouseButtons.right:
        return 'right';
      case MouseButtons.wheel:
        return 'wheel';
      case MouseButtons.back:
        return 'back';
      case MouseButtons.forward:
        return 'forward';
    }
  }
}

class PointerEventToRust {
  final String kind;
  final String type;
  final dynamic value;

  PointerEventToRust(this.kind, this.type, this.value);

  Map<String, dynamic> toJson() {
    return {
      'k': kind,
      'v': {
        't': type,
        'v': value,
      }
    };
  }
}

/// Why [InputModel.handlePointerEvent] did (or did not) send an event.
/// Callers that open a stateful gesture (pan_start) use this to pick the
/// right recovery: a transient drop is worth retrying with the next event,
/// while a protected drop is the peer-control arbitration deliberately
/// suppressing this input — it must not be replayed later.
enum PointerEventSendResult {
  /// The event was accepted and queued onto the pan event chain.
  sent,

  /// Dropped because peer control is protected (the timeout window after
  /// peer cursor activity) or the arbitration did not grant control —
  /// input suppression is intentional, the input must not be replayed.
  droppedProtected,

  /// Dropped because the event could not be admitted yet (e.g. the remote
  /// rect is not ready) — a transient condition worth retrying.
  droppedTransient,
}

class ToReleaseRawKeys {
  RawKeyEvent? lastLShiftKeyEvent;
  RawKeyEvent? lastRShiftKeyEvent;
  RawKeyEvent? lastLCtrlKeyEvent;
  RawKeyEvent? lastRCtrlKeyEvent;
  RawKeyEvent? lastLAltKeyEvent;
  RawKeyEvent? lastRAltKeyEvent;
  RawKeyEvent? lastLCommandKeyEvent;
  RawKeyEvent? lastRCommandKeyEvent;
  RawKeyEvent? lastSuperKeyEvent;
  // GTK decodes both Win keys to superKey, so the right one needs its own
  // record, or holding both replays only one release.
  RawKeyEvent? lastRSuperKeyEvent;

  reset() {
    lastLShiftKeyEvent = null;
    lastRShiftKeyEvent = null;
    lastLCtrlKeyEvent = null;
    lastRCtrlKeyEvent = null;
    lastLAltKeyEvent = null;
    lastRAltKeyEvent = null;
    lastLCommandKeyEvent = null;
    lastRCommandKeyEvent = null;
    lastSuperKeyEvent = null;
    lastRSuperKeyEvent = null;
  }

  // Track by the key itself, not by the modifier flags: with Ctrl held, a
  // Super press also has isControlPressed set and must still be recorded,
  // or its release is never replayed and Win stays down on the peer.
  void _set(LogicalKeyboardKey logicKey, PhysicalKeyboardKey physicalKey,
      RawKeyEvent? e) {
    if (logicKey == LogicalKeyboardKey.altLeft) {
      lastLAltKeyEvent = e;
    } else if (logicKey == LogicalKeyboardKey.altRight) {
      lastRAltKeyEvent = e;
    } else if (logicKey == LogicalKeyboardKey.controlLeft) {
      lastLCtrlKeyEvent = e;
    } else if (logicKey == LogicalKeyboardKey.controlRight) {
      lastRCtrlKeyEvent = e;
    } else if (logicKey == LogicalKeyboardKey.shiftLeft) {
      lastLShiftKeyEvent = e;
    } else if (logicKey == LogicalKeyboardKey.shiftRight) {
      lastRShiftKeyEvent = e;
    } else if (logicKey == LogicalKeyboardKey.metaLeft) {
      lastLCommandKeyEvent = e;
    } else if (logicKey == LogicalKeyboardKey.metaRight) {
      lastRCommandKeyEvent = e;
    } else if (logicKey == LogicalKeyboardKey.superKey &&
        physicalKey == PhysicalKeyboardKey.metaRight) {
      lastRSuperKeyEvent = e;
    } else if (logicKey == LogicalKeyboardKey.superKey) {
      lastSuperKeyEvent = e;
    }
  }

  updateKeyDown(LogicalKeyboardKey logicKey, RawKeyDownEvent e) =>
      _set(logicKey, e.physicalKey, e);

  updateKeyUp(LogicalKeyboardKey logicKey, RawKeyUpEvent e) =>
      _set(logicKey, e.physicalKey, null);

  release(KeyEventResult Function(RawKeyEvent e) handleRawKeyEvent) {
    for (final key in [
      lastLShiftKeyEvent,
      lastRShiftKeyEvent,
      lastLCtrlKeyEvent,
      lastRCtrlKeyEvent,
      lastLAltKeyEvent,
      lastRAltKeyEvent,
      lastLCommandKeyEvent,
      lastRCommandKeyEvent,
      lastSuperKeyEvent,
      lastRSuperKeyEvent,
    ]) {
      if (key != null) {
        handleRawKeyEvent(RawKeyUpEvent(
          data: key.data,
          character: key.character,
        ));
      }
    }
  }
}

class ToReleaseKeys {
  KeyEvent? lastLShiftKeyEvent;
  KeyEvent? lastRShiftKeyEvent;
  KeyEvent? lastLCtrlKeyEvent;
  KeyEvent? lastRCtrlKeyEvent;
  KeyEvent? lastLAltKeyEvent;
  KeyEvent? lastRAltKeyEvent;
  KeyEvent? lastLCommandKeyEvent;
  KeyEvent? lastRCommandKeyEvent;
  KeyEvent? lastSuperKeyEvent;

  reset() {
    lastLShiftKeyEvent = null;
    lastRShiftKeyEvent = null;
    lastLCtrlKeyEvent = null;
    lastRCtrlKeyEvent = null;
    lastLAltKeyEvent = null;
    lastRAltKeyEvent = null;
    lastLCommandKeyEvent = null;
    lastRCommandKeyEvent = null;
    lastSuperKeyEvent = null;
  }

  release(KeyEventResult Function(KeyEvent e) handleKeyEvent) {
    for (final key in [
      lastLShiftKeyEvent,
      lastRShiftKeyEvent,
      lastLCtrlKeyEvent,
      lastRCtrlKeyEvent,
      lastLAltKeyEvent,
      lastRAltKeyEvent,
      lastLCommandKeyEvent,
      lastRCommandKeyEvent,
      lastSuperKeyEvent,
    ]) {
      if (key != null) {
        handleKeyEvent(key);
      }
    }
  }
}

class InputModel {
  // Side mouse button support for Linux.
  // Flutter's Linux embedder drops X11 button 8/9 events, so we capture them
  // natively via GDK and forward through the platform channel.
  static InputModel? _activeSideButtonModel;
  // Tracks per-button which model received a side button down event, so the
  // matching up event is routed there even if the pointer has left the view
  // or a different button was pressed in between.
  static final Map<MouseButtons, InputModel> _sideButtonDownModels = {};
  static bool _sideButtonChannelInitialized = false;

  /// Each Flutter engine (main window + sub-windows from desktop_multi_window)
  /// runs its own Dart isolate with its own statics. Called from initEnv()
  /// which runs per-engine, so each isolate registers its own handler tied
  /// to its own set of InputModels.
  static void initSideButtonChannel() {
    if (!isLinux) return;
    if (_sideButtonChannelInitialized) return;
    _sideButtonChannelInitialized = true;

    const channel = MethodChannel('org.rustdesk.rustdesk/side_buttons');
    channel.setMethodCallHandler((call) async {
      if (call.method == 'onSideMouseButton') {
        final args = call.arguments as Map<dynamic, dynamic>;
        final button = args['button'] as String;
        final type = args['type'] as String;
        final mb = button == 'back' ? MouseButtons.back : MouseButtons.forward;

        if (type == 'down') {
          final model = _activeSideButtonModel;
          if (model != null &&
              !(model.isViewOnly && !model.showMyCursor) &&
              model.keyboardPerm &&
              !model.isViewCamera) {
            _sideButtonDownModels[mb] = model;
            // Fire-and-forget to avoid blocking the platform channel handler.
            unawaited(model._sendMouseUnchecked(type, mb).catchError((Object e) {
              debugPrint('[InputModel] failed to send side button $type for $mb: $e');
            }));
          }
        } else {
          // Only route 'up' when we recorded the matching 'down';
          // dropping avoids sending unpaired 'up' to an unrelated session.
          // Use _sendMouseUnchecked to bypass permission checks so the
          // release always goes through even if permissions changed.
          final model = _sideButtonDownModels.remove(mb);
          if (model != null) {
            unawaited(model._sendMouseUnchecked(type, mb).catchError((Object e) {
              debugPrint('[InputModel] failed to send side button $type for $mb: $e');
            }));
          }
        }
      }
      return null;
    });
  }

  /// Clear any static references to this model (prevents stale routing).
  /// Releases any held side buttons on the peer so closing a session
  /// mid-press does not leave a stuck button.
  void disposeSideButtonTracking() {
    if (_activeSideButtonModel == this) _activeSideButtonModel = null;
    final held = _sideButtonDownModels.entries
        .where((e) => e.value == this)
        .map((e) => e.key)
        .toList();
    for (final mb in held) {
      _sideButtonDownModels.remove(mb);
      // Best-effort release; session may already be tearing down.
      unawaited(_sendMouseUnchecked('up', mb).catchError((Object e) {
        debugPrint('[InputModel] failed to release side button $mb: $e');
      }));
    }
  }

  final WeakReference<FFI> parent;
  String keyboardMode = '';

  // keyboard
  var shift = false;
  var ctrl = false;
  var alt = false;
  var command = false;

  final ToReleaseRawKeys toReleaseRawKeys = ToReleaseRawKeys();
  final ToReleaseKeys toReleaseKeys = ToReleaseKeys();
  late final _localFlutterShortcuts = LocalFlutterShortcutDispatcher(
    onTriggered: (action) {
      final ffi = parent.target;
      if (ffi != null && !ffi.closed) {
        ffi.shortcutModel.onTriggered(action);
      }
    },
  );

  // trackpad
  var _trackpadLastDelta = Offset.zero;
  var _stopFling = true;
  var _fling = false;
  Timer? _flingTimer;
  final _flingBaseDelay = 30;
  final _trackpadAdjustPeerLinux = 0.06;
  // This is an experience value.
  final _trackpadAdjustMacToWin = 2.50;
  // Ignore directional locking for very small deltas on both axes (including
  // tiny single-axis movement) to avoid over-filtering near zero.
  static const double _trackpadAxisNoiseThreshold = 0.2;
  // Lock to dominant axis only when one axis is clearly stronger.
  // 1.6 means the dominant axis must be >= 60% larger than the other.
  static const double _trackpadAxisLockRatio = 1.6;
  int _trackpadSpeed = kDefaultTrackpadSpeed;
  double _trackpadSpeedInner = kDefaultTrackpadSpeed / 100.0;
  var _trackpadScrollUnsent = Offset.zero;
  // Whether a pan was actually opened on an Android peer for the current
  // gesture (deferred until the first scroll update that gets sent), and the
  // canvas position that pan started at.
  bool _trackpadPanOpen = false;
  Offset _trackpadPanStartPos = Offset.zero;

  /// Mirror of the receiver's stored pointer position (peer-screen units,
  /// unscaled — the receiver multiplies by a constant positive scale, which
  /// cancels): seeded from the mapped pan_start payload, then advanced by
  /// the receiver's exact per-update arithmetic (subtract the delta, clamp
  /// at zero). [_queuePanEndUnconditionally] sends it as the pan_end payload.
  Point? _trackpadPanPos;

  /// Serializes touch pan event sends (pan_start → pan_update(s) → pan_end)
  /// from every sender (synthetic trackpad path and native pan-zoom path).
  /// sessionSendPointer is an frb Normal task dispatched to a multi-worker
  /// thread pool on the Rust side, so back-to-back submissions can execute
  /// out of order — and the Android peer's startGesture/continueGesture/
  /// endGesture sequence is order-dependent. Chaining each send onto the
  /// previous one's Future preserves submission order.
  Future<void> _panEventChain = Future.value();

  /// Bumped by [invalidateQueuedPanEvents] when a new session starts. Each
  /// queued send captures it and bails if it no longer matches: on mobile the
  /// session ID is a constant (model.dart `_constSessionId`), so a send still
  /// pending when the next `sessionAddSync` lands would otherwise be submitted
  /// against the new connection.
  int _panEventGeneration = 0;

  // Mobile relative mouse delta accumulators (for slow/fine movements).
  double _mobileDeltaRemainderX = 0.0;
  double _mobileDeltaRemainderY = 0.0;

  // [FIX #15630] Android trackpad 1-finger vs 2-finger routing.
  //
  // The Xiaomi (and similar) trackpad reports:
  //   • 1-finger glide  -> hover events (kind=touch, buttons=0), handled in
  //                        onPointHoverImage as cursor motion.
  //   • 2-finger gesture-> a synthesized drag: SOURCE_MOUSE + TOOL_TYPE_FINGER.
  //   • 1-finger tap    -> TOOL_TYPE_MOUSE (kind=mouse), handled as a normal click.
  //
  // Dart cannot tell the trackpad from the touchscreen: PointerEvent.device on
  // Android is the per-gesture pointer slot (MotionEvent.getPointerId), not a
  // hardware id, and both sources arrive as kind=touch + kPrimaryButton. So the
  // 2-finger drag is discriminated in MainActivity.dispatchTouchEvent (real
  // MotionEvent source + tool type), consumed there, and forwarded to
  // [onNativeTrackpadScroll] before Flutter's pointer pipeline ever sees it.
  //
  // This latch is set by the native gesture's begin and cleared by its end,
  // purely to suppress the hover frames the trackpad also emits mid-gesture
  // (so the cursor does not drift while scrolling). It is NOT device identity.
  bool _trackpadTwoFinger = false;

  var _lastScale = 1.0;

  bool _pointerMovedAfterEnter = false;
  bool _pointerInsideImage = false;

  // mouse
  final isPhysicalMouse = false.obs;
  int _lastButtons = 0;
  int _pressedMouseButtons = 0;
  Offset lastMousePos = Offset.zero;
  int _lastWheelTsUs = 0;
  // Android speeds up a wheel turned fast, to up to four notches a notch:
  // there an event of a notch or more goes the old way, one step.
  final _wheelNotchParts =
      WheelNotchAccumulator(maxNotches: isAndroid ? 1 : 10);
  // Flutter reads it once per window, and each window has its own isolate.
  static final _windowsWheelScrollLines = getWindowsWheelScrollLines();
  static final _linuxGdkX11 = isLinuxGdkX11();
  static Future<void>? _androidScrollFactorRead;
  static double? _androidScrollFactor;

  // Wheel acceleration thresholds.
  static const int _wheelAccelFastThresholdUs = 40000; // 40ms
  static const int _wheelAccelMediumThresholdUs = 80000; // 80ms
  static const double _wheelBurstVelocityThreshold =
      0.002; // delta units per microsecond
  // Wheel burst acceleration (empirical tuning).
  // Applies only to fast, non-smooth bursts to preserve single-step scrolling.
  // Flutter uses microseconds for dt, so velocity is in delta/us.

  // Relative mouse mode (for games/3D apps).
  final relativeMouseMode = false.obs;
  late final RelativeMouseModel _relativeMouse;
  // Callback to cancel external throttle timer when relative mouse mode is disabled.
  VoidCallback? onRelativeMouseModeDisabled;
  // Disposer for the relativeMouseMode observer (to prevent memory leaks).
  Worker? _relativeMouseModeDisposer;

  bool _queryOtherWindowCoords = false;
  Rect? _windowRect;
  List<RemoteWindowCoords> _remoteWindowCoords = [];

  late final SessionID sessionId;

  // Local gate for clipboard-assisted input flows on mobile Wayland dialogs.
  // It should not block physical keyboard events.
  bool keyboardInputAllowed = true;

  bool get keyboardPerm => parent.target!.ffiModel.keyboard;
  String get id => parent.target?.id ?? '';
  String? get peerPlatform => parent.target?.ffiModel.pi.platform;
  String get peerVersion => parent.target?.ffiModel.pi.version ?? '';
  bool get isViewOnly => parent.target!.ffiModel.viewOnly;
  bool get showMyCursor => parent.target!.ffiModel.showMyCursor;
  double get devicePixelRatio => parent.target!.canvasModel.devicePixelRatio;
  bool get isViewCamera => parent.target!.connType == ConnType.viewCamera;
  int get trackpadSpeed => _trackpadSpeed;
  bool get useEdgeScroll =>
      parent.target!.canvasModel.scrollStyle == ScrollStyle.scrolledge;

  /// Check if the connected server supports relative mouse mode.
  bool get isRelativeMouseModeSupported => _relativeMouse.isSupported;

  InputModel(this.parent) {
    initSideButtonChannel();
    sessionId = parent.target!.sessionId;
    _relativeMouse = RelativeMouseModel(
      sessionId: sessionId,
      enabled: relativeMouseMode,
      keyboardPerm: () => keyboardPerm,
      isViewCamera: () => isViewCamera,
      peerVersion: () => peerVersion,
      peerPlatform: () => peerPlatform,
      modify: (msg) => modify(msg),
      getPointerInsideImage: () => _pointerInsideImage,
      setPointerInsideImage: (inside) => _pointerInsideImage = inside,
    );
    _relativeMouse.onDisabled = () => onRelativeMouseModeDisabled?.call();
    // Flutter reads lines per notch when it makes the window: read them now too,
    // or a change before the first scroll leaves the two apart.
    if (isWindows && kWindowType == WindowType.RemoteDesktop) {
      _windowsWheelScrollLines;
    }
    // Read before the first wheel event, which would otherwise go unsummed.
    if (isAndroid) _androidWheelScrollFactor();

    // Sync relative mouse mode state to global state for UI components (e.g., tab bar hint).
    _relativeMouseModeDisposer = ever(relativeMouseMode, (bool value) {
      final peerId = id;
      if (peerId.isNotEmpty) {
        stateGlobal.relativeMouseModeState[peerId] = value;
      }
    });
  }

  // https://github.com/flutter/flutter/issues/157241
  // Infer CapsLock state from the character output.
  // This is needed because Flutter's HardwareKeyboard.lockModesEnabled may report
  // incorrect CapsLock state on iOS.
  bool _getIosCapsFromCharacter(KeyEvent e) {
    if (!isIOS) return false;
    final ch = e.character;
    return _getIosCapsFromCharacterImpl(
        ch, HardwareKeyboard.instance.isShiftPressed);
  }

  // RawKeyEvent version of _getIosCapsFromCharacter.
  bool _getIosCapsFromRawCharacter(RawKeyEvent e) {
    if (!isIOS) return false;
    final ch = e.character;
    return _getIosCapsFromCharacterImpl(ch, e.isShiftPressed);
  }

  // Shared implementation for inferring CapsLock state from character.
  // Uses Unicode-aware case detection to support non-ASCII letters (e.g., ü/Ü, é/É).
  //
  // Limitations:
  // 1. This inference assumes the client and server use the same keyboard layout.
  //    If layouts differ (e.g., client uses EN, server uses DE), the character output
  //    may not match expectations. For example, ';' on EN layout maps to 'ö' on DE
  //    layout, making it impossible to correctly infer CapsLock state from the
  //    character alone.
  // 2. On iOS, CapsLock+Shift produces uppercase letters (unlike desktop where it
  //    produces lowercase). This method cannot handle that case correctly.
  bool _getIosCapsFromCharacterImpl(String? ch, bool shiftPressed) {
    if (ch == null || ch.length != 1) return false;
    // Use Dart's built-in Unicode-aware case detection
    final upper = ch.toUpperCase();
    final lower = ch.toLowerCase();
    final isUpper = upper == ch && lower != ch;
    final isLower = lower == ch && upper != ch;
    // Skip non-letter characters (e.g., numbers, symbols, CJK characters without case)
    if (!isUpper && !isLower) return false;
    return isUpper != shiftPressed;
  }

  int _buildLockModes(bool iosCapsLock) {
    const capslock = 1;
    const numlock = 2;
    const scrolllock = 3;
    int lockModes = 0;
    if (isIOS) {
      lockModes = iosLockModes(
        capslock,
        numlock,
        capsLock: iosCapsLock,
        isWayland: parent.target?.ffiModel.pi.isWayland == true,
      );
    } else {
      if (HardwareKeyboard.instance.lockModesEnabled
          .contains(KeyboardLockMode.capsLock)) {
        lockModes |= (1 << capslock);
      }
      if (HardwareKeyboard.instance.lockModesEnabled
          .contains(KeyboardLockMode.numLock)) {
        lockModes |= (1 << numlock);
      }
      if (HardwareKeyboard.instance.lockModesEnabled
          .contains(KeyboardLockMode.scrollLock)) {
        lockModes |= (1 << scrolllock);
      }
    }
    return lockModes;
  }

  // This function must be called after the peer info is received.
  // Because `sessionGetKeyboardMode` relies on the peer version.
  updateKeyboardMode() async {
    // * Currently mobile does not enable map mode
    if (isDesktop || isWebDesktop) {
      keyboardMode = await bind.sessionGetKeyboardMode(sessionId: sessionId) ??
          kKeyLegacyMode;
    }
  }

  /// Updates the trackpad speed based on the session value.
  ///
  /// The expected format of the retrieved value is a string that can be parsed into a double.
  /// If parsing fails or the value is out of bounds (less than `kMinTrackpadSpeed` or greater
  /// than `kMaxTrackpadSpeed`), the trackpad speed is reset to the default
  /// value (`kDefaultTrackpadSpeed`).
  ///
  /// Bounds:
  /// - Minimum: `kMinTrackpadSpeed`
  /// - Maximum: `kMaxTrackpadSpeed`
  /// - Default: `kDefaultTrackpadSpeed`
  Future<void> updateTrackpadSpeed() async {
    _trackpadSpeed =
        (await bind.sessionGetTrackpadSpeed(sessionId: sessionId) ??
            kDefaultTrackpadSpeed);
    if (_trackpadSpeed < kMinTrackpadSpeed ||
        _trackpadSpeed > kMaxTrackpadSpeed) {
      _trackpadSpeed = kDefaultTrackpadSpeed;
    }
    _trackpadSpeedInner = _trackpadSpeed / 100.0;
  }

  void handleKeyDownEventModifiers(KeyEvent e) {
    KeyUpEvent upEvent(e) => KeyUpEvent(
          physicalKey: e.physicalKey,
          logicalKey: e.logicalKey,
          timeStamp: e.timeStamp,
        );
    if (e.logicalKey == LogicalKeyboardKey.altLeft) {
      if (!alt) {
        alt = true;
      }
      toReleaseKeys.lastLAltKeyEvent = upEvent(e);
    } else if (e.logicalKey == LogicalKeyboardKey.altRight) {
      if (!alt) {
        alt = true;
      }
      toReleaseKeys.lastRAltKeyEvent = upEvent(e);
    } else if (e.logicalKey == LogicalKeyboardKey.controlLeft) {
      if (!ctrl) {
        ctrl = true;
      }
      toReleaseKeys.lastLCtrlKeyEvent = upEvent(e);
    } else if (e.logicalKey == LogicalKeyboardKey.controlRight) {
      if (!ctrl) {
        ctrl = true;
      }
      toReleaseKeys.lastRCtrlKeyEvent = upEvent(e);
    } else if (e.logicalKey == LogicalKeyboardKey.shiftLeft) {
      if (!shift) {
        shift = true;
      }
      toReleaseKeys.lastLShiftKeyEvent = upEvent(e);
    } else if (e.logicalKey == LogicalKeyboardKey.shiftRight) {
      if (!shift) {
        shift = true;
      }
      toReleaseKeys.lastRShiftKeyEvent = upEvent(e);
    } else if (e.logicalKey == LogicalKeyboardKey.metaLeft) {
      if (!command) {
        command = true;
      }
      toReleaseKeys.lastLCommandKeyEvent = upEvent(e);
    } else if (e.logicalKey == LogicalKeyboardKey.metaRight) {
      if (!command) {
        command = true;
      }
      toReleaseKeys.lastRCommandKeyEvent = upEvent(e);
    } else if (e.logicalKey == LogicalKeyboardKey.superKey) {
      if (!command) {
        command = true;
      }
      toReleaseKeys.lastSuperKeyEvent = upEvent(e);
    } else if (e.logicalKey == LogicalKeyboardKey.altGraph &&
        e.physicalKey == PhysicalKeyboardKey.altRight) {
      toReleaseKeys.lastRAltKeyEvent = upEvent(e);
    }
  }

  void handleKeyUpEventModifiers(KeyEvent e) {
    if (e.logicalKey == LogicalKeyboardKey.altLeft) {
      alt = false;
      toReleaseKeys.lastLAltKeyEvent = null;
    } else if (e.logicalKey == LogicalKeyboardKey.altRight) {
      alt = false;
      toReleaseKeys.lastRAltKeyEvent = null;
    } else if (e.logicalKey == LogicalKeyboardKey.controlLeft) {
      ctrl = false;
      toReleaseKeys.lastLCtrlKeyEvent = null;
    } else if (e.logicalKey == LogicalKeyboardKey.controlRight) {
      ctrl = false;
      toReleaseKeys.lastRCtrlKeyEvent = null;
    } else if (e.logicalKey == LogicalKeyboardKey.shiftLeft) {
      shift = false;
      toReleaseKeys.lastLShiftKeyEvent = null;
    } else if (e.logicalKey == LogicalKeyboardKey.shiftRight) {
      shift = false;
      toReleaseKeys.lastRShiftKeyEvent = null;
    } else if (e.logicalKey == LogicalKeyboardKey.metaLeft) {
      command = false;
      toReleaseKeys.lastLCommandKeyEvent = null;
    } else if (e.logicalKey == LogicalKeyboardKey.metaRight) {
      command = false;
      toReleaseKeys.lastRCommandKeyEvent = null;
    } else if (e.logicalKey == LogicalKeyboardKey.superKey) {
      command = false;
      toReleaseKeys.lastSuperKeyEvent = null;
    } else if (e.logicalKey == LogicalKeyboardKey.altGraph &&
        e.physicalKey == PhysicalKeyboardKey.altRight) {
      toReleaseKeys.lastRAltKeyEvent = null;
    }
  }

  // Safe: this only re-dispatches synthesized Shift key-up events.
  // The key-up path clears the tracked Shift state so this does not loop.
  void _releaseTrackedShiftKeyEventIfNeeded() {
    final leftShift = toReleaseKeys.lastLShiftKeyEvent;
    final rightShift = toReleaseKeys.lastRShiftKeyEvent;
    if (leftShift != null) {
      handleKeyEvent(leftShift);
    }
    if (rightShift != null) {
      handleKeyEvent(rightShift);
    }
  }

  // Safe: this only re-dispatches synthesized Shift key-up events.
  // The raw key-up path clears the tracked Shift state so this does not loop.
  void _releaseTrackedRawShiftKeyEventIfNeeded() {
    final leftShift = toReleaseRawKeys.lastLShiftKeyEvent;
    final rightShift = toReleaseRawKeys.lastRShiftKeyEvent;
    if (leftShift != null) {
      handleRawKeyEvent(RawKeyUpEvent(
        data: leftShift.data,
        character: leftShift.character,
      ));
    }
    if (rightShift != null) {
      handleRawKeyEvent(RawKeyUpEvent(
        data: rightShift.data,
        character: rightShift.character,
      ));
    }
  }

  KeyEventResult handleRawKeyEvent(RawKeyEvent e) {
    if (_localFlutterShortcuts.tryDispatchRaw(e)) return KeyEventResult.handled;
    if (isViewOnly) {
      if (isWeb && !isInputSourceFlutter) return KeyEventResult.ignored;
      _tryDispatchRawFlutterShortcut(e, releaseModifiers: false);
      return KeyEventResult.handled;
    }
    if (isViewCamera) return KeyEventResult.handled;
    if (!isInputSourceFlutter) {
      if (isDesktop) {
        return KeyEventResult.handled;
      } else if (isWeb) {
        return KeyEventResult.ignored;
      }
    }
    _syncFlutterShortcutModifiersAfterViewOnly(e.physicalKey, raw: true);

    if (_relativeMouse.handleRawKeyEvent(e)) {
      return KeyEventResult.handled;
    }

    bool iosCapsLock = false;
    if (isIOS && e is RawKeyDownEvent) {
      iosCapsLock = _getIosCapsFromRawCharacter(e);
    }

    final key = e.logicalKey;
    if (e is RawKeyDownEvent) {
      if (!e.repeat) {
        if (e.isAltPressed && !alt) {
          alt = true;
        } else if (e.isControlPressed && !ctrl) {
          ctrl = true;
        } else if (e.isShiftPressed && !shift) {
          shift = true;
        } else if (e.isMetaPressed && !command) {
          command = true;
        }
      }
      toReleaseRawKeys.updateKeyDown(key, e);
    }
    if (e is RawKeyUpEvent) {
      if (key == LogicalKeyboardKey.altLeft ||
          key == LogicalKeyboardKey.altRight) {
        alt = false;
      } else if (key == LogicalKeyboardKey.controlLeft ||
          key == LogicalKeyboardKey.controlRight) {
        ctrl = false;
      } else if (key == LogicalKeyboardKey.shiftRight ||
          key == LogicalKeyboardKey.shiftLeft) {
        shift = false;
      } else if (key == LogicalKeyboardKey.metaLeft ||
          key == LogicalKeyboardKey.metaRight ||
          key == LogicalKeyboardKey.superKey) {
        command = false;
      }

      toReleaseRawKeys.updateKeyUp(key, e);
    }

    // On some mobile soft-keyboard paths, Flutter may leave cached Shift state
    // set even though the current raw key event is not shifted anymore.
    if (e is RawKeyDownEvent &&
        shouldReleaseStaleMobileShift(
          isMobile: isMobile,
          cachedShiftPressed: shift,
          actualShiftPressed: e.isShiftPressed,
          logicalKey: e.logicalKey,
          hasTrackedShiftKeyDown: toReleaseRawKeys.lastLShiftKeyEvent != null ||
              toReleaseRawKeys.lastRShiftKeyEvent != null,
        )) {
      if (kDebugMode) {
        debugPrint(
          'input: releasing stale mobile Shift before replaying tracked raw '
          'key-up (logicalKey=${e.logicalKey.keyLabel}, '
          'actualShiftPressed=${e.isShiftPressed}, cachedShiftPressed=$shift)',
        );
      }
      _releaseTrackedRawShiftKeyEventIfNeeded();
    }

    // * Currently mobile does not enable map mode
    if ((isDesktop || isWebDesktop) && keyboardMode == kKeyMapMode) {
      _restoreRawFlutterShortcutModifiers(e);
      mapKeyboardModeRaw(e, iosCapsLock);
    } else {
      if (_tryDispatchRawFlutterShortcut(e)) return KeyEventResult.handled;
      _restoreRawFlutterShortcutModifiers(e, mapMode: false);
      _trackFlutterShortcutKey(e.physicalKey, e.logicalKey,
          down: e is RawKeyDownEvent && !e.repeat, up: e is RawKeyUpEvent);
      legacyKeyboardModeRaw(e);
    }

    return KeyEventResult.handled;
  }

  KeyEventResult handleKeyEvent(KeyEvent e) {
    if (_localFlutterShortcuts.tryDispatch(e)) return KeyEventResult.handled;
    if (isViewOnly) {
      if (isWeb && !isInputSourceFlutter) return KeyEventResult.ignored;
      _tryDispatchFlutterShortcut(e, releaseModifiers: false);
      return KeyEventResult.handled;
    }
    if (isViewCamera) return KeyEventResult.handled;
    if (!isInputSourceFlutter) {
      if (isDesktop) {
        return KeyEventResult.handled;
      } else if (isWeb) {
        return KeyEventResult.ignored;
      }
    }
    _syncFlutterShortcutModifiersAfterViewOnly(e.physicalKey);
    if (isWeb && _tryDispatchFlutterShortcut(e)) {
      return KeyEventResult.handled;
    }
    if (isWindows || isLinux) {
      // Ignore meta keys. Because flutter window will loose focus if meta key is pressed.
      if (e.physicalKey == PhysicalKeyboardKey.metaLeft ||
          e.physicalKey == PhysicalKeyboardKey.metaRight) {
        return KeyEventResult.handled;
      }
    }

    if (_relativeMouse.handleKeyEvent(
      e,
      ctrlPressed: ctrl,
      shiftPressed: shift,
      altPressed: alt,
      commandPressed: command,
    )) {
      return KeyEventResult.handled;
    }

    bool iosCapsLock = false;
    if (isIOS && (e is KeyDownEvent || e is KeyRepeatEvent)) {
      iosCapsLock = _getIosCapsFromCharacter(e);
    }

    // Update cached modifier state before sending the event. The stale mobile
    // Shift release check below relies on this cached state.
    if (e is KeyUpEvent) {
      handleKeyUpEventModifiers(e);
    } else if (e is KeyDownEvent) {
      handleKeyDownEventModifiers(e);
    }

    bool isMobileAndMapMode = false;
    if (isMobile) {
      // Do not use map mode if mobile -> Android. Android does not support map mode for now.
      // Because simulating the physical key events(uhid) which requires root permission is not supported.
      if (peerPlatform != kPeerPlatformAndroid) {
        if (isIOS) {
          isMobileAndMapMode = true;
        } else {
          // The physicalKey.usbHidUsage may be not correct for soft keyboard on Android.
          // iOS does not have this issue.
          // 1. Open the soft keyboard on Android
          // 2. Switch to input method like zh/ko/ja
          // 3. Click Backspace and Enter on the soft keyboard or physical keyboard
          // 4. The physicalKey.usbHidUsage is not correct.
          // PhysicalKeyboardKey#8ac83(usbHidUsage: "0x1100000042", debugName: "Key with ID 0x1100000042")
          // LogicalKeyboardKey#2604c(keyId: "0x10000000d", keyLabel: "Enter", debugName: "Enter")
          //
          // The correct PhysicalKeyboardKey should be
          // PhysicalKeyboardKey#e14a9(usbHidUsage: "0x00070028", debugName: "Enter")
          // https://github.com/flutter/flutter/issues/157771
          // We cannot use the debugName to determine the key is correct or not, because it's null in release mode.
          // The normal `usbHidUsage` for keyboard should be between [0x00000010, 0x000c029f]
          // https://github.com/flutter/flutter/blob/c051b69e2a2224300e20d93dbd15f4b91e8844d1/packages/flutter/lib/src/services/keyboard_key.g.dart#L5332 - 5600
          final isNormalHsbHidUsage = (e.physicalKey.usbHidUsage >> 20) == 0;
          isMobileAndMapMode = isNormalHsbHidUsage &&
              // No need to check `!['Backspace', 'Enter'].contains(e.logicalKey.keyLabel)`
              // But we still add it for more reliability.
              !['Backspace', 'Enter'].contains(e.logicalKey.keyLabel);
        }
      }
    }

    // On some mobile soft-keyboard paths, Flutter may leave cached Shift state
    // set even though the current key event is not shifted anymore.
    if (e is KeyDownEvent &&
        shouldReleaseStaleMobileShift(
          isMobile: isMobile,
          cachedShiftPressed: shift,
          actualShiftPressed: HardwareKeyboard.instance.isShiftPressed,
          logicalKey: e.logicalKey,
          hasTrackedShiftKeyDown: toReleaseKeys.lastLShiftKeyEvent != null ||
              toReleaseKeys.lastRShiftKeyEvent != null,
        )) {
      _releaseTrackedShiftKeyEventIfNeeded();
    }

    final isDesktopAndMapMode =
        isDesktop || (isWebDesktop && keyboardMode == kKeyMapMode);
    if (isMobileAndMapMode || isDesktopAndMapMode) {
      _restoreFlutterShortcutModifiers(e);
      // Native map input is matched and tracked by Rust before forwarding.
      if (isWeb) {
        _trackFlutterShortcutKey(e.physicalKey, e.logicalKey,
            down: e is KeyDownEvent || e is KeyRepeatEvent,
            up: e is KeyUpEvent,
            mapMode: true);
      }
      // FIXME: e.character is wrong for dead keys, eg: ^ in de
      newKeyboardMode(
          e.character ?? '',
          e.physicalKey.usbHidUsage & 0xFFFF,
          // Show repeat event be converted to "release+press" events?
          e is KeyDownEvent || e is KeyRepeatEvent,
          iosCapsLock);
    } else {
      if (!isWeb && _tryDispatchFlutterShortcut(e)) return KeyEventResult.handled;
      _restoreFlutterShortcutModifiers(e, mapMode: false);
      _trackFlutterShortcutKey(e.physicalKey, e.logicalKey,
          down: e is KeyDownEvent, up: e is KeyUpEvent);
      legacyKeyboardMode(e);
    }

    return KeyEventResult.handled;
  }

  void _trackFlutterShortcutKey(
      PhysicalKeyboardKey physical, LogicalKeyboardKey logical,
      {required bool down, required bool up, bool mapMode = false}) {
    if ((!down && !up) || (down && !keyboardPerm)) return;
    _localFlutterShortcuts.recordForwardedKey(physical,
        down: down,
        release: () => mapMode
            ? bind.sessionHandleFlutterKeyEvent(
                sessionId: sessionId,
                character: '',
                usbHid: physical.usbHidUsage & 0xFFFF,
                lockModes: _buildLockModes(false),
                downOrUp: false,
              )
            : bind.sessionInputKey(
                sessionId: sessionId,
                name: physicalKeyMap[physical.usbHidUsage] ??
                    logicalKeyMap[logical.keyId] ??
                    logical.keyLabel,
                down: false,
                press: false,
                alt: false,
                ctrl: false,
                shift: false,
                command: false,
              ));
  }

  bool _tryDispatchFlutterShortcut(KeyEvent e, {bool releaseModifiers = true}) {
    final keyboard = HardwareKeyboard.instance;
    return _localFlutterShortcuts.tryDispatch(
      e,
      viewOnly: isViewOnly,
      match: () {
        // AltGraph is text input on Windows/Linux; Apple Option stays bindable.
        if (!(isMacOS || isIOS || isWebOnMacOs) &&
            keyboard.logicalKeysPressed.contains(LogicalKeyboardKey.altGraph)) {
          return null;
        }
        return _matchFlutterShortcut(e.physicalKey,
            ctrlPressed: keyboard.isControlPressed,
            altPressed: keyboard.isAltPressed,
            shiftPressed: keyboard.isShiftPressed,
            commandPressed: keyboard.isMetaPressed);
      },
      releaseModifiers:
          releaseModifiers ? _releaseFlutterShortcutModifiers : null,
    );
  }

  bool _tryDispatchRawFlutterShortcut(RawKeyEvent e,
      {bool releaseModifiers = true}) {
    return _localFlutterShortcuts.tryDispatchRaw(
      e,
      viewOnly: isViewOnly,
      match: () {
        final data = e.data;
        const gtkMod5Mask = 1 << 7;
        // GTK's Mod5 (used by AltGr) is missing from the ordinary modifier flags.
        if (data is RawKeyEventDataLinux &&
            data.keyHelper is GtkKeyHelper &&
            (data.modifiers & gtkMod5Mask) != 0) {
          return null;
        }
        return _matchFlutterShortcut(e.physicalKey,
            ctrlPressed: e.isControlPressed,
            altPressed: e.isAltPressed,
            shiftPressed: e.isShiftPressed,
            commandPressed: e.isMetaPressed);
      },
      releaseModifiers: releaseModifiers
          ? () => _releaseFlutterShortcutModifiers(raw: true)
          : null,
    );
  }

  Future<void> _releaseFlutterShortcutModifiers({bool raw = false}) async {
    final releases = <Future<void>>[];
    // Release only on the remote: the modifiers are still physically held.
    final pressed = raw
        ? RawKeyboard.instance.keysPressed
        : HardwareKeyboard.instance.logicalKeysPressed;
    final swapCtrlCmd = peerPlatform == kPeerPlatformWindows &&
        bind.sessionGetToggleOptionSync(
            sessionId: sessionId, arg: 'allow_swap_key');
    final neutralizeMenu = _needsShortcutMenuGuard(pressed, swapCtrlCmd);
    if (neutralizeMenu)
      await _sendShortcutMenuControl(true, pressed, swapCtrlCmd);
    for (final entry in {
      LogicalKeyboardKey.controlLeft: PhysicalKeyboardKey.controlLeft,
      LogicalKeyboardKey.controlRight: PhysicalKeyboardKey.controlRight,
      LogicalKeyboardKey.altLeft: PhysicalKeyboardKey.altLeft,
      LogicalKeyboardKey.altRight: PhysicalKeyboardKey.altRight,
      LogicalKeyboardKey.shiftLeft: PhysicalKeyboardKey.shiftLeft,
      LogicalKeyboardKey.shiftRight: PhysicalKeyboardKey.shiftRight,
      LogicalKeyboardKey.metaLeft: PhysicalKeyboardKey.metaLeft,
      LogicalKeyboardKey.metaRight: PhysicalKeyboardKey.metaRight,
    }.entries) {
      if (!pressed.contains(entry.key)) continue;
      if (isWebDesktop) {
        // The action can switch from Legacy to Map while modifiers stay held.
        _localFlutterShortcuts.recordReleasedModifiers([entry.value]);
      }
      if (isWebDesktop && keyboardMode == kKeyMapMode) {
        releases.add(bind.sessionHandleFlutterKeyEvent(
          sessionId: sessionId,
          character: '',
          usbHid: entry.value.usbHidUsage & 0xFFFF,
          lockModes: _buildLockModes(false),
          downOrUp: false,
        ));
      } else {
        final label = physicalKeyMap[entry.value.usbHidUsage] ?? entry.key.keyLabel;
        releases.add(bind.sessionInputKey(
          sessionId: sessionId,
          name: label,
          down: false,
          press: false,
          alt: false,
          ctrl: false,
          shift: false,
          command: false,
        ));
      }
    }
    await Future.wait(releases).whenComplete(() => neutralizeMenu
        ? _sendShortcutMenuControl(false, pressed, swapCtrlCmd)
        : null);
  }

  bool _needsShortcutMenuGuard(
      Set<LogicalKeyboardKey> pressed, bool swapCtrlCmd) {
    if (peerPlatform != kPeerPlatformWindows) return false;
    // Web's legacy key-name API does not swap the key itself.
    final swapped =
        swapCtrlCmd && (!isWebDesktop || keyboardMode == kKeyMapMode);
    return pressed.any({
          LogicalKeyboardKey.altLeft,
          LogicalKeyboardKey.altRight,
          swapped
              ? LogicalKeyboardKey.controlLeft
              : LogicalKeyboardKey.metaLeft,
          swapped
              ? LogicalKeyboardKey.controlRight
              : LogicalKeyboardKey.metaRight,
        }.contains) &&
        !pressed.any({
          swapped
              ? LogicalKeyboardKey.metaLeft
              : LogicalKeyboardKey.controlLeft,
          swapped
              ? LogicalKeyboardKey.metaRight
              : LogicalKeyboardKey.controlRight,
          LogicalKeyboardKey.shiftLeft,
          LogicalKeyboardKey.shiftRight,
        }.contains);
  }

  Future<void> _sendShortcutMenuControl(
      bool down, Set<LogicalKeyboardKey> pressed, bool swapCtrlCmd) {
    // Choose the pre-swap key that reaches Windows as Ctrl.
    if (isWebDesktop) {
      return bind.sessionHandleFlutterKeyEvent(
        sessionId: sessionId,
        character: '',
        usbHid: (swapCtrlCmd
                    ? PhysicalKeyboardKey.metaLeft
                    : PhysicalKeyboardKey.controlLeft)
                .usbHidUsage &
            0xFFFF,
        lockModes: _buildLockModes(false),
        downOrUp: down,
      );
    }
    return bind.sessionInputKey(
      sessionId: sessionId,
      name: swapCtrlCmd ? 'Meta' : 'VK_CONTROL',
      down: down,
      press: false,
      // Legacy reconciles modifiers before key-down. Keep Alt/Meta held until
      // Ctrl is down, otherwise reconciliation can activate menus or Start.
      alt: down &&
          pressed.any({LogicalKeyboardKey.altLeft, LogicalKeyboardKey.altRight}
              .contains),
      ctrl: down &&
          pressed.any({
            LogicalKeyboardKey.controlLeft,
            LogicalKeyboardKey.controlRight
          }.contains),
      shift: false,
      command: down &&
          pressed.any({
            LogicalKeyboardKey.metaLeft,
            LogicalKeyboardKey.metaRight
          }.contains),
    );
  }

  // A compositor shortcut such as Super+1 takes focus before Super is
  // released. The release replayed then is a lone Win tap that opens Start on
  // Windows, so tap Ctrl on the peer while Win is still down.
  void _maskLostRawWinRelease() {
    // handleRawKeyEvent drops the replay here, so the record is never cleared
    // and every later crossing would tap again.
    if (isViewOnly || !isInputSourceFlutter) return;
    // Only the replayed release of a physical Win key can open Start; a key
    // remapped to Super reaches the peer as itself.
    if (peerPlatform != kPeerPlatformWindows ||
        ![
          toReleaseRawKeys.lastLCommandKeyEvent,
          toReleaseRawKeys.lastRCommandKeyEvent,
          toReleaseRawKeys.lastSuperKeyEvent,
          toReleaseRawKeys.lastRSuperKeyEvent,
        ].any((e) =>
            e?.physicalKey == PhysicalKeyboardKey.metaLeft ||
            e?.physicalKey == PhysicalKeyboardKey.metaRight)) {
      return;
    }
    final pressed = RawKeyboard.instance.keysPressed;
    if (pressed.any({
          LogicalKeyboardKey.controlLeft,
          LogicalKeyboardKey.controlRight,
          LogicalKeyboardKey.altLeft,
          LogicalKeyboardKey.altRight,
          LogicalKeyboardKey.shiftLeft,
          LogicalKeyboardKey.shiftRight,
        }.contains) ||
        // Swapped, Super reaches Windows as Ctrl.
        bind.sessionGetToggleOptionSync(
            sessionId: sessionId, arg: 'allow_swap_key')) {
      return;
    }
    // A single press message, so Ctrl cannot stay down on the peer. Meta keeps
    // the legacy modifier sync from releasing Win before Ctrl.
    bind.sessionInputKey(
      sessionId: sessionId,
      name: 'VK_CONTROL',
      down: false,
      press: true,
      alt: false,
      ctrl: false,
      shift: false,
      command: true,
    );
  }

  void _syncFlutterShortcutModifiersAfterViewOnly(PhysicalKeyboardKey incoming,
      {bool raw = false}) {
    if (!isInputSourceFlutter) return;
    final pressed = raw
        ? RawKeyboard.instance.physicalKeysPressed
        : HardwareKeyboard.instance.physicalKeysPressed;
    if (!_localFlutterShortcuts.resumeModifiersAfterViewOnly(incoming, pressed)) {
      return;
    }
    ctrl = pressed.contains(PhysicalKeyboardKey.controlLeft) ||
        pressed.contains(PhysicalKeyboardKey.controlRight);
    alt = pressed.contains(PhysicalKeyboardKey.altLeft) ||
        pressed.contains(PhysicalKeyboardKey.altRight);
    shift = pressed.contains(PhysicalKeyboardKey.shiftLeft) ||
        pressed.contains(PhysicalKeyboardKey.shiftRight);
    command = pressed.contains(PhysicalKeyboardKey.metaLeft) ||
        pressed.contains(PhysicalKeyboardKey.metaRight);
  }

  void _restoreFlutterShortcutModifiers(KeyEvent e, {bool mapMode = true}) {
    final keys = _localFlutterShortcuts.takeModifiersToRestore(
        e, HardwareKeyboard.instance.physicalKeysPressed);
    if (!mapMode) return;
    for (final key in keys) {
      newKeyboardMode('', key.usbHidUsage & 0xFFFF, true, false);
    }
  }

  void _restoreRawFlutterShortcutModifiers(RawKeyEvent e, {bool mapMode = true}) {
    final keys = _localFlutterShortcuts.takeRawModifiersToRestore(
        e, RawKeyboard.instance.physicalKeysPressed);
    if (!mapMode) return;
    for (final key in keys) {
      newKeyboardMode('', key.usbHidUsage & 0xFFFF, true, false);
    }
  }

  String? _matchFlutterShortcut(PhysicalKeyboardKey key,
      {required bool ctrlPressed,
      required bool altPressed,
      required bool shiftPressed,
      required bool commandPressed}) {
    if (isViewCamera) return null;
    final keyName = physicalKeyName(key);
    if (keyName == null) return null;
    final config = ShortcutModel.config(active: true);
    if (!config.enabled || config.passThrough) return null;
    final mods = <String>[];
    if (isMacOS || isIOS || isWebOnMacOs) {
      if (commandPressed) mods.add('primary');
      if (ctrlPressed) mods.add('ctrl');
    } else if (ctrlPressed) {
      mods.add('primary');
    }
    if (altPressed) mods.add('alt');
    if (shiftPressed) mods.add('shift');
    for (final binding in config.bindings) {
      final action = binding['action'];
      final key = binding['key'];
      final bindingMods =
          canonicalShortcutModsForSave(shortcutModSetFrom(binding['mods']));
      if (action is String &&
          key == keyName &&
          bindingMods.isNotEmpty &&
          listEquals(bindingMods, mods)) {
        return action;
      }
    }
    return null;
  }

  /// Send Key Event
  void newKeyboardMode(
      String character, int usbHid, bool down, bool iosCapsLock) {
    final lockModes = _buildLockModes(iosCapsLock);
    bind.sessionHandleFlutterKeyEvent(
        sessionId: sessionId,
        character: character,
        usbHid: usbHid,
        lockModes: lockModes,
        downOrUp: down);
  }

  void mapKeyboardModeRaw(RawKeyEvent e, bool iosCapsLock) {
    int positionCode = -1;
    int platformCode = -1;
    bool down;

    if (e.data is RawKeyEventDataMacOs) {
      RawKeyEventDataMacOs newData = e.data as RawKeyEventDataMacOs;
      positionCode = newData.keyCode;
      platformCode = newData.keyCode;
    } else if (e.data is RawKeyEventDataWindows) {
      RawKeyEventDataWindows newData = e.data as RawKeyEventDataWindows;
      positionCode = newData.scanCode;
      platformCode = newData.keyCode;
    } else if (e.data is RawKeyEventDataLinux) {
      RawKeyEventDataLinux newData = e.data as RawKeyEventDataLinux;
      // scanCode and keyCode of RawKeyEventDataLinux are incorrect.
      // 1. scanCode means keycode
      // 2. keyCode means keysym
      positionCode = newData.scanCode;
      platformCode = newData.keyCode;
    } else if (e.data is RawKeyEventDataAndroid) {
      RawKeyEventDataAndroid newData = e.data as RawKeyEventDataAndroid;
      positionCode = newData.scanCode + 8;
      platformCode = newData.keyCode;
    } else {}

    if (e is RawKeyDownEvent) {
      down = true;
    } else {
      down = false;
    }
    inputRawKey(
        e.character ?? '', platformCode, positionCode, down, iosCapsLock);
  }

  /// Send raw Key Event
  void inputRawKey(String name, int platformCode, int positionCode, bool down,
      bool iosCapsLock) {
    final lockModes = _buildLockModes(iosCapsLock);
    bind.sessionHandleFlutterRawKeyEvent(
        sessionId: sessionId,
        name: name,
        platformCode: platformCode,
        positionCode: positionCode,
        lockModes: lockModes,
        downOrUp: down);
  }

  void legacyKeyboardModeRaw(RawKeyEvent e) {
    if (e is RawKeyDownEvent) {
      if (e.repeat) {
        sendRawKey(e, press: true);
      } else {
        sendRawKey(e, down: true);
      }
    }
    if (e is RawKeyUpEvent) {
      sendRawKey(e);
    }
  }

  void sendRawKey(RawKeyEvent e, {bool? down, bool? press}) {
    // for maximum compatibility
    final label = physicalKeyMap[e.physicalKey.usbHidUsage] ??
        logicalKeyMap[e.logicalKey.keyId] ??
        e.logicalKey.keyLabel;
    inputKey(label, down: down, press: press ?? false);
  }

  void legacyKeyboardMode(KeyEvent e) {
    if (e is KeyDownEvent) {
      sendKey(e, down: true);
    } else if (e is KeyRepeatEvent) {
      sendKey(e, press: true);
    } else if (e is KeyUpEvent) {
      sendKey(e);
    }
  }

  void sendKey(KeyEvent e, {bool? down, bool? press}) {
    // for maximum compatibility
    final label = physicalKeyMap[e.physicalKey.usbHidUsage] ??
        logicalKeyMap[e.logicalKey.keyId] ??
        e.logicalKey.keyLabel;
    inputKey(label, down: down, press: press ?? false);
  }

  /// Send key stroke event.
  /// [down] indicates the key's state(down or up).
  /// [press] indicates a click event(down and up).
  void inputKey(String name, {bool? down, bool? press}) {
    if (!keyboardPerm) return;
    if (isViewCamera) return;
    bind.sessionInputKey(
        sessionId: sessionId,
        name: name,
        down: down ?? false,
        press: press ?? true,
        alt: alt,
        ctrl: ctrl,
        shift: shift,
        command: command);
  }

  static Map<String, dynamic> getMouseEventMove() => {
        'type': _kMouseEventMove,
        'buttons': 0,
      };

  Map<String, dynamic> _getMouseEvent(PointerEvent evt, String type) {
    final Map<String, dynamic> out = {};

    bool hasStaleButtonsOnMouseUp =
        type == _kMouseEventUp && evt.buttons == _lastButtons;

    // Check update event type and set buttons to be sent.
    int buttons = _lastButtons;
    if (type == _kMouseEventMove) {
      // flutter may emit move event if one button is pressed and another button
      // is pressing or releasing.
      if (evt.buttons != _lastButtons) {
        // For simplicity
        // Just consider 3 - 1 ((Left + Right buttons) - Left button)
        // Do not consider 2 - 1 (Right button - Left button)
        // or 6 - 5 ((Right + Mid buttons) - (Left + Mid buttons))
        // and so on
        buttons = evt.buttons - _lastButtons;
        if (buttons > 0) {
          type = _kMouseEventDown;
        } else {
          type = _kMouseEventUp;
          buttons = -buttons;
        }
      }
    } else {
      if (evt.buttons != 0) {
        buttons = evt.buttons;
      }
    }
    _lastButtons = hasStaleButtonsOnMouseUp ? 0 : evt.buttons;
    if (isDesktop && _relativeMouse.enabled.value && type == _kMouseEventUp) {
      // A relative up can finish a press sent before the mode switch.
      _pressedMouseButtons &= ~buttons;
    }

    out['buttons'] = buttons;
    out['type'] = type;
    return out;
  }

  /// Send a mouse tap event(down and up).
  Future<void> tap(MouseButtons button) async {
    await sendMouse('down', button);
    await sendMouse('up', button);
  }

  Future<void> tapDown(MouseButtons button) async {
    await sendMouse('down', button);
  }

  Future<void> tapUp(MouseButtons button) async {
    await sendMouse('up', button);
  }

  /// Send scroll event with scroll distance [y].
  Future<void> scroll(int y) async {
    if (isViewCamera) return;
    await bind.sessionSendMouse(
        sessionId: sessionId,
        msg: json
            .encode(modify({'id': id, 'type': 'wheel', 'y': y.toString()})));
  }

  /// Reset key modifiers to false, including [shift], [ctrl], [alt] and [command].
  void resetModifiers() {
    shift = ctrl = alt = command = false;
    if (parent.target?.closed == true) _localFlutterShortcuts.clear();
  }

  /// Modify the given modifier map [evt] based on current modifier key status.
  Map<String, dynamic> modify(Map<String, dynamic> evt) {
    if (ctrl) evt['ctrl'] = 'true';
    if (shift) evt['shift'] = 'true';
    if (alt) evt['alt'] = 'true';
    if (command) evt['command'] = 'true';
    return evt;
  }

  /// Send mouse event unconditionally (no permission checks).
  /// Used for side button releases that must go through even if permissions
  /// changed after the matching down was sent.
  Future<void> _sendMouseUnchecked(String type, MouseButtons button) async {
    await bind.sessionSendMouse(
        sessionId: sessionId,
        msg: json.encode(modify({'type': type, 'buttons': button.value})));
  }

  /// Send mouse press event.
  Future<void> sendMouse(String type, MouseButtons button) async {
    if (!keyboardPerm) return;
    if (isViewCamera) return;
    await _sendMouseUnchecked(type, button);
  }

  // Alt+Tab takes focus before Alt is released. The release replayed then is
  // a lone Alt tap that activates the menu bar on Windows, which swallows the
  // next key, so tap Ctrl on the peer while Alt is still down.
  void _maskLostRawAltRelease() {
    if (isViewOnly || !isInputSourceFlutter) return;
    // A key remapped to Alt reaches the peer as itself.
    if (peerPlatform != kPeerPlatformWindows ||
        ![
          toReleaseRawKeys.lastLAltKeyEvent,
          toReleaseRawKeys.lastRAltKeyEvent,
        ].any((e) =>
            e?.physicalKey == PhysicalKeyboardKey.altLeft ||
            e?.physicalKey == PhysicalKeyboardKey.altRight)) {
      return;
    }
    // Swapped, Meta reaches Windows as Ctrl.
    final swapped = bind.sessionGetToggleOptionSync(
        sessionId: sessionId, arg: 'allow_swap_key');
    // Alt keeps the legacy modifier sync from releasing Alt before Ctrl.
    bind.sessionInputKey(
      sessionId: sessionId,
      name: swapped ? 'Meta' : 'VK_CONTROL',
      down: false,
      press: true,
      alt: true,
      ctrl: false,
      shift: false,
      command: false,
    );
  }

  void releaseHeldKeys() {
    toReleaseKeys.release(handleKeyEvent);
    if (keyboardPerm) {
      _maskLostRawWinRelease();
      _maskLostRawAltRelease();
    }
    toReleaseRawKeys.release(handleRawKeyEvent);
    resetModifiers();
  }

  void enterOrLeave(bool enter) {
    toReleaseKeys.release(handleKeyEvent);
    _maskLostRawWinRelease();
    toReleaseRawKeys.release(handleRawKeyEvent);
    _pointerMovedAfterEnter = false;
    _pointerInsideImage = enter;
    _lastWheelTsUs = 0;
    _wheelNotchParts.reset();

    // Track active model for side button events (Linux).
    if (enter) {
      _activeSideButtonModel = this;
    } else if (_activeSideButtonModel == this) {
      _activeSideButtonModel = null;
    }

    // Fix status
    if (!enter) {
      resetModifiers();
    }
    _relativeMouse.onEnterOrLeaveImage(enter);
    _flingTimer?.cancel();
    if (!isInputSourceFlutter) {
      bind.sessionEnterOrLeave(sessionId: sessionId, enter: enter);
    }
    if (!isWeb && enter) {
      bind.setCurSessionId(sessionId: sessionId);
    }
  }

  /// Send mouse movement event with distance in [x] and [y].
  Future<void> moveMouse(double x, double y) async {
    if (!keyboardPerm) return;
    if (isViewCamera) return;
    var x2 = x.toInt();
    var y2 = y.toInt();
    await bind.sessionSendMouse(
        sessionId: sessionId,
        msg: json.encode(modify({'x': '$x2', 'y': '$y2'})));
  }

  /// Send relative mouse movement for mobile clients (virtual joystick).
  /// This method is for touch-based controls that want to send delta values.
  /// Uses the 'move_relative' type which bypasses absolute position tracking.
  ///
  /// Accumulates fractional deltas to avoid losing slow/fine movements.
  /// Only sends events when relative mouse mode is enabled and supported.
  Future<void> sendMobileRelativeMouseMove(double dx, double dy) async {
    if (!keyboardPerm) return;
    if (isViewCamera) return;
    // Only send relative mouse events when relative mode is enabled and supported.
    if (!isRelativeMouseModeSupported || !relativeMouseMode.value) return;
    _mobileDeltaRemainderX += dx;
    _mobileDeltaRemainderY += dy;
    final x = _mobileDeltaRemainderX.truncate();
    final y = _mobileDeltaRemainderY.truncate();
    _mobileDeltaRemainderX -= x;
    _mobileDeltaRemainderY -= y;
    if (x == 0 && y == 0) return;
    await bind.sessionSendMouse(
        sessionId: sessionId,
        msg: json.encode(modify({
          'type': 'move_relative',
          'x': '$x',
          'y': '$y',
        })));
  }

  /// [FIX #15630] Start a trackpad 2-finger gesture: latch scroll mode, reset
  /// the fractional-scroll accumulator, and record the (canvas) position the
  /// gesture started at. Driven by the native gesture's begin (see
  /// [onNativeTrackpadScroll]). Idempotent: a repeat call for an
  /// already-latched gesture must not reset the accumulator or reopen a pan.
  ///
  /// The Android peer pan is NOT opened here — a Down/Up with no movement (or
  /// one whose scaled accumulator never reaches a whole pixel) must not send a
  /// bare pan_start/pan_end pair, which the peer would replay as a tap or
  /// long-press. The pan is opened lazily by _sendTrackpadTwoFingerScroll on
  /// the first update that actually gets sent.
  void _beginTrackpadTwoFinger(Offset position) {
    if (_trackpadTwoFinger) return;
    _trackpadTwoFinger = true;
    _trackpadScrollUnsent = Offset.zero;
    _trackpadPanOpen = false;
    _trackpadPanPos = null;
    _trackpadPanStartPos = position;
  }

  /// [FIX #15630] End of the native trackpad 2-finger gesture: clear the latch
  /// (which also un-suppresses the trackpad's hover frames), and close the
  /// peer pan only if one was actually opened (i.e. a scroll update was
  /// queued); a bare Down/Up must not emit a stationary stroke. The terminal
  /// event is queued unconditionally once a pan is open: every queued
  /// pan_update dispatched willContinue=true on the peer, and only pan_end
  /// dispatches the willContinue=false release — letting the eligibility
  /// checks reject it (peer-control protection, no remote rect, camera mode)
  /// would leave the remote app with a held touch / unintended long-press.
  /// Its payload reconstructs the receiver's stored position (see the
  /// helper), so the release cannot relocate the remote pointer.
  void _endTrackpadTwoFingerGesture() {
    _trackpadTwoFinger = false;
    if (peerPlatform == kPeerPlatformAndroid && _trackpadPanOpen) {
      _queuePanEndUnconditionally();
      _trackpadPanOpen = false;
    }
  }

  /// [FIX #15630] Native trackpad 2-finger drag, intercepted in
  /// MainActivity.dispatchTouchEvent (SOURCE_MOUSE + TOOL_TYPE_FINGER) and
  /// forwarded over the Android channel — Dart cannot discriminate the trackpad
  /// from the touchscreen itself (PointerEvent.device is a per-gesture pointer
  /// slot on Android, not a hardware id, and both arrive as kind=touch +
  /// kPrimaryButton). See the field comment on [_trackpadTwoFinger].
  ///
  /// [phase] is one of "begin" / "update" / "end"; [dx]/[dy] the per-frame
  /// delta in physical pixels for "update" (0 otherwise); [x]/[y] the
  /// gesture's position in physical pixels relative to the FlutterView. Only
  /// arrives while the remote page has the interception enabled, so the
  /// session is live.
  ///
  /// The deltas are normalized to logical pixels here, exactly once, before
  /// they enter the scroll path: the framework's pointer converter divides
  /// both positions and deltas by the device pixel ratio, so
  /// PointerMoveEvent.delta — which this gesture historically arrived as, and
  /// which [_sendTrackpadTwoFingerScroll]'s speed, dominant-axis filter and
  /// fractional accumulator are tuned for — is logical. Passing the raw
  /// physical deltas through would make the scroll speed, the axis-noise
  /// threshold, and the accumulator all scale with display density.
  void onNativeTrackpadScroll(
      String phase, double dx, double dy, double x, double y) {
    if (isDesktop) return;
    final dpr = MediaQueryData.fromView(
            WidgetsBinding.instance.platformDispatcher.views.first)
        .devicePixelRatio;
    switch (phase) {
      case 'begin':
        // The consumed drag is touch-kind input, not mouse — clear the
        // physical-mouse flag exactly like the drag's (formerly swallowed)
        // PointerDown did. remote_page unmounts the touch gesture region
        // while the flag is set, and since the drag no longer reaches
        // Flutter, nothing else would remount it: after a trackpad
        // tap-to-click (kind=mouse, flag -> true) every subsequent
        // touchscreen gesture would be spent on the remount — its first
        // pointer's Down unseen by the recognizers, so a three-finger wheel
        // swipe degrades to a two-finger canvas pan and a one-finger drag
        // dies entirely (see 6c9aa90a8, which added this flip for the old
        // Dart-side branch).
        if (isPhysicalMouse.value) {
          isPhysicalMouse.value = false;
        }
        _beginTrackpadTwoFinger(_nativePositionForRemoteCanvas(x, y));
        return;
      case 'update':
        _sendTrackpadTwoFingerScroll(
            dx / dpr, dy / dpr, _nativePositionForRemoteCanvas(x, y));
        return;
      case 'end':
        _endTrackpadTwoFingerGesture();
        return;
      case 'long_press':
        // Buttonless FINGER held still past the long-press threshold: the
        // native side buffered the DOWN, so it reports the gesture here
        // instead of replaying an instant tap. Mirror the touchscreen
        // long-press: in touch mode move to the reported position first and
        // ignore positions outside the remote image; mouse mode keeps the
        // cursor where it is.
        if (!isViewOnly && !isViewCamera) {
          unawaited(_nativeTrackpadLongPress(_nativePositionForTouch(x, y)));
        }
        return;
    }
  }

  Future<void> _nativeTrackpadLongPress(Offset position) async {
    final generation = _panEventGeneration;
    if (parent.target?.ffiModel.touchMode ?? false) {
      final moved =
          await parent.target!.cursorModel.move(position.dx, position.dy);
      if (!moved || generation != _panEventGeneration) return;
    }
    if (peerPlatform == kPeerPlatformAndroid &&
        versionCmp(peerVersion, '1.3.8') < 0) {
      // Older Android receivers map RIGHT_UP to Back. Preserve their legacy
      // long-press behavior: hold the left button until their long-press
      // timer (LONG_TAP_DELAY * 4 = 800 ms) completes the touch.
      if (!keyboardPerm) return;
      await sendMouse('down', MouseButtons.left);
      try {
        await Future.delayed(const Duration(milliseconds: 850));
      } finally {
        if (generation == _panEventGeneration) {
          await _sendMouseUnchecked('up', MouseButtons.left);
        }
      }
      return;
    }
    await tap(MouseButtons.right);
  }

  /// FlutterView-local physical pixels -> the gesture-local logical position
  /// used by [CursorModel.move], matching a RawGestureDetector's localPosition.
  /// [CursorModel.move] applies getAdjustY() itself; subtracting it here would
  /// shift the remote cursor twice when the canvas is adjusted.
  Offset _nativePositionForTouch(double rawX, double rawY) {
    final mediaData = MediaQueryData.fromView(
        WidgetsBinding.instance.platformDispatcher.views.first);
    final dpr = mediaData.devicePixelRatio;
    return Offset(
      rawX / dpr - mediaData.padding.left,
      rawY / dpr - mediaData.padding.top,
    );
  }

  /// FlutterView-local physical pixels -> remote canvas coords, mirroring
  /// [_pointerPositionForRemoteCanvas] for the native trackpad callback, which
  /// has no PointerEvent. The native side subtracts the FlutterView origin, so
  /// divide by the device pixel ratio to get the logical local position the
  /// event-based helper starts from.
  Offset _nativePositionForRemoteCanvas(double rawX, double rawY) {
    final position = _nativePositionForTouch(rawX, rawY);
    final adjustY = parent.target?.canvasModel.getAdjustY() ?? 0.0;
    return Offset(position.dx, position.dy - adjustY);
  }

  /// [FIX #15630] Send a smooth scroll for an Android trackpad 2-finger gesture.
  ///
  /// The device reports 2-finger as a pressed touch-drag (there is no native
  /// ACTION_SCROLL / pan-zoom signal), so we translate the per-frame delta into the
  /// same `trackpad` message the desktop 2-finger path emits, consumed server-side
  /// as smooth scrolling. Scaled by the user-tunable trackpad speed.
  void _sendTrackpadTwoFingerScroll(
      double dx, double dy, Offset canvasPosition) {
    if (isViewOnly || isViewCamera) return;
    var delta = Offset(dx, dy) * _trackpadSpeedInner;
    delta = _filterTrackpadDeltaAxis(delta);
    // Keep the gesture alive even for sub-pixel movement, and accumulate the
    // fractional remainder (reset on gesture start) so a slow scroll does not
    // stall on deltas that truncate to zero.
    if (peerPlatform == kPeerPlatformLinux) {
      delta *= _trackpadAdjustPeerLinux;
    }
    _trackpadScrollUnsent += delta;
    final x = _trackpadScrollUnsent.dx.truncate();
    final y = _trackpadScrollUnsent.dy.truncate();
    _trackpadScrollUnsent -= Offset(x.toDouble(), y.toDouble());
    if (x == 0 && y == 0) return;
    // For an Android-controlled peer, the established trackpad-pan route sends
    // touch pan events (onPointerPanZoomUpdate does the same) — an Android peer
    // does not consume the `trackpad` mouse message. Mirror that branch so
    // Xiaomi-style synthetic input scrolls an Android peer like a native trackpad.
    if (peerPlatform == kPeerPlatformAndroid) {
      // Open the pan on the first update that is actually sent (never on the
      // Down alone), so a gesture that produces no scroll never becomes a
      // stationary tap/long-press on the peer.
      if (!_trackpadPanOpen) {
        // handlePointerEvent can silently drop the start (peer control
        // protected, or no remote rect yet). Leave the pan closed and skip the
        // update in that case, so the next deliverable move retries the start
        // instead of emitting an update the peer has no gesture for.
        final start = handlePointerEvent(
            'touch', kMouseEventTypePanStart, _trackpadPanStartPos,
            checkPos: canvasPosition);
        if (start != PointerEventSendResult.sent) {
          // The whole-pixel part was already taken out of the accumulator.
          // A transient drop (no remote rect yet) is worth retrying: put the
          // pixels back so they go out with the next deliverable move — a
          // fast flick during the blocked window would otherwise lose every
          // frame's pixels. A protected drop is the peer-control arbitration
          // suppressing this input: the pixels must be discarded, not
          // replayed as a jump when the protection window expires. (That
          // protected case is itself currently unreachable: an Android peer
          // never reports cursor position — see handlePointerEvent's note —
          // so it is kept purely as defense.)
          if (start == PointerEventSendResult.droppedTransient) {
            _trackpadScrollUnsent += Offset(x.toDouble(), y.toDouble());
          }
          return;
        }
        _trackpadPanOpen = true;
      }
      final delta = Offset(x.toDouble(), y.toDouble());
      // Advance the receiver-position mirror with the receiver's exact
      // per-update arithmetic — subtract the delta, then clamp at zero. A
      // cumulative net delta clamped once at the end would diverge whenever
      // the receiver clamps at the top/left edge mid-gesture and the gesture
      // then reverses. An update that is not queued counts nowhere: the
      // receiver did not apply it either.
      final result =
          handlePointerEvent('touch', kMouseEventTypePanUpdate, delta);
      if (result == PointerEventSendResult.sent) {
        // Null is unreachable while the pan is open: opening requires a
        // queued pan_start, which seeded the mirror. Guard rather than
        // assert — this runs on the per-frame pointer path, so a broken
        // invariant must skip the mirror update instead of throwing a
        // null-check error on every move.
        final prev = _trackpadPanPos;
        if (prev != null) {
          _trackpadPanPos = Point(
            max(0.0, prev.x - delta.dx),
            max(0.0, prev.y - delta.dy),
          );
        }
      } else if (result == PointerEventSendResult.droppedTransient) {
        // An admission failure (not currently reachable for pan_update —
        // only the start maps positions): retry with the next frame.
        _trackpadScrollUnsent += delta;
      }
      // droppedProtected: discard. The pixels were already taken out of the
      // accumulator, and the arbitration suppressed this input on purpose —
      // replaying it after the protection window expires would bypass the
      // control arbitration that rejected it. (Not currently reachable for
      // an Android peer — isPeerControlProtected stays false; see
      // handlePointerEvent's note.)
      return;
    }
    bind.sessionSendMouse(
        sessionId: sessionId,
        msg: json.encode(modify({
          'type': 'trackpad',
          'x': '$x',
          'y': '$y',
        })));
  }

  /// Update the pointer lock center position based on current window frame.
  Future<void> updatePointerLockCenter({Offset? localCenter}) {
    return _relativeMouse.updatePointerLockCenter(localCenter: localCenter);
  }

  /// Get the current image widget size (for comparison to avoid unnecessary updates).
  Size? get imageWidgetSize => _relativeMouse.imageWidgetSize;

  /// Update the image widget size for center calculation.
  void updateImageWidgetSize(Size size) {
    _relativeMouse.updateImageWidgetSize(size);
  }

  void toggleRelativeMouseMode() {
    _relativeMouse.toggleRelativeMouseMode();
  }

  bool setRelativeMouseMode(bool enabled) {
    return _relativeMouse.setRelativeMouseMode(enabled);
  }

  /// Exit relative mouse mode and release all modifier keys to the remote.
  /// This is called when the user presses the exit shortcut (Ctrl+Alt on Win/Linux, Cmd+G on macOS).
  /// We need to send key-up events for all modifiers because the shortcut itself may have
  /// blocked some key events, leaving the remote in a state where modifiers are stuck.
  void exitRelativeMouseModeWithKeyRelease() {
    if (!_relativeMouse.enabled.value) return;

    // First, send release events for all modifier keys to the remote.
    // This ensures the remote doesn't have stuck modifier keys after exiting.
    // Use press: false, down: false to send key-up events without modifiers attached.
    final modifiersToRelease = [
      'Control_L',
      'Control_R',
      'Alt_L',
      'Alt_R',
      'Shift_L',
      'Shift_R',
      'Meta_L', // Command/Super left
      'Meta_R', // Command/Super right
    ];

    for (final key in modifiersToRelease) {
      bind.sessionInputKey(
        sessionId: sessionId,
        name: key,
        down: false,
        press: false,
        alt: false,
        ctrl: false,
        shift: false,
        command: false,
      );
    }

    // Reset local modifier state
    resetModifiers();

    // Now exit relative mouse mode
    _relativeMouse.setRelativeMouseMode(false);
  }

  void disposeRelativeMouseMode() {
    _relativeMouse.dispose();
    onRelativeMouseModeDisabled = null;
    // Cancel the relative mouse mode observer and clean up global state.
    _relativeMouseModeDisposer?.dispose();
    _relativeMouseModeDisposer = null;
    final peerId = id;
    if (peerId.isNotEmpty) {
      stateGlobal.relativeMouseModeState.remove(peerId);
    }
  }

  void onWindowBlur() {
    _relativeMouse.onWindowBlur();
  }

  void onWindowFocus() {
    _relativeMouse.onWindowFocus();
  }

  void onPointHoverImage(PointerHoverEvent e) {
    _stopFling = true;
    if (isViewOnly && !showMyCursor) return;
    // [FIX #15630] Android trackpad 1-finger glide. Xiaomi (and some Samsung)
    // trackpads report SOURCE_MOUSE + TOOL_TYPE_FINGER, which Flutter maps to
    // PointerDeviceKind.touch and delivers here as a hover. A finger touching
    // the screen never produces a hover (only ACTION_DOWN/MOVE), so a
    // touch-kind hover is uniquely the trackpad — no device identity needed,
    // the kind itself is the discriminator here. Route its position to a
    // cursor move.
    // Android-only and touch-kind only. iPadOS reports Magic Trackpad pointers
    // as kind=trackpad; those must not take this path.
    //
    // !e.synthesized is load-bearing: the engine's PointerDataPacketConverter
    // synthesizes a kind=touch hover at the touch point whenever a touchscreen
    // pointer goes down (or is removed) at a new location (its kDown/kRemove
    // branches synthesize a hover when the location differs from the pointer's
    // last position). Those are genuine touchscreen activity, not the trackpad
    // — handling them here would teleport the cursor to the touch position on
    // every tap. The trackpad's ACTION_HOVER_MOVE frames are never synthesized.
    if (isAndroid && e.kind == ui.PointerDeviceKind.touch && !e.synthesized) {
      // During a 2-finger scroll gesture the trackpad also emits hover frames;
      // skip them so the cursor does not drift while scrolling. The latch is
      // driven by the native gesture's begin/end (onNativeTrackpadScroll), so
      // it cannot go stale the way a Dart-side one could.
      if (_trackpadTwoFinger) {
        return;
      }
      // Respect relative mouse mode exactly like the physical-mouse hover
      // branch below; otherwise a locked/warped remote cursor fights this
      // absolute move.
      if (_relativeMouse.enabled.value) {
        _relativeMouse.updatePointerRegionTopLeftGlobal(e);
        if (_relativeMouse.handleRelativeMouseMove(e.localPosition)) {
          return;
        }
      }
      // Absolute positioning: map the (Android-driven) cursor position to remote
      // canvas coords, exactly like a real mouse hover. Unlike a relative
      // move_relative, this keeps the remote cursor visible, reaches the full
      // screen, and does not drift — matching the behaviour the device's
      // synthesized 2-finger drag used to produce via handleMouse.
      final canvasPosition = _pointerPositionForRemoteCanvas(e);
      // A touch-kind hover is a pure move with no buttons; use the stateless
      // move event so it cannot synthesize a release for another device's held
      // button via _getMouseEvent's shared _lastButtons comparison.
      handleMouse(getMouseEventMove(), canvasPosition,
          edgeScroll: useEdgeScroll);
      return;
    }
    if (e.kind != ui.PointerDeviceKind.mouse) return;

    // May fix https://github.com/rustdesk/rustdesk/issues/13009
    if (isIOS && e.synthesized && e.position == Offset.zero && e.buttons == 0) {
      // iOS may emit a synthesized hover event at (0,0) when the mouse is disconnected.
      // Ignore this event to prevent cursor jumping.
      debugPrint('Ignored synthesized hover at (0,0) on iOS');
      return;
    }

    // Only update pointer region when relative mouse mode is enabled.
    // This avoids unnecessary tracking when not in relative mode.
    if (_relativeMouse.enabled.value) {
      _relativeMouse.updatePointerRegionTopLeftGlobal(e);
    }

    if (!isPhysicalMouse.value) {
      isPhysicalMouse.value = true;
    }
    if (isPhysicalMouse.value) {
      if (!_relativeMouse.handleRelativeMouseMove(e.localPosition)) {
        final canvasPosition = _pointerPositionForRemoteCanvas(e);
        handleMouse(_getMouseEvent(e, _kMouseEventMove), canvasPosition,
            edgeScroll: useEdgeScroll);
      }
    }
  }

  void onPointerPanZoomStart(PointerPanZoomStartEvent e) {
    _lastScale = 1.0;
    _stopFling = true;
    if (isViewOnly) return;
    if (isViewCamera) return;
    if (peerPlatform == kPeerPlatformAndroid) {
      handlePointerEvent('touch', kMouseEventTypePanStart, e.position);
    }
  }

  // https://docs.flutter.dev/release/breaking-changes/trackpad-gestures
  void onPointerPanZoomUpdate(PointerPanZoomUpdateEvent e) {
    if (isViewOnly) return;
    if (isViewCamera) return;
    if (peerPlatform != kPeerPlatformAndroid) {
      final scale = ((e.scale - _lastScale) * 1000).toInt();
      _lastScale = e.scale;

      if (scale != 0) {
        bind.sessionSendPointer(
            sessionId: sessionId,
            msg: json.encode(
                PointerEventToRust(kPointerEventKindTouch, 'scale', scale)
                    .toJson()));
        return;
      }
    }

    var delta = e.panDelta * _trackpadSpeedInner;
    if (isMacOS && peerPlatform == kPeerPlatformWindows) {
      delta *= _trackpadAdjustMacToWin;
    }
    delta = _filterTrackpadDeltaAxis(delta);
    _trackpadLastDelta = delta;

    var x = delta.dx.toInt();
    var y = delta.dy.toInt();
    if (peerPlatform == kPeerPlatformLinux) {
      _trackpadScrollUnsent += (delta * _trackpadAdjustPeerLinux);
      x = _trackpadScrollUnsent.dx.truncate();
      y = _trackpadScrollUnsent.dy.truncate();
      _trackpadScrollUnsent -= Offset(x.toDouble(), y.toDouble());
    } else {
      if (x == 0 && y == 0) {
        final thr = 0.1;
        if (delta.dx.abs() > delta.dy.abs()) {
          x = delta.dx > thr ? 1 : (delta.dx < -thr ? -1 : 0);
        } else {
          y = delta.dy > thr ? 1 : (delta.dy < -thr ? -1 : 0);
        }
      }
    }
    if (x != 0 || y != 0) {
      if (peerPlatform == kPeerPlatformAndroid) {
        handlePointerEvent('touch', kMouseEventTypePanUpdate,
            Offset(x.toDouble(), y.toDouble()));
      } else {
        if (isViewCamera) return;
        bind.sessionSendMouse(
            sessionId: sessionId,
            msg: '{"type": "trackpad", "x": "$x", "y": "$y"}');
      }
    }
  }

  Offset _filterTrackpadDeltaAxis(Offset delta) {
    final absDx = delta.dx.abs();
    final absDy = delta.dy.abs();
    // Keep diagonal intent when movement is tiny on both axes.
    if (absDx < _trackpadAxisNoiseThreshold &&
        absDy < _trackpadAxisNoiseThreshold) {
      return delta;
    }
    // Dominant-axis lock to reduce accidental cross-axis scrolling noise.
    if (absDy >= absDx * _trackpadAxisLockRatio) {
      return Offset(0, delta.dy);
    }
    if (absDx >= absDy * _trackpadAxisLockRatio) {
      return Offset(delta.dx, 0);
    }
    return delta;
  }

  void _scheduleFling(double x, double y, int delay) {
    if (isViewCamera) return;
    if ((x == 0 && y == 0) || _stopFling) {
      _fling = false;
      return;
    }

    _flingTimer = Timer(Duration(milliseconds: delay), () {
      if (_stopFling) {
        _fling = false;
        return;
      }

      final d = 0.97;
      x *= d;
      y *= d;

      // Try set delta (x,y) and delay.
      var dx = x.toInt();
      var dy = y.toInt();
      if (parent.target?.ffiModel.pi.platform == kPeerPlatformLinux) {
        dx = (x * _trackpadAdjustPeerLinux).toInt();
        dy = (y * _trackpadAdjustPeerLinux).toInt();
      }

      var delay = _flingBaseDelay;

      if (dx == 0 && dy == 0) {
        _fling = false;
        return;
      }

      bind.sessionSendMouse(
          sessionId: sessionId,
          msg: '{"type": "trackpad", "x": "$dx", "y": "$dy"}');
      _scheduleFling(x, y, delay);
    });
  }

  void waitLastFlingDone() {
    if (_fling) {
      _stopFling = true;
    }
    for (var i = 0; i < 5; i++) {
      if (!_fling) {
        break;
      }
      sleep(Duration(milliseconds: 10));
    }
    _flingTimer?.cancel();
  }

  void onPointerPanZoomEnd(PointerPanZoomEndEvent e) {
    if (isViewCamera) return;
    if (peerPlatform == kPeerPlatformAndroid) {
      handlePointerEvent('touch', kMouseEventTypePanEnd, e.position);
      return;
    }

    bind.sessionSendPointer(
        sessionId: sessionId,
        msg: json.encode(
            PointerEventToRust(kPointerEventKindTouch, 'scale', 0).toJson()));

    waitLastFlingDone();
    _stopFling = false;

    // 2.0 is an experience value
    double minFlingValue = 2.0 * _trackpadSpeedInner;
    if (isMacOS && peerPlatform == kPeerPlatformWindows) {
      minFlingValue *= _trackpadAdjustMacToWin;
    }
    if (_trackpadLastDelta.dx.abs() > minFlingValue ||
        _trackpadLastDelta.dy.abs() > minFlingValue) {
      _fling = true;
      _scheduleFling(
          _trackpadLastDelta.dx, _trackpadLastDelta.dy, _flingBaseDelay);
    }
    _trackpadLastDelta = Offset.zero;
  }

  // iOS Magic Mouse duplicate event detection.
  // When using Magic Mouse on iPad, iOS may emit both mouse and touch events
  // for the same click in certain areas (like top-left corner).
  int _lastMouseDownTimeMs = 0;
  ui.Offset _lastMouseDownPos = ui.Offset.zero;

  /// Check if a touch tap event should be ignored because it's a duplicate
  /// of a recent mouse event (iOS Magic Mouse issue).
  bool shouldIgnoreTouchTap(ui.Offset pos) {
    if (!isIOS) return false;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final dt = nowMs - _lastMouseDownTimeMs;
    final distance = (_lastMouseDownPos - pos).distance;
    // If touch tap is within 2000ms and 80px of the last mouse down,
    // it's likely a duplicate event from the same Magic Mouse click.
    if (dt >= 0 && dt < 2000 && distance < 80.0) {
      debugPrint("shouldIgnoreTouchTap: IGNORED (dt=$dt, dist=$distance)");
      return true;
    }
    return false;
  }

  /// iOS may emit a synthesized touch event after a real mouse click.
  /// This helper ignores touch-down events that arrive shortly after a mouse down,
  /// even when the position is far (e.g., near the top edge).
  bool _shouldIgnoreTouchAfterMouse(int nowMs) {
    if (!isIOS) return false;
    const int kTouchAfterMouseWindowMs = 700;
    final dt = nowMs - _lastMouseDownTimeMs;
    return dt >= 0 && dt < kTouchAfterMouseWindowMs;
  }

  void onPointDownImage(PointerDownEvent e) {
    debugPrint("onPointDownImage ${e.kind}");
    _stopFling = true;
    if (isDesktop) _queryOtherWindowCoords = true;
    _remoteWindowCoords = [];
    _windowRect = null;
    if (isViewOnly && !showMyCursor) return;
    if (isViewCamera) return;

    // [FIX #15630] note: the trackpad's synthesized 2-finger drag never gets
    // here — MainActivity.dispatchTouchEvent consumes it (see the field
    // comment on _trackpadTwoFinger) and forwards it to onNativeTrackpadScroll.
    // Every touch-kind PointerDownEvent reaching this method is a genuine
    // touchscreen pointer.

    // Track mouse down events for duplicate detection on iOS.
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (e.kind == ui.PointerDeviceKind.mouse) {
      if (!isPhysicalMouse.value) {
        isPhysicalMouse.value = true;
      }
      _lastMouseDownTimeMs = nowMs;
      _lastMouseDownPos = e.position;
    }

    if (_relativeMouse.enabled.value) {
      _relativeMouse.updatePointerRegionTopLeftGlobal(e);
    }

    if (e.kind != ui.PointerDeviceKind.mouse) {
      // Ignore duplicate touch events that follow a recent mouse click (iOS Magic Mouse issue).
      if (isPhysicalMouse.value && _shouldIgnoreTouchAfterMouse(nowMs)) {
        return;
      }
      if (isPhysicalMouse.value) {
        isPhysicalMouse.value = false;
      }
    }
    if (isPhysicalMouse.value) {
      // In relative mouse mode, send button events without position.
      // Use _relativeMouse.enabled.value consistently with the guard above.
      if (_relativeMouse.enabled.value) {
        _relativeMouse
            .sendRelativeMouseButton(_getMouseEvent(e, _kMouseEventDown));
      } else {
        final canvasPosition = _pointerPositionForRemoteCanvas(e);
        handleMouse(_getMouseEvent(e, _kMouseEventDown), canvasPosition);
      }
    }
  }

  void onPointUpImage(PointerUpEvent e) {
    if (isDesktop) _queryOtherWindowCoords = false;

    if (isViewOnly && !showMyCursor) return;
    if (isViewCamera) return;

    if (_relativeMouse.enabled.value) {
      _relativeMouse.updatePointerRegionTopLeftGlobal(e);
    }

    if (e.kind != ui.PointerDeviceKind.mouse) return;
    // Trackpad begin clears isPhysicalMouse to remount the touch gesture
    // region; an already forwarded mouse press still needs its release.
    if (isPhysicalMouse.value || (isAndroid && _lastButtons != 0)) {
      // In relative mouse mode, send button events without position.
      // Use _relativeMouse.enabled.value consistently with the guard above.
      if (_relativeMouse.enabled.value) {
        _relativeMouse
            .sendRelativeMouseButton(_getMouseEvent(e, _kMouseEventUp));
      } else {
        final canvasPosition = _pointerPositionForRemoteCanvas(e);
        handleMouse(_getMouseEvent(e, _kMouseEventUp), canvasPosition);
      }
    }
  }

  void onPointMoveImage(PointerMoveEvent e) {
    if (isViewOnly && !showMyCursor) return;
    if (isViewCamera) return;
    if (e.kind != ui.PointerDeviceKind.mouse) return;

    if (_relativeMouse.enabled.value) {
      _relativeMouse.updatePointerRegionTopLeftGlobal(e);
    }

    if (_queryOtherWindowCoords) {
      Future.delayed(Duration.zero, () async {
        _windowRect = await fillRemoteCoordsAndGetCurFrame(_remoteWindowCoords);
      });
      _queryOtherWindowCoords = false;
    }
    if (isPhysicalMouse.value) {
      if (!_relativeMouse.handleRelativeMouseMove(e.localPosition)) {
        final canvasPosition = _pointerPositionForRemoteCanvas(e);
        handleMouse(_getMouseEvent(e, _kMouseEventMove), canvasPosition,
            edgeScroll: useEdgeScroll);
      }
    }
  }

  /// Convert pointer coordinates into the visible remote canvas space.
  ///
  /// On mobile, the remote page body is wrapped in `SafeArea`, but the pointer
  /// listener that feeds these events sits outside that subtree. As a result,
  /// `event.localPosition` still includes the top/left safe-area inset.
  ///
  /// When the keyboard-visible path shows `KeyHelpTools`, the remote canvas is
  /// also shifted downward by `CanvasModel.getAdjustY()`. The downstream mouse
  /// mapping logic expects coordinates relative to the visible canvas area, so
  /// we subtract both the mobile safe-area padding and the current canvas
  /// adjustment before passing the position into mouse mapping.
  ///
  /// Desktop and web desktop continue to use the global position directly
  /// because their pointer mapping is window-based.
  Offset _pointerPositionForRemoteCanvas(PointerEvent event) {
    if (isDesktop || isWebDesktop) {
      return event.position;
    }
    final mediaData = MediaQueryData.fromView(
        WidgetsBinding.instance.platformDispatcher.views.first);
    final adjustY = parent.target?.canvasModel.getAdjustY() ?? 0.0;
    return Offset(
      event.localPosition.dx - mediaData.padding.left,
      event.localPosition.dy - mediaData.padding.top - adjustY,
    );
  }

  static Future<Rect?> fillRemoteCoordsAndGetCurFrame(
      List<RemoteWindowCoords> remoteWindowCoords) async {
    final coords =
        await rustDeskWinManager.getOtherRemoteWindowCoordsFromMain();
    final wc = WindowController.fromWindowId(kWindowId!);
    try {
      final frame = await wc.getFrame();
      for (final c in coords) {
        c.relativeOffset = Offset(
            c.windowRect.left - frame.left, c.windowRect.top - frame.top);
        remoteWindowCoords.add(c);
      }
      return frame;
    } catch (e) {
      // Unreachable code
      debugPrint("Failed to get frame of window $kWindowId, it may be hidden");
    }
    return null;
  }

  /// Handle scroll/wheel events.
  /// Note: Scroll events intentionally use absolute positioning even in relative mouse mode.
  /// This is because scroll events don't need relative positioning - they represent
  /// scroll deltas that are independent of cursor position. Games and 3D applications
  /// handle scroll events the same way regardless of mouse mode.
  void onPointerSignalImage(PointerSignalEvent e) {
    if (isViewOnly) return;
    if (isViewCamera) return;
    if (e is PointerScrollEvent) {
      final scrollDelta = windowsWheelDelta(e.scrollDelta);
      if (_sendWheelNotchParts(scrollDelta)) return;
      final rawDx = scrollDelta.dx;
      final rawDy = scrollDelta.dy;
      final dominantDelta = rawDx.abs() > rawDy.abs() ? rawDx.abs() : rawDy.abs();
      final isSmooth = dominantDelta < 1;
      final nowUs = DateTime.now().microsecondsSinceEpoch;
      final dtUs = _lastWheelTsUs == 0 ? 0 : nowUs - _lastWheelTsUs;
      _lastWheelTsUs = nowUs;
      int accel = 1;
      if (!isSmooth &&
          dtUs > 0 &&
          dtUs <= _wheelAccelMediumThresholdUs &&
          (isWindows || isLinux) &&
          peerPlatform == kPeerPlatformMacOS) {
        final velocity = dominantDelta / dtUs;
        if (velocity >= _wheelBurstVelocityThreshold) {
          if (dtUs < _wheelAccelFastThresholdUs) {
            accel = 3;
          } else {
            accel = 2;
          }
        }
      }
      var dx = rawDx.toInt();
      var dy = rawDy.toInt();
      if (rawDx.abs() > rawDy.abs()) {
        dy = 0;
      } else {
        dx = 0;
      }
      if (dx > 0) {
        dx = -accel;
      } else if (dx < 0) {
        dx = accel;
      }
      if (dy > 0) {
        dy = -accel;
      } else if (dy < 0) {
        dy = accel;
      }
      bind.sessionSendMouse(
          sessionId: sessionId,
          msg: '{"type": "wheel", "x": "$dx", "y": "$dy"}');
    }
  }

  /// Sends the whole notches that partial-notch wheel events add up to.
  /// Returns false for an event of a whole notch, left to the code above.
  bool _sendWheelNotchParts(Offset delta) {
    final notch = _wheelNotchDelta();
    if (notch == null) return false;
    final steps = _wheelNotchParts.add(delta, notch);
    if (steps == null) return false;
    // One message per step, as the old path sends: an Android peer swipes once
    // per message, whatever its size.
    for (var i = 0; i < steps.x.abs() + steps.y.abs(); i++) {
      bind.sessionSendMouse(
          sessionId: sessionId,
          msg:
              '{"type": "wheel", "x": "${-steps.x.sign}", "y": "${-steps.y.sign}"}');
    }
    return true;
  }

  /// The scroll delta Flutter reports for one wheel notch, where its embedder
  /// fixes one. On macOS a notch is a line count with acceleration, so null.
  double? _wheelNotchDelta() {
    // kScrollOffsetMultiplier in fl_scrolling_manager.cc. On Wayland, GTK 3
    // binds wl_pointer version 5, so the compositor already sends whole notches
    // there, in its own units (KWin: 0.7, then 1.5 a notch).
    if (isLinux) return _linuxGdkX11 ? 53 : null;
    if (isWindows) {
      // flutter_window.cc: lines * 100 / 3 physical pixels, cut to an int.
      // Windows lets the user pick 1 to 100 lines, or a screen at a time.
      final lines = _windowsWheelScrollLines;
      // The framework divides the delta by the view's pixel ratio.
      final ratio =
          ui.PlatformDispatcher.instance.implicitView?.devicePixelRatio;
      if (lines < 1 || lines > 100 || ratio == null) return null;
      return (lines * 100 / 3).truncate() / ratio;
    }
    if (isAndroid) {
      // AndroidTouchProcessor: AXIS_VSCROLL, 1 a notch, times the view's
      // scroll factor in physical pixels, which the framework divides by the
      // pixel ratio. Android 16 reports a part of a notch from a
      // high-resolution wheel.
      return _androidWheelScrollFactor();
    }
    return null;
  }

  /// The embedder's scroll factor in logical pixels: null until it has been
  /// read, or below Android 8.
  static double? _androidWheelScrollFactor() {
    _androidScrollFactorRead ??= platformFFI
        .invokeMethodWithResult<double>('get_scroll_factor')
        .then((v) => _androidScrollFactor = v,
            onError: (_) => _androidScrollFactorRead = null);
    return _androidScrollFactor;
  }

  void refreshMousePos() => handleMouse({
        'buttons': 0,
        'type': _kMouseEventMove,
      }, lastMousePos, edgeScroll: useEdgeScroll);

  void tryMoveEdgeOnExit(Offset pos) => handleMouse(
        {
          'buttons': 0,
          'type': _kMouseEventMove,
        },
        pos,
        onExit: true,
      );

  static double tryGetNearestRange(double v, double min, double max, double n) {
    if (v < min && v >= min - n) {
      v = min;
    }
    if (v > max && v <= max + n) {
      v = max;
    }
    return v;
  }

  Offset setNearestEdge(double x, double y, Rect rect) {
    double left = x - rect.left;
    double right = rect.right - 1 - x;
    double top = y - rect.top;
    double bottom = rect.bottom - 1 - y;
    if (left < right && left < top && left < bottom) {
      x = rect.left;
    }
    if (right < left && right < top && right < bottom) {
      x = rect.right - 1;
    }
    if (top < left && top < right && top < bottom) {
      y = rect.top;
    }
    if (bottom < left && bottom < right && bottom < top) {
      y = rect.bottom - 1;
    }
    return Offset(x, y);
  }

  /// Send a touch pointer event to the peer. The result distinguishes why a
  /// dropped event was dropped — callers that open a stateful gesture
  /// (pan_start) must check it: a transient drop (remote rect not ready) is
  /// worth retrying with the next event, while a protected drop means the
  /// peer-control arbitration suppressed this input, which must not be
  /// replayed later. The actual send is chained onto [_panEventChain] so
  /// pan_start / pan_update / pan_end reach the peer in submission order.
  ///
  /// [checkPos] overrides only the position fed to the peer-control distance
  /// check; the payload is still mapped from [offset]. Used by the trackpad
  /// scroll path, whose pan anchor is fixed while the finger keeps moving.
  ///
  /// Note: when the peer is Android, its server stubs input_service::NAME_POS
  /// (server.rs), so it never reports cursor position and the peer-control
  /// check is inert for it (isPeerControlProtected stays false, gotMouseControl
  /// stays true). The distance reclaim this parameter enables is therefore
  /// defensive — it becomes live only if an Android peer starts reporting a
  /// cursor. Non-Android peers do report cursor position, so the check is live
  /// there.
  PointerEventSendResult handlePointerEvent(
      String kind, String type, Offset offset,
      {Offset? checkPos}) {
    // Camera mode is a pure no-op: return before any position mapping or
    // peer-control check, both of which mutate local cursor/canvas state
    // (handlePointerDevicePos, _checkPeerControlProtected) without sending.
    if (isViewCamera) return PointerEventSendResult.droppedTransient;
    double x = offset.dx;
    double y = offset.dy;
    if (_checkPeerControlProtected(checkPos?.dx ?? x, checkPos?.dy ?? y)) {
      return PointerEventSendResult.droppedProtected;
    }
    // Only touch events are handled for now. So we can just ignore buttons.
    // to-do: handle mouse events

    late final dynamic evtValue;
    if (type == kMouseEventTypePanUpdate) {
      evtValue = {
        'x': x.toInt(),
        'y': y.toInt(),
      };
    } else {
      final isMoveTypes = [kMouseEventTypePanStart, kMouseEventTypePanEnd];
      final pos = handlePointerDevicePos(
        kPointerEventKindTouch,
        x,
        y,
        isMoveTypes.contains(type),
        type,
      );
      if (pos == null) {
        return PointerEventSendResult.droppedTransient;
      }
      if (type == kMouseEventTypePanStart) {
        // Seed the receiver-position mirror from the mapped start payload:
        // the terminal path (_queuePanEndUnconditionally) replays the
        // receiver's stored pointer arithmetic from here. Clamp at zero like
        // the receiver's TOUCH_PAN_START (mouseX = max(0, _x) * scale), so a
        // negative mapped coordinate (a monitor left/above the primary) seeds
        // the same origin the receiver stored.
        _trackpadPanPos = Point(max(0.0, pos.x), max(0.0, pos.y));
      }
      evtValue = {
        'x': pos.x.toInt(),
        'y': pos.y.toInt(),
      };
    }

    final msg =
        json.encode(modify(PointerEventToRust(kind, type, evtValue).toJson()));
    // Serialize with any pan event already in flight (see [_panEventChain]).
    // Each link swallows its own error so one failed send cannot break the
    // chain and strand later pan events.
    final gen = _panEventGeneration;
    _panEventChain = _panEventChain.then((_) async {
      if (gen != _panEventGeneration) return;
      try {
        await bind.sessionSendPointer(sessionId: sessionId, msg: msg)
            .timeout(const Duration(seconds: 10));
      } catch (e) {
        debugPrint('[InputModel] failed to send pan event $type: $e');
      }
    });
    return PointerEventSendResult.sent;
  }

  /// [FIX #15630] Queue a pan_end with no eligibility checks (peer-control
  /// protection, remote-rect availability, camera mode) and no position
  /// mapping: once a pan was opened, the peer's injected touch must be
  /// released — every pan_update dispatched willContinue=true, and only this
  /// terminal event dispatches the willContinue=false continuation. The
  /// eligibility checks should suppress new input, not the release of input
  /// this client already pressed; a rejected terminal event leaves the remote
  /// app with a held touch / unintended long-press.
  ///
  /// The payload position is NOT ignored by the receiver: TOUCH_PAN_END
  /// overwrites the shared mouseX/mouseY with it, and subsequent
  /// positionless events (button down/up are encoded with x=0,y=0; Android
  /// only updates the position on a move) act at that stored position — so
  /// an unmapped controller-canvas coordinate would relocate the remote
  /// pointer. Send the receiver-position mirror instead
  /// ([_trackpadPanPos]): it replays the receiver's exact arithmetic — the
  /// mapped pan_start payload, then the same subtract-and-clamp per queued
  /// pan_update — so gestures that pin the top/left edge and reverse stay
  /// in sync.
  void _queuePanEndUnconditionally() {
    // Null is unreachable while _trackpadPanOpen is true: opening requires a
    // queued pan_start, which seeded the mirror. If it is ever null, sending
    // (0,0) would relocate the receiver's pointer to the top-left — make the
    // invariant break loud rather than silently misplacing the cursor.
    final pos = _trackpadPanPos;
    final Offset end;
    if (pos == null) {
      debugPrint(
          '[InputModel] pan_end with a null position mirror, sending (0,0)');
      end = Offset.zero;
    } else {
      end = Offset(pos.x.toDouble(), pos.y.toDouble());
    }
    final msg =
        json.encode(modify(PointerEventToRust('touch', kMouseEventTypePanEnd, {
      'x': end.dx.toInt(),
      'y': end.dy.toInt(),
    }).toJson()));
    final gen = _panEventGeneration;
    _panEventChain = _panEventChain.then((_) async {
      if (gen != _panEventGeneration) return;
      try {
        await bind.sessionSendPointer(sessionId: sessionId, msg: msg)
            .timeout(const Duration(seconds: 10));
      } catch (e) {
        debugPrint('[InputModel] failed to send pan event PanEnd: $e');
      }
    });
  }

  /// [FIX #15630] Drop every piece of synthetic-trackpad gesture state at a
  /// session boundary.
  ///
  /// On mobile the `FFI` (and therefore this `InputModel`) is permanent and
  /// the session ID is a constant, so a session that ends mid-gesture — the
  /// native trackpad drag's "end" callback never arriving because the remote
  /// page is gone — would leak the latch into the next connection:
  /// [_beginTrackpadTwoFinger] early-returns on the stale latch, leaving
  /// [_trackpadPanOpen] set, so the next gesture emits pan_update/pan_end
  /// with no pan_start. That also defeats the receiver's stale-stroke
  /// recovery, which only runs in its TOUCH_PAN_START handler. The stale
  /// latch additionally freezes the trackpad's hover-driven cursor motion
  /// (onPointHoverImage returns early while it is set).
  ///
  /// Any pan already opened is abandoned, not flushed: the mobile remote page
  /// dispatches `sessionClose` before `FFI.close()`, so a send from here would
  /// be too late anyway, and the receiver discards the stale stroke on the
  /// next pan_start.
  ///
  /// This does NOT invalidate already queued sends — see
  /// [invalidateQueuedPanEvents], which is the session *start* boundary.
  void resetTrackpadGestureState() {
    _trackpadTwoFinger = false;
    _trackpadPanOpen = false;
    _trackpadPanPos = null;
    _trackpadPanStartPos = Offset.zero;
    _trackpadScrollUnsent = Offset.zero;
  }

  /// [FIX #15630] Abandon pan sends queued by a previous session.
  ///
  /// Deliberately separate from [resetTrackpadGestureState] and called only at
  /// session *start*, not at teardown. The mobile session ID is a constant, so
  /// the only moment a stale send becomes harmful is once `sessionAddSync` has
  /// installed the next connection — which happens after this runs. Bumping at
  /// teardown instead would gain nothing and could discard a pan_end that a
  /// just-completed gesture queued but whose predecessors are still draining,
  /// leaving the peer with a held touch — the exact release
  /// [_queuePanEndUnconditionally] exists to guarantee.
  ///
  /// [_panEventChain] is deliberately NOT replaced here. The generation check
  /// only stops a closure that has not yet reached the bridge; one that already
  /// called `sessionSendPointer` has submitted an frb Normal task that no Dart
  /// state can recall, and the pinned frb 1.80.1 executor is a worker pool with
  /// no completion-order barrier. Keeping the chain is that barrier: each link
  /// awaits the task's completion Future, so the next session's first send is
  /// submitted only after every task submitted by the previous one has already
  /// run, and a delayed stale event can never interleave with a new gesture.
  /// (A stale event that lands before any new gesture is separately made inert
  /// by the receiver, which ignores TOUCH_PAN_UPDATE/END with no open pan.)
  void invalidateQueuedPanEvents() {
    _panEventGeneration++;
  }

  bool _checkPeerControlProtected(double x, double y) {
    if (isViewOnly && showMyCursor) {
      lastMousePos = ui.Offset(x, y);
      return false;
    }

    final cursorModel = parent.target!.cursorModel;
    if (cursorModel.isPeerControlProtected) {
      lastMousePos = ui.Offset(x, y);
      return true;
    }

    if (!cursorModel.gotMouseControl) {
      bool selfGetControl =
          (x - lastMousePos.dx).abs() > kMouseControlDistance ||
              (y - lastMousePos.dy).abs() > kMouseControlDistance;
      if (selfGetControl) {
        cursorModel.gotMouseControl = true;
      } else {
        lastMousePos = ui.Offset(x, y);
        return true;
      }
    }
    lastMousePos = ui.Offset(x, y);
    return false;
  }

  Map<String, dynamic>? processEventToPeer(
    Map<String, dynamic> evt,
    Offset offset, {
    bool onExit = false,
    bool moveCanvas = true,
    bool edgeScroll = false,
  }) {
    if (isViewCamera) return null;
    final buttons = evt['buttons'];
    final isMatchingMouseUp = (isDesktop || isWebDesktop) &&
        evt['type'] == _kMouseEventUp &&
        buttons is int &&
        mouseButtonsToPeer(buttons).isNotEmpty &&
        _pressedMouseButtons & buttons != 0;
    double x = offset.dx;
    double y = max(0.0, offset.dy);
    // Cursor ownership may change between a forwarded down and its up.
    if (_checkPeerControlProtected(x, y) && !isMatchingMouseUp) {
      return null;
    }

    var type = kMouseEventTypeDefault;
    var isMove = false;
    switch (evt['type']) {
      case _kMouseEventDown:
        type = kMouseEventTypeDown;
        break;
      case _kMouseEventUp:
        type = kMouseEventTypeUp;
        break;
      case _kMouseEventMove:
        _pointerMovedAfterEnter = true;
        isMove = true;
        break;
      default:
        return null;
    }
    evt['type'] = type;

    if (type == kMouseEventTypeDown && !_pointerMovedAfterEnter) {
      // Move mouse to the position of the down event first.
      lastMousePos = ui.Offset(x, y);
      refreshMousePos();
    }

    final pos = handlePointerDevicePos(
      kPointerEventKindMouse,
      x,
      y,
      isMove,
      type,
      onExit: onExit,
      buttons: evt['buttons'],
      moveCanvas: moveCanvas,
      edgeScroll: edgeScroll,
    );
    if (pos == null) {
      return null;
    }
    if (isMatchingMouseUp) {
      _pressedMouseButtons &= ~buttons;
    }
    if (type != '') {
      evt['x'] = '0';
      evt['y'] = '0';
    } else {
      evt['x'] = '${pos.x.toInt()}';
      evt['y'] = '${pos.y.toInt()}';
    }

    if (buttons is int) {
      evt['buttons'] = mouseButtonsToPeer(buttons);
      if ((isDesktop || isWebDesktop) &&
          type == kMouseEventTypeDown &&
          evt['buttons'] != '') {
        _pressedMouseButtons |= buttons;
      }
    } else {
      // Log warning if buttons exists but is not an int (unexpected caller).
      // Keep empty string fallback for missing buttons to preserve move/hover behavior.
      if (buttons != null) {
        debugPrint(
            '[InputModel] processEventToPeer: unexpected buttons type: ${buttons.runtimeType}, value: $buttons');
      }
      evt['buttons'] = '';
    }
    return evt;
  }

  Map<String, dynamic>? handleMouse(
    Map<String, dynamic> evt,
    Offset offset, {
    bool onExit = false,
    bool moveCanvas = true,
    bool edgeScroll = false,
  }) {
    final evtToPeer = processEventToPeer(evt, offset,
        onExit: onExit, moveCanvas: moveCanvas, edgeScroll: edgeScroll);
    if (evtToPeer != null) {
      bind.sessionSendMouse(
          sessionId: sessionId, msg: json.encode(modify(evtToPeer)));
    }
    return evtToPeer;
  }

  Point? handlePointerDevicePos(
    String kind,
    double x,
    double y,
    bool isMove,
    String evtType, {
    bool onExit = false,
    int buttons = kPrimaryMouseButton,
    bool moveCanvas = true,
    bool edgeScroll = false,
  }) {
    final ffiModel = parent.target!.ffiModel;
    CanvasCoords canvas =
        CanvasCoords.fromCanvasModel(parent.target!.canvasModel);
    Rect? rect = ffiModel.rect;

    if (isMove) {
      if (_remoteWindowCoords.isNotEmpty &&
          _windowRect != null &&
          !_isInCurrentWindow(x, y)) {
        final coords =
            findRemoteCoords(x, y, _remoteWindowCoords, devicePixelRatio);
        if (coords != null) {
          isMove = false;
          canvas = coords.canvas;
          rect = coords.remoteRect;
          x -= isWindows
              ? coords.relativeOffset.dx / devicePixelRatio
              : coords.relativeOffset.dx;
          y -= isWindows
              ? coords.relativeOffset.dy / devicePixelRatio
              : coords.relativeOffset.dy;
        }
      }
    }

    y -= CanvasModel.topToEdge;
    x -= CanvasModel.leftToEdge;
    if (isMove) {
      final canvasModel = parent.target!.canvasModel;

      if (edgeScroll) {
        canvasModel.edgeScrollMouse(x, y);
      } else if (moveCanvas) {
        canvasModel.moveDesktopMouse(x, y);
      }

      canvasModel.updateLocalCursor(x, y);
    }

    return _handlePointerDevicePos(
      kind,
      x,
      y,
      isMove,
      canvas,
      rect,
      evtType,
      onExit: onExit,
      buttons: buttons,
    );
  }

  bool _isInCurrentWindow(double x, double y) {
    var w = _windowRect!.width;
    var h = _windowRect!.height;
    if (isWindows) {
      w /= devicePixelRatio;
      h /= devicePixelRatio;
    }
    return x >= 0 && y >= 0 && x <= w && y <= h;
  }

  static RemoteWindowCoords? findRemoteCoords(double x, double y,
      List<RemoteWindowCoords> remoteWindowCoords, double devicePixelRatio) {
    if (isWindows) {
      x *= devicePixelRatio;
      y *= devicePixelRatio;
    }
    for (final c in remoteWindowCoords) {
      if (x >= c.relativeOffset.dx &&
          y >= c.relativeOffset.dy &&
          x <= c.relativeOffset.dx + c.windowRect.width &&
          y <= c.relativeOffset.dy + c.windowRect.height) {
        return c;
      }
    }
    return null;
  }

  Point? _handlePointerDevicePos(
    String kind,
    double x,
    double y,
    bool moveInCanvas,
    CanvasCoords canvas,
    Rect? rect,
    String evtType, {
    bool onExit = false,
    int buttons = kPrimaryMouseButton,
  }) {
    if (rect == null) {
      return null;
    }

    final nearThr = 3;
    var nearRight = (canvas.size.width - x) < nearThr;
    var nearBottom = (canvas.size.height - y) < nearThr;
    final imageWidth = rect.width * canvas.scale;
    final imageHeight = rect.height * canvas.scale;
    if (canvas.scrollStyle != ScrollStyle.scrollauto) {
      x += imageWidth * canvas.scrollX;
      y += imageHeight * canvas.scrollY;

      // boxed size is a center widget
      if (canvas.size.width > imageWidth) {
        x -= ((canvas.size.width - imageWidth) / 2);
      }
      if (canvas.size.height > imageHeight) {
        y -= ((canvas.size.height - imageHeight) / 2);
      }
    } else {
      x -= canvas.x;
      y -= canvas.y;
    }

    x /= canvas.scale;
    y /= canvas.scale;
    if (canvas.scale > 0 && canvas.scale < 1) {
      final step = 1.0 / canvas.scale - 1;
      if (nearRight) {
        x += step;
      }
      if (nearBottom) {
        y += step;
      }
    }
    x += rect.left;
    y += rect.top;

    if (onExit) {
      final pos = setNearestEdge(x, y, rect);
      x = pos.dx;
      y = pos.dy;
    }

    return InputModel.getPointInRemoteRect(
        true, peerPlatform, kind, evtType, x, y, rect,
        buttons: buttons);
  }

  static Point<double>? getPointInRemoteRect(
      bool isLocalDesktop,
      String? peerPlatform,
      String kind,
      String evtType,
      double evtX,
      double evtY,
      Rect rect,
      {int buttons = kPrimaryMouseButton}) {
    double minX = rect.left;
    // https://github.com/rustdesk/rustdesk/issues/6678
    // For Windows, [0,maxX], [0,maxY] should be set to enable window snapping.
    double maxX = (rect.left + rect.width) -
        (peerPlatform == kPeerPlatformWindows ? 0 : 1);
    double minY = rect.top;
    double maxY = (rect.top + rect.height) -
        (peerPlatform == kPeerPlatformWindows ? 0 : 1);
    evtX = InputModel.tryGetNearestRange(evtX, minX, maxX, 5);
    evtY = InputModel.tryGetNearestRange(evtY, minY, maxY, 5);
    if (isLocalDesktop) {
      if (kind == kPointerEventKindMouse) {
        if (evtX < minX || evtY < minY || evtX > maxX || evtY > maxY) {
          // If left mouse up, no early return.
          if (!(buttons == kPrimaryMouseButton &&
              evtType == kMouseEventTypeUp)) {
            return null;
          }
        }
      }
    } else {
      bool evtXInRange = evtX >= minX && evtX <= maxX;
      bool evtYInRange = evtY >= minY && evtY <= maxY;
      if (!(evtXInRange || evtYInRange)) {
        return null;
      }
      if (evtX < minX) {
        evtX = minX;
      } else if (evtX > maxX) {
        evtX = maxX;
      }
      if (evtY < minY) {
        evtY = minY;
      } else if (evtY > maxY) {
        evtY = maxY;
      }
    }

    return Point(evtX, evtY);
  }

  /// Web only
  void listenToMouse(bool yesOrNo) {
    if (yesOrNo) {
      platformFFI.startDesktopWebListener();
    } else {
      platformFFI.stopDesktopWebListener();
    }
  }

  void onMobileBack() {
    final minBackButtonVersion = "1.3.8";
    final peerVersion =
        parent.target?.ffiModel.pi.version ?? minBackButtonVersion;
    var btn = MouseButtons.back;
    // For compatibility with old versions
    if (versionCmp(peerVersion, minBackButtonVersion) < 0) {
      btn = MouseButtons.right;
    }
    tap(btn);
  }

  void onMobileHome() => tap(MouseButtons.wheel);
  Future<void> onMobileApps() async {
    sendMouse('down', MouseButtons.wheel);
    await Future.delayed(const Duration(milliseconds: 500));
    sendMouse('up', MouseButtons.wheel);
  }

  // Simulate a key press event.
  // `usbHidUsage` is the USB HID usage code of the key.
  Future<void> tapHidKey(int usbHidUsage) async {
    newKeyboardMode(kKeyFlutterKey, usbHidUsage, true, false);
    await Future.delayed(Duration(milliseconds: 100));
    newKeyboardMode(kKeyFlutterKey, usbHidUsage, false, false);
  }

  Future<void> onMobileVolumeUp() async =>
      await tapHidKey(PhysicalKeyboardKey.audioVolumeUp.usbHidUsage & 0xFFFF);
  Future<void> onMobileVolumeDown() async =>
      await tapHidKey(PhysicalKeyboardKey.audioVolumeDown.usbHidUsage & 0xFFFF);
  Future<void> onMobilePower() async =>
      await tapHidKey(PhysicalKeyboardKey.power.usbHidUsage & 0xFFFF);
}
