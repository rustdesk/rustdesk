import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/widgets/printer_scale.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_test/flutter_test.dart';

class _Binding extends Fake implements RustdeskImpl {
  _Binding(this.defaultScale);

  final String defaultScale;
  final options = <String, String>{};
  final confirmed = <int, String>{};

  @override
  String mainGetLocalOption({required String key, dynamic hint}) =>
      options[key] ?? (key == kKeyPrinterScale ? defaultScale : '');

  @override
  Future<void> mainSetLocalOption(
      {required String key, required String value, dynamic hint}) async {
    if (value.isEmpty || (key == kKeyPrinterScale && value == defaultScale)) {
      options.remove(key);
    } else {
      options[key] = value;
    }
  }

  @override
  Future<void> sessionPrinterResponse(
      {required SessionID sessionId,
      required int id,
      required String path,
      required String printerName,
      required String scale,
      dynamic hint}) async {
    confirmed[id] = scale;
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

Future<_Binding> _mount(WidgetTester tester, {String defaultScale = ''}) async {
  isTest = true;
  final binding = _Binding(defaultScale);
  platformFFI.setBindingForTesting(binding);
  await initGlobalFFI();
  final overlay = OverlayKeyState();
  gFFI.dialogManager.setOverlayState(overlay);
  await tester.pumpWidget(MaterialApp(
    theme: MyTheme.lightTheme,
    navigatorKey: globalKey,
    home: Scaffold(body: Overlay(key: overlay.key)),
  ));
  return binding;
}

Future<void> _open(WidgetTester tester, int id) async {
  final receive = gFFI.ffiModel.startEventListener(gFFI.sessionId, 'peer');
  await receive({'name': 'printer_request', 'id': id, 'path': 'page-$id.xps'});
  await tester.pumpAndSettle();
}

Future<void> _select(WidgetTester tester, String mode) async {
  await tester.tap(find.byType(PrinterScale).last);
  await tester.pumpAndSettle();
  await tester.tap(find.text(mode).last);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('dismissing a highlighted scale keeps the confirmed choice',
      (tester) async {
    final binding = await _mount(tester, defaultScale: 'actual');
    await _open(tester, 1);
    final title = tester.getCenter(find.text('Incoming Print Job'));
    const maxTabs = 12;
    for (var i = 0; i < maxTabs; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      if (FocusManager.instance.primaryFocus?.context
              ?.findAncestorWidgetOfExactType<PrinterScale>() !=
          null) break;
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(find.text('Fit to printable area'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    await tester.tapAt(title);
    await tester.pumpAndSettle();
    expect(find.text('Actual size'), findsOneWidget);
    expect(find.text('Fit to printable area'), findsNothing);
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(binding.confirmed[1], 'actual');
    expect(binding.options, isNot(contains(kKeyPrinterScale)));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('print scale persists immediately without saving the printer',
      (tester) async {
    final binding = await _mount(tester);
    final percentage = find.byWidgetPredicate(
        (w) => w is TextField && w.keyboardType == TextInputType.number);
    await _open(tester, 1);
    expect(find.text('Actual size'), findsOneWidget);
    expect(percentage, findsNothing);
    await _select(tester, 'Fit to printable area');
    expect(percentage, findsNothing);
    expect(binding.options[kKeyPrinterScale], 'fit');
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    await _open(tester, 2);
    expect(find.text('Fit to printable area'), findsOneWidget);
    await _select(tester, 'Custom');
    expect(find.text('%'), findsOneWidget);
    await tester.enterText(percentage, '90');
    await tester.pump();
    expect(binding.options[kKeyPrinterScale], '90');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(binding.options[kKeyPrinterScale], '89');
    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    await tester.pump();
    expect(binding.options[kKeyPrinterScale], '8');
    await tester.tap(find.byIcon(Icons.arrow_drop_up));
    await tester.pump();
    expect(binding.options[kKeyPrinterScale], '9');
    expect(mainGetLocalBoolOptionSync(kKeyPrinterSave), isFalse);
    await tester.tap(find.text('save-settings-tip'));
    await tester.pump();
    await _select(tester, 'Actual size');
    expect(percentage, findsNothing);
    expect(find.text('%'), findsNothing);
    expect(binding.options[kKeyPrinterScale], 'actual');
    expect(mainGetLocalBoolOptionSync(kKeyPrinterSave), isTrue);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('Actual size overrides an editable default after cancellation',
      (tester) async {
    await _mount(tester, defaultScale: 'fit');
    await _open(tester, 1);
    expect(find.text('Fit to printable area'), findsOneWidget);
    await _select(tester, 'Actual size');
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    await _open(tester, 2);
    expect(find.text('Actual size'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
  });

  testWidgets('each confirmation submits its own scale', (tester) async {
    final binding = await _mount(tester, defaultScale: '89');
    await _open(tester, 1);
    await tester.tap(find.byIcon(Icons.arrow_drop_up));
    await tester.pumpAndSettle();
    await _open(tester, 2);
    await _select(tester, 'Fit to printable area');
    await tester.tap(find.text('Cancel').last);
    await tester.pumpAndSettle();
    expect(find.text('90'), findsOneWidget);
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(binding.confirmed, {1: '90'});
    expect(binding.options[kKeyPrinterScale], 'fit');
  });
}
