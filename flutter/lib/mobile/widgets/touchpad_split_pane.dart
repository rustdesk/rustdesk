import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/models/model.dart';

class TouchpadSplitPane extends StatefulWidget {
  final FFI ffi;
  final VoidCallback onToggleSystemKeyboard;

  const TouchpadSplitPane({
    Key? key,
    required this.ffi,
    required this.onToggleSystemKeyboard,
  }) : super(key: key);

  @override
  State<TouchpadSplitPane> createState() => _TouchpadSplitPaneState();
}

class _TouchpadSplitPaneState extends State<TouchpadSplitPane> {
  bool _isKeyboardMode = false;
  bool _isThaiLayout = false;

  void _handlePanUpdate(DragUpdateDetails details) {
    final dx = details.delta.dx * 1.4;
    final dy = details.delta.dy * 1.4;
    widget.ffi.inputModel.sendMouseMove(dx, dy, relative: true);
  }

  void _sendMouseClick(String button) {
    HapticFeedback.lightImpact();
    widget.ffi.inputModel.tap(button);
  }

  void _sendKey(String keyLabel, {bool isShortcut = false}) {
    HapticFeedback.selectionClick();
    if (isShortcut) {
      widget.ffi.inputModel.sendKeyEvent(keyLabel);
    } else {
      widget.ffi.inputModel.inputChar(keyLabel);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      color: const Color(0xFF0A0B0D),
      child: Column(
        children: [
          _buildModeSwitcherBar(),
          Expanded(
            child: _isKeyboardMode
                ? _buildFullBottomKeyboard()
                : _buildFullBottomTouchpad(),
          ),
        ],
      ),
    );
  }

  Widget _buildModeSwitcherBar() {
    return Container(
      height: 44,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: const BoxDecoration(
        color: Color(0xFF111317),
        border: Border(
          top: BorderSide(color: Color(0xFF232730), width: 1),
          bottom: BorderSide(color: Color(0xFF232730), width: 1),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: _modeTabButton(
              label: 'ทัชแพด',
              icon: Icons.touch_app_outlined,
              active: !_isKeyboardMode,
              onTap: () => setState(() => _isKeyboardMode = false),
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: _modeTabButton(
              label: 'แป้นพิมพ์',
              icon: Icons.keyboard_alt_outlined,
              active: _isKeyboardMode,
              onTap: () => setState(() => _isKeyboardMode = true),
            ),
          ),
        ],
      ),
    );
  }

  Widget _modeTabButton({
    required String label,
    required IconData icon,
    required bool active,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        decoration: BoxDecoration(
          color: active ? const Color(0xFF232730) : Colors.transparent,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(
            color: active ? const Color(0xFF3A4150) : Colors.transparent,
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 15, color: active ? Colors.white : Colors.grey),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: active ? Colors.white : Colors.grey,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFullBottomTouchpad() {
    return Padding(
      padding: const EdgeInsets.all(10),
      child: Column(
        children: [
          Expanded(
            child: GestureDetector(
              onPanUpdate: _handlePanUpdate,
              onTap: () => _sendMouseClick('left'),
              onDoubleTap: () {
                _sendMouseClick('left');
                _sendMouseClick('left');
              },
              child: Container(
                width: double.infinity,
                decoration: BoxDecoration(
                  color: const Color(0xFF121418),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: const Color(0xFF232730)),
                ),
                child: const Center(
                  child: Text(
                    'TOUCHPAD SURFACE',
                    style: TextStyle(
                      color: Color(0xFF3F4654),
                      fontSize: 11,
                      letterSpacing: 1.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 44,
            child: Row(
              children: [
                Expanded(
                  child: _clickButton('คลิกซ้าย', () => _sendMouseClick('left')),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _clickButton('คลิกขวา', () => _sendMouseClick('right')),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _clickButton(String label, VoidCallback onPressed) {
    return Material(
      color: const Color(0xFF171A20),
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: onPressed,
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: const Color(0xFF282D37)),
          ),
          alignment: Alignment.center,
          child: Text(
            label,
            style: const TextStyle(
              color: Color(0xFFD1D5DB),
              fontSize: 12,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildFullBottomKeyboard() {
    final rowsEN = [
      ['Q', 'W', 'E', 'R', 'T', 'Y', 'U', 'I', 'O', 'P'],
      ['A', 'S', 'D', 'F', 'G', 'H', 'J', 'K', 'L'],
      ['Z', 'X', 'C', 'V', 'B', 'N', 'M', '⌫'],
    ];
    final rowsTH = [
      ['ๆ', 'ไ', 'ำ', 'พ', 'ะ', 'ั', 'ี', 'ร', 'น', 'ย'],
      ['ฟ', 'ห', 'ก', 'ด', 'เ', '้', '่', 'า', 'ส'],
      ['ผ', 'ป', 'แ', 'อ', 'ิ', 'ื', 'ท', '⌫'],
    ];
    final activeRows = _isThaiLayout ? rowsTH : rowsEN;

    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 6, 6, 8),
      child: Column(
        children: [
          SizedBox(
            height: 30,
            child: Row(
              children: [
                _shortcutChip('Win', () => _sendKey('MetaLeft', isShortcut: true)),
                _shortcutChip('Ctrl+C', () => _sendKey('CtrlC', isShortcut: true)),
                _shortcutChip('Ctrl+V', () => _sendKey('CtrlV', isShortcut: true)),
                _shortcutChip('Alt+Tab', () => _sendKey('AltTab', isShortcut: true)),
                const Spacer(),
                _shortcutChip('คีย์บอร์ดมือถือ', widget.onToggleSystemKeyboard),
              ],
            ),
          ),
          const SizedBox(height: 6),
          ...activeRows.map((row) => Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Row(
                    children: row.map((key) {
                      return Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 2),
                          child: _keyCap(
                            key,
                            onTap: () => key == '⌫'
                                ? _sendKey('Backspace', isShortcut: true)
                                : _sendKey(key),
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                ),
              )),
          SizedBox(
            height: 38,
            child: Row(
              children: [
                SizedBox(
                  width: 58,
                  child: _keyCap(
                    _isThaiLayout ? 'EN' : 'TH',
                    isSpecial: true,
                    onTap: () => setState(() => _isThaiLayout = !_isThaiLayout),
                  ),
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: _keyCap('Space', onTap: () => _sendKey(' ')),
                ),
                const SizedBox(width: 4),
                SizedBox(
                  width: 68,
                  child: _keyCap(
                    'Enter',
                    isSpecial: true,
                    onTap: () => _sendKey('Return', isShortcut: true),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _shortcutChip(String label, VoidCallback onTap) {
    return Padding(
      padding: const EdgeInsets.only(right: 4),
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: const Color(0xFF171A20),
            borderRadius: BorderRadius.circular(5),
            border: Border.all(color: const Color(0xFF282D37)),
          ),
          child: Text(
            label,
            style: const TextStyle(color: Color(0xFF9CA3AF), fontSize: 10),
          ),
        ),
      ),
    );
  }

  Widget _keyCap(String label, {bool isSpecial = false, required VoidCallback onTap}) {
    return Material(
      color: isSpecial ? const Color(0xFF222731) : const Color(0xFF16191F),
      borderRadius: BorderRadius.circular(6),
      child: InkWell(
        borderRadius: BorderRadius.circular(6),
        onTap: onTap,
        child: Container(
          alignment: Alignment.center,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: const Color(0xFF2A2F3A)),
          ),
          child: Text(
            label,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 13,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }
}
