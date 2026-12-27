import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart'
    show buildAndroidInviteLink, listenUniLinks, urlLinkToCmdArgs;
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a malformed incoming link stays out of the error log', () async {
    const link = 'rustdesk://demo:invalid/connect?label=review-sample';
    const channel = EventChannel('uni_links/events');
    final messenger =
        TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
    messenger.setMockStreamHandler(
      channel,
      MockStreamHandler.inline(onListen: (_, events) => events.success(link)),
    );
    addTearDown(() => messenger.setMockStreamHandler(channel, null));
    await expectLater(() async {
      final sub = listenUniLinks()!;
      await Future<void>.delayed(Duration.zero);
      await sub.cancel();
    },
        prints(allOf(
            contains('FormatException'), isNot(contains('review-sample')))));
  }, skip: isLinux);

  test('request-approval links preserve their connection type', () {
    for (final type in [
      'connect',
      'play',
      'file-transfer',
      'view-camera',
      'port-forward',
      'rdp',
      'terminal',
      'terminal-admin',
    ]) {
      expect(
        urlLinkToCmdArgs(
            Uri.parse('rustdesk://$type/123456789?request-approval=true')),
        ['--$type', '123456789', '--request-approval'],
      );
    }
    expect(
      urlLinkToCmdArgs(Uri.parse('rustdesk://123456789?request-approval=true')),
      ['--connect', '123456789', '--request-approval'],
    );
  });

  test('omitted and empty passwords retain automatic login', () {
    expect(urlLinkToCmdArgs(Uri.parse('rustdesk://123456789')),
        ['--connect', '123456789']);
    for (final query in ['password=', 'password=&request-approval=false']) {
      expect(urlLinkToCmdArgs(Uri.parse('rustdesk://123456789?$query')),
          ['--connect', '123456789', '--password', '']);
    }
  });

  test('request-approval ignores an explicit password in either order', () {
    for (final query in [
      'password=provided&request-approval=true',
      'request-approval=true&password=provided',
    ]) {
      expect(urlLinkToCmdArgs(Uri.parse('rustdesk://123456789?$query')),
          ['--connect', '123456789', '--request-approval']);
    }
  });

  test('Android invite links preserve host and scope', () {
    final link = buildAndroidInviteLink(
      androidId: '123456789',
      controllerId: '987654321',
      expiresMs: 1893456000000,
      scope: 'remote',
      server: 'example.com',
    );
    final uri = Uri.parse(link);
    expect(uri.authority, 'invite');
    expect(uri.path, '/123456789');
    expect(uri.queryParameters['controller'], '987654321');
    expect(uri.queryParameters['scope'], 'remote');
    expect(uri.queryParameters['nonce']!.length, greaterThanOrEqualTo(16));

    final args = urlLinkToCmdArgs(uri);
    expect(args?.first, '--invite');
    expect(args, containsAllInOrder([
      '--invite',
      '123456789@example.com',
      '--controller',
      '987654321',
    ]));
  });

  test('Android-created invite links do not require controller ID', () {
    final nonce = '0123456789abcdef0123456789abcdef';
    final link = buildAndroidInviteLink(
      androidId: '123456789',
      expiresMs: 1893456000000,
      nonce: nonce,
      scope: 'remote',
      server: 'example.com',
      key: 'test-key',
    );
    final uri = Uri.parse(link);
    expect(uri.queryParameters['controller'], isNull);
    expect(uri.queryParameters['nonce'], nonce);
    expect(uri.queryParameters['server'], 'example.com');
    expect(uri.queryParameters['key'], 'test-key');
    expect(urlLinkToCmdArgs(uri), containsAllInOrder([
      '--invite',
      '123456789@example.com?key=test-key',
      '--nonce',
      nonce,
    ]));
  });

  test('Android invite links preserve relay', () {
    final uri = Uri.parse(
      'rustdesk://invite/123456789'
      '?nonce=0123456789abcdef0123456789abcdef'
      '&expires=1893456000000&scope=remote&relay=true',
    );
    expect(urlLinkToCmdArgs(uri), contains('--relay'));
  });
}
