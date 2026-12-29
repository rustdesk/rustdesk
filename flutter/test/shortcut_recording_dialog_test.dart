import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common/widgets/keyboard_shortcuts/recording_dialog.dart';
import 'package:flutter_hbb/common/widgets/keyboard_shortcuts/shortcut_constants.dart';
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_test/flutter_test.dart';

class _Binding extends Fake implements RustdeskImpl {
  @override
  String translate(
          {required String name, required String locale, dynamic hint}) =>
      name;
}

void main() {
  setUp(() => platformFFI.setBindingForTesting(_Binding()));

  testWidgets('Tab reaches Save without replacing a recorded Ctrl+Tab',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    final result = showRecordingDialog(
      context: tester.element(find.byType(Scaffold)),
      actionId: kShortcutActionSwitchDisplayNext,
      actionLabel: 'Switch to next display',
      existingBindings: const [],
      actionLabelLookup: (action) => action,
    );
    await tester.pumpAndSettle();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(find.text('Ctrl+Tab'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();

    expect(find.byType(AlertDialog), findsNothing);
    expect((await result)?.binding, {
      'action': kShortcutActionSwitchDisplayNext,
      'mods': ['primary'],
      'key': 'tab',
    });
  }, variant: const TargetPlatformVariant({TargetPlatform.windows}));
}
