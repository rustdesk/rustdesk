import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_hbb/common/widgets/toolbar.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/model.dart';

void main() {
  test('Linux privacy mode covers every display, so the controller may switch',
      () {
    final pi = PeerInfo()
      ..platform = kPeerPlatformLinux
      ..version = '1.5.5';
    expect(allowDisplaySwitchInPrivacyMode(pi, 'privacy_mode_impl_linux'),
        isTrue);
    // Turned on automatically, the controller stores the legacy key.
    expect(allowDisplaySwitchInPrivacyMode(pi, kPrivacyModeImplMag), isTrue);
  });
}
