import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

class AndroidMouseCaptureRegion extends StatelessWidget {
  const AndroidMouseCaptureRegion({
    super.key,
    required this.onMouseInteract,
    required this.onExit,
    required this.child,
  });

  final void Function(Offset position, {required bool clicked}) onMouseInteract;
  final ValueChanged<PointerExitEvent> onExit;
  final Widget child;

  void _reportMouse(PointerEvent event, {required bool clicked}) {
    if (event.kind == PointerDeviceKind.mouse && !event.synthesized) {
      onMouseInteract(event.localPosition, clicked: clicked);
    }
  }

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onExit: onExit,
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerHover: (event) => _reportMouse(event, clicked: false),
        onPointerUp: (event) => _reportMouse(event, clicked: true),
        child: child,
      ),
    );
  }
}
