import 'package:flutter/material.dart';
import 'package:flutter_hbb/desktop/widgets/tabbar_widget.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';

void main() {
  testWidgets('CM dropdown displays hidden sessions without a close button',
      (tester) async {
    final controller = DesktopTabController(tabType: DesktopTabType.cm);
    for (final name in ['Alice', 'Bob']) {
      controller.state.value.tabs.add(TabInfo(
          key: name, label: name, closable: false, page: const SizedBox()));
    }
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(extensions: const [TabbarTheme.light]),
      home: Material(
        child: WindowActionPanel(
          isMainWindow: true,
          state: controller.state,
          tabController: controller,
          invisibleTabKeys: ['Bob'].obs,
          showMinimize: false,
          showMaximize: false,
          showClose: false,
        ),
      ),
    ));

    await tester.tap(find.byIcon(Icons.arrow_drop_down));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('2. Bob'), findsOneWidget);
    expect(find.byIcon(Icons.close), findsNothing);
  });
}
