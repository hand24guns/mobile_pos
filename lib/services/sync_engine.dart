import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sqflite/sqflite.dart';

import '../local/clock_service.dart';
import '../local/local_checkout_repository.dart';
import '../local/local_database.dart';
import '../local/local_storage_pruner.dart';
import 'api_service.dart';
import 'connectivity_service.dart';
import 'session_service.dart';

/// Snapshot reaktif kondisi antrean sinkronisasi lokal.
class SyncEngineState {
  final bool isSyncing;
  final bool authRequired;
  final String? authErrorMessage;
  final int pendingInvoices;
  final int failedManualInvoices;
  final int warningInvoices;
  final int queuedNotifications;
  final int queuedPrints;
  final int? lastSyncAtMs;
  final String? lastError;

  const SyncEngineState({
    this.isSyncing = false,
    this.authRequired = false,
    this.authErrorMessage,
    this.pendingInvoices = 0,
    this.failedManualInvoices = 0,
    this.warningInvoices = 0,
    this.queuedNotifications = 0,
    this.queuedPrints = 0,
    this.lastSyncAtMs,
    this.lastError,
  });

  int get totalPendingOutbox =>
      pendingInvoices + queuedNotifications + queuedPrints;

  bool get hasAttentionNeeded =>
      authRequired || failedManualInvoices > 0 || warningInvoices > 0;

  SyncEngineState copyWith({
    bool? isSyncing,
    bool? authRequired,
    String? authErrorMessage,
    bool clearAuthError = false,
    int? pendingInvoices,
    int? failedManualInvoices,
    int? warningInvoices,
    int? queuedNotifications,
    int? queuedPrints,
    int? lastSyncAtMs,
    String? lastError,
    bool clearLastError = false,
  }) {
    return SyncEngineState(
      isSyncing: isSyncing ?? this.isSyncing,
      authRequired: authRequired ?? this.authRequired,
      authErrorMessage: clearAuthError
          ? null
          : (authErrorMessage ?? this.authErrorMessage),
      pendingInvoices: pendingInvoices ?? this.pendingInvoices,
      failedManualInvoices: failedManualInvoices ?? this.failedManualInvoices,
      warningInvoices: warningInvoices ?? this.warningInvoices,
      queuedNotifications: queuedNotifications ?? this.queuedNotifications,
      queuedPrints: queuedPrints ?? this.queuedPrints,
      lastSyncAtMs: lastSyncAtMs ?? this.lastSyncAtMs,
      lastError: clearLastError ? null : (lastError ?? this.lastError),
    );
  }
}

class SyncRunSummary {
  final int invoicesSynced;
  final int invoicesWithWarning;
  final int invoicesFailedRetryable;
  final int invoicesFailedManual;
  final int notificationsSent;
  final int notificationsFailed;
  final int printsSent;
  final int printsFailed;
  final bool pausedForAuth;
  final bool skippedOffline;
  final bool skippedNoToken;

  const SyncRunSummary({
    this.invoicesSynced = 0,
    this.invoicesWithWarning = 0,
    this.invoicesFailedRetryable = 0,
    this.invoicesFailedManual = 0,
    this.notificationsSent = 0,
    this.notificationsFailed = 0,
    this.printsSent = 0,
    this.printsFailed = 0,
    this.pausedForAuth = false,
    this.skippedOffline = false,
    this.skippedNoToken = false,
  });
}

/// Worker sinkronisasi background Offline-First (Phase 4).
///
/// Fitur utama:
/// - Single-flight mutex (hanya 1 pass aktif pada satu waktu; trigger susulan
///   antre lewat flag `_rerunRequested`).
/// - Recovery otomatis startup (`syncing` → `pending`, `sending` → `queued`).
/// - Urutan FIFO (`ORDER BY local_invoice_id ASC`, maks 20 trx per batch).
/// - Dependency chain: `syncOfflineBatch` → `local_notification_queue`
///   (`kirimWA` & `kirimEmail` memakai `server_kode` / `-R1`) →
///   `local_print_queue` (`trackPrint` memakai `server_kode` / `-R1`).
/// - Exponential backoff: `5s → 15s → 30s → 60s → 300s`.
/// - **Kill-switch safe**: tetap menghabiskan seluruh outbox lokal meskipun
///   `offline_first_enabled` dimatikan di server.
/// - **Auth-safe**: bila server membalas HTTP 401 atau `TOKEN_EXPIRED` /
///   `TOKEN_INVALID`, pause worker & set `authRequired = true` tanpa menghapus
///   SQLite dan tanpa menendang kasir keluar layar POS.
class SyncEngine with WidgetsBindingObserver {
  SyncEngine._();

  static final SyncEngine instance = SyncEngine._();

  static const int maxBatchSize = 20;
  static const int maxBatchesPerPass = 20;
  static const int maxSideEffectRetries = 10;
  static const Duration periodicInterval = Duration(seconds: 45);

  /// Jadwal exponential backoff standar Phase 4: `5s → 15s → 30s → 60s → 300s`.
  static Duration backoffForRetry(int retryCount) {
    if (retryCount <= 1) return const Duration(seconds: 5);
    if (retryCount == 2) return const Duration(seconds: 15);
    if (retryCount == 3) return const Duration(seconds: 30);
    if (retryCount == 4) return const Duration(seconds: 60);
    return const Duration(seconds: 300);
  }

  final StreamController<SyncEngineState> _stateController =
      StreamController<SyncEngineState>.broadcast();
  final StreamController<int> _invoiceSyncedController =
      StreamController<int>.broadcast();

  SyncEngineState _state = const SyncEngineState();
  bool _started = false;
  bool _recoveredOnStartup = false;
  bool _lifecycleObserved = false;
  Timer? _periodicTimer;
  StreamSubscription<bool>? _connectivitySub;

  Future<SyncRunSummary>? _inFlightSync;
  bool _rerunRequested = false;
  bool _rerunForce = false;

  SyncEngineState get state => _state;
  Stream<SyncEngineState> get stateStream => _stateController.stream;
  Stream<int> get onInvoiceSynced => _invoiceSyncedController.stream;

  void _emit(SyncEngineState next) {
    _state = next;
    if (!_stateController.isClosed) {
      _stateController.add(next);
    }
  }

