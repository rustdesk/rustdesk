import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/main.dart';
import 'package:flutter_hbb/common.dart';

enum SystemWindowTheme { light, dark }

/// The platform channel for RustDesk.
class RdPlatformChannel {
  RdPlatformChannel._();

  static final RdPlatformChannel _windowUtil = RdPlatformChannel._();

  static RdPlatformChannel get instance => _windowUtil;

  final MethodChannel _hostMethodChannel =
      MethodChannel("org.rustdesk.rustdesk/host");
  final MethodChannel _shortcutsInhibitChannel =
      MethodChannel("org.rustdesk.rustdesk/shortcuts_inhibit");
  final MethodChannel _windowChannel =
      MethodChannel("org.rustdesk.rustdesk/window");

  Future<void> setFileDropEnabled(bool enabled) =>
      _windowChannel.invokeMethod<void>("setFileDropEnabled", enabled);

  Future<void> registerFileDrop() =>
      _hostMethodChannel.invokeMethod<void>("registerFileDrop");

  /// Let this sub-window inhibit compositor shortcuts on Wayland while it has
  /// focus.
  Future<void> enableShortcutsInhibit() async {
    if (!isLinux) return;
    try {
      await _shortcutsInhibitChannel.invokeMethod("enable");
    } on MissingPluginException {
      // Builds without HAS_KEYBOARD_SHORTCUTS_INHIBIT register no channel.
    }
  }

  /// Put this window above the other ones without taking the keyboard focus.
  /// Windows keeps a window that only asks for focus behind the application
  /// the user works in.
  Future<void> raiseWindow() async {
    if (!isWindows) return;
    try {
      await _windowChannel.invokeMethod("raise");
    } catch (e) {
      debugPrint("Failed to raise the window: $e");
    }
  }

  /// Bump the position of the mouse cursor, if applicable
  Future<bool> bumpMouse({required int dx, required int dy}) async {
    // No debug output; this call is too chatty.

    bool? result = await _hostMethodChannel
      .invokeMethod("bumpMouse", {"dx": dx, "dy": dy});

    return result ?? false;
  }

  /// Change the theme of the system window
  Future<void> changeSystemWindowTheme(SystemWindowTheme theme) {
    assert(isMacOS);
    if (kDebugMode) {
      print(
          "[Window ${kWindowId ?? 'Main'}] change system window theme to ${theme.name}");
    }
    return _hostMethodChannel
        .invokeMethod("setWindowTheme", {"themeName": theme.name});
  }

  /// Terminate .app manually.
  Future<void> terminate() {
    assert(isMacOS);
    return _hostMethodChannel.invokeMethod("terminate");
  }
}
