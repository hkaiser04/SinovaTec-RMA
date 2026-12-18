import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:path_provider/path_provider.dart';

import '../input/android_bridge.dart';
import '../input/input_injector.dart';
import '../models.dart';
import 'audit_log.dart';
import 'crypto_utils.dart';
import 'file_transfer.dart';
import 'peer_link.dart';
import 'signaling_client.dart';
import 'unattended.dart';

/// Steuert die Freigabe dieses Geräts. Sicherheitsprinzipien:
///  1. Normale Sitzung: einmalige PIN UND ausdrückliche Zustimmung des Nutzers am Gerät.
///  2. Dauerzugriff: nur wenn der Besitzer ihn am Gerät eingerichtet hat; der Techniker muss sich per
///     Passwort oder gekoppeltem Schlüssel ausweisen. Es gibt keinen Weg, ihn aus der Ferne einzuschalten.
///  3. Jede Sitzung, auch per Dauerzugriff, ist auf dem Gerät sichtbar (Fenster im Vordergrund,
///     roter Banner) und mit "Sitzung beenden" abbrechbar. Das lässt sich nicht abschalten.
///  4. Alle Zugriffe werden lokal protokolliert. Nach 5 Fehlversuchen gilt eine Sperre (steigend bis 60 min).
///  5. Es gibt immer nur eine Sitzung gleichzeitig.
class HostController extends ChangeNotifier {
  HostController({
    required this.signaling,
    required this.injector,
    required this.unattended,
    required this.askConsent,
    required this.askFile,
  }) {
    _sub = signaling.messages.listen(_onMessage);
    if (Platform.isAndroid) {
      AndroidBridge.init();
      AndroidBridge.onStopRequested = () => endSession(reason: 'Auf dem Gerät beendet');
    }
  }

  final SignalingClient signaling;
  final InputInjector injector;
  final UnattendedService unattended;
  final Future<ConsentResult?> Function(ConnectRequest request) askConsent;
  final Future<bool> Function(String name, int size) askFile;

  StreamSubscription<Map<String, dynamic>>? _sub;

  String pin = _newPin();
  String status = 'Bereit';
  String? peerId;
  String? peerName;
  Caps caps = const Caps();
  PeerLink? link;
  FileTransfer? files;
  final List<ChatLine> chat = [];

  /// true, wenn die laufende Sitzung per Dauerzugriff (ohne Dialog) zustande kam.
  bool unattendedSession = false;

  /// null = Fernsteuerung nutzbar, sonst Hinweistext (z. B. Bedienungshilfe nicht aktiv).
  String? controlProblem;

  bool get active => peerId != null;

  MediaStream? _stream;
  bool _asking = false;
  bool _authenticating = false;
  bool _ending = false;
  bool _autoAcceptFiles = false;
  int _failedPins = 0;
  DateTime? _blockedUntil;
  Timer? _disconnectTimer;

  // Dauerzugriff: Fehlversuche und Sperre
  int _authFailures = 0;
  int _lockLevel = 0;
  DateTime? _lockedUntil;
  Completer<Map<String, dynamic>?>? _authCompleter;
  String? _authFrom;

  static String _newPin() {
    final r = Random.secure();
    return List.generate(6, (_) => r.nextInt(10)).join();
  }

  void newPin() {
    pin = _newPin();
    notifyListeners();
  }

  bool _pinOk(Object? candidate) {
    if (candidate is! String || candidate.length != pin.length) return false;
    return Crypto.constantTimeEquals(utf8.encode(candidate), utf8.encode(pin));
  }

  void _deny(String to, String reason) => signaling.send({'t': 'connect.deny', 'to': to, 'reason': reason});

  bool get _busy => active || _asking || _authenticating;

  // ---------- Signaling ----------

  void _onMessage(Map<String, dynamic> m) {
    final from = m['from'];
    switch (m['t']) {
      case 'connect.request':
        if (from is String) _onRequest(from, m);
      case 'auth.response':
        if (from == _authFrom && m['data'] is Map) {
          final c = _authCompleter;
          if (c != null && !c.isCompleted) c.complete(Map<String, dynamic>.from(m['data'] as Map));
        }
      case 'signal':
        if (from == peerId && m['data'] is Map) {
          link?.handleSignal(Map<String, dynamic>.from(m['data'] as Map)).catchError((_) {});
        }
      case 'bye':
      case 'peer.gone':
        if (from == _authFrom) {
          final c = _authCompleter;
          if (c != null && !c.isCompleted) c.complete(null);
        }
        if (from == peerId) endSession(reason: 'Gegenstelle hat die Sitzung beendet', notifyPeer: false);
    }
  }

