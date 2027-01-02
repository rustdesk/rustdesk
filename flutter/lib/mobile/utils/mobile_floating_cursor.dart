import 'package:flutter/services.dart';

class MobileFloatingCursor {
  // Relative navigation cannot use the remote editor's unavailable font metrics.
  static const characterStep = 12.0;
  Offset? _origin;

  void reset() => _origin = null;

  Iterable<String> update(RawFloatingCursorPoint point) sync* {
    if (point.state == FloatingCursorDragState.Start) {
      _origin = point.offset;
      return;
    }
    if (point.state == FloatingCursorDragState.End) {
      reset();
      return;
    }
    final origin = _origin;
    if (origin == null) return;
    // Vertical drift must not recall shell history while moving the caret.
    final columns = ((point.offset!.dx - origin.dx) / characterStep).truncate();
    _origin = origin.translate(columns * characterStep, 0);
    for (var index = 0; index < columns.abs(); index++) {
      yield columns < 0 ? 'VK_LEFT' : 'VK_RIGHT';
    }
  }
}
