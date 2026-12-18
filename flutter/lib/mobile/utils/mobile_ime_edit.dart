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
    bool isIndent(String c) => c == ' ' || c == '\t';
    final indent = before.take(end).takeWhile(isIndent);
    final indentEnd = indent.length;
    if (indentEnd <= start) {
      return (backspaces: end - start, mayUnindent: false);
    }
    // After deleting a word, unindent may also consume the whitespace
    // just beyond the deleted range.
    final moreIndent = end < before.length && isIndent(before[end]);
    if (!indent.contains(' ')) {
      // Unindenting can turn a remaining Tab into spaces.
      return (backspaces: end - start, mayUnindent: start > 0 || moreIndent);
    }
    return (
      backspaces: end - indentEnd + 1,
      mayUnindent: indentEnd > 1 || moreIndent,
    );
  }
}
