import 'package:flutter/material.dart';
import 'package:flutter_hbb/mobile/pages/remote_page.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final offset in [144.0, 240.0, null]) {
    final rightEdge = offset == null;
    testWidgets(
        'mobile actions menu at ${rightEdge ? "the right edge" : "x=$offset"}',
        (tester) async {
      late Future<int?> selection;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          bottomNavigationBar: Row(children: [
            if (offset == null) const Spacer() else SizedBox(width: offset),
            Builder(
              builder: (context) => IconButton(
                icon: const Icon(Icons.more_vert),
                onPressed: () {
                  selection = showMobileActionsMenu(context, const [
                    PopupMenuItem(value: 1, child: Text('First')),
                    PopupMenuItem(value: 2, child: Text('Second')),
                  ]);
                },
              ),
            ),
            const SizedBox(width: 16),
          ]),
        ),
      ));
      final button = find.byType(IconButton);
      final anchor = tester.getRect(button);
      final overlay = tester.getRect(find.byType(Overlay));
      await tester.tap(button);
      await tester.pumpAndSettle();
      final popup = find.byWidgetPredicate(
          (widget) => widget is Material && widget.type == MaterialType.card);
      final menu = tester.getRect(popup);
      expect(menu.intersect(overlay), menu);
      if (rightEdge) {
        expect(menu.right, anchor.right);
        expect(menu.left, lessThan(anchor.left));
        await tester.tapAt(overlay.topLeft + const Offset(10, 10));
      } else {
        expect(menu.left, anchor.left);
        await tester.tap(find.text('Second'));
      }
      await tester.pumpAndSettle();
      expect(popup, findsNothing);
      expect(await selection, rightEdge ? isNull : equals(2));
    });
  }
}
