import 'dart:async';
import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../services/api_service.dart';
import '../services/connectivity_service.dart';
import 'clock_service.dart';
import 'local_database.dart';

class SyncQueueSummary {
  final int pendingCount;
  final int syncingCount;
  final int syncedCount;
  final int warningCount;
  final int quarantinedCount;
  final int failedCount;
  final int queuedNotifCount;
  final int queuedPrintCount;
  final bool isSyncing;
  final bool authRequired;
  final String? lastError;
  final int? lastSyncAtMs;

  const SyncQueueSummary({
    this.pendingCount = 0,
    this.syncingCount = 0,
    this.syncedCount = 0,
    this.warningCount = 0,
    this.quarantinedCount = 0,
    this.failedCount = 0,
    this.queuedNotifCount = 0,
    this.queuedPrintCount = 0,
    this.isSyncing = false,
    this.authRequired = false,
    this.lastError,
    this.lastSyncAtMs,
  });

  int get unsyncedCount => pendingCount + syncingCount + failedCount;
  int get attentionCount =>
      pendingCount + syncingCount + failedCount + quarantinedCount;
  bool get hasPendingWork =>
      unsyncedCount > 0 || queuedNotifCount > 0 || queuedPrintCount > 0;
}

/// Mesin sinkronisasi background FIFO + Mutex + Exponential Backoff (Phase 4 / F2-1).
///
/// Jaminan utama:
/// - Single-flight mutex (hanya 1 worker berjalan sekaligus).
/// - Startup recovery otomatis (`syncing` -> `pending`).
/// - Urutan FIFO (`ORDER BY id ASC`), batch maks 20 transaksi per request.
/// - Propagasi `server_kode` (termasuk rename `-R1`) ke `local_notification_queue`
///   dan `local_print_queue`.
/// - Token expired (`401` / `TOKEN_EXPIRED`) mem-pause worker dengan flag `authRequired`
///   **tanpa** menghapus SQLite atau menendang kasir dari layar POS.
/// - Tetap menghabiskan outbox lokal walau `offline_first_enabled` dimatikan di server (kill-switch).
class SyncEngine {
  SyncEngine._();

  static final SyncEngine instance = SyncEngine._();

  static const int maxBatchSize = 20;
  static const List<int> backoffSeconds = [5, 15, 30, 60, 300];
  static const int maxNotifRetries = 8;
  static const int pruneAfterDays = 30;

  final StreamController<SyncQueueSummary> _summaryController =
      StreamController<SyncQueueSummary>.broadcast();

  StreamSubscription<bool>? _connSub;
  Timer? _periodicTimer;
  bool _started = false;
  bool _isRunning = false;
  bool _rerunRequested = false;
  bool _authRequired = false;
  String? _lastError;
  int? _lastSyncAtMs;
  SyncQueueSummary _latestSummary = const SyncQueueSummary();

  Stream<SyncQueueSummary> get onSummaryChanged => _summaryController.stream;
  SyncQueueSummary get latestSummary => _latestSummary;
  bool get isRunning => _isRunning;
  bool get authRequired => _authRequired;

  /// Mulai listener konektivitas + timer periodik 45 detik + recovery startup.
  Future<void> start() async {
    if (_started) return;
    _started = true;

    await recoverStuckSyncing();
    await refreshSummary();

    await ConnectivityService.instance.init();
    _connSub?.cancel();
    _connSub = ConnectivityService.instance.onStatusChanged.listen((online) {
      if (online && !_authRequired) {
        unawaited(triggerSync());
      }
    });

    _periodicTimer?.cancel();
    _periodicTimer = Timer.periodic(const Duration(seconds: 45), (_) {
      if (!_authRequired && ConnectivityService.instance.isOnline) {
        unawaited(triggerSync());
      }
    });

    if (ConnectivityService.instance.isOnline) {
      unawaited(triggerSync());
    }
  }

  /// Dipanggil setelah user berhasil login ulang -> buka pause authRequired & lanjut sync.
  Future<void> onReauthenticated({bool triggerSyncAfter = true}) async {
    _authRequired = false;
    _lastError = null;
    await refreshSummary();
    if (triggerSyncAfter && ConnectivityService.instance.isOnline) {
      unawaited(triggerSync());
    }
  }

  /// Recovery otomatis saat startup: kembalikan baris yang macet di `syncing`
  /// (akibat crash / kill app di tengah upload) menjadi `pending`.
  Future<void> recoverStuckSyncing() async {
    try {
      final db = await LocalDatabase.instance.ensureInitialized();
      if (db == null) return;
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      await db.update(
        'local_sync_queue',
        {'status': 'pending', 'updated_at': nowMs},
        where: "status = 'syncing'",
      );
      await db.update(
        'local_invoices',
        {'sync_status': 'pending', 'updated_at': nowMs},
        where: "sync_status = 'syncing'",
      );
    } catch (e) {
      debugPrint('[SyncEngine] recoverStuckSyncing error: $e');
    }
  }

