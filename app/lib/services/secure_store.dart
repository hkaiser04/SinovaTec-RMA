import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';

/// Ablage für Geheimnisse (Geräte-Geheimnis, Passwort-Verifier, private Schlüssel).
/// Bevorzugt den Schlüsselbund des Betriebssystems. Unter Linux gibt es für den Dienst-Agenten
/// oft keinen entsperrten Schlüsselbund; dann wird eine Datei nur für den Benutzer (chmod 600) genutzt.
class SecureStore {
  SecureStore._();
  static final SecureStore instance = SecureStore._();

  final FlutterSecureStorage _secure = const FlutterSecureStorage();
  bool _fileFallback = false;

  /// true, wenn Geheimnisse in einer Datei statt im Schlüsselbund liegen (nur Linux).
  bool get usesFileFallback => _fileFallback;

  Future<File> _file() async {
    final dir = await getApplicationSupportDirectory();
    await dir.create(recursive: true);
    return File('${dir.path}${Platform.pathSeparator}secrets.json');
  }

  Future<Map<String, dynamic>> _readFile() async {
    try {
      final f = await _file();
      if (!await f.exists()) return {};
      final d = jsonDecode(await f.readAsString());
      return d is Map ? Map<String, dynamic>.from(d) : {};
    } catch (_) {
      return {};
    }
  }

  Future<String?> read(String key) async {
    if (!_fileFallback) {
      try {
        return await _secure.read(key: key);
      } catch (_) {
        if (!Platform.isLinux) rethrow;
        _fileFallback = true;
      }
    }
    return (await _readFile())[key] as String?;
  }

  Future<void> write(String key, String value) async {
    if (!_fileFallback) {
      try {
        await _secure.write(key: key, value: value);
        return;
      } catch (_) {
        if (!Platform.isLinux) rethrow;
        _fileFallback = true;
      }
    }
    final data = await _readFile();
    data[key] = value;
    final f = await _file();
    await f.writeAsString(jsonEncode(data), flush: true);
    try {
      await Process.run('chmod', ['600', f.path]);
    } catch (_) {}
  }

  Future<void> delete(String key) async {
    if (!_fileFallback) {
      try {
        await _secure.delete(key: key);
        return;
      } catch (_) {
        if (!Platform.isLinux) rethrow;
        _fileFallback = true;
      }
    }
    final data = await _readFile();
    data.remove(key);
    final f = await _file();
    await f.writeAsString(jsonEncode(data), flush: true);
  }
}