  /// Mulai listener konektivitas, timer periodik (45 detik), observer
  /// lifecycle app, dan recovery startup `syncing → pending`.
  /// Aman dipanggil berulang kali maupun saat SQLite belum tersedia.
  Future<void> start() async {
    if (_started) return;
    _started = true;

    try {
      await recoverStuckInFlight();
      await refreshCounts();
      unawaited(_runAutoPruneSafely());
    } catch (e) {
      debugPrint('[SyncEngine] Startup recovery skipped: $e');
    }

    try {
      _connectivitySub?.cancel();
      _connectivitySub = ConnectivityService.instance.onStatusChanged.listen(
        (online) {
          if (online && !_state.authRequired) {
            triggerSync(force: true);
          }
        },
      );
    } catch (e) {
      debugPrint('[SyncEngine] Connectivity listener skipped: $e');
    }

    _periodicTimer?.cancel();
    _periodicTimer = Timer.periodic(periodicInterval, (_) {
      if (ConnectivityService.instance.isOnline && !_state.authRequired) {
        triggerSync(force: false);
      }
    });

    try {
      WidgetsBinding.instance.addObserver(this);
      _lifecycleObserved = true;
    } catch (_) {}

    if (ConnectivityService.instance.isOnline && !_state.authRequired) {
      triggerSync(force: false);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      if (ConnectivityService.instance.isOnline && !_state.authRequired) {
        triggerSync(force: false);
      }
    }
  }

  Future<void> _runAutoPruneSafely() async {
    try {
      final result = await LocalStoragePruner.pruneIfDue();
      if (result.prunedInvoices > 0) {
        await refreshCounts();
      }
    } catch (e) {
      debugPrint('[SyncEngine] Auto-prune skipped: $e');
    }
  }

  /// Pulihkan baris yang tertahan pada status `syncing` / `sending` akibat app
  /// ditutup paksa atau crash di tengah HTTP request.
  ///
  /// Jika [minStaleAge] diisi (mis. dari WorkManager isolate terpisah), hanya
  /// baris dengan `updated_at <= nowMs - minStaleAge` yang dipulihkan agar
  /// tidak mengganggu sinkronisasi yang sedang aktif di foreground isolate.
  Future<void> recoverStuckInFlight({
    Database? dbOverride,
    Duration? minStaleAge,
    int? nowMsOverride,
  }) async {
    final db = dbOverride ?? await LocalDatabase.instance.ensureInitialized();
    if (db == null) return;
    final nowMs = nowMsOverride ?? DateTime.now().millisecondsSinceEpoch;
    final staleCutoff = (minStaleAge != null && minStaleAge > Duration.zero)
        ? nowMs - minStaleAge.inMilliseconds
        : null;

    await db.transaction((txn) async {
      await txn.update(
        'local_sync_queue',
        {'status': 'pending', 'updated_at': nowMs},
        where: staleCutoff != null
            ? "status = 'syncing' AND updated_at <= ?"
            : "status = 'syncing'",
        whereArgs: staleCutoff != null ? [staleCutoff] : null,
      );
      await txn.update(
        'local_invoices',
        {'sync_status': 'pending', 'updated_at': nowMs},
        where: staleCutoff != null
            ? "sync_status = 'syncing' AND updated_at <= ?"
            : "sync_status = 'syncing'",
        whereArgs: staleCutoff != null ? [staleCutoff] : null,
      );
      await txn.update(
        'local_notification_queue',
        {'status': 'queued', 'updated_at': nowMs},
        where: staleCutoff != null
            ? "status IN ('sending', 'syncing') AND updated_at <= ?"
            : "status IN ('sending', 'syncing')",
        whereArgs: staleCutoff != null ? [staleCutoff] : null,
      );
      await txn.update(
        'local_print_queue',
        {'status': 'queued', 'updated_at': nowMs},
        where: staleCutoff != null
            ? "status IN ('sending', 'syncing') AND updated_at <= ?"
            : "status IN ('sending', 'syncing')",
        whereArgs: staleCutoff != null ? [staleCutoff] : null,
      );
    });
    if (staleCutoff == null) {
      _recoveredOnStartup = true;
    }
  }

  /// Segarkan ringkasan jumlah antrean dari SQLite (scoped ke `baseUrl` aktif).
  Future<SyncEngineState> refreshCounts({
    String? baseUrlOverride,
    Database? dbOverride,
  }) async {
    final db = dbOverride ?? await LocalDatabase.instance.ensureInitialized();
    if (db == null) return _state;

    final scopedUrl = (baseUrlOverride ?? ApiService.baseUrl).trim();
    try {
      final pendingInv = Sqflite.firstIntValue(
            await db.rawQuery(
              '''
              SELECT COUNT(*) FROM local_sync_queue
              WHERE (base_url = '' OR base_url = ?)
                AND status IN ('pending', 'syncing', 'failed_retryable')
              ''',
              [scopedUrl],
            ),
          ) ??
          0;

      final failedManual = Sqflite.firstIntValue(
            await db.rawQuery(
              '''
              SELECT COUNT(*) FROM local_sync_queue
              WHERE (base_url = '' OR base_url = ?)
                AND status = 'failed_manual'
              ''',
              [scopedUrl],
            ),
          ) ??
          0;

      final warningInv = Sqflite.firstIntValue(
            await db.rawQuery(
              '''
              SELECT COUNT(*) FROM local_invoices
              WHERE (base_url = '' OR base_url = ?)
                AND sync_status = 'synced_with_warning'
              ''',
              [scopedUrl],
            ),
          ) ??
          0;

      final queuedNotifs = Sqflite.firstIntValue(
            await db.rawQuery(
              '''
              SELECT COUNT(*) FROM local_notification_queue
              WHERE (base_url = '' OR base_url = ?)
                AND status IN ('queued', 'sending', 'failed_retryable')
              ''',
              [scopedUrl],
            ),
          ) ??
          0;

      final queuedPrints = Sqflite.firstIntValue(
            await db.rawQuery(
              '''
              SELECT COUNT(*) FROM local_print_queue
              WHERE (base_url = '' OR base_url = ?)
                AND status IN ('queued', 'sending', 'failed_retryable')
              ''',
              [scopedUrl],
            ),
          ) ??
          0;

      final next = _state.copyWith(
        pendingInvoices: pendingInv,
        failedManualInvoices: failedManual,
        warningInvoices: warningInv,
        queuedNotifications: queuedNotifs,
        queuedPrints: queuedPrints,
      );
      _emit(next);
      return next;
    } catch (e) {
      debugPrint('[SyncEngine] refreshCounts error: $e');
      return _state;
    }
  }

  /// Tandai worker perlu re-login halus tanpa menghapus SQLite / kick kasir.
  void markAuthRequired([String? message]) {
    _emit(
      _state.copyWith(
        isSyncing: false,
        authRequired: true,
        authErrorMessage: message ??
            'Sesi login berakhir. Login ulang untuk melanjutkan sinkronisasi.',
      ),
    );
  }

