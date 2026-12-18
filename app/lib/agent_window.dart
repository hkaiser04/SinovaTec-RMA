import 'dart:io';
import 'dart:ui' show Size;

import 'package:window_manager/window_manager.dart';

/// Fenster-Verhalten des Hintergrund-Agenten (Windows/Linux, gestartet mit `--agent`).
/// Der Agent läuft minimiert in der Taskleiste und versteckt sich NIE: Sobald eine Sitzung läuft,
/// kommt das Fenster in den Vordergrund und bleibt dort, bis die Sitzung endet.
class AgentWindow {
  AgentWindow._();

  static bool get supported => Platform.isWindows || Platform.isLinux;

  static Future<void> initMinimized() async {
    if (!supported) return;
    await windowManager.ensureInitialized();
    await windowManager.waitUntilReadyToShow(
      const WindowOptions(size: Size(560, 640), title: 'Fernwartung (Dauerzugriff)'),
      () async {
        await windowManager.show();
        await windowManager.minimize();
      },
    );
  }

  static Future<void> onSessionChanged(bool active) async {
    if (!supported) return;
    try {
      if (active) {
        await windowManager.restore();
        await windowManager.show();
        await windowManager.setAlwaysOnTop(true);
        await windowManager.focus();
      } else {
        await windowManager.setAlwaysOnTop(false);
        await windowManager.minimize();
      }
    } catch (_) {}
  }
}
