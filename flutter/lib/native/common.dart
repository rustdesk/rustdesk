import 'dart:ffi';
import 'dart:io';

final isAndroid_ = Platform.isAndroid;
final isIOS_ = Platform.isIOS;
final isWindows_ = Platform.isWindows;
final isMacOS_ = Platform.isMacOS;
final isLinux_ = Platform.isLinux;
final isWeb_ = false;
final isWebDesktop_ = false;

final isDesktop_ = Platform.isWindows || Platform.isMacOS || Platform.isLinux;

final isWebOnWindows_ = false;
final isWebOnLinux_ = false;
final isWebOnMacOS_ = false;

final isHyprland_ = Platform.isLinux &&
    (Platform.environment['HYPRLAND_INSTANCE_SIGNATURE'] ?? '').isNotEmpty;

/// Whether GTK runs on an X server (X11 or XWayland) rather than on Wayland.
bool isGdkX11Display_() {
  try {
    final gtk = DynamicLibrary.process();
    final display =
        gtk.lookupFunction<Pointer<Void> Function(), Pointer<Void> Function()>(
            'gdk_display_get_default')();
    final x11 = gtk.lookupFunction<IntPtr Function(), int Function()>(
        'gdk_x11_display_get_type')();
    final isA = gtk.lookupFunction<Int32 Function(Pointer<Void>, IntPtr),
        int Function(Pointer<Void>, int)>('g_type_check_instance_is_a');
    return display != nullptr && isA(display, x11) != 0;
  } catch (_) {
    return false;
  }
}
