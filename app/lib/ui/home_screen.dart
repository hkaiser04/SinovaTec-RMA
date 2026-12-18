import 'package:flutter/material.dart';

import '../services/unattended.dart';
import '../settings.dart';
import 'dialogs.dart';
import 'host_screen.dart';
import 'viewer_screen.dart';

class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key, required this.settings});
  final Settings settings;

  void _open(BuildContext context, Widget screen) {
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => screen));
  }

  @override
  Widget build(BuildContext context) {
    final usesDefaultServer = settings.serverUrl == Settings.defaultServer;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Fernwartung'),
        actions: [
          IconButton(
            tooltip: 'Einstellungen',
            icon: const Icon(Icons.settings),
            onPressed: () => showSettingsDialog(context, settings, unattended: UnattendedService()),
          ),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: ListView(
            padding: const EdgeInsets.all(20),
            shrinkWrap: true,
            children: [
              if (usesDefaultServer)
                Card(
                  color: Theme.of(context).colorScheme.errorContainer,
                  child: const Padding(
                    padding: EdgeInsets.all(12),
                    child: Text(
                      'Es ist noch keine Server-Adresse eingestellt. '
                      'Bitte oben rechts unter „Einstellungen“ die Adresse deines Servers eintragen.',
                    ),
                  ),
                ),
              const SizedBox(height: 8),
              _ActionCard(
                icon: Icons.screen_share_outlined,
                title: 'Dieses Gerät freigeben',
                text: 'Du bekommst Hilfe: Zeige ID und PIN der Person, die dir helfen soll. '
                    'Du entscheidest bei jeder Verbindung, was erlaubt ist. '
                    'Dauerzugriff ohne Rückfrage richtest du dort oben rechts ein.',
                onTap: () => _open(context, HostScreen(settings: settings)),
              ),
              const SizedBox(height: 16),
              _ActionCard(
                icon: Icons.support_agent_outlined,
                title: 'Mit einem Gerät verbinden',
                text: 'Du hilfst jemandem: Gib ID und PIN ein, die du von der Person erhalten hast.',
                onTap: () => _open(context, ViewerScreen(settings: settings)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ActionCard extends StatelessWidget {
  const _ActionCard({required this.icon, required this.title, required this.text, required this.onTap});
  final IconData icon;
  final String title;
  final String text;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Row(
            children: [
              Icon(icon, size: 40),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: Theme.of(context).textTheme.titleMedium),
                    const SizedBox(height: 4),
                    Text(text, style: Theme.of(context).textTheme.bodyMedium),
                  ],
                ),
              ),
              const Icon(Icons.chevron_right),
            ],
          ),
        ),
      ),
    );
  }
}
