import 'dart:io';

import 'package:flutter/material.dart';

import '../models.dart';
import '../services/audit_log.dart';
import '../services/unattended.dart';

/// Einrichtung des Dauerzugriffs. Diese Seite gibt es nur am Gerät selbst: Der Dauerzugriff
/// lässt sich ausschließlich hier ein-, aus- oder umstellen, nie aus der Ferne.
class UnattendedScreen extends StatefulWidget {
  const UnattendedScreen({super.key, required this.service});
  final UnattendedService service;

  @override
  State<UnattendedScreen> createState() => _UnattendedScreenState();
}

class _UnattendedScreenState extends State<UnattendedScreen> {
  UnattendedConfig? _cfg;
  List<Map<String, dynamic>> _log = [];
  final _password = TextEditingController();
  bool _busy = false;
  String? _passwordError;
  bool changed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final cfg = await widget.service.load();
    final log = await AuditLog.instance.recent(limit: 50);
    if (mounted) {
      setState(() {
        _cfg = cfg;
        _log = log;
      });
    }
  }

  Future<void> _save() async {
    await widget.service.save(_cfg!);
    changed = true;
    if (mounted) setState(() {});
  }

  Future<void> _toggle(bool on) async {
    final cfg = _cfg!;
    if (on && !cfg.hasPassword && !cfg.hasKeys) {
      _snack('Lege zuerst ein Passwort fest oder koppele einen Techniker (bei einer normalen Sitzung).');
      return;
    }
    if (on) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          icon: const Icon(Icons.warning_amber_rounded, size: 32),
          title: const Text('Dauerzugriff einschalten?'),
          content: const Text(
            'Wer das Passwort oder einen gekoppelten Schlüssel hat, kann sich danach OHNE deine '
            'Bestätigung mit diesem Gerät verbinden, auch wenn du nicht davor sitzt.\n\n'
            'Während einer Sitzung wird immer ein roter Hinweis angezeigt, und alle Zugriffe '
            'werden hier protokolliert. Du kannst den Dauerzugriff jederzeit ausschalten oder widerrufen.',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Abbrechen')),
            FilledButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('Einschalten')),
          ],
        ),
      );
      if (ok != true) return;
    }
    cfg.enabled = on;
    await _save();
  }

  Future<void> _setPassword() async {
    setState(() {
      _busy = true;
      _passwordError = null;
    });
    final err = await widget.service.setPassword(_cfg!, _password.text);
    changed = true;
    if (!mounted) return;
    setState(() {
      _busy = false;
      _passwordError = err;
      if (err == null) _password.clear();
    });
    if (err == null) _snack('Passwort gespeichert.');
  }

  Future<void> _revokeAll() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Alles widerrufen?'),
        content: const Text(
          'Der Dauerzugriff wird ausgeschaltet, das Passwort und alle gekoppelten Techniker werden gelöscht '
          'und die dauerhafte Geräte-ID wird verworfen.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Abbrechen')),
          FilledButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('Widerrufen')),
        ],
      ),
    );
    if (ok != true) return;
    await widget.service.revokeAll(_cfg!);
    await AuditLog.instance.add('dauerzugriff-widerrufen');
    changed = true;
    await _load();
  }

  void _snack(String text) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  @override
  Widget build(BuildContext context) {
    final cfg = _cfg;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.of(context).pop(changed);
      },
      child: Scaffold(
        appBar: AppBar(title: const Text('Dauerzugriff')),
        body: cfg == null
            ? const Center(child: CircularProgressIndicator())
            : Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 620),
                  child: ListView(
                    padding: const EdgeInsets.all(16),
                    children: [
                      _intro(context),
                      SwitchListTile(
                        title: const Text('Dauerzugriff aktiv'),
                        subtitle: Text(cfg.usable
                            ? 'Dieses Gerät ist unter seiner festen ID erreichbar.'
                            : 'Ausgeschaltet oder noch keine Anmeldemethode eingerichtet.'),
                        value: cfg.enabled,
                        onChanged: _toggle,
                      ),
                      const Divider(),
                      _passwordSection(context, cfg),
                      const Divider(),
                      _rightsSection(context, cfg),
                      const Divider(),
                      _keysSection(context, cfg),
                      const Divider(),
                      _logSection(context),
                      const SizedBox(height: 16),
                      OutlinedButton.icon(
                        onPressed: _revokeAll,
                        icon: const Icon(Icons.delete_forever_outlined),
                        label: const Text('Alles widerrufen und löschen'),
                      ),
                    ],
                  ),
                ),
              ),
      ),
    );
  }

  Widget _intro(BuildContext context) {
    final buffer = StringBuffer(
      'Mit Dauerzugriff kann sich ein Techniker auch dann verbinden, wenn du nicht am Gerät sitzt. '
      'Er braucht dafür das Passwort oder einen gekoppelten Schlüssel. '
      'Bei jeder Sitzung erscheint auf diesem Gerät ein roter Hinweis mit „Sitzung beenden“.',
    );
    if (Platform.isAndroid) {
      buffer.write(
        '\n\nAndroid-Grenze: Für die Bildschirmaufnahme verlangt Android bei jeder Sitzung eine '
        'Bestätigung am Gerät. Der Dauerzugriff funktioniert hier nur, wenn jemand diese Abfrage bestätigt.',
      );
    }
    return Card(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: Padding(padding: const EdgeInsets.all(12), child: Text(buffer.toString())),
    );
  }

  Widget _passwordSection(BuildContext context, UnattendedConfig cfg) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Passwort', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 4),
        Text(cfg.hasPassword ? 'Ein Passwort ist festgelegt (gespeichert wird nur eine Ableitung).' : 'Noch kein Passwort.'),
        const SizedBox(height: 8),
        TextField(
          controller: _password,
          obscureText: true,
          decoration: InputDecoration(
            labelText: cfg.hasPassword ? 'Neues Passwort' : 'Passwort festlegen',
            helperText: 'Mindestens ${UnattendedService.minPasswordLength} Zeichen, lang und nur hierfür verwendet',
            errorText: _passwordError,
            border: const OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 8),
        Row(children: [
          FilledButton(
            onPressed: _busy ? null : _setPassword,
            child: _busy
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Text('Speichern'),
          ),
          const SizedBox(width: 8),
          if (cfg.hasPassword)
            TextButton(
              onPressed: () async {
                await widget.service.clearPassword(cfg);
                changed = true;
                if (mounted) setState(() {});
              },
              child: const Text('Passwort entfernen'),
            ),
        ]),
      ],
    );
  }

  Widget _rightsSection(BuildContext context, UnattendedConfig cfg) {
    Widget tile(String title, bool value, ValueChanged<bool> onChanged, {String? subtitle, bool enabled = true}) =>
        CheckboxListTile(
          dense: true,
          controlAffinity: ListTileControlAffinity.leading,
          title: Text(title),
          subtitle: subtitle == null ? null : Text(subtitle),
          value: value,
          onChanged: enabled ? (v) => onChanged(v ?? false) : null,
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Rechte im Dauerzugriff', style: Theme.of(context).textTheme.titleMedium),
        tile('Bildschirm ansehen', true, (_) {}, enabled: false),
        tile('Fernsteuerung (Maus & Tastatur)', cfg.caps.control, (v) {
          cfg.caps = Caps(control: v, files: cfg.caps.files, chat: cfg.caps.chat);
          _save();
        }),
        tile('Dateien übertragen', cfg.caps.files, (v) {
          cfg.caps = Caps(control: cfg.caps.control, files: v, chat: cfg.caps.chat);
          if (!v) cfg.autoAcceptFiles = false;
          _save();
        }),
        tile(
          'Dateien ohne Rückfrage annehmen',
          cfg.autoAcceptFiles && cfg.caps.files,
          (v) {
            cfg.autoAcceptFiles = v;
            _save();
          },
          subtitle: 'Sonst muss jede Datei am Gerät bestätigt werden. Ohne Anwesenheit würde sie abgelehnt.',
          enabled: cfg.caps.files,
        ),
        tile('Chat', cfg.caps.chat, (v) {
          cfg.caps = Caps(control: cfg.caps.control, files: cfg.caps.files, chat: v);
          _save();
        }),
      ],
    );
  }

  Widget _keysSection(BuildContext context, UnattendedConfig cfg) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Gekoppelte Techniker (Schlüssel)', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 4),
        const Text(
          'Kopplung: Lass den Techniker eine normale Sitzung starten (mit PIN). Im Zustimmungsdialog erscheint dann die '
          'Option „Für Dauerzugriff koppeln“ mit dem Schlüssel-Fingerabdruck, den dir der Techniker nennen muss.',
        ),
        if (cfg.keys.isEmpty)
          const Padding(padding: EdgeInsets.symmetric(vertical: 8), child: Text('Noch niemand gekoppelt.')),
        for (final k in cfg.keys)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.vpn_key_outlined),
            title: Text(k.name.isEmpty ? 'Unbenannt' : k.name),
            subtitle: Text('Fingerabdruck ${k.fingerprint}\nGekoppelt am ${_date(k.added)}'),
            isThreeLine: true,
            trailing: IconButton(
              tooltip: 'Kopplung entfernen',
              icon: const Icon(Icons.delete_outline),
              onPressed: () async {
                await widget.service.removeKey(cfg, k.pub);
                await AuditLog.instance.add('kopplung-entfernt', name: k.name, detail: k.fingerprint);
                changed = true;
                if (mounted) setState(() {});
              },
            ),
          ),
      ],
    );
  }

  Widget _logSection(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(children: [
          Expanded(child: Text('Zugriffsprotokoll', style: Theme.of(context).textTheme.titleMedium)),
          IconButton(tooltip: 'Aktualisieren', icon: const Icon(Icons.refresh), onPressed: _load),
        ]),
        if (_log.isEmpty) const Text('Noch keine Einträge.'),
        for (final e in _log)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Text(
              '${_time(e['time'])}  ${e['event']}'
              '${e['name'] != null ? ' · ${e['name']}' : ''}'
              '${e['detail'] != null ? ' (${e['detail']})' : ''}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
      ],
    );
  }

  String _date(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    return '${d.day.toString().padLeft(2, '0')}.${d.month.toString().padLeft(2, '0')}.${d.year}';
  }

  String _time(Object? iso) {
    final d = DateTime.tryParse('$iso');
    if (d == null) return '';
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(d.day)}.${two(d.month)}. ${two(d.hour)}:${two(d.minute)}';
  }
}
