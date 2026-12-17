// Session panel of HDMTIDesk Cliente: replaces the connection manager while a
// technician is connected.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/widgets/windows_cm_window_position.dart';
import 'package:flutter_hbb/models/chat_model.dart';
import 'package:get/get.dart';
import 'package:provider/provider.dart';
import 'package:window_manager/window_manager.dart';

import '../../common.dart';
import '../../models/platform_model.dart';
import '../../models/server_model.dart';
import '../../models/state_model.dart';
import 'server_page.dart' show allowRemoteCMModification, checkClickTime;

const _kHeaderColor = Color(0xFF1F6FB5);
const _kToolbarColor = Color(0xFF1A5E9A);
const _kTextColor = Color(0xFF222222);
const _kMutedColor = Color(0xFF6B6B6B);
const _kDangerColor = Color(0xFFC62828);
const _kLineColor = Color(0xFFE2E2E2);

const double _kHeaderHeight = 54;
const double _kToolbarHeight = 36;
const double _kRowHeight = 37;
const int _kMaxVisibleClients = 4;

/// Window size for what the panel is showing.
Size hdmtiPanelSize({
  required bool collapsed,
  required bool sidePageOpen,
  required int clientCount,
  required int extraRows,
}) {
  final width = sidePageOpen ? kHdmtiPanelSidePageWidth : kHdmtiPanelSize.width;
  if (collapsed) {
    return Size(kHdmtiPanelSize.width, _kHeaderHeight + kHdmtiPanelFrame);
  }
  final clients = clientCount.clamp(1, _kMaxVisibleClients);
  return Size(
    width,
    _kHeaderHeight +
        _kToolbarHeight +
        _kRowHeight * (1 + clients + extraRows) +
        (sidePageOpen ? kHdmtiPanelSidePageHeight : 0) +
        kHdmtiPanelFrame,
  );
}

String formatSessionTime(Duration d) {
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(d.inHours)}:${two(d.inMinutes % 60)}:${two(d.inSeconds % 60)}';
}

class HdmtiSessionPanel extends StatefulWidget {
  /// Chat, or the transfer log of a file transfer connection.
  final Widget Function(Client client) buildSidePage;

  /// Ends every session.
  final VoidCallback onEndSession;

  const HdmtiSessionPanel(
      {Key? key, required this.buildSidePage, required this.onEndSession})
      : super(key: key);

  @override
  State<HdmtiSessionPanel> createState() => _HdmtiSessionPanelState();
}

