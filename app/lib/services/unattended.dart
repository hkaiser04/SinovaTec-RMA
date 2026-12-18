import 'dart:convert';

import '../models.dart';
import 'crypto_utils.dart';
import 'secure_store.dart';

/// Ein gekoppelter Techniker-Schlüssel (öffentlicher Ed25519-Schlüssel).
class PairedKey {
  PairedKey({required this.pub, required this.name, required this.fingerprint, required this.added});
  final String pub; // base64url
  final String name;
  final String fingerprint;
  final int added; // ms seit Epoche

  Map<String, dynamic> toJson() => {'pub': pub, 'name': name, 'fp': fingerprint, 'added': added};

  factory PairedKey.fromJson(Map<String, dynamic> j) => PairedKey(
        pub: j['pub'] as String,
        name: (j['name'] as String?) ?? '',
        fingerprint: (j['fp'] as String?) ?? '',
        added: (j['added'] as num?)?.toInt() ?? 0,
      );
}

/// Einstellungen für den Dauerzugriff auf diesem Gerät. Nur der Besitzer kann sie am Gerät ändern.
class UnattendedConfig {
  UnattendedConfig({
    this.enabled = false,
    this.caps = const Caps(control: true, files: true, chat: true),
    this.salt,
    this.iterations = Crypto.defaultIterations,
    this.verifier,
    this.autoAcceptFiles = false,
    List<PairedKey>? keys,
  }) : keys = keys ?? [];

  bool enabled;
  Caps caps;

  /// Eingehende Dateien im Dauerzugriff ohne Rückfrage in den Ordner "Fernwartung" speichern.
  /// Standard: aus (dann muss jede Datei am Gerät bestätigt werden).
  bool autoAcceptFiles;
  String? salt; // base64url
  int iterations;
  String? verifier; // base64url, PBKDF2-Ausgabe
  List<PairedKey> keys;

  bool get hasPassword => verifier != null && salt != null;
  bool get hasKeys => keys.isNotEmpty;

  /// Dauerzugriff ist nur nutzbar, wenn mindestens eine Anmeldemethode eingerichtet ist.
  bool get usable => enabled && (hasPassword || hasKeys);

  Map<String, dynamic> toJson() => {
        'enabled': enabled,
        'caps': caps.toJson(),
        'salt': salt,
        'iter': iterations,
        'verifier': verifier,
        'autoFiles': autoAcceptFiles,
        'keys': keys.map((k) => k.toJson()).toList(),
      };

  factory UnattendedConfig.fromJson(Map<String, dynamic> j) => UnattendedConfig(
        enabled: j['enabled'] == true,
        caps: Caps.fromJson(j['caps']),
        salt: j['salt'] as String?,
        iterations: (j['iter'] as num?)?.toInt() ?? Crypto.defaultIterations,
        verifier: j['verifier'] as String?,
        autoAcceptFiles: j['autoFiles'] == true,
        keys: [
          for (final k in (j['keys'] as List? ?? const []))
            if (k is Map) PairedKey.fromJson(Map<String, dynamic>.from(k)),
        ],
      );
}

class DeviceIdentity {
  DeviceIdentity({this.id, required this.secret});
  String? id;
  final String secret;
}

class AuthOutcome {
  const AuthOutcome.ok(this.method, {this.fingerprint, this.name}) : ok = true;
  const AuthOutcome.fail(this.method) : ok = false, fingerprint = null, name = null;
  final bool ok;
  final String method;
  final String? fingerprint;
  final String? name;
}

/// Hält Konfiguration, Geräte-Identität und die Prüf-/Antwortlogik für den Dauerzugriff.
class UnattendedService {
  UnattendedService([SecureStore? store]) : _store = store ?? SecureStore.instance;
  final SecureStore _store;

  static const _kConfig = 'unattended.config';
  static const _kIdentity = 'unattended.identity';
  static const _kViewerKey = 'viewer.key';
  static const minPasswordLength = 12;

  // ---------- Host: Konfiguration ----------

  Future<UnattendedConfig> load() async {
    try {
      final raw = await _store.read(_kConfig);
      if (raw == null) return UnattendedConfig();
      return UnattendedConfig.fromJson(Map<String, dynamic>.from(jsonDecode(raw) as Map));
    } catch (_) {
      return UnattendedConfig(); // beschädigt: sicherheitshalber ausgeschaltet
    }
  }

  Future<void> save(UnattendedConfig c) => _store.write(_kConfig, jsonEncode(c.toJson()));

  /// Setzt ein neues Passwort. Gibt eine Fehlermeldung zurück oder null bei Erfolg.
  Future<String?> setPassword(UnattendedConfig c, String password) async {
    if (password.length < minPasswordLength) {
      return 'Das Passwort braucht mindestens $minPasswordLength Zeichen.';
    }
    final salt = Crypto.randomBytes(16);
    final key = await Crypto.passwordKey(password, salt, Crypto.defaultIterations);
    c.salt = Crypto.b64(salt);
    c.iterations = Crypto.defaultIterations;
    c.verifier = Crypto.b64(key);
    await save(c);
    return null;
  }

  Future<void> clearPassword(UnattendedConfig c) async {
    c.salt = null;
    c.verifier = null;
    await save(c);
  }

  Future<void> pairKey(UnattendedConfig c, String pubB64, String name) async {
    if (c.keys.any((k) => k.pub == pubB64)) return;
    final fp = await Crypto.fingerprint(Crypto.unb64(pubB64));
    c.keys.add(PairedKey(pub: pubB64, name: name, fingerprint: fp, added: DateTime.now().millisecondsSinceEpoch));
    await save(c);
  }

