import 'dart:convert';
import 'package:sqflite/sqflite.dart';
import '../models/cart_item.dart';
import 'clock_service.dart';
import 'engines/local_discount_engine.dart';
import 'engines/local_kemasan_engine.dart';
import 'engines/local_loyalty_estimator.dart';
import 'engines/local_package_formatter.dart';
import 'engines/local_pricing_engine.dart';
import 'engines/local_summary_engine.dart';
import 'local_database.dart';
import 'master_sync_service.dart';

class LocalCartSnapshot {
  final List<CartItem> items;
  final Map<int, int> produkIdByRowId;
  final LocalSummaryResult summary;
  final Map<String, dynamic> loyalty;
  final int salesTipeId;
  final int? memberId;
  final String memberNama;
  final String memberTelp;
  final String memberEmail;
  final bool memberHasTelp;
  final bool memberHasEmail;
  final double memberDiskonGrupBp;
  final int memberActivePoint;
  final String activeVoucher;
  final bool voucherValid;
  final String voucherReason;
  final bool kemasanOverrideActive;
  final String kemasanSumber;
  final Map<int, int> kemasanItems;
  final String kemasanSummary;
  final double taxPercent;

  const LocalCartSnapshot({
    required this.items,
    required this.produkIdByRowId,
    required this.summary,
    required this.loyalty,
    required this.salesTipeId,
    required this.memberId,
    required this.memberNama,
    required this.memberTelp,
    required this.memberEmail,
    this.memberHasTelp = false,
    this.memberHasEmail = false,
    required this.memberDiskonGrupBp,
    required this.memberActivePoint,
    required this.activeVoucher,
    required this.voucherValid,
    required this.voucherReason,
    required this.kemasanOverrideActive,
    required this.kemasanSumber,
    required this.kemasanItems,
    required this.kemasanSummary,
    required this.taxPercent,
  });
}

class LocalCartMutationResult {
  final bool success;
  final String? message;
  final bool kemasanReset;
  final bool voucherValid;
  final String voucherReason;
  final LocalCartSnapshot? snapshot;

  const LocalCartMutationResult({
    required this.success,
    this.message,
    this.kemasanReset = false,
    this.voucherValid = true,
    this.voucherReason = '',
    this.snapshot,
  });
}

/// Repository keranjang & katalog lokal berbasis SQLite (Phase 3 / F2-1).
/// Dipakai khusus saat `offline_first_enabled == true` agar seluruh interaksi
/// katalog, cart, diskon, kemasan, dan estimasi loyalty berjalan instan (~0ms)
/// baik saat online maupun offline di tengah shift.
class LocalCartRepository {
  LocalCartRepository._();

  // ============================================================
  // MASTER DATA LOOKUP LOKAL (Channels, Cara Bayar, Produk, Package, Member)
  // ============================================================

  static Future<List<Map<String, dynamic>>> getChannels(int storeId) async {
    final db = await LocalDatabase.instance.ensureInitialized();
    if (db == null) return const [];
    final rows = await db.query(
      'local_channels',
      where: 'store_id = ?',
      whereArgs: [storeId],
      orderBy: 'is_default DESC, nama ASC',
    );
    return rows.map((r) => Map<String, dynamic>.from(r)).toList();
  }

  static Future<List<Map<String, dynamic>>> getCaraBayar(int storeId) async {
    final db = await LocalDatabase.instance.ensureInitialized();
    if (db == null) return const [];
    final rows = await db.query(
      'local_cara_bayar',
      where: 'store_id = ?',
      whereArgs: [storeId],
      orderBy: 'dim_carabayar_id ASC',
    );
    return rows.map((r) => Map<String, dynamic>.from(r)).toList();
  }

  static Future<List<Map<String, dynamic>>> searchProducts({
    required int storeId,
    required int salesTipeId,
    required String term,
  }) async {
    final db = await LocalDatabase.instance.ensureInitialized();
    if (db == null) return const [];
    final clean = term.trim();
    if (clean.isEmpty) return const [];

    final like = '%$clean%';
    final rows = await db.query(
      'local_products',
      where: 'store_id = ? AND (LOWER(kode) LIKE LOWER(?) OR LOWER(nama) LIKE LOWER(?))',
      whereArgs: [storeId, like, like],
      orderBy: 'CASE WHEN LOWER(kode) = LOWER(?) THEN 0 ELSE 1 END, nama ASC',
      limit: 50,
    );
    if (rows.isEmpty) return const [];

    final prices = await _loadPriceMap(db, storeId);
    return rows.map((r) {
      final pid = _asInt(r['dim_produk_id']);
      final hpj = LocalPricingEngine.resolveBasePrice(
        produkId: pid,
        salesTipeId: salesTipeId,
        pricesByProduct: prices,
        fallbackHpj: _asDouble(r['hpj']),
      );
      return {
        'dim_produk_id': pid,
        'id': pid,
        'kode': (r['kode'] ?? '').toString(),
        'nama': (r['nama'] ?? '').toString(),
        'hpj': hpj,
        'is_package': _asInt(r['is_package']),
        'is_gift': _asInt(r['is_gift']),
        'image': (r['image'] ?? '').toString(),
        'image_url': r['image_url'],
      };
    }).toList();
  }

  /// Muat produk bergambar per kategori dari SQLite lokal (struktur identik
  /// `ProductService.getImageProducts` untuk `widgets_grid.dart`).
  static Future<List<Map<String, dynamic>>> getImageCategories({
    required int storeId,
    required int salesTipeId,
  }) async {
    final db = await LocalDatabase.instance.ensureInitialized();
    if (db == null) return const [];

    final catRows = await db.query(
      'local_categories',
      where: 'store_id = ?',
      whereArgs: [storeId],
      orderBy: 'dim_jnsproduk_id ASC',
    );
    final prodRows = await db.query(
      'local_products',
      where: 'store_id = ?',
      whereArgs: [storeId],
      orderBy: 'nama ASC',
    );
    if (prodRows.isEmpty) return const [];

    final prices = await _loadPriceMap(db, storeId);
    final catNameById = <int, String>{};
    for (final c in catRows) {
      catNameById[_asInt(c['dim_jnsproduk_id'])] = (c['nama'] ?? '').toString();
    }

    final grouped = <int, List<Map<String, dynamic>>>{};
    for (final r in prodRows) {
      final pid = _asInt(r['dim_produk_id']);
      final catId = _asInt(r['dim_jnsproduk_id']);
      final imgUrl = (r['image_url'] ?? '').toString().trim();
      final imgFile = (r['image'] ?? '').toString().trim();
      final hpj = LocalPricingEngine.resolveBasePrice(
        produkId: pid,
        salesTipeId: salesTipeId,
        pricesByProduct: prices,
        fallbackHpj: _asDouble(r['hpj']),
      );
      grouped.putIfAbsent(catId, () => []).add({
        'dim_produk_id': pid,
        'kode': (r['kode'] ?? '').toString(),
        'nama': (r['nama'] ?? '').toString(),
        'hpj': hpj,
        'image': imgUrl.isNotEmpty ? imgUrl : imgFile,
        'image_url': imgUrl.isNotEmpty ? imgUrl : null,
        'is_package': _asInt(r['is_package']),
      });
    }

    final result = <Map<String, dynamic>>[];
    for (final c in catRows) {
      final cid = _asInt(c['dim_jnsproduk_id']);
      final list = grouped.remove(cid);
      if (list != null && list.isNotEmpty) {
        result.add({
          'id': cid,
          'nama': (c['nama'] ?? 'Lainnya').toString(),
          'produk': list,
        });
      }
    }
    grouped.forEach((cid, list) {
      if (list.isNotEmpty) {
        result.add({
          'id': cid,
          'nama': catNameById[cid] ?? 'Lainnya',
          'produk': list,
        });
      }
    });
    return result;
  }

