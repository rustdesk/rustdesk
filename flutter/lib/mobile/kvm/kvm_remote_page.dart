import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common/shared_state.dart';
import 'package:flutter_hbb/common/widgets/overlay.dart';
import 'package:flutter_hbb/common/widgets/remote_input.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:get/get.dart';
import 'package:provider/provider.dart';
import '../../common.dart';
import '../pages/remote_page.dart' show handleMobileLocalKeyEvent;
import 'kvm_bridge.dart';
import 'kvm_controller_page.dart';
import 'kvm_theme.dart';

/// แทน RemotePage ของ RustDesk บนมือถือ: วงจรชีวิตการเชื่อมต่อเหมือนเดิม
/// (gFFI.start / close) แต่หน้าจอเป็นแบบแบ่ง 50/50 ตามดีไซน์ KVM
class KvmRemotePage extends StatefulWidget {
  const KvmRemotePage({
    super.key,
    required this.id,
    this.loginMethod = '',
    this.password,
    this.isSharedPassword,
    this.forceRelay,
    this.pcName,
  });

  final String id;
  final String loginMethod;
  final String? password;
  final bool? isSharedPassword;
  final bool? forceRelay;
  final String? pcName;

  @override
  State<KvmRemotePage> createState() => _KvmRemotePageState();
}

class _KvmRemotePageState extends State<KvmRemotePage> {
  final _bridge = KvmBridge();
  final _uniqueKey = UniqueKey();
  final FocusNode _physicalFocusNode = FocusNode();

  SessionID get sessionId => gFFI.sessionId;

  @override
  void initState() {
    super.initState();
    gFFI.ffiModel.updateEventListener(sessionId, widget.id);
    gFFI.start(
      widget.id,
      loginMethod: widget.loginMethod,
      password: widget.password,
      isSharedPassword: widget.isSharedPassword,
      forceRelay: widget.forceRelay,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual, overlays: []);
      gFFI.dialogManager
          .showLoading(translate('Connecting...'), onCancel: closeConnection);
    });
    WakelockManager.enable(_uniqueKey);
    _physicalFocusNode.requestFocus();
    HardwareKeyboard.instance.addHandler(_handleLocalKeyEvent);
    gFFI.inputModel.listenToMouse(true);
    gFFI.qualityMonitorModel.checkShowQualityMonitor(sessionId);
    // ใช้แป้นพิมพ์ในแอปเท่านั้น ไม่เรียกซอฟต์คีย์บอร์ดของระบบ
    gFFI.invokeMethod("enable_soft_keyboard", false);
  }

  bool _handleLocalKeyEvent(KeyEvent event) => handleMobileLocalKeyEvent(event,
      remoteFocused: _physicalFocusNode.hasPrimaryFocus,
      inputModel: gFFI.inputModel);

  @override
  Future<void> dispose() async {
    HardwareKeyboard.instance.removeHandler(_handleLocalKeyEvent);
    // ปิดเซสชันทันทีตอน pop (เหตุผลเดียวกับ RemotePage.dispose)
    unawaited(bind.sessionClose(sessionId: sessionId));
    super.dispose();
    gFFI.inputModel.listenToMouse(false);
    gFFI.inputModel.resetModifiers();
    gFFI.imageModel.disposeImage();
    gFFI.cursorModel.disposeImages();
    await gFFI.invokeMethod("enable_soft_keyboard", true);
    _physicalFocusNode.dispose();
    gFFI.inputModel.keyboardInputAllowed = true;
    await gFFI.close();
    gFFI.dialogManager.dismissAll();
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual,
        overlays: SystemUiOverlay.values);
    WakelockManager.disable(_uniqueKey);
    removeSharedStates(widget.id);
  }

  @override
  Widget build(BuildContext context) {
    // rebuild เมื่อข้อมูลจอ/การเชื่อมต่อเปลี่ยน (เหมือน RemotePage)
    final ffiModel = Provider.of<FfiModel>(context);
    final pi = ffiModel.pi;

    return WillPopScope(
      onWillPop: () async {
        _bridge.disconnect();
        return false;
      },
      child: Obx(() => _rawInput(
            ffiModel,
            KvmControllerPage(
              pcName: widget.pcName ?? widget.id,
              route: 'RELAY',
              mirror: Container(
                color: MyTheme.canvasColor,
                child: Stack(children: [
                  ImagePaint(ffiModel: ffiModel),
                  if (showCursorPaint) CursorPaint(widget.id),
                ]),
              ),
              monitorCount: pi.displays.length.clamp(1, 99),
              activeMonitor:
                  pi.currentDisplay is int && pi.currentDisplay >= 0
                      ? pi.currentDisplay
                      : 0,
              onSwitchMonitor: _bridge.switchMonitor,
              onDisconnect: _bridge.disconnect,
              onMirrorSize: (s) => _bridge.mirrorSize = s,
              onMoveDelta: _bridge.moveDelta,
              onTapAbsolute: (p, _) => _bridge.tapAbsolute(p),
              onClick: _bridge.click,
              onScroll: _bridge.scroll,
              onType: _bridge.typeText,
              onBackspace: _bridge.backspace,
              onSpace: _bridge.space,
              onEnter: _bridge.enter,
              onShortcut: _bridge.shortcut,
              onModifier: _bridge.setModifier,
            ),
          )),
    );
  }

  /// รับเมาส์/คีย์บอร์ดจริงที่ต่อกับมือถือ (เหมือน getRawPointerAndKeyBody)
  Widget _rawInput(FfiModel ffiModel, Widget child) {
    return RawPointerMouseRegion(
      cursor: ffiModel.keyboard ? SystemMouseCursors.none : MouseCursor.defer,
      inputModel: gFFI.inputModel,
      child: gFFI.ffiModel.pi.isSet.isTrue
          ? RawKeyFocusScope(
              focusNode: _physicalFocusNode,
              inputModel: gFFI.inputModel,
              child: child)
          : child,
    );
  }
}
