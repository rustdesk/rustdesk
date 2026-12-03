// นำโค้ดส่วนนี้ไปวางแทนเมธอด build ใน flutter/lib/mobile/pages/remote_page.dart
// อย่าลืม import '../widgets/touchpad_split_pane.dart';

int _activeDisplayIndex = 0;

@override
Widget build(BuildContext context) {
  final peerInfo = widget.ffi.ffiModel.pi;
  final displayCount = peerInfo.displays.length;

  return Scaffold(
    backgroundColor: const Color(0xFF0A0B0D),
    body: SafeArea(
      child: Column(
        children: [
          Expanded(
            flex: 1,
            child: Container(
              color: Colors.black,
              child: Column(
                children: [
                  Container(
                    height: 38,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    color: const Color(0xFF111317),
                    child: Row(
                      children: [
                        Container(
                          width: 7,
                          height: 7,
                          decoration: const BoxDecoration(
                            color: Color(0xFF22C55E),
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            peerInfo.hostname,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        _displaySwitchPill(
                          label: 'จอ 1 (หลัก)',
                          selected: _activeDisplayIndex == 0,
                          onTap: () => _switchMonitor(0),
                        ),
                        if (displayCount > 1) ...[
                          const SizedBox(width: 4),
                          _displaySwitchPill(
                            label: 'จอ 2',
                            selected: _activeDisplayIndex == 1,
                            onTap: () => _switchMonitor(1),
                          ),
                        ],
                        const SizedBox(width: 8),
                        GestureDetector(
                          onTap: () => Navigator.of(context).pop(),
                          child: const Icon(Icons.close, color: Colors.grey, size: 18),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: InteractiveViewer(
                      minScale: 1.0,
                      maxScale: 3.0,
                      child: ImageRender(ffi: widget.ffi),
                    ),
                  ),
                ],
              ),
            ),
          ),
          Expanded(
            flex: 1,
            child: TouchpadSplitPane(
              ffi: widget.ffi,
              onToggleSystemKeyboard: () {
                SystemChannels.textInput.invokeMethod('TextInput.show');
              },
            ),
          ),
        ],
      ),
    ),
  );
}

void _switchMonitor(int index) {
  setState(() => _activeDisplayIndex = index);
  widget.ffi.ffiModel.switchDisplay(index);
}

Widget _displaySwitchPill({
  required String label,
  required bool selected,
  required VoidCallback onTap,
}) {
  return GestureDetector(
    onTap: onTap,
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: selected ? const Color(0xFF232730) : Colors.transparent,
        borderRadius: BorderRadius.circular(5),
        border: Border.all(
          color: selected ? const Color(0xFF3E4554) : const Color(0xFF232730),
        ),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: selected ? Colors.white : Colors.grey,
          fontSize: 10,
          fontWeight: FontWeight.w600,
        ),
      ),
    ),
  );
}
