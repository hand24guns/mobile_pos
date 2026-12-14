import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';

import '../services/api_service.dart';
import 'local_database.dart';
import 'local_sync_monitor_repository.dart';

/// Repository hybrid untuk `InvoiceListScreen` (Phase 5):
/// - Membaca `local_invoices` & detail item/store lokal agar daftar & reprint
///   tetap berjalan 100% saat offline.
/// - Menggabungkan & menduplikasi (dedup by `server_kode`, `printed_kode`, dan
///   `server_invoice_id`) antara data lokal SQLite dan data API `getInvoiceList`.
/// - Menyediakan cek apakah kode invoice masih pending lokal (guard Retur).
class LocalInvoiceHistoryRepository {
  LocalInvoiceHistoryRepository._();

  /// Ambil daftar store yang tersimpan di SQLite lokal sebagai fallback saat
  /// membuka `InvoiceListScreen` dalam kondisi offline.
  static Future<List<Map<String, dynamic>>> getLocalStoreOptions({
    List<int>? allowedStoreIds,
    Database? dbOverride,
  }) async {
    final db = dbOverride ?? await LocalDatabase.instance.ensureInitialized();
    if (db == null) return [];

    try {
      final rows = await db.rawQuery('''
        SELECT sc.store_id AS id,
               sc.organisasi_id,
               COALESCE(NULLIF(sc.nama, ''), st.nama, '') AS nama,
               sc.is_fnb,
               sc.use_kitchen_print
        FROM local_store_config sc
        LEFT JOIN local_stores st ON st.store_id = sc.store_id
        ORDER BY nama ASC
      ''');

      final allowed = (allowedStoreIds != null && allowedStoreIds.isNotEmpty)
          ? allowedStoreIds.toSet()
          : null;

      final result = <Map<String, dynamic>>[];
      final seenIds = <int>{};
      for (final r in rows) {
        final id = (r['id'] as num?)?.toInt() ?? 0;
        if (id <= 0) continue;
        if (allowed != null && !allowed.contains(id)) continue;
        seenIds.add(id);
        result.add({
          'id': id,
          'nama': (r['nama'] ?? '').toString(),
          'organisasi_id': (r['organisasi_id'] as num?)?.toInt() ?? 0,
          'is_fnb': ((r['is_fnb'] as num?)?.toInt() ?? 0) == 1 ||
              ((r['use_kitchen_print'] as num?)?.toInt() ?? 0) == 1,
        });
      }

      // Tambah dari local_stores bila ada outlet belum masuk local_store_config
      final stRows = await db.query('local_stores', orderBy: 'nama ASC');
      for (final r in stRows) {
        final id = (r['store_id'] as num?)?.toInt() ?? 0;
        if (id <= 0 || seenIds.contains(id)) continue;
        if (allowed != null && !allowed.contains(id)) continue;
        seenIds.add(id);
        result.add({
          'id': id,
          'nama': (r['nama'] ?? '').toString(),
          'organisasi_id': (r['organisasi_id'] as num?)?.toInt() ?? 0,
          'is_fnb': false,
        });
      }

      return result;
    } catch (e) {
      debugPrint(
        '[LocalInvoiceHistoryRepository] getLocalStoreOptions error: $e',
      );
      return [];
    }
  }

