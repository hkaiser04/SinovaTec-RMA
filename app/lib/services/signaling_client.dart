import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'unattended.dart';

enum SignalingStatus { disconnected, connecting, ready }

/// Verbindung zum Signaling-Server: Registrierung, Nachrichten, automatischer Wiederaufbau.
/// Bereits laufende P2P-Sitzungen bleiben bestehen, wenn diese Verbindung kurz abreißt.
/// Mit [identity] meldet sich das Gerät mit einer dauerhaften ID an (für Dauerzugriff).
class SignalingClient {
  SignalingClient(this.url, {this.identity, this.onIdentityChanged});

  final String url;
  final DeviceIdentity? identity;
  final void Function(DeviceIdentity identity)? onIdentityChanged;
  final ValueNotifier<SignalingStatus> status = ValueNotifier(SignalingStatus.disconnected);
  final ValueNotifier<String?> myId = ValueNotifier(null);
  List<Map<String, dynamic>> iceServers = const [];

  final StreamController<Map<String, dynamic>> _controller = StreamController.broadcast();
  Stream<Map<String, dynamic>> get messages => _controller.stream;

  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _sub;
  Timer? _retryTimer;
  Timer? _iceTimer;
  bool _disposed = false;
  int _attempt = 0;

  Future<void> connect() async {
    if (_disposed || status.value == SignalingStatus.connecting) return;
    _retryTimer?.cancel();
    status.value = SignalingStatus.connecting;
    try {
      final ch = WebSocketChannel.connect(Uri.parse(url));
      await ch.ready.timeout(const Duration(seconds: 10));
      if (_disposed) {
        await ch.sink.close();
        return;
      }
      _channel = ch;
      _sub = ch.stream.listen(_onData, onDone: _onClosed, onError: (_) => _onClosed());
      send(_registerMessage());
    } catch (_) {
      _onClosed();
    }
  }

  Map<String, dynamic> _registerMessage() {
    final i = identity;
    if (i == null) return {'t': 'register'};
    return {'t': 'register', 'persistent': true, 'secret': i.secret, if (i.id != null) 'id': i.id};
  }

  bool send(Map<String, dynamic> message) {
    final ch = _channel;
    if (ch == null) return false;
    ch.sink.add(jsonEncode(message));
    return true;
  }

  void _onData(dynamic data) {
    if (data is! String) return;
    Map<String, dynamic> m;
    try {
      final decoded = jsonDecode(data);
      if (decoded is! Map) return;
      m = Map<String, dynamic>.from(decoded);
    } catch (_) {
      return;
    }
    switch (m['t']) {
      case 'registered':
        myId.value = m['id'] as String?;
        iceServers = _parseIce(m['iceServers']);
        status.value = SignalingStatus.ready;
        _attempt = 0;
        _scheduleIceRefresh(m['ttl']);
        final i = identity;
        if (i != null && m['persistent'] == true && i.id != m['id']) {
          i.id = m['id'] as String?;
          onIdentityChanged?.call(i);
        }
      case 'error':
        // Gespeicherte ID dem Server unbekannt (z. B. Datenbank zurückgesetzt): neue Identität anlegen
        final code = m['code'];
        final i = identity;
        if (i != null && m['to'] == null && myId.value == null && (code == 'unknown-id' || code == 'bad-credentials')) {
          i.id = null;
          onIdentityChanged?.call(i);
          send(_registerMessage());
        }
      case 'ice':
        iceServers = _parseIce(m['iceServers']);
        _scheduleIceRefresh(m['ttl']);
    }
    _controller.add(m);
  }

  List<Map<String, dynamic>> _parseIce(Object? raw) {
    if (raw is! List) return const [];
    return raw.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
  }

  void _scheduleIceRefresh(Object? ttl) {
    final seconds = ((ttl is num ? ttl : 3600) * 0.8).toInt().clamp(60, 86400).toInt();
    _iceTimer?.cancel();
    _iceTimer = Timer(Duration(seconds: seconds), () => send({'t': 'ice'}));
  }

  void _onClosed() {
    _sub?.cancel();
    _sub = null;
    _channel = null;
    _iceTimer?.cancel();
    if (_disposed) return;
    status.value = SignalingStatus.disconnected;
    myId.value = null;
    final delay = Duration(seconds: min(30, 1 << _attempt));
    _attempt = min(_attempt + 1, 5);
    _retryTimer?.cancel();
    _retryTimer = Timer(delay, connect);
  }

  void dispose() {
    _disposed = true;
    _retryTimer?.cancel();
    _iceTimer?.cancel();
    _sub?.cancel();
    _channel?.sink.close();
    _channel = null;
    _controller.close();
  }
}
