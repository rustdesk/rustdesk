/// Decides when the iOS client sends the local pasteboard text to the peer.
///
/// The remote page calls [check] when the session starts and each time the app
/// returns to the foreground, as the Android client does. Only pasteboard
/// metadata (the change counter and whether it holds text) is read on every
/// call; the text itself, which may show the iOS paste permission prompt, is
/// read only after the counter moved and only if clipboard sync is allowed.
class IOSClipboardSync {
  IOSClipboardSync({
    required this.getChangeCount,
    required this.hasText,
    required this.getText,
    required this.send,
    required this.canSend,
    required this.peerChangeCount,
    required this.isApplyingPeerClipboard,
  });

  /// UIPasteboard.general.changeCount, or null if it cannot be read.
  final Future<int?> Function() getChangeCount;

  /// UIPasteboard.general.hasStrings, or null if it cannot be read.
  final Future<bool?> Function() hasText;

  /// The pasteboard text, or null if there is none or reading it was denied.
  final Future<String?> Function() getText;

  /// Sends the text to the peer as clipboard data.
  final Future<void> Function(String text) send;

  /// Whether text clipboard sync is allowed now: logged in, a remote control
  /// session, clipboard and keyboard permitted, not view-only or disabled.
  final bool Function() canSend;

  /// The change count left by the last text applied from the peer.
  final int? Function() peerChangeCount;

  /// True while text received from the peer is being written to the pasteboard.
  final bool Function() isApplyingPeerClipboard;

  int? _lastChangeCount;
  bool _busy = false;

  /// Sends the pasteboard text if it changed since the last check.
  /// Returns true if text was sent.
  Future<bool> check() async {
    if (_busy) return false;
    _busy = true;
    try {
      // Wait until text from the peer is applied and its change count known.
      if (isApplyingPeerClipboard()) return false;
      final count = await getChangeCount();
      if (count == null || count == _lastChangeCount) return false;
      if (isApplyingPeerClipboard()) return false;
      final isFirstCheck = _lastChangeCount == null;
      // Recorded before the text is read, so a denied paste prompt is not
      // shown again on every return to the app; copying again retries.
      _lastChangeCount = count;
      // What was in the pasteboard before the session started is not sent,
      // as on desktop clients without the sync-init-clipboard option: it may be
      // a password or code the user copied for something else.
      if (isFirstCheck) return false;
      if (count == peerChangeCount()) return false;
      // A change found while sync is not allowed is skipped for good, so it is
      // not sent at a later check when sync is allowed again.
      if (!canSend()) return false;
      // Fail closed: if this cannot be checked, do not read the pasteboard.
      if (await hasText() != true) return false;
      // Sync may have stopped being allowed while hasStrings was read.
      if (!canSend() || isApplyingPeerClipboard()) return false;
      final text = await getText();
      if (text == null || text.isEmpty) return false;
      // The pasteboard may have changed while it was read, for example by text
      // arriving from the peer, or the session may have ended while the iOS
      // paste prompt was shown. The next check handles the newer content.
      if (await getChangeCount() != count ||
          isApplyingPeerClipboard() ||
          !canSend()) {
        return false;
      }
      await send(text);
      return true;
    } finally {
      _busy = false;
    }
  }
}
