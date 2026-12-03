# KVM Mobile UI สำหรับ RustDesk (Flutter)

ชุดไฟล์นี้คือ UI ฝั่งมือถือที่ทำตามดีไซน์ `remote_control_.html`
ฝั่งคอมพิวเตอร์ใช้ตัวติดตั้ง RustDesk Desktop มาตรฐานตามที่ต้องการ ไม่ต้องแก้อะไร

## สถานะ (อ่านก่อน)
- **ยังไม่ได้ build เป็น APK** — สภาพแวดล้อมที่ผมใช้ไม่มีอินเทอร์เน็ต, Flutter, Android SDK/NDK, Rust และ vcpkg
  และ GitHub บล็อกไม่ให้อ่าน source ใน `flutter/` ของ fork
- โค้ดยังไม่ได้คอมไพล์/ทดสอบ ควรรัน `flutter analyze` แล้วแก้ error เล็กน้อยก่อน
- `kvm_theme.dart`, `kvm_device_list_page.dart`, `kvm_controller_page.dart` เป็น UI ล้วน (ไม่พึ่ง API ของ RustDesk)
- `kvm_bridge.dart` และ `kvm_remote_page.dart` เขียนจาก `remote_page.dart` / `input_model.dart` ของ fork คุณจริงแล้ว
  (ยังไม่ได้เห็น `model.dart`, `common.dart`, `connection_page.dart` — ดูหัวข้อ "ที่ยังไม่ได้ยืนยัน")

## ไฟล์
| ไฟล์ | หน้าที่ |
|---|---|
| `kvm_theme.dart` | สี ฟอนต์ ปุ่ม tactile ตามดีไซน์ (ดำ/เหลืองอำพัน/เขียวออนไลน์) |
| `kvm_device_list_page.dart` | หน้ารายการเครื่อง: ป้ายออนไลน์สีเขียว, Device ID, ช่องเชื่อมต่อด้วย ID, ป๊อปอัปรหัสผ่าน |
| `kvm_controller_page.dart` | หน้าควบคุมแบ่ง 50/50: จอคอมครึ่งบน + ทัชแพด/แป้นพิมพ์ไทย-EN ครึ่งล่าง, สลับจอ 1/2 |
| `kvm_bridge.dart` | เชื่อม callback ของ UI เข้ากับ `gFFI` / `InputModel` (เมาส์ ทัชแพด เลื่อน พิมพ์ ปุ่มลัด สลับจอ) |
| `kvm_remote_page.dart` | แทน `RemotePage` บนมือถือ: เริ่ม/ปิดเซสชันเหมือนเดิม แต่แสดงหน้าควบคุมแบบ KVM |

## วิธีใส่ใน fork
1. คัดลอกโฟลเดอร์ `flutter/lib/mobile/kvm/` ไปไว้ใน repo ที่ `flutter/lib/mobile/`
2. ใน `flutter/lib/mobile/pages/home_page.dart` (หรือที่ที่เรียก `ConnectionPage`) สลับหน้าแรกเป็น `KvmDeviceListPage`
   โดยป้อนรายการเครื่องจาก `gFFI.recentPeersModel` / `favoritePeersModel` และสถานะออนไลน์จาก `bind.queryOnlines`
3. ตอนกดเชื่อมต่อ ให้ push `KvmRemotePage(id: ..., password: ...)` แทน `RemotePage(...)`
4. รัน `cd flutter && flutter analyze`

## ที่ยังไม่ได้ยืนยัน (ต้องดูไฟล์เพิ่ม)
- **พิกัดเคอร์เซอร์เมื่อจอแบ่งครึ่ง** — `handleMouse` แปลงตำแหน่งนิ้วเป็นพิกัดรีโมตผ่าน `CanvasModel`
  ซึ่งอาจคำนวณจากขนาดทั้งหน้าจอ ไม่ใช่ครึ่งบน ถ้าเคอร์เซอร์เลื่อนไม่ตรงจุดแตะ ต้องดู `CanvasModel`
  ใน `models/model.dart` เพื่อบังคับขนาดแคนวาสให้เท่ากรอบครึ่งบน
- `kvm_remote_page.dart` ข้ามบางส่วนของ RemotePage เดิม (แชท, quality monitor overlay, Wayland keyboard prompt, FloatingMouse, ปุ่มสลับ touch mode)
- ชื่อ import (`common.dart`, `common/widgets/overlay.dart` ฯลฯ) อ้างตาม import ใน `remote_page.dart`; `openMonitorInTheSameTab`, `clientClose`, `showCursorPaint`, `WakelockManager` ต้องมองเห็นผ่าน import เหล่านั้น
- หน้ารายการเครื่อง (`KvmDeviceListPage`) ยังไม่ได้ผูกกับข้อมูลเพื่อน/สถานะออนไลน์ เพราะยังไม่ได้เห็น `connection_page.dart` และ peer models

## Build APK
ไม่ต้อง build บนเครื่องเอง ใช้ GitHub Actions ของ fork ได้:
- Push การแก้ไขขึ้น fork → แท็บ **Actions** → เลือก workflow Flutter build ที่มีอยู่แล้วใน `.github/workflows/`
  (ต้นฉบับ RustDesk มี job สำหรับ Android) → **Run workflow**
- ถ้า workflow ต้องการ keystore/secrets สำหรับเซ็น APK ให้ตั้งค่าใน Settings → Secrets หรือแก้ให้ build แบบ debug/unsigned
- หรือ build เองตามเอกสารทางการ: https://rustdesk.com/docs/en/dev/build/android/
  (ต้องมี Flutter, Rust, Android NDK, vcpkg — ใช้เวลานานและกินพื้นที่มาก)

## ข้อควรระวังเรื่องดีไซน์กับ RustDesk จริง
- ดีไซน์ใช้ ID แบบ `KVM-849-210` แต่ RustDesk ใช้ ID ตัวเลข 9 หลัก — UI ใหม่แสดงตามที่ core ให้มา
- สถานะ "ออนไลน์" ของ RustDesk มาจาก rendezvous server (ของ public หรือที่คุณตั้งเอง)
- ปุ่ม Win/Ctrl/Alt ในดีไซน์เป็นปุ่มลัดแบบกดครั้งเดียว (Win, Ctrl+C, Alt+Tab ฯลฯ)
- แก้คีย์บอร์ดไทยจากดีไซน์ 2 จุดที่เป็นสองตัวอักษรในปุ่มเดียว (`แอ`, `่า`) ให้เป็นปุ่มละตัว
- ฟอนต์ใช้ monospace ของระบบ ถ้าต้องการ IBM Plex Sans Thai / JetBrains Mono ให้เพิ่มใน `pubspec.yaml` (assets/fonts)
