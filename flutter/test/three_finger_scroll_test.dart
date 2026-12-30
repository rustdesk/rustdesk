import 'package:flutter/widgets.dart';
import 'package:flutter_hbb/common/widgets/gestures.dart';
import 'package:flutter_hbb/common/widgets/remote_input.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_test/flutter_test.dart';

class _Input extends Fake implements InputModel {
  @override
  String? peerPlatform;
  final sent = <int>[];

  @override
  Future<void> scroll(int y) async => sent.add(y);
}

class _Peer extends Fake implements FfiModel {
  @override
  bool isPeerAndroid = false;
}

class _Session extends Fake implements FFI {
  @override
  final _Input inputModel = _Input();
  @override
  final _Peer ffiModel = _Peer();
}

void main() {
  testWidgets('three-finger drag routes by peer and resets on start',
      (tester) async {
    final session = _Session();
    final input = session.inputModel;
    for (final platform in [
      kPeerPlatformMacOS,
      kPeerPlatformWindows,
      kPeerPlatformLinux,
      null,
      kPeerPlatformAndroid,
    ]) {
      input.peerPlatform = platform;
      session.ffiModel.isPeerAndroid = platform == kPeerPlatformAndroid;
      input.sent.clear();
      await tester.pumpWidget(KeyedSubtree(
          key: ValueKey(platform),
          child: RawTouchGestureDetectorRegion(
              ffi: session, child: const SizedBox.expand())));
      final detector =
          tester.widget<RawGestureDetector>(find.byType(RawGestureDetector));
      final factory = detector.gestures[CustomTouchGestureRecognizer]!;
      final gesture = factory.constructor() as CustomTouchGestureRecognizer;
      addTearDown(gesture.dispose);
      factory.initializer(gesture);
      if (platform == kPeerPlatformAndroid) {
        expect(gesture.onThreeFingerVerticalDragUpdate, isNull);
        continue;
      }
      void update(double dy) => gesture.onThreeFingerVerticalDragUpdate!(
          DragUpdateDetails(globalPosition: Offset.zero, delta: Offset(0, dy)));
      if (platform == kPeerPlatformMacOS) {
        update(3);
        gesture.onThreeFingerVerticalDragStart!(DragStartDetails());
        update(1);
        expect(input.sent, isEmpty);
      }
      update(48);
      expect(input.sent, [platform == kPeerPlatformMacOS ? 12 : 1]);
      if (platform == kPeerPlatformMacOS) {
        gesture.onThreeFingerVerticalDragStart!(DragStartDetails());
        update(-3);
        update(-6);
        expect(input.sent, [12, -2]);
      }
    }
  });
}
