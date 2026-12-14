import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';

import '../services/api_service.dart';
import '../services/connectivity_service.dart';
import '../services/sync_engine.dart';
import 'clock_service.dart';
import 'device_config_service.dart';
import 'local_database.dart';

/// Ringkasan antrean belum sync untuk guard Tutup Shift, Logout, & Ganti Base URL.
class UnsyncedOutboxSummary {
  final int unsyncedInvoices;
  final int pendingInvoices;
  final int failedManualInvoices;
  final double unsyncedTotal;
  final int queuedNotifications;
  final int queuedPrints;

  const UnsyncedOutboxSummary({
    this.unsyncedInvoices = 0,
    this.pendingInvoices = 0,
    this.failedManualInvoices = 0,
    this.unsyncedTotal = 0.0,
    this.queuedNotifications = 0,
    this.queuedPrints = 0,
  });

  bool get hasUnsyncedInvoices => unsyncedInvoices > 0;
  bool get hasAnyUnsynced =>
      unsyncedInvoices > 0 || queuedNotifications > 0 || queuedPrints > 0;
  int get totalPendingItems =>
      unsyncedInvoices + queuedNotifications + queuedPrints;
}

/// Hasil verifikasi wajib-sync sebelum Tutup Shift.
///
/// [canCloseShift] bernilai `true` **HANYA** jika seluruh invoice lokal outlet
/// tsb sudah berstatus `synced` / `synced_with_warning` (0 invoice belum sync).
class CloseShiftSyncGateResult {
  final UnsyncedOutboxSummary unsynced;
  final bool isOnline;
  final bool authRequired;
  final SyncRunSummary lastSyncSummary;

  const CloseShiftSyncGateResult({
    required this.unsynced,
    required this.isOnline,
    required this.authRequired,
    this.lastSyncSummary = const SyncRunSummary(),
  });

  bool get canCloseShift => !unsynced.hasUnsyncedInvoices;
}

/// Model item invoice lokal untuk tampilan monitor antrean `SyncQueueScreen`.
class LocalSyncInvoiceEntry {
  final int localId;
  final String clientTxUuid;
  final int storeId;
  final String storeName;
  final int organisasiId;
  final String deviceCode;
  final String printedKode;
  final String? serverKode;
  final int? serverInvoiceId;
  final String memberNama;
  final String caraBayarNama;
  final String salesTipeNama;
  final double total;
  final String deviceCreatedAt;
  final String syncStatus;
  final List<Map<String, dynamic>> syncWarnings;
  final int retryCount;
  final int? nextRetryAt;
  final String? lastError;
  final int? syncedAt;
  final bool strictMode;

  const LocalSyncInvoiceEntry({
    required this.localId,
    required this.clientTxUuid,
    required this.storeId,
    required this.storeName,
    required this.organisasiId,
    required this.deviceCode,
    required this.printedKode,
    required this.serverKode,
    required this.serverInvoiceId,
    required this.memberNama,
    required this.caraBayarNama,
    required this.salesTipeNama,
    required this.total,
    required this.deviceCreatedAt,
    required this.syncStatus,
    required this.syncWarnings,
    required this.retryCount,
    required this.nextRetryAt,
    required this.lastError,
    required this.syncedAt,
    required this.strictMode,
  });

  String get displayKode =>
      (serverKode != null && serverKode!.trim().isNotEmpty)
          ? serverKode!.trim()
          : printedKode;

  bool get isRenamed =>
      serverKode != null &&
      serverKode!.trim().isNotEmpty &&
      serverKode!.trim() != printedKode.trim();

  bool get isSynced =>
      syncStatus == 'synced' || syncStatus == 'synced_with_warning';

  bool get canRetry =>
      syncStatus == 'pending' ||
      syncStatus == 'failed_retryable' ||
      syncStatus == 'failed_manual';
}

/// Model item antrean notifikasi WA/Email lokal untuk `SyncQueueScreen`.
class LocalSyncNotificationEntry {
  final int id;
  final int localInvoiceId;
  final String invoiceKode;
  final String invoiceSyncStatus;
  final String channel; // 'wa' | 'email'
  final String recipient;
  final String status;
  final int retryCount;
  final String? lastError;
  final int createdAt;
  final int updatedAt;

  const LocalSyncNotificationEntry({
    required this.id,
    required this.localInvoiceId,
    required this.invoiceKode,
    required this.invoiceSyncStatus,
    required this.channel,
    required this.recipient,
    required this.status,
    required this.retryCount,
    required this.lastError,
    required this.createdAt,
    required this.updatedAt,
  });

