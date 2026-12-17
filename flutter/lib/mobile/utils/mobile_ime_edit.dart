class MobileImeEdit {
  const MobileImeEdit(
      {this.text = '',
      this.backspaces = 0,
      this.forwardDeletes = 0,
      this.moveBefore = 0,
      this.moveAfter = 0,
      this.syncPlatform = false,
      this.resetContext = false});

  final String text;
  final int backspaces;
  final int forwardDeletes;
  final int moveBefore;
  final int moveAfter;
  final bool syncPlatform;
  final bool resetContext;

  // Code editors can erase an entire indentation level with one Backspace.
  // Delete the affected spaces from the left to avoid crossing the line break.
  static int deletedIndent(List<String> before, int start, int end) {
    if (end - start < 2 || before[start] != ' ') return 0;
    if (before.take(start).any((c) => c != ' ')) return 0;
    final spaces =
        before.getRange(start, end).takeWhile((c) => c == ' ').length;
    return spaces > 1 ? spaces : 0;
  }
}
