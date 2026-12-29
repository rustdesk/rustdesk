import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/desktop/pages/view_camera_tab_page.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:provider/provider.dart';

/// multi-tab desktop remote screen
class DesktopViewCameraScreen extends StatelessWidget {
  final Map<String, dynamic> params;

  DesktopViewCameraScreen({Key? key, required this.params}) : super(key: key) {
      // On Windows a camera view never grabs the keyboard, and the hook started
      // here can translate key presses system-wide, which doubles dead keys
      // typed in other apps (#17693).
      if (!isWindows) {
        bind.mainInitInputSource();
      }
      stateGlobal.getInputSource(force: true);
  }

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: gFFI.ffiModel),
          ChangeNotifierProvider.value(value: gFFI.imageModel),
          ChangeNotifierProvider.value(value: gFFI.cursorModel),
          ChangeNotifierProvider.value(value: gFFI.canvasModel),
        ],
        child: Scaffold(
          // Set transparent background for padding the resize area out of the flutter view.
          // This allows the wallpaper goes through our resize area. (Linux only now).
          backgroundColor: isLinux ? Colors.transparent : null,
          body: ViewCameraTabPage(
            params: params,
          ),
        ));
  }
}
