import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:sqflite/sqflite.dart';
import 'package:workmanager/workmanager.dart';

import '../local/clock_service.dart';
import '../local/local_database.dart';
import '../local/local_storage_pruner.dart';
import 'api_service.dart';
import 'connectivity_service.dart';
import 'sync_engine.dart';

/// Top-level callback dispatcher Android WorkManager (Phase 6).
///
/// Wajib beranotasi `@pragma('vm:entry-point')` agar tidak dihapus oleh AOT
/// tree-shaker saat build release (`flutter build appbundle --release`).
@pragma('vm:entry-point')
void offlineSyncCallbackDispatcher() {
  Workmanager().executeTask((taskName, inputData) async {
    return BackgroundSyncWorker.executeBackgroundTask(
      taskName: taskName,
      inputData: inputData,
    );
  });
}

/// Scheduler & eksekutor background sync periodik Android via `workmanager`
/// (Phase 6 — interval 15 menit, `NetworkType.connected`).
///
/// Menjamin `local_sync_queue`, `local_notification_queue`, `local_print_queue`
/// tetap terkuras saat aplikasi di-minimize, sekaligus menjalankan auto-prune
/// storage 30 hari secara terjadwal (maks 1x / 24 jam).
class BackgroundSyncWorker {
  BackgroundSyncWorker._();

  static const String periodicUniqueName =
      'com.aibipi.pos.offline_sync_periodic';
  static const String periodicTaskName = 'offlineSyncPeriodicTask';
  static const String workTag = 'offline_sync';
  static const Duration periodicFrequency = Duration(minutes: 15);
  static const Duration backoffDelay = Duration(minutes: 2);
  static const Duration backgroundStaleRecoveryAge = Duration(minutes: 2);

  static bool _initialized = false;

  static bool get isInitialized => _initialized;

  /// Inisialisasi WorkManager dan daftarkan periodic background task (15 menit,
  /// `NetworkType.connected`) khusus Android.
  ///
  /// Sepenuhnya dibungkus `try/catch` defensif agar tidak pernah menghambat
  /// startup maupun upgrade in-place di atas `v1.8.0+62`.
  static Future<bool> initializeAndSchedule() async {
    if (_initialized) return true;
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return false;
    }

    try {
      await Workmanager().initialize(offlineSyncCallbackDispatcher);
      await Workmanager().registerPeriodicTask(
        periodicUniqueName,
        periodicTaskName,
        frequency: periodicFrequency,
        existingWorkPolicy: ExistingPeriodicWorkPolicy.update,
        backoffPolicy: BackoffPolicy.exponential,
        backoffPolicyDelay: backoffDelay,
        constraints: Constraints(
          networkType: NetworkType.connected,
        ),
        tag: workTag,
      );
      _initialized = true;
      return true;
    } catch (e) {
      debugPrint('[BackgroundSyncWorker] WorkManager init/schedule skipped: $e');
      return false;
    }
  }

  /// Batalkan periodic task bila suatu saat diperlukan (defensif).
  static Future<void> cancelScheduledSync() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      await Workmanager().cancelByUniqueName(periodicUniqueName);
      _initialized = false;
    } catch (e) {
      debugPrint('[BackgroundSyncWorker] cancelScheduledSync skipped: $e');
    }
  }

  /// Eksekusi inti background task (dipanggil dari [offlineSyncCallbackDispatcher]
  /// di headless isolate Android maupun dari automated unit test).
  ///
  /// Mengembalikan `true` (`Result.success()`) bila selesai normal / tidak ada
  /// token / `authRequired` / offline; mengembalikan `false` (`Result.retry()`)
  /// hanya bila semua batch invoice gagal retryable karena gangguan jaringan
  /// sementara agar Android WorkManager mencoba ulang dengan exponential backoff.
  static Future<bool> executeBackgroundTask({
    required String taskName,
    Map<String, dynamic>? inputData,
    bool skipPlatformInit = false,
    bool runAutoPrune = true,
    Dio? dioOverride,
    String? tokenOverride,
    bool? isOnlineOverride,
    String? baseUrlOverride,
    int? nowMsOverride,
    Database? dbOverride,
  }) async {
    if (taskName != periodicTaskName && taskName.isNotEmpty) {
      return true;
    }

    try {
      if (!skipPlatformInit) {
        WidgetsFlutterBinding.ensureInitialized();
        await ApiService.init();
      }

      final db = dbOverride ?? await LocalDatabase.instance.ensureInitialized();
      if (db == null) {
        return true;
      }

      if (!skipPlatformInit) {
        await ClockService.instance.init();
      }

      final isOnline = isOnlineOverride ??
          await _safeCheckOnline(skipPlatformInit: skipPlatformInit);

      // Hanya pulihkan baris 'syncing'/'sending' yang sudah stale (> 2 menit)
      // agar tidak mengganggu SyncEngine yang mungkin sedang aktif di foreground.
      await SyncEngine.instance.recoverStuckInFlight(
        dbOverride: db,
        minStaleAge: backgroundStaleRecoveryAge,
        nowMsOverride: nowMsOverride,
      );

      final summary = await SyncEngine.instance.syncNow(
        force: false,
        skipStartupRecovery: true,
        dioOverride: dioOverride,
        tokenOverride: tokenOverride,
        isOnlineOverride: isOnline,
        baseUrlOverride: baseUrlOverride,
        nowMsOverride: nowMsOverride,
        dbOverride: db,
      );

      if (runAutoPrune) {
        try {
          await LocalStoragePruner.pruneIfDue(
            nowMsOverride: nowMsOverride,
            dbOverride: db,
          );
        } catch (e) {
          debugPrint('[BackgroundSyncWorker] Auto-prune skipped: $e');
        }
      }

      if (summary.pausedForAuth ||
          summary.skippedNoToken ||
          summary.skippedOffline) {
        return true;
      }

      // Bila ada invoice gagal retryable tanpa ada progres sukses, minta
      // WorkManager menjadwalkan backoff retry.
      if (summary.invoicesFailedRetryable > 0 &&
          summary.invoicesSynced == 0 &&
          summary.invoicesWithWarning == 0) {
        return false;
      }

      return true;
    } catch (e, st) {
      debugPrint('[BackgroundSyncWorker] executeBackgroundTask error: $e\n$st');
      // Tetap kembalikan true agar periodic task tidak berhenti karena
      // error tak terduga non-jaringan; siklus 15 menit berikutnya tetap jalan.
      return true;
    }
  }

  static Future<bool> _safeCheckOnline({required bool skipPlatformInit}) async {
    if (skipPlatformInit) {
      return ConnectivityService.instance.isOnline;
    }
    try {
      return await ConnectivityService.instance.checkOnlineNow();
    } catch (_) {
      return true;
    }
  }

  @visibleForTesting
  static void resetForTesting() {
    _initialized = false;
  }
}
