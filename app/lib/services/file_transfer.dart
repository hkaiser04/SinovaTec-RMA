import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';

import 'peer_link.dart';

enum TransferDir { incoming, outgoing }

enum TransferState { waiting, running, done, failed, rejected }

class TransferItem {
  TransferItem({required this.id, required this.name, required this.size, required this.dir});
  final String id;
  final String name;
  final int size;
  final TransferDir dir;
  TransferState state = TransferState.waiting;
  int done = 0;
  String? savedPath;
}

/// Dateiübertragung über den Datenkanal "files" – in beide Richtungen.
/// Jede eingehende Datei muss vom Empfänger einzeln bestätigt werden.
class FileTransfer extends ChangeNotifier {
  FileTransfer({required this.link, required this.askAccept, required this.targetDir});

  final PeerLink link;
  final Future<bool> Function(String name, int size) askAccept;
  final Future<Directory> Function() targetDir;

  final List<TransferItem> items = [];

  static const int maxSize = 4 * 1024 * 1024 * 1024; // 4 GiB
  static const int _chunk = 16 * 1024;
  static const int _highWater = 1024 * 1024;

  final Map<String, Completer<bool>> _answers = {};
  TransferItem? _incoming;
  IOSink? _sink;
  File? _file;
  bool _asking = false;
  bool _disposed = false;

  static final Random _rng = Random.secure();
  static String _newId() => List.generate(12, (_) => _rng.nextInt(36).toRadixString(36)).join();

  /// Entfernt Pfadanteile und unzulässige Zeichen, damit nichts außerhalb des Zielordners landet.
  static String sanitizeName(String raw) {
    var n = raw.split(RegExp(r'[\\/]')).last;
    n = n.replaceAll(RegExp(r'[\x00-\x1f<>:"|?*]'), '_').trim();
    n = n.replaceAll(RegExp(r'^\.+'), '').replaceAll(RegExp(r'[. ]+$'), '');
    if (n.isEmpty) n = 'datei';
    if (n.length > 150) n = n.substring(n.length - 150);
    return n;
  }

  Future<File> _uniqueFile(Directory dir, String name) async {
    var f = File('${dir.path}${Platform.pathSeparator}$name');
    var i = 1;
    final dot = name.lastIndexOf('.');
    final base = dot > 0 ? name.substring(0, dot) : name;
    final ext = dot > 0 ? name.substring(dot) : '';
    while (await f.exists()) {
      f = File('${dir.path}${Platform.pathSeparator}$base ($i)$ext');
      i++;
    }
    return f;
  }

  // ---------- Senden ----------