  /// Muat daftar invoice dari `local_invoices` untuk rentang tanggal [dateFrom]..[dateTo]
  /// (atau pencarian global bila [search] tidak kosong), diformat seragam dengan
  /// output API `InvoiceHandler::getInvoiceList`.
  static Future<List<Map<String, dynamic>>> getLocalInvoices({
    required String dateFrom,
    required String dateTo,
    String? search,
    List<int>? allowedStoreIds,
    int? currentUserId,
    String currentKasirNama = '',
    String? baseUrlOverride,
    Database? dbOverride,
  }) async {
    final db = dbOverride ?? await LocalDatabase.instance.ensureInitialized();
    if (db == null) return [];

    final scopedUrl = (baseUrlOverride ?? ApiService.baseUrl).trim();
    final cleanSearch = (search ?? '').trim().toLowerCase();

    final whereParts = <String>["(i.base_url = '' OR i.base_url = ?)"];
    final args = <Object?>[scopedUrl];

    if (allowedStoreIds != null && allowedStoreIds.isNotEmpty) {
      final placeholders =
          List.filled(allowedStoreIds.length, '?').join(', ');
      whereParts.add('i.store_id IN ($placeholders)');
      args.addAll(allowedStoreIds);
    }

    if (cleanSearch.isNotEmpty) {
      final pattern = '%$cleanSearch%';
      whereParts.add(
        '(LOWER(i.printed_kode) LIKE ? OR LOWER(COALESCE(i.server_kode, \'\')) LIKE ? OR LOWER(i.member_nama) LIKE ?)',
      );
      args.addAll([pattern, pattern, pattern]);
    } else {
      whereParts.add('SUBSTR(i.device_created_at, 1, 10) BETWEEN ? AND ?');
      args.addAll([dateFrom, dateTo]);
    }

    try {
      final rows = await db.rawQuery(
        '''
        SELECT i.*,
               COALESCE(NULLIF(sc.nama, ''), st.nama, 'Outlet #' || i.store_id) AS store_nama,
               COALESCE(sc.wa, 0) AS store_wa,
               COALESCE(sc.is_fnb, 0) AS store_is_fnb,
               COALESCE(sc.use_kitchen_print, 0) AS store_use_kitchen
        FROM local_invoices i
        LEFT JOIN local_store_config sc ON sc.store_id = i.store_id
        LEFT JOIN local_stores st ON st.store_id = i.store_id
        WHERE ${whereParts.join(' AND ')}
        ORDER BY i.device_created_at DESC, i.local_id DESC
        LIMIT 300
        ''',
        args,
      );

      return rows.map<Map<String, dynamic>>((r) {
        final localId = (r['local_id'] as num).toInt();
        final printedKode = (r['printed_kode'] ?? '').toString().trim();
        final rawServerKode = (r['server_kode'] ?? '').toString().trim();
        final effectiveKode =
            rawServerKode.isNotEmpty ? rawServerKode : printedKode;
        final syncStatus = (r['sync_status'] ?? 'pending').toString();
        final isSynced =
            syncStatus == 'synced' || syncStatus == 'synced_with_warning';
        final serverInvoiceId = (r['server_invoice_id'] as num?)?.toInt() ?? 0;
        final warnings = LocalSyncMonitorRepository.parseSyncWarnings(
          r['sync_warnings']?.toString(),
        );
        final isRenamed =
            rawServerKode.isNotEmpty && rawServerKode != printedKode;

        final rowUserId = (r['user_id'] as num?)?.toInt() ?? 0;
        final kasirNama = (currentUserId != null &&
                currentUserId > 0 &&
                rowUserId == currentUserId &&
                currentKasirNama.trim().isNotEmpty)
            ? currentKasirNama.trim()
            : (rowUserId > 0 ? 'Kasir #$rowUserId' : '');

        final redeemDiscount =
            (r['redeem_discount'] as num?)?.toDouble() ?? 0.0;
        final diskonItem = (r['diskon'] as num?)?.toDouble() ?? 0.0;
        final serverEarn = (r['server_earn_points'] as num?)?.toInt();
        final estEarn = (r['estimated_earn_points'] as num?)?.toInt() ?? 0;
        final pointEarned = serverEarn ?? estEarn;
        final pointRedeemed = (r['redeem_points'] as num?)?.toInt() ?? 0;

        return {
          'id': serverInvoiceId,
          'local_invoice_id': localId,
          'client_tx_uuid': (r['client_tx_uuid'] ?? '').toString(),
          'store': (r['store_nama'] ?? '').toString(),
          'store_id': (r['store_id'] as num?)?.toInt() ?? 0,
          'organisasi_id': (r['organisasi_id'] as num?)?.toInt() ?? 0,
          'kode': effectiveKode,
          'printed_kode': printedKode,
          'server_kode': rawServerKode.isNotEmpty ? rawServerKode : null,
          'is_renamed': isRenamed,
          'tanggal': (r['device_created_at'] ?? '').toString(),
          'created_date': (r['device_created_at'] ?? '').toString(),
          'gross': (r['gross'] as num?)?.toDouble() ?? 0.0,
          'diskon': diskonItem + redeemDiscount,
          'ongkir': (r['ongkir'] as num?)?.toDouble() ?? 0.0,
          'dpp': (r['dpp'] as num?)?.toDouble() ?? 0.0,
          'pajak': (r['pajak'] as num?)?.toDouble() ?? 0.0,
          'total': (r['total'] as num?)?.toDouble() ?? 0.0,
          'bayar': (r['nominal_bayar'] as num?)?.toDouble() ?? 0.0,
          'kembalian': (r['kembalian'] as num?)?.toDouble() ?? 0.0,
          'voucher_kode': (r['voucher_kode'] ?? '').toString(),
          'dim_bp_id': (r['member_id'] as num?)?.toInt() ?? 0,
          'member': (r['member_nama'] ?? '').toString(),
          'member_telp': (r['member_telp'] ?? '').toString(),
          'member_email': (r['member_email'] ?? '').toString(),
          'cara_bayar': (r['cara_bayar_nama'] ?? '').toString(),
          'kasir': kasirNama,
          'channel_id': (r['sales_tipe_id'] as num?)?.toInt() ?? 0,
          'sales_tipe': (r['sales_tipe_nama'] ?? '').toString(),
          'store_wa': (r['store_wa'] as num?)?.toInt() ?? 0,
          'store_is_fnb': ((r['store_is_fnb'] as num?)?.toInt() ?? 0) == 1 ||
              ((r['store_use_kitchen'] as num?)?.toInt() ?? 0) == 1,
          'keterangan': (r['keterangan'] ?? '').toString(),
          'status': '',
          'point_earned': pointEarned,
          'point_redeemed': pointRedeemed,
          'point_discount': redeemDiscount,
          'is_estimated_points': !isSynced && estEarn > 0,
          'sync_status': syncStatus,
          'sync_warnings': warnings,
          'last_error': r['last_error']?.toString(),
          'is_local_only': !isSynced,
        };
      }).toList();
    } catch (e) {
      debugPrint('[LocalInvoiceHistoryRepository] getLocalInvoices error: $e');
      return [];
    }
  }