  /// Dipanggil setelah user berhasil login ulang (`AuthService.login`).
  /// Membuka pause `authRequired` dan langsung melanjutkan drain outbox.
  void notifyAuthRestored({bool triggerImmediateSync = true}) {
    _emit(
      _state.copyWith(
        authRequired: false,
        clearAuthError: true,
        clearLastError: true,
      ),
    );
    if (triggerImmediateSync) {
      triggerSync(force: true);
    }
  }

  /// Fire-and-forget trigger sinkronisasi background.
  void triggerSync({bool force = false}) {
    unawaited(syncNow(force: force));
  }

  /// Reset status satu invoice lokal (`failed_manual` / `failed_retryable` / `pending`)
  /// agar segera dicoba ulang oleh [SyncEngine].
  Future<bool> retryInvoice(
    int localInvoiceId, {
    bool triggerImmediateSync = true,
    Database? dbOverride,
  }) async {
    if (localInvoiceId <= 0) return false;
    final db = dbOverride ?? await LocalDatabase.instance.ensureInitialized();
    if (db == null) return false;

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    try {
      final updated = await db.transaction<bool>((txn) async {
        final rows = await txn.query(
          'local_invoices',
          columns: [
            'local_id',
            'client_tx_uuid',
            'base_url',
            'store_id',
            'sync_status',
          ],
          where: 'local_id = ?',
          whereArgs: [localInvoiceId],
          limit: 1,
        );
        if (rows.isEmpty) return false;
        final row = rows.first;
        final st = (row['sync_status'] ?? '').toString();
        if (st == 'synced' || st == 'synced_with_warning') return false;

        await txn.update(
          'local_invoices',
          {
            'sync_status': 'pending',
            'retry_count': 0,
            'next_retry_at': null,
            'last_error': null,
            'updated_at': nowMs,
          },
          where: 'local_id = ?',
          whereArgs: [localInvoiceId],
        );

        final qUpdated = await txn.update(
          'local_sync_queue',
          {
            'status': 'pending',
            'retry_count': 0,
            'next_retry_at': null,
            'last_error': null,
            'updated_at': nowMs,
          },
          where: 'local_invoice_id = ?',
          whereArgs: [localInvoiceId],
        );
        if (qUpdated == 0) {
          await txn.insert(
            'local_sync_queue',
            {
              'local_invoice_id': localInvoiceId,
              'client_tx_uuid': (row['client_tx_uuid'] ?? '').toString(),
              'base_url': (row['base_url'] ?? '').toString(),
              'store_id': (row['store_id'] as num?)?.toInt() ?? 0,
              'status': 'pending',
              'retry_count': 0,
              'next_retry_at': null,
              'last_error': null,
              'created_at': nowMs,
              'updated_at': nowMs,
            },
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }
        return true;
      });

      await refreshCounts(dbOverride: db);
      if (updated && triggerImmediateSync && dbOverride == null) {
        triggerSync(force: true);
      }
      return updated;
    } catch (e) {
      debugPrint('[SyncEngine] retryInvoice error: $e');
      return false;
    }
  }

  /// Reset status satu item antrean notifikasi WA/Email (`local_notification_queue`)
  /// agar segera dicoba kirim ulang setelah invoice ter-ACK.
  Future<bool> retryNotification(
    int notifId, {
    bool triggerImmediateSync = true,
    Database? dbOverride,
  }) async {
    if (notifId <= 0) return false;
    final db = dbOverride ?? await LocalDatabase.instance.ensureInitialized();
    if (db == null) return false;

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    try {
      final count = await db.update(
        'local_notification_queue',
        {
          'status': 'queued',
          'retry_count': 0,
          'next_retry_at': null,
          'last_error': null,
          'updated_at': nowMs,
        },
        where: "id = ? AND status != 'sent'",
        whereArgs: [notifId],
      );
      await refreshCounts(dbOverride: db);
      if (count > 0 && triggerImmediateSync && dbOverride == null) {
        triggerSync(force: true);
      }
      return count > 0;
    } catch (e) {
      debugPrint('[SyncEngine] retryNotification error: $e');
      return false;
    }
  }

  /// Jalankan 1 siklus sinkronisasi penuh (single-flight mutex):
  /// 1. Invoices (`syncOfflineBatch`, FIFO max 20/request)
  /// 2. Notifications (`kirimWA` & `kirimEmail`, hanya untuk invoice sudah ACK)
  /// 3. Print logs (`trackPrint`, hanya untuk invoice sudah ACK)
  ///
  /// TIDAK pernah mengecek `offline_first_enabled` agar kill-switch server
  /// tidak menelantarkan transaksi lokal yang sudah tercetak.
  Future<SyncRunSummary> syncNow({
    bool force = false,
    bool skipStartupRecovery = false,
    Dio? dioOverride,
    String? tokenOverride,
    bool? isOnlineOverride,
    String? baseUrlOverride,
    int? nowMsOverride,
    Database? dbOverride,
  }) async {
    if (_inFlightSync != null) {
      _rerunRequested = true;
      if (force) _rerunForce = true;
      return _inFlightSync!;
    }

    final completer = Completer<SyncRunSummary>();
    _inFlightSync = completer.future;

    SyncRunSummary result = const SyncRunSummary();
    try {
      result = await _runSingleFlightPass(
        force: force,
        skipStartupRecovery: skipStartupRecovery,
        dioOverride: dioOverride,
        tokenOverride: tokenOverride,
        isOnlineOverride: isOnlineOverride,
        baseUrlOverride: baseUrlOverride,
        nowMsOverride: nowMsOverride,
        dbOverride: dbOverride,
      );
      completer.complete(result);
    } catch (e, st) {
      debugPrint('[SyncEngine] Unexpected error in syncNow: $e\n$st');
      _emit(_state.copyWith(isSyncing: false, lastError: e.toString()));
      if (!completer.isCompleted) {
        completer.complete(result);
      }
    } finally {
      _inFlightSync = null;
    }

    // Jika ada trigger masuk saat pass sebelumnya sedang berjalan, jalankan 1
    // follow-up pass tanpa kehilangan transaksi yang baru saja di-commit.
    if (_rerunRequested && !_state.authRequired) {
      final rerunForce = _rerunForce;
      _rerunRequested = false;
      _rerunForce = false;
      if (dioOverride == null) {
        unawaited(syncNow(force: rerunForce));
      }
    } else {
      _rerunRequested = false;
      _rerunForce = false;
    }

    return result;
  }

  /// Tunggu singkat (default 3 detik) hingga `localInvoiceId` tersinkronisasi
  /// ke server — dipakai oleh `SendInvoiceEmailDialog` sebelum memutuskan
  /// kirim langsung vs masuk antrean `local_notification_queue`.
  Future<LocalInvoiceSyncInfo?> waitForInvoiceSync(
    int localInvoiceId, {
    Duration timeout = const Duration(seconds: 3),
    Dio? dioOverride,
    String? tokenOverride,
    bool? isOnlineOverride,
    String? baseUrlOverride,
    Database? dbOverride,
  }) async {
    final initial = await LocalCheckoutRepository.getInvoiceSyncInfo(
      localInvoiceId,
      dbOverride: dbOverride,
    );
    if (initial == null || initial.isSynced) return initial;

    final isOnline = isOnlineOverride ?? ConnectivityService.instance.isOnline;
    if (!isOnline || _state.authRequired) {
      return initial;
    }

    final syncedCompleter = Completer<void>();
    late final StreamSubscription<int> sub;
    sub = onInvoiceSynced.listen((syncedId) {
      if (syncedId == localInvoiceId && !syncedCompleter.isCompleted) {
        syncedCompleter.complete();
      }
    });

    try {
      final syncFuture = syncNow(
        force: true,
        dioOverride: dioOverride,
        tokenOverride: tokenOverride,
        isOnlineOverride: isOnlineOverride,
        baseUrlOverride: baseUrlOverride,
        dbOverride: dbOverride,
      );

      await Future.any<void>([
        syncedCompleter.future,
        syncFuture.then((_) {}),
      ]).timeout(timeout, onTimeout: () {});
    } catch (_) {
      // Timeout atau error jaringan → jatuh ke re-query lokal di bawah
    } finally {
      await sub.cancel();
    }

    return LocalCheckoutRepository.getInvoiceSyncInfo(
      localInvoiceId,
      dbOverride: dbOverride,
    );
  }

  Future<SyncRunSummary> _runSingleFlightPass({
    required bool force,
    bool skipStartupRecovery = false,
    Dio? dioOverride,
    String? tokenOverride,
    bool? isOnlineOverride,
    String? baseUrlOverride,
    int? nowMsOverride,
    Database? dbOverride,
  }) async {
    final db = dbOverride ?? await LocalDatabase.instance.ensureInitialized();
    if (db == null) {
      return const SyncRunSummary();
    }

    if (!skipStartupRecovery && !_recoveredOnStartup) {
      await recoverStuckInFlight(dbOverride: db);
    }

    final scopedUrl = (baseUrlOverride ?? ApiService.baseUrl).trim();

    if (_state.authRequired && !force) {
      await refreshCounts(baseUrlOverride: scopedUrl, dbOverride: db);
      return const SyncRunSummary(pausedForAuth: true);
    }

    final isOnline = isOnlineOverride ?? ConnectivityService.instance.isOnline;
    if (!isOnline) {
      await refreshCounts(baseUrlOverride: scopedUrl, dbOverride: db);
      return const SyncRunSummary(skippedOffline: true);
    }

    // Pastikan ada token aktif sebelum menembak API
    final token = (tokenOverride ?? await _safeGetToken()).trim();
    if (token.isEmpty) {
      await refreshCounts(baseUrlOverride: scopedUrl, dbOverride: db);
      return const SyncRunSummary(skippedNoToken: true);
    }

    _emit(_state.copyWith(isSyncing: true, clearLastError: true));

    final dio = dioOverride ??
        ApiService.getDio(token: token, suppressAutoLogout: true);

    int invSynced = 0;
    int invWarn = 0;
    int invRetryable = 0;
    int invManual = 0;
    int notifSent = 0;
    int notifFailed = 0;
    int printSent = 0;
    int printFailed = 0;
    bool pausedForAuth = false;

    try {
      // ── Step 1: Sync Invoices FIFO (batch max 20) ──────────────────────────
      for (var batchIdx = 0; batchIdx < maxBatchesPerPass; batchIdx++) {
        final nowMs = nowMsOverride ?? DateTime.now().millisecondsSinceEpoch;
        final batchRows = await db.rawQuery(
          '''
          SELECT q.id AS queue_id,
                 q.local_invoice_id,
                 q.client_tx_uuid,
                 q.retry_count,
                 i.printed_kode,
                 i.organisasi_id,
                 i.member_id,
                 i.payload_json
          FROM local_sync_queue q
          INNER JOIN local_invoices i ON i.local_id = q.local_invoice_id
          WHERE (q.base_url = '' OR q.base_url = ?)
            AND q.status IN ('pending', 'failed_retryable')
            AND (? = 1 OR q.next_retry_at IS NULL OR q.next_retry_at <= ?)
          ORDER BY q.local_invoice_id ASC
          LIMIT ?
          ''',
          [scopedUrl, force ? 1 : 0, nowMs, maxBatchSize],
        );

        if (batchRows.isEmpty) break;

        final validItems = <Map<String, Object?>>[];
        final payloads = <Map<String, dynamic>>[];

        for (final row in batchRows) {
          final rawJson = (row['payload_json'] ?? '').toString().trim();
          Map<String, dynamic>? decoded;
          if (rawJson.isNotEmpty) {
            try {
              final obj = jsonDecode(rawJson);
              if (obj is Map) {
                decoded = Map<String, dynamic>.from(obj);
              }
            } catch (_) {}
          }
          if (decoded == null) {
            await _markInvoiceFailedManual(
              db,
              queueId: (row['queue_id'] as num).toInt(),
              localInvoiceId: (row['local_invoice_id'] as num).toInt(),
              error: 'Payload JSON transaksi lokal tidak valid / korup.',
              nowMs: nowMs,
            );
            invManual++;
          } else {
            validItems.add(row);
            payloads.add(decoded);
          }
        }

        if (validItems.isEmpty) {
          continue;
        }

        // Tandai in-flight 'syncing'
        await db.transaction((txn) async {
          for (final row in validItems) {
            final qId = (row['queue_id'] as num).toInt();
            final invId = (row['local_invoice_id'] as num).toInt();
            await txn.update(
              'local_sync_queue',
              {'status': 'syncing', 'updated_at': nowMs},
              where: 'id = ?',
              whereArgs: [qId],
            );
            await txn.update(
              'local_invoices',
              {'sync_status': 'syncing', 'updated_at': nowMs},
              where: 'local_id = ?',
              whereArgs: [invId],
            );
          }
        });

        Map<String, dynamic>? responseMap;
        int? statusCode;
        String? networkError;
        bool authExpired = false;
        String? authMessage;

        try {
          final resp = await dio.post(
            '/penjualan.php',
            data: FormData.fromMap({
              'action': 'syncOfflineBatch',
              'transactions': jsonEncode(payloads),
            }),
            options: Options(
              sendTimeout: const Duration(seconds: 20),
              receiveTimeout: const Duration(seconds: 35),
              extra: const {'suppress_auto_logout': true},
            ),
          );
          statusCode = resp.statusCode;
          responseMap = _parseResponseMap(resp.data);
          if (ApiService.isTokenExpiredResponse(
            responseMap ?? resp.data,
            statusCode: statusCode,
          )) {
            authExpired = true;
            authMessage = responseMap?['message']?.toString();
          }
        } on DioException catch (e) {
          statusCode = e.response?.statusCode;
          final errMap = _parseResponseMap(e.response?.data);
          if (ApiService.isTokenExpiredResponse(
            errMap ?? e.response?.data,
            statusCode: statusCode,
          )) {
            authExpired = true;
            authMessage = errMap?['message']?.toString();
          } else {
            networkError = errMap?['message']?.toString().isNotEmpty == true
                ? errMap!['message'].toString()
                : (e.message ?? 'Koneksi bermasalah saat sync batch.');
          }
        } catch (e) {
          networkError = 'Gagal mengirim batch sync: $e';
        }

        if (authExpired) {
          await _revertInvoicesToPendingForAuth(db, validItems, nowMs);
          pausedForAuth = true;
          markAuthRequired(authMessage);
          break;
        }

        if (networkError != null ||
            responseMap == null ||
            responseMap['success'] != true ||
            responseMap['results'] is! List) {
          final errMsg = networkError ??
              responseMap?['message']?.toString() ??
              'Respons syncOfflineBatch tidak valid.';
          for (final row in validItems) {
            await _markInvoiceRetryable(
              db,
              queueId: (row['queue_id'] as num).toInt(),
              localInvoiceId: (row['local_invoice_id'] as num).toInt(),
              currentRetryCount: (row['retry_count'] as num?)?.toInt() ?? 0,
              error: errMsg,
              nowMs: nowMs,
            );
            invRetryable++;
          }
          _emit(_state.copyWith(lastError: errMsg));
          break; // Berhenti bila jaringan/server sedang bermasalah
        }

        // Sinkronkan jam dari server_time batch response
        await ClockService.instance.syncFromServer(
          serverTimeMs: _parseNullableInt(responseMap['server_time_ms']),
          serverTimeIso: responseMap['server_time']?.toString(),
        );

        final rawResults = responseMap['results'] as List;
        final byUuid = <String, Map<String, dynamic>>{};
        final positional = <Map<String, dynamic>>[];
        for (final entry in rawResults) {
          if (entry is Map) {
            final map = Map<String, dynamic>.from(entry);
            positional.add(map);
            final uuid = (map['client_tx_uuid'] ?? '').toString().trim();
            if (uuid.isNotEmpty) {
              byUuid[uuid] = map;
            }
          }
        }

        final syncedIdsThisBatch = <int>[];
        for (var i = 0; i < validItems.length; i++) {
          final row = validItems[i];
          final qId = (row['queue_id'] as num).toInt();
          final localInvId = (row['local_invoice_id'] as num).toInt();
          final uuid = (row['client_tx_uuid'] ?? '').toString().trim();
          final printedKode = (row['printed_kode'] ?? '').toString();
          final orgId = (row['organisasi_id'] as num?)?.toInt() ?? 0;
          final memberId = (row['member_id'] as num?)?.toInt();
          final prevRetry = (row['retry_count'] as num?)?.toInt() ?? 0;

          final itemRes = byUuid[uuid] ??
              (i < positional.length ? positional[i] : null);

          if (itemRes == null) {
            await _markInvoiceRetryable(
              db,
              queueId: qId,
              localInvoiceId: localInvId,
              currentRetryCount: prevRetry,
              error: 'Hasil transaksi tidak ditemukan pada respons batch.',
              nowMs: nowMs,
            );
            invRetryable++;
            continue;
          }

          final st = (itemRes['status'] ?? '').toString().trim();
          final isOk = itemRes['success'] == true ||
              st == 'synced' ||
              st == 'already_synced' ||
              st == 'synced_with_warning';

          if (isOk) {
            final warnings = <Map<String, dynamic>>[];
            if (itemRes['warnings'] is List) {
              for (final w in itemRes['warnings'] as List) {
                if (w is Map) warnings.add(Map<String, dynamic>.from(w));
              }
            }
            final finalStatus =
                (st == 'synced_with_warning' || warnings.isNotEmpty)
                    ? 'synced_with_warning'
                    : 'synced';
            final rawFinalKode = (itemRes['final_kode'] ??
                    itemRes['number'] ??
                    itemRes['nomor_invoice'] ??
                    '')
                .toString()
                .trim();
            final finalKode =
                rawFinalKode.isNotEmpty ? rawFinalKode : printedKode;
            final serverInvoiceId = (itemRes['invoice_id'] as num?)?.toInt();
            final warningsJson =
                warnings.isNotEmpty ? jsonEncode(warnings) : null;

            final loyaltyMap = itemRes['loyalty'] is Map
                ? Map<String, dynamic>.from(itemRes['loyalty'] as Map)
                : null;
            final serverEarn = (loyaltyMap?['point_earned'] as num?)?.toInt();
            final activePts = (loyaltyMap?['active_points'] as num?)?.toInt();

            await db.transaction((txn) async {
              await txn.update(
                'local_invoices',
                {
                  'server_kode': finalKode,
                  'server_invoice_id': serverInvoiceId,
                  'server_earn_points': serverEarn,
                  'sync_status': finalStatus,
                  'sync_warnings': warningsJson,
                  'last_error': null,
                  'next_retry_at': null,
                  'synced_at': nowMs,
                  'updated_at': nowMs,
                },
                where: 'local_id = ?',
                whereArgs: [localInvId],
              );
              await txn.update(
                'local_sync_queue',
                {
                  'status': 'synced',
                  'last_error': null,
                  'next_retry_at': null,
                  'updated_at': nowMs,
                },
                where: 'id = ?',
                whereArgs: [qId],
              );
              if (orgId > 0 &&
                  memberId != null &&
                  memberId > 0 &&
                  activePts != null) {
                await txn.update(
                  'local_members',
                  {'active_point': math.max(0, activePts)},
                  where: 'organisasi_id = ? AND dim_bp_id = ?',
                  whereArgs: [orgId, memberId],
                );
              }
            });

            if (finalStatus == 'synced_with_warning') {
              invWarn++;
            } else {
              invSynced++;
            }
            syncedIdsThisBatch.add(localInvId);
          } else if (st == 'failed_manual' ||
              st == 'voucher_invalid' ||
              st == 'redeem_invalid') {
            await _markInvoiceFailedManual(
              db,
              queueId: qId,
              localInvoiceId: localInvId,
              error: (itemRes['message'] ?? 'Sinkronisasi ditolak permanen.')
                  .toString(),
              nowMs: nowMs,
            );
            invManual++;
          } else {
            await _markInvoiceRetryable(
              db,
              queueId: qId,
              localInvoiceId: localInvId,
              currentRetryCount: prevRetry,
              error:
                  (itemRes['message'] ?? 'Gagal sinkronisasi, akan dicoba ulang.')
                      .toString(),
              nowMs: nowMs,
            );
            invRetryable++;
          }
        }

        for (final syncedId in syncedIdsThisBatch) {
          if (!_invoiceSyncedController.isClosed) {
            _invoiceSyncedController.add(syncedId);
          }
        }

        if (batchRows.length < maxBatchSize) {
          break;
        }
      }

      // ── Step 2: Flush local_notification_queue (hanya invoice sudah ACK) ──
      if (!pausedForAuth) {
        final notifRes = await _flushNotifications(
          db: db,
          dio: dio,
          scopedUrl: scopedUrl,
          force: force,
          nowMsOverride: nowMsOverride,
        );
        notifSent = notifRes.sent;
        notifFailed = notifRes.failed;
        if (notifRes.pausedForAuth) {
          pausedForAuth = true;
        }
      }

      // ── Step 3: Flush local_print_queue (hanya invoice sudah ACK) ─────────
      if (!pausedForAuth) {
        final printRes = await _flushPrintLogs(
          db: db,
          dio: dio,
          scopedUrl: scopedUrl,
          force: force,
          nowMsOverride: nowMsOverride,
        );
        printSent = printRes.sent;
        printFailed = printRes.failed;
        if (printRes.pausedForAuth) {
          pausedForAuth = true;
        }
      }

      // Jika berhasil menyelesaikan pass tanpa auth error, pastikan banner auth bersih
      final completedAtMs = nowMsOverride ?? DateTime.now().millisecondsSinceEpoch;
      if (!pausedForAuth) {
        _emit(
          _state.copyWith(
            isSyncing: false,
            authRequired: false,
            clearAuthError: true,
            lastSyncAtMs: completedAtMs,
          ),
        );
      } else {
        _emit(_state.copyWith(isSyncing: false));
      }
    } finally {
      await refreshCounts(baseUrlOverride: scopedUrl, dbOverride: db);
      if (_state.isSyncing) {
        _emit(_state.copyWith(isSyncing: false));
      }
    }

    return SyncRunSummary(
      invoicesSynced: invSynced,
      invoicesWithWarning: invWarn,
      invoicesFailedRetryable: invRetryable,
      invoicesFailedManual: invManual,
      notificationsSent: notifSent,
      notificationsFailed: notifFailed,
      printsSent: printSent,
      printsFailed: printFailed,
      pausedForAuth: pausedForAuth,
    );
  }

  Future<({int sent, int failed, bool pausedForAuth})> _flushNotifications({
    required Database db,
    required Dio dio,
    required String scopedUrl,
    required bool force,
    int? nowMsOverride,
  }) async {
    int sent = 0;
    int failed = 0;

    final nowMs = nowMsOverride ?? DateTime.now().millisecondsSinceEpoch;
    final rows = await db.rawQuery(
      '''
      SELECT n.id,
             n.local_invoice_id,
             n.store_id,
             n.organisasi_id,
             n.channel,
             n.recipient,
             n.payload_json,
             n.retry_count,
             i.server_kode,
             i.printed_kode,
             i.member_id AS inv_member_id,
             i.member_nama AS inv_member_nama
      FROM local_notification_queue n
      INNER JOIN local_invoices i ON i.local_id = n.local_invoice_id
      WHERE (n.base_url = '' OR n.base_url = ?)
        AND n.status IN ('queued', 'failed_retryable')
        AND (? = 1 OR n.next_retry_at IS NULL OR n.next_retry_at <= ?)
        AND i.sync_status IN ('synced', 'synced_with_warning')
      ORDER BY n.id ASC
      LIMIT ?
      ''',
      [scopedUrl, force ? 1 : 0, nowMs, maxBatchSize],
    );

    for (final row in rows) {
      final notifId = (row['id'] as num).toInt();
      final channel = (row['channel'] ?? '').toString().trim().toLowerCase();
      final storeId = (row['store_id'] as num?)?.toInt() ?? 0;
      final orgId = (row['organisasi_id'] as num?)?.toInt() ?? 0;
      final recipient = (row['recipient'] ?? '').toString().trim();
      final prevRetry = (row['retry_count'] as num?)?.toInt() ?? 0;

      final rawServerKode = (row['server_kode'] ?? '').toString().trim();
      final finalKode = rawServerKode.isNotEmpty
          ? rawServerKode
          : (row['printed_kode'] ?? '').toString().trim();

      Map<String, dynamic> payload = {};
      final rawPayload = (row['payload_json'] ?? '').toString().trim();
      if (rawPayload.isNotEmpty) {
        try {
          final decoded = jsonDecode(rawPayload);
          if (decoded is Map) payload = Map<String, dynamic>.from(decoded);
        } catch (_) {}
      }

      final memberId = (payload['member_id'] as num?)?.toInt() ??
          (row['inv_member_id'] as num?)?.toInt() ??
          0;
      final emailTarget = (payload['email']?.toString().trim().isNotEmpty == true)
          ? payload['email'].toString().trim()
          : recipient;
      final namaTarget = (payload['nama']?.toString().trim().isNotEmpty == true)
          ? payload['nama'].toString().trim()
          : (row['inv_member_nama'] ?? '').toString().trim();

      if (finalKode.isEmpty || (channel != 'wa' && channel != 'email')) {
        await db.update(
          'local_notification_queue',
          {
            'status': 'failed_permanent',
            'last_error': 'Channel atau nomor invoice tidak valid.',
            'updated_at': nowMs,
          },
          where: 'id = ?',
          whereArgs: [notifId],
        );
        failed++;
        continue;
      }

      await db.update(
        'local_notification_queue',
        {'status': 'sending', 'updated_at': nowMs},
        where: 'id = ?',
        whereArgs: [notifId],
      );

      final formFields = <String, dynamic>{
        'action': channel == 'wa' ? 'kirimWA' : 'kirimEmail',
        'number': finalKode,
        'store_id': storeId.toString(),
        'organisasi_id': orgId.toString(),
        if (memberId > 0) 'member_id': memberId.toString(),
        if (channel == 'email' && emailTarget.isNotEmpty) 'email': emailTarget,
        if (channel == 'email' && namaTarget.isNotEmpty) 'nama': namaTarget,
      };

      Map<String, dynamic>? respMap;
      int? statusCode;
      String? errMsg;
      bool authExpired = false;
      String? authMsg;

      try {
        final resp = await dio.post(
          '/penjualan.php',
          data: FormData.fromMap(formFields),
          options: Options(
            sendTimeout: const Duration(seconds: 20),
            receiveTimeout: const Duration(seconds: 35),
            extra: const {'suppress_auto_logout': true},
          ),
        );
        statusCode = resp.statusCode;
        respMap = _parseResponseMap(resp.data);
        if (ApiService.isTokenExpiredResponse(
          respMap ?? resp.data,
          statusCode: statusCode,
        )) {
          authExpired = true;
          authMsg = respMap?['message']?.toString();
        }
      } on DioException catch (e) {
        statusCode = e.response?.statusCode;
        final errMap = _parseResponseMap(e.response?.data);
        if (ApiService.isTokenExpiredResponse(
          errMap ?? e.response?.data,
          statusCode: statusCode,
        )) {
          authExpired = true;
          authMsg = errMap?['message']?.toString();
        } else {
          errMsg = errMap?['message']?.toString().isNotEmpty == true
              ? errMap!['message'].toString()
              : (e.message ?? 'Gagal mengirim notifikasi $channel.');
        }
      } catch (e) {
        errMsg = 'Gagal mengirim notifikasi $channel: $e';
      }

      if (authExpired) {
        await db.update(
          'local_notification_queue',
          {'status': 'queued', 'updated_at': nowMs},
          where: 'id = ?',
          whereArgs: [notifId],
        );
        markAuthRequired(authMsg);
        return (sent: sent, failed: failed, pausedForAuth: true);
      }

      final isSuccess = respMap != null &&
          (respMap['success'] == true ||
              respMap['success'] == 1 ||
              respMap['success'] == 'true');

      if (isSuccess) {
        await db.update(
          'local_notification_queue',
          {
            'status': 'sent',
            'last_error': null,
            'next_retry_at': null,
            'updated_at': nowMs,
          },
          where: 'id = ?',
          whereArgs: [notifId],
        );
        sent++;
      } else {
        final message = errMsg ??
            respMap?['message']?.toString() ??
            'Gagal mengirim notifikasi $channel.';
        final isPermanent = _isPermanentNotificationError(message);
        final nextRetryCount = prevRetry + 1;

        if (isPermanent || nextRetryCount >= maxSideEffectRetries) {
          await db.update(
            'local_notification_queue',
            {
              'status': isPermanent ? 'failed_permanent' : 'failed_manual',
              'retry_count': nextRetryCount,
              'next_retry_at': null,
              'last_error': message,
              'updated_at': nowMs,
            },
            where: 'id = ?',
            whereArgs: [notifId],
          );
        } else {
          final nextRetryAt =
              nowMs + backoffForRetry(nextRetryCount).inMilliseconds;
          await db.update(
            'local_notification_queue',
            {
              'status': 'failed_retryable',
              'retry_count': nextRetryCount,
              'next_retry_at': nextRetryAt,
              'last_error': message,
              'updated_at': nowMs,
            },
            where: 'id = ?',
            whereArgs: [notifId],
          );
        }
        failed++;
      }
    }

    return (sent: sent, failed: failed, pausedForAuth: false);
  }

  Future<({int sent, int failed, bool pausedForAuth})> _flushPrintLogs({
    required Database db,
    required Dio dio,
    required String scopedUrl,
    required bool force,
    int? nowMsOverride,
  }) async {
    int sent = 0;
    int failed = 0;

    final nowMs = nowMsOverride ?? DateTime.now().millisecondsSinceEpoch;
    final rows = await db.rawQuery(
      '''
      SELECT p.id,
             p.user_id,
             p.printed_at,
             p.retry_count,
             i.server_kode,
             i.printed_kode
      FROM local_print_queue p
      INNER JOIN local_invoices i ON i.local_id = p.local_invoice_id
      WHERE (p.base_url = '' OR p.base_url = ?)
        AND p.status IN ('queued', 'failed_retryable')
        AND (? = 1 OR p.next_retry_at IS NULL OR p.next_retry_at <= ?)
        AND i.sync_status IN ('synced', 'synced_with_warning')
      ORDER BY p.id ASC
      LIMIT ?
      ''',
      [scopedUrl, force ? 1 : 0, nowMs, maxBatchSize],
    );

    for (final row in rows) {
      final printId = (row['id'] as num).toInt();
      final userId = (row['user_id'] as num?)?.toInt() ?? 0;
      final printedAt = (row['printed_at'] ?? '').toString().trim();
      final prevRetry = (row['retry_count'] as num?)?.toInt() ?? 0;

      final rawServerKode = (row['server_kode'] ?? '').toString().trim();
      final finalKode = rawServerKode.isNotEmpty
          ? rawServerKode
          : (row['printed_kode'] ?? '').toString().trim();

      if (finalKode.isEmpty) {
        await db.update(
          'local_print_queue',
          {
            'status': 'failed_permanent',
            'last_error': 'Kode invoice kosong.',
            'updated_at': nowMs,
          },
          where: 'id = ?',
          whereArgs: [printId],
        );
        failed++;
        continue;
      }

      await db.update(
        'local_print_queue',
        {'status': 'sending', 'updated_at': nowMs},
        where: 'id = ?',
        whereArgs: [printId],
      );

      Map<String, dynamic>? respMap;
      int? statusCode;
      String? errMsg;
      bool authExpired = false;
      String? authMsg;

      try {
        final resp = await dio.post(
          '/penjualan.php',
          data: FormData.fromMap({
            'action': 'trackPrint',
            'kode': finalKode,
            if (userId > 0) 'user_id': userId.toString(),
            if (printedAt.isNotEmpty) 'printed_at': printedAt,
          }),
          options: Options(
            sendTimeout: const Duration(seconds: 15),
            receiveTimeout: const Duration(seconds: 20),
            extra: const {'suppress_auto_logout': true},
          ),
        );
        statusCode = resp.statusCode;
        respMap = _parseResponseMap(resp.data);
        if (ApiService.isTokenExpiredResponse(
          respMap ?? resp.data,
          statusCode: statusCode,
        )) {
          authExpired = true;
          authMsg = respMap?['message']?.toString();
        }
      } on DioException catch (e) {
        statusCode = e.response?.statusCode;
        final errMap = _parseResponseMap(e.response?.data);
        if (ApiService.isTokenExpiredResponse(
          errMap ?? e.response?.data,
          statusCode: statusCode,
        )) {
          authExpired = true;
          authMsg = errMap?['message']?.toString();
        } else {
          errMsg = errMap?['message']?.toString().isNotEmpty == true
              ? errMap!['message'].toString()
              : (e.message ?? 'Gagal sync trackPrint.');
        }
      } catch (e) {
        errMsg = 'Gagal sync trackPrint: $e';
      }

      if (authExpired) {
        await db.update(
          'local_print_queue',
          {'status': 'queued', 'updated_at': nowMs},
          where: 'id = ?',
          whereArgs: [printId],
        );
        markAuthRequired(authMsg);
        return (sent: sent, failed: failed, pausedForAuth: true);
      }

      final isSuccess = respMap != null &&
          (respMap['success'] == true ||
              respMap['success'] == 1 ||
              respMap['success'] == 'true');

      if (isSuccess) {
        await db.update(
          'local_print_queue',
          {
            'status': 'sent',
            'last_error': null,
            'next_retry_at': null,
            'updated_at': nowMs,
          },
          where: 'id = ?',
          whereArgs: [printId],
        );
        sent++;
      } else {
        final message =
            errMsg ?? respMap?['message']?.toString() ?? 'trackPrint gagal.';
        final nextRetryCount = prevRetry + 1;
        if (nextRetryCount >= maxSideEffectRetries) {
          await db.update(
            'local_print_queue',
            {
              'status': 'failed_manual',
              'retry_count': nextRetryCount,
              'next_retry_at': null,
              'last_error': message,
              'updated_at': nowMs,
            },
            where: 'id = ?',
            whereArgs: [printId],
          );
        } else {
          final nextRetryAt =
              nowMs + backoffForRetry(nextRetryCount).inMilliseconds;
          await db.update(
            'local_print_queue',
            {
              'status': 'failed_retryable',
              'retry_count': nextRetryCount,
              'next_retry_at': nextRetryAt,
              'last_error': message,
              'updated_at': nowMs,
            },
            where: 'id = ?',
            whereArgs: [printId],
          );
        }
        failed++;
      }
    }

    return (sent: sent, failed: failed, pausedForAuth: false);
  }

  Future<void> _revertInvoicesToPendingForAuth(
    Database db,
    List<Map<String, Object?>> rows,
    int nowMs,
  ) async {
    await db.transaction((txn) async {
      for (final row in rows) {
        final qId = (row['queue_id'] as num).toInt();
        final invId = (row['local_invoice_id'] as num).toInt();
        await txn.update(
          'local_sync_queue',
          {'status': 'pending', 'updated_at': nowMs},
          where: 'id = ?',
          whereArgs: [qId],
        );
        await txn.update(
          'local_invoices',
          {'sync_status': 'pending', 'updated_at': nowMs},
          where: 'local_id = ?',
          whereArgs: [invId],
        );
      }
    });
  }

  Future<void> _markInvoiceRetryable(
    Database db, {
    required int queueId,
    required int localInvoiceId,
    required int currentRetryCount,
    required String error,
    required int nowMs,
  }) async {
    final nextRetry = currentRetryCount + 1;
    final nextRetryAt = nowMs + backoffForRetry(nextRetry).inMilliseconds;
    await db.transaction((txn) async {
      await txn.update(
        'local_sync_queue',
        {
          'status': 'failed_retryable',
          'retry_count': nextRetry,
          'next_retry_at': nextRetryAt,
          'last_error': error,
          'updated_at': nowMs,
        },
        where: 'id = ?',
        whereArgs: [queueId],
      );
      await txn.update(
        'local_invoices',
        {
          'sync_status': 'failed_retryable',
          'retry_count': nextRetry,
          'next_retry_at': nextRetryAt,
          'last_error': error,
          'updated_at': nowMs,
        },
        where: 'local_id = ?',
        whereArgs: [localInvoiceId],
      );
    });
  }

  Future<void> _markInvoiceFailedManual(
    Database db, {
    required int queueId,
    required int localInvoiceId,
    required String error,
    required int nowMs,
  }) async {
    await db.transaction((txn) async {
      await txn.update(
        'local_sync_queue',
        {
          'status': 'failed_manual',
          'next_retry_at': null,
          'last_error': error,
          'updated_at': nowMs,
        },
        where: 'id = ?',
        whereArgs: [queueId],
      );
      await txn.update(
        'local_invoices',
        {
          'sync_status': 'failed_manual',
          'next_retry_at': null,
          'last_error': error,
          'updated_at': nowMs,
        },
        where: 'local_id = ?',
        whereArgs: [localInvoiceId],
      );
    });
  }

  static bool _isPermanentNotificationError(String rawMessage) {
    final msg = rawMessage.toLowerCase();
    return msg.contains('wa tidak aktif') ||
        msg.contains('no wa ga valid') ||
        msg.contains('member kosong') ||
        msg.contains('format email tidak valid') ||
        msg.contains('alamat email tujuan kosong') ||
        msg.contains('nomor invoice kosong');
  }

  static Future<String> _safeGetToken() async {
    try {
      return (await SessionService.getToken()) ?? '';
    } catch (_) {
      return '';
    }
  }

  static Map<String, dynamic>? _parseResponseMap(dynamic raw) {
    if (raw is Map<String, dynamic>) return raw;
    if (raw is Map) return Map<String, dynamic>.from(raw);
    if (raw is String && raw.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) return decoded;
        if (decoded is Map) return Map<String, dynamic>.from(decoded);
      } catch (_) {}
    }
    return null;
  }

  static int? _parseNullableInt(dynamic v) {
    if (v == null) return null;
    if (v is num) return v.toInt();
    return int.tryParse(v.toString());
  }

  /// Reset seluruh state & timer internal (khusus unit test).
  @visibleForTesting
  Future<void> resetForTesting() async {
    _periodicTimer?.cancel();
    _periodicTimer = null;
    await _connectivitySub?.cancel();
    _connectivitySub = null;
    if (_lifecycleObserved) {
      try {
        WidgetsBinding.instance.removeObserver(this);
      } catch (_) {}
      _lifecycleObserved = false;
    }
    _started = false;
    _recoveredOnStartup = false;
    _inFlightSync = null;
    _rerunRequested = false;
    _rerunForce = false;
    _emit(const SyncEngineState());
  }
}

/// Riverpod provider untuk status reaktif `SyncEngine` (dipakai banner re-login,
/// chip status sync Phase 5, dan halaman `SyncQueueScreen`).
final syncEngineStateProvider = StreamProvider<SyncEngineState>((ref) async* {
  yield SyncEngine.instance.state;
  yield* SyncEngine.instance.stateStream;
});
