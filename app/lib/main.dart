import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'agent_window.dart';
import 'settings.dart';
import 'ui/home_screen.dart';
import 'ui/host_screen.dart';

/// Start mit `--agent`: Hintergrund-Agent für den Dauerzugriff (wird vom Dienst/systemd gestartet).
Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  final prefs = await SharedPreferences.getInstance();
  final agent = args.contains('--agent') && AgentWindow.supported;
  if (agent) await AgentWindow.initMinimized();
  runApp(FernwartungApp(settings: Settings(prefs), agent: agent));
}

class FernwartungApp extends StatelessWidget {
  const FernwartungApp({super.key, required this.settings, this.agent = false});
  final Settings settings;
  final bool agent;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Fernwartung',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF0F766E)),
      ),
      darkTheme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF0F766E), brightness: Brightness.dark),
      ),
      home: agent ? HostScreen(settings: settings, agent: true) : HomeScreen(settings: settings),
    );
  }
}