  bool get canRetry => status != 'sent' && status != 'sending';
}

/// Ringkasan lengkap dashboard `SyncQueueScreen`.
class SyncQueueOverview {
  final int pendingCount;
  final int syncedCount;
  final int warningCount;
  final int failedCount;
  final int queuedNotifCount;
  final int failedNotifCount;
  final int queuedPrintCount;
  final List<LocalDeviceConfig> deviceConfigs;
  final List<LocalSyncInvoiceEntry> invoices;
  final List<LocalSyncNotificationEntry> notifications;

  const SyncQueueOverview({
    this.pendingCount = 0,
    this.syncedCount = 0,
    this.warningCount = 0,
    this.failedCount = 0,
    this.queuedNotifCount = 0,
    this.failedNotifCount = 0,
    this.queuedPrintCount = 0,
    this.deviceConfigs = const [],
    this.invoices = const [],
    this.notifications = const [],
  });
}

/// Repository baca & export untuk monitor antrean sinkronisasi (`SyncQueueScreen`)
/// serta guard Tutup Shift / Logout / Ganti Base URL (Phase 5).
class LocalSyncMonitorRepository {
  LocalSyncMonitorRepository._();

  /// Hitung ringkasan antrean lokal yang belum selesai sync.
  /// Jika [storeId] > 0, difilter khusus outlet tsb (dipakai Guard Tutup Shift).
  /// Jika [storeId] == null, menghitung seluruh outlet pada [baseUrlOverride]
  /// (dipakai Guard Logout & Ganti Base URL).
  static Future<UnsyncedOutboxSummary> getUnsyncedSummary({
    int? storeId,
    String? baseUrlOverride,
    Database? dbOverride,
  }) async {
    final db = dbOverride ?? await LocalDatabase.instance.ensureInitialized();
    if (db == null) return const UnsyncedOutboxSummary();

    final scopedUrl = (baseUrlOverride ?? ApiService.baseUrl).trim();
    final hasStoreFilter = storeId != null && storeId > 0;
    final storeClause = hasStoreFilter ? ' AND store_id = ?' : '';
    final args = <Object?>[scopedUrl, if (hasStoreFilter) storeId];

    try {
      final invRows = await db.rawQuery(
        '''
        SELECT sync_status,
               COUNT(*) AS cnt,
               COALESCE(SUM(total), 0) AS total_sum
        FROM local_invoices
        WHERE (base_url = '' OR base_url = ?)
          $storeClause
          AND (
            sync_status NOT IN ('synced', 'synced_with_warning')
            OR EXISTS (
              SELECT 1 FROM local_sync_queue q
              WHERE q.local_invoice_id = local_invoices.local_id
                AND q.status != 'synced'
            )
          )
        GROUP BY sync_status
        ''',
        args,
      );

      int pendingInv = 0;
      int failedManual = 0;
      double totalSum = 0.0;
      for (final r in invRows) {
        final st = (r['sync_status'] ?? '').toString();
        final cnt = (r['cnt'] as num?)?.toInt() ?? 0;
        final sum = (r['total_sum'] as num?)?.toDouble() ?? 0.0;
        totalSum += sum;
        if (st == 'failed_manual') {
          failedManual += cnt;
        } else {
          pendingInv += cnt;
        }
      }

      final queuedNotif = Sqflite.firstIntValue(
            await db.rawQuery(
              '''
              SELECT COUNT(*) FROM local_notification_queue
              WHERE (base_url = '' OR base_url = ?)
                $storeClause
                AND status IN ('queued', 'sending', 'failed_retryable')
              ''',
              args,
            ),
          ) ??
          0;

      final queuedPrint = Sqflite.firstIntValue(
            await db.rawQuery(
              '''
              SELECT COUNT(*) FROM local_print_queue
              WHERE (base_url = '' OR base_url = ?)
                $storeClause
                AND status IN ('queued', 'sending', 'failed_retryable')
              ''',
              args,
            ),
          ) ??
          0;

      return UnsyncedOutboxSummary(
        unsyncedInvoices: pendingInv + failedManual,
        pendingInvoices: pendingInv,
        failedManualInvoices: failedManual,
        unsyncedTotal: totalSum,
        queuedNotifications: queuedNotif,
        queuedPrints: queuedPrint,
      );
    } catch (e) {
      debugPrint('[LocalSyncMonitorRepository] getUnsyncedSummary error: $e');
      return const UnsyncedOutboxSummary();
    }
  }