  /// Trigger sync non-blocking (fire-and-forget); aman dipanggil berulang kali.
  Future<SyncQueueSummary> triggerSync({
    bool ignoreBackoff = false,
    Dio? dioOverride,
  }) async {
    if (!ignoreBackoff &&
        dioOverride == null &&
        !ConnectivityService.instance.isOnline) {
      return refreshSummary();
    }
    if (_authRequired && !ignoreBackoff) {
      return refreshSummary();
    }
    if (_isRunning) {
      _rerunRequested = true;
      return _latestSummary;
    }

    _isRunning = true;
    // C7: Karena _isRunning memegang single-flight mutex, setiap baris yang
    // masih berstatus 'syncing' di awal siklus adalah sisa tertinggal (mis. dari
    // update versi lama / gangguan) -> pulihkan segera tanpa tunggu restart.
    await recoverStuckSyncing();
    await refreshSummary();

    try {
      do {
        _rerunRequested = false;
        if (_authRequired && !ignoreBackoff) break;
        if (ignoreBackoff) _authRequired = false;

        final dio = dioOverride ?? ApiService.getDio(autoLogoutOn401: false);
        await _processInvoiceBatch(dio, ignoreBackoff: ignoreBackoff);
        if (_authRequired) break;

        await _processNotificationQueue(dio, ignoreBackoff: ignoreBackoff);
        if (_authRequired) break;

        await _processPrintQueue(dio, ignoreBackoff: ignoreBackoff);
        if (_authRequired) break;

        await pruneOldSyncedInvoices();
        await pruneStaleLocalPii();
      } while (_rerunRequested && !_authRequired);

      _lastSyncAtMs = DateTime.now().millisecondsSinceEpoch;
    } catch (e) {
      _lastError = e.toString();
      debugPrint('[SyncEngine] run error: $e');
    } finally {
      _isRunning = false;
      await refreshSummary();
    }
    return _latestSummary;
  }

  /// Paksa sinkronisasi sekarang (mengabaikan timer backoff, untuk tombol "Sync Sekarang"
  /// dan Guard Tutup Shift).
  Future<SyncQueueSummary> syncNow({Dio? dioOverride}) {
    return triggerSync(ignoreBackoff: true, dioOverride: dioOverride);
  }

