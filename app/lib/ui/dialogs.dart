import 'dart:async';

import 'package:flutter/material.dart';

import '../models.dart';
import '../services/unattended.dart';
import '../settings.dart';

/// Einwilligungsdialog: ohne "Zulassen" fließt kein einziges Bild und kein Befehl.
/// Er schließt sich nach 60 Sekunden von selbst als "abgelehnt".
class ConsentDialog extends StatefulWidget {
  const ConsentDialog({super.key, required this.request, this.controlProblem, this.canPair = false});

  final ConnectRequest request;

  /// Zeigt die Option, den Schlüssel des Technikers für künftigen Dauerzugriff zu koppeln.
  final bool canPair;

  /// Wenn gesetzt, ist Fernsteuerung auf diesem Gerät nicht möglich (Begründung).
  final String? controlProblem;

  @override
  State<ConsentDialog> createState() => _ConsentDialogState();
}

class _ConsentDialogState extends State<ConsentDialog> {
  bool _control = false;
  bool _files = false;
  bool _chat = true;
  bool _pair = false;
  Timer? _timeout;

  @override
  void initState() {
    super.initState();
    _timeout = Timer(const Duration(seconds: 60), () {
      if (mounted) Navigator.of(context).pop<ConsentResult>(null);
    });
  }

  @override
  void dispose() {
    _timeout?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final r = widget.request;
    final controlBlocked = widget.controlProblem != null;
    return AlertDialog(
      icon: const Icon(Icons.shield_outlined, size: 32),
      title: const Text('Zugriff zulassen?'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('„${r.name}“ (ID ${formatId(r.from)}) möchte sich mit diesem Gerät verbinden.'),
            const SizedBox(height: 8),
            Text(
              'Lass nur Personen zu, die du kennst und die dich selbst kontaktiert haben. '
              'Du kannst die Sitzung jederzeit beenden.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            const CheckboxListTile(
              value: true,
              onChanged: null,
              title: Text('Bildschirm ansehen'),
              dense: true,
              controlAffinity: ListTileControlAffinity.leading,
            ),
            CheckboxListTile(
              value: _control && !controlBlocked,
              onChanged: controlBlocked ? null : (v) => setState(() => _control = v ?? false),
              title: const Text('Fernsteuerung (Maus & Tastatur)'),
              subtitle: controlBlocked ? Text(widget.controlProblem!) : null,
              dense: true,
              controlAffinity: ListTileControlAffinity.leading,
            ),
            CheckboxListTile(
              value: _files,
              onChanged: (v) => setState(() => _files = v ?? false),
              title: const Text('Dateien übertragen'),
              subtitle: const Text('Jede Datei muss einzeln bestätigt werden'),
              dense: true,
              controlAffinity: ListTileControlAffinity.leading,
            ),
            CheckboxListTile(
              value: _chat,
              onChanged: (v) => setState(() => _chat = v ?? false),
              title: const Text('Chat'),
              dense: true,
              controlAffinity: ListTileControlAffinity.leading,
            ),
            if (widget.canPair && r.fingerprint != null) ...[
              const Divider(),
              CheckboxListTile(
                value: _pair,
                onChanged: (v) => setState(() => _pair = v ?? false),
                title: const Text('Für Dauerzugriff koppeln'),
                subtitle: Text(
                  'Danach darf sich dieser Techniker auch ohne deine Anwesenheit anmelden, '
                  'mit den Rechten aus deinen Dauerzugriff-Einstellungen.\n'
                  'Schlüssel-Fingerabdruck: ${r.fingerprint}\n'
                  'Nur ankreuzen, wenn dir der Techniker denselben Fingerabdruck nennt.',
                ),
                dense: true,
                controlAffinity: ListTileControlAffinity.leading,
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop<ConsentResult>(null), child: const Text('Ablehnen')),
        FilledButton(
          onPressed: () => Navigator.of(context).pop<ConsentResult>(
            ConsentResult(
              Caps(control: _control && !controlBlocked, files: _files, chat: _chat),
              pair: _pair && widget.canPair,
            ),
          ),
          child: const Text('Zulassen'),
        ),
      ],
    );
  }
}

Future<bool> showFileOfferDialog(BuildContext context, String name, int size) async {
  final ok = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => AlertDialog(
      icon: const Icon(Icons.download_outlined, size: 32),
      title: const Text('Datei empfangen?'),
      content: Text('$name\n${formatBytes(size)}\n\nSie wird im Ordner „Fernwartung“ gespeichert.'),
      actions: [
        TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Ablehnen')),
        FilledButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('Annehmen')),
      ],
    ),
  );
  return ok ?? false;
}

Future<void> showSettingsDialog(BuildContext context, Settings settings, {UnattendedService? unattended}) {
  final server = TextEditingController(text: settings.serverUrl);
  final name = TextEditingController(text: settings.displayName);
  return showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Einstellungen'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: server,
            keyboardType: TextInputType.url,
            decoration: const InputDecoration(
              labelText: 'Server-Adresse',
              helperText: 'z. B. wss://remote.example.org/ws',
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: name,
            decoration: const InputDecoration(
              labelText: 'Dein Name',
              helperText: 'Wird in der Anfrage am anderen Gerät angezeigt',
            ),
          ),
          if (unattended != null)
            FutureBuilder<String>(
              future: unattended.viewerFingerprint(),
              builder: (context, snap) => Padding(
                padding: const EdgeInsets.only(top: 16),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: SelectableText(
                    'Dein Techniker-Fingerabdruck (für Kopplung):\n${snap.hasError ? 'nicht verfügbar' : snap.data ?? '…'}',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              ),
            ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Abbrechen')),
        FilledButton(
          onPressed: () {
            final url = server.text.trim();
            final uri = Uri.tryParse(url);
            if (uri == null || !(uri.scheme == 'ws' || uri.scheme == 'wss') || uri.host.isEmpty) {
              ScaffoldMessenger.of(ctx).showSnackBar(
                const SnackBar(content: Text('Bitte eine Adresse mit ws:// oder wss:// angeben.')),
              );
              return;
            }
            settings.serverUrl = url;
            settings.displayName = name.text;
            Navigator.of(ctx).pop();
          },
          child: const Text('Speichern'),
        ),
      ],
    ),
  );
}