  /// Paksa sinkronisasi semua invoice lokal outlet dan verifikasi bahwa
  /// seluruh invoice sudah masuk server sebelum mengizinkan Tutup Shift.
  ///
  /// Mengembalikan [CloseShiftSyncGateResult] dengan `canCloseShift == true`
  /// hanya bila `unsyncedInvoices == 0`.
  static Future<CloseShiftSyncGateResult> syncAndVerifyBeforeCloseShift({
    required int storeId,
    int maxPasses = 5,
    Dio? dioOverride,
    String? tokenOverride,
    bool? isOnlineOverride,
    String? baseUrlOverride,
    Database? dbOverride,
  }) async {
    final scopedUrl = (baseUrlOverride ?? ApiService.baseUrl).trim();
    final isOnline =
        isOnlineOverride ?? await ConnectivityService.instance.checkOnlineNow();

    SyncRunSummary lastSummary = const SyncRunSummary();

    if (isOnline) {
      for (var pass = 0; pass < maxPasses; pass++) {
        try {
          lastSummary = await SyncEngine.instance.syncNow(
            force: true,
            dioOverride: dioOverride,
            tokenOverride: tokenOverride,
            isOnlineOverride: isOnline,
            baseUrlOverride: scopedUrl,
            dbOverride: dbOverride,
          );
        } catch (e) {
          debugPrint(
            '[LocalSyncMonitorRepository] syncAndVerifyBeforeCloseShift error: $e',
          );
          break;
        }

        final check = await getUnsyncedSummary(
          storeId: storeId,
          baseUrlOverride: scopedUrl,
          dbOverride: dbOverride,
        );
        if (!check.hasUnsyncedInvoices) {
          return CloseShiftSyncGateResult(
            unsynced: check,
            isOnline: isOnline,
            authRequired: SyncEngine.instance.state.authRequired,
            lastSyncSummary: lastSummary,
          );
        }

        // Berhenti lebih awal bila butuh login ulang, offline, tidak ada token,
        // atau tidak ada progres lagi (mis. hanya tersisa failed_manual / jaringan putus).
        final madeProgress = lastSummary.invoicesSynced > 0 ||
            lastSummary.invoicesWithWarning > 0;
        if (lastSummary.pausedForAuth ||
            lastSummary.skippedNoToken ||
            lastSummary.skippedOffline ||
            SyncEngine.instance.state.authRequired ||
            !madeProgress ||
            check.pendingInvoices == 0) {
          return CloseShiftSyncGateResult(
            unsynced: check,
            isOnline: isOnline,
            authRequired:
                lastSummary.pausedForAuth || SyncEngine.instance.state.authRequired,
            lastSyncSummary: lastSummary,
          );
        }
      }
    }

    final finalSummary = await getUnsyncedSummary(
      storeId: storeId,
      baseUrlOverride: scopedUrl,
      dbOverride: dbOverride,
    );

    return CloseShiftSyncGateResult(
      unsynced: finalSummary,
      isOnline: isOnline,
      authRequired:
          lastSummary.pausedForAuth || SyncEngine.instance.state.authRequired,
      lastSyncSummary: lastSummary,
    );
  }

