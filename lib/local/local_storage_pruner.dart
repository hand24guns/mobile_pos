import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';

import 'local_database.dart';

/// Ringkasan hasil pembersihan storage otomatis (Phase 6 — Auto-Prune).
class StoragePruneResult {
  final int prunedInvoices;
  final int prunedItems;
  final int prunedKemasan;
  final int prunedSyncQueue;
  final int prunedNotifications;
  final int prunedPrints;
  final bool skippedBecauseRecent;

  const StoragePruneResult({
    this.prunedInvoices = 0,
    this.prunedItems = 0,
    this.prunedKemasan = 0,
    this.prunedSyncQueue = 0,
    this.prunedNotifications = 0,
    this.prunedPrints = 0,
    this.skippedBecauseRecent = false,
  });

  int get totalPrunedRows =>
      prunedInvoices +
      prunedItems +
      prunedKemasan +
      prunedSyncQueue +
      prunedNotifications +
      prunedPrints;
}

/// Pembersih storage otomatis SQLite lokal (Phase 6).
///
/// Kebijakan retensi ketat:
/// - **Hanya** menghapus `local_invoices` berstatus `'synced'` yang berumur
///   **> 30 hari** (baik `synced_at` maupun `device_created_at_ms` sudah lebih
///   lama dari batas retensi) **DAN** tidak memiliki antrean aktif di
///   `local_sync_queue`, `local_notification_queue`, maupun `local_print_queue`.
/// - Baris berstatus `'pending'`, `'syncing'`, `'failed_retryable'`,
///   `'failed_manual'`, `'synced_with_warning'`, atau invoice yang masih punya
///   notifikasi/print berstatus `'queued'`/`'sending'`/`'failed_retryable'`/
///   `'failed_manual'` **TIDAK PERNAH** dihapus otomatis.
class LocalStoragePruner {
  LocalStoragePruner._();

  static const Duration defaultRetention = Duration(days: 30);
  static const Duration defaultMinInterval = Duration(hours: 24);
  static const String metaLastPrunedAtKey = 'storage_last_auto_prune_ms';
  static const int _deleteChunkSize = 200;

