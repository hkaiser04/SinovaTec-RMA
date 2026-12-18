import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// Lokales Protokoll aller Zugriffe (angenommen, abgelehnt, fehlgeschlagen, beendet).
/// Liegt nur auf dem freigegebenen Gerät; der Besitzer kann es in der App einsehen.
class AuditLog {
  AuditLog._();
  static final AuditLog instance = AuditLog._();

  static const int _maxBytes = 512 * 1024;

  Future<File> _file() async {
    final dir = await getApplicationSupportDirectory();
    await dir.create(recursive: true);
    return File('${dir.path}${Platform.pathSeparator}audit.log');
  }

  Future<void> add(String event, {String? name, String? peerId, String? detail}) async {
    try {
      final f = await _file();
      if (await f.exists() && await f.length() > _maxBytes) {
        await f.rename('${f.path}.1');
      }
      final line = jsonEncode({
        'time': DateTime.now().toIso8601String(),
        'event': event,
        if (name != null) 'name': name,
        if (peerId != null) 'peer': peerId,
        if (detail != null) 'detail': detail,
      });
      await f.writeAsString('$line\n', mode: FileMode.append, flush: true);
    } catch (_) {
      // Protokollfehler dürfen nie eine Sitzung verhindern oder beenden.
    }
  }

  /// Letzte [limit] Einträge, neueste zuerst.
  Future<List<Map<String, dynamic>>> recent({int limit = 100}) async {
    try {
      final f = await _file();
      if (!await f.exists()) return [];
      final lines = await f.readAsLines();
      final out = <Map<String, dynamic>>[];
      for (final l in lines.reversed) {
        if (out.length >= limit) break;
        try {
          out.add(Map<String, dynamic>.from(jsonDecode(l) as Map));
        } catch (_) {}
      }
      return out;
    } catch (_) {
      return [];
    }
  }
}
