import 'package:flutter/material.dart';

import 'core/network/app_constants.dart';
import 'core/theme/app_theme.dart';

void main() {
  runApp(const StreamDeckApp());
}

/// Root aplikasi Stream Deck Mobile (kerangka awal tahap 1).
class StreamDeckApp extends StatelessWidget {
  const StreamDeckApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: AppConstants.appName,
      debugShowCheckedModeBanner: false,
      theme: AppTheme.darkTheme,
      home: Scaffold(
        appBar: AppBar(title: const Text(AppConstants.appName)),
        body: const Center(
          child: Text('Fondasi UI & Tema Cobalt Blue siap digunakan.'),
        ),
      ),
    );
  }
}
