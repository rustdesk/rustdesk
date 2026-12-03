import 'package:flutter/material.dart';
import 'kvm_theme.dart';

class KvmDevice {
  final String id; // RustDesk peer id
  final String name;
  final String deviceId; // แสดงผลเป็น ID
  final bool online;
  final String route; // เช่น "WAN / Relay"
  final String spec; // เช่น "WIN11 PRO · DUAL MON"
  const KvmDevice(
      {required this.id,
      required this.name,
      required this.deviceId,
      required this.online,
      this.route = 'WAN / Relay',
      this.spec = ''});
}

/// หน้าที่ 1: รายการเครื่อง + เชื่อมต่อด้วย Device ID + ป๊อปอัปรหัสผ่าน
class KvmDeviceListPage extends StatefulWidget {
  final List<KvmDevice> devices;
  final Future<void> Function() onRefresh;
  final void Function(KvmDevice dev, String password) onConnect;
  final void Function(String deviceId) onQuickConnect;
  final bool wrongPassword;
  const KvmDeviceListPage(
      {super.key,
      required this.devices,
      required this.onRefresh,
      required this.onConnect,
      required this.onQuickConnect,
      this.wrongPassword = false});

  @override
  State<KvmDeviceListPage> createState() => _KvmDeviceListPageState();
}

class _KvmDeviceListPageState extends State<KvmDeviceListPage> {
  final idCtrl = TextEditingController();

