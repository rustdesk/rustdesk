// Splashtop-style 4 independent movable & resizable mouse pills:
//   [L] (Left Click + Drag-Lock)  [▲] (Wheel Up)  [▼] (Wheel Down)  [R] (Right Click + Mid)
// Plus a compact floating Quick Strip with L/R toggle, size (-/+), Quick-Key Bar,
// 1:1 / Fit Zoom Snap, and Monitor Switcher.

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/shared_state.dart';
import 'package:flutter_hbb/common/widgets/remote_input.dart';
import 'package:flutter_hbb/common/widgets/toolbar.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';

/// Shared UI state for the Splashtop-style overlay controls during a session.
class SplashtopOverlayState {
  final ValueNotifier<bool> showMousePad = ValueNotifier<bool>(true);
  final ValueNotifier<bool> showQuickKeys = ValueNotifier<bool>(false);
  final ValueNotifier<bool> dragLockActive = ValueNotifier<bool>(false);
  final ValueNotifier<double> buttonScale = ValueNotifier<double>(1.0);

  SplashtopOverlayState() {
    _loadScale();
  }

  void _loadScale() {
    try {
      final raw = bind.getLocalFlutterOption(k: 'splashtop-btn-scale');
      if (raw.isNotEmpty) {
        final v = double.tryParse(raw);
        if (v != null) {
          buttonScale.value = v.clamp(0.7, 1.8);
        }
      }
    } catch (_) {}
  }

  void adjustScale(double delta) {
    final next = (buttonScale.value + delta).clamp(0.7, 1.8);
    buttonScale.value = next;
    try {
      bind.setLocalFlutterOption(
        k: 'splashtop-btn-scale',
        v: next.toStringAsFixed(2),
      );
    } catch (_) {}
  }

  void dispose() {
    showMousePad.dispose();
    showQuickKeys.dispose();
    dragLockActive.dispose();
    buttonScale.dispose();
  }
}

/// Hosts 4 independently draggable & resizable pills in a default bottom row:
///   0: L (Left Click + Drag-Lock)
///   1: ▲ (Wheel Up — tap for 1 notch, hold for continuous scroll)
///   2: ▼ (Wheel Down — tap for 1 notch, hold for continuous scroll)
///   3: R (Right Click + Middle Click)
class SplashtopMousePad extends StatelessWidget {
  final FFI ffi;
  final SplashtopOverlayState overlayState;

  const SplashtopMousePad({
    super.key,
    required this.ffi,
    required this.overlayState,
  });

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        _MovablePill(
          ffi: ffi,
          overlayState: overlayState,
          id: 'left',
          slotIndex: 0,
          label: 'L',
          subLabel: 'CLICK',
          kind: _PillKind.left,
        ),
        _MovablePill(
          ffi: ffi,
          overlayState: overlayState,
          id: 'up',
          slotIndex: 1,
          label: '▲',
          subLabel: 'SCROLL',
          kind: _PillKind.scrollUp,
        ),
        _MovablePill(
          ffi: ffi,
          overlayState: overlayState,
          id: 'down',
          slotIndex: 2,
          label: '▼',
          subLabel: 'SCROLL',
          kind: _PillKind.scrollDown,
        ),
        _MovablePill(
          ffi: ffi,
          overlayState: overlayState,
          id: 'right',
          slotIndex: 3,
          label: 'R',
          subLabel: 'MENU',
          kind: _PillKind.right,
        ),
      ],
    );
  }
}

enum _PillKind { left, scrollUp, scrollDown, right }

class _MovablePill extends StatefulWidget {
  final FFI ffi;
  final SplashtopOverlayState overlayState;
  final String id;
  final int slotIndex;
  final String label;
  final String subLabel;
  final _PillKind kind;

  const _MovablePill({
    required this.ffi,
    required this.overlayState,
    required this.id,
    required this.slotIndex,
    required this.label,
    required this.subLabel,
    required this.kind,
  });

  @override
  State<_MovablePill> createState() => _MovablePillState();
}

class _MovablePillState extends State<_MovablePill> {
  static const double _baseW = 68.0;
  static const double _baseGripH = 20.0;
  static const double _baseBtnH = 52.0;
  static const double _baseUtilH = 24.0;
  static const double _edgeMargin = 8.0;
  static const Duration _holdTimeout = Duration(milliseconds: 180);
  static const Duration _scrollRepeat = Duration(milliseconds: 95);

