import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:path_provider/path_provider.dart';

import '../models.dart';
import 'file_transfer.dart';
import 'peer_link.dart';
import 'signaling_client.dart';
import 'unattended.dart';

enum ViewerStatus { idle, waitingForApproval, connecting, connected, denied, ended, error }

/// Wie sich der Techniker beim Gerät ausweist.
enum AuthMode { pin, password, key }

/// Technikerseite: fragt die Verbindung an, empfängt den Bildschirm, sendet Eingaben.
class ViewerController extends ChangeNotifier {
  ViewerController({
    required this.signaling,
    required this.unattended,
    required this.askFile,
    required this.displayName,
  }) {
    _sub = signaling.messages.listen(_onMessage);
  }

  final SignalingClient signaling;
  final UnattendedService unattended;
  AuthMode _mode = AuthMode.pin;
  String _password = '';
  final Future<bool> Function(String name, int size) askFile;
  final String displayName;

  final RTCVideoRenderer renderer = RTCVideoRenderer();
  StreamSubscription<Map<String, dynamic>>? _sub;

  ViewerStatus status = ViewerStatus.idle;
  String message = '';
  String? targetId;
  Caps caps = const Caps();
  PeerLink? link;
  FileTransfer? files;
  final List<ChatLine> chat = [];
  Timer? _approvalTimer;
  Timer? _disconnectTimer;
  bool _rendererReady = false;
  bool _disposed = false;

  bool get busy =>
      status == ViewerStatus.waitingForApproval ||
      status == ViewerStatus.connecting ||
      status == ViewerStatus.connected;

  Future<void> init() async {
    await renderer.initialize();
    _rendererReady = true;
    renderer.onResize = () => notifyListeners();
  }

  void _set(ViewerStatus s, String msg) {
    status = s;
    message = msg;
    if (!_disposed) notifyListeners();
  }

  /// [mode] pin: Einmal-PIN + Zustimmung am Gerät. password/key: Dauerzugriff ohne Dialog.
  Future<void> connect(
    String id, {
    required AuthMode mode,
    String pin = '',
    String password = '',
  }) async {
    final cleanId = id.replaceAll(RegExp(r'\s'), '');
    final cleanPin = pin.replaceAll(RegExp(r'\s'), '');
    if (!RegExp(r'^\d{9}$').hasMatch(cleanId)) {
      _set(ViewerStatus.error, 'Die ID besteht aus 9 Ziffern.');
      return;
    }
    if (mode == AuthMode.pin && cleanPin.isEmpty) {
      _set(ViewerStatus.error, 'Bitte die PIN eingeben.');
      return;
    }
    if (mode == AuthMode.password && password.isEmpty) {
      _set(ViewerStatus.error, 'Bitte das Passwort eingeben.');
      return;
    }

    // Öffentlicher Schlüssel: bei Dauerzugriff per Schlüssel Pflicht, sonst optional (zum Koppeln).
    String? pub;
    try {
      pub = await unattended.viewerPubB64();
    } catch (_) {
      if (mode == AuthMode.key) {
        _set(ViewerStatus.error, 'Der Techniker-Schlüssel konnte nicht geladen werden.');
        return;
      }
    }

    _mode = mode;
    _password = password;
    targetId = cleanId;
    final sent = signaling.send({
      't': 'connect.request',
      'to': cleanId,
      'name': displayName.isEmpty ? 'Techniker' : displayName,
      if (mode == AuthMode.pin) 'pin': cleanPin else 'mode': 'unattended',
      if (pub != null) 'pub': pub,
    });
    if (!sent) {
      _password = '';
      _set(ViewerStatus.error, 'Keine Verbindung zum Server.');
      return;
    }
    _set(
      ViewerStatus.waitingForApproval,
      mode == AuthMode.pin ? 'Warte auf Bestätigung am anderen Gerät …' : 'Anmeldung läuft …',
    );
    _approvalTimer?.cancel();
    _approvalTimer = Timer(const Duration(seconds: 65), () {
      if (status == ViewerStatus.waitingForApproval) _fail('Keine Antwort vom anderen Gerät.');
    });
  }