  Future<void> removeKey(UnattendedConfig c, String pubB64) async {
    c.keys.removeWhere((k) => k.pub == pubB64);
    await save(c);
  }

  /// Widerruft alles: ausschalten, Passwort und alle Kopplungen löschen, Geräte-Identität verwerfen.
  Future<void> revokeAll(UnattendedConfig c) async {
    c.enabled = false;
    c.salt = null;
    c.verifier = null;
    c.keys.clear();
    await save(c);
    await _store.delete(_kIdentity);
  }

  // ---------- Host: dauerhafte Geräte-ID ----------

  /// Liefert die gespeicherte Identität oder erzeugt eine neue (Geheimnis zufällig, ID folgt vom Server).
  Future<DeviceIdentity> identity() async {
    try {
      final raw = await _store.read(_kIdentity);
      if (raw != null) {
        final m = jsonDecode(raw) as Map;
        final secret = m['secret'];
        if (secret is String && secret.length >= 32) {
          return DeviceIdentity(id: m['id'] as String?, secret: secret);
        }
      }
    } catch (_) {}
    final fresh = DeviceIdentity(secret: Crypto.randomB64(32));
    await saveIdentity(fresh);
    return fresh;
  }

  Future<void> saveIdentity(DeviceIdentity i) =>
      _store.write(_kIdentity, jsonEncode({'id': i.id, 'secret': i.secret}));

  // ---------- Host: Challenge prüfen ----------

  Map<String, dynamic> challenge(UnattendedConfig c, String nonce) => {
        'nonce': nonce,
        'methods': [if (c.hasPassword) 'password', if (c.hasKeys) 'key'],
        if (c.hasPassword) 'salt': c.salt,
        if (c.hasPassword) 'iter': c.iterations,
      };

  Future<AuthOutcome> verify({
    required UnattendedConfig config,
    required String hostId,
    required String viewerId,
    required String nonce,
    required Map<String, dynamic> response,
  }) async {
    final method = response['method'];
    try {
      if (method == 'password' && config.hasPassword) {
        final proof = response['proof'];
        if (proof is! String) return const AuthOutcome.fail('password');
        final expected = await Crypto.hmac(
          Crypto.unb64(config.verifier!),
          Crypto.passwordMessage(hostId, viewerId, nonce),
        );
        return Crypto.constantTimeEquals(expected, Crypto.unb64(proof))
            ? const AuthOutcome.ok('password')
            : const AuthOutcome.fail('password');
      }
      if (method == 'key' && config.hasKeys) {
        final pub = response['pub'];
        final sig = response['sig'];
        if (pub is! String || sig is! String) return const AuthOutcome.fail('key');
        PairedKey? known;
        for (final k in config.keys) {
          if (k.pub == pub) known = k;
        }
        if (known == null) return const AuthOutcome.fail('key');
        final ok = await Crypto.verify(
          Crypto.unb64(pub),
          Crypto.keyMessage(hostId, viewerId, nonce),
          Crypto.unb64(sig),
        );
        return ok
            ? AuthOutcome.ok('key', fingerprint: known.fingerprint, name: known.name)
            : const AuthOutcome.fail('key');
      }
    } catch (_) {}
    return AuthOutcome.fail(method is String ? method : 'unknown');
  }

  // ---------- Viewer: eigener Schlüssel und Antworten ----------

  Future<({List<int> seed, List<int> pub})> viewerKey() async {
    try {
      final raw = await _store.read(_kViewerKey);
      if (raw != null) {
        final m = jsonDecode(raw) as Map;
        return (seed: Crypto.unb64(m['seed'] as String), pub: Crypto.unb64(m['pub'] as String));
      }
    } catch (_) {}
    final kp = await Crypto.newKeyPair();
    await _store.write(_kViewerKey, jsonEncode({'seed': Crypto.b64(kp.seed), 'pub': Crypto.b64(kp.pub)}));
    return (seed: kp.seed, pub: kp.pub);
  }

  Future<String> viewerPubB64() async => Crypto.b64((await viewerKey()).pub);

  Future<String> viewerFingerprint() async => Crypto.fingerprint((await viewerKey()).pub);

  Future<Map<String, dynamic>> answerWithPassword({
    required String password,
    required String hostId,
    required String viewerId,
    required Map<String, dynamic> challenge,
  }) async {
    final nonce = challenge['nonce'] as String;
    final salt = Crypto.unb64(challenge['salt'] as String);
    final iter = (challenge['iter'] as num).toInt(); // wird in Crypto.passwordKey begrenzt
    final key = await Crypto.passwordKey(password, salt, iter);
    final proof = await Crypto.hmac(key, Crypto.passwordMessage(hostId, viewerId, nonce));
    return {'method': 'password', 'proof': Crypto.b64(proof)};
  }

  Future<Map<String, dynamic>> answerWithKey({
    required String hostId,
    required String viewerId,
    required Map<String, dynamic> challenge,
  }) async {
    final nonce = challenge['nonce'] as String;
    final k = await viewerKey();
    final sig = await Crypto.sign(k.seed, Crypto.keyMessage(hostId, viewerId, nonce));
    return {'method': 'key', 'pub': Crypto.b64(k.pub), 'sig': Crypto.b64(sig)};
  }
}
