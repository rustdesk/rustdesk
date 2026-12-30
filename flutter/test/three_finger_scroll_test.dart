import 'package:flutter/widgets.dart';
import 'package:flutter_hbb/common/widgets/gestures.dart';
import 'package:flutter_hbb/common/widgets/remote_input.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_test/flutter_test.dart';

class _Input extends Fake implements InputModel {
  final sent = <int>[];
  @override
  String? peerPlatform = kPeerPlatformMacOS;
  @override
  Future<void> scroll(int y) async => sent.add(y);
}

class _Peer extends Fake implements FfiModel {
  @override
  bool get isPeerAndroid => false;
}

class _Session extends Fake implements FFI {
  @override
  final _Input inputModel = _Input();
  @override
  final _Peer ffiModel = _Peer();
}

void main() {
  testWidgets('macOS drops fractions between rapid drags', (tester) async {
    final session = _Session();
    final input = session.inputModel;
    await tester.pumpWidget(RawTouchGestureDetectorRegion(
        ffi: session, child: const SizedBox.expand()));
    final detector =
        tester.widget<RawGestureDetector>(find.byType(RawGestureDetector));
    final factory = detector.gestures[CustomTouchGestureRecognizer]!;
    final gesture = factory.constructor() as CustomTouchGestureRecognizer;
    addTearDown(gesture.dispose);
    factory.initializer(gesture);
    void move(double dy) => gesture.onUpdate!(
        ScaleUpdateDetails(pointerCount: 3, focalPointDelta: Offset(0, dy)));

    move(15);
    gesture.onEnd!(ScaleEndDetails());
    await tester.pump(const Duration(milliseconds: 100));
    move(1);
    expect(input.sent, [3]);
    move(-5);
    move(-8);
    expect(input.sent, [3, -1, -2]);
    input.peerPlatform = kPeerPlatformWindows;
    move(12);
    expect(input.sent.last, 1);
  });
}
