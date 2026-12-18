import 'dart:io';

import 'android_injector.dart';
import 'linux_injector.dart';
import 'windows_injector.dart';

/// Setzt Eingaben des Technikers auf dem freigegebenen Gerät um.
/// Koordinaten sind normalisiert (0..1) relativ zum übertragenen Bildschirm.
abstract class InputInjector {
  static InputInjector create() {
    if (Platform.isWindows) return WindowsInjector();
    if (Platform.isLinux) return LinuxInjector();
    if (Platform.isAndroid) return AndroidInjector();
    return UnsupportedInjector();
  }

  /// null = Fernsteuerung möglich, sonst eine Erklärung für den Nutzer.
  Future<String?> unavailableReason();

  Future<void> mouseMove(double nx, double ny);

  /// button: 0 = links, 1 = rechts, 2 = Mitte
  Future<void> mouseButton(int button, bool down, double nx, double ny);

  Future<void> wheel(double dx, double dy);

  /// name: W3C-Tastenname ("a", "Enter", "ArrowLeft", "F5" ...), char: tatsächlich getipptes Zeichen.
  Future<void> key(String name, bool down, String? char);

  /// Alle gedrückten Tasten/Maustasten loslassen (Sitzungsende).
  Future<void> releaseAll();
}

class UnsupportedInjector implements InputInjector {
  @override
  Future<String?> unavailableReason() async => 'Fernsteuerung wird auf dieser Plattform nicht unterstützt.';
  @override
  Future<void> mouseMove(double nx, double ny) async {}
  @override
  Future<void> mouseButton(int button, bool down, double nx, double ny) async {}
  @override
  Future<void> wheel(double dx, double dy) async {}
  @override
  Future<void> key(String name, bool down, String? char) async {}
  @override
  Future<void> releaseAll() async {}
}
