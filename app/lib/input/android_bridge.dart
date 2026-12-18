import 'package:flutter/services.dart';

/// Brücke zu den nativen Android-Teilen (Vordergrunddienst, Bedienungshilfe-Dienst).
class AndroidBridge {
  static const MethodChannel _ch = MethodChannel('app.fernwartung/native');
  static bool _handlerSet = false;

  /// Wird aufgerufen, wenn der Nutzer in der Benachrichtigung "Beenden" tippt.
  static void Function()? onStopRequested;

  static void init() {
    if (_handlerSet) return;
    _handlerSet = true;
    _ch.setMethodCallHandler((call) async {
      if (call.method == 'stopRequested') onStopRequested?.call();
    });
  }

  static Future<void> startCaptureService() => _ch.invokeMethod<void>('startCaptureService');
  static Future<void> stopCaptureService() => _ch.invokeMethod<void>('stopCaptureService');

  static Future<bool> isAccessibilityEnabled() async =>
      (await _ch.invokeMethod<bool>('isAccessibilityEnabled')) ?? false;

  /// Verwaltete Geräte: schaltet den Dienst ohne Handgriff ein (braucht WRITE_SECURE_SETTINGS per adb/Device Owner).
  static Future<bool> tryEnableAccessibility() async =>
      (await _ch.invokeMethod<bool>('tryEnableAccessibility')) ?? false;

  static Future<void> openAccessibilitySettings() => _ch.invokeMethod<void>('openAccessibilitySettings');

  /// Echte Bildschirmgröße in Pixeln (Breite, Höhe) – ändert sich bei Drehung.
  static Future<(int, int)> displaySize() async {
    final l = await _ch.invokeMethod<List<dynamic>>('displaySize');
    return ((l![0] as num).toInt(), (l[1] as num).toInt());
  }

  static Future<void> tap(double x, double y) =>
      _ch.invokeMethod<void>('tap', {'x': x, 'y': y});

  static Future<void> longPress(double x, double y) =>
      _ch.invokeMethod<void>('longPress', {'x': x, 'y': y});

  static Future<void> swipe(double x1, double y1, double x2, double y2, int durationMs) =>
      _ch.invokeMethod<void>('swipe', {'x1': x1, 'y1': y1, 'x2': x2, 'y2': y2, 'duration': durationMs});

  /// "back", "home", "recents"
  static Future<void> globalAction(String name) => _ch.invokeMethod<void>('globalAction', {'name': name});

  static Future<void> typeText(String text) => _ch.invokeMethod<void>('typeText', {'text': text});

  static Future<void> backspace() => _ch.invokeMethod<void>('backspace');
}