  /// Cek detail package & addon pre-resolved secara lokal untuk `PackageDialog`.
  static Future<Map<String, dynamic>> checkPackage({
    required int storeId,
    required int salesTipeId,
    required String sku,
  }) async {
    final db = await LocalDatabase.instance.ensureInitialized();
    if (db == null) return {'is_package': false};

    final prod = await _findProductBySku(db, storeId, sku);
    if (prod == null) return {'is_package': false};
    final isPkg = _asInt(prod['is_package']) == 1;
    final pid = _asInt(prod['dim_produk_id']);
    final prices = await _loadPriceMap(db, storeId);
    final hpj = LocalPricingEngine.resolveBasePrice(
      produkId: pid,
      salesTipeId: salesTipeId,
      pricesByProduct: prices,
      fallbackHpj: _asDouble(prod['hpj']),
    );
    if (!isPkg) {
      return {
        'is_package': false,
        'dim_produk_id': pid,
        'kode': (prod['kode'] ?? '').toString(),
        'nama': (prod['nama'] ?? '').toString(),
        'hpj': hpj,
      };
    }

    final isianRows = await db.query(
      'local_package_isian',
      where: 'store_id = ? AND dim_produk_id = ?',
      whereArgs: [storeId, pid],
      orderBy: 'm_package_isian_id ASC',
    );
    final addonRows = await db.query(
      'local_package_addons',
      where: 'store_id = ? AND dim_produk_id = ?',
      whereArgs: [storeId, pid],
      orderBy: 'grup ASC, m_package_addon_id ASC',
    );

    final addonGroups = <String, Map<String, dynamic>>{};
    for (final a in addonRows) {
      final grup = (a['grup'] ?? 'extra').toString();
      final grupLabel = (a['grup_label'] ?? grup).toString();
      final tipePilihan = (a['tipe_pilihan'] ?? 'multiple').toString();
      final group = addonGroups.putIfAbsent(
        grup,
        () => {
          'grup': grup,
          'grup_label': grupLabel,
          'tipe_pilihan': tipePilihan,
          'items': <Map<String, dynamic>>[],
        },
      );
      (group['items'] as List<Map<String, dynamic>>).add({
        'm_package_addon_id': _asInt(a['m_package_addon_id']),
        'nama': (a['nama'] ?? '').toString(),
        'harga_tambah': _asDouble(a['harga_tambah']),
        'grup': grup,
        'grup_label': grupLabel,
      });
    }

    return {
      'is_package': true,
      'dim_produk_id': pid,
      'kode': (prod['kode'] ?? '').toString(),
      'nama': (prod['nama'] ?? '').toString(),
      'hpj': hpj,
      'isian': isianRows
          .map((e) => {
                'm_package_isian_id': _asInt(e['m_package_isian_id']),
                'nama': (e['nama'] ?? '').toString(),
              })
          .toList(),
      'addon_groups': addonGroups,
    };
  }

  /// Normalisasi digit awalan nomor HP Indonesia (`62...` -> `0...`) untuk
  /// perbandingan prioritas prefix dengan `telp_masked` (F2 Gelombang 2B).
  static String _normalizePhonePrefixDigits(String raw) {
    final digits = raw.replaceAll(RegExp(r'\D+'), '');
    if (digits.startsWith('62') && digits.length >= 3) {
      return '0${digits.substring(2)}';
    }
    return digits;
  }

  /// Cari member dari cache SQLite `local_members` (terindeks nama, telp termasking,
  /// 4 digit terakhir HP `telp_last4`, kode). F2: tidak mengembalikan PII email mentah.
  /// Gelombang 2B: jika kasir mengetik nomor HP penuh (mis. `081234567890` atau
  /// `+62 812-3456-7890`), otomatis ekstrak 4 digit terakhir untuk mencocokkan
  /// `telp_last4` dan prioritaskan hasil yang awalan `telp_masked`-nya cocok.
  static Future<List<Map<String, dynamic>>> searchMembers({
    required int organisasiId,
    required String keyword,
    bool loyaltyActive = false,
  }) async {
    final db = await LocalDatabase.instance.ensureInitialized();
    if (db == null) return const [];
    final q = keyword.trim();
    if (q.isEmpty) return const [];

    final like = '%$q%';
    final hasLetters = RegExp(r'[a-zA-Z]').hasMatch(q);
    final digitsOnly = q.replaceAll(RegExp(r'\D+'), '');
    final phoneLast4Query = (!hasLetters && digitsOnly.length >= 4)
        ? digitsOnly.substring(digitsOnly.length - 4)
        : '';

    final whereBuffer = StringBuffer(
      'organisasi_id = ? AND (LOWER(nama) LIKE LOWER(?) OR LOWER(telp) LIKE LOWER(?) OR LOWER(telp_last4) LIKE LOWER(?) OR LOWER(kode) LIKE LOWER(?)',
    );
    final whereArgs = <Object?>[organisasiId, like, like, like, like];
    if (phoneLast4Query.isNotEmpty) {
      whereBuffer.write(' OR telp_last4 = ?');
      whereArgs.add(phoneLast4Query);
    }
    whereBuffer.write(')');

    final rows = await db.query(
      'local_members',
      where: whereBuffer.toString(),
      whereArgs: whereArgs,
      orderBy: 'nama ASC',
      limit: 50,
    );

    final mapped = rows.map((r) {
      final maskedTelp = LocalDatabase.maskPhone((r['telp'] ?? '').toString());
      final storedMaskedEmail = (r['email_masked'] ?? '').toString().trim();
      final legacyEmail = (r['email'] ?? '').toString().trim();
      final maskedEmail = storedMaskedEmail.isNotEmpty
          ? storedMaskedEmail
          : LocalDatabase.maskEmail(legacyEmail);
      final hasEmail =
          _asInt(r['has_email']) == 1 || maskedEmail.isNotEmpty;
      final hasTelp =
          _asInt(r['has_telp']) == 1 || maskedTelp.isNotEmpty;
      return {
        'dim_bp_id': _asInt(r['dim_bp_id']),
        'kode': (r['kode'] ?? '').toString(),
        'nama': (r['nama'] ?? '').toString(),
        'telp': maskedTelp,
        'telp_masked': maskedTelp,
        'telp_last4': (r['telp_last4'] ?? '').toString(),
        'has_telp': hasTelp,
        'email': '', // F2: jangan pernah ekspos email mentah dari cache lokal
        'email_masked': maskedEmail,
        'has_email': hasEmail,
        'diskon_grupbp': _asDouble(r['diskon_grupbp']),
        'point': _asInt(r['active_point']),
        'loyalty_active': loyaltyActive,
      };
    }).toList();

    // Bila input berupa nomor HP panjang (>= 7 digit tanpa huruf), prioritaskan
    // kandidat yang awalan terlihat di `telp_masked` cocok dengan nomor input.
    if (phoneLast4Query.isNotEmpty && digitsOnly.length >= 7 && mapped.length > 1) {
      final normQueryDigits = _normalizePhonePrefixDigits(digitsOnly);

      int rankMember(Map<String, dynamic> m) {
        final last4 = (m['telp_last4'] ?? '').toString();
        final masked = (m['telp_masked'] ?? '').toString();
        final starIdx = masked.indexOf('*');
        final visiblePrefix = starIdx > 0 ? masked.substring(0, starIdx) : masked;
        final normPrefix = _normalizePhonePrefixDigits(visiblePrefix);
        final prefixMatches = normPrefix.length >= 2 &&
            normQueryDigits.startsWith(normPrefix);
        if (last4 == phoneLast4Query && prefixMatches) return 0;
        if (last4 == phoneLast4Query) return 1;
        return 2;
      }

      mapped.sort((a, b) {
        final ra = rankMember(a);
        final rb = rankMember(b);
        if (ra != rb) return ra.compareTo(rb);
        return (a['nama'] ?? '')
            .toString()
            .toLowerCase()
            .compareTo((b['nama'] ?? '').toString().toLowerCase());
      });
    }

    return mapped;
  }

