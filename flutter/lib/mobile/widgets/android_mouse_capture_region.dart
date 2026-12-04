import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

class AndroidMouseCaptureRegion extends StatelessWidget {
  const AndroidMouseCaptureRegion({
    super.key,
    required this.onMouseClick,
    required this.child,
  });

  final ValueChanged<Offset> onMouseClick;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerUp: (event) {
        if (event.kind == PointerDeviceKind.mouse &&
            !event.synthesized &&
            event.buttons == 0) {
          onMouseClick(event.localPosition);
        }
      },
      child: child,
    );
  }
}
