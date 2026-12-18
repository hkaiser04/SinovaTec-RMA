import 'dart:io';
import 'dart:ui' show FontFeature;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../agent_window.dart';
import '../input/android_bridge.dart';
import '../input/input_injector.dart';
import '../models.dart';
import '../services/host_controller.dart';
import '../services/signaling_client.dart';
import '../services/unattended.dart';
import '../settings.dart';
import 'dialogs.dart';
import 'session_sheets.dart';
import 'unattended_screen.dart';

/// Seite "Gerät freigeben": zeigt ID und PIN, fragt bei jeder normalen Anfrage um Erlaubnis
/// und zeigt während jeder Sitzung deutlich, wer verbunden ist, mit Beenden-Knopf.
/// Im Agent-Modus (`--agent`, vom Dienst gestartet) läuft sie minimiert und holt sich bei einer
/// Sitzung selbst in den Vordergrund.
class HostScreen extends StatefulWidget {
  const HostScreen({super.key, required this.settings, this.agent = false});
  final Settings settings;
  final bool agent;

  @override
  State<HostScreen> createState() => _HostScreenState();
}

class _HostScreenState extends State<HostScreen> with WidgetsBindingObserver {
  final _unattended = UnattendedService();
  SignalingClient? _sig;
  HostController? _host;
  UnattendedConfig _config = UnattendedConfig();
  bool _lastActive = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _init();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _teardown();
    super.dispose();
  }

  Future<void> _init() async {
    UnattendedConfig cfg;
    DeviceIdentity? identity;
    try {
      cfg = await _unattended.load();
      if (cfg.usable) identity = await _unattended.identity();
    } catch (_) {
      cfg = UnattendedConfig();
      identity = null;
    }
    if (!mounted) return;
    if (widget.agent && !cfg.usable) {
      // Dauerzugriff ist nicht eingerichtet: nichts freigeben, der Agent beendet sich.
      exit(0);
    }
    final sig = SignalingClient(
      widget.settings.serverUrl,
      identity: identity,
      onIdentityChanged: (i) => _unattended.saveIdentity(i),
    );
    final host = HostController(
      signaling: sig,
      injector: InputInjector.create(),
      unattended: _unattended,
      askConsent: _askConsent,
      askFile: _askFile,
    )..addListener(_syncWindow);
    setState(() {
      _sig = sig;
      _host = host;
      _config = cfg;
    });
    sig.connect();
  }

  void _teardown() {
    final h = _host;
    final s = _sig;
    _host = null;
    _sig = null;
    h?.removeListener(_syncWindow);
    h?.dispose();
    s?.dispose();
  }

  Future<void> _restart() async {
    _teardown();
    if (mounted) setState(() {});
    await _init();
  }

  void _syncWindow() {
    final active = _host?.active ?? false;
    if (active != _lastActive) {
      _lastActive = active;
      if (widget.agent) AgentWindow.onSessionChanged(active);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Zurück aus den Android-Einstellungen: Bedienungshilfe erneut prüfen
    final h = _host;
    if (state == AppLifecycleState.resumed && h != null && h.active) h.refreshControlProblem();
  }

  Future<ConsentResult?> _askConsent(ConnectRequest req) async {
    final host = _host;
    if (!mounted || host == null) return null;
    // Auf Android wird die Bedienungshilfe nach der Zustimmung erklärt, nicht vorab blockiert.
    final problem = Platform.isAndroid ? null : await host.injector.unavailableReason();
    if (!mounted) return null;
    return showDialog<ConsentResult>(
      context: context,
      barrierDismissible: false,
      builder: (_) => ConsentDialog(request: req, controlProblem: problem, canPair: req.pub != null),
    );
  }

  Future<bool> _askFile(String name, int size) async {
    if (!mounted) return false;
    return showFileOfferDialog(context, name, size);
  }

  Future<void> _openUnattended() async {
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => UnattendedScreen(service: _unattended)),
    );
    if (changed == true && mounted) {
      final h = _host;
      if (h != null && h.active) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Die Änderung gilt ab der nächsten Sitzung nach einem Neustart der Freigabe.')),
        );
        return;
      }
      await _restart();
    }
  }

  Future<void> _pickAndSend() async {
    final file = await openFile();
    if (file != null) await _host?.files?.sendFile(file);
  }

  void _showChat(HostController host) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => ChatSheet(listenable: host, lines: () => host.chat, onSend: host.sendChat),
    );
  }

  void _showFiles(HostController host) {
    final ft = host.files;
    if (ft == null) return;
    showModalBottomSheet<void>(
      context: context,
      builder: (_) => TransfersSheet(transfer: ft, onPick: _pickAndSend),
    );
  }

  @override
  Widget build(BuildContext context) {
    final host = _host;
    final sig = _sig;
    if (host == null || sig == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Gerät freigeben')),
        body: const Center(child: CircularProgressIndicator()),
      );
    }
    return Scaffold(
      appBar: AppBar(
        title: const Text('Gerät freigeben'),
        actions: [
          IconButton(
            tooltip: 'Dauerzugriff',
            icon: Icon(_config.usable ? Icons.lock_clock : Icons.lock_clock_outlined),
            onPressed: _openUnattended,
          ),
        ],
      ),
      body: ListenableBuilder(
        listenable: Listenable.merge([host, sig.status, sig.myId]),
        builder: (context, _) => Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                _serverStatus(context, sig),
                const SizedBox(height: 12),
                if (host.active) _sessionCard(context, host),
                if (host.active && host.controlProblem != null) _controlProblemCard(context, host),
                if (_config.usable) _unattendedBanner(context),
                _codeCard(
                  context,
                  label: _config.usable ? 'Deine feste ID' : 'Deine ID',
                  value: sig.myId.value == null ? '…' : formatId(sig.myId.value!),
                  copyValue: sig.myId.value,
                ),
                _codeCard(
                  context,
                  label: 'Einmal-PIN (für Sitzungen mit deiner Zustimmung)',
                  value: host.pin,
                  copyValue: host.pin,
                  onRefresh: host.active ? null : host.newPin,
                ),
                const SizedBox(height: 8),
                Text(
                  'Gib ID und PIN nur an Personen weiter, die du kennst und die dich kontaktiert haben. '
                  'Mit PIN kann sich niemand ohne deine ausdrückliche Zustimmung verbinden.',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: 12),
                Text(host.status, style: Theme.of(context).textTheme.bodyMedium),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _unattendedBanner(BuildContext context) {
    return Card(
      child: ListTile(
        leading: const Icon(Icons.lock_clock),
        title: const Text('Dauerzugriff ist aktiv'),
        subtitle: const Text(
          'Techniker mit Passwort oder gekoppeltem Schlüssel können sich ohne deine Bestätigung verbinden. '
          'Du siehst jede Sitzung hier und kannst sie beenden.',
        ),
        onTap: _openUnattended,
      ),
    );
  }

  Widget _serverStatus(BuildContext context, SignalingClient sig) {
    final s = sig.status.value;
    final (icon, text, color) = switch (s) {
      SignalingStatus.ready => (Icons.cloud_done_outlined, 'Mit dem Server verbunden', Colors.green),
      SignalingStatus.connecting => (Icons.cloud_sync_outlined, 'Verbinde mit dem Server …', Colors.orange),
      SignalingStatus.disconnected => (Icons.cloud_off_outlined, 'Server nicht erreichbar – neuer Versuch …', Colors.red),
    };
    return Row(children: [Icon(icon, color: color), const SizedBox(width: 8), Text(text)]);
  }

  Widget _codeCard(
    BuildContext context, {
    required String label,
    required String value,
    String? copyValue,
    VoidCallback? onRefresh,
  }) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label, style: Theme.of(context).textTheme.labelMedium),
                  SelectableText(
                    value,
                    style: Theme.of(context)
                        .textTheme
                        .headlineMedium
                        ?.copyWith(fontFeatures: const [FontFeature.tabularFigures()], letterSpacing: 2),
                  ),
                ],
              ),
            ),
            if (onRefresh != null)
              IconButton(tooltip: 'Neue PIN', icon: const Icon(Icons.refresh), onPressed: onRefresh),
            if (copyValue != null)
              IconButton(
                tooltip: 'Kopieren',
                icon: const Icon(Icons.copy),
                onPressed: () => Clipboard.setData(ClipboardData(text: copyValue)),
              ),
          ],
        ),
      ),
    );
  }

  Widget _sessionCard(BuildContext context, HostController host) {
    final scheme = Theme.of(context).colorScheme;
    final caps = host.caps;
    return Card(
      color: scheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              Icon(Icons.visibility, color: scheme.onErrorContainer),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  host.unattendedSession
                      ? 'Dauerzugriff-Sitzung: ${host.peerName} sieht deinen Bildschirm'
                      : 'Sitzung aktiv: ${host.peerName} sieht deinen Bildschirm',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(color: scheme.onErrorContainer),
                ),
              ),
            ]),
            const SizedBox(height: 4),
            Text('ID ${formatId(host.peerId ?? '')}', style: TextStyle(color: scheme.onErrorContainer)),
            const SizedBox(height: 8),
            Wrap(spacing: 8, children: [
              if (host.unattendedSession) const Chip(label: Text('Ohne Bestätigung angemeldet')),
              const Chip(label: Text('Ansehen')),
              if (caps.control) const Chip(label: Text('Fernsteuerung')),
              if (caps.files) const Chip(label: Text('Dateien')),
              if (caps.chat) const Chip(label: Text('Chat')),
            ]),
            const SizedBox(height: 8),
            Row(children: [
              if (caps.chat)
                TextButton.icon(
                  onPressed: () => _showChat(host),
                  icon: const Icon(Icons.chat_bubble_outline),
                  label: const Text('Chat'),
                ),
              if (caps.files)
                TextButton.icon(
                  onPressed: () => _showFiles(host),
                  icon: const Icon(Icons.folder_outlined),
                  label: const Text('Dateien'),
                ),
              const Spacer(),
              FilledButton.icon(
                style: FilledButton.styleFrom(backgroundColor: scheme.error, foregroundColor: scheme.onError),
                onPressed: () => host.endSession(reason: 'Du hast die Sitzung beendet'),
                icon: const Icon(Icons.stop_circle_outlined),
                label: const Text('Sitzung beenden'),
              ),
            ]),
          ],
        ),
      ),
    );
  }

  Widget _controlProblemCard(BuildContext context, HostController host) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Fernsteuerung noch nicht möglich', style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 4),
            Text(host.controlProblem!),
            if (Platform.isAndroid) ...[
              const SizedBox(height: 8),
              FilledButton.tonal(
                onPressed: AndroidBridge.openAccessibilitySettings,
                child: const Text('Bedienungshilfe-Einstellungen öffnen'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