  /// Muat ringkasan penuh + daftar invoice & notifikasi untuk `SyncQueueScreen`.
  static Future<SyncQueueOverview> loadOverview({
    int? storeId,
    String? baseUrlOverride,
    int invoiceLimit = 200,
    int notifLimit = 200,
    Database? dbOverride,
  }) async {
    final db = dbOverride ?? await LocalDatabase.instance.ensureInitialized();
    if (db == null) return const SyncQueueOverview();

    final scopedUrl = (baseUrlOverride ?? ApiService.baseUrl).trim();
    final hasStoreFilter = storeId != null && storeId > 0;
    final storeClause = hasStoreFilter ? ' AND i.store_id = ?' : '';
    final plainStoreClause = hasStoreFilter ? ' AND store_id = ?' : '';
    final scopedArgs = <Object?>[scopedUrl, if (hasStoreFilter) storeId];

    try {
      // 1. Device configs
      final devRows = await db.query(
        'local_device_config',
        where: hasStoreFilter
            ? "(base_url = '' OR base_url = ?) AND store_id = ?"
            : "(base_url = '' OR base_url = ?)",
        whereArgs: scopedArgs,
        orderBy: 'last_registered_at DESC',
      );
      final deviceConfigs = devRows.map(LocalDeviceConfig.fromRow).toList();

      // 2. Invoice status counts
      final statusRows = await db.rawQuery(
        '''
        SELECT sync_status, COUNT(*) AS cnt
        FROM local_invoices
        WHERE (base_url = '' OR base_url = ?)
          $plainStoreClause
        GROUP BY sync_status
        ''',
        scopedArgs,
      );
      int pendingCount = 0;
      int syncedCount = 0;
      int warningCount = 0;
      int failedCount = 0;
      for (final r in statusRows) {
        final st = (r['sync_status'] ?? '').toString();
        final cnt = (r['cnt'] as num?)?.toInt() ?? 0;
        if (st == 'synced') {
          syncedCount += cnt;
        } else if (st == 'synced_with_warning') {
          warningCount += cnt;
        } else if (st == 'failed_manual') {
          failedCount += cnt;
        } else {
          pendingCount += cnt;
        }
      }

      // 3. Notification & print queue counts
      final notifCountRows = await db.rawQuery(
        '''
        SELECT status, COUNT(*) AS cnt
        FROM local_notification_queue
        WHERE (base_url = '' OR base_url = ?)
          $plainStoreClause
        GROUP BY status
        ''',
        scopedArgs,
      );
      int queuedNotifCount = 0;
      int failedNotifCount = 0;
      for (final r in notifCountRows) {
        final st = (r['status'] ?? '').toString();
        final cnt = (r['cnt'] as num?)?.toInt() ?? 0;
        if (st == 'queued' || st == 'sending' || st == 'failed_retryable') {
          queuedNotifCount += cnt;
        } else if (st == 'failed_manual' || st == 'failed_permanent') {
          failedNotifCount += cnt;
        }
      }

      final queuedPrintCount = Sqflite.firstIntValue(
            await db.rawQuery(
              '''
              SELECT COUNT(*) FROM local_print_queue
              WHERE (base_url = '' OR base_url = ?)
                $plainStoreClause
                AND status IN ('queued', 'sending', 'failed_retryable')
              ''',
              scopedArgs,
            ),
          ) ??
          0;

      // 4. Invoice list (prioritas: failed_manual & pending di atas, lalu terbaru)
      final invRows = await db.rawQuery(
        '''
        SELECT i.local_id,
               i.client_tx_uuid,
               i.store_id,
               COALESCE(sc.nama, st.nama, '') AS store_name,
               i.organisasi_id,
               i.device_code,
               i.printed_kode,
               i.server_kode,
               i.server_invoice_id,
               i.member_nama,
               i.cara_bayar_nama,
               i.sales_tipe_nama,
               i.total,
               i.device_created_at,
               i.sync_status,
               i.sync_warnings,
               i.retry_count,
               i.next_retry_at,
               i.last_error,
               i.synced_at,
               i.strict_mode
        FROM local_invoices i
        LEFT JOIN local_store_config sc ON sc.store_id = i.store_id
        LEFT JOIN local_stores st ON st.store_id = i.store_id
        WHERE (i.base_url = '' OR i.base_url = ?)
          $storeClause
        ORDER BY
          CASE i.sync_status
            WHEN 'failed_manual' THEN 0
            WHEN 'failed_retryable' THEN 1
            WHEN 'pending' THEN 2
            WHEN 'syncing' THEN 3
            WHEN 'synced_with_warning' THEN 4
            ELSE 5
          END ASC,
          i.local_id DESC
        LIMIT ?
        ''',
        [...scopedArgs, invoiceLimit],
      );

      final invoices = invRows.map((r) {
        return LocalSyncInvoiceEntry(
          localId: (r['local_id'] as num).toInt(),
          clientTxUuid: (r['client_tx_uuid'] ?? '').toString(),
          storeId: (r['store_id'] as num?)?.toInt() ?? 0,
          storeName: (r['store_name'] ?? '').toString(),
          organisasiId: (r['organisasi_id'] as num?)?.toInt() ?? 0,
          deviceCode: (r['device_code'] ?? '').toString(),
          printedKode: (r['printed_kode'] ?? '').toString(),
          serverKode: r['server_kode']?.toString(),
          serverInvoiceId: (r['server_invoice_id'] as num?)?.toInt(),
          memberNama: (r['member_nama'] ?? '').toString(),
          caraBayarNama: (r['cara_bayar_nama'] ?? '').toString(),
          salesTipeNama: (r['sales_tipe_nama'] ?? '').toString(),
          total: (r['total'] as num?)?.toDouble() ?? 0.0,
          deviceCreatedAt: (r['device_created_at'] ?? '').toString(),
          syncStatus: (r['sync_status'] ?? 'pending').toString(),
          syncWarnings: parseSyncWarnings(r['sync_warnings']?.toString()),
          retryCount: (r['retry_count'] as num?)?.toInt() ?? 0,
          nextRetryAt: (r['next_retry_at'] as num?)?.toInt(),
          lastError: r['last_error']?.toString(),
          syncedAt: (r['synced_at'] as num?)?.toInt(),
          strictMode: ((r['strict_mode'] as num?)?.toInt() ?? 0) == 1,
        );
      }).toList();

      // 5. Notification queue list
      final notifRows = await db.rawQuery(
        '''
        SELECT n.id,
               n.local_invoice_id,
               n.channel,
               n.recipient,
               n.status,
               n.retry_count,
               n.last_error,
               n.created_at,
               n.updated_at,
               COALESCE(NULLIF(i.server_kode, ''), i.printed_kode, '') AS invoice_kode,
               COALESCE(i.sync_status, '') AS invoice_sync_status
        FROM local_notification_queue n
        LEFT JOIN local_invoices i ON i.local_id = n.local_invoice_id
        WHERE (n.base_url = '' OR n.base_url = ?)
          ${hasStoreFilter ? 'AND n.store_id = ?' : ''}
        ORDER BY
          CASE n.status
            WHEN 'failed_manual' THEN 0
            WHEN 'failed_permanent' THEN 1
            WHEN 'failed_retryable' THEN 2
            WHEN 'queued' THEN 3
            WHEN 'sending' THEN 4
            ELSE 5
          END ASC,
          n.id DESC
        LIMIT ?
        ''',
        [...scopedArgs, notifLimit],
      );

      final notifications = notifRows.map((r) {
        return LocalSyncNotificationEntry(
          id: (r['id'] as num).toInt(),
          localInvoiceId: (r['local_invoice_id'] as num?)?.toInt() ?? 0,
          invoiceKode: (r['invoice_kode'] ?? '').toString(),
          invoiceSyncStatus: (r['invoice_sync_status'] ?? '').toString(),
          channel: (r['channel'] ?? '').toString().toLowerCase(),
          recipient: (r['recipient'] ?? '').toString(),
          status: (r['status'] ?? 'queued').toString(),
          retryCount: (r['retry_count'] as num?)?.toInt() ?? 0,
          lastError: r['last_error']?.toString(),
          createdAt: (r['created_at'] as num?)?.toInt() ?? 0,
          updatedAt: (r['updated_at'] as num?)?.toInt() ?? 0,
        );
      }).toList();

      return SyncQueueOverview(
        pendingCount: pendingCount,
        syncedCount: syncedCount,
        warningCount: warningCount,
        failedCount: failedCount,
        queuedNotifCount: queuedNotifCount,
        failedNotifCount: failedNotifCount,
        queuedPrintCount: queuedPrintCount,
        deviceConfigs: deviceConfigs,
        invoices: invoices,
        notifications: notifications,
      );
    } catch (e) {
      debugPrint('[LocalSyncMonitorRepository] loadOverview error: $e');
      return const SyncQueueOverview();
    }
  }