  /// Tunggu singkat (default 3 detik) hingga transaksi dengan [clientTxUuid]
  /// di-ACK server — dipakai oleh Smart Email Manual Dialog.
  Future<Map<String, dynamic>?> waitForInvoiceSync(
    String clientTxUuid, {
    Duration timeout = const Duration(seconds: 3),
    Dio? dioOverride,
  }) async {
    final clean = clientTxUuid.trim();
    if (clean.isEmpty) return null;

    if (ConnectivityService.instance.isOnline) {
      unawaited(triggerSync(ignoreBackoff: true, dioOverride: dioOverride));
    }

    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      final db = await LocalDatabase.instance.ensureInitialized();
      if (db == null) return null;
      final rows = await db.query(
        'local_invoices',
        where: 'client_tx_uuid = ?',
        whereArgs: [clean],
        limit: 1,
      );
      if (rows.isNotEmpty) {
        final st = (rows.first['sync_status'] ?? '').toString();
        if (st == 'synced' || st == 'synced_with_warning') {
          return Map<String, dynamic>.from(rows.first);
        }
        if (st == 'quarantined' ||
            st == 'quarantined_rejected' ||
            st == 'failed_manual') {
          return Map<String, dynamic>.from(rows.first);
        }
      }
      await Future.delayed(const Duration(milliseconds: 250));
    }
    return null;
  }

  /// Reset item gagal (`failed_manual` / `failed_retryable`) kembali ke `pending` lalu sync.
  Future<void> retryInvoice(int localInvoiceId, {Dio? dioOverride}) async {
    final db = await LocalDatabase.instance.ensureInitialized();
    if (db == null) return;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    await db.transaction((txn) async {
      await txn.update(
        'local_sync_queue',
        {
          'status': 'pending',
          'next_retry_at': null,
          'last_error': null,
          'updated_at': nowMs,
        },
        where: 'local_invoice_id = ?',
        whereArgs: [localInvoiceId],
      );
      await txn.update(
        'local_invoices',
        {
          'sync_status': 'pending',
          'next_retry_at': null,
          'last_error': null,
          'updated_at': nowMs,
        },
        where: 'local_id = ?',
        whereArgs: [localInvoiceId],
      );
    });
    await refreshSummary();
    unawaited(syncNow(dioOverride: dioOverride));
  }

  /// Hitung jumlah transaksi lokal yang belum tersinkronisasi (untuk Guard Tutup Shift & Logout).
  Future<int> getUnsyncedCount({int? storeId}) async {
    final db = await LocalDatabase.instance.ensureInitialized();
    if (db == null) return 0;
    final where = storeId != null && storeId > 0
        ? "store_id = ? AND status IN ('pending', 'syncing', 'failed_retryable', 'failed_manual')"
        : "status IN ('pending', 'syncing', 'failed_retryable', 'failed_manual')";
    final args = storeId != null && storeId > 0 ? [storeId] : null;
    final rows = await db.rawQuery(
      'SELECT COUNT(*) AS cnt FROM local_sync_queue WHERE $where',
      args,
    );
    return (rows.first['cnt'] as num?)?.toInt() ?? 0;
  }

  /// Export seluruh antrean lokal & transaksi karantina/gagal menjadi JSON terstruktur
  /// untuk backup darurat via `share_plus`.
  Future<String> exportQueueBackupJson({int? storeId}) async {
    final db = await LocalDatabase.instance.ensureInitialized();
    if (db == null) return '{}';
    final whereInv = storeId != null && storeId > 0 ? 'store_id = ?' : null;
    final argsInv = storeId != null && storeId > 0 ? [storeId] : null;

    final invoices = await db.query(
      'local_invoices',
      where: whereInv,
      whereArgs: argsInv,
      orderBy: 'local_id DESC',
      limit: 500,
    );
    final queue = await db.query(
      'local_sync_queue',
      where: whereInv,
      whereArgs: argsInv,
      orderBy: 'id ASC',
    );
    final notifs = await db.query(
      'local_notification_queue',
      where: whereInv,
      whereArgs: argsInv,
      orderBy: 'id ASC',
    );
    final clockLogs = await db.query(
      'local_clock_audit_log',
      orderBy: 'id DESC',
      limit: 100,
    );

    // F3-8: Redact field PII & token perangkat pada ekspor backup JSON
    final safeInvoices = invoices.map((row) {
      final m = Map<String, dynamic>.from(row);
      final st = (m['sync_status'] ?? '').toString();
      m['member_telp'] = LocalDatabase.maskPhone((m['member_telp'] ?? '').toString());
      m['member_email'] = LocalDatabase.maskEmail((m['member_email'] ?? '').toString());
      m.remove('device_token');
      if (st == 'synced' || st == 'synced_with_warning') {
        m['payload_json'] = null;
      }
      return m;
    }).toList();

    final safeNotifs = notifs.map((row) {
      final m = Map<String, dynamic>.from(row);
      final rec = (m['recipient'] ?? '').toString().trim();
      if (rec.isNotEmpty) {
        m['recipient'] = rec.contains('@')
            ? LocalDatabase.maskEmail(rec)
            : LocalDatabase.maskPhone(rec);
      }
      return m;
    }).toList();

    return const JsonEncoder.withIndent('  ').convert({
      'exported_at': DateTime.now().toIso8601String(),
      'store_id': storeId,
      'queue_count': queue.length,
      'invoice_count': safeInvoices.length,
      'sync_queue': queue,
      'notification_queue': safeNotifs,
      'clock_audit_log': clockLogs,
      'invoices': safeInvoices,
    });
  }

  /// F3-8: Jalankan pembersihan PII berkala (TTL `local_members` 7 hari,
  /// hapus `payload_json`/PII pasca-sync pada `local_invoices` & `local_notification_queue`).
  Future<Map<String, int>> pruneStaleLocalPii({int? nowMsOverride}) async {
    try {
      final db = await LocalDatabase.instance.ensureInitialized();
      if (db == null) return const {};
      return LocalDatabase.pruneLocalPii(db, nowMsOverride: nowMsOverride);
    } catch (_) {
      return const {};
    }
  }

  /// Hapus otomatis `local_invoices` berstatus `synced`/`synced_with_warning` > 30 hari
  /// yang tidak lagi punya antrean notif/print tertunda.
  Future<int> pruneOldSyncedInvoices() async {
    try {
      final db = await LocalDatabase.instance.ensureInitialized();
      if (db == null) return 0;
      final cutoffMs = DateTime.now()
          .subtract(const Duration(days: pruneAfterDays))
          .millisecondsSinceEpoch;
      final candidates = await db.rawQuery('''
        SELECT li.local_id
        FROM local_invoices li
        WHERE li.sync_status IN ('synced', 'synced_with_warning')
          AND li.synced_at IS NOT NULL
          AND li.synced_at < ?
          AND NOT EXISTS (
            SELECT 1 FROM local_notification_queue n
            WHERE n.local_invoice_id = li.local_id AND n.status = 'queued'
          )
          AND NOT EXISTS (
            SELECT 1 FROM local_print_queue p
            WHERE p.local_invoice_id = li.local_id AND p.status = 'queued'
          )
        LIMIT 100
      ''', [cutoffMs]);
      if (candidates.isEmpty) return 0;

      final ids = candidates
          .map((r) => (r['local_id'] as num?)?.toInt() ?? 0)
          .where((id) => id > 0)
          .toList();
      if (ids.isEmpty) return 0;

      final ph = List.filled(ids.length, '?').join(',');
      await db.transaction((txn) async {
        await txn.delete('local_invoice_items',
            where: 'local_invoice_id IN ($ph)', whereArgs: ids);
        await txn.delete('local_invoice_kemasan',
            where: 'local_invoice_id IN ($ph)', whereArgs: ids);
        await txn.delete('local_sync_queue',
            where: 'local_invoice_id IN ($ph)', whereArgs: ids);
        await txn.delete('local_notification_queue',
            where: 'local_invoice_id IN ($ph)', whereArgs: ids);
        await txn.delete('local_print_queue',
            where: 'local_invoice_id IN ($ph)', whereArgs: ids);
        await txn.delete('local_invoices',
            where: 'local_id IN ($ph)', whereArgs: ids);
      });
      return ids.length;
    } catch (_) {
      return 0;
    }
  }

  Future<SyncQueueSummary> refreshSummary({int? storeId}) async {
    try {
      final db = await LocalDatabase.instance.ensureInitialized();
      if (db == null) return _latestSummary;

      final whereStore =
          storeId != null && storeId > 0 ? 'WHERE store_id = ?' : '';
      final args = storeId != null && storeId > 0 ? [storeId] : null;

      final invRows = await db.rawQuery(
        'SELECT sync_status, COUNT(*) AS cnt FROM local_invoices $whereStore GROUP BY sync_status',
        args,
      );
      int pending = 0, syncing = 0, synced = 0, warning = 0, quarantined = 0, failed = 0;
      for (final r in invRows) {
        final st = (r['sync_status'] ?? '').toString();
        final c = (r['cnt'] as num?)?.toInt() ?? 0;
        switch (st) {
          case 'pending':
          case 'failed_retryable':
            pending += c;
            break;
          case 'syncing':
            syncing += c;
            break;
          case 'synced':
            synced += c;
            break;
          case 'synced_with_warning':
            warning += c;
            break;
          case 'quarantined':
          case 'quarantined_rejected':
            quarantined += c;
            break;
          case 'failed_manual':
            failed += c;
            break;
        }
      }

      final notifRows = await db.rawQuery(
        storeId != null && storeId > 0
            ? "SELECT COUNT(*) AS cnt FROM local_notification_queue WHERE store_id = ? AND status = 'queued'"
            : "SELECT COUNT(*) AS cnt FROM local_notification_queue WHERE status = 'queued'",
        args,
      );
      final printRows = await db.rawQuery(
        storeId != null && storeId > 0
            ? "SELECT COUNT(*) AS cnt FROM local_print_queue WHERE store_id = ? AND status = 'queued'"
            : "SELECT COUNT(*) AS cnt FROM local_print_queue WHERE status = 'queued'",
        args,
      );

      _latestSummary = SyncQueueSummary(
        pendingCount: pending,
        syncingCount: syncing,
        syncedCount: synced,
        warningCount: warning,
        quarantinedCount: quarantined,
        failedCount: failed,
        queuedNotifCount: (notifRows.first['cnt'] as num?)?.toInt() ?? 0,
        queuedPrintCount: (printRows.first['cnt'] as num?)?.toInt() ?? 0,
        isSyncing: _isRunning,
        authRequired: _authRequired,
        lastError: _lastError,
        lastSyncAtMs: _lastSyncAtMs,
      );
      if (!_summaryController.isClosed) {
        _summaryController.add(_latestSummary);
      }
    } catch (e) {
      debugPrint('[SyncEngine] refreshSummary error: $e');
    }
    return _latestSummary;
  }

  // ============================================================
  // INTERNAL: INVOICE BATCH SYNC
  // ============================================================

  Future<void> _processInvoiceBatch(
    Dio dio, {
    required bool ignoreBackoff,
  }) async {
    final db = await LocalDatabase.instance.ensureInitialized();
    if (db == null) return;

    while (true) {
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final dueRows = await db.rawQuery('''
        SELECT q.id AS queue_id, q.local_invoice_id, q.client_tx_uuid, q.retry_count,
               li.payload_json, li.printed_kode
        FROM local_sync_queue q
        INNER JOIN local_invoices li ON li.local_id = q.local_invoice_id
        WHERE q.status IN ('pending', 'failed_retryable')
          ${ignoreBackoff ? '' : 'AND (q.next_retry_at IS NULL OR q.next_retry_at <= ?)'}
        ORDER BY q.id ASC
        LIMIT ?
      ''', ignoreBackoff ? [maxBatchSize] : [nowMs, maxBatchSize]);

      if (dueRows.isEmpty) break;

      final queueIds = <int>[];
      final invIds = <int>[];
      final txPayloads = <Map<String, dynamic>>[];
      final rowByUuid = <String, Map<String, Object?>>{};

      for (final row in dueRows) {
        final qId = (row['queue_id'] as num).toInt();
        final invId = (row['local_invoice_id'] as num).toInt();
        final uuid = (row['client_tx_uuid'] ?? '').toString();
        final rawPayload = (row['payload_json'] ?? '').toString();
        Map<String, dynamic>? parsed;
        try {
          final dec = jsonDecode(rawPayload);
          if (dec is Map) parsed = Map<String, dynamic>.from(dec);
        } catch (_) {}

        if (parsed == null) {
          await _markManualFailure(
            db,
            queueId: qId,
            localInvoiceId: invId,
            error: 'Payload JSON lokal rusak.',
          );
          continue;
        }
        queueIds.add(qId);
        invIds.add(invId);
        txPayloads.add(parsed);
        rowByUuid[uuid] = row;
      }

      if (txPayloads.isEmpty) break;

      // Tandai sedang syncing
      final phQ = List.filled(queueIds.length, '?').join(',');
      final phI = List.filled(invIds.length, '?').join(',');
      await db.transaction((txn) async {
        await txn.rawUpdate(
          "UPDATE local_sync_queue SET status = 'syncing', updated_at = ? WHERE id IN ($phQ)",
          [nowMs, ...queueIds],
        );
        await txn.rawUpdate(
          "UPDATE local_invoices SET sync_status = 'syncing', updated_at = ? WHERE local_id IN ($phI)",
          [nowMs, ...invIds],
        );
      });

      Map<String, dynamic>? respMap;
      try {
        final resp = await dio.post(
          '/penjualan.php',
          data: FormData.fromMap({
            'action': 'syncOfflineBatch',
            'transactions': jsonEncode(txPayloads),
          }),
          options: Options(receiveTimeout: const Duration(seconds: 40)),
        );
        respMap = _parseMap(resp.data);
      } on DioException catch (e) {
        final status = e.response?.statusCode;
        final errMap = _parseMap(e.response?.data);
        if (_isAuthExpiredError(status, errMap)) {
          await _pauseForAuthExpired(db, queueIds, invIds,
              errMap?['message']?.toString() ?? 'Sesi login berakhir.');
          return;
        }
        await _scheduleBatchRetry(
          db,
          dueRows,
          e.message ?? 'Gagal menghubungi server.',
        );
        return;
      } catch (e) {
        await _scheduleBatchRetry(db, dueRows, e.toString());
        return;
      }

      if (respMap == null) {
        await _scheduleBatchRetry(db, dueRows, 'Respons syncOfflineBatch tidak valid.');
        return;
      }
      if (_isAuthExpiredError(null, respMap)) {
        await _pauseForAuthExpired(db, queueIds, invIds,
            respMap['message']?.toString() ?? 'Sesi login berakhir.');
        return;
      }
      if (respMap['success'] != true || respMap['results'] is! List) {
        await _scheduleBatchRetry(
          db,
          dueRows,
          (respMap['message'] ?? 'Sync batch ditolak server.').toString(),
        );
        return;
      }

      // Sinkronkan waktu server dari respons batch
      await ClockService.instance.syncFromServer(
        serverTimeMs: (respMap['server_time_ms'] as num?)?.toInt(),
        serverTimeIso: respMap['server_time']?.toString(),
      );

      final results = (respMap['results'] as List)
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();

      final doneMs = DateTime.now().millisecondsSinceEpoch;
      final handledUuids = <String>{};

      // C7: Pemetaan hasil batch WAJIB murni berdasarkan client_tx_uuid (TANPA
      // fallback indeks agar tidak pernah salah menandai baris transaksi lain).
      for (var i = 0; i < results.length; i++) {
        final itemRes = results[i];
        final uuid = (itemRes['client_tx_uuid'] ?? '').toString().trim();
        if (uuid.isEmpty) {
          debugPrint(
            '[SyncEngine] Abaikan hasil batch indeks $i tanpa client_tx_uuid.',
          );
          continue;
        }
        final row = rowByUuid[uuid];
        if (row == null) {
          debugPrint(
            '[SyncEngine] Abaikan hasil batch dengan UUID tak dikenal: $uuid',
          );
          continue;
        }
        if (!handledUuids.add(uuid)) {
          debugPrint(
            '[SyncEngine] Abaikan hasil batch duplikat untuk UUID: $uuid',
          );
          continue;
        }

        final qId = (row['queue_id'] as num).toInt();
        final invId = (row['local_invoice_id'] as num).toInt();
        final prevRetries = (row['retry_count'] as num?)?.toInt() ?? 0;
        final status = (itemRes['status'] ?? '').toString();

        if (itemRes['success'] == true ||
            status == 'synced' ||
            status == 'already_synced' ||
            status == 'synced_with_warning') {
          final finalKode = (itemRes['final_kode'] ??
                  itemRes['nomor_invoice'] ??
                  row['printed_kode'])
              .toString()
              .trim();
          final serverInvId = (itemRes['invoice_id'] as num?)?.toInt();
          final serverEarn = (itemRes['loyalty'] is Map)
              ? ((itemRes['loyalty'] as Map)['point_earned'] as num?)?.toInt()
              : null;
          final warningsList = itemRes['warnings'];
          final hasWarnings =
              warningsList is List && warningsList.isNotEmpty;
          final invSyncStatus = (status == 'synced_with_warning' || hasWarnings)
              ? 'synced_with_warning'
              : 'synced';

          await db.transaction((txn) async {
            await txn.update(
              'local_invoices',
              {
                'server_kode': finalKode,
                'server_invoice_id': serverInvId,
                if (serverEarn != null) 'server_earn_points': serverEarn,
                'sync_status': invSyncStatus,
                'sync_warnings': hasWarnings ? jsonEncode(warningsList) : null,
                // F3-8: Hapus payload mentah & kontak member segera setelah ACK server
                // (reprint memakai local_invoice_items & header ringkas).
                'payload_json': null,
                'member_telp': '',
                'member_email': '',
                'last_error': null,
                'synced_at': doneMs,
                'updated_at': doneMs,
              },
              where: 'local_id = ?',
              whereArgs: [invId],
            );
            await txn.update(
              'local_sync_queue',
              {
                'status': 'synced',
                'last_error': null,
                'updated_at': doneMs,
              },
              where: 'id = ?',
              whereArgs: [qId],
            );
          });
        } else if (status == 'quarantined' ||
            status == 'quarantined_rejected' ||
            itemRes['quarantined'] == true) {
          final qRecordId = (itemRes['quarantine_id'] as num?)?.toInt();
          final qRecordStatus = (itemRes['quarantine_status'] ??
                  (status == 'quarantined_rejected'
                      ? 'rejected'
                      : 'pending_review'))
              .toString();
          final invStatus = status == 'quarantined_rejected'
              ? 'quarantined_rejected'
              : 'quarantined';
          final msg = (itemRes['message'] ?? 'Transaksi masuk karantina review.')
              .toString();
          final reasonsJson = itemRes['reasons'] is List
              ? jsonEncode(itemRes['reasons'])
              : (itemRes['warnings'] is List
                  ? jsonEncode(itemRes['warnings'])
                  : null);

          await db.transaction((txn) async {
            await txn.update(
              'local_invoices',
              {
                'sync_status': invStatus,
                'quarantine_id': qRecordId,
                'quarantine_status': qRecordStatus,
                'sync_warnings': reasonsJson,
                'last_error': msg,
                'updated_at': doneMs,
              },
              where: 'local_id = ?',
              whereArgs: [invId],
            );
            await txn.update(
              'local_sync_queue',
              {
                'status': invStatus,
                'last_error': msg,
                'updated_at': doneMs,
              },
              where: 'id = ?',
              whereArgs: [qId],
            );
          });
        } else if (status == 'failed_manual' ||
            status == 'payload_conflict' ||
            status == 'voucher_invalid' ||
            status == 'redeem_invalid') {
          await _markManualFailure(
            db,
            queueId: qId,
            localInvoiceId: invId,
            error: (itemRes['message'] ?? 'Gagal struktural saat sync.')
                .toString(),
          );
        } else {
          final nextRetry = _computeNextRetryMs(prevRetries + 1);
          final err = (itemRes['message'] ?? 'Retry otomatis dijadwalkan.')
              .toString();
          await db.transaction((txn) async {
            await txn.update(
              'local_sync_queue',
              {
                'status': 'failed_retryable',
                'retry_count': prevRetries + 1,
                'next_retry_at': nextRetry,
                'last_error': err,
                'updated_at': doneMs,
              },
              where: 'id = ?',
              whereArgs: [qId],
            );
            await txn.update(
              'local_invoices',
              {
                'sync_status': 'failed_retryable',
                'retry_count': prevRetries + 1,
                'next_retry_at': nextRetry,
                'last_error': err,
                'updated_at': doneMs,
              },
              where: 'local_id = ?',
              whereArgs: [invId],
            );
          });
        }
      }

      // C7: Pulihkan SEGERA setiap baris yang dikirim dalam batch namun TIDAK
      // mendapat hasil dari server — kembalikan dari 'syncing' ke 'failed_retryable'
      // dengan backoff agar ikut terupload pada siklus berikutnya (tanpa tunggu restart).
      final missingRows = rowByUuid.entries
          .where((e) => !handledUuids.contains(e.key))
          .map((e) => e.value)
          .toList();
      if (missingRows.isNotEmpty) {
        await db.transaction((txn) async {
          for (final row in missingRows) {
            final qId = (row['queue_id'] as num).toInt();
            final invId = (row['local_invoice_id'] as num).toInt();
            final prevRetries = (row['retry_count'] as num?)?.toInt() ?? 0;
            final nextRetry = _computeNextRetryMs(prevRetries + 1);
            const missingErr =
                'Respons batch server tidak menyertakan transaksi ini; dijadwalkan ulang otomatis.';
            await txn.update(
              'local_sync_queue',
              {
                'status': 'failed_retryable',
                'retry_count': prevRetries + 1,
                'next_retry_at': nextRetry,
                'last_error': missingErr,
                'updated_at': doneMs,
              },
              where: 'id = ?',
              whereArgs: [qId],
            );
            await txn.update(
              'local_invoices',
              {
                'sync_status': 'failed_retryable',
                'retry_count': prevRetries + 1,
                'next_retry_at': nextRetry,
                'last_error': missingErr,
                'updated_at': doneMs,
              },
              where: 'local_id = ?',
              whereArgs: [invId],
            );
          }
        });
      }

      if (dueRows.length < maxBatchSize || missingRows.isNotEmpty) break;
    }
  }

  // ============================================================
  // INTERNAL: NOTIFICATION & PRINT OUTBOX (memakai server_kode!)
  // ============================================================

  Future<void> _processNotificationQueue(
    Dio dio, {
    required bool ignoreBackoff,
  }) async {
    final db = await LocalDatabase.instance.ensureInitialized();
    if (db == null) return;

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final rows = await db.rawQuery('''
      SELECT n.*, li.server_kode, li.printed_kode, li.member_id
      FROM local_notification_queue n
      INNER JOIN local_invoices li ON li.local_id = n.local_invoice_id
      WHERE n.status = 'queued'
        AND li.sync_status IN ('synced', 'synced_with_warning')
        ${ignoreBackoff ? '' : 'AND (n.next_retry_at IS NULL OR n.next_retry_at <= ?)'}
      ORDER BY n.id ASC
      LIMIT 20
    ''', ignoreBackoff ? null : [nowMs]);

    for (final row in rows) {
      final nId = (row['id'] as num).toInt();
      final channel = (row['channel'] ?? '').toString();
      final finalKode = ((row['server_kode'] ?? '').toString().trim().isNotEmpty)
          ? row['server_kode'].toString().trim()
          : (row['printed_kode'] ?? '').toString().trim();
      final storeId = (row['store_id'] as num).toInt();
      final orgId = (row['organisasi_id'] as num).toInt();
      final recipient = (row['recipient'] ?? '').toString().trim();
      final memberId = (row['member_id'] as num?)?.toInt() ?? 0;
      final retries = (row['retry_count'] as num?)?.toInt() ?? 0;

      if (finalKode.isEmpty) continue;

      try {
        Response<dynamic> resp;
        if (channel == 'wa') {
          resp = await dio.post(
            '/penjualan.php',
            data: FormData.fromMap({
              'action': 'kirimWA',
              'number': finalKode,
              'store_id': storeId.toString(),
              'organisasi_id': orgId.toString(),
              if (memberId > 0) 'member_id': memberId.toString(),
            }),
          );
        } else if (channel == 'email_auto') {
          resp = await dio.post(
            '/penjualan.php',
            data: FormData.fromMap({
              'action': 'kirimEmail',
              'number': finalKode,
              'store_id': storeId.toString(),
              'organisasi_id': orgId.toString(),
              'member_id': memberId.toString(),
              'use_member_email': '1',
            }),
          );
        } else {
          resp = await dio.post(
            '/penjualan.php',
            data: FormData.fromMap({
              'action': 'kirimEmail',
              'number': finalKode,
              'store_id': storeId.toString(),
              'organisasi_id': orgId.toString(),
              if (memberId > 0) 'member_id': memberId.toString(),
              'email': recipient,
            }),
          );
        }

        final map = _parseMap(resp.data);
        if (_isAuthExpiredError(resp.statusCode, map)) {
          _authRequired = true;
          _lastError = map?['message']?.toString() ?? 'Sesi login berakhir.';
          return;
        }
        final ok = map?['success'] == true;
        final doneMs = DateTime.now().millisecondsSinceEpoch;
        if (ok) {
          await db.update(
            'local_notification_queue',
            {
              'status': 'sent',
              'recipient': '', // F2/F3-8: bersihkan PII penerima setelah terkirim
              'payload_json': null,
              'last_error': null,
              'updated_at': doneMs,
            },
            where: 'id = ?',
            whereArgs: [nId],
          );
        } else {
          final nextTries = retries + 1;
          await db.update(
            'local_notification_queue',
            {
              'status': nextTries >= maxNotifRetries ? 'failed' : 'queued',
              'retry_count': nextTries,
              'next_retry_at': _computeNextRetryMs(nextTries),
              'last_error': (map?['message'] ?? 'Gagal kirim notifikasi').toString(),
              'updated_at': doneMs,
            },
            where: 'id = ?',
            whereArgs: [nId],
          );
        }
      } on DioException catch (e) {
        final errMap = _parseMap(e.response?.data);
        if (_isAuthExpiredError(e.response?.statusCode, errMap)) {
          _authRequired = true;
          _lastError = errMap?['message']?.toString() ?? 'Sesi login berakhir.';
          return;
        }
        final nextTries = retries + 1;
        await db.update(
          'local_notification_queue',
          {
            'status': nextTries >= maxNotifRetries ? 'failed' : 'queued',
            'retry_count': nextTries,
            'next_retry_at': _computeNextRetryMs(nextTries),
            'last_error': e.message ?? 'Gagal jaringan kirim notifikasi',
            'updated_at': DateTime.now().millisecondsSinceEpoch,
          },
          where: 'id = ?',
          whereArgs: [nId],
        );
      }
    }
  }

  Future<void> _processPrintQueue(
    Dio dio, {
    required bool ignoreBackoff,
  }) async {
    final db = await LocalDatabase.instance.ensureInitialized();
    if (db == null) return;

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final rows = await db.rawQuery('''
      SELECT p.*, li.server_kode, li.printed_kode
      FROM local_print_queue p
      INNER JOIN local_invoices li ON li.local_id = p.local_invoice_id
      WHERE p.status = 'queued'
        AND li.sync_status IN ('synced', 'synced_with_warning')
        ${ignoreBackoff ? '' : 'AND (p.next_retry_at IS NULL OR p.next_retry_at <= ?)'}
      ORDER BY p.id ASC
      LIMIT 20
    ''', ignoreBackoff ? null : [nowMs]);

    for (final row in rows) {
      final pId = (row['id'] as num).toInt();
      final finalKode = ((row['server_kode'] ?? '').toString().trim().isNotEmpty)
          ? row['server_kode'].toString().trim()
          : (row['printed_kode'] ?? '').toString().trim();
      final storeId = (row['store_id'] as num).toInt();
      final orgId = (row['organisasi_id'] as num).toInt();
      final userId = (row['user_id'] as num).toInt();
      final printedAt = (row['printed_at'] ?? '').toString();
      final retries = (row['retry_count'] as num?)?.toInt() ?? 0;

      if (finalKode.isEmpty) continue;

      try {
        final resp = await dio.post(
          '/penjualan.php',
          data: FormData.fromMap({
            'action': 'trackPrint',
            'kode': finalKode,
            'store_id': storeId.toString(),
            'organisasi_id': orgId.toString(),
            'user_id': userId.toString(),
            if (printedAt.isNotEmpty) 'printed_at': printedAt,
          }),
        );
        final map = _parseMap(resp.data);
        if (_isAuthExpiredError(resp.statusCode, map)) {
          _authRequired = true;
          return;
        }
        await db.update(
          'local_print_queue',
          {
            'status': 'sent',
            'last_error': null,
            'updated_at': DateTime.now().millisecondsSinceEpoch,
          },
          where: 'id = ?',
          whereArgs: [pId],
        );
      } on DioException catch (e) {
        final errMap = _parseMap(e.response?.data);
        if (_isAuthExpiredError(e.response?.statusCode, errMap)) {
          _authRequired = true;
          return;
        }
        final nextTries = retries + 1;
        await db.update(
          'local_print_queue',
          {
            'status': nextTries >= maxNotifRetries ? 'failed' : 'queued',
            'retry_count': nextTries,
            'next_retry_at': _computeNextRetryMs(nextTries),
            'last_error': e.message ?? 'Gagal trackPrint',
            'updated_at': DateTime.now().millisecondsSinceEpoch,
          },
          where: 'id = ?',
          whereArgs: [pId],
        );
      }
    }
  }

  Future<void> _pauseForAuthExpired(
    dynamic db,
    List<int> queueIds,
    List<int> invIds,
    String message,
  ) async {
    _authRequired = true;
    _lastError = message;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final phQ = List.filled(queueIds.length, '?').join(',');
    final phI = List.filled(invIds.length, '?').join(',');
    await db.transaction((txn) async {
      await txn.rawUpdate(
        "UPDATE local_sync_queue SET status = 'pending', last_error = ?, updated_at = ? WHERE id IN ($phQ)",
        [message, nowMs, ...queueIds],
      );
      await txn.rawUpdate(
        "UPDATE local_invoices SET sync_status = 'pending', last_error = ?, updated_at = ? WHERE local_id IN ($phI)",
        [message, nowMs, ...invIds],
      );
    });
  }

  Future<void> _scheduleBatchRetry(
    dynamic db,
    List<Map<String, Object?>> dueRows,
    String error,
  ) async {
    _lastError = error;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    await db.transaction((txn) async {
      for (final row in dueRows) {
        final qId = (row['queue_id'] as num).toInt();
        final invId = (row['local_invoice_id'] as num).toInt();
        final nextRetryCount = ((row['retry_count'] as num?)?.toInt() ?? 0) + 1;
        final nextRetryAt = _computeNextRetryMs(nextRetryCount);
        await txn.update(
          'local_sync_queue',
          {
            'status': 'failed_retryable',
            'retry_count': nextRetryCount,
            'next_retry_at': nextRetryAt,
            'last_error': error,
            'updated_at': nowMs,
          },
          where: 'id = ?',
          whereArgs: [qId],
        );
        await txn.update(
          'local_invoices',
          {
            'sync_status': 'failed_retryable',
            'retry_count': nextRetryCount,
            'next_retry_at': nextRetryAt,
            'last_error': error,
            'updated_at': nowMs,
          },
          where: 'local_id = ?',
          whereArgs: [invId],
        );
      }
    });
  }

  Future<void> _markManualFailure(
    dynamic db, {
    required int queueId,
    required int localInvoiceId,
    required String error,
  }) async {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    await db.transaction((txn) async {
      await txn.update(
        'local_sync_queue',
        {'status': 'failed_manual', 'last_error': error, 'updated_at': nowMs},
        where: 'id = ?',
        whereArgs: [queueId],
      );
      await txn.update(
        'local_invoices',
        {'sync_status': 'failed_manual', 'last_error': error, 'updated_at': nowMs},
        where: 'local_id = ?',
        whereArgs: [localInvoiceId],
      );
    });
  }

  static int _computeNextRetryMs(int attempt) {
    final idx = (attempt - 1).clamp(0, backoffSeconds.length - 1);
    return DateTime.now().millisecondsSinceEpoch + (backoffSeconds[idx] * 1000);
  }

  static bool _isAuthExpiredError(
    int? httpStatus,
    Map<String, dynamic>? body,
  ) {
    if (httpStatus == 401) return true;
    final code = (body?['error_code'] ?? '').toString().toUpperCase();
    return code == 'TOKEN_EXPIRED' ||
        code == 'TOKEN_INVALID' ||
        code == 'USER_INACTIVE';
  }

  static Map<String, dynamic>? _parseMap(dynamic raw) {
    if (raw is Map<String, dynamic>) return raw;
    if (raw is Map) return Map<String, dynamic>.from(raw);
    if (raw is String && raw.trim().isNotEmpty) {
      try {
        final dec = jsonDecode(raw);
        if (dec is Map) return Map<String, dynamic>.from(dec);
      } catch (_) {}
    }
    return null;
  }

  @visibleForTesting
  void resetForTesting() {
    _connSub?.cancel();
    _connSub = null;
    _periodicTimer?.cancel();
    _periodicTimer = null;
    _started = false;
    _isRunning = false;
    _rerunRequested = false;
    _authRequired = false;
    _lastError = null;
    _lastSyncAtMs = null;
    _latestSummary = const SyncQueueSummary();
  }
}

final syncQueueSummaryProvider = StreamProvider<SyncQueueSummary>((ref) async* {
  yield SyncEngine.instance.latestSummary;
  yield* SyncEngine.instance.onSummaryChanged;
});
