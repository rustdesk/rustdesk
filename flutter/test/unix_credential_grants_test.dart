import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart'
    show ColorThemeExtension, gFFI, globalKey, initGlobalFFI, isTest;
import 'package:flutter_hbb/common/widgets/dialog.dart';
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_test/flutter_test.dart';

class _SettingsBinding extends Fake implements RustdeskImpl {
  _SettingsBinding(this.method, {this.verification, this.hasGrant = false});
  final String method;
  final Future<String>? verification;
  final bool hasGrant;
  final requests = <String>[];
  int systemPrompts = 0;
  static const pin = '4321';
  static const localizedRetryMessage = 'Demasiado frecuente';

  @override
  String mainGetUnlockPin({dynamic hint}) => pin;
  @override
  String mainGetBuildinOption({required String key, dynamic hint}) => '';
  @override
  String mainGetLocalOption({required String key, dynamic hint}) => '';
  @override
  String getLocalFlutterOption({required String k, dynamic hint}) => '';
  @override
  bool isDisableAb({dynamic hint}) => true;
  @override
  bool isDisableGroupPanel({dynamic hint}) => true;
  @override
  String translate(
          {required String name, required String locale, dynamic hint}) =>
      name == 'Too frequent' ? localizedRetryMessage : name;

  @override
  Future<String> mainGetCommon({required String key, dynamic hint}) async {
    const prefix = 'unix-credential-grant:';
    if (!key.startsWith(prefix))
      throw StateError('Unexpected settings request');
    final action = key.substring(prefix.length);
    requests.add(action.split(':').first);
    if (action == 'unlock-method') return method;
    if (action == 'status') return method == 'offline' ? 'offline' : '$hasGrant';
    if (action == 'admin') return 'true';
    if (action.startsWith('pin:') || action.startsWith('check-pin:')) {
      return await verification ?? (action.split(':').last == pin).toString();
    }
    throw StateError('Unexpected authorization request');
  }

  @override
  Future<bool> mainCheckSuperUserPermission({dynamic hint}) async {
    systemPrompts++;
    return true;
  }
}

Future<void> showSettings(WidgetTester tester, _SettingsBinding binding) async {
  platformFFI.setBindingForTesting(binding);
  isTest = true;
  await initGlobalFFI();
  await tester.pumpWidget(MaterialApp(
    navigatorKey: globalKey,
    theme: ThemeData(extensions: [ColorThemeExtension.light]),
    home: const Scaffold(),
  ));
  addTearDown(gFFI.dialogManager.dismissAll);
}

Future<void> enterPin(WidgetTester tester, String value) async {
  await tester.pumpAndSettle();
  await tester.enterText(find.byType(TextField), value);
  await tester.tap(find.text('OK'));
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  if (Platform.isMacOS) {
    setUp(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel('window_manager'),
              (call) async => call.method == 'isMinimized' ? false : null);
    });
  }

  testWidgets(
      'Security and Network request distinct approvals with the same PIN',
      (tester) async {
    final binding = _SettingsBinding('pin');
    await showSettings(tester, binding);
    final security = authorizeUnixSettings();
    await enterPin(tester, '0000');
    expect(find.text('Wrong PIN'), findsOneWidget);
    await enterPin(tester, _SettingsBinding.pin);
    expect(await security, isTrue);
    final network = authorizeUnixSettings(networkSettings: true);
    await enterPin(tester, _SettingsBinding.pin);
    expect(await network, isTrue);
    expect(binding.requests, [
      'unlock-method',
      'check-pin',
      'check-pin',
      'pin',
      'unlock-method',
      'check-pin',
    ]);
    expect(binding.systemPrompts, 0);
  });

  testWidgets('PIN dialog displays the translated retry message',
      (tester) async {
    final binding = _SettingsBinding('pin',
        verification: Future.value('error:Too frequent'));
    await showSettings(tester, binding);
    final accepted = authorizeUnixSettings();
    await enterPin(tester, _SettingsBinding.pin);
    expect(find.text(_SettingsBinding.localizedRetryMessage), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(await accepted, isFalse);
  });

  testWidgets('standalone Network settings unlock with the existing local PIN',
      (tester) async {
    final binding = _SettingsBinding('offline');
    await showSettings(tester, binding);
    final accepted = authorizeUnixSettings(networkSettings: true);
    await enterPin(tester, _SettingsBinding.pin);
    expect(await accepted, isTrue);
    expect(binding.requests, ['unlock-method']);
    expect(binding.systemPrompts, 0);
  });

  testWidgets('cancelling a pending PIN check leaves Security locked',
      (tester) async {
    final verification = Completer<String>();
    final binding = _SettingsBinding('pin', verification: verification.future);
    await showSettings(tester, binding);
    final accepted = authorizeUnixSettings();
    await enterPin(tester, _SettingsBinding.pin);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(await accepted, isFalse);
    verification.complete('true');
    await tester.pumpAndSettle();
    expect(binding.requests, isNot(contains('pin')));
  });

  test('an offline password writer reports no authorization status', () async {
    platformFFI.setBindingForTesting(_SettingsBinding('offline'));
    expect(await unixCredentialStatus(), isNull);
  });

  testWidgets('credential editing waits for the writer after a local unlock',
      (tester) async {
    final offline = _SettingsBinding('offline');
    await showSettings(tester, offline);
    final local = authorizeUnixSettings();
    await enterPin(tester, _SettingsBinding.pin);
    expect(await local, isTrue);
    expect(await authorizeUnixSettings(credentialEdit: true), isFalse);
    await tester.pump();
    expect(find.text('Service is not running'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));

    final online = _SettingsBinding('pin');
    platformFFI.setBindingForTesting(online);
    final edit = authorizeUnixSettings(credentialEdit: true);
    await enterPin(tester, _SettingsBinding.pin);
    expect(await edit, isTrue);
    expect(online.requests, contains('pin'));

    final active = _SettingsBinding('pin', hasGrant: true);
    platformFFI.setBindingForTesting(active);
    expect(await authorizeUnixSettings(credentialEdit: true), isTrue);
    expect(active.requests, ['status']);
  });

  test('without a PIN only Security asks the writer for a grant', () async {
    final binding = _SettingsBinding('admin');
    platformFFI.setBindingForTesting(binding);
    expect(await authorizeUnixSettings(networkSettings: true), isTrue);
    expect(await authorizeUnixSettings(), isTrue);
    expect(binding.systemPrompts, 1);
    expect(binding.requests, ['unlock-method', 'unlock-method', 'admin']);
  });
}
