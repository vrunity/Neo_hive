import 'package:flutter/material.dart';
import 'splash_screen.dart';
import 'setup_page.dart';
import 'webview_page.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const NeoHiveApp());
}

class NeoHiveApp extends StatelessWidget {
  const NeoHiveApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Neo Hive',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.black),
        useMaterial3: true,
      ),
      // Splash first, then navigate internally
      home: const SplashScreen(),
      routes: {
        SetupPage.route: (_) => const SetupPage(),
        WebviewPage.route: (_) => const WebviewPage(),
      },
    );
  }
}
