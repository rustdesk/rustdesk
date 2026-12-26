import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show StringCharacters;

import 'mobile_ime_edit.dart';

class MobileImeInput {
  MobileImeInput({this.forwardComposing = false});

  final bool forwardComposing;

  // iOS needs nonempty input for Backspace. A word separator keeps this owned
  // character outside Korean recomposition; a zero-width character does not.
  static const boundary = ' ';
  static const initialValue = TextEditingValue(
    text: boundary,
    selection: TextSelection.collapsed(offset: boundary.length),
  );

  TextEditingValue value = initialValue;
  String _sent = '';
  int _sentCursor = 0;
  int? _boundaryOffset = 0;

  bool get hasSentText => _sent.isNotEmpty;

  bool get composing =>
      value.isComposingRangeValid && !value.composing.isCollapsed;

  void reset() {
    value = initialValue;
    _sent = '';
    _sentCursor = 0;
    _boundaryOffset = 0;
  }

  MobileImeEdit update(List<TextEditingDelta> deltas) {
    var deletedBoundary = false;
    final hadBoundary = _boundaryOffset == 0;
    for (var index = 0; index < deltas.length; index++) {
      final delta = deltas[index];
      _alignPlatformText(delta.oldText);
      deletedBoundary |= _boundaryOffset == 0 &&
          (!forwardComposing || value.selection.isCollapsed) &&
          value.selection.end == boundary.length &&
          delta is TextEditingDeltaDeletion &&
          delta.deletedRange == const TextRange(start: 0, end: boundary.length);
      _trackBoundary(delta);
      if (hadBoundary &&
          _boundaryOffset == null &&
          _restoresBoundary(deltas, index)) {
        _boundaryOffset = 0;
      }
      value = delta.apply(value);
    }
    final syncCursor = _normalizeBoundaryCursor();
    final hold = composing && !forwardComposing;
    if (hold && value.composing.end < value.text.length) {
      return const MobileImeEdit();
    }
    var target =
        hold ? value.text.substring(0, value.composing.start) : value.text;
    final boundaryOffset = _boundaryOffset;
    if (boundaryOffset != null && boundaryOffset < target.length) {
      target = target.replaceRange(
          boundaryOffset, boundaryOffset + boundary.length, '');
    }
    if (hold && _sent.startsWith(target)) return const MobileImeEdit();
    final sync = _boundaryOffset == null &&
        (!composing || (forwardComposing && deletedBoundary));
    final cursor = _cursor(target);
    final edit = _difference(target, cursor,
        deletedBoundary: deletedBoundary && sync, sync: sync || syncCursor);
    _sent = target;
    _sentCursor = cursor;
    if (sync) {
      value = _withBoundary(value);
      _boundaryOffset = 0;
    }
    return edit;
  }

  bool _normalizeBoundaryCursor() {
    if (composing ||
        _boundaryOffset != 0 ||
        !value.selection.isCollapsed ||
        value.selection.extentOffset != 0) {
      return false;
    }
    // Both sides of the owned boundary map to the same remote caret.
    value = value.copyWith(
        selection: const TextSelection.collapsed(offset: boundary.length));
    return true;
  }

  bool _restoresBoundary(List<TextEditingDelta> deltas, int index) {
    if (index + 1 >= deltas.length) return false;
    final delta = deltas[index];
    final next = deltas[index + 1];
    // UIKit recomposition can delete the whole buffer, then reinsert its word
    // separator and the edited word separately in the same native transaction.
    return delta is TextEditingDeltaInsertion &&
        delta.oldText.isEmpty &&
        delta.textInserted == boundary &&
        next is TextEditingDeltaInsertion &&
        next.oldText == boundary &&
        next.insertionOffset == boundary.length;
  }

  void _alignPlatformText(String oldText) {
    if (oldText == value.text) return;
    // An already queued native edit can precede the restored boundary.
    if (_boundaryOffset == 0 && value.text == boundary + oldText) {
      _boundaryOffset = null;
      return;
    }
    throw StateError('IME edit does not match the current input context');
  }

  void _trackBoundary(TextEditingDelta delta) {
    final offset = _boundaryOffset;
    if (offset == null || delta is TextEditingDeltaNonTextUpdate) return;
    final (range, inserted) = switch (delta) {
      TextEditingDeltaInsertion d => (
          TextRange.collapsed(d.insertionOffset),
          d.textInserted.length
        ),
      TextEditingDeltaDeletion d => (d.deletedRange, 0),
      TextEditingDeltaReplacement d => (
          d.replacedRange,
          d.replacementText.length
        ),
      _ => throw StateError('Unsupported IME edit'),
    };
    // Flutter can minimize a replacement into an insertion when the selected
    // prefix is identical. It still replaces the selected owned boundary.
    final selection = value.selection;
    final selectedBoundary = selection.isValid &&
        selection.start <= offset &&
        selection.end > offset;
    if (selectedBoundary || (range.start <= offset && range.end > offset)) {
      _boundaryOffset = null;
    } else if (range.end <= offset) {
      _boundaryOffset = offset + inserted - range.end + range.start;
    }
  }

  int _cursor(String target) {
    final selection = value.selection;
    if ((composing && !forwardComposing) ||
        !selection.isValid ||
        !selection.isCollapsed) {
      return target.characters.length;
    }
    var offset = selection.extentOffset;
    final boundaryOffset = _boundaryOffset;
    if (boundaryOffset != null && offset > boundaryOffset) {
      offset -= boundary.length;
    }
    return target.substring(0, offset).characters.length;
  }