class _HdmtiSessionPanelState extends State<HdmtiSessionPanel>
    with WindowListener {
  final _block = false.obs;
  final _startedAt = <int, DateTime>{};
  final _removing = <int>{};
  late final Timer _timer;
  bool _collapsed = false;
  bool _confirmingEnd = false;
  Size? _appliedSize;

  ServerModel get _model => gFFI.serverModel;

  @override
  void initState() {
    super.initState();
    windowManager.addListener(this);
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _timer.cancel();
    windowManager.removeListener(this);
    super.dispose();
  }

  // The panel stays on screen for as long as someone is connected.
  @override
  void onWindowMinimize() {
    stateGlobal.setMinimized(true);
    if (_model.clients.isNotEmpty) {
      windowManager.restore();
    }
  }

  @override
  void onWindowRestore() {
    stateGlobal.setMinimized(false);
  }

  Client? _selectedClient() {
    final clients = _model.clients;
    if (clients.isEmpty) return null;
    final tabs = _model.tabController.state.value;
    final key = tabs.selected >= 0 && tabs.selected < tabs.tabs.length
        ? tabs.tabs[tabs.selected].key
        : null;
    return clients.firstWhereOrNull((c) => c.id.toString() == key) ??
        clients.last;
  }

  void _trackClients() {
    final clients = _model.clients;
    _startedAt.removeWhere((id, _) => clients.every((c) => c.id != id));
    for (final c in clients) {
      if (c.authorized && !c.disconnected) {
        _startedAt.putIfAbsent(c.id, () => DateTime.now());
      }
      // The model drops it, and closes the window after the last one.
      if (c.disconnected && _removing.add(c.id)) {
        bind.cmRemoveDisconnectedConnection(connId: c.id);
      }
    }
  }

  void _applySize(Size size) {
    if (_appliedSize == size) return;
    _appliedSize = size;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) resizeHdmtiPanel(size);
    });
  }

  bool _hasSidePage(Client c) =>
      c.authorized &&
      (c.type_() == ClientType.remote ||
          c.type_() == ClientType.file ||
          c.type_() == ClientType.camera);

  void _toggleSidePage(Client c) {
    if (c.type_() == ClientType.file) {
      gFFI.cmFileModel.updateCurrentClientId(c.id);
      gFFI.chatModel.toggleCMFilePage();
    } else {
      gFFI.chatModel.toggleCMChatPage(MessageKey(c.peerId, c.id));
    }
  }

  void _switchPermission(
      Client c, String name, bool enabled, void Function(bool) update) {
    bind.cmSwitchPermission(connId: c.id, name: name, enabled: enabled);
    setState(() => update(enabled));
  }

  @override
  Widget build(BuildContext context) {
    return Consumer2<ServerModel, ChatModel>(
        builder: (context, model, chat, _) {
      _trackClients();
      if (model.clients.isEmpty) _confirmingEnd = false;
      final client = _selectedClient();
      final extraRows = client == null ? <Widget>[] : _buildExtraRows(client);
      // A request the person must answer is never hidden by the collapsed panel.
      final needsAnswer = model.clients.any(
          (c) => (!c.authorized && !c.disconnected) || c.incomingVoiceCall);
      final collapsed = _collapsed && !needsAnswer && !_confirmingEnd;
      final sidePageOpen = !collapsed &&
          chat.isShowCMSidePage &&
          client != null &&
          _hasSidePage(client);
      _applySize(hdmtiPanelSize(
        collapsed: collapsed,
        sidePageOpen: sidePageOpen,
        clientCount: model.clients.length,
        extraRows: extraRows.length,
      ));

      final controls = ExcludeFocus(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildHeader(collapsed),
            if (!collapsed && client != null) ...[
              _buildToolbar(client),
              _confirmingEnd ? _buildEndConfirmation() : _buildStatus(client),
              ...extraRows,
            ],
          ],
        ),
      );
      final content = Material(
        color: Colors.white,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (sidePageOpen) Expanded(child: widget.buildSidePage(client)),
            controls,
            if (!collapsed && client != null)
              sidePageOpen
                  ? SizedBox(
                      height: _kRowHeight *
                          model.clients.length.clamp(1, _kMaxVisibleClients),
                      child: _buildClients(client))
                  : Expanded(child: _buildClients(client)),
          ],
        ),
      );
      // Clicks made by the technician must not reach the panel.
      return allowRemoteCMModification()
          ? content
          : buildRemoteBlock(child: content, block: _block, mask: false);
    });
  }

  Widget _buildHeader(bool collapsed) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onPanStart: (_) => windowManager.startDragging(),
      child: Container(
        height: _kHeaderHeight,
        color: _kHeaderColor,
        padding: const EdgeInsets.only(left: 12, right: 6),
        child: Row(children: [
          Container(
            width: 33,
            height: 33,
            padding: const EdgeInsets.all(5),
            decoration: BoxDecoration(
                color: Colors.white, borderRadius: BorderRadius.circular(8)),
            child: loadIcon(23),
          ),
          const SizedBox(width: 10),
          const Expanded(
            child: Text.rich(
              TextSpan(children: [
                TextSpan(
                    text: 'HDMTI',
                    style: TextStyle(fontWeight: FontWeight.w700)),
                TextSpan(text: 'Desk'),
              ]),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: Colors.white, fontSize: 19),
            ),
          ),
          _iconButton(
            icon: collapsed ? Icons.expand_less : Icons.expand_more,
            tooltip: collapsed ? 'Expandir' : 'Recolher',
            onTap: () => setState(() => _collapsed = !collapsed),
          ),
          _iconButton(
            icon: Icons.close,
            tooltip: 'Encerrar sessão',
            onTap: () => _model.clients.isEmpty
                ? widget.onEndSession()
                : setState(() => _confirmingEnd = true),
          ),
        ]),
      ),
    );
  }

  Widget _iconButton(
      {required IconData icon,
      required String tooltip,
      required VoidCallback onTap}) {
    return Tooltip(
      message: tooltip,
      child: InkResponse(
        radius: 16,
        onTap: () => _guarded(onTap),
        child: SizedBox(
            width: 28,
            height: 28,
            child: Icon(icon, color: Colors.white, size: 18)),
      ),
    );
  }

  void _guarded(VoidCallback action) {
    final client = _selectedClient();
    if (client == null) {
      action();
    } else {
      checkClickTime(client.id, () {
        if (mounted) action();
      });
    }
  }

  Widget _buildToolbar(Client c) {
    final type = c.type_();
    final isRemote = type == ClientType.remote;
    final canModify =
        bind.mainGetBuildinOption(key: kOptionEnablePermChangeInAcceptWindow) !=
            'N';
    Widget permission(IconData icon, String label, bool enabled, String name,
            void Function(bool) update) =>
        _shortcut(
          icon: icon,
          tooltip: '$label: ${enabled ? 'ligado' : 'desligado'}',
          enabled: enabled,
          onTap: canModify
              ? () => _switchPermission(c, name, !enabled, update)
              : null,
        );
    return Container(
      height: _kToolbarHeight,
      color: _kToolbarColor,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Row(children: [
        if (_hasSidePage(c) && type != ClientType.file)
          Stack(children: [
            _shortcut(
                icon: Icons.chat_bubble_outline,
                tooltip: 'Chat',
                onTap: () => _toggleSidePage(c)),
            Positioned(
                right: 2,
                top: 2,
                child: unreadMessageCountBuilder(c.unreadChatMessageCount,
                    size: 13, fontSize: 8)),
          ]),
        if (_hasSidePage(c) && type == ClientType.file)
          _shortcut(
              icon: Icons.folder_outlined,
              tooltip: 'Arquivos transferidos',
              onTap: () => _toggleSidePage(c)),
        if (isRemote)
          permission(Icons.folder_outlined, 'Copiar e colar arquivos', c.file,
              'file', (v) => c.file = v),
        if (isRemote || type == ClientType.camera)
          permission(Icons.volume_up_outlined, 'Áudio', c.audio, 'audio',
              (v) => c.audio = v),
        if (isRemote)
          permission(Icons.content_paste, 'Área de transferência', c.clipboard,
              'clipboard', (v) => c.clipboard = v),
        if (isRemote)
          permission(Icons.keyboard_outlined, 'Teclado e mouse', c.keyboard,
              'keyboard', (v) => c.keyboard = v),
      ]),
    );
  }

  Widget _shortcut(
      {required IconData icon,
      required String tooltip,
      bool enabled = true,
      VoidCallback? onTap}) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap == null ? null : () => _guarded(onTap),
        child: SizedBox(
          width: 36,
          height: _kToolbarHeight,
          child: Stack(alignment: Alignment.center, children: [
            Icon(icon,
                size: 17, color: Colors.white.withOpacity(enabled ? 1 : 0.45)),
            if (!enabled)
              Transform.rotate(
                angle: -0.785,
                child: Container(width: 22, height: 1.5, color: Colors.white),
              ),
          ]),
        ),
      ),
    );
  }

  Widget _row({required List<Widget> children, bool border = true}) {
    return Container(
      height: _kRowHeight,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: border
          ? const BoxDecoration(
              border: Border(bottom: BorderSide(color: _kLineColor)))
          : null,
      child: Row(children: children),
    );
  }

  Widget _label(String text) => Expanded(
        child: Text(text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 13, color: _kTextColor)),
      );

  Widget _action(String text, VoidCallback onTap, {Color? color}) {
    return TextButton(
      style: TextButton.styleFrom(
        foregroundColor: color ?? _kHeaderColor,
        minimumSize: const Size(0, 28),
        padding: const EdgeInsets.symmetric(horizontal: 8),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
      ),
      onPressed: () => _guarded(onTap),
      child: Text(text),
    );
  }

  Widget _buildStatus(Client c) {
    final start = _startedAt[c.id];
    return _row(children: [
      _label(c.disconnected
          ? 'Desconectado'
          : c.authorized
              ? 'Sessão remota ativa'
              : 'Aguardando autorização'),
      if (start != null)
        Text(
          formatSessionTime(DateTime.now().difference(start)),
          style: const TextStyle(
            fontSize: 13,
            color: _kMutedColor,
            fontFeatures: [FontFeature.tabularFigures()],
          ),
        ),
    ]);
  }

  Widget _buildEndConfirmation() {
    return _row(children: [
      _label(
          _model.clients.length > 1 ? 'Encerrar todas?' : 'Encerrar a sessão?'),
      _action('Não', () => setState(() => _confirmingEnd = false),
          color: _kMutedColor),
      _action('Encerrar', widget.onEndSession, color: _kDangerColor),
    ]);
  }

  /// What the connection manager offers besides permissions, only when it applies.
  List<Widget> _buildExtraRows(Client c) {
    if (c.disconnected) return [];
    final isRemote = c.type_() == ClientType.remote;
    final canElevate = isRemote && _model.showElevation && bind.cmCanElevate();
    if (!c.authorized) {
      return [
        _row(children: [
          _label('Permitir acesso?'),
          _action('Recusar', () => bind.cmCloseConnection(connId: c.id),
              color: _kDangerColor),
          if (_model.approveMode != 'password')
            _action('Aceitar', () => _model.sendLoginResponse(c, true)),
        ]),
      ];
    }
    return [
      if (c.incomingVoiceCall)
        _row(children: [
          _label('Chamada de voz'),
          _action('Recusar',
              () => bind.cmHandleIncomingVoiceCall(id: c.id, accept: false),
              color: _kDangerColor),
          _action('Atender',
              () => bind.cmHandleIncomingVoiceCall(id: c.id, accept: true)),
        ]),
      if (c.inVoiceCall)
        _row(children: [
          _label('Em chamada de voz'),
          _action('Desligar', () => bind.cmCloseVoiceCall(id: c.id),
              color: _kDangerColor),
        ]),
      if (canElevate)
        _row(children: [
          _label('Permissão de administrador'),
          _action('Elevar', () {
            _model.setShowElevation(false);
            bind.cmElevatePortable(connId: c.id);
          }),
        ]),
    ];
  }

  Widget _buildClients(Client selected) {
    final clients = _model.clients;
    return ListView.builder(
      padding: EdgeInsets.zero,
      itemExtent: _kRowHeight,
      itemCount: clients.length,
      itemBuilder: (context, i) {
        final c = clients[i];
        final name = c.name.isEmpty ? c.peerId : c.name;
        return InkWell(
          onTap: clients.length > 1
              ? () => _guarded(() => setState(() => _model.jumpTo(c.id)))
              : null,
          child: Container(
            color: clients.length > 1 && c.id == selected.id
                ? _kHeaderColor.withOpacity(0.1)
                : null,
            child: _row(border: i < clients.length - 1, children: [
              const Icon(Icons.person_outline, size: 18, color: _kMutedColor),
              const SizedBox(width: 8),
              _label(name),
            ]),
          ),
        );
      },
    );
  }
}