  // ============================================================
  // CART MUTATIONS (ACID SQLite + Instant Local Recalc)
  // ============================================================

  static Future<LocalCartMutationResult> addItem({
    required int storeId,
    required int organisasiId,
    required String sku,
    required int salesTipeId,
  }) async {
    final db = await LocalDatabase.instance.ensureInitialized();
    if (db == null) {
      return const LocalCartMutationResult(
        success: false,
        message: 'Database lokal belum siap.',
      );
    }

    final prod = await _findProductBySku(db, storeId, sku);
    if (prod == null) {
      return LocalCartMutationResult(
        success: false,
        message: 'Produk "$sku" tidak ditemukan di snapshot lokal.',
      );
    }

    final pid = _asInt(prod['dim_produk_id']);
    final prices = await _loadPriceMap(db, storeId);
    final unitPrice = LocalPricingEngine.resolveBasePrice(
      produkId: pid,
      salesTipeId: salesTipeId,
      pricesByProduct: prices,
      fallbackHpj: _asDouble(prod['hpj']),
    );
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    bool kemasanReset = false;

    await db.transaction((txn) async {
      await _ensureCartMetaInTx(
        txn,
        storeId: storeId,
        organisasiId: organisasiId,
        salesTipeId: salesTipeId,
      );

      final existing = await txn.query(
        'local_cart_items',
        where:
            "store_id = ? AND dim_produk_id = ? AND is_free = 0 AND (packages_notes IS NULL OR packages_notes = '')",
        whereArgs: [storeId, pid],
        limit: 1,
      );

      if (existing.isNotEmpty) {
        final rowId = _asInt(existing.first['id']);
        final nextQty = _asInt(existing.first['qty']) + 1;
        await txn.update(
          'local_cart_items',
          {
            'qty': nextQty,
            'base_hpj': unitPrice,
            'hpj': unitPrice,
            'updated_at': nowMs,
          },
          where: 'id = ?',
          whereArgs: [rowId],
        );
      } else {
        await txn.insert('local_cart_items', {
          'store_id': storeId,
          'dim_produk_id': pid,
          'kode': (prod['kode'] ?? '').toString(),
          'nama': (prod['nama'] ?? '').toString(),
          'qty': 1,
          'base_hpj': unitPrice,
          'package_addon_harga': 0.0,
          'hpj': unitPrice,
          'packages_notes': null,
          'keterangan': null,
          'diskon_persen': 0.0,
          'diskon_nominal': 0.0,
          'subtotal': unitPrice,
          'is_free': 0,
          'free_reason': null,
          'is_gift_eligible': _asInt(prod['is_gift']),
          'diskon_source': 'normal',
          'created_at': nowMs,
          'updated_at': nowMs,
        });
      }

      kemasanReset = await _resetKemasanOverrideInTx(txn, storeId);
    });

    final snap = await recalculateAndGetSnapshot(storeId: storeId);
    return LocalCartMutationResult(
      success: true,
      kemasanReset: kemasanReset,
      voucherValid: snap.voucherValid,
      voucherReason: snap.voucherReason,
      snapshot: snap,
    );
  }

  /// Tambah item sebagai baris terpisah (dipakai dialog "Tambah Item" termasuk gift).
  static Future<LocalCartMutationResult> addItemNewRow({
    required int storeId,
    required int organisasiId,
    required String sku,
    required int salesTipeId,
    required int qty,
    bool isFree = false,
    String freeReason = '',
  }) async {
    final db = await LocalDatabase.instance.ensureInitialized();
    if (db == null) {
      return const LocalCartMutationResult(
        success: false,
        message: 'Database lokal belum siap.',
      );
    }

    if (qty <= 0) {
      return const LocalCartMutationResult(
        success: false,
        message: 'Qty harus lebih dari 0.',
      );
    }

    final prod = await _findProductBySku(db, storeId, sku);
    if (prod == null) {
      return LocalCartMutationResult(
        success: false,
        message: 'Produk "$sku" tidak ditemukan di snapshot lokal.',
      );
    }

    final isGift = _asInt(prod['is_gift']) == 1;
    if (isFree) {
      if (!isGift) {
        return const LocalCartMutationResult(
          success: false,
          message: 'Produk ini tidak bisa dijadikan gratis/gift.',
        );
      }
      if (qty != 1) {
        return const LocalCartMutationResult(
          success: false,
          message: 'Item gratis wajib memiliki qty = 1.',
        );
      }
      if (freeReason.trim().isEmpty) {
        return const LocalCartMutationResult(
          success: false,
          message: 'Alasan item gratis wajib diisi.',
        );
      }
      final existingFree = await db.query(
        'local_cart_items',
        columns: ['id'],
        where: 'store_id = ? AND is_free = 1',
        whereArgs: [storeId],
        limit: 1,
      );
      if (existingFree.isNotEmpty) {
        return const LocalCartMutationResult(
          success: false,
          message: 'Sudah ada item gratis di keranjang ini.',
        );
      }
    }

    final pid = _asInt(prod['dim_produk_id']);
    final prices = await _loadPriceMap(db, storeId);
    final unitPrice = LocalPricingEngine.resolveBasePrice(
      produkId: pid,
      salesTipeId: salesTipeId,
      pricesByProduct: prices,
      fallbackHpj: _asDouble(prod['hpj']),
    );
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    bool kemasanReset = false;

    await db.transaction((txn) async {
      await _ensureCartMetaInTx(
        txn,
        storeId: storeId,
        organisasiId: organisasiId,
        salesTipeId: salesTipeId,
      );

      await txn.insert('local_cart_items', {
        'store_id': storeId,
        'dim_produk_id': pid,
        'kode': (prod['kode'] ?? '').toString(),
        'nama': (prod['nama'] ?? '').toString(),
        'qty': qty,
        'base_hpj': unitPrice,
        'package_addon_harga': 0.0,
        'hpj': unitPrice,
        'packages_notes': null,
        'keterangan': null,
        'diskon_persen': isFree ? 100.0 : 0.0,
        'diskon_nominal': 0.0,
        'subtotal': isFree ? 0.0 : unitPrice * qty,
        'is_free': isFree ? 1 : 0,
        'free_reason': isFree ? freeReason.trim() : null,
        'is_gift_eligible': isGift ? 1 : 0,
        'diskon_source': isFree ? 'is_free' : 'normal',
        'created_at': nowMs,
        'updated_at': nowMs,
      });

      kemasanReset = await _resetKemasanOverrideInTx(txn, storeId);
    });

    final snap = await recalculateAndGetSnapshot(storeId: storeId);
    return LocalCartMutationResult(
      success: true,
      kemasanReset: kemasanReset,
      voucherValid: snap.voucherValid,
      voucherReason: snap.voucherReason,
      snapshot: snap,
    );
  }

