import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/widgets/dialog.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_test/flutter_test.dart';

class _Binding extends Fake implements RustdeskImpl {
  final options = {kOptionWhitelist: '192.0.2.1', kOptionIpBlacklist: ''};
  bool fixed = false;

  @override
  String translate(
          {required String name, required String locale, dynamic hint}) =>
      name;

  @override
  Future<String> mainGetOption({required String key, dynamic hint}) async =>
      options[key]!;

  @override
  Future<void> mainSetOption(
      {required String key, required String value, dynamic hint}) async {
    options[key] = value;
  }

  @override
  bool mainIsOptionFixed({required String key, dynamic hint}) =>
      fixed && key == kOptionIpBlacklist;

  @override
  String mainGetLocalOption({required String key, dynamic hint}) => '';

  @override
  String getLocalFlutterOption({required String k, dynamic hint}) => '';

  @override
  bool isDisableAccount({dynamic hint}) => false;

  @override
  bool isDisableAb({dynamic hint}) => false;

  @override
  bool isDisableGroupPanel({dynamic hint}) => false;

  @override
  bool isCustomClient({dynamic hint}) => false;
}

void main() {
  final binding = _Binding();

  setUpAll(() async {
    isTest = true;
    platformFFI.setBindingForTesting(binding);
    await initGlobalFFI();
  });

  setUp(() {
    binding.fixed = false;
    binding.options[kOptionWhitelist] = '192.0.2.1';
    binding.options[kOptionIpBlacklist] = '';
  });

  Future<void> open(WidgetTester tester,
      [String option = kOptionIpBlacklist]) async {
    await tester.pumpWidget(
        MaterialApp(navigatorKey: globalKey, home: const Scaffold()));
    changeIpList(option);
    await tester.pumpAndSettle();
  }

  testWidgets('IP blacklist saves valid rules independently and can be cleared',
      (tester) async {
    await open(tester);
    expect(find.text('IP blacklisting'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '192');
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(find.text('Invalid IP 192'), findsOneWidget);
    expect(binding.options[kOptionIpBlacklist], isEmpty);

    await tester.enterText(find.byType(TextField), '192.0.2.7; 2001:db8::/64');
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(binding.options[kOptionIpBlacklist], '192.0.2.7,2001:db8::/64');

    await open(tester);
    expect(find.text('192.0.2.7\n2001:db8::/64'), findsOneWidget);
    await tester.tap(find.text('Clear'));
    await tester.pumpAndSettle();
    expect(binding.options[kOptionIpBlacklist], isEmpty);
    expect(binding.options[kOptionWhitelist], '192.0.2.1');
  });

  for (final option in [kOptionIpBlacklist, kOptionWhitelist]) {
    testWidgets('$option validates addresses and CIDR lengths', (tester) async {
      final original = binding.options[option];
      await open(tester, option);
      for (final rule in [
        '2001:db8:::1',
        '2001:db8:1:2:3:4:5:6::/64',
        '192.0.2.7/33',
        '192.0.02.7',
        '::ffff:192.0.02.7',
        '::/129',
        '::/01',
      ]) {
        await tester.enterText(find.byType(TextField), rule);
        await tester.tap(find.text('OK'));
        await tester.pumpAndSettle();
        expect(find.text('Invalid IP $rule'), findsOneWidget);
        expect(binding.options[option], original);
      }
      const rules = '0.0.0.0/0,::/0,::ffff:c000:207,::ffff:192.0.2.0/120';
      await tester.enterText(find.byType(TextField), rules);
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(binding.options[option], rules);
    });
  }

  testWidgets('policy-fixed IP blacklist can only be viewed', (tester) async {
    binding.fixed = true;
    binding.options[kOptionIpBlacklist] = '2001:db8::7';
    await open(tester);
    expect(find.text('2001:db8::7'), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField)).enabled, false);
    expect(find.text('OK'), findsNothing);
    expect(find.text('Clear'), findsNothing);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
  });
}
