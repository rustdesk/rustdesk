import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_test/flutter_test.dart';

class _Binding extends Fake implements RustdeskImpl {
  final options = <String, String>{};

  @override
  String mainGetLocalOption({required String key, dynamic hint}) =>
      options[key] ?? '';

  @override
  Future<void> mainSetLocalOption(
      {required String key, required String value, dynamic hint}) async {
    options[key] = value;
  }

  @override
  String mainGetPrinterNames({dynamic hint}) => '';

  @override
  bool mainIsOptionFixed({required String key, dynamic hint}) => false;

  @override
  String translate(
          {required String name, required String locale, dynamic hint}) =>
      name;

  @override
  String getLocalFlutterOption({required String k, dynamic hint}) => '';

  @override
  bool isDisableAb({dynamic hint}) => false;

  @override
  bool isDisableAccount({dynamic hint}) => false;

  @override
  bool isDisableGroupPanel({dynamic hint}) => false;
}

void main() {
  testWidgets('print scale persists immediately without saving the printer',
      (tester) async {
    isTest = true;
    final binding = _Binding();
    platformFFI.setBindingForTesting(binding);
    await initGlobalFFI();
    await tester.pumpWidget(MaterialApp(
      theme: MyTheme.lightTheme,
      navigatorKey: globalKey,
      home: const Scaffold(),
    ));

    final receive = gFFI.ffiModel.startEventListener(gFFI.sessionId, 'peer');
    Future<void> open() async {
      await receive({'name': 'printer_request', 'id': 1, 'path': 'page.xps'});
      await tester.pumpAndSettle();
    }

    Future<void> select(String mode) async {
      await tester.tap(find.byType(DropdownMenu<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.text(mode).last);
      await tester.pumpAndSettle();
    }

    final percentage = find.byWidgetPredicate(
        (w) => w is TextField && w.keyboardType == TextInputType.number);
    await open();
    expect(find.text('Actual size'), findsOneWidget);
    expect(percentage, findsNothing);
    await select('Fit to printable area');
    expect(percentage, findsNothing);
    expect(binding.options[kKeyPrinterScale], 'fit');
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    await open();
    expect(find.text('Fit to printable area'), findsOneWidget);
    await select('Custom');
    expect(find.text('%'), findsOneWidget);
    await tester.enterText(percentage, '90');
    await tester.pump();
    expect(binding.options[kKeyPrinterScale], '90');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(binding.options[kKeyPrinterScale], '89');
    await tester.tap(find.byIcon(Icons.arrow_drop_up));
    await tester.pump();
    expect(binding.options[kKeyPrinterScale], '90');
    expect(mainGetLocalBoolOptionSync(kKeyPrinterSave), isFalse);
    await tester.tap(find.text('save-settings-tip'));
    await tester.pump();
    await select('Actual size');
    expect(percentage, findsNothing);
    expect(find.text('%'), findsNothing);
    expect(binding.options[kKeyPrinterScale], '');
    expect(mainGetLocalBoolOptionSync(kKeyPrinterSave), isTrue);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
  });
}