  /// Gabungkan daftar invoice lokal (`local_invoices`) + remote (`getInvoiceList`)
  /// dengan deduplikasi berdasarkan `server_kode`, `printed_kode`, dan
  /// `server_invoice_id`.
  static List<Map<String, dynamic>> mergeHybridInvoices({
    required List<Map<String, dynamic>> localInvoices,
    required List<Map<String, dynamic>> remoteInvoices,
  }) {
    final localByKode = <String, Map<String, dynamic>>{};
    final localByServerId = <int, Map<String, dynamic>>{};

    for (final loc in localInvoices) {
      final serverKode = (loc['server_kode'] ?? '').toString().trim();
      final printedKode = (loc['printed_kode'] ?? '').toString().trim();
      final kode = (loc['kode'] ?? '').toString().trim();
      final serverId = (loc['id'] as num?)?.toInt() ?? 0;

      if (serverKode.isNotEmpty) localByKode[serverKode] = loc;
      if (printedKode.isNotEmpty) localByKode[printedKode] = loc;
      if (kode.isNotEmpty) localByKode[kode] = loc;
      if (serverId > 0) localByServerId[serverId] = loc;
    }

    final matchedLocalIds = <int>{};
    final merged = <Map<String, dynamic>>[];

    for (final rem in remoteInvoices) {
      final remKode = (rem['kode'] ?? '').toString().trim();
      final remId = int.tryParse(rem['id']?.toString() ?? '') ?? 0;

      final matchedLocal = (remId > 0 ? localByServerId[remId] : null) ??
          (remKode.isNotEmpty ? localByKode[remKode] : null);

      if (matchedLocal != null) {
        final localId = (matchedLocal['local_invoice_id'] as num?)?.toInt();
        if (localId != null && localId > 0) {
          matchedLocalIds.add(localId);
        }
        final localStatus = (matchedLocal['sync_status'] ?? 'synced').toString();
        final effectiveSyncStatus = localStatus == 'synced_with_warning'
            ? 'synced_with_warning'
            : 'synced';
        merged.add({
          ...rem,
          'local_invoice_id': localId,
          'client_tx_uuid': matchedLocal['client_tx_uuid'],
          'printed_kode': matchedLocal['printed_kode'],
          'server_kode': remKode,
          'is_renamed': matchedLocal['is_renamed'] == true ||
              ((matchedLocal['printed_kode'] ?? '').toString().isNotEmpty &&
                  (matchedLocal['printed_kode'] ?? '').toString() != remKode),
          'sync_status': effectiveSyncStatus,
          'sync_warnings': matchedLocal['sync_warnings'] ?? const [],
          'is_local_only': false,
        });
      } else {
        merged.add({
          ...rem,
          'sync_status': 'synced',
          'sync_warnings': const <Map<String, dynamic>>[],
          'is_local_only': false,
        });
      }
    }

    // Tambahkan invoice lokal yang belum muncul di daftar remote
    for (final loc in localInvoices) {
      final localId = (loc['local_invoice_id'] as num?)?.toInt() ?? 0;
      if (localId > 0 && matchedLocalIds.contains(localId)) continue;
      merged.add(Map<String, dynamic>.from(loc));
    }

    // Urutan parity server: REQ VO di atas, lalu created_date DESC, lalu kode DESC
    merged.sort((a, b) {
      final aReqVo = (a['status'] ?? '').toString() == 'REQ VO' ? 1 : 0;
      final bReqVo = (b['status'] ?? '').toString() == 'REQ VO' ? 1 : 0;
      if (aReqVo != bReqVo) return bReqVo.compareTo(aReqVo);

      final aDate = (a['created_date'] ?? a['tanggal'] ?? '').toString();
      final bDate = (b['created_date'] ?? b['tanggal'] ?? '').toString();
      final dateCmp = bDate.compareTo(aDate);
      if (dateCmp != 0) return dateCmp;

      final aKode = (a['kode'] ?? '').toString();
      final bKode = (b['kode'] ?? '').toString();
      return bKode.compareTo(aKode);
    });

    return merged;
  }

