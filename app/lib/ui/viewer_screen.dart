import 'dart:math';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../services/signaling_client.dart';
import '../services/unattended.dart';
import '../services/viewer_controller.dart';
import '../settings.dart';
import 'dialogs.dart';
import 'key_map.dart';
import 'session_sheets.dart';

/// Techniker-Ansicht: Formular für ID und PIN, danach der fremde Bildschirm.
class ViewerScreen extends StatefulWidget {
  const ViewerScreen({super.key, required this.settings});
  final Settings settings;

  @override
  State<ViewerScreen> createState() => _ViewerScreenState();
}

class _ViewerScreenState extends State<ViewerScreen> {
  late final SignalingClient _sig;
  late final ViewerController _vc;
  final _id = TextEditingController();
  final _pin = TextEditingController();
  final _password = TextEditingController();
  final _unattended = UnattendedService();
  AuthMode _auth = AuthMode.pin;
  final _focus = FocusNode();

  bool _sendKeys = true;
  int _buttons = 0;
  DateTime _lastMove = DateTime.fromMillisecondsSinceEpoch(0);
  Size _box = Size.zero;

  @override
  void initState() {
    super.initState();
    _sig = SignalingClient(widget.settings.serverUrl);
    _vc = ViewerController(
      signaling: _sig,
      unattended: _unattended,
      askFile: (name, size) async => mounted ? showFileOfferDialog(context, name, size) : false,
      displayName: widget.settings.displayName,
    );
    _vc.init();
    _sig.connect();
  }

  @override
  void dispose() {
    _vc.dispose();
    _sig.dispose();
    _id.dispose();
    _pin.dispose();
    _password.dispose();
    _focus.dispose();
    super.dispose();
  }

  // ---------- Koordinaten ----------

  Rect _videoRect(Size box) {
    final vw = _vc.videoWidth, vh = _vc.videoHeight;
    if (vw == 0 || vh == 0) return Rect.zero;
    final scale = min(box.width / vw, box.height / vh);
    final w = vw * scale, h = vh * scale;
    return Rect.fromLTWH((box.width - w) / 2, (box.height - h) / 2, w, h);
  }

  Offset? _norm(Offset local) {
    final r = _videoRect(_box);
    if (r.isEmpty) return null;
    final x = (local.dx - r.left) / r.width;
    final y = (local.dy - r.top) / r.height;
    if (x < 0 || x > 1 || y < 0 || y > 1) return null;
    return Offset(x, y);
  }

  // ---------- Maus ----------

  void _onMove(PointerEvent e) {
    if (!_vc.caps.control) return;
    final now = DateTime.now();
    if (now.difference(_lastMove).inMilliseconds < 16) return;
    final p = _norm(e.localPosition);
    if (p == null) return;
    _lastMove = now;
    _vc.sendInput({'t': 'mouse', 'x': p.dx, 'y': p.dy});
  }

  void _sendButtons(int mask, bool down, Offset p) {
    const map = [(kPrimaryButton, 0), (kSecondaryButton, 1), (kMiddleMouseButton, 2)];
    for (final (bit, index) in map) {
      if (mask & bit != 0) _vc.sendInput({'t': 'btn', 'b': index, 'd': down, 'x': p.dx, 'y': p.dy});
    }
  }

  void _onDown(PointerDownEvent e) {
    _focus.requestFocus();
    if (!_vc.caps.control) return;
    final p = _norm(e.localPosition);
    if (p == null) return;
    final pressed = e.buttons & ~_buttons;
    _buttons = e.buttons;
    _sendButtons(pressed, true, p);
  }

  void _onUp(PointerEvent e) {
    if (!_vc.caps.control) return;
    final p = _norm(e.localPosition) ?? Offset.zero;
    final released = _buttons & ~e.buttons;
    _buttons = e.buttons;
    _sendButtons(released, false, p);
  }

  void _onSignal(PointerSignalEvent e) {
    if (!_vc.caps.control || e is! PointerScrollEvent) return;
    _vc.sendInput({'t': 'wheel', 'dx': e.scrollDelta.dx, 'dy': e.scrollDelta.dy});
  }

