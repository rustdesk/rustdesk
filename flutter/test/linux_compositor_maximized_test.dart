import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/desktop/widgets/tabbar_widget.dart';
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:flutter_test/flutter_test.dart' hide isLinux;
import 'package:get/get.dart';
import 'package:window_manager/window_manager.dart';

class _Binding extends Fake implements RustdeskImpl {
  @override
  bool isIncomingOnly({dynamic hint}) => false;
  @override
  String translate(
          {required String name, required String locale, dynamic hint}) =>
      name;
}

// Hyprland configures every window as maximized and keeps it so: it takes any
// maximize request as a toggle of its own maximize mode.
List<String> _mockWindowKeptMaximized(WidgetTester tester) {
  platformFFI.setBindingForTesting(_Binding());
  const channel = MethodChannel('window_manager');
  final requests = <String>[];
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel,
      (call) async {
    if (call.method.startsWith('is')) return call.method == 'isMaximized';
    requests.add(call.method);
    return null;
  });
  addTearDown(() => stateGlobal.setMaximized(false));
  return requests;
}

void main() {
  testWidgets('a window opened maximized is not unmaximized', (tester) async {
    final requests = _mockWindowKeptMaximized(tester);
    await windowManager.waitUntilReadyToShow();
    expect(requests, isNot(contains('unmaximize')));
  }, skip: !isLinux);

  testWidgets('title bar keeps the maximized look the window still reports',
      (tester) async {
    final requests = _mockWindowKeptMaximized(tester);
    stateGlobal.setMaximized(true);
    final controller = DesktopTabController(tabType: DesktopTabType.main);
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(extensions: const [TabbarTheme.light]),
      home: Material(
        child: WindowActionPanel(
          isMainWindow: true,
          state: controller.state,
          tabController: controller,
          invisibleTabKeys: <String>[].obs,
        ),
      ),
    ));

    await tester.tap(find.byIcon(IconFont.restore));
    await tester.pumpAndSettle();

    expect(requests, ['unmaximize']);
    expect(find.byIcon(IconFont.restore), findsOneWidget);
  }, skip: !isLinux);
}
