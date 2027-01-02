import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

class _FFI extends Fake implements FFI {
  @override
  final SessionID sessionId = const Uuid().v4obj();
  @override
  var connType = ConnType.defaultConn;
}

const _refused = 'Failed to connect to 192.0.2.1:21118: '
    'Connection refused (os error 111): Please try later';

void main() {
  test('a direct connection that was up retries while it is refused', () {
    final ffi = _FFI();
    final model = FfiModel(WeakReference(ffi));
    bool retries() =>
        model.shouldAutoRetryOnOffline('error', 'Connection Error', _refused);

    expect(retries(), isFalse, reason: 'never connected');
    model.pi.isSet.value = true;
    expect(retries(), isTrue);
    ffi.connType = ConnType.portForward;
    expect(retries(), isFalse, reason: 'the listener is still there');
  });

  test('the dialog after the last automatic retry can be retried by hand', () {
    final ffi = _FFI();
    final model = FfiModel(WeakReference(ffi));
    bool button(String text) =>
        model.canRetryByHand('error', 'Connection Error', text);

    expect(button(_refused), isFalse, reason: 'never connected');
    model.pi.isSet.value = true;
    expect(button(_refused), isTrue);
    expect(button('Remote desktop is offline'), isTrue);
    expect(button('ID does not exist'), isFalse);
  });
}