  // ---------- Tastatur ----------

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (!_sendKeys || !_vc.caps.control) return KeyEventResult.ignored;
    final name = keyName(e);
    if (name == null) return KeyEventResult.ignored;
    final down = e is! KeyUpEvent;
    final c = e.character;
    final ch = (down && c != null && c.length == 1 && c.codeUnitAt(0) >= 32) ? c : null;
    _vc.sendInput({'t': 'key', 'd': down, 'k': name, if (ch != null) 'c': ch});
    return KeyEventResult.handled;
  }

  // ---------- UI ----------

  Future<void> _pickAndSend() async {
    final file = await openFile();
    if (file != null) await _vc.sendFile(file);
  }

  void _showChat() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => ChatSheet(listenable: _vc, lines: () => _vc.chat, onSend: _vc.sendChat),
    );
  }

  void _showFiles() {
    final ft = _vc.files;
    if (ft == null) return;
    showModalBottomSheet<void>(
      context: context,
      builder: (_) => TransfersSheet(transfer: ft, onPick: _pickAndSend),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([_vc, _sig.status]),
      builder: (context, _) {
        final inSession =
            _vc.status == ViewerStatus.connected || _vc.status == ViewerStatus.connecting;
        return Scaffold(
          appBar: inSession ? null : AppBar(title: const Text('Mit Gerät verbinden')),
          backgroundColor: inSession ? Colors.black : null,
          body: inSession ? _sessionView(context) : _form(context),
        );
      },
    );
  }

  void _go() {
    _vc.connect(_id.text, mode: _auth, pin: _pin.text, password: _password.text);
    if (_auth == AuthMode.password) _password.clear();
  }

  Widget _form(BuildContext context) {
    final ready = _sig.status.value == SignalingStatus.ready;
    final waiting = _vc.status == ViewerStatus.waitingForApproval;
    final isProblem = _vc.status == ViewerStatus.error || _vc.status == ViewerStatus.denied;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: ListView(
          padding: const EdgeInsets.all(20),
          shrinkWrap: true,
          children: [
            TextField(
              controller: _id,
              enabled: !waiting,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9 ]'))],
              decoration: const InputDecoration(labelText: 'ID des Geräts', border: OutlineInputBorder()),
            ),
            const SizedBox(height: 12),
            SegmentedButton<AuthMode>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: AuthMode.pin, label: Text('Einmal-PIN'), icon: Icon(Icons.pin_outlined)),
                ButtonSegment(value: AuthMode.password, label: Text('Passwort'), icon: Icon(Icons.password)),
                ButtonSegment(value: AuthMode.key, label: Text('Schlüssel'), icon: Icon(Icons.vpn_key_outlined)),
              ],
              selected: {_auth},
              onSelectionChanged: waiting ? null : (v) => setState(() => _auth = v.first),
            ),
            const SizedBox(height: 4),
            Text(
              switch (_auth) {
                AuthMode.pin => 'Der Nutzer des Geräts muss die Verbindung am Gerät zulassen.',
                AuthMode.password => 'Dauerzugriff: Das Gerät muss dafür am Gerät eingerichtet sein.',
                AuthMode.key => 'Dauerzugriff mit deinem Techniker-Schlüssel. Das Gerät muss ihn vorher gekoppelt haben.',
              },
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            if (_auth == AuthMode.pin)
              TextField(
                controller: _pin,
                enabled: !waiting,
                keyboardType: TextInputType.number,
                obscureText: true,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                decoration: const InputDecoration(labelText: 'Einmal-PIN', border: OutlineInputBorder()),
                onSubmitted: (_) => ready && !waiting ? _go() : null,
              ),
            if (_auth == AuthMode.password)
              TextField(
                controller: _password,
                enabled: !waiting,
                obscureText: true,
                decoration: const InputDecoration(labelText: 'Dauerzugriff-Passwort', border: OutlineInputBorder()),
                onSubmitted: (_) => ready && !waiting ? _go() : null,
              ),
            const SizedBox(height: 16),
            if (waiting)
              Row(children: [
                const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
                const SizedBox(width: 12),
                Expanded(child: Text(_vc.message)),
                TextButton(onPressed: _vc.disconnect, child: const Text('Abbrechen')),
              ])
            else
              FilledButton.icon(
                onPressed: ready ? _go : null,
                icon: const Icon(Icons.link),
                label: Text(ready ? 'Verbinden' : 'Warte auf Server …'),
              ),
            if (!waiting && _vc.message.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(
                _vc.message,
                style: TextStyle(
                  color: isProblem ? Theme.of(context).colorScheme.error : null,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _sessionView(BuildContext context) {
    final connected = _vc.status == ViewerStatus.connected;
    final caps = _vc.caps;
    return Focus(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: _onKey,
      child: Stack(
        children: [
          Positioned.fill(
            child: LayoutBuilder(
              builder: (context, constraints) {
                _box = constraints.biggest;
                return Listener(
                  behavior: HitTestBehavior.opaque,
                  onPointerHover: _onMove,
                  onPointerMove: _onMove,
                  onPointerDown: _onDown,
                  onPointerUp: _onUp,
                  onPointerCancel: _onUp,
                  onPointerSignal: _onSignal,
                  child: RTCVideoView(
                    _vc.renderer,
                    objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitContain,
                  ),
                );
              },
            ),
          ),
          if (!connected)
            const Center(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                CircularProgressIndicator(),
                SizedBox(height: 12),
                Text('Verbindung wird aufgebaut …', style: TextStyle(color: Colors.white)),
              ]),
            ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: SafeArea(
              child: Container(
                color: Colors.black54,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                child: Row(
                  children: [
                    if (!caps.control)
                      const Padding(
                        padding: EdgeInsets.symmetric(horizontal: 8),
                        child: Text('Nur Ansicht', style: TextStyle(color: Colors.white70)),
                      ),
                    if (caps.control)
                      IconButton(
                        tooltip: _sendKeys ? 'Tastatur wird gesendet' : 'Tastatur wird nicht gesendet',
                        color: Colors.white,
                        icon: Icon(_sendKeys ? Icons.keyboard : Icons.keyboard_hide_outlined),
                        onPressed: () => setState(() => _sendKeys = !_sendKeys),
                      ),
                    if (caps.files)
                      IconButton(
                        tooltip: 'Dateien',
                        color: Colors.white,
                        icon: const Icon(Icons.folder_outlined),
                        onPressed: _showFiles,
                      ),
                    if (caps.chat)
                      IconButton(
                        tooltip: 'Chat',
                        color: Colors.white,
                        icon: const Icon(Icons.chat_bubble_outline),
                        onPressed: _showChat,
                      ),
                    const Spacer(),
                    FilledButton.icon(
                      style: FilledButton.styleFrom(backgroundColor: Colors.red.shade700),
                      onPressed: _vc.disconnect,
                      icon: const Icon(Icons.call_end),
                      label: const Text('Trennen'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
