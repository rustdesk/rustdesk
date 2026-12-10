import 'package:flutter/material.dart';
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/mobile/widgets/floating_mouse_widgets.dart';
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_test/flutter_test.dart';

class _Input extends Fake implements InputModel {}

class _FFI extends Fake implements FFI {}

class _Binding extends Fake implements RustdeskImpl {
  final options = <String, String>{};

  @override
  String getLocalFlutterOption({required String k, dynamic hint}) =>
      options[k] ?? '';

  @override
  Future<void> setLocalFlutterOption(
      {required String k, required String v, dynamic hint}) async {
    options[k] = v;
  }
}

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

  testWidgets('a button saved below a portrait cutout comes back on screen',
      (tester) async {
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 52);
    addTearDown(tester.view.reset);
    // The default position 1.5.0 to 1.5.5 saved on Android 15+: laid out
    // against the full view height, so it sits 52 px low and 3 px of it shows.
    platformFFI.setBindingForTesting(
        _Binding()..options['rp-mouse-btn-pos'] = '{"x":220.0,"y":845.0}');
    await tester.pumpWidget(MaterialApp(
      home: SafeArea(
        child: Stack(children: [
          FloatingLeftRightButton(
              isLeft: false,
              inputModel: _Input(),
              cursorModel: CursorModel(WeakReference(_FFI()))),
        ]),
      ),
    ));
    await tester.pump();
    expect(tester.getRect(find.byType(FloatingLeftRightButton)),
        const Rect.fromLTWH(220, 900 - 15 - 40, 55, 40));
  });
}