  static Future<LocalCartMutationResult> addPackage({
    required int storeId,
    required int organisasiId,
    required String sku,
    required int salesTipeId,
    required List<Map<String, dynamic>> isianDipilih,
    required List<Map<String, dynamic>> addonDipilih,
    String keterangan = '',
  }) async {
    final db = await LocalDatabase.instance.ensureInitialized();
    if (db == null) {
      return const LocalCartMutationResult(
        success: false,
        message: 'Database lokal belum siap.',
      );
    }

    final prod = await _findProductBySku(db, storeId, sku);
    if (prod == null) {
      return LocalCartMutationResult(
        success: false,
        message: 'Produk package "$sku" tidak ditemukan di snapshot lokal.',
      );
    }

    final pid = _asInt(prod['dim_produk_id']);
    final prices = await _loadPriceMap(db, storeId);
    final basePrice = LocalPricingEngine.resolveBasePrice(
      produkId: pid,
      salesTipeId: salesTipeId,
      pricesByProduct: prices,
      fallbackHpj: _asDouble(prod['hpj']),
    );

    // Resolve harga addon dari master lokal (jangan percaya nilai mentah UI saja)
    final resolvedAddons = await _resolveAddonsFromLocal(db, storeId, pid, addonDipilih);
    final addonTotal = LocalPackageFormatter.sumAddonHarga(resolvedAddons);
    final unitPrice = LocalPricingEngine.computeUnitPrice(
      basePrice: basePrice,
      addonHarga: addonTotal,
    );
    final notesJson = LocalPackageFormatter.buildPackagesNotesJson(
      isian: isianDipilih,
      addon: resolvedAddons,
    );
    final displayName = LocalPackageFormatter.buildDisplayName(
      (prod['nama'] ?? '').toString(),
      notesJson,
    );
    final targetKey = LocalPackageFormatter.canonicalKey(notesJson);
    final cleanKet = keterangan.trim();
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    bool kemasanReset = false;

    await db.transaction((txn) async {
      await _ensureCartMetaInTx(
        txn,
        storeId: storeId,
        organisasiId: organisasiId,
        salesTipeId: salesTipeId,
      );

      // Gabungkan qty jika kombinasi isian+addon+keterangan identik (non-free)
      final candidates = await txn.query(
        'local_cart_items',
        where: 'store_id = ? AND dim_produk_id = ? AND is_free = 0',
        whereArgs: [storeId, pid],
      );
      int? mergeRowId;
      int existingQty = 0;
      for (final row in candidates) {
        final rowKey = LocalPackageFormatter.canonicalKey(
          row['packages_notes']?.toString(),
        );
        final rowKet = (row['keterangan'] ?? '').toString().trim();
        if (rowKey == targetKey && rowKet == cleanKet) {
          mergeRowId = _asInt(row['id']);
          existingQty = _asInt(row['qty']);
          break;
        }
      }

      if (mergeRowId != null) {
        await txn.update(
          'local_cart_items',
          {
            'qty': existingQty + 1,
            'base_hpj': basePrice,
            'package_addon_harga': addonTotal,
            'hpj': unitPrice,
            'updated_at': nowMs,
          },
          where: 'id = ?',
          whereArgs: [mergeRowId],
        );
      } else {
        await txn.insert('local_cart_items', {
          'store_id': storeId,
          'dim_produk_id': pid,
          'kode': (prod['kode'] ?? '').toString(),
          'nama': displayName,
          'qty': 1,
          'base_hpj': basePrice,
          'package_addon_harga': addonTotal,
          'hpj': unitPrice,
          'packages_notes': notesJson,
          'keterangan': cleanKet.isEmpty ? null : cleanKet,
          'diskon_persen': 0.0,
          'diskon_nominal': 0.0,
          'subtotal': unitPrice,
          'is_free': 0,
          'free_reason': null,
          'is_gift_eligible': _asInt(prod['is_gift']),
          'diskon_source': 'normal',
          'created_at': nowMs,
          'updated_at': nowMs,
        });
      }

      kemasanReset = await _resetKemasanOverrideInTx(txn, storeId);
    });

    final snap = await recalculateAndGetSnapshot(storeId: storeId);
    return LocalCartMutationResult(
      success: true,
      kemasanReset: kemasanReset,
      voucherValid: snap.voucherValid,
      voucherReason: snap.voucherReason,
      snapshot: snap,
    );
  }

  static Future<LocalCartMutationResult> editPackage({
    required int storeId,
    required int rowId,
    required int salesTipeId,
    required List<Map<String, dynamic>> isianDipilih,
    required List<Map<String, dynamic>> addonDipilih,
    String keterangan = '',
  }) async {
    final db = await LocalDatabase.instance.ensureInitialized();
    if (db == null) {
      return const LocalCartMutationResult(
        success: false,
        message: 'Database lokal belum siap.',
      );
    }

    final rows = await db.query(
      'local_cart_items',
      where: 'id = ? AND store_id = ?',
      whereArgs: [rowId, storeId],
      limit: 1,
    );
    if (rows.isEmpty) {
      return const LocalCartMutationResult(
        success: false,
        message: 'Baris item tidak ditemukan.',
      );
    }
    final pid = _asInt(rows.first['dim_produk_id']);
    final prodRows = await db.query(
      'local_products',
      where: 'store_id = ? AND dim_produk_id = ?',
      whereArgs: [storeId, pid],
      limit: 1,
    );
    final baseName = prodRows.isNotEmpty
        ? (prodRows.first['nama'] ?? '').toString()
        : (rows.first['nama'] ?? '').toString();
    final prices = await _loadPriceMap(db, storeId);
    final basePrice = LocalPricingEngine.resolveBasePrice(
      produkId: pid,
      salesTipeId: salesTipeId,
      pricesByProduct: prices,
      fallbackHpj: prodRows.isNotEmpty
          ? _asDouble(prodRows.first['hpj'])
          : _asDouble(rows.first['base_hpj']),
    );
    final resolvedAddons = await _resolveAddonsFromLocal(db, storeId, pid, addonDipilih);
    final addonTotal = LocalPackageFormatter.sumAddonHarga(resolvedAddons);
    final unitPrice = LocalPricingEngine.computeUnitPrice(
      basePrice: basePrice,
      addonHarga: addonTotal,
    );
    final notesJson = LocalPackageFormatter.buildPackagesNotesJson(
      isian: isianDipilih,
      addon: resolvedAddons,
    );
    final displayName = LocalPackageFormatter.buildDisplayName(baseName, notesJson);
    final cleanKet = keterangan.trim();

    await db.update(
      'local_cart_items',
      {
        'nama': displayName,
        'base_hpj': basePrice,
        'package_addon_harga': addonTotal,
        'hpj': unitPrice,
        'packages_notes': notesJson,
        'keterangan': cleanKet.isEmpty ? null : cleanKet,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      },
      where: 'id = ? AND store_id = ?',
      whereArgs: [rowId, storeId],
    );

    final snap = await recalculateAndGetSnapshot(storeId: storeId);
    return LocalCartMutationResult(
      success: true,
      voucherValid: snap.voucherValid,
      voucherReason: snap.voucherReason,
      snapshot: snap,
    );
  }

  static Future<LocalCartMutationResult> updateQty({
    required int storeId,
    required int rowId,
    required int qty,
  }) async {
    if (qty <= 0) {
      return removeItem(storeId: storeId, rowId: rowId);
    }
    final db = await LocalDatabase.instance.ensureInitialized();
    if (db == null) {
      return const LocalCartMutationResult(
        success: false,
        message: 'Database lokal belum siap.',
      );
    }

    final existing = await db.query(
      'local_cart_items',
      where: 'id = ? AND store_id = ?',
      whereArgs: [rowId, storeId],
      limit: 1,
    );
    if (existing.isEmpty) {
      return const LocalCartMutationResult(
        success: false,
        message: 'Item tidak ditemukan di keranjang.',
      );
    }
    if (_asInt(existing.first['is_free']) == 1 && qty != 1) {
      return const LocalCartMutationResult(
        success: false,
        message: 'Item gratis wajib memiliki qty = 1.',
      );
    }

    bool kemasanReset = false;
    await db.transaction((txn) async {
      await txn.update(
        'local_cart_items',
        {
          'qty': qty,
          'updated_at': DateTime.now().millisecondsSinceEpoch,
        },
        where: 'id = ? AND store_id = ?',
        whereArgs: [rowId, storeId],
      );
      kemasanReset = await _resetKemasanOverrideInTx(txn, storeId);
    });

    final snap = await recalculateAndGetSnapshot(storeId: storeId);
    return LocalCartMutationResult(
      success: true,
      kemasanReset: kemasanReset,
      voucherValid: snap.voucherValid,
      voucherReason: snap.voucherReason,
      snapshot: snap,
    );
  }