  Future<void> _onRequest(String from, Map<String, dynamic> m) async {
    final rawName = m['name'];
    final name = (rawName is String && rawName.trim().isNotEmpty) ? rawName.trim() : 'Unbekannt';
    if (_busy) {
      _deny(from, 'busy');
      return;
    }
    if (m['mode'] == 'unattended') {
      await _onUnattendedRequest(from, name);
    } else {
      await _onAttendedRequest(from, name, m['pin'], m['pub']);
    }
  }

  // ---------- Normale Sitzung (PIN + Zustimmung) ----------

  Future<void> _onAttendedRequest(String from, String name, Object? rawPin, Object? rawPub) async {
    final now = DateTime.now();
    if (_blockedUntil != null && now.isBefore(_blockedUntil!)) {
      _deny(from, 'blocked');
      return;
    }
    if (!_pinOk(rawPin)) {
      _failedPins++;
      _deny(from, 'bad-pin');
      unawaited(AuditLog.instance.add('pin-falsch', name: name, peerId: from));
      if (_failedPins >= 5) {
        _failedPins = 0;
        _blockedUntil = now.add(const Duration(seconds: 60));
        pin = _newPin();
        status = 'Zu viele falsche PINs – 60 Sekunden gesperrt';
      }
      notifyListeners();
      return;
    }
    _failedPins = 0;

    String? pub;
    String? fingerprint;
    if (rawPub is String && rawPub.isNotEmpty) {
      try {
        final bytes = Crypto.unb64(rawPub);
        if (bytes.length == 32) {
          pub = rawPub;
          fingerprint = await Crypto.fingerprint(bytes);
        }
      } catch (_) {}
    }

    final request = ConnectRequest(from: from, name: name, pub: pub, fingerprint: fingerprint);
    _asking = true;
    final ConsentResult? result;
    try {
      result = await askConsent(request);
    } finally {
      _asking = false;
    }
    if (result == null) {
      _deny(from, 'declined');
      status = 'Anfrage von $name abgelehnt';
      unawaited(AuditLog.instance.add('abgelehnt', name: name, peerId: from));
      notifyListeners();
      return;
    }
    if (result.pair && pub != null) {
      final cfg = await unattended.load();
      await unattended.pairKey(cfg, pub, name);
      unawaited(AuditLog.instance.add('gekoppelt', name: name, peerId: from, detail: fingerprint));
    }
    unawaited(AuditLog.instance.add('zugelassen', name: name, peerId: from, detail: _capsText(result.caps)));
    await _startSession(request, result.caps);
  }

  // ---------- Dauerzugriff (Passwort oder Schlüssel, ohne Dialog) ----------

  Future<void> _onUnattendedRequest(String from, String name) async {
    final audit = AuditLog.instance;
    final cfg = await unattended.load();
    if (!cfg.usable) {
      _deny(from, 'not-enabled');
      unawaited(audit.add('dauerzugriff-abgewiesen', name: name, peerId: from, detail: 'nicht eingerichtet'));
      return;
    }
    final now = DateTime.now();
    if (_lockedUntil != null && now.isBefore(_lockedUntil!)) {
      _deny(from, 'locked');
      unawaited(audit.add('dauerzugriff-gesperrt', name: name, peerId: from));
      return;
    }
    final hostId = signaling.myId.value;
    if (hostId == null) {
      _deny(from, 'busy');
      return;
    }

    _authenticating = true;
    final nonce = Crypto.randomB64(32);
    final completer = Completer<Map<String, dynamic>?>();
    _authCompleter = completer;
    _authFrom = from;
    Map<String, dynamic>? response;
    try {
      signaling.send({'t': 'auth.challenge', 'to': from, 'data': unattended.challenge(cfg, nonce)});
      response = await completer.future.timeout(const Duration(seconds: 30), onTimeout: () => null);
    } finally {
      _authCompleter = null;
      _authFrom = null;
      _authenticating = false;
    }

    final AuthOutcome outcome = response == null
        ? const AuthOutcome.fail('timeout')
        : await unattended.verify(config: cfg, hostId: hostId, viewerId: from, nonce: nonce, response: response);

    if (!outcome.ok) {
      _deny(from, 'auth-failed');
      unawaited(audit.add('dauerzugriff-fehlgeschlagen', name: name, peerId: from, detail: outcome.method));
      _registerAuthFailure();
      return;
    }
    _authFailures = 0;
    _lockLevel = 0;

    final shownName = outcome.name != null && outcome.name!.isNotEmpty ? outcome.name! : name;
    final request = ConnectRequest(from: from, name: shownName, fingerprint: outcome.fingerprint, unattended: true);
    _autoAcceptFiles = cfg.autoAcceptFiles;
    unawaited(audit.add('dauerzugriff-ok', name: shownName, peerId: from, detail: '${outcome.method}, ${_capsText(cfg.caps)}'));
    await _startSession(request, cfg.caps);
  }

