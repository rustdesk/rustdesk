import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/platform_model.dart';

class PrinterScale extends StatefulWidget {
  final bool enabled;

  const PrinterScale({super.key, this.enabled = true});

  @override
  State<PrinterScale> createState() => _PrinterScaleState();
}

class _PrinterScaleState extends State<PrinterScale> {
  static const _fit = 'fit';
  static const _actual = '';
  static const _custom = 'custom';
  static const _fullSize = '100';
  static const _fieldHeight = 42.0;
  static const _fieldWidth = 120.0;
  static const _arrowWidth = 32.0;
  final _field = TextEditingController();
  late String _mode;
  String _percent = _fullSize;

  @override
  void initState() {
    super.initState();
    final value = bind.mainGetLocalOption(key: kKeyPrinterScale);
    _mode = value == _fit || value == _actual ? value : _custom;
    if (_mode == _custom) _percent = value;
    _field.text = _display;
  }

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  String get _display {
    if (_mode == _fit) return translate('Auto');
    return _mode == _actual ? _fullSize : _percent;
  }

  void _save() {
    if (_field.text != _display) _field.text = _display;
    bind.mainSetLocalOption(
        key: kKeyPrinterScale, value: _mode == _custom ? _percent : _mode);
  }

  bool _valid(int? value) =>
      value != null && value > 0 && value <= kScaleCustomMaxPercent;

  void _setPercent(String value) {
    if (value.isEmpty) return;
    setState(() => _percent = value);
    _save();
  }

  VoidCallback? _step(int step) {
    final percent = int.tryParse(_percent);
    final next = percent == null ? null : percent + step;
    return _valid(next) ? () => _setPercent('$next') : null;
  }

  Widget _arrow(int step) {
    return IconButton(
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints.tightFor(
          width: _arrowWidth, height: _fieldHeight / 2),
      icon: Icon(step > 0 ? Icons.arrow_drop_up : Icons.arrow_drop_down),
      onPressed: _step(step),
    );
  }

  Widget _percentage(bool editable) {
    return Focus(
      onKeyEvent: (_, event) {
        if (!editable || event is KeyUpEvent) return KeyEventResult.ignored;
        final key = event.logicalKey;
        if (key != LogicalKeyboardKey.arrowUp &&
            key != LogicalKeyboardKey.arrowDown) return KeyEventResult.ignored;
        _step(key == LogicalKeyboardKey.arrowUp ? 1 : -1)?.call();
        return KeyEventResult.handled;
      },
      onFocusChange: (focused) {
        if (!focused && _field.text.isEmpty) _field.text = _display;
      },
      child: TextField(
        controller: _field,
        enabled: editable,
        keyboardType: TextInputType.number,
        inputFormatters: [
          TextInputFormatter.withFunction((old, next) {
            if (next.text.isEmpty) return next;
            if (!RegExp(r'^[1-9]\d*$').hasMatch(next.text)) return old;
            return _valid(int.tryParse(next.text)) ? next : old;
          }),
        ],
        onChanged: _setPercent,
        decoration: InputDecoration(
          isDense: true,
          suffixText: _mode == _fit ? null : '%',
          suffixIconConstraints:
              const BoxConstraints.tightFor(width: _arrowWidth),
          suffixIcon: editable
              ? Column(mainAxisSize: MainAxisSize.min, children: [
                  _arrow(1),
                  _arrow(-1),
                ])
              : null,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.enabled && !isOptionFixed(kKeyPrinterScale);
    return Row(children: [
      Expanded(
        child: DropdownMenu<String>(
          expandedInsets: EdgeInsets.zero,
          requestFocusOnTap: false,
          inputDecorationTheme: Theme.of(context).inputDecorationTheme.copyWith(
                constraints:
                    const BoxConstraints.tightFor(height: _fieldHeight),
              ),
          dropdownMenuEntries: [
            DropdownMenuEntry(
                value: _fit, label: translate('Fit to printable area')),
            DropdownMenuEntry(value: _actual, label: translate('Actual size')),
            DropdownMenuEntry(value: _custom, label: translate('Custom')),
          ],
          initialSelection: _mode,
          enabled: enabled,
          onSelected: (mode) {
            if (mode == null) return;
            setState(() => _mode = mode);
            _save();
          },
        ),
      ),
      const SizedBox(width: 10),
      SizedBox(
        width: _fieldWidth,
        height: _fieldHeight,
        child: _percentage(enabled && _mode == _custom),
      ),
    ]);
  }
}
