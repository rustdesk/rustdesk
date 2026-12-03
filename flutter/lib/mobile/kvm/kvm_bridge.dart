// จุดเชื่อมระหว่าง UI ใหม่ (KVM) กับ core ของ RustDesk
//
// ⚠️ ไฟล์นี้เขียนจากความรู้เรื่องโครงสร้าง RustDesk โดยยังไม่ได้เปิดดู
// source ของ fork จริง (GitHub บล็อกการอ่านอัตโนมัติ) ชื่อ API ด้านล่างอาจต่างจาก
// commit ของคุณเล็กน้อย — ให้เทียบกับ flutter/lib/mobile/pages/remote_page.dart
// และ flutter/lib/models/input_model.dart ใน repo แล้วปรับเฉพาะบรรทัดที่มี TODO
//
// import 'package:flutter_hbb/common.dart';
// import 'package:flutter_hbb/models/model.dart';       // gFFI, ImagePaint
// import 'package:flutter_hbb/models/input_model.dart'; // InputModel
// import 'package:flutter_hbb/consts.dart';

import 'package:flutter/material.dart';
import 'kvm_controller_page.dart';

class KvmBridge {
  final String peerId;
  KvmBridge(this.peerId);

  // ตำแหน่งเคอร์เซอร์เสมือน (พิกัดจอรีโมต)
  double curX = 0, curY = 0;

  // TODO: เริ่มเชื่อมต่อ — ของเดิมใน RustDesk เรียกใน RemotePage.initState:
  //   gFFI.start(peerId, password: password);
  void connect(String password) {}

  // TODO: ตัดการเชื่อมต่อ — ของเดิม: gFFI.close();
  void disconnect() {}

  // แตะบนจอครึ่งบน = ย้ายเคอร์เซอร์ไปจุดนั้น แล้วคลิกซ้าย
  void tapAbsolute(double nx, double ny, {required double w, required double h}) {
    curX = nx * w;
    curY = ny * h;
    // TODO: gFFI.inputModel.moveMouse(curX, curY);
    // TODO: gFFI.inputModel.tap(MouseButtons.left);
  }

  // ทัชแพด = เลื่อนแบบสัมพัทธ์
  void moveDelta(double dx, double dy, {double gain = 1.6}) {
    curX += dx * gain;
    curY += dy * gain;
    // TODO: gFFI.inputModel.moveMouse(curX, curY);
  }

  void click(bool right) {
    // TODO: gFFI.inputModel.tap(right ? MouseButtons.right : MouseButtons.left);
  }

  void scroll(double dy) {
    // TODO: gFFI.inputModel.scroll(dy);  (หรือ sendMouse('wheel', ...))
  }

  void typeText(String s) {
    // TODO: gFFI.inputModel.inputString(s);
  }

  void key(String name) {
    // TODO: gFFI.inputModel.inputKey(name);  เช่น 'VK_BACK', 'VK_RETURN', 'VK_SPACE'
  }

  void shortcut(String s) {
    // 'Win', 'Ctrl+C', 'Alt+Tab', 'Tab', 'Esc'
    // TODO: map เป็น inputKey(..., ctrl: true) ฯลฯ
  }

  void switchMonitor(int i) {
    // TODO: bind.sessionSwitchDisplay(isDesktop: false, sessionId: gFFI.sessionId, value: Int32List.fromList([i]));
  }

  /// ประกอบหน้าควบคุมให้พร้อมใช้งาน
  Widget buildControllerPage(BuildContext context,
      {required String pcName, required Widget mirror, int monitors = 1}) {
    return KvmControllerPage(
      pcName: pcName,
      mirror: mirror, // TODO: ใช้ ImagePaint() จาก RustDesk
      monitorCount: monitors,
      onSwitchMonitor: switchMonitor,
      onDisconnect: () {
        disconnect();
        Navigator.of(context).pop();
      },
      onMoveDelta: (dx, dy) => moveDelta(dx, dy),
      onTapAbsolute: (nx, ny) => tapAbsolute(nx, ny, w: 1920, h: 1080), // TODO: ใช้ขนาดจอจริง
      onClick: click,
      onScroll: scroll,
      onType: typeText,
      onBackspace: () => key('VK_BACK'),
      onSpace: () => key('VK_SPACE'),
      onEnter: () => key('VK_RETURN'),
      onShortcut: shortcut,
    );
  }
}
