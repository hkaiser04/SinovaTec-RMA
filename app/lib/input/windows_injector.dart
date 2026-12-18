import 'dart:ffi';

import 'package:ffi/ffi.dart';

import 'input_injector.dart';

typedef _SendInputNative = Uint32 Function(Uint32 count, Pointer<Uint32> inputs, Int32 size);
typedef _SendInputDart = int Function(int count, Pointer<Uint32> inputs, int size);

/// Eingabe-Injektion unter Windows über user32!SendInput (nur 64-Bit: INPUT = 40 Bytes).
/// Grenzen: Zugriff auf erhöhte Fenster (UAC), Sperrbildschirm und Anmeldebildschirm ist nur
/// mit einem Dienst/Treiber möglich und nicht Teil dieses Prototyps.
class WindowsInjector implements InputInjector {
  late final _SendInputDart _sendInput =
      DynamicLibrary.open('user32.dll').lookupFunction<_SendInputNative, _SendInputDart>('SendInput');

  static const int _inputBytes = 40;
  static const int _words = 10;

  static const int _move = 0x0001;
  static const int _wheel = 0x0800;
  static const int _hwheel = 0x1000;
  static const int _absolute = 0x8000;
  static const int _keyUp = 0x0002;
  static const int _unicode = 0x0004;
  static const int _extended = 0x0001;

  // Pro Taste: [down-flag, up-flag]
  static const List<List<int>> _buttonFlags = [
    [0x0002, 0x0004], // links
    [0x0008, 0x0010], // rechts
    [0x0020, 0x0040], // Mitte
  ];

  static const Set<int> _extendedVks = {0x25, 0x26, 0x27, 0x28, 0x2E, 0x2D, 0x24, 0x23, 0x21, 0x22, 0x5B};

  static final Map<String, int> _vk = _buildVkMap();

  static Map<String, int> _buildVkMap() {
    final m = <String, int>{
      'Enter': 0x0D, 'Backspace': 0x08, 'Tab': 0x09, 'Escape': 0x1B, 'Space': 0x20,
      'ArrowLeft': 0x25, 'ArrowUp': 0x26, 'ArrowRight': 0x27, 'ArrowDown': 0x28,
      'Delete': 0x2E, 'Insert': 0x2D, 'Home': 0x24, 'End': 0x23, 'PageUp': 0x21, 'PageDown': 0x22,
      'Shift': 0x10, 'Control': 0x11, 'Alt': 0x12, 'Meta': 0x5B, 'CapsLock': 0x14,
    };
    for (var i = 1; i <= 12; i++) {
      m['F$i'] = 0x6F + i;
    }
    return m;
  }

  final Set<int> _downVks = {};
  final Set<int> _downButtons = {};

  @override
  Future<String?> unavailableReason() async {
    if (sizeOf<IntPtr>() != 8) return 'Nur 64-Bit-Windows wird unterstützt.';
    return null;
  }

  List<int> _mouse(int flags, {int x = 0, int y = 0, int data = 0}) =>
      [0, 0, x, y, data & 0xFFFFFFFF, flags, 0, 0, 0, 0];

  List<int> _kbd(int vk, int scan, int flags) =>
      [1, 0, (vk & 0xFFFF) | ((scan & 0xFFFF) << 16), flags, 0, 0, 0, 0, 0, 0];

  void _send(List<List<int>> inputs) {
    final p = calloc<Uint32>(_words * inputs.length);
    try {
      for (var i = 0; i < inputs.length; i++) {
        for (var w = 0; w < _words; w++) {
          p[i * _words + w] = inputs[i][w];
        }
      }
      _sendInput(inputs.length, p, _inputBytes);
    } finally {
      calloc.free(p);
    }
  }

  int _abs(double n) => (n.clamp(0.0, 1.0) * 65535).round();

  @override
  Future<void> mouseMove(double nx, double ny) async {
    _send([_mouse(_move | _absolute, x: _abs(nx), y: _abs(ny))]);
  }

  @override
  Future<void> mouseButton(int button, bool down, double nx, double ny) async {
    if (button < 0 || button > 2) return;
    _send([
      _mouse(_move | _absolute, x: _abs(nx), y: _abs(ny)),
      _mouse(_buttonFlags[button][down ? 0 : 1]),
    ]);
    if (down) {
      _downButtons.add(button);
    } else {
      _downButtons.remove(button);
    }
  }

  @override
  Future<void> wheel(double dx, double dy) async {
    final v = (-dy * 1.2).round().clamp(-1200, 1200).toInt();
    final h = (dx * 1.2).round().clamp(-1200, 1200).toInt();
    if (v != 0) _send([_mouse(_wheel, data: v)]);
    if (h != 0) _send([_mouse(_hwheel, data: h)]);
  }

  @override
  Future<void> key(String name, bool down, String? char) async {
    int? vk = _vk[name];
    if (vk == null && name.length == 1) {
      final c = name.toUpperCase().codeUnitAt(0);
      if ((c >= 0x41 && c <= 0x5A) || (c >= 0x30 && c <= 0x39)) vk = c;
    }
    if (vk != null) {
      final flags = (down ? 0 : _keyUp) | (_extendedVks.contains(vk) ? _extended : 0);
      _send([_kbd(vk, 0, flags)]);
      if (down) {
        _downVks.add(vk);
      } else {
        _downVks.remove(vk);
      }
      return;
    }
    // Sonderzeichen ohne eigene virtuelle Taste: als Unicode tippen (nur beim Drücken)
    final text = (char != null && char.isNotEmpty) ? char : (name.length == 1 ? name : null);
    if (text == null || !down) return;
    for (final u in text.codeUnits) {
      _send([_kbd(0, u, _unicode), _kbd(0, u, _unicode | _keyUp)]);
    }
  }

  @override
  Future<void> releaseAll() async {
    for (final vk in _downVks.toList()) {
      _send([_kbd(vk, 0, _keyUp | (_extendedVks.contains(vk) ? _extended : 0))]);
    }
    _downVks.clear();
    for (final b in _downButtons.toList()) {
      _send([_mouse(_buttonFlags[b][1])]);
    }
    _downButtons.clear();
  }
}
