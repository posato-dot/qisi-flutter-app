import 'package:flutter/material.dart';

import 'api.dart';
import 'home_page.dart';
import 'offline_queue.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final api = ApiClient();
  final queue = OfflineQueue(api);
  runApp(QisiApp(api: api, queue: queue));
}

class QisiApp extends StatelessWidget {
  final ApiClient api;
  final OfflineQueue queue;

  const QisiApp({super.key, required this.api, required this.queue});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '启思',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF2563EB)),
        scaffoldBackgroundColor: const Color(0xFFF5F7FB),
        appBarTheme: const AppBarTheme(
          backgroundColor: Colors.white,
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          scrolledUnderElevation: 0.5,
        ),
        snackBarTheme: const SnackBarThemeData(
          behavior: SnackBarBehavior.floating,
        ),
      ),
      home: HomePage(api: api, queue: queue),
    );
  }
}