  /// Beantwortet die Challenge des Geräts (Dauerzugriff).
  Future<void> _answerChallenge(Map<String, dynamic> ch) async {
    final hostId = targetId;
    final viewerId = signaling.myId.value;
    final methods = ch['methods'] is List ? (ch['methods'] as List).whereType<String>().toList() : <String>[];
    if (hostId == null || viewerId == null || _mode == AuthMode.pin || ch['nonce'] is! String) {
      _fail('Unerwartete Anmeldeanfrage vom Gerät.');
      return;
    }
    try {
      final Map<String, dynamic> response;
      if (_mode == AuthMode.password) {
        if (!methods.contains('password') || ch['salt'] is! String || ch['iter'] is! num) {
          _fail('Dieses Gerät akzeptiert kein Passwort.');
          return;
        }
        response = await unattended.answerWithPassword(
          password: _password,
          hostId: hostId,
          viewerId: viewerId,
          challenge: ch,
        );
      } else {
        if (!methods.contains('key')) {
          _fail('Dieses Gerät ist nicht für Schlüssel-Anmeldung eingerichtet.');
          return;
        }
        response = await unattended.answerWithKey(hostId: hostId, viewerId: viewerId, challenge: ch);
      }
      _password = '';
      signaling.send({'t': 'auth.response', 'to': hostId, 'data': response});
    } catch (_) {
      _password = '';
      _fail('Anmeldung fehlgeschlagen.');
    }
  }

  void _fail(String msg) {
    _cleanup();
    _set(ViewerStatus.error, msg);
  }

  void _onMessage(Map<String, dynamic> m) {
    if (m['t'] == 'error' && m['to'] == targetId) {
      switch (m['code']) {
        case 'peer-not-found':
          _fail('Diese ID wurde nicht gefunden (Gerät offline?).');
        case 'rate-limited':
          _fail('Zu viele Anfragen. Bitte kurz warten.');
        default:
          _fail('Fehler: ${m['code']}');
      }
      return;
    }
    if (m['from'] != targetId || targetId == null) return;
    switch (m['t']) {
      case 'auth.challenge':
        if (m['data'] is Map) _answerChallenge(Map<String, dynamic>.from(m['data'] as Map));
      case 'connect.accept':
        _approvalTimer?.cancel();
        caps = Caps.fromJson(m['caps']);
        _startLink();
      case 'connect.deny':
        _approvalTimer?.cancel();
        _cleanup();
        _set(ViewerStatus.denied, _denyText(m['reason']));
      case 'signal':
        if (m['data'] is Map) {
          link?.handleSignal(Map<String, dynamic>.from(m['data'] as Map)).catchError((_) {});
        }
      case 'bye':
      case 'peer.gone':
        _cleanup();
        _set(ViewerStatus.ended, 'Die Sitzung wurde vom anderen Gerät beendet.');
    }
  }

  String _denyText(Object? reason) => switch (reason) {
        'bad-pin' => 'Falsche PIN.',
        'busy' => 'Das Gerät ist bereits in einer Sitzung.',
        'declined' => 'Die Verbindung wurde abgelehnt.',
        'blocked' => 'Zu viele Fehlversuche. Bitte später erneut versuchen.',
        'start-failed' => 'Die Freigabe konnte auf dem Gerät nicht gestartet werden.',
        'auth-failed' => 'Anmeldung abgelehnt (Passwort oder Schlüssel nicht akzeptiert).',
        'locked' => 'Der Dauerzugriff ist nach Fehlversuchen vorübergehend gesperrt.',
        'not-enabled' => 'Auf diesem Gerät ist kein Dauerzugriff eingerichtet.',
        _ => 'Die Verbindung wurde nicht zugelassen.',
      };