  void _registerAuthFailure() {
    _authFailures++;
    if (_authFailures < 5) return;
    _authFailures = 0;
    final minutes = min(60, 5 * (1 << _lockLevel));
    _lockLevel = min(_lockLevel + 1, 4);
    _lockedUntil = DateTime.now().add(Duration(minutes: minutes));
    status = 'Dauerzugriff nach Fehlversuchen für $minutes Minuten gesperrt';
    unawaited(AuditLog.instance.add('dauerzugriff-sperre', detail: '$minutes min'));
    notifyListeners();
  }

  String _capsText(Caps c) => [
        'ansehen',
        if (c.control) 'steuern',
        if (c.files) 'dateien',
        if (c.chat) 'chat',
      ].join('+');

  // ---------- Sitzung ----------

  Future<MediaStream> _captureScreen() async {
    if (Platform.isAndroid) {
      // Android 14+: erst Zustimmung des Systems einholen, dann den Vordergrunddienst starten.
      final ok = await Helper.requestCapturePermission(fullScreenOnly: true);
      if (!ok) throw StateError('Bildschirmaufnahme wurde nicht erlaubt');
      await AndroidBridge.startCaptureService();
      return navigator.mediaDevices.getDisplayMedia({'video': {'frameRate': 15}, 'audio': false});
    }
    final sources = await desktopCapturer.getSources(types: [SourceType.Screen]);
    if (sources.isEmpty) throw StateError('Kein Bildschirm gefunden');
    return navigator.mediaDevices.getDisplayMedia({
      'video': {
        'deviceId': {'exact': sources.first.id},
        'mandatory': {'frameRate': 30.0},
      },
      'audio': false,
    });
  }

  Future<void> _startSession(ConnectRequest req, Caps granted) async {
    peerId = req.from;
    peerName = req.name;
    caps = granted;
    unattendedSession = req.unattended;
    status = 'Verbindung wird aufgebaut …';
    notifyListeners();
    try {
      _stream = await _captureScreen();
      final l = PeerLink(
        iceServers: signaling.iceServers,
        sendSignal: (d) => signaling.send({'t': 'signal', 'to': req.from, 'data': d}),
      );
      link = l;
      l.onText = _onText;
      l.onBinary = (label, data) {
        if (label == 'files') files?.handleBinary(data);
      };
      files = FileTransfer(
        link: l,
        askAccept: (name, size) async {
          if (!caps.files) return false;
          if (unattendedSession && _autoAcceptFiles) return true;
          return askFile(name, size);
        },
        targetDir: _downloadDir,
      )..addListener(notifyListeners);
      l.state.addListener(_onLinkState);
      signaling.send({'t': 'connect.accept', 'to': req.from, 'caps': granted.toJson()});
      await l.startOffer(_stream);
      if (granted.control) await refreshControlProblem();
      notifyListeners();
    } catch (e) {
      final reason = 'Sitzung konnte nicht gestartet werden: $e';
      _deny(req.from, 'start-failed');
      await endSession(reason: reason, notifyPeer: false);
    }
  }

