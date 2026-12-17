import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/pages/hdmti_session_panel.dart';
import 'package:flutter_hbb/desktop/widgets/tabbar_widget.dart';
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/models/chat_model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/server_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

class _FakeBind implements RustdeskImpl {
  final calls = <String>[];

  @override
  Future<void> cmSwitchPermission(
      {required int connId,
      required String name,
      required bool enabled,
      dynamic hint}) async {
    calls.add('$connId $name $enabled');
  }

  @override
  Future<void> cmCloseConnection({required int connId, dynamic hint}) async {
    calls.add('close $connId');
  }

  @override
  String mainGetLocalOption({required String key, dynamic hint}) =>
      key == kOptionAllowRemoteCmModification ? 'Y' : '';

  @override
  String mainGetBuildinOption({required String key, dynamic hint}) => '';

  @override
  String translate(
          {required String name, required String locale, dynamic hint}) =>
      name;

  @override
  dynamic noSuchMethod(Invocation invocation) {
    final name = invocation.memberName.toString();
    if (name.contains('"is') || name.contains('"mainIs')) return false;
    if (name.contains('Sync') || name.contains('LocalFlutterOption')) return '';
    return Future<String>.value('');
  }
}

void main() {
  final bindFake = _FakeBind();

  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    isTest = true;
    platformFFI.setBindingForTesting(bindFake);
    initGlobalFFI();
  });

  Future<int Function()> pump(WidgetTester tester, Client client) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('window_manager'), (_) async => null);
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(520, 328);
    addTearDown(tester.view.reset);
    var ended = 0;
    final model = gFFI.serverModel;
    model.clients.clear();
    model.tabController.state.value.tabs.clear();
    model.clients.add(client);
    model.tabController.state.value.tabs.add(TabInfo(
        key: client.id.toString(), label: client.name, page: const SizedBox()));
    await tester.pumpWidget(MaterialApp(
      debugShowCheckedModeBanner: false,
      home: MultiProvider(
        providers: [
          ChangeNotifierProvider<ServerModel>.value(value: model),
          ChangeNotifierProvider<ChatModel>.value(value: gFFI.chatModel),
        ],
        child: HdmtiSessionPanel(
          buildSidePage: (_) => const Text('side page'),
          onEndSession: () => ended++,
        ),
      ),
    ));
    await tester.pump();
    return () => ended;
  }

  Client client({bool authorized = true}) => Client(7, authorized, false, false,
      'Carlos Silva', '123456789', true, true, true)
    ..file = true;

  testWidgets('shows the technician and toggles permissions', (tester) async {
    bindFake.calls.clear();
    final ended = await pump(tester, client());
    expect(find.text('Carlos Silva'), findsOneWidget);
    expect(find.text('Sessão remota ativa'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byIcon(Icons.keyboard_outlined));
    await tester.pump();
    expect(bindFake.calls, ['7 keyboard false']);

    await tester.tap(find.byIcon(Icons.close));
    await tester.pump();
    expect(ended(), 0);
    await tester.tap(find.text('Encerrar'));
    expect(ended(), 1);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('collapses and expands', (tester) async {
    await pump(tester, client());
    await tester.tap(find.byIcon(Icons.expand_more));
    await tester.pump();
    expect(find.text('Carlos Silva'), findsNothing);
    await tester.tap(find.byIcon(Icons.expand_less));
    await tester.pump();
    expect(find.text('Carlos Silva'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a request for access can be refused, even when collapsed',
      (tester) async {
    bindFake.calls.clear();
    final c = client();
    await pump(tester, c);
    await tester.tap(find.byIcon(Icons.expand_more));
    await tester.pump();
    c.authorized = false;
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Permitir acesso?'), findsOneWidget);
    await tester.tap(find.text('Recusar'));
    expect(bindFake.calls, ['close 7']);
    await tester.pumpWidget(const SizedBox());
  });
}