  int _commonPrefix(List<String> before, List<String> after) {
    var i = 0;
    while (i < before.length && i < after.length && before[i] == after[i]) {
      i++;
    }
    return i;
  }

  MobileImeEdit _difference(String target, int cursor,
      {required bool deletedBoundary, required bool sync}) {
    if (target == _sent) {
      return MobileImeEdit(
          moveBefore: deletedBoundary ? -_sentCursor : cursor - _sentCursor,
          backspaces: deletedBoundary ? 1 : 0,
          moveAfter: deletedBoundary ? cursor : 0,
          syncPlatform: sync);
    }
    final before = _sent.characters.toList();
    final after = target.characters.toList();
    final atEnd = _sentCursor == before.length && cursor == after.length;
    final prefix = atEnd ? _sent : before.take(_sentCursor).join();
    final next = atEnd ? target : after.take(cursor).join();
    final sameSuffix = atEnd ||
        _sent.substring(prefix.length) == target.substring(next.length);
    // A mark can extend a grapheme that remote Backspace only partly deletes.
    if (!deletedBoundary && sameSuffix && next.startsWith(prefix)) {
      return MobileImeEdit(
          text: next.substring(prefix.length), syncPlatform: sync);
    }
    final common = deletedBoundary ? 0 : _commonPrefix(before, after);
    // Repeated characters in the suffix can extend the common prefix past the caret.
    final start = sameSuffix && cursor < common ? cursor : common;
    final end = sameSuffix ? _sentCursor : before.length;
    final canSplit = before.getRange(start, end).any((g) => g.runes.length > 1);
    if (canSplit &&
        (!deletedBoundary || target.isEmpty) &&
        (sameSuffix ? prefix.startsWith(next) : _sent.startsWith(target))) {
      final deletion = MobileImeEdit.deletion(before, start, end);
      return MobileImeEdit(
          moveBefore: end - _sentCursor,
          backspaces: deletion.backspaces + (deletedBoundary ? 1 : 0),
          moveAfter: sameSuffix ? 0 : cursor - after.length,
          syncPlatform: sync,
          resetContext: !composing);
    }
    return _differenceAtCursor(before, after, start,
        keepSuffix: !atEnd || deletedBoundary || canSplit,
        cursor: cursor,
        sync: sync,
        deletedBoundary: deletedBoundary);
  }

  MobileImeEdit _differenceAtCursor(
      List<String> before, List<String> after, int common,
      {required int cursor,
      required bool keepSuffix,
      required bool sync,
      required bool deletedBoundary}) {
    var oldEnd = before.length;
    var newEnd = after.length;
    while (keepSuffix &&
        oldEnd > common &&
        newEnd > common &&
        before[oldEnd - 1] == after[newEnd - 1]) {
      oldEnd--;
      newEnd--;
    }
    var text = after.sublist(common, newEnd).join();
    var backspaces = oldEnd - common;
    var base = deletedBoundary || backspaces == 0 ? '' : before[common];
    var removedAccent = false;
    if (base.isNotEmpty && text.startsWith(base)) {
      backspaces--;
    } else if (base.runes.length > 1) {
      // Only Thai marks are known to leave the base intact in longer edits.
      final mark = backspaces == 1 && newEnd == common + 1
          ? r'(?!\p{Variation_Selector})\p{M}$'
          : r'(?=\p{Script=Thai})\p{M}$';
      base = base.replaceFirst(RegExp(mark, unicode: true), '');
      // Some editors erase the Latin letter with its accent. A later
      // replacement must not count that letter and erase preceding text.
      removedAccent = text.startsWith(base) &&
          RegExp(r'^\p{Script=Latin}', unicode: true).hasMatch(base);
    }
    if (text.startsWith(base)) text = text.substring(base.length);
    final deletion =
        MobileImeEdit.deletion(before, oldEnd - backspaces, oldEnd);
    final mayUnindent = !composing && deletion.mayUnindent;
    // After unindenting, another Left can enter the previous line.
    final skipLeft = mayUnindent && text.isEmpty && cursor < newEnd;
    return MobileImeEdit(
      moveBefore: oldEnd - _sentCursor,
      backspaces: deletion.backspaces + (deletedBoundary ? 1 : 0),
      text: text,
      moveAfter: skipLeft ? 0 : cursor - newEnd,
      syncPlatform: sync,
      resetContext: mayUnindent || (!composing && removedAccent),
    );
  }

  TextEditingValue _withBoundary(TextEditingValue next) {
    final selection = next.selection;
    return next.copyWith(
      text: boundary + next.text,
      selection: selection.isValid
          ? selection.copyWith(
              baseOffset: selection.baseOffset + boundary.length,
              extentOffset: selection.extentOffset + boundary.length)
          : TextSelection.collapsed(offset: boundary.length + next.text.length),
      composing: next.isComposingRangeValid && !next.composing.isCollapsed
          ? TextRange(
              start: next.composing.start + boundary.length,
              end: next.composing.end + boundary.length)
          : TextRange.empty,
    );
  }

  TextEditingDelta backspace() {
    final selection = value.selection;
    final end = selection.isValid ? selection.end : value.text.length;
    var start = selection.isValid ? selection.start : end;
    if (start == end && start > 0) {
      start -= value.text.substring(0, start).characters.last.length;
    }
    final range = TextRange(start: start, end: end);
    return TextEditingDeltaDeletion(
      oldText: value.text,
      deletedRange: range,
      selection: TextSelection.collapsed(offset: start),
      composing: value.replaced(range, '').composing,
    );
  }

  TextEditingDelta commit() => TextEditingDeltaNonTextUpdate(
      oldText: value.text,
      selection: value.selection,
      composing: TextRange.empty);
}