  void _onLinkState() {
    final s = link?.state.value;
    if (s == RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
      _disconnectTimer?.cancel();
      _disconnectTimer = null;
      status = 'Verbunden mit $peerName';
    } else if (s == RTCPeerConnectionState.RTCPeerConnectionStateFailed ||
        s == RTCPeerConnectionState.RTCPeerConnectionStateClosed) {
      endSession(reason: 'Verbindung getrennt', notifyPeer: false);
      return;
    } else if (s == RTCPeerConnectionState.RTCPeerConnectionStateDisconnected) {
      _disconnectTimer ??= Timer(const Duration(seconds: 15), () {
        endSession(reason: 'Verbindung getrennt', notifyPeer: false);
      });
    }
    notifyListeners();
  }

  Future<void> refreshControlProblem() async {
    controlProblem = caps.control ? await injector.unavailableReason() : null;
    notifyListeners();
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

  Future<void> endSession({String reason = '', bool notifyPeer = true}) async {
    if (_ending || !active) return;
    _ending = true;
    final to = peerId;
    final who = peerName;
    unawaited(AuditLog.instance.add('sitzung-ende', name: who, peerId: to, detail: reason.isEmpty ? null : reason));
    if (notifyPeer && to != null) signaling.send({'t': 'bye', 'to': to, 'reason': reason});
    _disconnectTimer?.cancel();
    _disconnectTimer = null;
    try {
      await injector.releaseAll();
    } catch (_) {}
    await files?.abortAll();
    files = null;
    final l = link;
    link = null;
    l?.state.removeListener(_onLinkState);
    await l?.dispose();
    final s = _stream;
    _stream = null;
    if (s != null) {
      for (final t in s.getTracks()) {
        try {
          await t.stop();
        } catch (_) {}
      }
      try {
        await s.dispose();
      } catch (_) {}
    }
    if (Platform.isAndroid) {
      try {
        await AndroidBridge.stopCaptureService();
      } catch (_) {}
    }
    peerId = null;
    peerName = null;
    caps = const Caps();
    unattendedSession = false;
    _autoAcceptFiles = false;
    controlProblem = null;
    chat.clear();
    pin = _newPin();
    status = reason.isEmpty ? 'Sitzung beendet' : reason;
    _ending = false;
    notifyListeners();
  }

  // ---------- Datenkanäle ----------

  void _onText(String label, String text) {
    switch (label) {
      case 'control':
        _onControl(text);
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

  void _fire(Future<void> Function() f) => unawaited(f().catchError((_) {}));

  void _onControl(String text) {
    if (!caps.control) return;
    try {
      final m = jsonDecode(text);
      if (m is! Map) return;
      double n(Object? v) => v is num ? v.toDouble().clamp(0.0, 1.0).toDouble() : 0.0;
      double d(Object? v) => v is num ? v.toDouble().clamp(-2000.0, 2000.0).toDouble() : 0.0;
      switch (m['t']) {
        case 'mouse':
          _fire(() => injector.mouseMove(n(m['x']), n(m['y'])));
        case 'btn':
          final b = m['b'];
          if (b is int && b >= 0 && b <= 2) {
            _fire(() => injector.mouseButton(b, m['d'] == true, n(m['x']), n(m['y'])));
          }
        case 'wheel':
          _fire(() => injector.wheel(d(m['dx']), d(m['dy'])));
        case 'key':
          final k = m['k'];
          final c = m['c'];
          if (k is String && k.isNotEmpty && k.length <= 16) {
            final ch = (c is String && c.length <= 4) ? c : null;
            _fire(() => injector.key(k, m['d'] == true, ch));
          }
      }
    } catch (_) {}
  }

  bool sendChat(String text) {
    final t = text.trim();
    if (t.isEmpty || !caps.chat || link == null) return false;
    if (!link!.sendText('chat', t)) return false;
    chat.add(ChatLine(mine: true, text: t));
    notifyListeners();
    return true;
  }

  @override
  void dispose() {
    _sub?.cancel();
    final c = _authCompleter;
    if (c != null && !c.isCompleted) c.complete(null);
    if (active) {
      // Fenster/Seite wird geschlossen: Sitzung sauber beenden
      unawaited(endSession(reason: 'Freigabe beendet'));
    }
    super.dispose();
  }
}
