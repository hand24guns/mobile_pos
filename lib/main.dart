import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'local/clock_service.dart';
import 'local/local_database.dart';
import 'services/api_service.dart';
import 'services/background_sync_worker.dart';
import 'services/connectivity_service.dart';
import 'services/sync_engine.dart';
import 'screens/splash_screen.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Load custom base URL (kalau user pernah setting) sebelum widget lain
  // sempat memakai ApiService.baseUrl / ApiService.getDio().
  await ApiService.init();

  // Inisialisasi defensif layer Offline-First (Phase 2):
  // Kegagalan membuka SQLite / clock / connectivity tidak boleh menghalangi
  // startup aplikasi — app tetap berjalan normal di mode Online Eksisting.
  try {
    await LocalDatabase.instance.ensureInitialized();
    await ClockService.instance.init();
    await ConnectivityService.instance.init();
    await SyncEngine.instance.start();
    await BackgroundSyncWorker.initializeAndSchedule();
  } catch (e) {
    debugPrint('[main] Offline foundation init skipped: $e');
  }

  runApp(
    const ProviderScope(
      child: MyApp(),
    ),
  );
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      navigatorKey: ApiService.navigatorKey,
      title: 'POS Aibipi',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF1D273B),
        ),
        useMaterial3: true,
      ),
      home: const SplashScreen(),
    );
  }
}
