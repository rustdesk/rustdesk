import 'package:flutter/material.dart';

/// สี/สไตล์ตามดีไซน์ KVM Relay (remote_control_.html)
class Kvm {
  static const chassis = Color(0xFF0A0A0B);
  static const surface = Color(0xFF111113);
  static const elevated = Color(0xFF17171A);
  static const pad = Color(0xFF0D0D0F);
  static const hairline = Color(0xFF1E1E22);
  static const hairlineStrong = Color(0xFF2C2C32);
  static const ink = Color(0xFFE4E4E7);
  static const muted = Color(0xFF8E8E98);
  static const dim = Color(0xFF52525B);
  static const online = Color(0xFF10B981);
  static const amber = Color(0xFFF59E0B);
  static const mon2 = Color(0xFF38BDF8);

  static const mono = 'monospace';

  static TextStyle t(double size,
          {Color color = ink, FontWeight w = FontWeight.w400, double? ls}) =>
      TextStyle(
          fontFamily: mono,
          fontSize: size,
          color: color,
          fontWeight: w,
          letterSpacing: ls,
          height: 1.3);

  /// กรอบสี่เหลี่ยมคมแบบดีไซน์ (ไม่มีมุมโค้ง)
  static BoxDecoration box(
          {Color bg = surface,
          Color border = hairline,
          List<BoxShadow>? shadow}) =>
      BoxDecoration(
          color: bg, border: Border.all(color: border), boxShadow: shadow);

  static final onlineGlow = [
    BoxShadow(color: online.withOpacity(.65), blurRadius: 8)
  ];

  static ThemeData theme() => ThemeData.dark().copyWith(
        scaffoldBackgroundColor: chassis,
        colorScheme: const ColorScheme.dark(primary: amber, surface: surface),
      );
}

/// ปุ่มแบบ tactile (กดแล้วขอบเป็นสีเหลืองอำพัน)
class KvmButton extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final bool primary;
  final bool active;
  final EdgeInsets padding;
  const KvmButton(
      {super.key,
      required this.child,
      this.onTap,
      this.primary = false,
      this.active = false,
      this.padding = const EdgeInsets.symmetric(horizontal: 10, vertical: 7)});

  @override
  State<KvmButton> createState() => _KvmButtonState();
}

class _KvmButtonState extends State<KvmButton> {
  bool down = false;
  @override
  Widget build(BuildContext context) {
    final Color bg = widget.primary
        ? Kvm.amber
        : widget.active
            ? Kvm.amber.withOpacity(.18)
            : down
                ? const Color(0xFF25252B)
                : const Color(0xFF161619);
    final Color border = (widget.primary || widget.active || down)
        ? Kvm.amber
        : const Color(0xFF26262B);
    return GestureDetector(
      onTapDown: (_) => setState(() => down = true),
      onTapCancel: () => setState(() => down = false),
      onTapUp: (_) => setState(() => down = false),
      onTap: widget.onTap,
      child: Container(
        padding: widget.padding,
        transform: Matrix4.translationValues(0, down ? 1 : 0, 0),
        decoration: BoxDecoration(color: bg, border: Border.all(color: border)),
        alignment: Alignment.center,
        child: DefaultTextStyle(
            style: Kvm.t(12,
                color: widget.primary ? Kvm.chassis : Kvm.ink,
                w: widget.primary ? FontWeight.w600 : FontWeight.w500),
            child: widget.child),
      ),
    );
  }
}
