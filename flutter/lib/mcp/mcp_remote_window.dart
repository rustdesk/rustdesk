import 'dart:async';
import 'dart:convert';

import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/widgets/dialog.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/main.dart' show kWindowId;
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/utils/platform_channel.dart';
import 'package:get/get.dart';

import 'mcp_utils.dart';

export 'mcp_utils.dart' show mcpWindowActive;

const Duration _kControlRequestTimeout = Duration(seconds: 60);

/// Handles the MCP calls the main window sends to a remote window. [pages]
/// maps each open peer id to a getter for its FFI, which throws until the
/// page has been built.
Future<dynamic> handleMcpWindowCall(
    String method,
    dynamic arguments,
    Map<String, FFI Function()> pages,
    void Function(String peerId) closeTab,
    void Function(String peerId) selectTab) async {
  final sessions = <String, FFI>{};
  for (final e in pages.entries) {
    try {
      sessions[e.key] = e.value();
    } catch (_) {}
  }
  mcpWindowActive.value = method != kWindowEventMcpStop;
  switch (method) {
    case kWindowEventMcpStop:
      final args = jsonDecode(arguments as String);
      for (final ffi in sessions.values) {
        for (final id in args['cancelled_requests'] as List) {
          ffi.dialogManager.dismissByTag('mcp-agent-control-$id');
        }
        ffi.ffiModel.refreshAgentControl();
      }
      return true;
    case kWindowEventMcpListSessions:
      return jsonEncode(
          [for (final e in sessions.entries) _describe(e.key, e.value)]);
    case kWindowEventMcpRefreshControl:
      final args = jsonDecode(arguments as String);
      for (final ffi in sessions.values) {
        final cancelled = args['cancelled_request'];
        if (cancelled is String) {
          ffi.dialogManager.dismissByTag('mcp-agent-control-$cancelled');
        }
        ffi.ffiModel.refreshAgentControl();
      }
      return true;
    case kWindowEventMcpClose:
      final args = jsonDecode(arguments as String);
      final entry = sessions.entries
          .where((e) => e.value.sessionId.toString() == args['session_id'])
          .firstOrNull;
      if (entry == null) return false;
      final grantId = args['grant_id'];
      if (grantId is! String ||
          grantId.isEmpty ||
          entry.value.ffiModel.agentControlGrant != grantId) {
        return false;
      }
      if (allowAskForNoteAtEndOfConnection(entry.value, true)) {
        return 'Ask the user to close this session in the RustDesk window so '
            'they can enter an audit note or cancel.';
      }
      closeTab(entry.key);
      return true;
    case kWindowEventMcpRequestControl:
      final args = jsonDecode(arguments as String);
      final entry = sessions.entries
          .where((e) => e.value.sessionId.toString() == args['session_id'])
          .firstOrNull;
      if (entry == null) return false;
      selectTab(entry.key);
      return _askAgentControl(
          entry.key, entry.value, args['request_id'] as String);
  }
  return null;
}

Map<String, dynamic> _describe(String peerId, FFI ffi) {
  final pi = ffi.ffiModel.pi;
  final pending = ffi.ffiModel.mcpPendingStatus;
  // Unknown until the connection is up. Agents only use connections whose
  // peer identity was verified.
  final unverified = ffi.ffiModel.secure == false;
  final ready = pending == null &&
      !unverified &&
      ffi.ffiModel.secure == true &&
      pi.isSet.value &&
      // The window still shows "waiting for image", or a Windows session picker.
      !ffi.ffiModel.waitForFirstImage.value;
  final screenshots = ready &&
      bind.sessionGetCommonSync(
              sessionId: ffi.sessionId,
              key: 'is_screenshot_supported',
              param: '') ==
          'true';
  return {
    'peer_id': peerId,
    'session_id': ffi.sessionId.toString(),
    'mode': ffi.ffiModel.agentControl ? 'agent' : 'human',
    'ready': ready,
    'is_wayland': pi.isWayland,
    'state': unverified
        ? 'unverified'
        : pending?.state ?? (ready ? 'ready' : 'connecting'),
    if (unverified)
      'message': mcpUnverifiedMessage
    else if (pending?.message != null)
      'message': pending!.message,
    if (ready) ...{
      // The condition the native remote_action check uses.
      'input_allowed': ffi.ffiModel.keyboard &&
          !bind.sessionGetToggleOptionSync(
              sessionId: ffi.sessionId, arg: kOptionToggleViewOnly),
      'screenshot_supported': screenshots,
      'screenshot_displays': [
        if (screenshots)
          for (var i = 0; i < pi.displays.length; i++)
            if (pi.currentDisplay == i || pi.currentDisplay == kAllDisplayValue)
              i,
      ],
      'displays': [
        for (var i = 0; i < pi.displays.length; i++)
          {
            'index': i,
            'x': pi.displays[i].x.round(),
            'y': pi.displays[i].y.round(),
            'width': pi.displays[i].width,
            'height': pi.displays[i].height,
            if (ffi.ffiModel.isPeerLinux && pi.scaleOfDisplay(i) != 1)
              'input_scale': pi.scaleOfDisplay(i),
          }
      ],
    },
  };
}

