import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

/// Eine WebRTC-Verbindung mit drei Datenkanälen:
///  - control: Maus/Tastatur (JSON)
///  - files:   Dateiübertragung (JSON-Steuerung + Binärblöcke)
///  - chat:    Textnachrichten
/// Der Host erstellt Angebot und Kanäle, der Viewer antwortet.
/// Ob direkt (P2P) oder über TURN verbunden wird, entscheidet ICE automatisch.
class PeerLink {
  PeerLink({required this.iceServers, required this.sendSignal});

  final List<Map<String, dynamic>> iceServers;
  final void Function(Map<String, dynamic> data) sendSignal;

  final ValueNotifier<RTCPeerConnectionState> state =
      ValueNotifier(RTCPeerConnectionState.RTCPeerConnectionStateNew);
  void Function(MediaStream stream)? onRemoteStream;
  void Function(String label, String text)? onText;
  void Function(String label, Uint8List data)? onBinary;
  void Function(String label)? onChannelOpen;

  RTCPeerConnection? _pc;
  Future<void>? _creating;
  final Map<String, RTCDataChannel> _channels = {};
  final List<RTCIceCandidate> _pending = [];
  bool _remoteSet = false;
  bool _disposed = false;

  Future<void> _create() async {
    final pc = await createPeerConnection({
      'iceServers': iceServers,
      'sdpSemantics': 'unified-plan',
    });
    _pc = pc;
    pc.onIceCandidate = (RTCIceCandidate c) {
      if (c.candidate != null) sendSignal({'candidate': c.toMap()});
    };
    pc.onConnectionState = (RTCPeerConnectionState s) {
      state.value = s;
    };
    pc.onTrack = (RTCTrackEvent e) {
      if (e.streams.isNotEmpty) onRemoteStream?.call(e.streams.first);
    };
    pc.onDataChannel = _attach;
  }

  void _attach(RTCDataChannel ch) {
    final label = ch.label;
    if (label == null) return;
    _channels[label] = ch;
    ch.onMessage = (RTCDataChannelMessage m) {
      if (m.isBinary) {
        onBinary?.call(label, m.binary);
      } else {
        onText?.call(label, m.text);
      }
    };
    ch.onDataChannelState = (RTCDataChannelState s) {
      if (s == RTCDataChannelState.RTCDataChannelOpen) onChannelOpen?.call(label);
    };
    if (ch.state == RTCDataChannelState.RTCDataChannelOpen) onChannelOpen?.call(label);
  }

  /// Host: Bildschirm-Stream hinzufügen, Datenkanäle anlegen, Angebot senden.
  Future<void> startOffer(MediaStream? stream) async {
    await (_creating ??= _create());
    final pc = _pc!;
    if (stream != null) {
      for (final track in stream.getTracks()) {
        await pc.addTrack(track, stream);
      }
    }
    for (final label in const ['control', 'files', 'chat']) {
      final ch = await pc.createDataChannel(label, RTCDataChannelInit()..ordered = true);
      _attach(ch);
    }
    final offer = await pc.createOffer();
    await pc.setLocalDescription(offer);
    sendSignal({'type': offer.type, 'sdp': offer.sdp});
  }

  /// Verarbeitet Angebot, Antwort und ICE-Kandidaten des Gegenübers.
  Future<void> handleSignal(Map<String, dynamic> data) async {
    if (_disposed) return;
    await (_creating ??= _create());
    final pc = _pc;
    if (pc == null) return;
    final sdp = data['sdp'];
    final type = data['type'];
    if (sdp is String && type is String) {
      await pc.setRemoteDescription(RTCSessionDescription(sdp, type));
      _remoteSet = true;
      for (final c in _pending) {
        await pc.addCandidate(c);
      }
      _pending.clear();
      if (type == 'offer') {
        final answer = await pc.createAnswer();
        await pc.setLocalDescription(answer);
        sendSignal({'type': answer.type, 'sdp': answer.sdp});
      }
    } else if (data['candidate'] is Map) {
      final c = data['candidate'] as Map;
      final cand = RTCIceCandidate(
        c['candidate'] as String?,
        c['sdpMid'] as String?,
        c['sdpMLineIndex'] as int?,
      );
      if (_remoteSet) {
        await pc.addCandidate(cand);
      } else {
        _pending.add(cand);
      }
    }
  }

  bool isOpen(String label) => _channels[label]?.state == RTCDataChannelState.RTCDataChannelOpen;

  bool sendText(String label, String text) {
    if (!isOpen(label)) return false;
    _channels[label]!.send(RTCDataChannelMessage(text));
    return true;
  }

  bool sendBinary(String label, Uint8List data) {
    if (!isOpen(label)) return false;
    _channels[label]!.send(RTCDataChannelMessage.fromBinary(data));
    return true;
  }

  int bufferedAmount(String label) => _channels[label]?.bufferedAmount ?? 0;

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    for (final ch in _channels.values) {
      try {
        await ch.close();
      } catch (_) {}
    }
    _channels.clear();
    try {
      await _pc?.close();
    } catch (_) {}
    try {
      await _pc?.dispose();
    } catch (_) {}
    _pc = null;
  }
}
