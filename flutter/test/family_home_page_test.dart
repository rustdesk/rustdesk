import 'package:flutter/material.dart';
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/mobile/pages/family_home_page.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/server_model.dart';
import 'package:flutter_test/flutter_test.dart';

class _Binding extends Fake implements RustdeskImpl {
  @override
  String translate(
          {required String name, required String locale, dynamic hint}) =>
      name;
}

class _Platform extends Fake implements FFI {
  bool notificationsAllowed = false;

  @override
  Future<bool> invokeMethod(String method, [dynamic arguments]) async =>
      method == 'family_request_notifications' && notificationsAllowed;
}

class _Server extends ChangeNotifier implements ServerModel {
  _Server(this.platform);

  final _Platform platform;
  @override
  WeakReference<FFI> get parent => WeakReference(platform);
  @override
  final serverId = TextEditingController(text: '123');
  @override
  final List<Client> clients = [];
  @override
  bool inputOk = false;
  @override
  bool mediaOk = false;
  @override
  bool isStart = false;
  int serviceStarts = 0;

  @override
  Future<void> fetchID() async {}

  @override
  Future<void> startService() async {
    serviceStarts++;
    isStart = true;
    notifyListeners();
  }

  void enableInput() {
    inputOk = true;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  setUp(() => platformFFI.setBindingForTesting(_Binding()));

  testWidgets('permissions stay visible on denial and permit viewing only',
      (tester) async {
    tester.view.physicalSize = const Size(800, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final platform = _Platform();
    final server = _Server(platform);
    await tester.pumpWidget(MaterialApp(home: FamilyHomePage(server: server)));
    expect(find.text('Share screen'), findsOneWidget);
    expect(find.text('Transfer file'), findsNothing);
    await tester.tap(find.text('Share screen'));
    await tester.pumpAndSettle();
    expect(find.text('Permissions'), findsOneWidget);
    final next = find.text('Continue with viewing only');
    await tester.ensureVisible(next);
    await tester.tap(next);
    await tester.pumpAndSettle();
    expect(server.serviceStarts, 0);
    expect(
        find.text(
            'Turn on notifications in Android settings to share your screen.'),
        findsOneWidget);

    platform.notificationsAllowed = true;
    await tester.ensureVisible(next);
    await tester.tap(next);
    await tester.pumpAndSettle();
    expect(server.serviceStarts, 1);
    expect(find.text('Stop sharing'), findsOneWidget);
    expect(find.text('Allow control'), findsNothing);
  });

  testWidgets('accessibility status updates without leaving the setup page',
      (tester) async {
    final server = _Server(_Platform());
    await tester
        .pumpWidget(MaterialApp(home: FamilyPermissionPage(server: server)));
    expect(find.text('Input Control · Off'), findsOneWidget);
    server.enableInput();
    await tester.pumpAndSettle();
    expect(find.text('Input Control · On'), findsOneWidget);
    expect(find.text('Open System Setting'), findsNothing);
    expect(server.serviceStarts, 0);
  });
}