  static Future<LocalCartMutationResult> removeItem({
    required int storeId,
    required int rowId,
  }) async {
    final db = await LocalDatabase.instance.ensureInitialized();
    if (db == null) {
      return const LocalCartMutationResult(
        success: false,
        message: 'Database lokal belum siap.',
      );
    }

    bool kemasanReset = false;
    await db.transaction((txn) async {
      await txn.delete(
        'local_cart_items',
        where: 'id = ? AND store_id = ?',
        whereArgs: [rowId, storeId],
      );
      kemasanReset = await _resetKemasanOverrideInTx(txn, storeId);
    });

    final snap = await recalculateAndGetSnapshot(storeId: storeId);
    return LocalCartMutationResult(
      success: true,
      kemasanReset: kemasanReset,
      voucherValid: snap.voucherValid,
      voucherReason: snap.voucherReason,
      snapshot: snap,
    );
  }

  static Future<LocalCartMutationResult> updateItemNotes({
    required int storeId,
    required int rowId,
    required String keterangan,
  }) async {
    final db = await LocalDatabase.instance.ensureInitialized();
    if (db == null) {
      return const LocalCartMutationResult(
        success: false,
        message: 'Database lokal belum siap.',
      );
    }
    final clean = keterangan.trim();
    await db.update(
      'local_cart_items',
      {
        'keterangan': clean.isEmpty ? null : clean,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      },
      where: 'id = ? AND store_id = ?',
      whereArgs: [rowId, storeId],
    );
    final snap = await recalculateAndGetSnapshot(storeId: storeId);
    return LocalCartMutationResult(success: true, snapshot: snap);
  }

  static Future<LocalCartMutationResult> setItemFree({
    required int storeId,
    required int rowId,
    required bool isFree,
    String freeReason = '',
  }) async {
    final db = await LocalDatabase.instance.ensureInitialized();
    if (db == null) {
      return const LocalCartMutationResult(
        success: false,
        message: 'Database lokal belum siap.',
      );
    }

    final rows = await db.query(
      'local_cart_items',
      where: 'id = ? AND store_id = ?',
      whereArgs: [rowId, storeId],
      limit: 1,
    );
    if (rows.isEmpty) {
      return const LocalCartMutationResult(
        success: false,
        message: 'Item tidak ditemukan.',
      );
    }

    if (isFree) {
      if (freeReason.trim().isEmpty) {
        return const LocalCartMutationResult(
          success: false,
          message: 'Alasan gratis wajib diisi.',
        );
      }
      if (_asInt(rows.first['is_gift_eligible']) != 1) {
        return const LocalCartMutationResult(
          success: false,
          message: 'Produk ini tidak bisa dijadikan gratis/gift.',
        );
      }
      if (_asInt(rows.first['qty']) != 1) {
        return const LocalCartMutationResult(
          success: false,
          message:
              'Item gratis harus qty 1. Kurangi qty jadi 1 dulu, atau gunakan Tambah Item.',
        );
      }
      final otherFree = await db.query(
        'local_cart_items',
        columns: ['id'],
        where: 'store_id = ? AND is_free = 1 AND id != ?',
        whereArgs: [storeId, rowId],
        limit: 1,
      );
      if (otherFree.isNotEmpty) {
        return const LocalCartMutationResult(
          success: false,
          message: 'Sudah ada item gratis di keranjang ini.',
        );
      }
    }

    await db.update(
      'local_cart_items',
      {
        'is_free': isFree ? 1 : 0,
        'free_reason': isFree ? freeReason.trim() : null,
        'diskon_persen': isFree ? 100.0 : 0.0,
        'diskon_nominal': 0.0,
        'diskon_source': isFree ? 'is_free' : 'normal',
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      },
      where: 'id = ? AND store_id = ?',
      whereArgs: [rowId, storeId],
    );

    final snap = await recalculateAndGetSnapshot(storeId: storeId);
    return LocalCartMutationResult(
      success: true,
      voucherValid: snap.voucherValid,
      voucherReason: snap.voucherReason,
      snapshot: snap,
    );
  }

  static Future<LocalCartMutationResult> changeChannel({
    required int storeId,
    required int organisasiId,
    required int salesTipeId,
  }) async {
    final db = await LocalDatabase.instance.ensureInitialized();
    if (db == null) {
      return const LocalCartMutationResult(
        success: false,
        message: 'Database lokal belum siap.',
      );
    }

    final prices = await _loadPriceMap(db, storeId);
    final prodRows = await db.query(
      'local_products',
      columns: ['dim_produk_id', 'hpj'],
      where: 'store_id = ?',
      whereArgs: [storeId],
    );
    final fallbackHpjByProd = <int, double>{
      for (final p in prodRows)
        _asInt(p['dim_produk_id']): _asDouble(p['hpj']),
    };

    await db.transaction((txn) async {
      await _ensureCartMetaInTx(
        txn,
        storeId: storeId,
        organisasiId: organisasiId,
        salesTipeId: salesTipeId,
      );
      await txn.update(
        'local_cart_meta',
        {
          'sales_tipe_id': salesTipeId,
          'updated_at': DateTime.now().millisecondsSinceEpoch,
        },
        where: 'store_id = ?',
        whereArgs: [storeId],
      );

      final items = await txn.query(
        'local_cart_items',
        where: 'store_id = ?',
        whereArgs: [storeId],
      );
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      for (final it in items) {
        final pid = _asInt(it['dim_produk_id']);
        final addonHarga = _asDouble(it['package_addon_harga']);
        final newBase = LocalPricingEngine.resolveBasePrice(
          produkId: pid,
          salesTipeId: salesTipeId,
          pricesByProduct: prices,
          fallbackHpj: fallbackHpjByProd[pid] ?? _asDouble(it['base_hpj']),
        );
        final newUnit = LocalPricingEngine.computeUnitPrice(
          basePrice: newBase,
          addonHarga: addonHarga,
        );
        await txn.update(
          'local_cart_items',
          {
            'base_hpj': newBase,
            'hpj': newUnit,
            'updated_at': nowMs,
          },
          where: 'id = ?',
          whereArgs: [_asInt(it['id'])],
        );
      }
    });

    final snap = await recalculateAndGetSnapshot(storeId: storeId);
    return LocalCartMutationResult(
      success: true,
      voucherValid: snap.voucherValid,
      voucherReason: snap.voucherReason,
      snapshot: snap,
    );
  }

