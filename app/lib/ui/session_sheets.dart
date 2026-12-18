import 'package:flutter/material.dart';

import '../models.dart';
import '../services/file_transfer.dart';

/// Chat als Bottom-Sheet. [listenable] löst bei neuen Nachrichten einen Neuaufbau aus.
class ChatSheet extends StatefulWidget {
  const ChatSheet({super.key, required this.listenable, required this.lines, required this.onSend});

  final Listenable listenable;
  final List<ChatLine> Function() lines;
  final bool Function(String text) onSend;

  @override
  State<ChatSheet> createState() => _ChatSheetState();
}

class _ChatSheetState extends State<ChatSheet> {
  final _text = TextEditingController();

  void _send() {
    if (widget.onSend(_text.text)) _text.clear();
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final inset = MediaQuery.of(context).viewInsets.bottom;
    return Padding(
      padding: EdgeInsets.only(bottom: inset),
      child: SizedBox(
        height: 380,
        child: Column(
          children: [
            Expanded(
              child: ListenableBuilder(
                listenable: widget.listenable,
                builder: (context, _) {
                  final lines = widget.lines();
                  if (lines.isEmpty) return const Center(child: Text('Noch keine Nachrichten'));
                  return ListView.builder(
                    padding: const EdgeInsets.all(12),
                    itemCount: lines.length,
                    itemBuilder: (context, i) {
                      final l = lines[i];
                      final scheme = Theme.of(context).colorScheme;
                      return Align(
                        alignment: l.mine ? Alignment.centerRight : Alignment.centerLeft,
                        child: Container(
                          margin: const EdgeInsets.symmetric(vertical: 3),
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                          constraints: const BoxConstraints(maxWidth: 300),
                          decoration: BoxDecoration(
                            color: l.mine ? scheme.primaryContainer : scheme.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: SelectableText(l.text),
                        ),
                      );
                    },
                  );
                },
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _text,
                      onSubmitted: (_) => _send(),
                      maxLength: 2000,
                      decoration: const InputDecoration(hintText: 'Nachricht', counterText: ''),
                    ),
                  ),
                  IconButton(onPressed: _send, icon: const Icon(Icons.send)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Liste der Dateiübertragungen mit Fortschritt und Knopf zum Senden.
class TransfersSheet extends StatelessWidget {
  const TransfersSheet({super.key, required this.transfer, required this.onPick});

  final FileTransfer transfer;
  final VoidCallback onPick;

  String _label(TransferItem i) => switch (i.state) {
        TransferState.waiting => 'Warte auf Bestätigung …',
        TransferState.running => '${formatBytes(i.done)} / ${formatBytes(i.size)}',
        TransferState.done => i.dir == TransferDir.incoming ? 'Gespeichert: ${i.savedPath ?? ''}' : 'Gesendet',
        TransferState.failed => 'Fehlgeschlagen',
        TransferState.rejected => 'Abgelehnt',
      };

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 380,
      child: ListenableBuilder(
        listenable: transfer,
        builder: (context, _) {
          final items = transfer.items.reversed.toList();
          return Column(
            children: [
              Padding(
                padding: const EdgeInsets.all(12),
                child: SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: onPick,
                    icon: const Icon(Icons.upload_file),
                    label: const Text('Datei senden …'),
                  ),
                ),
              ),
              Expanded(
                child: items.isEmpty
                    ? const Center(child: Text('Noch keine Übertragungen'))
                    : ListView.builder(
                        itemCount: items.length,
                        itemBuilder: (context, i) {
                          final it = items[i];
                          return ListTile(
                            leading: Icon(it.dir == TransferDir.incoming ? Icons.download : Icons.upload),
                            title: Text(it.name, overflow: TextOverflow.ellipsis),
                            subtitle: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(_label(it)),
                                if (it.state == TransferState.running && it.size > 0)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 4),
                                    child: LinearProgressIndicator(value: it.done / it.size),
                                  ),
                              ],
                            ),
                          );
                        },
                      ),
              ),
            ],
          );
        },
      ),
    );
  }
}
