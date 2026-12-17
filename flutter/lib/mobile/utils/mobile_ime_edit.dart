class MobileImeEdit {
  const MobileImeEdit(
      {this.text = '',
      this.backspaces = 0,
      this.moveBefore = 0,
      this.moveAfter = 0,
      this.syncPlatform = false,
      this.resetContext = false});

  final String text;
  final int backspaces;
  final int moveBefore;
  final int moveAfter;
  final bool syncPlatform;
  final bool resetContext;

  // One Backspace can erase an entire indent. Moving left and deleting
  // forward can instead erase existing text in a right-to-left paragraph.
  static ({int backspaces, bool mayUnindent}) deletion(
      List<String> before, int start, int end) {
    final count = end - start;
    if (count == 0 ||
        before[start] != ' ' ||
        before.take(start).any((c) => c != ' ')) {
      return (backspaces: count, mayUnindent: false);
    }
    final spaces =
        before.getRange(start, end).takeWhile((c) => c == ' ').length;
    return (backspaces: count - spaces + 1, mayUnindent: start + spaces > 1);
  }
}