  Offset _position = Offset.zero;
  Offset _lastSavedPos = Offset.zero;
  bool _initialized = false;
  Orientation? _prevOrientation;
  Rect? _lastBlockedRect;

  bool _pressed = false;
  bool _midDown = false;
  bool _remoteDown = false;
  Object? _pressToken;
  Timer? _holdTimer;
  Timer? _scrollTimer;

  InputModel get _input => widget.ffi.inputModel;
  CursorModel get _cursor => widget.ffi.cursorModel;

  double get _s => widget.overlayState.buttonScale.value;
  double get _w => _baseW * _s;
  double get _gripH => _baseGripH * _s;
  double get _btnH => _baseBtnH * _s;
  double get _utilH =>
      (widget.kind == _PillKind.left || widget.kind == _PillKind.right)
          ? _baseUtilH * _s
          : 0.0;
  double get _h => _gripH + _btnH + _utilH;

  @override
  void initState() {
    super.initState();
    widget.overlayState.showMousePad.addListener(_onStateChanged);
    widget.overlayState.dragLockActive.addListener(_onStateChanged);
    widget.overlayState.buttonScale.addListener(_onScaleChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final ori = MediaQuery.of(context).orientation;
      _prevOrientation = ori;
      _restorePosition(ori);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final ori = MediaQuery.of(context).orientation;
    if (_prevOrientation != null && _prevOrientation != ori) {
      _prevOrientation = ori;
      _restorePosition(ori);
    }
  }

  @override
  void dispose() {
    widget.overlayState.showMousePad.removeListener(_onStateChanged);
    widget.overlayState.dragLockActive.removeListener(_onStateChanged);
    widget.overlayState.buttonScale.removeListener(_onScaleChanged);
    _holdTimer?.cancel();
    _scrollTimer?.cancel();
    if (widget.kind == _PillKind.left &&
        (_remoteDown || widget.overlayState.dragLockActive.value)) {
      _remoteDown = false;
      _input.tapUp(MouseButtons.left);
    } else if (widget.kind == _PillKind.right && _remoteDown) {
      _remoteDown = false;
      _input.tapUp(MouseButtons.right);
    }
    if (_midDown) {
      _midDown = false;
      _input.tapUp(MouseButtons.wheel);
    }
    isSpecialHoldDragActive = false;
    _clearBlockedRect();
    _savePosition();
    super.dispose();
  }

  void _onStateChanged() {
    if (!mounted) return;
    setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _updateBlockedRect();
    });
  }

  void _onScaleChanged() {
    if (!mounted) return;
    final size = MediaQuery.of(context).size;
    setState(() => _position = _clampPos(_position, size));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _updateBlockedRect();
    });
  }

  String _posKey(Orientation ori) =>
      'splashtop-pill-${widget.id}-${ori == Orientation.landscape ? 'l' : 'p'}';

  Offset _defaultPosition(Size size) {
    const gap = 8.0;
    final totalW = _w * 4 + gap * 3;
    final startX = max(_edgeMargin, (size.width - totalW) / 2.0);
    final x = startX + widget.slotIndex * (_w + gap);
    final y = size.height - _h - 76.0;
    return _clampPos(Offset(x, y), size);
  }

  void _restorePosition(Orientation ori) {
    final size = MediaQuery.of(context).size;
    Offset target = _defaultPosition(size);
    try {
      final raw = bind.getLocalFlutterOption(k: _posKey(ori));
      if (raw.isNotEmpty) {
        final map = jsonDecode(raw);
        target = Offset(
          (map['x'] as num).toDouble(),
          (map['y'] as num).toDouble(),
        );
        _lastSavedPos = target;
      }
    } catch (_) {}
    target = _clampPos(target, size);
    setState(() {
      _position = target;
      _initialized = true;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _updateBlockedRect();
    });
  }

  void _savePosition() {
    if (_prevOrientation == null) return;
    if ((_position - _lastSavedPos).distanceSquared < 1.0) return;
    try {
      bind.setLocalFlutterOption(
        k: _posKey(_prevOrientation!),
        v: jsonEncode({'x': _position.dx, 'y': _position.dy}),
      );
      _lastSavedPos = _position;
    } catch (_) {}
  }

  Offset _clampPos(Offset p, Size size) {
    final maxX = max(_edgeMargin, size.width - _w - _edgeMargin);
    final maxY = max(_edgeMargin, size.height - _h - _edgeMargin);
    return Offset(p.dx.clamp(_edgeMargin, maxX), p.dy.clamp(_edgeMargin, maxY));
  }

  void _clearBlockedRect() {
    if (_lastBlockedRect != null) {
      _cursor.removeBlockedRect(_lastBlockedRect!);
      _lastBlockedRect = null;
    }
  }

  void _updateBlockedRect() {
    if (!widget.overlayState.showMousePad.value || !_initialized) {
      _clearBlockedRect();
      return;
    }
    _clearBlockedRect();
    final r = Rect.fromLTWH(_position.dx, _position.dy, _w, _h);
    _cursor.addBlockedRect(r);
    _lastBlockedRect = r;
  }

  void _onMainDown(PointerDownEvent e) {
    if (widget.kind == _PillKind.scrollUp ||
        widget.kind == _PillKind.scrollDown) {
      final dir = widget.kind == _PillKind.scrollUp ? 1 : -1;
      setState(() => _pressed = true);
      // Immediate single wheel notch click
      _input.scroll(dir);
      // Continuous scrolling while held down
      _scrollTimer?.cancel();
      _scrollTimer = Timer.periodic(_scrollRepeat, (_) {
        if (!mounted) {
          _scrollTimer?.cancel();
          return;
        }
        _input.scroll(dir);
      });
      return;
    }

    // Left / Right button
    if (widget.kind == _PillKind.left &&
        widget.overlayState.dragLockActive.value) {
      widget.overlayState.dragLockActive.value = false;
      _input.tapUp(MouseButtons.left);
      return;
    }
    final btn =
        widget.kind == _PillKind.left ? MouseButtons.left : MouseButtons.right;
    final tok = Object();
    _pressToken = tok;
    setState(() => _pressed = true);
    _holdTimer?.cancel();
    _holdTimer = Timer(_holdTimeout, () {
      isSpecialHoldDragActive = true;
      () async {
        await _cursor.syncCursorPosition();
        if (!mounted || !identical(_pressToken, tok)) return;
        _remoteDown = true;
        await _input.tapDown(btn);
      }();
      _holdTimer = null;
    });
  }

  void _onMainUp() {
    if (!mounted) return;
    setState(() => _pressed = false);
    if (widget.kind == _PillKind.scrollUp ||
        widget.kind == _PillKind.scrollDown) {
      _scrollTimer?.cancel();
      _scrollTimer = null;
      return;
    }
    final btn =
        widget.kind == _PillKind.left ? MouseButtons.left : MouseButtons.right;
    _pressToken = null;
    if (_holdTimer != null) {
      _holdTimer!.cancel();
      _holdTimer = null;
      _cursor.syncCursorPosition().then((_) async {
        await _input.tapDown(btn);
        await Future.delayed(const Duration(milliseconds: 40));
        await _input.tapUp(btn);
      });
    } else if (_remoteDown) {
      _remoteDown = false;
      _input.tapUp(btn);
    }
    isSpecialHoldDragActive = false;
  }

  void _onMainCancel() {
    if (!mounted) return;
    setState(() => _pressed = false);
    if (widget.kind == _PillKind.scrollUp ||
        widget.kind == _PillKind.scrollDown) {
      _scrollTimer?.cancel();
      _scrollTimer = null;
      return;
    }
    _pressToken = null;
    _holdTimer?.cancel();
    _holdTimer = null;
    if (_remoteDown) {
      final btn =
          widget.kind == _PillKind.left ? MouseButtons.left : MouseButtons.right;
      _remoteDown = false;
      _input.tapUp(btn);
    }
    isSpecialHoldDragActive = false;
  }

  void _toggleDragLock() async {
    final next = !widget.overlayState.dragLockActive.value;
    widget.overlayState.dragLockActive.value = next;
    await _cursor.syncCursorPosition();
    if (next) {
      await _input.tapDown(MouseButtons.left);
    } else {
      await _input.tapUp(MouseButtons.left);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_initialized || !widget.overlayState.showMousePad.value) {
      return const Offstage();
    }
    final accent = Colors.lightBlueAccent;
    final dragLocked = widget.kind == _PillKind.left &&
        widget.overlayState.dragLockActive.value;
    final isActive = _pressed || dragLocked;

    return Positioned(
      left: _position.dx,
      top: _position.dy,
      child: Material(
        color: Colors.transparent,
        child: Container(
          width: _w,
          height: _h,
          decoration: BoxDecoration(
            color: const Color(0xCC141820),
            borderRadius: BorderRadius.circular(13 * _s),
            border: Border.all(
              color: isActive ? accent : Colors.white.withOpacity(0.42),
              width: isActive ? 1.5 : 1.0,
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withOpacity(0.45),
                blurRadius: 8,
                offset: const Offset(0, 3),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(12 * _s),
            child: Column(
              children: [
                // Top grip bar: drag to move this pill anywhere on screen
                Listener(
                  onPointerDown: (_) => _cursor.blockEvents = true,
                  onPointerMove: (e) {
                    final size = MediaQuery.of(context).size;
                    final next = _clampPos(_position + e.delta, size);
                    setState(() => _position = next);
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      if (mounted) _updateBlockedRect();
                    });
                  },
                  onPointerUp: (_) {
                    _cursor.blockEvents = false;
                    _savePosition();
                  },
                  onPointerCancel: (_) {
                    _cursor.blockEvents = false;
                    _savePosition();
                  },
                  child: Container(
                    height: _gripH,
                    width: double.infinity,
                    color: Colors.white.withOpacity(0.11),
                    alignment: Alignment.center,
                    child: Icon(
                      Icons.drag_handle,
                      size: 14 * _s,
                      color: Colors.white.withOpacity(0.75),
                    ),
                  ),
                ),
                // Main action button
                SizedBox(
                  height: _btnH,
                  width: double.infinity,
                  child: Listener(
                    onPointerDown: _onMainDown,
                    onPointerUp: (_) => _onMainUp(),
                    onPointerCancel: (_) => _onMainCancel(),
                    child: Container(
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: isActive
                            ? accent.withOpacity(0.40)
                            : Colors.transparent,
                        border: Border(
                          top: BorderSide(
                            color: Colors.white.withOpacity(0.16),
                            width: 0.8,
                          ),
                        ),
                      ),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Text(
                            widget.label,
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 18 * _s,
                              fontWeight: FontWeight.bold,
                              height: 1.05,
                            ),
                          ),
                          Text(
                            dragLocked ? 'HELD' : widget.subLabel,
                            style: TextStyle(
                              color: dragLocked
                                  ? accent
                                  : Colors.white.withOpacity(0.62),
                              fontSize: 8 * _s,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                // Optional bottom micro-strip: LOCK on L pill, MID on R pill
                if (widget.kind == _PillKind.left)
                  SizedBox(
                    height: _utilH,
                    width: double.infinity,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: _toggleDragLock,
                      child: Container(
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: dragLocked
                              ? accent.withOpacity(0.32)
                              : Colors.white.withOpacity(0.06),
                          border: Border(
                            top: BorderSide(
                              color: Colors.white.withOpacity(0.16),
                              width: 0.8,
                            ),
                          ),
                        ),
                        child: Text(
                          dragLocked ? 'UNLOCK' : 'LOCK',
                          style: TextStyle(
                            color: dragLocked
                                ? accent
                                : Colors.white.withOpacity(0.82),
                            fontSize: 8.5 * _s,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                  ),
                if (widget.kind == _PillKind.right)
                  SizedBox(
                    height: _utilH,
                    width: double.infinity,
                    child: Listener(
                      onPointerDown: (_) {
                        setState(() => _midDown = true);
                        _cursor.syncCursorPosition().then((_) {
                          if (mounted && _midDown) {
                            _input.tapDown(MouseButtons.wheel);
                          }
                        });
                      },
                      onPointerUp: (_) {
                        setState(() => _midDown = false);
                        _input.tapUp(MouseButtons.wheel);
                      },
                      onPointerCancel: (_) {
                        setState(() => _midDown = false);
                        _input.tapUp(MouseButtons.wheel);
                      },
                      child: Container(
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: _midDown
                              ? accent.withOpacity(0.32)
                              : Colors.white.withOpacity(0.06),
                          border: Border(
                            top: BorderSide(
                              color: Colors.white.withOpacity(0.16),
                              width: 0.8,
                            ),
                          ),
                        ),
                        child: Text(
                          'MID',
                          style: TextStyle(
                            color: Colors.white.withOpacity(0.82),
                            fontSize: 8.5 * _s,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Compact floating Splashtop-style quick action pill:
/// - Toggle 4 movable mouse/scroll pills
/// - Resize buttons (- / +)
/// - Toggle Quick-Key Bar (Esc/Tab/Ctrl/Alt/Win/Del/Copy/Paste/Alt+Tab/Arrows)
/// - 1-Tap Zoom Snap (Fit <-> 100%)
/// - 1-Tap Monitor Switcher (when peer has >1 monitor)
/// - Collapse into a tiny corner pill when not needed
class SplashtopQuickStrip extends StatefulWidget {
  final FFI ffi;
  final SplashtopOverlayState overlayState;

  const SplashtopQuickStrip({
    super.key,
    required this.ffi,
    required this.overlayState,
  });

  @override
  State<SplashtopQuickStrip> createState() => _SplashtopQuickStripState();
}

class _SplashtopQuickStripState extends State<SplashtopQuickStrip> {
  bool _collapsed = false;
  bool _zoomed100 = false;

  void _toggleZoomSnap() {
    final c = widget.ffi.canvasModel;
    final dw = c.getDisplayWidth().toDouble();
    final dh = c.getDisplayHeight().toDouble();
    final sz = c.size;
    if (dw <= 0 || dh <= 0 || sz.width <= 0 || sz.height <= 0) return;

    final fitScale = min(sz.width / dw, sz.height / dh);
    final targetScale = _zoomed100 ? fitScale : 1.0;
    final nextX = (sz.width - dw * targetScale) / 2.0;
    final nextY = (sz.height - dh * targetScale) / 2.0;
    c.update(nextX, nextY, targetScale);
    setState(() => _zoomed100 = !_zoomed100);
  }

  void _cycleMonitor() {
    final pi = widget.ffi.ffiModel.pi;
    final privacyMode = PrivacyModeState.find(widget.ffi.id).value;
    if (privacyMode.isNotEmpty &&
        !allowDisplaySwitchInPrivacyMode(pi, privacyMode)) {
      return;
    }
    if (pi.displays.length <= 1) return;
    final cur = pi.currentDisplay < 0 ? 0 : pi.currentDisplay;
    final next = (cur + 1) % pi.displays.length;
    openMonitorInTheSameTab(next, widget.ffi, pi);
    setState(() {});
  }

  void _sendCombo(String modKey, String mainKey) {
    final im = widget.ffi.inputModel;
    if (!im.keyboardInputAllowed) return;
    final isMac = widget.ffi.ffiModel.pi.platform == kPeerPlatformMacOS;
    if (modKey == 'ctrl') {
      if (isMac) {
        final old = im.command;
        im.command = true;
        im.inputKey(mainKey);
        im.command = old;
      } else {
        final old = im.ctrl;
        im.ctrl = true;
        im.inputKey(mainKey);
        im.ctrl = old;
      }
    } else if (modKey == 'alt') {
      final old = im.alt;
      im.alt = true;
      im.inputKey(mainKey);
      im.alt = old;
    }
  }

  Widget _pillBtn({
    required IconData icon,
    String? label,
    bool active = false,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 6),
        decoration: BoxDecoration(
          color: active
              ? Colors.lightBlueAccent.withOpacity(0.32)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon,
                size: 16,
                color: active ? Colors.lightBlueAccent : Colors.white),
            if (label != null) ...[
              const SizedBox(width: 3),
              Text(
                label,
                style: TextStyle(
                  color: active ? Colors.lightBlueAccent : Colors.white,
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _keyChip(String label, VoidCallback onTap, {bool active = false}) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
        decoration: BoxDecoration(
          color: active
              ? Colors.lightBlueAccent.withOpacity(0.40)
              : const Color(0xDD1E2430),
          borderRadius: BorderRadius.circular(7),
          border: Border.all(
            color: active
                ? Colors.lightBlueAccent
                : Colors.white.withOpacity(0.28),
            width: 0.9,
          ),
        ),
        child: Text(
          label,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 11,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pi = widget.ffi.ffiModel.pi;
    final hasMultiMonitor =
        pi.displays.length > 1 && pi.currentDisplay != kAllDisplayValue;
    final im = widget.ffi.inputModel;

    return Stack(
      children: [
        // Top-right compact floating action strip
        Positioned(
          top: 8,
          right: 8,
          child: Material(
            color: Colors.transparent,
            child: ValueListenableBuilder<bool>(
              valueListenable: widget.overlayState.showMousePad,
              builder: (_, showMouse, __) => ValueListenableBuilder<bool>(
                valueListenable: widget.overlayState.showQuickKeys,
                builder: (_, showKeys, __) => Container(
                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                  decoration: BoxDecoration(
                    color: const Color(0xBF141820),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                        color: Colors.white.withOpacity(0.32), width: 0.9),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (!_collapsed) ...[
                        _pillBtn(
                          icon: Icons.mouse,
                          label: 'L/R',
                          active: showMouse,
                          onTap: () => widget.overlayState.showMousePad.value =
                              !showMouse,
                        ),
                        if (showMouse) ...[
                          _pillBtn(
                            icon: Icons.remove,
                            onTap: () => widget.overlayState.adjustScale(-0.15),
                          ),
                          _pillBtn(
                            icon: Icons.add,
                            onTap: () => widget.overlayState.adjustScale(0.15),
                          ),
                        ],
                        _pillBtn(
                          icon: Icons.keyboard_command_key,
                          label: 'Keys',
                          active: showKeys,
                          onTap: () => widget.overlayState.showQuickKeys.value =
                              !showKeys,
                        ),
                        _pillBtn(
                          icon: _zoomed100 ? Icons.fit_screen : Icons.zoom_in,
                          label: _zoomed100 ? 'Fit' : '1:1',
                          active: _zoomed100,
                          onTap: _toggleZoomSnap,
                        ),
                        if (hasMultiMonitor)
                          _pillBtn(
                            icon: Icons.monitor,
                            label:
                                'M${(pi.currentDisplay < 0 ? 0 : pi.currentDisplay) + 1}',
                            onTap: _cycleMonitor,
                          ),
                      ],
                      _pillBtn(
                        icon: _collapsed
                            ? Icons.chevron_left
                            : Icons.chevron_right,
                        onTap: () => setState(() => _collapsed = !_collapsed),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        // Collapsible Splashtop Quick-Key Bar (anchored top-center beneath pill)
        ValueListenableBuilder<bool>(
          valueListenable: widget.overlayState.showQuickKeys,
          builder: (_, showKeys, __) {
            if (!showKeys) return const Offstage();
            return Positioned(
              top: 48,
              left: 8,
              right: 8,
              child: Material(
                color: Colors.transparent,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
                  decoration: BoxDecoration(
                    color: const Color(0xCC11151C),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                        color: Colors.white.withOpacity(0.28), width: 0.9),
                  ),
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        _keyChip('Esc', () => im.inputKey('VK_ESCAPE')),
                        const SizedBox(width: 5),
                        _keyChip('Tab', () => im.inputKey('VK_TAB')),
                        const SizedBox(width: 5),
                        _keyChip('Ctrl', () {
                          setState(() => im.ctrl = !im.ctrl);
                        }, active: im.ctrl),
                        const SizedBox(width: 5),
                        _keyChip('Alt', () {
                          setState(() => im.alt = !im.alt);
                        }, active: im.alt),
                        const SizedBox(width: 5),
                        _keyChip('Win', () {
                          if (!im.keyboardInputAllowed) return;
                          im.inputKey('Meta');
                        }),
                        const SizedBox(width: 5),
                        _keyChip('Del', () => im.inputKey('VK_DELETE')),
                        const SizedBox(width: 5),
                        _keyChip('Ctrl+C', () => _sendCombo('ctrl', 'VK_C')),
                        const SizedBox(width: 5),
                        _keyChip('Ctrl+V', () => _sendCombo('ctrl', 'VK_V')),
                        const SizedBox(width: 5),
                        _keyChip('Alt+Tab', () => _sendCombo('alt', 'VK_TAB')),
                        const SizedBox(width: 5),
                        _keyChip('←', () => im.inputKey('VK_LEFT')),
                        const SizedBox(width: 5),
                        _keyChip('↑', () => im.inputKey('VK_UP')),
                        const SizedBox(width: 5),
                        _keyChip('↓', () => im.inputKey('VK_DOWN')),
                        const SizedBox(width: 5),
                        _keyChip('→', () => im.inputKey('VK_RIGHT')),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ],
    );
  }
}
