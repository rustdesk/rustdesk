import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/utils/multi_window_manager.dart';
import 'package:flutter_test/flutter_test.dart' hide isMacOS;

// Saved on the upper display: window_manager measures y from the top of the
// primary display.
const _mainFrame =
    '{"width":800.0,"height":600.0,"offsetWidth":100.0,"offsetHeight":-758.0,"isMaximized":false,"isFullscreen":false}';

class _Binding extends Fake implements RustdeskImpl {
  @override
  String mainGetEnv({required String key, dynamic hint}) => '';

  @override
  String getLocalFlutterOption({required String k, dynamic hint}) =>
      k == '${kWindowPrefix}Main' ? _mainFrame : '';

  @override
  bool isIncomingOnly({dynamic hint}) => false;

  @override
  bool isOutgoingOnly({dynamic hint}) => false;
}

void main() {
  testWidgets('main window reopens on a display above the primary one',
      (tester) async {
    platformFFI.setBindingForTesting(_Binding());
    final messenger = tester.binding.defaultBinaryMessenger;
    const windowChannel = MethodChannel('window_manager');
    const screenChannel = MethodChannel('flutter/windowsize');
    final positions = <Offset>[];
    messenger.setMockMethodCallHandler(windowChannel, (call) async {
      final args = call.arguments as Map;
      if (call.method == 'setBounds' && args.containsKey('x')) {
        positions.add(Offset(args['x'], args['y']));
      }
      return null;
    });
    // window_size measures y from the top of the highest display: a 1920x1080
    // primary display (listed first) with one of the same size above it.
    messenger.setMockMethodCallHandler(
        screenChannel,
        (call) async => [
              for (final top in [1080.0, 0.0])
                {
                  'frame': [0.0, top, 1920.0, 1080.0],
                  'visibleFrame': [0.0, top + 25, 1920.0, 1055.0],
                  'scaleFactor': 2.0,
                },
            ]);
    addTearDown(() {
      messenger.setMockMethodCallHandler(windowChannel, null);
      messenger.setMockMethodCallHandler(screenChannel, null);
    });

    await restoreWindowPosition(WindowType.Main);

    expect(positions, [const Offset(100, -758)]);
  }, skip: !isMacOS);
}