Future<bool?> _askAgentControl(String peerId, FFI ffi, String requestId) async {
  final window = WindowController.fromWindowId(kWindowId!);
  final tag = 'mcp-agent-control-$requestId';
  final shown = Stopwatch()..start();
  // Register before yielding so cancellation can find the dialog even while
  // showing or focusing the window is still in progress.
  final answer = ffi.dialogManager
      .show<bool>(
          (setState, close, context) => CustomAlertDialog(
                title: Row(children: [
                  const Icon(Icons.smart_toy_outlined, size: 28),
                  Flexible(
                      child: Text(translate('Agent control request'))
                          .paddingOnly(left: 10)),
                ]),
                content: Text(translate(
                    'An AI agent asks to take exclusive control of {$peerId}. Your input is blocked until you take over again.')),
                actions: [
                  dialogButton('Cancel',
                      icon: const Icon(Icons.close_rounded),
                      onPressed: () => close(false),
                      isOutline: true),
                  dialogButton('OK', icon: const Icon(Icons.done_rounded),
                      onPressed: () {
                    if (shown.elapsed < mcpApprovalDelay) return;
                    close(true);
                  }),
                ],
                // No onSubmit: a stray Enter typed in another tab must not
                // grant control.
                onCancel: () => close(false),
              ),
          tag: tag)
      .timeout(_kControlRequestTimeout, onTimeout: () {
    ffi.dialogManager.dismissByTag(tag);
    return null;
  });
  try {
    final results = await Future.wait<dynamic>([
      answer,
      window
          .show()
          .then((_) => window.focus())
          .then((_) => RdPlatformChannel.instance.raiseWindow())
          .then((_) => shown.reset()),
    ], eagerError: true);
    return results.first as bool?;
  } finally {
    ffi.dialogManager.dismissByTag(tag);
  }
}

Future<void> _takeOver(FFI ffi) async {
  try {
    // Keep human input gated until the agent's last release has been sent.
    await DesktopMultiWindow.invokeMethod(
        kMainWindowId, kWindowEventMcpControlTakenOver, {
      'session_id': ffi.sessionId.toString(),
      'grant_id': ffi.ffiModel.agentControlGrant,
    });
    ffi.ffiModel.refreshAgentControl();
  } catch (e) {
    debugPrint('Failed to release MCP input: $e');
  }
}

/// Shown over a remote session while an agent has exclusive control.
class AgentControlBanner extends StatelessWidget {
  final FFI ffi;
  const AgentControlBanner({Key? key, required this.ffi}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: ffi.ffiModel,
      builder: (context, _) {
        if (!ffi.ffiModel.agentControl) return const SizedBox.shrink();
        return Positioned(
          top: 10,
          left: 0,
          right: 0,
          child: Center(
            child: Material(
              elevation: 4,
              color: Colors.deepPurple,
              borderRadius: BorderRadius.circular(20),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  const Icon(Icons.smart_toy_outlined,
                      color: Colors.white, size: 18),
                  Text(translate('AI agent is in control'),
                          style: const TextStyle(color: Colors.white))
                      .paddingOnly(left: 8, right: 12),
                  TextButton(
                    style: TextButton.styleFrom(
                      backgroundColor: Colors.white,
                      foregroundColor: Colors.deepPurple,
                      visualDensity: VisualDensity.compact,
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14)),
                    ),
                    onPressed: () => _takeOver(ffi),
                    child: Text(translate('Take over')),
                  ),
                ]),
              ),
            ),
          ),
        );
      },
    );
  }
}
