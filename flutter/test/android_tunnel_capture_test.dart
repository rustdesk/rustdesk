import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/server_model.dart';
import 'package:flutter_test/flutter_test.dart';

class _Binding extends Fake implements RustdeskImpl {
  @override
  String translate(
          {required String name, required String locale, dynamic hint}) =>
      name;

  @override
  Future<void> cmLoginRes(
      {required int connId, required bool res, dynamic hint}) async {}
}

class _Session extends Fake implements FFI {
  final methods = <String>[];

  @override
  Future<bool> invokeMethod(String method, [dynamic arguments]) async {
    methods.add(method);
    return true;
  }
}

void main() {
  test('Android invite expiry is positive and capped at ten minutes', () {
    const nowMs = 1000000;
    expect(isAndroidInviteExpiryValid(nowMs - 1, nowMs), isFalse);
    expect(isAndroidInviteExpiryValid(nowMs + 1, nowMs), isTrue);
    expect(isAndroidInviteExpiryValid(nowMs + 10 * 60 * 1000, nowMs),
        isTrue);
    expect(isAndroidInviteExpiryValid(nowMs + 10 * 60 * 1000 + 1, nowMs),
        isFalse);
  });

  test('Android invite deny clears only the matching nonce', () {
    expect(
      shouldClearAndroidInvite(
          '{"nonce":"same-nonce","android_id":"123"}', 'same-nonce'),
      isTrue,
    );
    expect(
      shouldClearAndroidInvite(
          '{"nonce":"other-nonce","android_id":"123"}', 'same-nonce'),
      isFalse,
    );
  });

  test('Android invite prompt identifies only controller ID and device name',
      () {
    final client = Client(1, false, false, false, 'Nikita mac',
        '987654321', true, true, true)
      ..androidInvite = true;
    final text = androidInviteRequestDescription(client);
    expect(text, contains('RustDesk ID: 987654321'));
    expect(text, contains('Device: Nikita mac'));
    expect(text, contains('screen sharing and remote input control'));
  });

  test('accepting a desktop session requests capture but a TCP tunnel does not',
      () {
    isTest = true;
    platformFFI.setBindingForTesting(_Binding());
    final session = _Session();
    final server = ServerModel(WeakReference(session));
    final tunnel = Client(1, false, false, false, '', '', true, true, true)
      ..portForward = 'localhost:8080';
    final desktop = Client(2, false, false, false, '', '', true, true, true);

    server.sendLoginResponse(tunnel, true);
    expect(session.methods, isNot(contains('start_capture')));
    server.sendLoginResponse(desktop, true);
    expect(session.methods, contains('start_capture'));
  });
}
