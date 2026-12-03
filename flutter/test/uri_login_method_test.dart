import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_test/flutter_test.dart';

class _Binding extends Fake implements RustdeskImpl {
  String? disabledOption;

  @override
  String mainGetBuildinOption({required String key, dynamic hint}) =>
      key == disabledOption ? 'Y' : '';

  @override
  String mainUriPrefixSync({dynamic hint}) => 'rustdesk://';
}

void main() {
  final binding = _Binding();
  setUp(() {
    binding.disabledOption = null;
    platformFFI.setBindingForTesting(binding);
  });

  test('disabled connection commands and links cannot launch sessions', () {
    const options = {
      'view-camera': kOptionDisableViewCamera,
      'port-forward': kOptionDisableTcpTunneling,
      'rdp': kOptionDisableTcpTunneling,
      'terminal': kOptionDisableTerminal,
      'terminal-admin': kOptionDisableTerminal,
    };
    for (final option in options.values.toSet()) {
      binding.disabledOption = option;
      for (final entry in options.entries) {
        final command = '--${entry.key}';
        final uri =
            Uri.parse('rustdesk://${entry.key}/123?request-approval=true');
        if (entry.value == option) {
          expect(urlLinkToCmdArgs(uri), isNull);
          expect(handleUriLink(cmdArgs: [command, '123']), isFalse);
        } else {
          expect(urlLinkToCmdArgs(uri), [command, '123', '--request-approval']);
        }
      }
    }
  });

  test('toolbar-only settings leave connection links available', () {
    for (final (option, commands) in [
      (kOptionHideToolbarViewCamera, ['view-camera']),
      (kOptionHideToolbarTerminal, ['terminal', 'terminal-admin']),
      (kOptionHideToolbarTcpTunneling, ['port-forward', 'rdp']),
    ]) {
      binding.disabledOption = option;
      for (final command in commands) {
        expect(urlLinkToCmdArgs(Uri.parse('rustdesk://$command/123')),
            ['--$command', '123']);
      }
    }
  });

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
}
