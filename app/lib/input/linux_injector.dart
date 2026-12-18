import 'dart:io';

import 'input_injector.dart';

/// Eingabe-Injektion unter Linux über xdotool (nur X11, kein Wayland).
/// Aufrufe erfolgen ohne Shell (Argumentliste), Mausbewegungen werden zusammengefasst.
class LinuxInjector implements InputInjector {
  int _w = 0;
  int _h = 0;
  Future<void> _queue = Future<void>.value();
  (double, double)? _pendingMove;
  bool _moveScheduled = false;
  final Set<String> _downKeys = {};
  final Set<int> _downButtons = {};

  static const Map<String, String> _keysyms = {
    'Enter': 'Return', 'Backspace': 'BackSpace', 'Tab': 'Tab', 'Escape': 'Escape', 'Space': 'space',
    'ArrowLeft': 'Left', 'ArrowUp': 'Up', 'ArrowRight': 'Right', 'ArrowDown': 'Down',
    'Delete': 'Delete', 'Insert': 'Insert', 'Home': 'Home', 'End': 'End',
    'PageUp': 'Prior', 'PageDown': 'Next',
    'Shift': 'Shift_L', 'Control': 'Control_L', 'Alt': 'Alt_L', 'Meta': 'Super_L', 'CapsLock': 'Caps_Lock',
    'F1': 'F1', 'F2': 'F2', 'F3': 'F3', 'F4': 'F4', 'F5': 'F5', 'F6': 'F6',
    'F7': 'F7', 'F8': 'F8', 'F9': 'F9', 'F10': 'F10', 'F11': 'F11', 'F12': 'F12',
  };

  static const List<int> _buttonMap = [1, 3, 2]; // links, rechts, Mitte -> X11-Tasten

  @override
  Future<String?> unavailableReason() async {
    if ((Platform.environment['XDG_SESSION_TYPE'] ?? '').toLowerCase() == 'wayland') {
      return 'Unter Wayland ist keine Fernsteuerung per xdotool möglich. Bitte eine X11-Sitzung verwenden.';
    }
    try {
      final r = await Process.run('xdotool', ['getdisplaygeometry']);
      if (r.exitCode != 0) return 'xdotool meldet einen Fehler (läuft ein X11-Server?).';
      _parseGeometry(r.stdout.toString());
    } on ProcessException {
      return 'xdotool ist nicht installiert (z. B. "sudo apt install xdotool").';
    }
    return null;
  }

  void _parseGeometry(String out) {
    final parts = out.trim().split(RegExp(r'\s+'));
    if (parts.length == 2) {
      _w = int.tryParse(parts[0]) ?? _w;
      _h = int.tryParse(parts[1]) ?? _h;
    }
  }

  Future<void> _ensureGeometry() async {
    if (_w > 0 && _h > 0) return;
    try {
      final r = await Process.run('xdotool', ['getdisplaygeometry']);
      if (r.exitCode == 0) _parseGeometry(r.stdout.toString());
    } catch (_) {}
  }

  Future<void> _exec(List<String> args) async {
    try {
      await Process.run('xdotool', args);
    } catch (_) {}
  }

  void _enqueue(Future<void> Function() job) {
    _queue = _queue.then((_) => job());
  }

  int _px(double n, int size) => (n.clamp(0.0, 1.0) * (size - 1)).round();

  @override
  Future<void> mouseMove(double nx, double ny) async {
    _pendingMove = (nx, ny);
    if (_moveScheduled) return;
    _moveScheduled = true;
    _enqueue(() async {
      _moveScheduled = false;
      final p = _pendingMove;
      _pendingMove = null;
      if (p == null) return;
      await _ensureGeometry();
      if (_w == 0) return;
      await _exec(['mousemove', '${_px(p.$1, _w)}', '${_px(p.$2, _h)}']);
    });
  }

  @override
  Future<void> mouseButton(int button, bool down, double nx, double ny) async {
    if (button < 0 || button > 2) return;
    final b = _buttonMap[button];
    if (down) {
      _downButtons.add(button);
    } else {
      _downButtons.remove(button);
    }
    _enqueue(() async {
      await _ensureGeometry();
      if (_w == 0) return;
      await _exec(['mousemove', '${_px(nx, _w)}', '${_px(ny, _h)}', down ? 'mousedown' : 'mouseup', '$b']);
    });
  }

  @override
  Future<void> wheel(double dx, double dy) async {
    void click(int btn, double amount) {
      final n = (amount.abs() / 50).ceil().clamp(1, 10).toInt();
      _enqueue(() => _exec(['click', '--repeat', '$n', '$btn']));
    }

    if (dy != 0) click(dy > 0 ? 5 : 4, dy);
    if (dx != 0) click(dx > 0 ? 7 : 6, dx);
  }

  @override
  Future<void> key(String name, bool down, String? char) async {
    String? sym = _keysyms[name];
    if (sym == null && name.length == 1 && RegExp(r'^[a-z0-9]$').hasMatch(name)) sym = name;
    if (sym != null) {
      if (down) {
        _downKeys.add(sym);
      } else {
        _downKeys.remove(sym);
      }
      _enqueue(() => _exec([down ? 'keydown' : 'keyup', sym!]));
      return;
    }
    // Satz- und Sonderzeichen: auf dem Zielsystem tippen (nur beim Drücken)
    final text = (char != null && char.isNotEmpty) ? char : (name.length == 1 ? name : null);
    if (text == null || !down) return;
    _enqueue(() => _exec(['type', '--clearmodifiers', '--delay', '0', '--', text]));
  }

  @override
  Future<void> releaseAll() async {
    for (final k in _downKeys.toList()) {
      _enqueue(() => _exec(['keyup', k]));
    }
    _downKeys.clear();
    for (final b in _downButtons.toList()) {
      _enqueue(() => _exec(['mouseup', '${_buttonMap[b]}']));
    }
    _downButtons.clear();
    await _queue;
  }
}
