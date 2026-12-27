import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class _Binding extends Fake implements RustdeskImpl {
  @override
  String translate(
          {required String name, required String locale, dynamic hint}) =>
      name;
  @override
  bool isDisableAb({dynamic hint}) => false;
  @override
  bool isDisableAccount({dynamic hint}) => false;
  @override
  bool isDisableGroupPanel({dynamic hint}) => false;
  @override
  String getLocalFlutterOption({required String k, dynamic hint}) => '';
  @override
  String mainGetLocalOption({required String key, dynamic hint}) =>
      switch (key) {
        'access_token' => 'test',
        kOptionEnableFlutterHttpOnRust => 'N',
        _ => '',
      };
  @override
  Future<bool> mainGetProxyStatus({dynamic hint}) async => false;
  @override
  Future<String> mainGetApiServer({dynamic hint}) async =>
      'https://example.com';
  @override
  Future<String> mainHandleRelayId({required String id, dynamic hint}) async {
    if (id == '456789012') throw PlatformException(code: 'lookup_failed');
    return id;
  }

  @override
  String mainUriPrefixSync({dynamic hint}) => 'rustdesk://';
  @override
  String mainGetAppNameSync({dynamic hint}) => 'RustDesk';
  @override
  String mainGetPeerOptionSync(
          {required String id, required String key, dynamic hint}) =>
      '';
  @override
  String mainGetPeerSync({required String id, dynamic hint}) => '{"info":{}}';
}

class _RustHttpBinding extends _Binding {
  // Mirror the single response per URL in Rust's ASYNC_HTTP_STATUS.
  final _status = <String, String>{};

  @override
  Future<bool> mainGetProxyStatus({dynamic hint}) async => true;

  @override
  Future<void> mainHttpRequest(
      {required String url,
      required String method,
      String? body,
      required String header,
      dynamic hint}) async {
    final first = _status.isEmpty;
    _status[url] = ' ';
    final uri = Uri.parse(url);
    final password = first ? 'old' : 'new';
    final entry = uri.path.endsWith('/peers')
        ? '{"id":"${uri.queryParameters['id']}"}'
        : '{"name":"Support","guid":"a","info":{"password":"$password"}}';
    Future.delayed(Duration(seconds: first ? 7 : 2), () {
      _status[url] = jsonEncode(
          {'body': '{"data":[$entry]}', 'headers': {}, 'status_code': 200});
    });
  }

  @override
  Future<String?> mainGetHttpStatus(
          {required String url, dynamic hint}) async =>
      _status[url];
}

void main() {
  test('explicit passwords and approval take precedence over password-ab', () {
    for (final option in ['password=provided', 'request-approval=true']) {
      final link = 'rustdesk://123456789?$option';
      expect(urlLinkToCmdArgs(Uri.parse('$link&password-ab=Support')),
          urlLinkToCmdArgs(Uri.parse(link)));
    }
  });

  testWidgets('password-ab links use only the named book and its member devices',
      (tester) async {
    isTest = true;
    platformFFI.setBindingForTesting(_Binding());
    await initGlobalFFI();
    final sessions = <Map<String, dynamic>>[];
    const channel = MethodChannel('mixin.one/flutter_multi_window');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'createWindow') {
        sessions.add(jsonDecode(call.arguments));
        if (sessions.last['id'] == '567890123') {
          throw PlatformException(code: 'window_failed');
        }
        return sessions.length;
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    Future<http.Response> respond(http.Request request) async {
      final url = request.url;
      if (url.path == '/api/ab/shared/profiles' &&
          url.queryParameters['name'] == '--R&D Team') {
        return http.Response('''{"total":2,"data":[
          {"name":"Other","guid":"a","info":{"password":"other"}},
          {"name":"--R&D Team","guid":"b","info":{"password":"default"}}]}''',
            200);
      }
      if (url.path == '/api/ab/peers' && url.queryParameters['ab'] == 'b') {
        final peer = switch (url.queryParameters['id']) {
          '123456789' => '{"id":"123456789","password":"device"}',
          '234567890' => '{"id":"234567890"}',
          _ => '{"id":"999999999","password":"other"}',
        };
        return http.Response('{"total":1,"data":[$peer]}', 200);
      }
      return http.Response('', 404);
    }

    await http.runWithClient(() async {
      handleUriLink(uriString: 'rustdesk://123456789?password-ab=--R%26D+Team');
      handleUriLink(
          cmdArgs: ['--file-transfer', '234567890', '--password-ab', '--R&D Team']);
      handleUriLink(
          uriString: 'rustdesk://view-camera/345678901?password-ab=--R%26D+Team');
      handleUriLink(
          uriString: 'rustdesk://terminal/456789012?password-ab=--R%26D+Team');
      handleUriLink(
          uriString: 'rustdesk://rdp/567890123?password-ab=--R%26D+Team');
      await tester.pumpAndSettle();
    }, () => MockClient(respond));

    expect(sessions, hasLength(5));
    final byId = {for (final session in sessions) session['id']: session};
    expect(byId['123456789']?['password'], 'device');
    expect(byId['123456789']?['isSharedPassword'], isTrue);
    expect(byId['234567890']?['password'], 'default');
    expect(byId['234567890']?['isSharedPassword'], isTrue);
    for (final id in ['345678901', '456789012', '567890123']) {
      expect(byId[id]!['isSharedPassword'], isNot(isTrue));
      expect(byId[id]!['password'], isNull);
    }

    Future<http.Response> slowResponse(http.Request request) async {
      await Future<void>.delayed(const Duration(seconds: 4));
      return respond(request);
    }

    sessions.clear();
    await http.runWithClient(() async {
      handleUriLink(
          uriString:
              'rustdesk://port-forward/123456789?password-ab=--R%26D+Team');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 5999));
      expect(sessions, isEmpty);
      await tester.pump(const Duration(milliseconds: 1));
      expect(sessions.single['password'], isNull);
      expect(sessions.single['isSharedPassword'], isFalse);
      await tester.pump(const Duration(seconds: 2));
      expect(sessions, hasLength(1));
    }, () => MockClient(slowResponse));
  });

  testWidgets('a second lookup cannot use a timed-out book response',
      (tester) async {
    isTest = true;
    platformFFI.setBindingForTesting(_RustHttpBinding());
    await initGlobalFFI();
    final lookup = gFFI.abModel.getSharedPasswordForLink;
    final first = lookup('Support', '123456789');
    await tester.pump();
    await tester.pump(const Duration(seconds: 6));
    expect(await first, isNull);

    final second = lookup('Support', '234567890');
    await tester.pump();
    await tester.pump(const Duration(seconds: 5));
    expect(await second, 'new');
  });
}
