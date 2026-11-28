import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../common.dart';
import 'platform_model.dart';

/// Dragging files out of the remote desktop onto the local (macOS) desktop.
///
/// When a drag started on the remote desktop leaves the window, the peer is
/// asked which files are being dragged. It cancels its own drag and sends them
/// through the clipboard file channel; the native side then continues the drag
/// with file promises. When they are dropped, the files are fetched into the
/// drop folder.
class DragOutModel {
  static const MethodChannel _channel = MethodChannel('rustdesk_drag_out');
  static bool _inited = false;
  static SessionID? _sessionId;

  static void _init() {
    if (_inited) return;
    _inited = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'writeDragOut') {
        final dir = call.arguments as String? ?? '';
        final sessionId = _sessionId;
        if (sessionId == null || dir.isEmpty) return false;
        return bind.sessionDragOutWrite(sessionId: sessionId, dir: dir);
      }
      return null;
    });
  }

  /// Returns true if a native drag of the remote files was started.
  static Future<bool> start(SessionID sessionId) async {
    if (!isMacOS) return false;
    _init();
    _sessionId = sessionId;
    if (!bind.sessionDragOutRequest(sessionId: sessionId)) return false;
    // The peer answers within a round trip; give up after 2 seconds.
    for (var i = 0; i < 40; i++) {
      await Future.delayed(const Duration(milliseconds: 50));
      final lines = bind.sessionDragOutPoll(sessionId: sessionId);
      if (lines.isEmpty) continue;
      final items = <Map<String, dynamic>>[];
      for (final line in lines.split('\n')) {
        if (line.length < 3 || line[1] != ':') continue;
        items.add({'name': line.substring(2), 'isDir': line[0] == 'd'});
      }
      if (items.isEmpty) return false;
      try {
        return await _channel.invokeMethod<bool>('startDragOut', items) ??
            false;
      } catch (e) {
        debugPrint('drag out: failed to start the native drag: $e');
        return false;
      }
    }
    return false;
  }
}
