/// Berechtigungen, die der Besitzer des freigegebenen Geräts pro Sitzung erteilt.
/// Bildschirm ansehen ist immer enthalten, alles andere ist einzeln wählbar.
class Caps {
  const Caps({this.control = false, this.files = false, this.chat = false});

  final bool control;
  final bool files;
  final bool chat;

  Map<String, dynamic> toJson() => {'control': control, 'files': files, 'chat': chat};

  factory Caps.fromJson(Object? json) {
    final m = json is Map ? json : const {};
    return Caps(control: m['control'] == true, files: m['files'] == true, chat: m['chat'] == true);
  }
}

class ConnectRequest {
  const ConnectRequest({
    required this.from,
    required this.name,
    this.pub,
    this.fingerprint,
    this.unattended = false,
  });
  final String from;
  final String name;

  /// Öffentlicher Schlüssel des Technikers (base64url) und sein Fingerabdruck, falls mitgesendet.
  final String? pub;
  final String? fingerprint;

  /// true, wenn die Sitzung per Dauerzugriff (ohne Dialog) zustande kam.
  final bool unattended;
}

/// Ergebnis des Einwilligungsdialogs.
class ConsentResult {
  const ConsentResult(this.caps, {this.pair = false});
  final Caps caps;

  /// Techniker-Schlüssel für künftigen Dauerzugriff koppeln.
  final bool pair;
}

class ChatLine {
  ChatLine({required this.mine, required this.text}) : time = DateTime.now();
  final bool mine;
  final String text;
  final DateTime time;
}

/// "123456789" -> "123 456 789"
String formatId(String id) =>
    id.length == 9 ? '${id.substring(0, 3)} ${id.substring(3, 6)} ${id.substring(6)}' : id;

String formatBytes(int bytes) {
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var v = bytes.toDouble();
  var i = 0;
  while (v >= 1024 && i < units.length - 1) {
    v /= 1024;
    i++;
  }
  return '${v.toStringAsFixed(i == 0 ? 0 : 1)} ${units[i]}';
}