  static Future<LocalCartMutationResult> setMember({
    required int storeId,
    required int organisasiId,
    required int salesTipeId,
    int? memberId,
    String nama = '',
    String telp = '',
    String email = '',
    double? diskonGrupBpOverride,
    int? activePointOverride,
  }) async {
    final db = await LocalDatabase.instance.ensureInitialized();
    if (db == null) {
      return const LocalCartMutationResult(
        success: false,
        message: 'Database lokal belum siap.',
      );
    }

    double diskonGrup = diskonGrupBpOverride ?? 0;
    int activePoint = activePointOverride ?? 0;
    String resolvedTelp = LocalDatabase.maskPhone(telp);
    String resolvedEmail = LocalDatabase.maskEmail(email);
    bool hasTelp = telp.trim().isNotEmpty;
    bool hasEmail = email.trim().isNotEmpty;

    if (memberId != null && memberId > 0) {
      final mRows = await db.query(
        'local_members',
        where: 'organisasi_id = ? AND dim_bp_id = ?',
        whereArgs: [organisasiId, memberId],
        limit: 1,
      );
      if (mRows.isNotEmpty) {
        final m = mRows.first;
        diskonGrup = diskonGrupBpOverride ?? _asDouble(m['diskon_grupbp']);
        activePoint = activePointOverride ?? _asInt(m['active_point']);
        final mTelp = LocalDatabase.maskPhone((m['telp'] ?? '').toString());
        final mEmailMasked = (m['email_masked'] ?? '').toString().trim();
        final mEmailLegacy = (m['email'] ?? '').toString().trim();
        final mEmail = mEmailMasked.isNotEmpty
            ? mEmailMasked
            : LocalDatabase.maskEmail(mEmailLegacy);
        if (resolvedTelp.isEmpty) resolvedTelp = mTelp;
        if (resolvedEmail.isEmpty) resolvedEmail = mEmail;
        if (_asInt(m['has_telp']) == 1 || mTelp.isNotEmpty) hasTelp = true;
        if (_asInt(m['has_email']) == 1 || mEmail.isNotEmpty) hasEmail = true;
      }
    }

    await db.transaction((txn) async {
      await _ensureCartMetaInTx(
        txn,
        storeId: storeId,
        organisasiId: organisasiId,
        salesTipeId: salesTipeId,
      );
      await txn.update(
        'local_cart_meta',
        {
          'member_id': memberId,
          'member_nama': memberId != null ? nama : '',
          'member_telp': memberId != null ? resolvedTelp : '',
          'member_email': memberId != null ? resolvedEmail : '',
          'member_has_telp': (memberId != null && hasTelp) ? 1 : 0,
          'member_has_email': (memberId != null && hasEmail) ? 1 : 0,
          'member_diskon_grupbp': memberId != null ? diskonGrup : 0.0,
          'member_active_point': memberId != null ? activePoint : 0,
          'redeem_points': 0,
          'updated_at': DateTime.now().millisecondsSinceEpoch,
        },
        where: 'store_id = ?',
        whereArgs: [storeId],
      );
    });

    final snap = await recalculateAndGetSnapshot(storeId: storeId);
    return LocalCartMutationResult(
      success: true,
      voucherValid: snap.voucherValid,
      voucherReason: snap.voucherReason,
      snapshot: snap,
    );
  }

  static Future<LocalCartMutationResult> setVoucher({
    required int storeId,
    required int organisasiId,
    required int salesTipeId,
    required String voucherKode,
    Map<String, dynamic>? voucherMetadata,
  }) async {
    final db = await LocalDatabase.instance.ensureInitialized();
    if (db == null) {
      return const LocalCartMutationResult(
        success: false,
        message: 'Database lokal belum siap.',
      );
    }
    await db.transaction((txn) async {
      await _ensureCartMetaInTx(
        txn,
        storeId: storeId,
        organisasiId: organisasiId,
        salesTipeId: salesTipeId,
      );
      await txn.update(
        'local_cart_meta',
        {
          'voucher_kode': voucherKode.trim(),
          'voucher_json':
              voucherKode.trim().isNotEmpty && voucherMetadata != null
                  ? jsonEncode(voucherMetadata)
                  : null,
          'updated_at': DateTime.now().millisecondsSinceEpoch,
        },
        where: 'store_id = ?',
        whereArgs: [storeId],
      );
    });

    final snap = await recalculateAndGetSnapshot(storeId: storeId);
    return LocalCartMutationResult(
      success: true,
      voucherValid: snap.voucherValid,
      voucherReason: snap.voucherReason,
      snapshot: snap,
    );
  }

  static Future<LocalCartMutationResult> setRedeemPoints({
    required int storeId,
    required int organisasiId,
    required int salesTipeId,
    required int redeemPoints,
  }) async {
    final db = await LocalDatabase.instance.ensureInitialized();
    if (db == null) {
      return const LocalCartMutationResult(
        success: false,
        message: 'Database lokal belum siap.',
      );
    }
    await db.transaction((txn) async {
      await _ensureCartMetaInTx(
        txn,
        storeId: storeId,
        organisasiId: organisasiId,
        salesTipeId: salesTipeId,
      );
      await txn.update(
        'local_cart_meta',
        {
          'redeem_points': redeemPoints < 0 ? 0 : redeemPoints,
          'updated_at': DateTime.now().millisecondsSinceEpoch,
        },
        where: 'store_id = ?',
        whereArgs: [storeId],
      );
    });

    final snap = await recalculateAndGetSnapshot(storeId: storeId);
    return LocalCartMutationResult(success: true, snapshot: snap);
  }

  // ============================================================
  // KEMASAN / BOX LOKAL (Auto & Manual Override)
  // ============================================================

  static Future<Map<String, dynamic>> getKemasan({required int storeId}) async {
    final db = await LocalDatabase.instance.ensureInitialized();
    if (db == null) {
      return {'success': false, 'message': 'Database lokal belum siap.'};
    }

    final cartItems = await db.query(
      'local_cart_items',
      where: 'store_id = ?',
      whereArgs: [storeId],
    );
    if (cartItems.isEmpty) {
      return {'success': true, 'cart_kosong': true};
    }

    final opsiRows = await db.query(
      'local_kemasan_options',
      where: 'store_id = ? AND isactive = 1',
      whereArgs: [storeId],
      orderBy: 'nama ASC',
    );
    final opsi = opsiRows
        .map((r) => {
              'id': _asInt(r['kemasan_produk_id']),
              'kemasan_produk_id': _asInt(r['kemasan_produk_id']),
              'kode': (r['kode'] ?? '').toString(),
              'nama': (r['nama'] ?? '').toString(),
              'isactive': _asInt(r['isactive']),
              'stok': _asInt(r['stok']),
            })
        .toList();

    final resolved = await _resolveKemasanState(db, storeId, cartItems);
    return {
      'success': true,
      'cart_kosong': false,
      'sumber': resolved.sumber,
      'items': resolved.items.entries
          .map((e) => {'kemasan_produk_id': e.key, 'qty': e.value})
          .toList(),
      'opsi': opsi,
    };
  }

  static Future<bool> saveKemasanOverride({
    required int storeId,
    required List<Map<String, int>> items,
  }) async {
    final db = await LocalDatabase.instance.ensureInitialized();
    if (db == null) return false;
    final merged = <int, int>{};
    for (final it in items) {
      final id = it['id'] ?? 0;
      final q = it['qty'] ?? 0;
      if (id > 0 && q > 0) merged[id] = (merged[id] ?? 0) + q;
    }

    await db.transaction((txn) async {
      await txn.delete(
        'local_cart_kemasan',
        where: 'store_id = ?',
        whereArgs: [storeId],
      );
      if (merged.isEmpty) {
        // Penanda "tanpa box" (identik dengan temp_kemasan kemasan_produk_id=0)
        await txn.insert('local_cart_kemasan', {
          'store_id': storeId,
          'kemasan_produk_id': 0,
          'qty': 0,
        });
      } else {
        for (final entry in merged.entries) {
          await txn.insert('local_cart_kemasan', {
            'store_id': storeId,
            'kemasan_produk_id': entry.key,
            'qty': entry.value,
          });
        }
      }
    });
    return true;
  }

  static Future<bool> resetKemasanOverride({required int storeId}) async {
    final db = await LocalDatabase.instance.ensureInitialized();
    if (db == null) return false;
    await db.delete(
      'local_cart_kemasan',
      where: 'store_id = ?',
      whereArgs: [storeId],
    );
    return true;
  }

  /// Kosongkan seluruh keranjang lokal untuk [storeId].
  static Future<void> clearCart(int storeId) async {
    final db = await LocalDatabase.instance.ensureInitialized();
    if (db == null) return;
    await db.transaction((txn) async {
      await clearCartInTx(txn, storeId);
    });
  }

