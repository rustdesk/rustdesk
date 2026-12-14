import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../common.dart';
import '../../consts.dart';
import '../../models/platform_model.dart';
import '../../models/server_model.dart';
import 'connection_page.dart';
import 'settings_page.dart';

class FamilyHomePage extends StatefulWidget {
  const FamilyHomePage({super.key, required this.server});

  final ServerModel server;

  @override
  State<FamilyHomePage> createState() => _FamilyHomePageState();
}

class _FamilyHomePageState extends State<FamilyHomePage>
    with WidgetsBindingObserver {
  bool _settingUp = false;

  ServerModel get server => widget.server;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refreshStatus();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refreshStatus();
  }

  Future<void> _refreshStatus() async {
    try {
      await server.parent.target?.invokeMethod('check_service');
      await server.fetchID();
    } on PlatformException {
      showToast(translate('Not available'));
    }
  }

  Future<void> _prepareSharing() async {
    setState(() => _settingUp = true);
    try {
      final confirmed = await Navigator.of(context).push<bool>(
        MaterialPageRoute(builder: (_) => FamilyPermissionPage(server: server)),
      );
      if (confirmed == true && mounted && !server.isStart) {
        await server.startService();
      }
    } on PlatformException {
      showToast(translate('Not available'));
    } finally {
      if (mounted) setState(() => _settingUp = false);
    }
  }

  void _openSettings() {
    Navigator.of(context).push(MaterialPageRoute(builder: (context) {
      return Scaffold(
        appBar: AppBar(title: Text(translate('Settings'))),
        body: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            _button('Permissions', Icons.shield_outlined, () {
              Navigator.of(context).push(MaterialPageRoute(
                builder: (_) =>
                    FamilyPermissionPage(server: server, settings: true),
              ));
            }),
            if (!bind.isIncomingOnly())
              _button('Connection', Icons.devices_outlined, () {
                Navigator.of(context).push(MaterialPageRoute(
                  builder: (_) => Scaffold(
                    appBar: AppBar(title: Text(translate('Connection'))),
                    body: ConnectionPage(appBarActions: const []),
                  ),
                ));
              }),
            if (!bind.isDisableSettings())
              _button('Advanced settings', Icons.tune, () {
                final settings = SettingsPage();
                Navigator.of(context).push(MaterialPageRoute(
                  builder: (_) => Scaffold(
                    appBar: AppBar(
                        title: Text(settings.title),
                        actions: settings.appBarActions),
                    body: settings,
                  ),
                ));
              }),
          ],
        ),
      );
    }));
  }

  Future<void> _setInput(Client client, bool enable) async {
    final ok = await server.parent.target?.invokeMethod('family_input', {
      'id': client.id,
      'enable': enable,
    });
    showToast(translate(ok == true ? 'Successful' : 'Not available'));
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: server,
      builder: (context, _) {
        final clients = server.clients.where((client) => !client.disconnected);
        final inSession =
            server.mediaOk && clients.any((client) => client.authorized);
        final status = inSession
            ? 'Screen sharing session'
            : server.mediaOk
                ? 'Waiting for a connection'
                : server.isStart
                    ? 'Screen Capture'
                    : 'Screen sharing is off';
        return Scaffold(
          appBar: AppBar(title: const Text('FamilyLink')),
          body: SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 520),
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(24, 20, 24, 24),
                  children: [
                    Icon(Icons.mobile_screen_share_outlined,
                        size: 64, color: colors.primary),
                    const SizedBox(height: 20),
                    Semantics(
                      liveRegion: true,
                      child: Text(translate(status),
                          textAlign: TextAlign.center,
                          style: Theme.of(context)
                              .textTheme
                              .headlineMedium
                              ?.copyWith(fontWeight: FontWeight.bold)),
                    ),
                    const SizedBox(height: 12),
                    Text(
                        translate('Only accept requests from people you know.'),
                        textAlign: TextAlign.center,
                        style: const TextStyle(fontSize: 18)),
                    const SizedBox(height: 28),
                    if (server.isStart || server.mediaOk)
                      _button('Stop sharing', Icons.stop_circle_outlined,
                          server.stopService,
                          primary: true, color: colors.error)
                    else
                      _button('Share screen', Icons.play_arrow,
                          _settingUp ? null : _prepareSharing,
                          primary: true),
                    if (server.mediaOk) ...[
                      ListTile(
                        contentPadding:
                            const EdgeInsets.symmetric(horizontal: 4),
                        title: Text(translate('Your Device')),
                        subtitle: ValueListenableBuilder(
                          valueListenable: server.serverId,
                          builder: (_, value, __) => Text(value.text,
                              style: const TextStyle(fontSize: 24)),
                        ),
                        trailing: IconButton(
                          tooltip: translate('Copy ID'),
                          icon: const Icon(Icons.copy),
                          onPressed: () async {
                            await Clipboard.setData(
                                ClipboardData(text: server.serverId.text));
                            showToast(translate('Copied'));
                          },
                        ),
                      ),
                      for (final client in clients)
                        Card(
                          child: Padding(
                            padding: const EdgeInsets.all(16),
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Text(client.name,
                                      style: Theme.of(context)
                                          .textTheme
                                          .titleLarge),
                                  Text('${translate('ID')}: ${client.peerId}'),
                                  const SizedBox(height: 8),
                                  if (client.authorized) ...[
                                    _button(
                                        'Allow control',
                                        Icons.touch_app_outlined,
                                        server.inputOk
                                            ? () => _setInput(client, true)
                                            : null),
                                    _button(
                                        'Stop control',
                                        Icons.pan_tool_outlined,
                                        () => _setInput(client, false)),
                                  ] else ...[
                                    _button(
                                        'Allow viewing only',
                                        Icons.visibility_outlined,
                                        () => server.sendLoginResponse(
                                            client, true),
                                        primary: true),
                                    _button(
                                        'Dismiss',
                                        Icons.close,
                                        () => server.sendLoginResponse(
                                            client, false)),
                                  ],
                                ]),
                          ),
                        ),
                    ],
                    _button('Settings', Icons.settings_outlined, _openSettings),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class FamilyPermissionPage extends StatefulWidget {
  const FamilyPermissionPage(
      {super.key, required this.server, this.settings = false});

  final ServerModel server;
  final bool settings;

  @override
  State<FamilyPermissionPage> createState() => _FamilyPermissionPageState();
}

class _FamilyPermissionPageState extends State<FamilyPermissionPage> {
  bool _requesting = false;
  bool _notificationDenied = false;

  Future<void> _continue() async {
    setState(() => _requesting = true);
    var allowed = false;
    try {
      allowed = await widget.server.parent.target?.invokeMethod(
            'family_request_notifications',
          ) ??
          false;
    } on PlatformException {
      showToast(translate('Not available'));
    }
    if (!mounted) return;
    if (allowed && !widget.settings) {
      Navigator.of(context).pop(true);
    } else {
      setState(() {
        _notificationDenied = !allowed;
        _requesting = false;
      });
      if (allowed) showToast(translate('Successful'));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(translate('Permissions'))),
      body: SafeArea(
        child: ListenableBuilder(
          listenable: widget.server,
          builder: (context, _) {
            final input = widget.server.inputOk;
            return ListView(
              padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
              children: [
                _step('Screen Capture',
                    'Android asks before sharing your screen.'),
                _step('Notifications',
                    'Keep notifications on so you can stop sharing from any screen.'),
                _step('Input Control',
                    'Accessibility lets a helper tap and type only after you allow control.',
                    status: input ? 'On' : 'Off'),
                if (!input) ...[
                  Text(translate('android_input_permission_tip2'),
                      style: const TextStyle(fontSize: 18)),
                  _button(
                      'Open System Setting',
                      Icons.accessibility_new,
                      _requesting
                          ? null
                          : () {
                              AndroidPermissionManager.startAction(
                                  kActionAccessibilitySettings);
                            }),
                ],
                if (_notificationDenied) ...[
                  Text(
                      translate(
                          'Turn on notifications in Android settings to share your screen.'),
                      style: const TextStyle(fontSize: 18)),
                  _button('Open System Setting', Icons.notifications_outlined,
                      () {
                    AndroidPermissionManager.startAction(
                        'android.settings.APPLICATION_DETAILS_SETTINGS');
                  }),
                ],
                const SizedBox(height: 20),
                _button(
                    widget.settings
                        ? 'Notifications'
                        : input
                            ? 'Continue'
                            : 'Continue with viewing only',
                    Icons.arrow_forward,
                    _requesting ? null : _continue,
                    primary: true),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _step(String title, String detail, {String? status}) => Padding(
        padding: const EdgeInsets.only(bottom: 20),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(
              status == null
                  ? translate(title)
                  : '${translate(title)} · ${translate(status)}',
              style:
                  const TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
          const SizedBox(height: 6),
          Text(translate(detail), style: const TextStyle(fontSize: 18)),
        ]),
      );
}

Widget _button(String label, IconData icon, VoidCallback? onPressed,
    {bool primary = false, Color? color}) {
  const size = Size.fromHeight(64);
  const textStyle = TextStyle(fontSize: 21, fontWeight: FontWeight.w600);
  return Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: primary
        ? FilledButton.icon(
            onPressed: onPressed,
            style: FilledButton.styleFrom(
                minimumSize: size,
                textStyle: textStyle,
                backgroundColor: color),
            icon: Icon(icon),
            label: Text(translate(label)),
          )
        : OutlinedButton.icon(
            onPressed: onPressed,
            style: OutlinedButton.styleFrom(
                minimumSize: size, textStyle: textStyle),
            icon: Icon(icon),
            label: Text(translate(label)),
          ),
  );
}
