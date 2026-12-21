import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show KeyEventResult;
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_hbb/common.dart' show SessionID;
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:uuid/uuid.dart';

class _Session extends Fake implements FFI {
  @override
  final SessionID sessionId = const Uuid().v4obj();
}

KeyDownEvent _down(PhysicalKeyboardKey physical, LogicalKeyboardKey logical) =>
    KeyDownEvent(
        physicalKey: physical, logicalKey: logical, timeStamp: Duration.zero);

KeyUpEvent _up(PhysicalKeyboardKey physical, LogicalKeyboardKey logical) =>
    KeyUpEvent(
        physicalKey: physical, logicalKey: logical, timeStamp: Duration.zero);

// The key-ups enterOrLeave() replays through handleKeyEvent().
List<LogicalKeyboardKey> _replayed(InputModel input) {
  final replayed = <LogicalKeyboardKey>[];
  input.toReleaseKeys.release((e) {
    expect(e, isA<KeyUpEvent>());
    replayed.add(e.logicalKey);
    return KeyEventResult.handled;
  });
  return replayed;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('replays the release of each Alt key still held', () {
    final input = InputModel(WeakReference(_Session()));
    input.handleKeyDownEventModifiers(
        _down(PhysicalKeyboardKey.altLeft, LogicalKeyboardKey.altLeft));
    input.handleKeyDownEventModifiers(
        _down(PhysicalKeyboardKey.altRight, LogicalKeyboardKey.altRight));
    expect(
        _replayed(input),
        unorderedEquals(
            [LogicalKeyboardKey.altLeft, LogicalKeyboardKey.altRight]));

    input.handleKeyUpEventModifiers(
        _up(PhysicalKeyboardKey.altRight, LogicalKeyboardKey.altRight));
    expect(_replayed(input), [LogicalKeyboardKey.altLeft]);
  });

  test('replays the release of a held AltGr', () {
    final input = InputModel(WeakReference(_Session()));
    input.handleKeyDownEventModifiers(
        _down(PhysicalKeyboardKey.altRight, LogicalKeyboardKey.altGraph));
    expect(_replayed(input), [LogicalKeyboardKey.altGraph]);

    input.handleKeyUpEventModifiers(
        _up(PhysicalKeyboardKey.altRight, LogicalKeyboardKey.altGraph));
    expect(_replayed(input), isEmpty);
  });
}