  static Future<void> clearCartInTx(Transaction txn, int storeId) async {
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
    await txn.delete(
      'local_cart_meta',
      where: 'store_id = ?',
      whereArgs: [storeId],
    );
  }

  // ============================================================
  // RECALCULATE & SNAPSHOT BUILDER
  // ============================================================

  static Future<LocalCartSnapshot> recalculateAndGetSnapshot({
    required int storeId,
    DateTime? effectiveWibOverride,
  }) async {
    final db = await LocalDatabase.instance.ensureInitialized();
    if (db == null) {
      return const LocalCartSnapshot(
        items: [],
        produkIdByRowId: {},
        summary: LocalSummaryResult(
          gross: 0,
          diskonItem: 0,
          redeemDiscount: 0,
          totalDiskon: 0,
          total: 0,
          dpp: 0,
          pajak: 0,
        ),
        loyalty: {},
        salesTipeId: 0,
        memberId: null,
        memberNama: '',
        memberTelp: '',
        memberEmail: '',
        memberDiskonGrupBp: 0,
        memberActivePoint: 0,
        activeVoucher: '',
        voucherValid: true,
        voucherReason: '',
        kemasanOverrideActive: false,
        kemasanSumber: 'auto',
        kemasanItems: {},
        kemasanSummary: '',
        taxPercent: 0,
      );
    }

    final metaRows = await db.query(
      'local_cart_meta',
      where: 'store_id = ?',
      whereArgs: [storeId],
      limit: 1,
    );
    final meta = metaRows.isNotEmpty
        ? Map<String, dynamic>.from(metaRows.first)
        : <String, dynamic>{};

    final rawItems = await db.query(
      'local_cart_items',
      where: 'store_id = ?',
      whereArgs: [storeId],
      orderBy: 'id ASC',
    );

    final storeCfg = await MasterSyncService.getLocalStoreConfig(storeId);
    final taxPercent = _asDouble(storeCfg?['tax']);
    final loyaltyCfg = storeCfg?['loyalty_config'] is Map
        ? Map<String, dynamic>.from(storeCfg!['loyalty_config'] as Map)
        : null;

    final promosByProd = await _loadPromosByProduct(db, storeId);
    final nowWib = effectiveWibOverride ?? ClockService.instance.effectiveWibNow();

    final rawVoucherKode = (meta['voucher_kode'] ?? '').toString().trim();
    LocalVoucherRule? voucherRule;
    if (rawVoucherKode.isNotEmpty) {
      final rawJson = (meta['voucher_json'] ?? '').toString().trim();
      if (rawJson.isNotEmpty) {
        try {
          final decoded = jsonDecode(rawJson);
          if (decoded is Map) {
            voucherRule = LocalVoucherRule.fromServerMap(
              Map<String, dynamic>.from(decoded),
            );
          }
        } catch (_) {}
      }
    }

    final inputs = rawItems
        .map((r) => LocalDiscountItemInput(
              rowId: _asInt(r['id']),
              produkId: _asInt(r['dim_produk_id']),
              qty: _asInt(r['qty']),
              hpj: _asDouble(r['hpj']),
              packageAddonHarga: _asDouble(r['package_addon_harga']),
              isFree: _asInt(r['is_free']) == 1,
            ))
        .toList();

    final discRes = LocalDiscountEngine.compute(
      items: inputs,
      promosByProduct: promosByProd,
      nowWib: nowWib,
      memberDiskonPersen: _asDouble(meta['member_diskon_grupbp']),
      voucher: voucherRule,
    );

    // Persist hasil diskon kembali ke local_cart_items (dan lepas voucher jika invalid)
    final activeVoucher = discRes.voucherValid ? rawVoucherKode : '';
    await db.transaction((txn) async {
      for (final out in discRes.byRowId.values) {
        await txn.update(
          'local_cart_items',
          {
            'diskon_persen': out.diskonPersen,
            'diskon_nominal': out.diskonNominal,
            'subtotal': out.subtotal,
            'diskon_source': out.diskonSource,
          },
          where: 'id = ?',
          whereArgs: [out.rowId],
        );
      }
      if (!discRes.voucherValid && rawVoucherKode.isNotEmpty) {
        await txn.update(
          'local_cart_meta',
          {'voucher_kode': '', 'voucher_json': null},
          where: 'store_id = ?',
          whereArgs: [storeId],
        );
      }
    });

    final cartItems = <CartItem>[];
    final produkIdByRowId = <int, int>{};
    for (final r in rawItems) {
      final rowId = _asInt(r['id']);
      final pid = _asInt(r['dim_produk_id']);
      final out = discRes.byRowId[rowId];
      produkIdByRowId[rowId] = pid;
      final isFree = _asInt(r['is_free']) == 1;
      cartItems.add(CartItem(
        id: rowId,
        kode: (r['kode'] ?? '').toString(),
        nama: (r['nama'] ?? '').toString(),
        qty: _asInt(r['qty']),
        hpj: _asDouble(r['hpj']),
        packagesNotes: r['packages_notes']?.toString(),
        packageAddonHarga: _asDouble(r['package_addon_harga']),
        keterangan: (r['keterangan']?.toString().isNotEmpty == true)
            ? r['keterangan'].toString()
            : null,
        diskonPersen: out?.diskonPersen ?? _asDouble(r['diskon_persen']),
        diskonNominal: out?.diskonNominal ?? _asDouble(r['diskon_nominal']),
        subtotal: out?.subtotal ?? _asDouble(r['subtotal']),
        isFree: isFree,
        freeReason: (r['free_reason']?.toString().isNotEmpty == true)
            ? r['free_reason'].toString()
            : null,
        isGiftEligible: _asInt(r['is_gift_eligible']) == 1,
        diskonSource: out?.diskonSource ?? (isFree ? 'is_free' : 'normal'),
      ));
    }

    final memberId = (meta['member_id'] as num?)?.toInt();
    final memberActivePts = _asInt(meta['member_active_point']);
    final requestedRedeemPts = _asInt(meta['redeem_points']);

    final loyalty = LocalLoyaltyEstimator.evaluate(
      items: cartItems,
      loyaltyConfig: loyaltyCfg,
      memberId: memberId,
      memberActivePoints: memberActivePts,
      activeVoucher: activeVoucher,
      requestedRedeemPoints: requestedRedeemPts,
    );
    final redeemDiscount = _asDouble(loyalty['redeem_discount']);

    final summary = LocalSummaryEngine.compute(
      items: cartItems,
      taxPercent: taxPercent,
      redeemDiscount: redeemDiscount,
    );

    final kemasan = await _resolveKemasanState(db, storeId, rawItems);

    final metaTelp = (meta['member_telp'] ?? '').toString();
    final metaEmail = (meta['member_email'] ?? '').toString();
    final metaHasTelp =
        _asInt(meta['member_has_telp']) == 1 || metaTelp.trim().isNotEmpty;
    final metaHasEmail =
        _asInt(meta['member_has_email']) == 1 || metaEmail.trim().isNotEmpty;

    return LocalCartSnapshot(
      items: cartItems,
      produkIdByRowId: produkIdByRowId,
      summary: summary,
      loyalty: loyalty,
      salesTipeId: _asInt(meta['sales_tipe_id']),
      memberId: memberId,
      memberNama: (meta['member_nama'] ?? '').toString(),
      memberTelp: metaTelp,
      memberEmail: metaEmail,
      memberHasTelp: metaHasTelp,
      memberHasEmail: metaHasEmail,
      memberDiskonGrupBp: _asDouble(meta['member_diskon_grupbp']),
      memberActivePoint: memberActivePts,
      activeVoucher: activeVoucher,
      voucherValid: discRes.voucherValid,
      voucherReason: discRes.voucherReason,
      kemasanOverrideActive: kemasan.sumber == 'manual',
      kemasanSumber: kemasan.sumber,
      kemasanItems: kemasan.items,
      kemasanSummary: kemasan.summary,
      taxPercent: taxPercent,
    );
  }