  /// Ambil detail item, keterangan, ongkir, & loyalty summary untuk reprint
  /// invoice lokal secara 100% offline.
  static Future<Map<String, dynamic>?> getLocalInvoiceDetail(
    int localInvoiceId, {
    Database? dbOverride,
  }) async {
    if (localInvoiceId <= 0) return null;
    final db = dbOverride ?? await LocalDatabase.instance.ensureInitialized();
    if (db == null) return null;

    try {
      final invRows = await db.query(
        'local_invoices',
        where: 'local_id = ?',
        whereArgs: [localInvoiceId],
        limit: 1,
      );
      if (invRows.isEmpty) return null;
      final inv = invRows.first;

      final itemRows = await db.query(
        'local_invoice_items',
        where: 'local_invoice_id = ?',
        whereArgs: [localInvoiceId],
        orderBy: 'id ASC',
      );

      final items = itemRows.map<Map<String, dynamic>>((r) {
        return {
          'nama': (r['nama'] ?? '').toString(),
          'qty': (r['qty'] as num?)?.toInt() ?? 0,
          'hpj': (r['hpj'] as num?)?.toDouble() ?? 0.0,
          'subtotal': (r['subtotal'] as num?)?.toDouble() ?? 0.0,
          'diskon_persen': (r['diskon_persen'] as num?)?.toDouble() ?? 0.0,
          'diskon_nominal': (r['diskon_nominal'] as num?)?.toDouble() ?? 0.0,
          'packages_notes': (r['packages_notes'] ?? '').toString(),
          'keterangan': (r['keterangan'] ?? '').toString(),
        };
      }).toList();

      final syncStatus = (inv['sync_status'] ?? 'pending').toString();
      final isSynced =
          syncStatus == 'synced' || syncStatus == 'synced_with_warning';
      final memberId = (inv['member_id'] as num?)?.toInt() ?? 0;
      final orgId = (inv['organisasi_id'] as num?)?.toInt() ?? 0;
      final estEarn = (inv['estimated_earn_points'] as num?)?.toInt() ?? 0;
      final serverEarn = (inv['server_earn_points'] as num?)?.toInt();
      final pointEarned = serverEarn ?? estEarn;
      final pointRedeemed = (inv['redeem_points'] as num?)?.toInt() ?? 0;
      final pointDiscount = (inv['redeem_discount'] as num?)?.toDouble() ?? 0.0;

      int activePoints = 0;
      if (memberId > 0 && orgId > 0) {
        final memRows = await db.query(
          'local_members',
          columns: ['active_point'],
          where: 'organisasi_id = ? AND dim_bp_id = ?',
          whereArgs: [orgId, memberId],
          limit: 1,
        );
        if (memRows.isNotEmpty) {
          activePoints = (memRows.first['active_point'] as num?)?.toInt() ?? 0;
        }
      }

      final showLoyalty = pointEarned > 0 || pointRedeemed > 0;
      final Map<String, dynamic>? loyaltySummary = showLoyalty
          ? {
              'show_loyalty': true,
              'point_earned': pointEarned,
              'point_redeemed': pointRedeemed,
              'point_discount': pointDiscount,
              'active_points':
                  !isSynced ? (activePoints + estEarn) : activePoints,
              if (!isSynced && estEarn > 0)
                'status_note': 'Estimasi poin (diproses saat sync)',
            }
          : null;

      // Hitung jumlah print lokal sebelumnya untuk copyCount ribbon
      final prevPrints = Sqflite.firstIntValue(
            await db.rawQuery(
              'SELECT COUNT(*) FROM local_print_queue WHERE local_invoice_id = ?',
              [localInvoiceId],
            ),
          ) ??
          0;

      return {
        'items': items,
        'keterangan': (inv['keterangan'] ?? '').toString(),
        'ongkir': (inv['ongkir'] as num?)?.toDouble() ?? 0.0,
        'dpp': (inv['dpp'] as num?)?.toDouble() ?? 0.0,
        'pajak': (inv['pajak'] as num?)?.toDouble() ?? 0.0,
        'loyalty_summary': loyaltySummary,
        'local_print_count': prevPrints,
      };
    } catch (e) {
      debugPrint(
        '[LocalInvoiceHistoryRepository] getLocalInvoiceDetail error: $e',
      );
      return null;
    }
  }

  /// Cek apakah nomor invoice tertentu ada di SQLite lokal dan BELUM `synced`
  /// (dipakai untuk memberi pesan jelas bila kasir mencoba Retur sebelum sync).
  static Future<bool> isInvoiceUnsyncedLocally(
    String invoiceKode, {
    String? baseUrlOverride,
    Database? dbOverride,
  }) async {
    final clean = invoiceKode.trim();
    if (clean.isEmpty) return false;
    final db = dbOverride ?? await LocalDatabase.instance.ensureInitialized();
    if (db == null) return false;

    final scopedUrl = (baseUrlOverride ?? ApiService.baseUrl).trim();
    try {
      final rows = await db.query(
        'local_invoices',
        columns: ['sync_status'],
        where:
            "(base_url = '' OR base_url = ?) AND (printed_kode = ? OR server_kode = ?)",
        whereArgs: [scopedUrl, clean, clean],
        limit: 1,
      );
      if (rows.isEmpty) return false;
      final st = (rows.first['sync_status'] ?? '').toString();
      return st != 'synced' && st != 'synced_with_warning';
    } catch (_) {
      return false;
    }
  }
}
