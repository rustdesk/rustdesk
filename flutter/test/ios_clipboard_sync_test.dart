import 'package:flutter_hbb/mobile/ios_clipboard_sync.dart';
import 'package:flutter_test/flutter_test.dart';

class _Pasteboard {
  int changeCount = 10;
  String text = 'copied before the session';
  int? peerChangeCount;
  final sent = <String>[];

  void copy(String value) {
    changeCount++;
    text = value;
  }

  IOSClipboardSync sync() => IOSClipboardSync(
        getChangeCount: () async => changeCount,
        hasText: () async => text.isNotEmpty,
        getText: () async => text,
        send: (t) async => sent.add(t),
        canSend: () => true,
        peerChangeCount: () => peerChangeCount,
        isApplyingPeerClipboard: () => false,
      );
}

void main() {
  test('text copied on the iPhone during the session is sent once', () async {
    final pb = _Pasteboard();
    final sync = pb.sync();
    await sync.check();
    pb.copy('hello');
    await sync.check();
    await sync.check();
    expect(pb.sent, ['hello']);
  });

  test('what was copied before the session is not sent', () async {
    final pb = _Pasteboard();
    final sync = pb.sync();
    await sync.check();
    await sync.check();
    expect(pb.sent, isEmpty);
  });

  test('text received from the peer is not sent back', () async {
    final pb = _Pasteboard();
    final sync = pb.sync();
    await sync.check();
    pb.copy('from the peer');
    pb.peerChangeCount = pb.changeCount;
    await sync.check();
    expect(pb.sent, isEmpty);
  });
}
