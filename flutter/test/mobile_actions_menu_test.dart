import 'package:flutter/material.dart';
import 'package:flutter_hbb/mobile/pages/remote_page.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('mobile actions menu follows the toolbar button', (tester) async {
    for (final offset in [144.0, 240.0]) {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          bottomNavigationBar: Row(children: [
            SizedBox(width: offset),
            Builder(
              builder: (context) => IconButton(
                icon: const Icon(Icons.more_vert),
                onPressed: () => showMobileActionsMenu(context, const [
                  PopupMenuItem(value: 1, child: Text('Action')),
                ]),
              ),
            ),
          ]),
        ),
      ));
      final button = find.byType(IconButton);
      await tester.tap(button);
      await tester.pumpAndSettle();
      final item = find.byType(PopupMenuItem<int>);
      expect(tester.getRect(item).left, tester.getRect(button).left);
      await tester.tap(item);
      await tester.pumpAndSettle();
    }
  });
}
