import 'dart:async';
import 'dart:convert';

import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/server_model.dart';
import 'package:flutter_test/flutter_test.dart';

class _Binding extends Fake implements RustdeskImpl {
  int connectStatusCalls = 0;
  int temporaryPasswordCalls = 0;
  int optionSyncedCalls = 0;

  @override
  String translate(
          {required String name, required String locale, dynamic hint}) =>
      name;

  // Return false so only the periodic timer, not the one-shot startup poll,
  // can reach timerCallback().
  @override
  Future<bool> optionSynced({dynamic hint}) async {
    optionSyncedCalls++;
    return false;
  }

  @override
  Future<String> mainGetConnectStatus({dynamic hint}) async {
    connectStatusCalls++;
    return jsonEncode({'status_num': 0});
  }

  @override
  Future<String> mainGetTemporaryPassword({dynamic hint}) async {
    temporaryPasswordCalls++;
    return '';
  }

  @override
  Future<String> mainGetOption({required String key, dynamic hint}) async => '';

  @override
  Future<String?> cmCheckClientsLength(
          {required int length, dynamic hint}) async =>
      null;
}

class _Session extends Fake implements FFI {}

ServerModel _createServerModel() {
  final model = ServerModel(WeakReference(_Session()));
  addTearDown(model.dispose);
  return model;
}

void main() {
  late _Binding binding;

  setUp(() {
    binding = _Binding();
    platformFFI.setBindingForTesting(binding);
  });

  tearDown(() {
    isTest = true;
    desktopType = null;
  });

  test('a session window does not poll the server status', () async {
    isTest = false;
    desktopType = DesktopType.remote;
    _createServerModel();
    await Future.delayed(const Duration(milliseconds: 1200));
    expect(binding.optionSyncedCalls, 0);
    expect(binding.connectStatusCalls, 0);
    expect(binding.temporaryPasswordCalls, 0);
  });

  test('the main window keeps polling the server status', () async {
    isTest = false;
    desktopType = DesktopType.main;
    _createServerModel();
    await Future.delayed(const Duration(milliseconds: 1200));
    // Two ticks in 1.2 s: a one-shot startup call would not reach 2.
    expect(binding.connectStatusCalls, greaterThanOrEqualTo(2));
    expect(binding.temporaryPasswordCalls, greaterThanOrEqualTo(2));
  });

  test('the connection manager keeps polling the server status', () async {
    isTest = false;
    desktopType = DesktopType.cm;
    _createServerModel();
    await Future.delayed(const Duration(milliseconds: 1200));
    expect(binding.connectStatusCalls, greaterThanOrEqualTo(2));
    expect(binding.temporaryPasswordCalls, greaterThanOrEqualTo(2));
  });

  test('disposing the model stops the polling', () async {
    isTest = false;
    desktopType = DesktopType.main;
    final model = ServerModel(WeakReference(_Session()));
    await Future.delayed(const Duration(milliseconds: 1200));
    expect(binding.connectStatusCalls, greaterThan(0));
    model.dispose();
    final calls = binding.connectStatusCalls;
    await Future.delayed(const Duration(milliseconds: 700));
    expect(binding.connectStatusCalls, calls);
  });
}