  @override
  Widget build(BuildContext context) {
    final onlineCount = widget.devices.where((d) => d.online).length;
    return Theme(
      data: Kvm.theme(),
      child: Scaffold(
        backgroundColor: Kvm.chassis,
        body: SafeArea(
          child: Column(children: [
            _statusBar(),
            Expanded(
              child: ListView(padding: const EdgeInsets.all(16), children: [
                Container(
                  padding: const EdgeInsets.only(bottom: 12),
                  decoration: const BoxDecoration(
                      border: Border(bottom: BorderSide(color: Kvm.hairline))),
                  child: Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Expanded(
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                              Text('CLOUD RELAY & DIRECT P2P',
                                  style: Kvm.t(10, color: Kvm.muted, ls: 1.5)),
                              const SizedBox(height: 2),
                              Text('เครื่องคอมพิวเตอร์ของฉัน',
                                  style: Kvm.t(18, w: FontWeight.w600)),
                            ])),
                        KvmButton(
                            onTap: widget.onRefresh,
                            child: const Text('รีเฟรช')),
                      ]),
                ),
                const SizedBox(height: 12),
                _quickConnect(),
                const SizedBox(height: 14),
                Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text('รายการเครื่องที่บันทึกไว้',
                          style: Kvm.t(11, color: Kvm.muted)),
                      Text('● $onlineCount ออนไลน์',
                          style: Kvm.t(11,
                              color: onlineCount > 0 ? Kvm.online : Kvm.dim)),
                    ]),
                const SizedBox(height: 8),
                for (final d in widget.devices) ...[
                  d.online ? _onlineCard(d) : _offlineCard(d),
                  const SizedBox(height: 10),
                ],
                Container(
                  margin: const EdgeInsets.only(top: 4),
                  padding: const EdgeInsets.only(top: 10),
                  decoration: const BoxDecoration(
                      border: Border(top: BorderSide(color: Kvm.hairline))),
                  child: Text.rich(TextSpan(
                      style: Kvm.t(11, color: Kvm.muted),
                      children: const [
                        TextSpan(text: 'เครื่องที่มีจุดสีเขียว '),
                        TextSpan(
                            text: '● ออนไลน์ · พร้อมเชื่อมต่อ',
                            style: TextStyle(color: Kvm.online)),
                        TextSpan(
                            text:
                                ' สามารถเชื่อมต่อได้ทันทีแม้ใช้งานผ่าน 4G/5G หรือ Wi-Fi ต่างเครือข่าย'),
                      ])),
                ),
              ]),
            ),
          ]),
        ),
      ),
    );
  }

  Widget _statusBar() => Container(
        height: 32,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        decoration: const BoxDecoration(
            color: Kvm.surface,
            border: Border(bottom: BorderSide(color: Kvm.hairline))),
        child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          Text('KVM-RELAY', style: Kvm.t(11, color: Kvm.amber, ls: 1)),
          Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
              decoration: Kvm.box(bg: Kvm.pad),
              child: Text('5G · INTERNET RELAY',
                  style: Kvm.t(10, color: Kvm.online))),
        ]),
      );

  Widget _quickConnect() => Container(
        padding: const EdgeInsets.all(10),
        decoration: Kvm.box(),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
            Text('+ เชื่อมต่อนอกเครือข่ายด้วย Device ID',
                style: Kvm.t(11, color: Kvm.muted)),
            Text('ANY NETWORK', style: Kvm.t(10, color: Kvm.dim)),
          ]),
          const SizedBox(height: 6),
          Row(children: [
            Expanded(
              child: TextField(
                controller: idCtrl,
                textCapitalization: TextCapitalization.characters,
                style: Kvm.t(12),
                cursorColor: Kvm.amber,
                decoration: InputDecoration(
                  isDense: true,
                  filled: true,
                  fillColor: Kvm.pad,
                  hintText: 'เช่น 849 210 331',
                  hintStyle: Kvm.t(12, color: Kvm.dim),
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                  enabledBorder: const OutlineInputBorder(
                      borderRadius: BorderRadius.zero,
                      borderSide: BorderSide(color: Kvm.hairline)),
                  focusedBorder: const OutlineInputBorder(
                      borderRadius: BorderRadius.zero,
                      borderSide: BorderSide(color: Kvm.amber)),
                ),
              ),
            ),
            const SizedBox(width: 6),
            KvmButton(
                primary: true,
                onTap: () {
                  final v = idCtrl.text.trim();
                  if (v.isNotEmpty) widget.onQuickConnect(v);
                },
                child: const Text('ค้นหา')),
          ]),
        ]),
      );

  Widget _onlineCard(KvmDevice d) => InkWell(
        onTap: () => _askPassword(d),
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: Kvm.box(border: Kvm.hairlineStrong),
          child: Column(children: [
            Row(children: [
              Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(
                      color: Kvm.online,
                      shape: BoxShape.circle,
                      boxShadow: Kvm.onlineGlow)),
              const SizedBox(width: 8),
              Expanded(
                  child: Text(d.name,
                      overflow: TextOverflow.ellipsis,
                      style: Kvm.t(14, w: FontWeight.w600))),
              _chip(d.route, Kvm.muted),
            ]),
            const SizedBox(height: 6),
            Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
              Text('● ออนไลน์ · พร้อมเชื่อมต่อ',
                  style: Kvm.t(11, color: Kvm.online, w: FontWeight.w500)),
              Text('ID: ${d.deviceId}', style: Kvm.t(11, color: Kvm.muted)),
            ]),
            const SizedBox(height: 6),
            Container(
              padding: const EdgeInsets.only(top: 6),
              decoration: const BoxDecoration(
                  border: Border(top: BorderSide(color: Kvm.hairline))),
              child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(d.spec, style: Kvm.t(10, color: Kvm.dim)),
                    Text('แตะเพื่อเชื่อมต่อ →', style: Kvm.t(10)),
                  ]),
            ),
          ]),
        ),
      );

  Widget _offlineCard(KvmDevice d) => Opacity(
        opacity: .6,
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: Kvm.box(bg: Kvm.pad),
          child: Column(children: [
            Row(children: [
              Container(
                  width: 10,
                  height: 10,
                  decoration: const BoxDecoration(
                      color: Kvm.dim, shape: BoxShape.circle)),
              const SizedBox(width: 8),
              Expanded(
                  child: Text(d.name,
                      overflow: TextOverflow.ellipsis,
                      style: Kvm.t(14, color: Kvm.muted))),
              _chip('OFFLINE', Kvm.dim),
            ]),
            const SizedBox(height: 6),
            Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
              Text('ออฟไลน์ · ไม่พร้อมเชื่อมต่อ',
                  style: Kvm.t(11, color: Kvm.dim)),
              Text('ID: ${d.deviceId}', style: Kvm.t(11, color: Kvm.dim)),
            ]),
          ]),
        ),
      );

  Widget _chip(String s, Color c) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: Kvm.box(bg: Kvm.pad),
      child: Text(s, style: Kvm.t(10, color: c)));

  void _askPassword(KvmDevice d) {
    final pw = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: Kvm.surface,
        shape: const RoundedRectangleBorder(
            side: BorderSide(color: Kvm.hairlineStrong)),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('● ออนไลน์ · พร้อมเชื่อมต่อ',
                    style: Kvm.t(10, color: Kvm.online)),
                const SizedBox(height: 4),
                Text(d.name, style: Kvm.t(14, w: FontWeight.w600)),
                Text('ID: ${d.deviceId} · Internet Relay · Encrypted',
                    style: Kvm.t(11, color: Kvm.muted)),
                const Divider(color: Kvm.hairline, height: 24),
                Text('รหัสผ่านของคอมเครื่องนี้',
                    style: Kvm.t(11, color: Kvm.muted)),
                const SizedBox(height: 4),
                TextField(
                  controller: pw,
                  obscureText: true,
                  autofocus: true,
                  style: Kvm.t(14, ls: 3),
                  cursorColor: Kvm.amber,
                  decoration: const InputDecoration(
                    isDense: true,
                    filled: true,
                    fillColor: Kvm.pad,
                    enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.zero,
                        borderSide: BorderSide(color: Kvm.hairlineStrong)),
                    focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.zero,
                        borderSide: BorderSide(color: Kvm.amber)),
                  ),
                ),
                if (widget.wrongPassword)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                        'รหัสผ่านไม่ถูกต้อง กรุณาตรวจสอบรหัสผ่านที่ตั้งไว้บนเครื่องคอมพิวเตอร์',
                        style: Kvm.t(11, color: Kvm.amber)),
                  ),
                const SizedBox(height: 14),
                Row(children: [
                  Expanded(
                      child: KvmButton(
                          onTap: () => Navigator.pop(ctx),
                          child: const Text('ยกเลิก'))),
                  const SizedBox(width: 8),
                  Expanded(
                      child: KvmButton(
                          primary: true,
                          onTap: () {
                            Navigator.pop(ctx);
                            widget.onConnect(d, pw.text);
                          },
                          child: const Text('เชื่อมต่อ'))),
                ]),
              ]),
        ),
      ),
    );
  }
}