  /// Bangun dokumen JSON backup lengkap untuk seluruh antrean & invoice lokal
  /// (dipakai fitur Export Backup Antrean via `share_plus` di `SyncQueueScreen`).
  static Future<String> buildQueueBackupJson({
    int? storeId,
    String? baseUrlOverride,
    bool includeSynced = true,
    Database? dbOverride,
  }) async {
    final db = dbOverride ?? await LocalDatabase.instance.ensureInitialized();
    final scopedUrl = (baseUrlOverride ?? ApiService.baseUrl).trim();
    final exportedAt =
        ClockService.formatWibDateTimeSql(ClockService.instance.effectiveNow());

    if (db == null) {
      return const JsonEncoder.withIndent('  ').convert({
        'exported_at_wib': exportedAt,
        'base_url': scopedUrl,
        'error': 'SQLite lokal tidak tersedia',
      });
    }

    final hasStoreFilter = storeId != null && storeId > 0;
    final storeClause = hasStoreFilter ? ' AND store_id = ?' : '';
    final args = <Object?>[scopedUrl, if (hasStoreFilter) storeId];

    final devRows = await db.query(
      'local_device_config',
      where: hasStoreFilter
          ? "(base_url = '' OR base_url = ?) AND store_id = ?"
          : "(base_url = '' OR base_url = ?)",
      whereArgs: args,
    );

    final statusClause = includeSynced
        ? ''
        : " AND sync_status IN ('pending', 'syncing', 'failed_retryable', 'failed_manual', 'synced_with_warning')";
    final invRows = await db.rawQuery(
      '''
      SELECT * FROM local_invoices
      WHERE (base_url = '' OR base_url = ?)
        $storeClause
        $statusClause
      ORDER BY local_id ASC
      ''',
      args,
    );

    final invoiceExports = <Map<String, dynamic>>[];
    for (final inv in invRows) {
      final localId = (inv['local_id'] as num).toInt();
      final items = await db.query(
        'local_invoice_items',
        where: 'local_invoice_id = ?',
        whereArgs: [localId],
        orderBy: 'id ASC',
      );
      final kemasan = await db.query(
        'local_invoice_kemasan',
        where: 'local_invoice_id = ?',
        whereArgs: [localId],
        orderBy: 'id ASC',
      );

      dynamic parsedPayload;
      final rawPayload = (inv['payload_json'] ?? '').toString().trim();
      if (rawPayload.isNotEmpty) {
        try {
          parsedPayload = jsonDecode(rawPayload);
        } catch (_) {
          parsedPayload = rawPayload;
        }
      }

      invoiceExports.add({
        'local_id': localId,
        'client_tx_uuid': inv['client_tx_uuid'],
        'store_id': inv['store_id'],
        'organisasi_id': inv['organisasi_id'],
        'device_code': inv['device_code'],
        'printed_kode': inv['printed_kode'],
        'server_kode': inv['server_kode'],
        'server_invoice_id': inv['server_invoice_id'],
        'device_created_at': inv['device_created_at'],
        'total': inv['total'],
        'sync_status': inv['sync_status'],
        'sync_warnings': parseSyncWarnings(inv['sync_warnings']?.toString()),
        'retry_count': inv['retry_count'],
        'last_error': inv['last_error'],
        'payload': parsedPayload,
        'items': items,
        'kemasan': kemasan,
      });
    }

    final notifRows = await db.rawQuery(
      '''
      SELECT * FROM local_notification_queue
      WHERE (base_url = '' OR base_url = ?)
        $storeClause
      ORDER BY id ASC
      ''',
      args,
    );

    final printRows = await db.rawQuery(
      '''
      SELECT * FROM local_print_queue
      WHERE (base_url = '' OR base_url = ?)
        $storeClause
      ORDER BY id ASC
      ''',
      args,
    );

    final summary = await getUnsyncedSummary(
      storeId: storeId,
      baseUrlOverride: scopedUrl,
      dbOverride: db,
    );

    final doc = {
      'schema': 'mobile_pos_sync_backup_v1',
      'exported_at_wib': exportedAt,
      'base_url': scopedUrl,
      'summary': {
        'unsynced_invoices': summary.unsyncedInvoices,
        'pending_invoices': summary.pendingInvoices,
        'failed_manual_invoices': summary.failedManualInvoices,
        'unsynced_total': summary.unsyncedTotal,
        'queued_notifications': summary.queuedNotifications,
        'queued_prints': summary.queuedPrints,
        'exported_invoice_count': invoiceExports.length,
      },
      'devices': devRows,
      'invoices': invoiceExports,
      'notification_queue': notifRows,
      'print_queue': printRows,
    };

    return const JsonEncoder.withIndent('  ').convert(doc);
  }

  /// Parse kolom JSON `sync_warnings` secara aman.
  static List<Map<String, dynamic>> parseSyncWarnings(String? rawJson) {
    final clean = (rawJson ?? '').trim();
    if (clean.isEmpty) return const [];
    try {
      final decoded = jsonDecode(clean);
      if (decoded is List) {
        return decoded.map<Map<String, dynamic>>((e) {
          if (e is Map) return Map<String, dynamic>.from(e);
          return {'code': 'WARNING', 'message': e.toString()};
        }).toList();
      }
      if (decoded is Map) {
        return [Map<String, dynamic>.from(decoded)];
      }
    } catch (_) {}
    return [
      {'code': 'WARNING', 'message': clean},
    ];
  }
}