  /// Jalankan auto-prune maksimal 1 kali per [minInterval] (default 24 jam)
  /// berdasarkan timestamp di `local_app_meta`.
  static Future<StoragePruneResult> pruneIfDue({
    Duration retention = defaultRetention,
    Duration minInterval = defaultMinInterval,
    int? nowMsOverride,
    Database? dbOverride,
  }) async {
    final db = dbOverride ?? await LocalDatabase.instance.ensureInitialized();
    if (db == null) return const StoragePruneResult();

    final nowMs = nowMsOverride ?? DateTime.now().millisecondsSinceEpoch;
    try {
      final metaRows = await db.query(
        'local_app_meta',
        columns: ['meta_value'],
        where: 'meta_key = ?',
        whereArgs: [metaLastPrunedAtKey],
        limit: 1,
      );
      if (metaRows.isNotEmpty) {
        final lastMs =
            int.tryParse(metaRows.first['meta_value']?.toString() ?? '');
        if (lastMs != null &&
            lastMs <= nowMs &&
            (nowMs - lastMs) < minInterval.inMilliseconds) {
          return const StoragePruneResult(skippedBecauseRecent: true);
        }
      }

      final result = await pruneSyncedInvoices(
        retention: retention,
        nowMsOverride: nowMs,
        dbOverride: db,
      );

      await db.insert(
        'local_app_meta',
        {
          'meta_key': metaLastPrunedAtKey,
          'meta_value': '$nowMs',
          'updated_at': nowMs,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );

      return result;
    } catch (e) {
      debugPrint('[LocalStoragePruner] pruneIfDue skipped: $e');
      return const StoragePruneResult();
    }
  }

  /// Hapus secara atomik seluruh `local_invoices` berstatus `'synced'` yang
  /// berumur lebih dari [retention] dan bebas dari antrean aktif (`queued` /
  /// `sending` / `failed_retryable` / `failed_manual`), beserta anak-anaknya
  /// (`local_invoice_items`, `local_invoice_kemasan`, `local_sync_queue`,
  /// `local_notification_queue`, `local_print_queue`).
  static Future<StoragePruneResult> pruneSyncedInvoices({
    Duration retention = defaultRetention,
    int? nowMsOverride,
    Database? dbOverride,
  }) async {
    final db = dbOverride ?? await LocalDatabase.instance.ensureInitialized();
    if (db == null) return const StoragePruneResult();

    final nowMs = nowMsOverride ?? DateTime.now().millisecondsSinceEpoch;
    final cutoffMs = nowMs - retention.inMilliseconds;

    try {
      return await db.transaction<StoragePruneResult>((txn) async {
        final eligibleRows = await txn.rawQuery(
          '''
          SELECT i.local_id
          FROM local_invoices i
          WHERE i.sync_status = 'synced'
            AND i.device_created_at_ms < ?
            AND COALESCE(i.synced_at, i.updated_at, i.device_created_at_ms, i.created_at) < ?
            AND NOT EXISTS (
              SELECT 1 FROM local_sync_queue q
              WHERE q.local_invoice_id = i.local_id
                AND q.status != 'synced'
            )
            AND NOT EXISTS (
              SELECT 1 FROM local_notification_queue n
              WHERE n.local_invoice_id = i.local_id
                AND n.status NOT IN ('sent', 'failed_permanent')
            )
            AND NOT EXISTS (
              SELECT 1 FROM local_print_queue p
              WHERE p.local_invoice_id = i.local_id
                AND p.status NOT IN ('sent', 'failed_permanent')
            )
          ORDER BY i.local_id ASC
          ''',
          [cutoffMs, cutoffMs],
        );

        if (eligibleRows.isEmpty) {
          return const StoragePruneResult();
        }

        final eligibleIds = eligibleRows
            .map((r) => (r['local_id'] as num?)?.toInt() ?? 0)
            .where((id) => id > 0)
            .toList();

        if (eligibleIds.isEmpty) {
          return const StoragePruneResult();
        }

        int prunedInvoices = 0;
        int prunedItems = 0;
        int prunedKemasan = 0;
        int prunedSyncQueue = 0;
        int prunedNotifications = 0;
        int prunedPrints = 0;

        for (var start = 0; start < eligibleIds.length; start += _deleteChunkSize) {
          final end = (start + _deleteChunkSize < eligibleIds.length)
              ? start + _deleteChunkSize
              : eligibleIds.length;
          final chunk = eligibleIds.sublist(start, end);
          final placeholders = List.filled(chunk.length, '?').join(',');

          prunedItems += await txn.delete(
            'local_invoice_items',
            where: 'local_invoice_id IN ($placeholders)',
            whereArgs: chunk,
          );
          prunedKemasan += await txn.delete(
            'local_invoice_kemasan',
            where: 'local_invoice_id IN ($placeholders)',
            whereArgs: chunk,
          );
          prunedSyncQueue += await txn.delete(
            'local_sync_queue',
            where: "local_invoice_id IN ($placeholders) AND status = 'synced'",
            whereArgs: chunk,
          );
          prunedNotifications += await txn.delete(
            'local_notification_queue',
            where:
                "local_invoice_id IN ($placeholders) AND status IN ('sent', 'failed_permanent')",
            whereArgs: chunk,
          );
          prunedPrints += await txn.delete(
            'local_print_queue',
            where:
                "local_invoice_id IN ($placeholders) AND status IN ('sent', 'failed_permanent')",
            whereArgs: chunk,
          );
          prunedInvoices += await txn.delete(
            'local_invoices',
            where: "local_id IN ($placeholders) AND sync_status = 'synced'",
            whereArgs: chunk,
          );
        }

        return StoragePruneResult(
          prunedInvoices: prunedInvoices,
          prunedItems: prunedItems,
          prunedKemasan: prunedKemasan,
          prunedSyncQueue: prunedSyncQueue,
          prunedNotifications: prunedNotifications,
          prunedPrints: prunedPrints,
        );
      });
    } catch (e) {
      debugPrint('[LocalStoragePruner] pruneSyncedInvoices error: $e');
      return const StoragePruneResult();
    }
  }
}