  void _startLink() {
    _set(ViewerStatus.connecting, 'Verbindung wird aufgebaut …');
    final target = targetId!;
    final l = PeerLink(
      iceServers: signaling.iceServers,
      sendSignal: (d) => signaling.send({'t': 'signal', 'to': target, 'data': d}),
    );
    link = l;
    l.onRemoteStream = (stream) {
      renderer.srcObject = stream;
      notifyListeners();
    };
    l.onText = _onText;
    l.onBinary = (label, data) {
      if (label == 'files') files?.handleBinary(data);
    };
    files = FileTransfer(link: l, askAccept: askFile, targetDir: _downloadDir)..addListener(notifyListeners);
    l.state.addListener(_onLinkState);
  }

  void _onLinkState() {
    final s = link?.state.value;
    if (s == RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
      _disconnectTimer?.cancel();
      _disconnectTimer = null;
      _set(ViewerStatus.connected, 'Verbunden');
    } else if (s == RTCPeerConnectionState.RTCPeerConnectionStateFailed) {
      _fail('Verbindung fehlgeschlagen (Firewall? TURN-Server prüfen).');
    } else if (s == RTCPeerConnectionState.RTCPeerConnectionStateClosed) {
      if (busy) {
        _cleanup();
        _set(ViewerStatus.ended, 'Verbindung getrennt.');
      }
    } else if (s == RTCPeerConnectionState.RTCPeerConnectionStateDisconnected) {
      _disconnectTimer ??= Timer(const Duration(seconds: 15), () {
        _cleanup();
        _set(ViewerStatus.ended, 'Verbindung getrennt.');
      });
    }
  }

  Future<Directory> _downloadDir() async {
    Directory? base;
    try {
      base = await getDownloadsDirectory();
    } catch (_) {}
    base ??= await getApplicationDocumentsDirectory();
    final dir = Directory('${base.path}${Platform.pathSeparator}Fernwartung');
    await dir.create(recursive: true);
    return dir;
  }

  void _onText(String label, String text) {
    switch (label) {
      case 'files':
        files?.handleText(text);
      case 'chat':
        if (!caps.chat) return;
        final t = text.trim();
        if (t.isEmpty || t.length > 2000) return;
        chat.add(ChatLine(mine: false, text: t));
        notifyListeners();
    }
  }

  // ---------- Aktionen ----------

  void sendInput(Map<String, dynamic> event) {
    if (!caps.control) return;
    link?.sendText('control', jsonEncode(event));
  }

  bool sendChat(String text) {
    final t = text.trim();
    if (t.isEmpty || !caps.chat || link == null) return false;
    if (!link!.sendText('chat', t)) return false;
    chat.add(ChatLine(mine: true, text: t));
    notifyListeners();
    return true;
  }

  Future<void> sendFile(XFile file) async {
    if (!caps.files) return;
    await files?.sendFile(file);
  }

  /// Videoformat des empfangenen Bildschirms (0, solange noch kein Bild da ist).
  int get videoWidth => _rendererReady ? renderer.videoWidth : 0;
  int get videoHeight => _rendererReady ? renderer.videoHeight : 0;

  Future<void> disconnect() async {
    final target = targetId;
    if (target != null && busy) signaling.send({'t': 'bye', 'to': target, 'reason': 'Techniker hat beendet'});
    _cleanup();
    _set(ViewerStatus.ended, 'Sitzung beendet.');
  }

  void _cleanup() {
    _password = '';
    _approvalTimer?.cancel();
    _disconnectTimer?.cancel();
    _disconnectTimer = null;
    final f = files;
    files = null;
    unawaited(f?.abortAll());
    final l = link;
    link = null;
    l?.state.removeListener(_onLinkState);
    unawaited(l?.dispose());
    if (_rendererReady) renderer.srcObject = null;
    chat.clear();
  }

  @override
  void dispose() {
    _disposed = true;
    final target = targetId;
    if (target != null && busy) signaling.send({'t': 'bye', 'to': target, 'reason': 'Techniker hat beendet'});
    _sub?.cancel();
    _cleanup();
    if (_rendererReady) renderer.dispose();
    super.dispose();
  }
}
