import 'package:flutter/material.dart';
import 'package:flutter_hbb/mobile/widgets/floating_mouse_widgets.dart';
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_test/flutter_test.dart';

class _Input extends Fake implements InputModel {}

class _FFI extends Fake implements FFI {}

void main() {
  // https://github.com/rustdesk/rustdesk/issues/17517
  testWidgets('the wheel stays on screen beside a landscape cutout',
      (tester) async {
    tester.view.physicalSize = const Size(900, 400);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(left: 44);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: SafeArea(
        child: Stack(children: [
          FloatingWheel(
              inputModel: _Input(),
              cursorModel: CursorModel(WeakReference(_FFI()))),
        ]),
      ),
    ));
    await tester.pump();
    expect(tester.getRect(find.byType(FloatingWheel)),
        const Rect.fromLTWH(900 - 25 - 50, (400 - 162) / 2, 50, 162));
  });
}
