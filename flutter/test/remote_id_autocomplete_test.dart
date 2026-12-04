import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/widgets/peers_view.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/pages/connection_page.dart';
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/models/peer_model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

class _OutgoingClient extends Fake implements RustdeskImpl {
  @override
  bool isOutgoingOnly({dynamic hint}) => true;
  @override
  bool isDisableAb({dynamic hint}) => true;
  @override
  bool isDisableGroupPanel({dynamic hint}) => true;
  @override
  bool mainIsOptionFixed({required String key, dynamic hint}) => false;
  @override
  String mainGetLocalOption({required String key, dynamic hint}) => '';
  @override
  String getLocalFlutterOption({required String k, dynamic hint}) =>
      k == kOptionPeerTabVisible ? '[false,false,false,false,false]' : '';
  @override
  Future<void> setLocalFlutterOption(
      {required String k, required String v, dynamic hint}) async {}
  @override
  String translate(
          {required String name, required String locale, dynamic hint}) =>
      '';
  @override
  Future<String> mainGetLastRemoteId({dynamic hint}) async => '';
  @override
  Future<void> mainLoadRecentPeers({dynamic hint}) async {}
  @override
  Future<void> mainLoadLanPeers({dynamic hint}) async {}
}

void main() {
  testWidgets('refreshing recent peers keeps the remote ID caret',
      (tester) async {
    isTest = true;
    platformFFI.setBindingForTesting(_OutgoingClient());
    await initGlobalFFI();
    await tester.pumpWidget(MaterialApp(
      theme: MyTheme.lightTheme,
      home: ChangeNotifierProvider.value(
        value: gFFI.peerTabModel,
        child: const Scaffold(body: ConnectionPage()),
      ),
    ));
    final field = find.descendant(
        of: find.byType(RawAutocomplete<Peer>),
        matching: find.byType(TextField));
    await tester.showKeyboard(field);
    await tester.pumpAndSettle();
    await tester.enterText(field, 'lhb');
    await platformFFI.tryHandle({'name': LoadEvent.recent, 'peers': '[]'});
    await tester.pumpAndSettle();

    expect(tester.widget<TextField>(field).controller!.selection,
        const TextSelection.collapsed(offset: 3));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
}
