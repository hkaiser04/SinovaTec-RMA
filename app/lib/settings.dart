import 'package:shared_preferences/shared_preferences.dart';

class Settings {
  Settings(this._prefs);
  final SharedPreferences _prefs;

  static const defaultServer = 'wss://remote.example.org/ws';

  String get serverUrl => _prefs.getString('serverUrl') ?? defaultServer;
  set serverUrl(String v) => _prefs.setString('serverUrl', v.trim());

  /// Name, der dem Gegenüber in der Einwilligungsanfrage angezeigt wird.
  String get displayName => _prefs.getString('displayName') ?? '';
  set displayName(String v) => _prefs.setString('displayName', v.trim());
}
