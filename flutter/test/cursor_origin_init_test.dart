import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

class _RecordingInputModel extends Fake implements InputModel {
  final List<Offset> movedTo = [];

  @override
  Future<void> moveMouse(double x, double y) async {
    movedTo.add(Offset(x, y));
  }
}

class _FakeCanvasModel extends Fake implements CanvasModel {
  int resetOffsetCalls = 0;

  @override
  void resetOffset() {
    resetOffsetCalls++;
  }
}

class _FakeFFI extends Fake implements FFI {
  _FakeFFI() {
    ffiModel = FfiModel(WeakReference(this));
    canvasModel = _FakeCanvasModel();
    inputModel = _RecordingInputModel();
    cursorModel = CursorModel(WeakReference(this));
  }

  @override
  final SessionID sessionId = const Uuid().v4obj();
  @override
  late final FfiModel ffiModel;
  @override
  late final _FakeCanvasModel canvasModel;
  @override
  late final _RecordingInputModel inputModel;
  @override
  late final CursorModel cursorModel;
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final channel = Platform.isWindows
      ? SystemChannels.mouseCursor
      : const MethodChannel('flutter_custom_cursor');
  binding.defaultBinaryMessenger.setMockMethodCallHandler(channel,
      (call) async => (call.arguments as Map<dynamic, dynamic>)['name']);

  test('updateDisplayOrigin centers cursor without moving remote host',
      () async {
    final ffi = _FakeFFI();
    ffi.cursorModel.updateDisplayOrigin(0, 0, width: 1920, height: 1080);

    expect(ffi.cursorModel.offset, const Offset(960, 540));
    expect(ffi.inputModel.movedTo, isEmpty);
    expect(ffi.canvasModel.resetOffsetCalls, 1);

    await ffi.cursorModel.syncIfNeeded();
    await ffi.cursorModel.syncIfNeeded();
    expect(ffi.inputModel.movedTo, [const Offset(960, 540)]);
  });

  test('updateDisplayOrigin falls back to (x+1, y+1) without dimensions',
      () async {
    final ffi = _FakeFFI();
    ffi.cursorModel.updateDisplayOrigin(0, 0);

    expect(ffi.cursorModel.offset, const Offset(1, 1));
    expect(ffi.inputModel.movedTo, isEmpty);
  });

  test('updateDisplayOriginWithCursor restores cursor without moving remote',
      () async {
    final ffi = _FakeFFI();
    ffi.cursorModel.updateDisplayOriginWithCursor(0, 0, 320, 240);

    expect(ffi.cursorModel.offset, const Offset(320, 240));
    expect(ffi.inputModel.movedTo, isEmpty);

    await ffi.cursorModel.syncIfNeeded();
    expect(ffi.inputModel.movedTo, [const Offset(320, 240)]);
  });

  test('syncCursorPosition clears pending sync', () async {
    final ffi = _FakeFFI();
    ffi.cursorModel.updateDisplayOrigin(0, 0, width: 800, height: 600);
    await ffi.cursorModel.syncCursorPosition();
    await ffi.cursorModel.syncIfNeeded();

    expect(ffi.inputModel.movedTo, [const Offset(400, 300)]);
  });

  test('clear cancels pending sync', () async {
    final ffi = _FakeFFI();
    ffi.cursorModel.updateDisplayOrigin(0, 0, width: 800, height: 600);
    ffi.cursorModel.clear();
    await ffi.cursorModel.syncIfNeeded();

    expect(ffi.inputModel.movedTo, isEmpty);
  });
}
