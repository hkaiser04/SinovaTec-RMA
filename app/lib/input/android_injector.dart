import 'dart:math';

import 'android_bridge.dart';
import 'input_injector.dart';

/// Android kennt keine Maus: Eingaben werden als Gesten über den Bedienungshilfe-Dienst
/// ausgeführt. Linksklick = Tippen / Ziehen, Rechtsklick = Zurück, Mausrad = Wischen,
/// Esc = Zurück, Pos1 = Startbildschirm, F3 = Übersicht, Text wird an das fokussierte Feld angehängt.
class AndroidInjector implements InputInjector {
  bool _down = false;
  double _sx = 0, _sy = 0, _lx = 0, _ly = 0;
  DateTime _downAt = DateTime.now();

  @override
  Future<String?> unavailableReason() async {
    if (!await AndroidBridge.isAccessibilityEnabled()) {
      // Verwaltetes Gerät: Dienst selbst einschalten, wenn die Berechtigung dafür vorliegt.
      try {
        if (await AndroidBridge.tryEnableAccessibility()) {
          await Future<void>.delayed(const Duration(seconds: 1));
          if (await AndroidBridge.isAccessibilityEnabled()) return null;
        }
      } catch (_) {}
      return 'Der Bedienungshilfe-Dienst "Fernwartung" ist nicht aktiviert.';
    }
    return null;
  }

  @override
  Future<void> mouseMove(double nx, double ny) async {
    if (_down) {
      _lx = nx;
      _ly = ny;
    }
  }

  @override
  Future<void> mouseButton(int button, bool down, double nx, double ny) async {
    if (button == 1) {
      if (down) await AndroidBridge.globalAction('back');
      return;
    }
    if (button != 0) return;
    if (down) {
      _down = true;
      _sx = _lx = nx;
      _sy = _ly = ny;
      _downAt = DateTime.now();
      return;
    }
    if (!_down) return;
    _down = false;
    final ex = nx, ey = ny;
    final (w, h) = await AndroidBridge.displaySize();
    final held = DateTime.now().difference(_downAt).inMilliseconds;
    final dist = sqrt(pow((ex - _sx) * w, 2) + pow((ey - _sy) * h, 2));
    if (dist < 24) {
      if (held > 500) {
        await AndroidBridge.longPress(_sx * w, _sy * h);
      } else {
        await AndroidBridge.tap(_sx * w, _sy * h);
      }
    } else {
      await AndroidBridge.swipe(_sx * w, _sy * h, ex * w, ey * h, held.clamp(120, 1500).toInt());
    }
  }

  @override
  Future<void> wheel(double dx, double dy) async {
    if (dy == 0) return;
    final (w, h) = await AndroidBridge.displaySize();
    // Inhalt nach unten scrollen = nach oben wischen
    final from = dy > 0 ? 0.7 : 0.3;
    final to = dy > 0 ? 0.3 : 0.7;
    await AndroidBridge.swipe(w / 2, h * from, w / 2, h * to, 250);
  }

  @override
  Future<void> key(String name, bool down, String? char) async {
    if (!down) return;
    switch (name) {
      case 'Escape':
        await AndroidBridge.globalAction('back');
      case 'Home':
        await AndroidBridge.globalAction('home');
      case 'F3':
        await AndroidBridge.globalAction('recents');
      case 'Backspace':
        await AndroidBridge.backspace();
      case 'Enter':
        await AndroidBridge.typeText('\n');
      case 'Space':
        await AndroidBridge.typeText(' ');
      default:
        final text = (char != null && char.isNotEmpty) ? char : (name.length == 1 ? name : null);
        if (text != null) await AndroidBridge.typeText(text);
    }
  }

  @override
  Future<void> releaseAll() async {
    _down = false;
  }
}
