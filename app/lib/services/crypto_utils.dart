import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

/// Kryptografische Hilfen für den Dauerzugriff.
/// Passwort: PBKDF2-HMAC-SHA256, Antwort auf die Challenge: HMAC-SHA256 über (Host-ID, Viewer-ID, Nonce).
/// Schlüsselpaar: Ed25519-Signatur über dieselbe Nachricht (mit anderem Präfix).
class Crypto {
  static final Random _rng = Random.secure();

  static const int minIterations = 100000;
  static const int defaultIterations = 210000;
  static const int maxIterations = 1000000;

  static Uint8List randomBytes(int n) => Uint8List.fromList(List.generate(n, (_) => _rng.nextInt(256)));

  static String b64(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');

  static Uint8List unb64(String s) => Uint8List.fromList(base64Url.decode(base64.normalize(s)));

  static String randomB64(int bytes) => b64(randomBytes(bytes));

  /// Zeitkonstanter Vergleich.
  static bool constantTimeEquals(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }

  /// Leitet aus dem Passwort einen 256-Bit-Schlüssel ab.
  static Future<Uint8List> passwordKey(String password, List<int> salt, int iterations) async {
    final it = iterations.clamp(minIterations, maxIterations).toInt();
    final pbkdf2 = Pbkdf2(macAlgorithm: Hmac.sha256(), iterations: it, bits: 256);
    final key = await pbkdf2.deriveKeyFromPassword(password: password, nonce: salt);
    return Uint8List.fromList(await key.extractBytes());
  }

  static Future<Uint8List> hmac(List<int> key, String message) async {
    final mac = await Hmac.sha256().calculateMac(utf8.encode(message), secretKey: SecretKey(key));
    return Uint8List.fromList(mac.bytes);
  }

  static String passwordMessage(String hostId, String viewerId, String nonce) =>
      'fw-auth-v1|$hostId|$viewerId|$nonce';

  static String keyMessage(String hostId, String viewerId, String nonce) =>
      'fw-auth-key-v1|$hostId|$viewerId|$nonce';

  // ---------- Ed25519 ----------

  static final Ed25519 _ed = Ed25519();

  /// Neues Schlüsselpaar: Seed (privat) und öffentlicher Schlüssel.
  static Future<({Uint8List seed, Uint8List pub})> newKeyPair() async {
    final seed = randomBytes(32);
    final kp = await _ed.newKeyPairFromSeed(seed);
    final pub = await kp.extractPublicKey();
    return (seed: seed, pub: Uint8List.fromList(pub.bytes));
  }

  static Future<Uint8List> sign(List<int> seed, String message) async {
    final kp = await _ed.newKeyPairFromSeed(seed);
    final sig = await _ed.sign(utf8.encode(message), keyPair: kp);
    return Uint8List.fromList(sig.bytes);
  }

  static Future<bool> verify(List<int> pub, String message, List<int> signature) async {
    if (pub.length != 32 || signature.length != 64) return false;
    try {
      return await _ed.verify(
        utf8.encode(message),
        signature: Signature(signature, publicKey: SimplePublicKey(pub, type: KeyPairType.ed25519)),
      );
    } catch (_) {
      return false;
    }
  }

  /// Anzeige-Fingerabdruck eines öffentlichen Schlüssels, z. B. "a1b2 c3d4 e5f6 7890 abcd".
  static Future<String> fingerprint(List<int> pub) async {
    final h = await Sha256().hash(pub);
    final hex = h.bytes.take(10).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return [for (var i = 0; i < hex.length; i += 4) hex.substring(i, i + 4)].join(' ');
  }
}
