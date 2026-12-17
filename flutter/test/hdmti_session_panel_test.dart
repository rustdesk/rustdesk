import 'package:flutter/services.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/pages/hdmti_session_panel.dart';
import 'package:flutter_hbb/desktop/widgets/windows_cm_window_position.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('panel size follows its content', () {
    Size size(
            {bool collapsed = false,
            bool side = false,
            int n = 1,
            int x = 0}) =>
        hdmtiPanelSize(
            collapsed: collapsed,
            sidePageOpen: side,
            clientCount: n,
            extraRows: x);
    expect(size(), kHdmtiPanelSize);
    expect(size(n: 0), kHdmtiPanelSize);
    expect(size(collapsed: true).height, lessThan(size().height));
    expect(size(x: 1).height, greaterThan(size().height));
    expect(size(n: 4), size(n: 9));
    expect(size(side: true).width, kHdmtiPanelSidePageWidth);
  });

  test('session time', () {
    expect(formatSessionTime(const Duration(minutes: 12, seconds: 47)),
        '00:12:47');
    expect(formatSessionTime(const Duration(hours: 30)), '30:00:00');
  });

  for (final scale in [1.0, 1.5]) {
    testWidgets('panel starts in the corner and keeps its place at $scale',
        (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      const windowChannel = MethodChannel('window_manager');
      const screenChannel = MethodChannel('flutter/windowsize');
      var bounds = const Rect.fromLTWH(100, 100, 300, 300);
      messenger.setMockMethodCallHandler(
          screenChannel,
          (_) async => {
                'frame': [bounds.left, bounds.top, bounds.width, bounds.height],
                'scaleFactor': scale,
                'screen': {
                  'frame': [0.0, 0.0, 1920.0, 1080.0],
                  'visibleFrame': [0.0, 0.0, 1920.0, 1040.0],
                  'scaleFactor': scale,
                },
              });
      messenger.setMockMethodCallHandler(windowChannel, (call) async {
        if (call.method == 'setBounds') {
          final a = call.arguments;
          final r = a['devicePixelRatio'] as double;
          bounds = Rect.fromLTWH(
              a['x'] * r, a['y'] * r, a['width'] * r, a['height'] * r);
        }
        return null;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(windowChannel, null);
        messenger.setMockMethodCallHandler(screenChannel, null);
      });

      await resizeHdmtiPanel(kHdmtiPanelSize);
      await moveHdmtiPanelToCorner();
      expect(bounds.bottomRight, Offset(1920 - 8 * scale, 1040 - 8 * scale));
      expect(bounds.size, kHdmtiPanelSize * scale);

      // Dragged, then grown: the bottom right corner does not move.
      bounds = bounds.shift(const Offset(-300, -200));
      final corner = bounds.bottomRight;
      await resizeHdmtiPanel(const Size(356, 400));
      expect(bounds.bottomRight, corner);

      // Near the top there is no room above, so it stays inside the screen.
      bounds = const Rect.fromLTWH(0, 0, 200, 64);
      await resizeHdmtiPanel(const Size(356, 400));
      expect(bounds.topLeft, Offset.zero);
    });
  }
}