  // ============================================================
  // INTERNAL HELPERS
  // ============================================================

  static Future<void> _ensureCartMetaInTx(
    Transaction txn, {
    required int storeId,
    required int organisasiId,
    required int salesTipeId,
  }) async {
    final existing = await txn.query(
      'local_cart_meta',
      columns: ['store_id'],
      where: 'store_id = ?',
      whereArgs: [storeId],
      limit: 1,
    );
    if (existing.isEmpty) {
      await txn.insert('local_cart_meta', {
        'store_id': storeId,
        'organisasi_id': organisasiId,
        'sales_tipe_id': salesTipeId,
        'member_id': null,
        'member_nama': '',
        'member_telp': '',
        'member_email': '',
        'member_has_telp': 0,
        'member_has_email': 0,
        'member_diskon_grupbp': 0.0,
        'member_active_point': 0,
        'voucher_kode': '',
        'voucher_json': null,
        'redeem_points': 0,
        'ongkir': 0.0,
        'keterangan': '',
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      });
    }
  }

  static Future<bool> _resetKemasanOverrideInTx(
    Transaction txn,
    int storeId,
  ) async {
    final deleted = await txn.delete(
      'local_cart_kemasan',
      where: 'store_id = ?',
      whereArgs: [storeId],
    );
    return deleted > 0;
  }

  static Future<Map<String, Object?>?> _findProductBySku(
    DatabaseExecutor db,
    int storeId,
    String sku,
  ) async {
    final clean = sku.trim();
    if (clean.isEmpty) return null;
    final rows = await db.query(
      'local_products',
      where: 'store_id = ? AND LOWER(kode) = LOWER(?)',
      whereArgs: [storeId, clean],
      limit: 1,
    );
    return rows.isNotEmpty ? rows.first : null;
  }

  static Future<Map<int, Map<int, double>>> _loadPriceMap(
    DatabaseExecutor db,
    int storeId,
  ) async {
    final rows = await db.query(
      'local_product_prices',
      where: 'store_id = ?',
      whereArgs: [storeId],
    );
    final map = <int, Map<int, double>>{};
    for (final r in rows) {
      final pid = _asInt(r['dim_produk_id']);
      final st = _asInt(r['dim_salestipe_id']);
      map.putIfAbsent(pid, () => {})[st] = _asDouble(r['harga']);
    }
    return map;
  }

  static Future<List<Map<String, dynamic>>> _resolveAddonsFromLocal(
    DatabaseExecutor db,
    int storeId,
    int produkId,
    List<Map<String, dynamic>> selected,
  ) async {
    if (selected.isEmpty) return const [];
    final rows = await db.query(
      'local_package_addons',
      where: 'store_id = ? AND dim_produk_id = ?',
      whereArgs: [storeId, produkId],
    );
    final byId = <int, Map<String, Object?>>{
      for (final r in rows) _asInt(r['m_package_addon_id']): r,
    };

    final resolved = <Map<String, dynamic>>[];
    for (final s in selected) {
      final id = _asInt(s['id'] ?? s['m_package_addon_id']);
      final master = byId[id];
      if (master != null) {
        resolved.add({
          'id': id,
          'nama': (master['nama'] ?? s['nama'] ?? '').toString(),
          'harga': _asDouble(master['harga_tambah']),
        });
      } else if (id > 0) {
        resolved.add({
          'id': id,
          'nama': (s['nama'] ?? '').toString(),
          'harga': _asDouble(s['harga'] ?? s['harga_tambah']),
        });
      }
    }
    return resolved;
  }

  static Future<Map<int, List<LocalPromoRule>>> _loadPromosByProduct(
    DatabaseExecutor db,
    int storeId,
  ) async {
    final promoRows = await db.query(
      'local_promos',
      where: 'store_id = ?',
      whereArgs: [storeId],
    );
    if (promoRows.isEmpty) return const {};

    final promoById = <int, Map<String, Object?>>{
      for (final p in promoRows) _asInt(p['tr_promo_id']): p,
    };
    final itemRows = await db.query(
      'local_promo_items',
      where: 'store_id = ?',
      whereArgs: [storeId],
    );

    final out = <int, List<LocalPromoRule>>{};
    for (final pi in itemRows) {
      final prId = _asInt(pi['tr_promo_id']);
      final pid = _asInt(pi['dim_produk_id']);
      final p = promoById[prId];
      if (p == null || pid <= 0) continue;
      final rawFix = pi['harga_fix'];
      out.putIfAbsent(pid, () => []).add(LocalPromoRule(
            promoId: prId,
            nama: (p['nmpromo'] ?? '').toString(),
            tipePromo: (p['tipe_promo'] ?? 'percentage').toString(),
            tglAwal: (p['tgl_awal'] ?? '').toString(),
            tglAkhir: (p['tgl_akhir'] ?? '').toString(),
            diskonPersen: _asDouble(p['diskon_persen']),
            diskonNominal: _asDouble(p['diskon_nominal']),
            hargaFix: rawFix == null ? null : _asDouble(rawFix),
          ));
    }
    return out;
  }

  static Future<({String sumber, Map<int, int> items, String summary})>
      _resolveKemasanState(
    DatabaseExecutor db,
    int storeId,
    List<Map<String, Object?>> cartItems,
  ) async {
    final opsiRows = await db.query(
      'local_kemasan_options',
      columns: ['kemasan_produk_id', 'nama'],
      where: 'store_id = ?',
      whereArgs: [storeId],
    );
    final boxNames = <int, String>{
      for (final r in opsiRows)
        _asInt(r['kemasan_produk_id']): (r['nama'] ?? '').toString(),
    };

    final overrideRows = await db.query(
      'local_cart_kemasan',
      where: 'store_id = ?',
      whereArgs: [storeId],
    );
    if (overrideRows.isNotEmpty) {
      final manualItems = <int, int>{};
      for (final r in overrideRows) {
        final boxId = _asInt(r['kemasan_produk_id']);
        final q = _asInt(r['qty']);
        if (boxId > 0 && q > 0) manualItems[boxId] = q;
      }
      return (
        sumber: 'manual',
        items: manualItems,
        summary: LocalKemasanEngine.formatSummary(
          items: manualItems,
          boxNamesById: boxNames,
        ),
      );
    }

    final qtyByProd = <int, int>{};
    for (final it in cartItems) {
      final pid = _asInt(it['dim_produk_id']);
      final q = _asInt(it['qty']);
      if (pid > 0 && q > 0) qtyByProd[pid] = (qtyByProd[pid] ?? 0) + q;
    }

    final mapRows = await db.query(
      'local_kemasan_mapping',
      where: 'store_id = ?',
      whereArgs: [storeId],
    );
    final mappings = mapRows
        .map((r) => LocalKemasanMappingRow(
              produkId: _asInt(r['dim_produk_id']),
              kemasanProdukId: _asInt(r['kemasan_produk_id']),
              qtyRatio: _asDouble(r['qty']),
            ))
        .toList();

    final autoItems = LocalKemasanEngine.computeAutoKemasan(
      qtyByProduct: qtyByProd,
      mappings: mappings,
    );
    return (
      sumber: 'auto',
      items: autoItems,
      summary: LocalKemasanEngine.formatSummary(
        items: autoItems,
        boxNamesById: boxNames,
      ),
    );
  }

  static int _asInt(dynamic v) =>
      v is num ? v.toInt() : (int.tryParse(v?.toString() ?? '') ?? 0);

  static double _asDouble(dynamic v) =>
      v is num ? v.toDouble() : (double.tryParse(v?.toString() ?? '') ?? 0.0);
}
