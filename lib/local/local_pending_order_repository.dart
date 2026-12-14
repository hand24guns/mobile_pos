import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';

import '../services/api_service.dart';
import 'clock_service.dart';
import 'local_cart_repository.dart';
import 'local_database.dart';

/// Repository SQLite lokal untuk Phase 5b — Pending Order Lokal per Device.
///
/// Menyimpan & memulihkan keranjang tertunda (`Hold` / `Retrieve`) secara
/// 100% offline di tablet yang sama (`local_pending_orders` &
/// `local_pending_order_items`), sementara pending lintas tablet tetap
/// berjalan online via `tr_sales_order` (`PendingOrderService`).
class LocalPendingOrderRepository {
  LocalPendingOrderRepository._();

  /// Simpan atau perbarui pending order lokal dari isi `local_cart_items` &
  /// `local_cart_meta` saat ini dalam 1 ACID SQLite transaction, lalu
  /// kosongkan keranjang aktif.
  static Future<Map<String, dynamic>> savePendingFromLocalCart({
    required int storeId,
    required int organisasiId,
    required int userId,
    required int salesTipeId,
    String salesTipeNama = '',
    String label = '',
    String keterangan = '',
    double ongkir = 0,
    String deviceCode = '',
    int? localPendingOrderId,
    String? baseUrlOverride,
    DateTime? effectiveNowOverride,
    Database? dbOverride,
  }) async {
    final db = dbOverride ?? await LocalDatabase.instance.ensureInitialized();
    if (db == null) {
      return {
        'success': false,
        'message': 'Database lokal tidak tersedia.',
      };
    }

    final scopedUrl = (baseUrlOverride ?? ApiService.baseUrl).trim();
    final effectiveNow =
        effectiveNowOverride ?? ClockService.instance.effectiveNow();
    final deviceCreatedAt = ClockService.formatWibDateTimeSql(effectiveNow);
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final cleanLabel = label.trim();
    final cleanKet = keterangan.trim();
    final safeOngkir = ongkir < 0 ? 0.0 : ongkir;

    try {
      return await db.transaction<Map<String, dynamic>>((txn) async {
        final cartRows = await txn.query(
          'local_cart_items',
          where: 'store_id = ?',
          whereArgs: [storeId],
          orderBy: 'id ASC',
        );
        if (cartRows.isEmpty) {
          return {
            'success': false,
            'message': 'Keranjang belanja lokal kosong.',
          };
        }

        final metaRows = await txn.query(
          'local_cart_meta',
          where: 'store_id = ?',
          whereArgs: [storeId],
          limit: 1,
        );
        final meta = metaRows.isNotEmpty
            ? LocalCartMeta.fromRow(metaRows.first)
            : LocalCartMeta(
                storeId: storeId,
                organisasiId: organisasiId,
                salesTipeId: salesTipeId,
              );

        final effectiveOrgId =
            organisasiId > 0 ? organisasiId : meta.organisasiId;
        final effectiveSalesTipeId =
            salesTipeId > 0 ? salesTipeId : meta.salesTipeId;
        final resolvedKet =
            cleanKet.isNotEmpty ? cleanKet : meta.keterangan.trim();
        final resolvedOngkir = safeOngkir > 0 ? safeOngkir : meta.ongkir;

        String resolvedSalesTipeNama = salesTipeNama.trim();
        if (resolvedSalesTipeNama.isEmpty && effectiveSalesTipeId > 0) {
          final chRows = await txn.query(
            'local_channels',
            columns: ['nama'],
            where: 'store_id = ? AND dim_salestipe_id = ?',
            whereArgs: [storeId, effectiveSalesTipeId],
            limit: 1,
          );
          if (chRows.isNotEmpty) {
            resolvedSalesTipeNama = (chRows.first['nama'] ?? '').toString();
          }
        }

        double gross = 0;
        double total = 0;
        for (final r in cartRows) {
          final qty = (r['qty'] as num?)?.toDouble() ?? 0;
          final hpj = (r['hpj'] as num?)?.toDouble() ?? 0;
          final sub = (r['subtotal'] as num?)?.toDouble() ?? 0;
          gross += qty * hpj;
          total += sub;
        }
        final diskon = (gross - total) < 0 ? 0.0 : (gross - total);

        int pendingId;
        String kode;

        if (localPendingOrderId != null && localPendingOrderId > 0) {
          final existing = await txn.query(
            'local_pending_orders',
            columns: ['id', 'kode'],
            where: 'id = ? AND store_id = ?',
            whereArgs: [localPendingOrderId, storeId],
            limit: 1,
          );
          if (existing.isNotEmpty) {
            pendingId = (existing.first['id'] as num).toInt();
            kode = (existing.first['kode'] ?? '').toString();
            await txn.update(
              'local_pending_orders',
              {
                'organisasi_id': effectiveOrgId,
                'user_id': userId,
                'label': cleanLabel,
                'sales_tipe_id': effectiveSalesTipeId,
                'sales_tipe_nama': resolvedSalesTipeNama,
                'member_id': meta.memberId,
                'member_nama': meta.memberNama,
                'member_telp': meta.memberTelp,
                'member_email': meta.memberEmail,
                'member_diskon_grupbp': meta.memberDiskonGrupBp,
                'member_active_point': meta.memberActivePoint,
                'ongkir': resolvedOngkir,
                'keterangan': resolvedKet,
                'gross': gross,
                'diskon': diskon,
                'total': total,
                'updated_at': nowMs,
              },
              where: 'id = ?',
              whereArgs: [pendingId],
            );
            await txn.delete(
              'local_pending_order_items',
              where: 'local_pending_order_id = ?',
              whereArgs: [pendingId],
            );
          } else {
            kode = _buildLocalHoldKode(effectiveNow, deviceCode);
            pendingId = await txn.insert('local_pending_orders', {
              'base_url': scopedUrl,
              'store_id': storeId,
              'organisasi_id': effectiveOrgId,
              'user_id': userId,
              'kode': kode,
              'label': cleanLabel,
              'sales_tipe_id': effectiveSalesTipeId,
              'sales_tipe_nama': resolvedSalesTipeNama,
              'member_id': meta.memberId,
              'member_nama': meta.memberNama,
              'member_telp': meta.memberTelp,
              'member_email': meta.memberEmail,
              'member_diskon_grupbp': meta.memberDiskonGrupBp,
              'member_active_point': meta.memberActivePoint,
              'ongkir': resolvedOngkir,
              'keterangan': resolvedKet,
              'gross': gross,
              'diskon': diskon,
              'total': total,
              'device_created_at': deviceCreatedAt,
              'created_at': nowMs,
              'updated_at': nowMs,
            });
          }
        } else {
          kode = _buildLocalHoldKode(effectiveNow, deviceCode);
          pendingId = await txn.insert('local_pending_orders', {
            'base_url': scopedUrl,
            'store_id': storeId,
            'organisasi_id': effectiveOrgId,
            'user_id': userId,
            'kode': kode,
            'label': cleanLabel,
            'sales_tipe_id': effectiveSalesTipeId,
            'sales_tipe_nama': resolvedSalesTipeNama,
            'member_id': meta.memberId,
            'member_nama': meta.memberNama,
            'member_telp': meta.memberTelp,
            'member_email': meta.memberEmail,
            'member_diskon_grupbp': meta.memberDiskonGrupBp,
            'member_active_point': meta.memberActivePoint,
            'ongkir': resolvedOngkir,
            'keterangan': resolvedKet,
            'gross': gross,
            'diskon': diskon,
            'total': total,
            'device_created_at': deviceCreatedAt,
            'created_at': nowMs,
            'updated_at': nowMs,
          });
        }

        for (final r in cartRows) {
          await txn.insert('local_pending_order_items', {
            'local_pending_order_id': pendingId,
            'dim_produk_id': (r['dim_produk_id'] as num?)?.toInt() ?? 0,
            'kode': (r['kode'] ?? '').toString(),
            'nama': (r['nama'] ?? '').toString(),
            'qty': (r['qty'] as num?)?.toInt() ?? 1,
            'base_hpj': (r['base_hpj'] as num?)?.toDouble() ?? 0.0,
            'package_addon_harga':
                (r['package_addon_harga'] as num?)?.toDouble() ?? 0.0,
            'hpj': (r['hpj'] as num?)?.toDouble() ?? 0.0,
            'packages_notes': (r['packages_notes'] ?? '').toString(),
            'keterangan': (r['keterangan'] ?? '').toString(),
            'diskon_persen': (r['diskon_persen'] as num?)?.toDouble() ?? 0.0,
            'diskon_nominal': (r['diskon_nominal'] as num?)?.toDouble() ?? 0.0,
            'subtotal': (r['subtotal'] as num?)?.toDouble() ?? 0.0,
            'is_free': (r['is_free'] as num?)?.toInt() ?? 0,
            'free_reason': r['free_reason'],
            'is_gift_eligible': (r['is_gift_eligible'] as num?)?.toInt() ?? 0,
            'diskon_source': (r['diskon_source'] ?? 'normal').toString(),
          });
        }

        // Kosongkan keranjang aktif setelah disimpan ke pending lokal
        await txn.delete(
          'local_cart_items',
          where: 'store_id = ?',
          whereArgs: [storeId],
        );
        await txn.delete(
          'local_cart_meta',
          where: 'store_id = ?',
          whereArgs: [storeId],
        );
        await txn.delete(
          'local_cart_kemasan',
          where: 'store_id = ?',
          whereArgs: [storeId],
        );

        return {
          'success': true,
          'id': pendingId,
          'kode': kode,
          'source': 'local',
        };
      });
    } catch (e) {
      debugPrint('[LocalPendingOrderRepository] savePending error: $e');
      return {
        'success': false,
        'message': 'Gagal menyimpan pending order lokal: $e',
      };
    }
  }

