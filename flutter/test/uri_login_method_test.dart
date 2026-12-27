import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart'
    show isDesktop, isWeb, listenUniLinks, urlLinkToCmdArgs;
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

  test('password-ab for RDP and port forwarding on desktop and Web', () {
    for (final type in ['rdp', 'port-forward']) {
      final uri = Uri.parse('rustdesk://$type/123456789?password-ab=Support');
      expect(urlLinkToCmdArgs(uri), [
        '--$type',
        '123456789',
        if (isDesktop) ...['--password-ab', 'Support'],
      ]);
    }
  }, skip: !isDesktop && !isWeb);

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
}