  Future<void> sendFile(XFile file) async {
    final size = await file.length();
    final item = TransferItem(id: _newId(), name: file.name, size: size, dir: TransferDir.outgoing);
    items.add(item);
    notifyListeners();
    if (size > maxSize) {
      item.state = TransferState.failed;
      notifyListeners();
      return;
    }
    final answer = Completer<bool>();
    _answers[item.id] = answer;
    link.sendText('files', jsonEncode({'type': 'offer', 'id': item.id, 'name': file.name, 'size': size}));
    final ok = await answer.future.timeout(const Duration(seconds: 90), onTimeout: () => false);
    _answers.remove(item.id);
    if (!ok) {
      item.state = TransferState.rejected;
      notifyListeners();
      return;
    }
    item.state = TransferState.running;
    notifyListeners();
    try {
      await for (final data in file.openRead()) {
        for (var o = 0; o < data.length; o += _chunk) {
          if (_disposed || item.state != TransferState.running) return;
          while (link.bufferedAmount('files') > _highWater) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
            if (_disposed) return;
          }
          final end = min(o + _chunk, data.length);
          if (!link.sendBinary('files', Uint8List.fromList(data.sublist(o, end)))) {
            throw StateError('Kanal geschlossen');
          }
          item.done += end - o;
        }
        notifyListeners();
      }
      link.sendText('files', jsonEncode({'type': 'end', 'id': item.id}));
      item.state = TransferState.done;
    } catch (_) {
      link.sendText('files', jsonEncode({'type': 'cancel', 'id': item.id}));
      item.state = TransferState.failed;
    }
    notifyListeners();
  }

  // ---------- Empfangen ----------

  Future<void> handleText(String text) async {
    Map<String, dynamic> m;
    try {
      final d = jsonDecode(text);
      if (d is! Map) return;
      m = Map<String, dynamic>.from(d);
    } catch (_) {
      return;
    }
    final id = m['id'];
    if (id is! String || id.length > 64) return;
    switch (m['type']) {
      case 'offer':
        await _onOffer(id, m['name'], m['size']);
      case 'accept':
        _answers[id]?.complete(true);
      case 'reject':
        _answers[id]?.complete(false);
      case 'end':
        await _onEnd(id);
      case 'cancel':
        await _abortIncoming(id);
    }
  }

  Future<void> _onOffer(String id, Object? rawName, Object? rawSize) async {
    if (rawName is! String || rawSize is! int || rawSize < 0 || rawSize > maxSize) {
      link.sendText('files', jsonEncode({'type': 'reject', 'id': id}));
      return;
    }
    if (_incoming != null || _asking) {
      link.sendText('files', jsonEncode({'type': 'reject', 'id': id}));
      return;
    }
    final name = sanitizeName(rawName);
    _asking = true;
    final ok = await askAccept(name, rawSize);
    _asking = false;
    if (!ok || _disposed) {
      link.sendText('files', jsonEncode({'type': 'reject', 'id': id}));
      return;
    }
    try {
      final file = await _uniqueFile(await targetDir(), name);
      _file = file;
      _sink = file.openWrite();
      final item = TransferItem(id: id, name: name, size: rawSize, dir: TransferDir.incoming)
        ..state = TransferState.running
        ..savedPath = file.path;
      _incoming = item;
      items.add(item);
      notifyListeners();
      link.sendText('files', jsonEncode({'type': 'accept', 'id': id}));
    } catch (_) {
      link.sendText('files', jsonEncode({'type': 'reject', 'id': id}));
    }
  }

  void handleBinary(Uint8List data) {
    final item = _incoming;
    final sink = _sink;
    if (item == null || sink == null) return;
    item.done += data.length;
    if (item.done > item.size) {
      unawaited(_abortIncoming(item.id));
      return;
    }
    sink.add(data);
    notifyListeners();
  }

  Future<void> _onEnd(String id) async {
    final item = _incoming;
    if (item == null || item.id != id) return;
    await _sink?.flush();
    await _sink?.close();
    item.state = item.done == item.size ? TransferState.done : TransferState.failed;
    if (item.state == TransferState.failed) await _deletePartial();
    _incoming = null;
    _sink = null;
    _file = null;
    notifyListeners();
  }

  Future<void> _abortIncoming(String id) async {
    final item = _incoming;
    if (item == null || item.id != id) return;
    item.state = TransferState.failed;
    try {
      await _sink?.close();
    } catch (_) {}
    await _deletePartial();
    _incoming = null;
    _sink = null;
    _file = null;
    link.sendText('files', jsonEncode({'type': 'cancel', 'id': id}));
    notifyListeners();
  }

  Future<void> _deletePartial() async {
    try {
      await _file?.delete();
    } catch (_) {}
    _incoming?.savedPath = null;
  }

  /// Beim Sitzungsende: laufende Übertragungen abbrechen, Teildateien löschen.
  Future<void> abortAll() async {
    _disposed = true;
    for (final c in _answers.values) {
      if (!c.isCompleted) c.complete(false);
    }
    final item = _incoming;
    if (item != null) {
      item.state = TransferState.failed;
      try {
        await _sink?.close();
      } catch (_) {}
      await _deletePartial();
      _incoming = null;
    }
    for (final i in items) {
      if (i.state == TransferState.running || i.state == TransferState.waiting) {
        i.state = TransferState.failed;
      }
    }
  }
}