  /// Ambil daftar pending order lokal untuk [storeId].
  /// Format item selaras dengan `PendingOrderService.getPendingOrders` +
  /// penanda `source: 'local'`.
  static Future<List<Map<String, dynamic>>> listPendingOrders({
    required int storeId,
    String? baseUrlOverride,
    Database? dbOverride,
  }) async {
    final db = dbOverride ?? await LocalDatabase.instance.ensureInitialized();
    if (db == null) return [];

    final scopedUrl = (baseUrlOverride ?? ApiService.baseUrl).trim();
    try {
      final rows = await db.rawQuery(
        '''
        SELECT o.*,
               (SELECT COUNT(*) FROM local_pending_order_items it
                WHERE it.local_pending_order_id = o.id) AS item_count
        FROM local_pending_orders o
        WHERE o.store_id = ?
          AND (o.base_url = '' OR o.base_url = ?)
        ORDER BY o.updated_at DESC, o.id DESC
        ''',
        [storeId, scopedUrl],
      );

      return rows.map<Map<String, dynamic>>((r) {
        return {
          'id': (r['id'] as num).toInt(),
          'local_pending_id': (r['id'] as num).toInt(),
          'source': 'local',
          'kode': (r['kode'] ?? '').toString(),
          'label': (r['label'] ?? '').toString(),
          'member': (r['member_nama'] ?? '').toString(),
          'member_id': (r['member_id'] as num?)?.toInt(),
          'member_telp': (r['member_telp'] ?? '').toString(),
          'member_email': (r['member_email'] ?? '').toString(),
          'salestipe_id': (r['sales_tipe_id'] as num?)?.toInt() ?? 0,
          'salestipe_nama': (r['sales_tipe_nama'] ?? '').toString(),
          'keterangan': (r['keterangan'] ?? '').toString(),
          'gross': (r['gross'] as num?)?.toDouble() ?? 0.0,
          'diskon': (r['diskon'] as num?)?.toDouble() ?? 0.0,
          'total': (r['total'] as num?)?.toDouble() ?? 0.0,
          'ongkir': (r['ongkir'] as num?)?.toDouble() ?? 0.0,
          'item_count': (r['item_count'] as num?)?.toInt() ?? 0,
          'created_date': (r['device_created_at'] ?? '').toString(),
          'status': 'LOCAL',
        };
      }).toList();
    } catch (e) {
      debugPrint('[LocalPendingOrderRepository] listPendingOrders error: $e');
      return [];
    }
  }

  /// Gabungkan pending lokal (`source: 'local'`) dan pending cloud
  /// (`source: 'cloud'`) dengan label sumber yang jelas.
  static List<Map<String, dynamic>> mergePendingOrders({
    required List<Map<String, dynamic>> localOrders,
    required List<Map<String, dynamic>> cloudOrders,
  }) {
    final merged = <Map<String, dynamic>>[];

    for (final lo in localOrders) {
      merged.add({
        ...lo,
        'source': 'local',
      });
    }
    for (final co in cloudOrders) {
      merged.add({
        ...co,
        'source': 'cloud',
      });
    }

    merged.sort((a, b) {
      final aDate = (a['created_date'] ?? '').toString();
      final bDate = (b['created_date'] ?? '').toString();
      return bDate.compareTo(aDate);
    });
    return merged;
  }

  /// Pulihkan pending order lokal ke `local_cart_items` & `local_cart_meta`
  /// dalam 1 transaksi SQLite (100% offline, harga & pilihan package terjaga).
  static Future<Map<String, dynamic>> retrievePendingToLocalCart({
    required int localPendingOrderId,
    required int storeId,
    required int organisasiId,
    Database? dbOverride,
  }) async {
    final db = dbOverride ?? await LocalDatabase.instance.ensureInitialized();
    if (db == null) {
      return {
        'success': false,
        'message': 'Database lokal tidak tersedia.',
      };
    }

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    try {
      return await db.transaction<Map<String, dynamic>>((txn) async {
        final headerRows = await txn.query(
          'local_pending_orders',
          where: 'id = ? AND store_id = ?',
          whereArgs: [localPendingOrderId, storeId],
          limit: 1,
        );
        if (headerRows.isEmpty) {
          return {
            'success': false,
            'message': 'Pending order lokal tidak ditemukan.',
          };
        }

        final header = headerRows.first;
        final itemRows = await txn.query(
          'local_pending_order_items',
          where: 'local_pending_order_id = ?',
          whereArgs: [localPendingOrderId],
          orderBy: 'id ASC',
        );
        if (itemRows.isEmpty) {
          return {
            'success': false,
            'message': 'Item pending order lokal kosong.',
          };
        }

        // Kosongkan cart lokal lama terlebih dahulu
        await txn.delete(
          'local_cart_items',
          where: 'store_id = ?',
          whereArgs: [storeId],
        );
        await txn.delete(
          'local_cart_kemasan',
          where: 'store_id = ?',
          whereArgs: [storeId],
        );

        final effectiveOrgId =
            organisasiId > 0 ? organisasiId : ((header['organisasi_id'] as num?)?.toInt() ?? 0);
        final salesTipeId = (header['sales_tipe_id'] as num?)?.toInt() ?? 0;
        final memberIdRaw = (header['member_id'] as num?)?.toInt();
        final memberId =
            (memberIdRaw != null && memberIdRaw > 0) ? memberIdRaw : null;

        await txn.insert(
          'local_cart_meta',
          {
            'store_id': storeId,
            'organisasi_id': effectiveOrgId,
            'sales_tipe_id': salesTipeId,
            'member_id': memberId,
            'member_nama': (header['member_nama'] ?? '').toString(),
            'member_telp': (header['member_telp'] ?? '').toString(),
            'member_email': (header['member_email'] ?? '').toString(),
            'member_diskon_grupbp':
                (header['member_diskon_grupbp'] as num?)?.toDouble() ?? 0.0,
            'member_active_point':
                (header['member_active_point'] as num?)?.toInt() ?? 0,
            'voucher_kode': '',
            'voucher_json': null,
            'redeem_points': 0,
            'ongkir': (header['ongkir'] as num?)?.toDouble() ?? 0.0,
            'keterangan': (header['keterangan'] ?? '').toString(),
            'updated_at': nowMs,
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );

        for (final it in itemRows) {
          await txn.insert('local_cart_items', {
            'store_id': storeId,
            'dim_produk_id': (it['dim_produk_id'] as num?)?.toInt() ?? 0,
            'kode': (it['kode'] ?? '').toString(),
            'nama': (it['nama'] ?? '').toString(),
            'qty': (it['qty'] as num?)?.toInt() ?? 1,
            'base_hpj': (it['base_hpj'] as num?)?.toDouble() ?? 0.0,
            'package_addon_harga':
                (it['package_addon_harga'] as num?)?.toDouble() ?? 0.0,
            'hpj': (it['hpj'] as num?)?.toDouble() ?? 0.0,
            'packages_notes': (it['packages_notes'] ?? '').toString(),
            'keterangan': (it['keterangan'] ?? '').toString(),
            'diskon_persen': (it['diskon_persen'] as num?)?.toDouble() ?? 0.0,
            'diskon_nominal':
                (it['diskon_nominal'] as num?)?.toDouble() ?? 0.0,
            'subtotal': (it['subtotal'] as num?)?.toDouble() ?? 0.0,
            'is_free': (it['is_free'] as num?)?.toInt() ?? 0,
            'free_reason': it['free_reason'],
            'is_gift_eligible': (it['is_gift_eligible'] as num?)?.toInt() ?? 0,
            'diskon_source': (it['diskon_source'] ?? 'normal').toString(),
            'created_at': nowMs,
            'updated_at': nowMs,
          });
        }

        final memberNama = (header['member_nama'] ?? '').toString();
        final memberTelp = (header['member_telp'] ?? '').toString();
        final memberDisplay = memberTelp.isNotEmpty
            ? '$memberNama - $memberTelp'
            : memberNama;

        return {
          'success': true,
          'local_pending_id': localPendingOrderId,
          'kode': (header['kode'] ?? '').toString(),
          'order_nama': (header['label'] ?? '').toString(),
          'salestipe_id': salesTipeId,
          'member_id': memberId ?? 0,
          'member': memberDisplay,
          'member_nama': memberNama,
          'member_email': (header['member_email'] ?? '').toString(),
          'member_active_point':
              (header['member_active_point'] as num?)?.toInt() ?? 0,
          'ongkir': (header['ongkir'] as num?)?.toDouble() ?? 0.0,
          'keterangan': (header['keterangan'] ?? '').toString(),
        };
      });
    } catch (e) {
      debugPrint(
        '[LocalPendingOrderRepository] retrievePendingToLocalCart error: $e',
      );
      return {
        'success': false,
        'message': 'Gagal memuat pending order lokal: $e',
      };
    }
  }

  /// Ambil detail item pending lokal untuk keperluan cetak struk pending
  /// (Customer / Kitchen / Both) secara 100% offline.
  static Future<Map<String, dynamic>> getLocalPendingOrderItems({
    required int localPendingOrderId,
    Database? dbOverride,
  }) async {
    final db = dbOverride ?? await LocalDatabase.instance.ensureInitialized();
    if (db == null) return {'success': false, 'data': []};

    try {
      final headerRows = await db.query(
        'local_pending_orders',
        where: 'id = ?',
        whereArgs: [localPendingOrderId],
        limit: 1,
      );
      if (headerRows.isEmpty) {
        return {'success': false, 'data': []};
      }
      final header = headerRows.first;
      final itemRows = await db.query(
        'local_pending_order_items',
        where: 'local_pending_order_id = ?',
        whereArgs: [localPendingOrderId],
        orderBy: 'id ASC',
      );

      final items = itemRows.map<Map<String, dynamic>>((r) {
        return {
          'nama': (r['nama'] ?? '').toString(),
          'kode': (r['kode'] ?? '').toString(),
          'qty': (r['qty'] as num?)?.toInt() ?? 0,
          'hpj': (r['hpj'] as num?)?.toDouble() ?? 0.0,
          'subtotal': (r['subtotal'] as num?)?.toDouble() ?? 0.0,
          'diskon_persen': (r['diskon_persen'] as num?)?.toDouble() ?? 0.0,
          'diskon_nominal': (r['diskon_nominal'] as num?)?.toDouble() ?? 0.0,
          'packages_notes': (r['packages_notes'] ?? '').toString(),
          'keterangan': (r['keterangan'] ?? '').toString(),
        };
      }).toList();

      final createdDate = (header['device_created_at'] ?? '').toString();
      return {
        'success': true,
        'data': items,
        'total': (header['total'] as num?)?.toDouble() ?? 0.0,
        'gross': (header['gross'] as num?)?.toDouble() ?? 0.0,
        'diskon': (header['diskon'] as num?)?.toDouble() ?? 0.0,
        'salestipe_id': (header['sales_tipe_id'] as num?)?.toInt() ?? 0,
        'salestipe_nama': (header['sales_tipe_nama'] ?? '').toString(),
        'keterangan_order': (header['keterangan'] ?? '').toString(),
        'tanggal': createdDate.length >= 10
            ? createdDate.substring(0, 10)
            : createdDate,
        'created_date': createdDate,
      };
    } catch (e) {
      debugPrint(
        '[LocalPendingOrderRepository] getLocalPendingOrderItems error: $e',
      );
      return {'success': false, 'data': []};
    }
  }

  /// Hapus pending order lokal (dipanggil saat user hapus manual atau setelah
  /// transaksi dari pending lokal tersebut selesai dibayar).
  static Future<bool> deletePendingOrder(
    int localPendingOrderId, {
    Database? dbOverride,
  }) async {
    if (localPendingOrderId <= 0) return false;
    final db = dbOverride ?? await LocalDatabase.instance.ensureInitialized();
    if (db == null) return false;

    try {
      return await db.transaction<bool>((txn) async {
        await txn.delete(
          'local_pending_order_items',
          where: 'local_pending_order_id = ?',
          whereArgs: [localPendingOrderId],
        );
        final deleted = await txn.delete(
          'local_pending_orders',
          where: 'id = ?',
          whereArgs: [localPendingOrderId],
        );
        return deleted > 0;
      });
    } catch (e) {
      debugPrint('[LocalPendingOrderRepository] deletePendingOrder error: $e');
      return false;
    }
  }

  static String _buildLocalHoldKode(DateTime instant, String deviceCode) {
    final wib = ClockService.toWibDateTime(instant);
    final hh = wib.hour.toString().padLeft(2, '0');
    final mi = wib.minute.toString().padLeft(2, '0');
    final ss = wib.second.toString().padLeft(2, '0');
    final code = deviceCode.trim().toUpperCase();
    final devPart = code.isNotEmpty ? '$code-' : '';
    return 'HOLD-$devPart$hh$mi$ss';
  }
}
