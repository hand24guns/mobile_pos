import 'dart:convert';
import 'package:flutter/foundation.dart';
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

class LocalCartMeta {
  final int storeId;
  final int organisasiId;
  final int salesTipeId;
  final int? memberId;
  final String memberNama;
  final String memberTelp;
  final String memberEmail;
  final double memberDiskonGrupBp;
  final int memberActivePoint;
  final String voucherKode;
  final LocalVoucherMeta? voucherMeta;
  final int redeemPoints;
  final double ongkir;
  final String keterangan;

  const LocalCartMeta({
    required this.storeId,
    this.organisasiId = 0,
    this.salesTipeId = 0,
    this.memberId,
    this.memberNama = '',
    this.memberTelp = '',
    this.memberEmail = '',
    this.memberDiskonGrupBp = 0.0,
    this.memberActivePoint = 0,
    this.voucherKode = '',
    this.voucherMeta,
    this.redeemPoints = 0,
    this.ongkir = 0.0,
    this.keterangan = '',
  });

  factory LocalCartMeta.fromRow(Map<String, Object?> row) {
    final rawVoucherJson = (row['voucher_json'] ?? '').toString().trim();
    LocalVoucherMeta? parsedVoucher;
    if (rawVoucherJson.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawVoucherJson);
        if (decoded is Map) {
          parsedVoucher =
              LocalVoucherMeta.fromJson(Map<String, dynamic>.from(decoded));
        }
      } catch (_) {}
    }

    final rawMemberId = (row['member_id'] as num?)?.toInt();
    return LocalCartMeta(
      storeId: (row['store_id'] as num?)?.toInt() ?? 0,
      organisasiId: (row['organisasi_id'] as num?)?.toInt() ?? 0,
      salesTipeId: (row['sales_tipe_id'] as num?)?.toInt() ?? 0,
      memberId: (rawMemberId != null && rawMemberId > 0) ? rawMemberId : null,
      memberNama: (row['member_nama'] ?? '').toString(),
      memberTelp: (row['member_telp'] ?? '').toString(),
      memberEmail: (row['member_email'] ?? '').toString(),
      memberDiskonGrupBp:
          (row['member_diskon_grupbp'] as num?)?.toDouble() ?? 0.0,
      memberActivePoint: (row['member_active_point'] as num?)?.toInt() ?? 0,
      voucherKode: (row['voucher_kode'] ?? '').toString().trim(),
      voucherMeta: parsedVoucher,
      redeemPoints: (row['redeem_points'] as num?)?.toInt() ?? 0,
      ongkir: (row['ongkir'] as num?)?.toDouble() ?? 0.0,
      keterangan: (row['keterangan'] ?? '').toString(),
    );
  }
}

class LocalCartSnapshot {
  final List<CartItem> items;
  final LocalCartMeta meta;
  final LocalSummaryResult summary;
  final LocalLoyaltyEvaluation loyalty;
  final bool kemasanOverrideActive;
  final String kemasanSummary;
  final double paidGross;
  final bool hasPaidItems;

  const LocalCartSnapshot({
    required this.items,
    required this.meta,
    required this.summary,
    required this.loyalty,
    required this.kemasanOverrideActive,
    required this.kemasanSummary,
    required this.paidGross,
    required this.hasPaidItems,
  });
}

class LocalCartMutationResult {
  final bool success;
  final String message;
  final bool kemasanReset;
  final bool voucherValid;
  final bool voucherRemoved;
  final String voucherReason;
  final String removedVoucherKode;
  final LocalCartSnapshot? snapshot;

  const LocalCartMutationResult({
    required this.success,
    this.message = '',
    this.kemasanReset = false,
    this.voucherValid = true,
    this.voucherRemoved = false,
    this.voucherReason = '',
    this.removedVoucherKode = '',
    this.snapshot,
  });
}

/// Repository SQLite lokal untuk seluruh interaksi keranjang & lookup katalog
/// pada mode Offline-First (`offline_first_enabled == true`).
///
/// Seluruh mutasi berjalan atomik di SQLite (< 10ms) tanpa bergantung pada
/// jaringan, dan memakai pure-Dart engines (`LocalPricingEngine`,
/// `LocalDiscountEngine`, `LocalSummaryEngine`, `LocalKemasanEngine`,
/// `LocalPackageFormatter`, `LocalLoyaltyEstimator`) untuk parity 100%
/// terhadap backend PHP.
class LocalCartRepository {
  LocalCartRepository._();

  // ============================================================
  // MASTER DATA LOOKUPS (OFFLINE-READY)
  // ============================================================

  /// Daftar produk bergambar dikelompokkan per kategori untuk grid POS kiri.
  /// Format output identik dengan `MasterHandler::getImageProducts`.
  static Future<List<Map<String, dynamic>>> getImageProducts({
    required int storeId,
    required int salesTipeId,
    Database? dbOverride,
  }) async {
    final db = dbOverride ?? await LocalDatabase.instance.ensureInitialized();
    if (db == null) return [];

    final catRows = await db.query(
      'local_categories',
      where: 'store_id = ?',
      whereArgs: [storeId],
      orderBy: 'dim_jnsproduk_id ASC',
    );
    final prodRows = await db.query(
      'local_products',
      where: "store_id = ? AND COALESCE(image, '') != ''",
      whereArgs: [storeId],
      orderBy: 'nama ASC',
    );
    if (prodRows.isEmpty) return [];

    final priceTable = await _loadPriceTable(
      db,
      storeId: storeId,
      salesTipeId: salesTipeId,
    );

    final prodsByCat = <int, List<Map<String, dynamic>>>{};
    final flatList = <Map<String, dynamic>>[];

    for (final row in prodRows) {
      final pid = (row['dim_produk_id'] as num?)?.toInt() ?? 0;
      final catId = (row['dim_jnsproduk_id'] as num?)?.toInt() ?? 0;
      final imgUrl = (row['image_url'] ?? '').toString().trim();
      final fallbackImg = (row['image'] ?? '').toString().trim();
      final resolvedImg = imgUrl.isNotEmpty ? imgUrl : fallbackImg;
      if (resolvedImg.isEmpty) continue;

      final price = LocalPricingEngine.resolveProductPrice(
        productId: pid,
        salesTipeId: salesTipeId,
        priceTable: priceTable,
        fallbackHpj: (row['hpj'] as num?)?.toDouble() ?? 0.0,
      );

      final itemMap = <String, dynamic>{
        'kode': (row['kode'] ?? '').toString(),
        'nama': (row['nama'] ?? '').toString(),
        'hpj': price,
        'image': resolvedImg,
        'is_package': ((row['is_package'] as num?)?.toInt() ?? 0) == 1,
      };
      prodsByCat.putIfAbsent(catId, () => []).add(itemMap);
      flatList.add(itemMap);
    }

    final categories = <Map<String, dynamic>>[];
    for (final cat in catRows) {
      final catId = (cat['dim_jnsproduk_id'] as num?)?.toInt() ?? 0;
      final items = prodsByCat[catId];
      if (items != null && items.isNotEmpty) {
        categories.add({
          'id': catId,
          'nama': (cat['nama'] ?? '').toString(),
          'produk': items,
        });
      }
    }

    if (categories.isEmpty && flatList.isNotEmpty) {
      categories.add({
        'id': 0,
        'nama': 'Semua Produk',
        'produk': flatList,
      });
    }

    return categories;
  }

  /// Cari produk berdasarkan kode atau nama (parity `MasterHandler::searchProduk`).
  static Future<List<Map<String, dynamic>>> searchProducts({
    required int storeId,
    required int salesTipeId,
    required String term,
    Database? dbOverride,
  }) async {
    final db = dbOverride ?? await LocalDatabase.instance.ensureInitialized();
    if (db == null) return [];

    final pattern = '%${term.trim().toLowerCase()}%';
    final rows = await db.query(
      'local_products',
      where:
          'store_id = ? AND (LOWER(kode) LIKE ? OR LOWER(nama) LIKE ?)',
      whereArgs: [storeId, pattern, pattern],
      orderBy: 'nama ASC',
      limit: 15,
    );
    if (rows.isEmpty) return [];

    final priceTable = await _loadPriceTable(
      db,
      storeId: storeId,
      salesTipeId: salesTipeId,
    );

    return rows.map<Map<String, dynamic>>((row) {
      final pid = (row['dim_produk_id'] as num?)?.toInt() ?? 0;
      final price = LocalPricingEngine.resolveProductPrice(
        productId: pid,
        salesTipeId: salesTipeId,
        priceTable: priceTable,
        fallbackHpj: (row['hpj'] as num?)?.toDouble() ?? 0.0,
      );
      return {
        'dim_produk_id': pid,
        'kode': (row['kode'] ?? '').toString(),
        'nama': (row['nama'] ?? '').toString(),
        'is_gift': (row['is_gift'] as num?)?.toInt() ?? 0,
        'is_package': (row['is_package'] as num?)?.toInt() ?? 0,
        'hpj': price,
      };
    }).toList();
  }

  /// Cek apakah SKU adalah produk package dan kembalikan isian + addon_groups
  /// pre-resolved (format identik dengan `CartHandler::cekPackage`).
  static Future<Map<String, dynamic>> checkPackage({
    required int storeId,
    required int salesTipeId,
    required String sku,
    Database? dbOverride,
  }) async {
    final db = dbOverride ?? await LocalDatabase.instance.ensureInitialized();
    if (db == null) return {'is_package': false};

    final prod = await _findProductBySku(db, storeId: storeId, sku: sku);
    if (prod == null) return {'is_package': false};

    final isPackage = ((prod['is_package'] as num?)?.toInt() ?? 0) == 1;
    if (!isPackage) return {'is_package': false};

    final productId = (prod['dim_produk_id'] as num?)?.toInt() ?? 0;
    final priceTable = await _loadPriceTable(
      db,
      storeId: storeId,
      salesTipeId: salesTipeId,
      productIds: [productId],
    );
    final baseHpj = LocalPricingEngine.resolveProductPrice(
      productId: productId,
      salesTipeId: salesTipeId,
      priceTable: priceTable,
      fallbackHpj: (prod['hpj'] as num?)?.toDouble() ?? 0.0,
    );

    final isianRows = await db.query(
      'local_package_isian',
      where: 'store_id = ? AND dim_produk_id = ?',
      whereArgs: [storeId, productId],
      orderBy: 'm_package_isian_id ASC',
    );
    final addonRows = await db.query(
      'local_package_addons',
      where: 'store_id = ? AND dim_produk_id = ?',
      whereArgs: [storeId, productId],
      orderBy: 'grup ASC, m_package_addon_id ASC',
    );
    final addonOptions = addonRows.map(LocalAddonOption.fromRow).toList();

    return LocalPackageFormatter.buildPackageDialogData(
      productId: productId,
      productNama: (prod['nama'] ?? '').toString(),
      baseHpj: baseHpj,
      isianRows: isianRows.map((e) => Map<String, dynamic>.from(e)).toList(),
      addonOptions: addonOptions,
    );
  }

  /// Cari member dari cache SQLite `local_members` (terindeks nama, telp, kode).
  /// Format output identik dengan `MasterHandler::searchMember`.
  static Future<List<Map<String, dynamic>>> searchMembers({
    required int organisasiId,
    required int storeId,
    required String keyword,
    Database? dbOverride,
  }) async {
    final db = dbOverride ?? await LocalDatabase.instance.ensureInitialized();
    if (db == null) return [];

    final pattern = '%${keyword.trim().toLowerCase()}%';
    final rows = await db.query(
      'local_members',
      where:
          'organisasi_id = ? AND (LOWER(telp) LIKE ? OR LOWER(nama) LIKE ? OR LOWER(kode) LIKE ?)',
      whereArgs: [organisasiId, pattern, pattern, pattern],
      orderBy: 'nama ASC',
      limit: 15,
    );

    final loyaltyCfg = await _loadStoreLoyaltyConfig(db, storeId);
    final isLoyaltyActive = loyaltyCfg.isActive;

    return rows.map<Map<String, dynamic>>((row) {
      final activePt = (row['active_point'] as num?)?.toInt() ?? 0;
      return {
        'dim_bp_id': (row['dim_bp_id'] as num?)?.toInt() ?? 0,
        'kode': (row['kode'] ?? '').toString(),
        'nama': (row['nama'] ?? '').toString(),
        'telp': (row['telp'] ?? '').toString(),
        'email': (row['email'] ?? '').toString(),
        'diskon_grupbp': (row['diskon_grupbp'] as num?)?.toDouble() ?? 0.0,
        'point': isLoyaltyActive ? (activePt < 0 ? 0 : activePt) : 0,
        'loyalty_active': isLoyaltyActive,
      };
    }).toList();
  }

  /// Upsert member baru ke `local_members` segera setelah `insertMember` online sukses.
  static Future<void> upsertMember({
    required int organisasiId,
    required int memberId,
    required String nama,
    required String telp,
    String email = '',
    String? kode,
    double diskonGrupBp = 0.0,
    int activePoint = 0,
    Database? dbOverride,
  }) async {
    if (organisasiId <= 0 || memberId <= 0) return;
    final db = dbOverride ?? await LocalDatabase.instance.ensureInitialized();
    if (db == null) return;

    await db.insert(
      'local_members',
      {
        'organisasi_id': organisasiId,
        'dim_bp_id': memberId,
        'kode': (kode ?? telp).trim(),
        'nama': nama.trim(),
        'telp': telp.trim(),
        'email': email.trim(),
        'diskon_grupbp': diskonGrupBp,
        'active_point': activePoint < 0 ? 0 : activePoint,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  /// Perbarui saldo poin aktif member di cache lokal & `local_cart_meta`
  /// setelah fetch live `getMemberLoyaltyStatus`.
  static Future<void> updateMemberActivePoints({
    required int organisasiId,
    required int storeId,
    required int memberId,
    required int activePoint,
    Database? dbOverride,
  }) async {
    final db = dbOverride ?? await LocalDatabase.instance.ensureInitialized();
    if (db == null) return;

    final safePoints = activePoint < 0 ? 0 : activePoint;
    await db.transaction((txn) async {
      if (organisasiId > 0 && memberId > 0) {
        await txn.update(
          'local_members',
          {'active_point': safePoints},
          where: 'organisasi_id = ? AND dim_bp_id = ?',
          whereArgs: [organisasiId, memberId],
        );
      }
      await txn.update(
        'local_cart_meta',
        {
          'member_active_point': safePoints,
          'updated_at': DateTime.now().millisecondsSinceEpoch,
        },
        where: 'store_id = ? AND member_id = ?',
        whereArgs: [storeId, memberId],
      );
    });
  }

  // ============================================================
  // CART MUTATIONS (ATOMIK DI SQLITE)
  // ============================================================

  /// Pastikan baris `local_cart_meta` ada & sinkron dengan `organisasiId` & `salesTipeId`.
  static Future<void> ensureCartMeta({
    required int storeId,
    required int organisasiId,
    required int salesTipeId,
    Database? dbOverride,
  }) async {
    final db = dbOverride ?? await LocalDatabase.instance.ensureInitialized();
    if (db == null) return;

    await db.transaction((txn) async {
      await _ensureCartMetaInTx(
        txn,
        storeId: storeId,
        organisasiId: organisasiId,
        salesTipeId: salesTipeId,
      );
    });
  }

  /// Tambah produk biasa ke `local_cart_items` (merge qty jika baris non-free
  /// non-package untuk produk yang sama sudah ada).
  static Future<LocalCartMutationResult> addItem({
    required int storeId,
    required int organisasiId,
    required String sku,
    required int salesTipeId,
    DateTime? nowOverride,
    Database? dbOverride,
  }) async {
    final db = dbOverride ?? await LocalDatabase.instance.ensureInitialized();
    if (db == null) {
      return const LocalCartMutationResult(
        success: false,
        message: 'Database lokal tidak tersedia',
      );
    }

    final now = nowOverride ?? ClockService.instance.effectiveNow();
    final nowMs = DateTime.now().millisecondsSinceEpoch;

    try {
      bool kemasanReset = false;
      late LocalDiscountResult discountRes;
      String prevVoucher = '';

      final errMsg = await db.transaction<String?>((txn) async {
        final meta = await _ensureCartMetaInTx(
          txn,
          storeId: storeId,
          organisasiId: organisasiId,
          salesTipeId: salesTipeId,
        );
        prevVoucher = meta.voucherKode;

        final prod = await _findProductBySku(txn, storeId: storeId, sku: sku);
        if (prod == null) return 'Produk tidak ditemukan';

        final productId = (prod['dim_produk_id'] as num?)?.toInt() ?? 0;
        final namaProduk = (prod['nama'] ?? '').toString();
        final kodeProduk = (prod['kode'] ?? sku).toString();
        final isGiftEligible = ((prod['is_gift'] as num?)?.toInt() ?? 0) == 1;

        final priceTable = await _loadPriceTable(
          txn,
          storeId: storeId,
          salesTipeId: salesTipeId,
          productIds: [productId],
        );
        final hpj = LocalPricingEngine.resolveProductPrice(
          productId: productId,
          salesTipeId: salesTipeId,
          priceTable: priceTable,
          fallbackHpj: (prod['hpj'] as num?)?.toDouble() ?? 0.0,
        );

        // Exclude is_free = 1 dan baris package (packages_notes terisi)
        final existing = await txn.query(
          'local_cart_items',
          columns: ['id', 'qty'],
          where:
              "store_id = ? AND dim_produk_id = ? AND is_free = 0 AND COALESCE(packages_notes, '') = ''",
          whereArgs: [storeId, productId],
          limit: 1,
        );

        if (existing.isNotEmpty) {
          final rowId = (existing.first['id'] as num).toInt();
          final newQty = ((existing.first['qty'] as num?)?.toInt() ?? 0) + 1;
          await txn.update(
            'local_cart_items',
            {
              'qty': newQty,
              'updated_at': nowMs,
            },
            where: 'id = ?',
            whereArgs: [rowId],
          );
        } else {
          await txn.insert('local_cart_items', {
            'store_id': storeId,
            'dim_produk_id': productId,
            'kode': kodeProduk,
            'nama': namaProduk,
            'qty': 1,
            'base_hpj': hpj,
            'package_addon_harga': 0.0,
            'hpj': hpj,
            'packages_notes': '',
            'keterangan': '',
            'diskon_persen': 0.0,
            'diskon_nominal': 0.0,
            'subtotal': hpj,
            'is_free': 0,
            'free_reason': null,
            'is_gift_eligible': isGiftEligible ? 1 : 0,
            'diskon_source': 'normal',
            'created_at': nowMs,
            'updated_at': nowMs,
          });
        }

        kemasanReset = await _resetKemasanOverrideInTx(txn, storeId);
        discountRes = await _recalculateDiscountsInTx(
          txn,
          storeId: storeId,
          organisasiId: organisasiId,
          now: now,
        );
        return null;
      });

      if (errMsg != null) {
        return LocalCartMutationResult(success: false, message: errMsg);
      }

      final snapshot = await getCartSnapshot(
        storeId: storeId,
        organisasiId: organisasiId,
        dbOverride: db,
      );
      return LocalCartMutationResult(
        success: true,
        kemasanReset: kemasanReset,
        voucherValid: discountRes.voucherValid,
        voucherRemoved: discountRes.voucherRemoved,
        voucherReason: discountRes.voucherReason,
        removedVoucherKode: discountRes.voucherRemoved ? prevVoucher : '',
        snapshot: snapshot,
      );
    } catch (e) {
      debugPrint('[LocalCartRepository] addItem error: $e');
      return LocalCartMutationResult(
        success: false,
        message: 'Gagal menambahkan produk ke keranjang lokal: $e',
      );
    }
  }

  /// Tambah produk package ke `local_cart_items` (merge qty saat kombinasi
  /// `packages_notes` identik pada baris non-free).
  static Future<LocalCartMutationResult> addPackage({
    required int storeId,
    required int organisasiId,
    required String sku,
    required int salesTipeId,
    required List<Map<String, dynamic>> isianDipilih,
    required List<Map<String, dynamic>> addonDipilih,
    String keterangan = '',
    DateTime? nowOverride,
    Database? dbOverride,
  }) async {
    final db = dbOverride ?? await LocalDatabase.instance.ensureInitialized();
    if (db == null) {
      return const LocalCartMutationResult(
        success: false,
        message: 'Database lokal tidak tersedia',
      );
    }

    final now = nowOverride ?? ClockService.instance.effectiveNow();
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final cleanKet = keterangan.trim();

    try {
      bool kemasanReset = false;
      late LocalDiscountResult discountRes;
      String prevVoucher = '';

      final errMsg = await db.transaction<String?>((txn) async {
        final meta = await _ensureCartMetaInTx(
          txn,
          storeId: storeId,
          organisasiId: organisasiId,
          salesTipeId: salesTipeId,
        );
        prevVoucher = meta.voucherKode;

        final prod = await _findProductBySku(txn, storeId: storeId, sku: sku);
        if (prod == null) {
          return 'Produk $sku tidak ditemukan atau tidak aktif';
        }

        final productId = (prod['dim_produk_id'] as num?)?.toInt() ?? 0;
        final kodeProduk = (prod['kode'] ?? sku).toString();
        final namaProduk = (prod['nama'] ?? '').toString();
        final isGiftEligible = ((prod['is_gift'] as num?)?.toInt() ?? 0) == 1;

        final priceTable = await _loadPriceTable(
          txn,
          storeId: storeId,
          salesTipeId: salesTipeId,
          productIds: [productId],
        );
        final baseHpj = LocalPricingEngine.resolveProductPrice(
          productId: productId,
          salesTipeId: salesTipeId,
          priceTable: priceTable,
          fallbackHpj: (prod['hpj'] as num?)?.toDouble() ?? 0.0,
        );

        final validAddons = await _loadValidAddonsMap(
          txn,
          storeId: storeId,
          productId: productId,
        );
        final formatted = LocalPackageFormatter.formatPackageSelection(
          productNama: namaProduk,
          baseHpj: baseHpj,
          isianDipilih: isianDipilih,
          addonDipilih: addonDipilih,
          validAddonsById: validAddons,
        );

        final existing = await txn.query(
          'local_cart_items',
          columns: ['id', 'qty'],
          where:
              'store_id = ? AND dim_produk_id = ? AND packages_notes = ? AND is_free = 0',
          whereArgs: [storeId, productId, formatted.packagesNotes],
          limit: 1,
        );

        if (existing.isNotEmpty) {
          final rowId = (existing.first['id'] as num).toInt();
          final newQty = ((existing.first['qty'] as num?)?.toInt() ?? 0) + 1;
          await txn.update(
            'local_cart_items',
            {
              'qty': newQty,
              'nama': formatted.namaDisplay,
              'updated_at': nowMs,
            },
            where: 'id = ?',
            whereArgs: [rowId],
          );
        } else {
          await txn.insert('local_cart_items', {
            'store_id': storeId,
            'dim_produk_id': productId,
            'kode': kodeProduk,
            'nama': formatted.namaDisplay,
            'qty': 1,
            'base_hpj': baseHpj,
            'package_addon_harga': formatted.addonHarga,
            'hpj': formatted.hpjFinal,
            'packages_notes': formatted.packagesNotes,
            'keterangan': cleanKet,
            'diskon_persen': 0.0,
            'diskon_nominal': 0.0,
            'subtotal': formatted.hpjFinal,
            'is_free': 0,
            'free_reason': null,
            'is_gift_eligible': isGiftEligible ? 1 : 0,
            'diskon_source': 'normal',
            'created_at': nowMs,
            'updated_at': nowMs,
          });
        }

        kemasanReset = await _resetKemasanOverrideInTx(txn, storeId);
        discountRes = await _recalculateDiscountsInTx(
          txn,
          storeId: storeId,
          organisasiId: organisasiId,
          now: now,
        );
        return null;
      });

      if (errMsg != null) {
        return LocalCartMutationResult(success: false, message: errMsg);
      }

      final snapshot = await getCartSnapshot(
        storeId: storeId,
        organisasiId: organisasiId,
        dbOverride: db,
      );
      return LocalCartMutationResult(
        success: true,
        kemasanReset: kemasanReset,
        voucherValid: discountRes.voucherValid,
        voucherRemoved: discountRes.voucherRemoved,
        voucherReason: discountRes.voucherReason,
        removedVoucherKode: discountRes.voucherRemoved ? prevVoucher : '',
        snapshot: snapshot,
      );
    } catch (e) {
      debugPrint('[LocalCartRepository] addPackage error: $e');
      return LocalCartMutationResult(
        success: false,
        message: 'Gagal menambahkan produk package lokal: $e',
      );
    }
  }

  /// Edit pilihan isian/addon package pada item yang sudah ada di keranjang.
  /// Merge qty otomatis bila kombinasi baru identik dengan baris lain di cart.
  static Future<LocalCartMutationResult> editPackage({
    required int storeId,
    required int organisasiId,
    int? itemId,
    required String sku,
    required String oldPackagesNotes,
    required int salesTipeId,
    required List<Map<String, dynamic>> isianDipilih,
    required List<Map<String, dynamic>> addonDipilih,
    String keterangan = '',
    DateTime? nowOverride,
    Database? dbOverride,
  }) async {
    final db = dbOverride ?? await LocalDatabase.instance.ensureInitialized();
    if (db == null) {
      return const LocalCartMutationResult(
        success: false,
        message: 'Database lokal tidak tersedia',
      );
    }
    if (oldPackagesNotes.trim().isEmpty) {
      return const LocalCartMutationResult(
        success: false,
        message: 'Item bukan package, tidak bisa diedit',
      );
    }

    final now = nowOverride ?? ClockService.instance.effectiveNow();
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final cleanKet = keterangan.trim();

    try {
      bool kemasanReset = false;
      late LocalDiscountResult discountRes;
      String prevVoucher = '';

      final errMsg = await db.transaction<String?>((txn) async {
        final meta = await _ensureCartMetaInTx(
          txn,
          storeId: storeId,
          organisasiId: organisasiId,
          salesTipeId: salesTipeId,
        );
        prevVoucher = meta.voucherKode;

        // Cari baris target berdasarkan id (prioritas) atau (kode, oldPackagesNotes)
        List<Map<String, Object?>> targetRows;
        if (itemId != null && itemId > 0) {
          targetRows = await txn.query(
            'local_cart_items',
            where: 'id = ? AND store_id = ?',
            whereArgs: [itemId, storeId],
            limit: 1,
          );
        } else {
          targetRows = await txn.query(
            'local_cart_items',
            where: 'store_id = ? AND kode = ? AND packages_notes = ?',
            whereArgs: [storeId, sku, oldPackagesNotes],
            limit: 1,
          );
        }

        if (targetRows.isEmpty) {
          return 'Item tidak ditemukan di keranjang, mungkin sudah dihapus';
        }
        final target = targetRows.first;
        final targetId = (target['id'] as num).toInt();
        final targetQty = (target['qty'] as num?)?.toInt() ?? 1;
        final targetIsFree = ((target['is_free'] as num?)?.toInt() ?? 0) == 1;

        final prod = await _findProductBySku(txn, storeId: storeId, sku: sku);
        if (prod == null) {
          return 'Produk $sku tidak ditemukan atau tidak aktif';
        }

        final productId = (prod['dim_produk_id'] as num?)?.toInt() ?? 0;
        final namaProduk = (prod['nama'] ?? '').toString();

        final priceTable = await _loadPriceTable(
          txn,
          storeId: storeId,
          salesTipeId: salesTipeId,
          productIds: [productId],
        );
        final baseHpj = LocalPricingEngine.resolveProductPrice(
          productId: productId,
          salesTipeId: salesTipeId,
          priceTable: priceTable,
          fallbackHpj: (prod['hpj'] as num?)?.toDouble() ?? 0.0,
        );
        final validAddons = await _loadValidAddonsMap(
          txn,
          storeId: storeId,
          productId: productId,
        );
        final formatted = LocalPackageFormatter.formatPackageSelection(
          productNama: namaProduk,
          baseHpj: baseHpj,
          isianDipilih: isianDipilih,
          addonDipilih: addonDipilih,
          validAddonsById: validAddons,
        );

        // Cek duplikat baris lain dengan kombinasi identik (bukan item gratis)
        final dupRows = !targetIsFree
            ? await txn.query(
                'local_cart_items',
                columns: ['id', 'qty'],
                where:
                    'store_id = ? AND dim_produk_id = ? AND packages_notes = ? AND id != ? AND is_free = 0',
                whereArgs: [
                  storeId,
                  productId,
                  formatted.packagesNotes,
                  targetId,
                ],
                limit: 1,
              )
            : <Map<String, Object?>>[];

        if (dupRows.isNotEmpty) {
          final dupId = (dupRows.first['id'] as num).toInt();
          final dupQty = (dupRows.first['qty'] as num?)?.toInt() ?? 0;
          await txn.update(
            'local_cart_items',
            {
              'qty': dupQty + targetQty,
              'nama': formatted.namaDisplay,
              'base_hpj': baseHpj,
              'package_addon_harga': formatted.addonHarga,
              'hpj': formatted.hpjFinal,
              'updated_at': nowMs,
            },
            where: 'id = ?',
            whereArgs: [dupId],
          );
          await txn.delete(
            'local_cart_items',
            where: 'id = ?',
            whereArgs: [targetId],
          );
        } else {
          await txn.update(
            'local_cart_items',
            {
              'nama': formatted.namaDisplay,
              'base_hpj': baseHpj,
              'package_addon_harga': formatted.addonHarga,
              'hpj': formatted.hpjFinal,
              'packages_notes': formatted.packagesNotes,
              'keterangan': cleanKet,
              'subtotal': targetIsFree ? 0.0 : (formatted.hpjFinal * targetQty),
              'updated_at': nowMs,
            },
            where: 'id = ?',
            whereArgs: [targetId],
          );
        }

        kemasanReset = await _resetKemasanOverrideInTx(txn, storeId);
        discountRes = await _recalculateDiscountsInTx(
          txn,
          storeId: storeId,
          organisasiId: organisasiId,
          now: now,
        );
        return null;
      });

      if (errMsg != null) {
        return LocalCartMutationResult(success: false, message: errMsg);
      }

      final snapshot = await getCartSnapshot(
        storeId: storeId,
        organisasiId: organisasiId,
        dbOverride: db,
      );
      return LocalCartMutationResult(
        success: true,
        kemasanReset: kemasanReset,
        voucherValid: discountRes.voucherValid,
        voucherRemoved: discountRes.voucherRemoved,
        voucherReason: discountRes.voucherReason,
        removedVoucherKode: discountRes.voucherRemoved ? prevVoucher : '',
        snapshot: snapshot,
      );
    } catch (e) {
      debugPrint('[LocalCartRepository] editPackage error: $e');
      return LocalCartMutationResult(
        success: false,
        message: 'Gagal mengubah package lokal: $e',
      );
    }
  }

  /// Insert item sebagai baris baru tanpa pernah merge (dipakai "+ Tambah Item",
  /// termasuk tambah baris gratis/gift terpisah).
  static Future<LocalCartMutationResult> insertItemNewRow({
    required int storeId,
    required int organisasiId,
    required String sku,
    required int salesTipeId,
    int qty = 1,
    bool isFree = false,
    String reason = '',
    DateTime? nowOverride,
    Database? dbOverride,
  }) async {
    final db = dbOverride ?? await LocalDatabase.instance.ensureInitialized();
    if (db == null) {
      return const LocalCartMutationResult(
        success: false,
        message: 'Database lokal tidak tersedia',
      );
    }

    final cleanReason = reason.trim();
    final safeQty = isFree ? 1 : (qty < 1 ? 1 : qty);
    if (isFree && cleanReason.isEmpty) {
      return const LocalCartMutationResult(
        success: false,
        message: 'Alasan gratis wajib diisi',
      );
    }

    final now = nowOverride ?? ClockService.instance.effectiveNow();
    final nowMs = DateTime.now().millisecondsSinceEpoch;

    try {
      bool kemasanReset = false;
      LocalDiscountResult? discountRes;
      String prevVoucher = '';

      final errMsg = await db.transaction<String?>((txn) async {
        final meta = await _ensureCartMetaInTx(
          txn,
          storeId: storeId,
          organisasiId: organisasiId,
          salesTipeId: salesTipeId,
        );
        prevVoucher = meta.voucherKode;

        if (isFree) {
          final existingGift = await txn.query(
            'local_cart_items',
            columns: ['id'],
            where: 'store_id = ? AND is_free = 1',
            whereArgs: [storeId],
            limit: 1,
          );
          if (existingGift.isNotEmpty) {
            return 'Sudah ada item gratis di keranjang ini. Batalkan dulu sebelum menambah item gratis baru.';
          }
        }

        final prod = await _findProductBySku(txn, storeId: storeId, sku: sku);
        if (prod == null) return 'Produk tidak ditemukan';

        final isGiftEligible = ((prod['is_gift'] as num?)?.toInt() ?? 0) == 1;
        if (isFree && !isGiftEligible) {
          return 'Produk ini tidak bisa dijadikan gratis/gift';
        }

        final productId = (prod['dim_produk_id'] as num?)?.toInt() ?? 0;
        final kodeProduk = (prod['kode'] ?? sku).toString();
        final namaProduk = (prod['nama'] ?? '').toString();

        final priceTable = await _loadPriceTable(
          txn,
          storeId: storeId,
          salesTipeId: salesTipeId,
          productIds: [productId],
        );
        final hpj = LocalPricingEngine.resolveProductPrice(
          productId: productId,
          salesTipeId: salesTipeId,
          priceTable: priceTable,
          fallbackHpj: (prod['hpj'] as num?)?.toDouble() ?? 0.0,
        );

        await txn.insert('local_cart_items', {
          'store_id': storeId,
          'dim_produk_id': productId,
          'kode': kodeProduk,
          'nama': namaProduk,
          'qty': safeQty,
          'base_hpj': hpj,
          'package_addon_harga': 0.0,
          'hpj': hpj,
          'packages_notes': '',
          'keterangan': '',
          'diskon_persen': isFree ? 100.0 : 0.0,
          'diskon_nominal': 0.0,
          'subtotal': isFree ? 0.0 : (safeQty * hpj),
          'is_free': isFree ? 1 : 0,
          'free_reason': isFree ? cleanReason : null,
          'is_gift_eligible': isGiftEligible ? 1 : 0,
          'diskon_source': isFree ? 'is_free' : 'normal',
          'created_at': nowMs,
          'updated_at': nowMs,
        });

        kemasanReset = await _resetKemasanOverrideInTx(txn, storeId);
        if (!isFree) {
          discountRes = await _recalculateDiscountsInTx(
            txn,
            storeId: storeId,
            organisasiId: organisasiId,
            now: now,
          );
        }
        return null;
      });

      if (errMsg != null) {
        return LocalCartMutationResult(success: false, message: errMsg);
      }

      final snapshot = await getCartSnapshot(
        storeId: storeId,
        organisasiId: organisasiId,
        dbOverride: db,
      );
      return LocalCartMutationResult(
        success: true,
        kemasanReset: kemasanReset,
        voucherValid: discountRes?.voucherValid ?? true,
        voucherRemoved: discountRes?.voucherRemoved ?? false,
        voucherReason: discountRes?.voucherReason ?? '',
        removedVoucherKode:
            (discountRes?.voucherRemoved ?? false) ? prevVoucher : '',
        snapshot: snapshot,
      );
    } catch (e) {
      debugPrint('[LocalCartRepository] insertItemNewRow error: $e');
      return LocalCartMutationResult(
        success: false,
        message: 'Gagal menambah item lokal: $e',
      );
    }
  }

  /// Ubah qty satu baris cart. Item gratis (`is_free = 1`) dikunci qty 1.
  static Future<LocalCartMutationResult> updateQty({
    required int storeId,
    required int organisasiId,
    required int itemId,
    required int qty,
    DateTime? nowOverride,
    Database? dbOverride,
  }) async {
    if (qty < 1) {
      return const LocalCartMutationResult(
        success: false,
        message: 'Qty tidak valid',
      );
    }
    final db = dbOverride ?? await LocalDatabase.instance.ensureInitialized();
    if (db == null) {
      return const LocalCartMutationResult(
        success: false,
        message: 'Database lokal tidak tersedia',
      );
    }

    final now = nowOverride ?? ClockService.instance.effectiveNow();
    final nowMs = DateTime.now().millisecondsSinceEpoch;

    try {
      bool kemasanReset = false;
      late LocalDiscountResult discountRes;
      String prevVoucher = '';

      final errMsg = await db.transaction<String?>((txn) async {
        final meta = await _loadCartMetaInTx(txn, storeId);
        prevVoucher = meta?.voucherKode ?? '';

        final rows = await txn.query(
          'local_cart_items',
          columns: ['id', 'is_free'],
          where: 'id = ? AND store_id = ?',
          whereArgs: [itemId, storeId],
          limit: 1,
        );
        if (rows.isEmpty) return 'Item tidak ditemukan';
        if (((rows.first['is_free'] as num?)?.toInt() ?? 0) == 1) {
          return 'Qty item gratis tidak bisa diubah. Hapus lalu tambah ulang jika perlu.';
        }

        await txn.update(
          'local_cart_items',
          {
            'qty': qty,
            'updated_at': nowMs,
          },
          where: 'id = ? AND store_id = ?',
          whereArgs: [itemId, storeId],
        );

        kemasanReset = await _resetKemasanOverrideInTx(txn, storeId);
        discountRes = await _recalculateDiscountsInTx(
          txn,
          storeId: storeId,
          organisasiId: organisasiId,
          now: now,
        );
        return null;
      });

      if (errMsg != null) {
        return LocalCartMutationResult(success: false, message: errMsg);
      }

      final snapshot = await getCartSnapshot(
        storeId: storeId,
        organisasiId: organisasiId,
        dbOverride: db,
      );
      return LocalCartMutationResult(
        success: true,
        kemasanReset: kemasanReset,
        voucherValid: discountRes.voucherValid,
        voucherRemoved: discountRes.voucherRemoved,
        voucherReason: discountRes.voucherReason,
        removedVoucherKode: discountRes.voucherRemoved ? prevVoucher : '',
        snapshot: snapshot,
      );
    } catch (e) {
      debugPrint('[LocalCartRepository] updateQty error: $e');
      return LocalCartMutationResult(
        success: false,
        message: 'Gagal mengubah qty lokal: $e',
      );
    }
  }

  /// Hapus satu baris dari `local_cart_items`.
  static Future<LocalCartMutationResult> deleteItem({
    required int storeId,
    required int organisasiId,
    required int itemId,
    DateTime? nowOverride,
    Database? dbOverride,
  }) async {
    final db = dbOverride ?? await LocalDatabase.instance.ensureInitialized();
    if (db == null) {
      return const LocalCartMutationResult(
        success: false,
        message: 'Database lokal tidak tersedia',
      );
    }

    final now = nowOverride ?? ClockService.instance.effectiveNow();

    try {
      bool kemasanReset = false;
      late LocalDiscountResult discountRes;
      String prevVoucher = '';

      await db.transaction((txn) async {
        final meta = await _loadCartMetaInTx(txn, storeId);
        prevVoucher = meta?.voucherKode ?? '';

        await txn.delete(
          'local_cart_items',
          where: 'id = ? AND store_id = ?',
          whereArgs: [itemId, storeId],
        );

        kemasanReset = await _resetKemasanOverrideInTx(txn, storeId);
        discountRes = await _recalculateDiscountsInTx(
          txn,
          storeId: storeId,
          organisasiId: organisasiId,
          now: now,
        );
      });

      final snapshot = await getCartSnapshot(
        storeId: storeId,
        organisasiId: organisasiId,
        dbOverride: db,
      );
      return LocalCartMutationResult(
        success: true,
        kemasanReset: kemasanReset,
        voucherValid: discountRes.voucherValid,
        voucherRemoved: discountRes.voucherRemoved,
        voucherReason: discountRes.voucherReason,
        removedVoucherKode: discountRes.voucherRemoved ? prevVoucher : '',
        snapshot: snapshot,
      );
    } catch (e) {
      debugPrint('[LocalCartRepository] deleteItem error: $e');
      return LocalCartMutationResult(
        success: false,
        message: 'Gagal menghapus item lokal: $e',
      );
    }
  }

  /// Ubah catatan/keterangan per baris item.
  static Future<bool> updateItemKeterangan({
    required int storeId,
    required int itemId,
    required String keterangan,
    Database? dbOverride,
  }) async {
    final db = dbOverride ?? await LocalDatabase.instance.ensureInitialized();
    if (db == null) return false;

    final updated = await db.update(
      'local_cart_items',
      {
        'keterangan': keterangan.trim(),
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      },
      where: 'id = ? AND store_id = ?',
      whereArgs: [itemId, storeId],
    );
    return updated > 0;
  }

  /// Toggle status item gratis (`is_free`) dengan validasi penuh parity PHP.
  static Future<LocalCartMutationResult> setItemFree({
    required int storeId,
    required int organisasiId,
    required int itemId,
    required bool isFree,
    String reason = '',
    DateTime? nowOverride,
    Database? dbOverride,
  }) async {
    final db = dbOverride ?? await LocalDatabase.instance.ensureInitialized();
    if (db == null) {
      return const LocalCartMutationResult(
        success: false,
        message: 'Database lokal tidak tersedia',
      );
    }

    final cleanReason = reason.trim();
    if (isFree && cleanReason.isEmpty) {
      return const LocalCartMutationResult(
        success: false,
        message: 'Alasan gratis wajib diisi',
      );
    }

    final now = nowOverride ?? ClockService.instance.effectiveNow();
    final nowMs = DateTime.now().millisecondsSinceEpoch;

    try {
      late LocalDiscountResult discountRes;
      String prevVoucher = '';

      final errMsg = await db.transaction<String?>((txn) async {
        final meta = await _loadCartMetaInTx(txn, storeId);
        prevVoucher = meta?.voucherKode ?? '';

        final rows = await txn.query(
          'local_cart_items',
          where: 'id = ? AND store_id = ?',
          whereArgs: [itemId, storeId],
          limit: 1,
        );
        if (rows.isEmpty) return 'Item tidak ditemukan';

        final row = rows.first;
        final qtyNow = (row['qty'] as num?)?.toInt() ?? 0;
        final hpjNow = (row['hpj'] as num?)?.toDouble() ?? 0.0;
        final isGiftEligible =
            ((row['is_gift_eligible'] as num?)?.toInt() ?? 0) == 1;

        if (isFree) {
          if (!isGiftEligible) {
            return 'Produk ini tidak bisa dijadikan gratis/gift';
          }
          if (qtyNow != 1) {
            return 'Item gratis harus qty 1. Kurangi qty jadi 1 dulu, atau gunakan tombol + Tambah Item untuk menambah sebagai item gratis terpisah.';
          }
          final otherGift = await txn.query(
            'local_cart_items',
            columns: ['id'],
            where: 'store_id = ? AND is_free = 1 AND id != ?',
            whereArgs: [storeId, itemId],
            limit: 1,
          );
          if (otherGift.isNotEmpty) {
            return 'Sudah ada item gratis di keranjang ini.';
          }

          await txn.update(
            'local_cart_items',
            {
              'is_free': 1,
              'free_reason': cleanReason,
              'diskon_persen': 100.0,
              'diskon_nominal': 0.0,
              'subtotal': 0.0,
              'diskon_source': 'is_free',
              'updated_at': nowMs,
            },
            where: 'id = ? AND store_id = ?',
            whereArgs: [itemId, storeId],
          );
        } else {
          await txn.update(
            'local_cart_items',
            {
              'is_free': 0,
              'free_reason': null,
              'diskon_persen': 0.0,
              'diskon_nominal': 0.0,
              'subtotal': qtyNow * hpjNow,
              'diskon_source': 'normal',
              'updated_at': nowMs,
            },
            where: 'id = ? AND store_id = ?',
            whereArgs: [itemId, storeId],
          );
        }

        discountRes = await _recalculateDiscountsInTx(
          txn,
          storeId: storeId,
          organisasiId: organisasiId,
          now: now,
        );
        return null;
      });

      if (errMsg != null) {
        return LocalCartMutationResult(success: false, message: errMsg);
      }

      final snapshot = await getCartSnapshot(
        storeId: storeId,
        organisasiId: organisasiId,
        dbOverride: db,
      );
      return LocalCartMutationResult(
        success: true,
        voucherValid: discountRes.voucherValid,
        voucherRemoved: discountRes.voucherRemoved,
        voucherReason: discountRes.voucherReason,
        removedVoucherKode: discountRes.voucherRemoved ? prevVoucher : '',
        snapshot: snapshot,
      );
    } catch (e) {
      debugPrint('[LocalCartRepository] setItemFree error: $e');
      return LocalCartMutationResult(
        success: false,
        message: 'Gagal mengubah status gratis lokal: $e',
      );
    }
  }

  /// Recalculate seluruh harga item di keranjang saat kasir mengganti channel,
  /// lalu jalankan ulang 2-pass `LocalDiscountEngine`.
  static Future<LocalCartMutationResult> recalculateChannel({
    required int storeId,
    required int organisasiId,
    required int salesTipeId,
    DateTime? nowOverride,
    Database? dbOverride,
  }) async {
    final db = dbOverride ?? await LocalDatabase.instance.ensureInitialized();
    if (db == null) {
      return const LocalCartMutationResult(
        success: false,
        message: 'Database lokal tidak tersedia',
      );
    }

    final now = nowOverride ?? ClockService.instance.effectiveNow();
    final nowMs = DateTime.now().millisecondsSinceEpoch;

    try {
      late LocalDiscountResult discountRes;
      String prevVoucher = '';

      await db.transaction((txn) async {
        final meta = await _ensureCartMetaInTx(
          txn,
          storeId: storeId,
          organisasiId: organisasiId,
          salesTipeId: salesTipeId,
        );
        prevVoucher = meta.voucherKode;

        await txn.update(
          'local_cart_meta',
          {
            'sales_tipe_id': salesTipeId,
            'updated_at': nowMs,
          },
          where: 'store_id = ?',
          whereArgs: [storeId],
        );

        final cartRows = await txn.query(
          'local_cart_items',
          where: 'store_id = ?',
          whereArgs: [storeId],
          orderBy: 'id ASC',
        );

        if (cartRows.isNotEmpty) {
          final prodIds = cartRows
              .map((r) => (r['dim_produk_id'] as num?)?.toInt() ?? 0)
              .where((id) => id > 0)
              .toSet()
              .toList();

          final priceTable = await _loadPriceTable(
            txn,
            storeId: storeId,
            salesTipeId: salesTipeId,
            productIds: prodIds,
          );
          final prodFallbackHpj = await _loadProductBaseHpjMap(
            txn,
            storeId: storeId,
            productIds: prodIds,
          );

          for (final row in cartRows) {
            final rowId = (row['id'] as num).toInt();
            final pid = (row['dim_produk_id'] as num?)?.toInt() ?? 0;
            final qty = (row['qty'] as num?)?.toInt() ?? 0;
            final isFree = ((row['is_free'] as num?)?.toInt() ?? 0) == 1;
            final addonHarga =
                (row['package_addon_harga'] as num?)?.toDouble() ?? 0.0;
            final currentBase = (row['base_hpj'] as num?)?.toDouble() ?? 0.0;
            final currentHpj = (row['hpj'] as num?)?.toDouble() ?? 0.0;
            final currentSub = (row['subtotal'] as num?)?.toDouble() ?? 0.0;
            final currentDiscPct =
                (row['diskon_persen'] as num?)?.toDouble() ?? 0.0;
            final currentDiscNom =
                (row['diskon_nominal'] as num?)?.toDouble() ?? 0.0;
            final currentSrc = (row['diskon_source'] ?? 'normal').toString();

            final resolvedBase = LocalPricingEngine.resolveProductPrice(
              productId: pid,
              salesTipeId: salesTipeId,
              priceTable: priceTable,
              fallbackHpj: prodFallbackHpj[pid] ?? currentBase,
            );

            final recalced = LocalPricingEngine.recalculateItemForChannel(
              qty: qty,
              newBaseHpj: resolvedBase,
              packageAddonHarga: addonHarga,
              isFree: isFree,
              currentBaseHpj: currentBase,
              currentHpj: currentHpj,
              currentSubtotal: currentSub,
              currentDiskonPersen: currentDiscPct,
              currentDiskonNominal: currentDiscNom,
              currentDiskonSource: currentSrc,
            );

            await txn.update(
              'local_cart_items',
              {
                'base_hpj': recalced.baseHpj,
                'hpj': recalced.hpj,
                'subtotal': recalced.subtotal,
                'diskon_persen': recalced.diskonPersen,
                'diskon_nominal': recalced.diskonNominal,
                'diskon_source': recalced.diskonSource,
                'updated_at': nowMs,
              },
              where: 'id = ?',
              whereArgs: [rowId],
            );
          }
        }

        discountRes = await _recalculateDiscountsInTx(
          txn,
          storeId: storeId,
          organisasiId: organisasiId,
          now: now,
        );
      });

      final snapshot = await getCartSnapshot(
        storeId: storeId,
        organisasiId: organisasiId,
        dbOverride: db,
      );
      return LocalCartMutationResult(
        success: true,
        voucherValid: discountRes.voucherValid,
        voucherRemoved: discountRes.voucherRemoved,
        voucherReason: discountRes.voucherReason,
        removedVoucherKode: discountRes.voucherRemoved ? prevVoucher : '',
        snapshot: snapshot,
      );
    } catch (e) {
      debugPrint('[LocalCartRepository] recalculateChannel error: $e');
      return LocalCartMutationResult(
        success: false,
        message: 'Gagal update harga channel lokal: $e',
      );
    }
  }

  /// Set / hapus member di `local_cart_meta` lalu jalankan ulang diskon grup member.
  static Future<LocalCartMutationResult> setMember({
    required int storeId,
    required int organisasiId,
    required int salesTipeId,
    int? memberId,
    String memberNama = '',
    String memberTelp = '',
    String memberEmail = '',
    double? diskonGrupBp,
    int? activePoint,
    DateTime? nowOverride,
    Database? dbOverride,
  }) async {
    final db = dbOverride ?? await LocalDatabase.instance.ensureInitialized();
    if (db == null) {
      return const LocalCartMutationResult(
        success: false,
        message: 'Database lokal tidak tersedia',
      );
    }

    final now = nowOverride ?? ClockService.instance.effectiveNow();
    final nowMs = DateTime.now().millisecondsSinceEpoch;

    try {
      late LocalDiscountResult discountRes;
      String prevVoucher = '';

      await db.transaction((txn) async {
        final meta = await _ensureCartMetaInTx(
          txn,
          storeId: storeId,
          organisasiId: organisasiId,
          salesTipeId: salesTipeId,
        );
        prevVoucher = meta.voucherKode;

        double resolvedDiskon = 0.0;
        int resolvedPoints = 0;
        String resolvedNama = memberNama;
        String resolvedTelp = memberTelp;
        String resolvedEmail = memberEmail;

        if (memberId != null && memberId > 0) {
          final memRows = await txn.query(
            'local_members',
            where: 'organisasi_id = ? AND dim_bp_id = ?',
            whereArgs: [organisasiId, memberId],
            limit: 1,
          );
          if (memRows.isNotEmpty) {
            final mr = memRows.first;
            resolvedDiskon = diskonGrupBp ??
                ((mr['diskon_grupbp'] as num?)?.toDouble() ?? 0.0);
            resolvedPoints = activePoint ??
                ((mr['active_point'] as num?)?.toInt() ?? 0);
            if (resolvedNama.isEmpty) {
              resolvedNama = (mr['nama'] ?? '').toString();
            }
            if (resolvedTelp.isEmpty) {
              resolvedTelp = (mr['telp'] ?? '').toString();
            }
            if (resolvedEmail.isEmpty) {
              resolvedEmail = (mr['email'] ?? '').toString();
            }
          } else {
            resolvedDiskon = diskonGrupBp ?? 0.0;
            resolvedPoints = activePoint ?? 0;
          }
        }

        final isSameMember = memberId != null && memberId == meta.memberId;

        await txn.update(
          'local_cart_meta',
          {
            'member_id': (memberId != null && memberId > 0) ? memberId : null,
            'member_nama': memberId != null ? resolvedNama : '',
            'member_telp': memberId != null ? resolvedTelp : '',
            'member_email': memberId != null ? resolvedEmail : '',
            'member_diskon_grupbp': memberId != null ? resolvedDiskon : 0.0,
            'member_active_point': memberId != null ? resolvedPoints : 0,
            'redeem_points': isSameMember ? meta.redeemPoints : 0,
            'updated_at': nowMs,
          },
          where: 'store_id = ?',
          whereArgs: [storeId],
        );

        discountRes = await _recalculateDiscountsInTx(
          txn,
          storeId: storeId,
          organisasiId: organisasiId,
          now: now,
        );
      });

      final snapshot = await getCartSnapshot(
        storeId: storeId,
        organisasiId: organisasiId,
        dbOverride: db,
      );
      return LocalCartMutationResult(
        success: true,
        voucherValid: discountRes.voucherValid,
        voucherRemoved: discountRes.voucherRemoved,
        voucherReason: discountRes.voucherReason,
        removedVoucherKode: discountRes.voucherRemoved ? prevVoucher : '',
        snapshot: snapshot,
      );
    } catch (e) {
      debugPrint('[LocalCartRepository] setMember error: $e');
      return LocalCartMutationResult(
        success: false,
        message: 'Gagal mengatur member lokal: $e',
      );
    }
  }

  /// Simpan metadata voucher hasil `validateVoucherOffline` dan hitung ulang
  /// 2-pass diskon di SQLite lokal.
  static Future<LocalCartMutationResult> applyValidatedVoucher({
    required int storeId,
    required int organisasiId,
    required int salesTipeId,
    required LocalVoucherMeta voucher,
    DateTime? nowOverride,
    Database? dbOverride,
  }) async {
    final db = dbOverride ?? await LocalDatabase.instance.ensureInitialized();
    if (db == null) {
      return const LocalCartMutationResult(
        success: false,
        message: 'Database lokal tidak tersedia',
      );
    }

    final now = nowOverride ?? ClockService.instance.effectiveNow();
    final nowMs = DateTime.now().millisecondsSinceEpoch;

    try {
      late LocalDiscountResult discountRes;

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
            'voucher_kode': voucher.kode,
            'voucher_json': jsonEncode(voucher.toJson()),
            'updated_at': nowMs,
          },
          where: 'store_id = ?',
          whereArgs: [storeId],
        );

        discountRes = await _recalculateDiscountsInTx(
          txn,
          storeId: storeId,
          organisasiId: organisasiId,
          now: now,
        );
      });

      final snapshot = await getCartSnapshot(
        storeId: storeId,
        organisasiId: organisasiId,
        dbOverride: db,
      );
      return LocalCartMutationResult(
        success: discountRes.voucherValid,
        message: discountRes.voucherValid
            ? ''
            : (discountRes.voucherReason.isNotEmpty
                ? discountRes.voucherReason
                : 'Voucher tidak berlaku'),
        voucherValid: discountRes.voucherValid,
        voucherRemoved: discountRes.voucherRemoved,
        voucherReason: discountRes.voucherReason,
        removedVoucherKode: discountRes.voucherRemoved ? voucher.kode : '',
        snapshot: snapshot,
      );
    } catch (e) {
      debugPrint('[LocalCartRepository] applyValidatedVoucher error: $e');
      return LocalCartMutationResult(
        success: false,
        message: 'Gagal menerapkan voucher lokal: $e',
      );
    }
  }

  /// Lepas voucher aktif lalu hitung ulang diskon promo/member secara lokal.
  static Future<LocalCartMutationResult> removeVoucher({
    required int storeId,
    required int organisasiId,
    DateTime? nowOverride,
    Database? dbOverride,
  }) async {
    final db = dbOverride ?? await LocalDatabase.instance.ensureInitialized();
    if (db == null) {
      return const LocalCartMutationResult(
        success: false,
        message: 'Database lokal tidak tersedia',
      );
    }

    final now = nowOverride ?? ClockService.instance.effectiveNow();
    final nowMs = DateTime.now().millisecondsSinceEpoch;

    try {
      await db.transaction((txn) async {
        await txn.update(
          'local_cart_meta',
          {
            'voucher_kode': '',
            'voucher_json': null,
            'updated_at': nowMs,
          },
          where: 'store_id = ?',
          whereArgs: [storeId],
        );
        await _recalculateDiscountsInTx(
          txn,
          storeId: storeId,
          organisasiId: organisasiId,
          now: now,
        );
      });

      final snapshot = await getCartSnapshot(
        storeId: storeId,
        organisasiId: organisasiId,
        dbOverride: db,
      );
      return LocalCartMutationResult(
        success: true,
        snapshot: snapshot,
      );
    } catch (e) {
      debugPrint('[LocalCartRepository] removeVoucher error: $e');
      return LocalCartMutationResult(
        success: false,
        message: 'Gagal melepas voucher lokal: $e',
      );
    }
  }

  /// Simpan jumlah poin redeem pada `local_cart_meta` & kembalikan snapshot terbaru.
  static Future<LocalCartSnapshot?> setRedeemPoints({
    required int storeId,
    required int organisasiId,
    required int salesTipeId,
    required int redeemPoints,
    int? freshMemberPoints,
    Map<String, dynamic>? liveLoyaltyConfigOverride,
    Database? dbOverride,
  }) async {
    final db = dbOverride ?? await LocalDatabase.instance.ensureInitialized();
    if (db == null) return null;

    final safePts = redeemPoints < 0 ? 0 : redeemPoints;
    final nowMs = DateTime.now().millisecondsSinceEpoch;

    await db.transaction((txn) async {
      await _ensureCartMetaInTx(
        txn,
        storeId: storeId,
        organisasiId: organisasiId,
        salesTipeId: salesTipeId,
      );
      final updates = <String, Object?>{
        'redeem_points': safePts,
        'updated_at': nowMs,
      };
      if (freshMemberPoints != null) {
        updates['member_active_point'] =
            freshMemberPoints < 0 ? 0 : freshMemberPoints;
      }
      await txn.update(
        'local_cart_meta',
        updates,
        where: 'store_id = ?',
        whereArgs: [storeId],
      );
    });

    return getCartSnapshot(
      storeId: storeId,
      organisasiId: organisasiId,
      liveLoyaltyConfigOverride: liveLoyaltyConfigOverride,
      liveMemberPointsOverride: freshMemberPoints,
      dbOverride: db,
    );
  }

  /// Simpan ongkir transaksi aktif di `local_cart_meta`.
  static Future<void> setOngkir({
    required int storeId,
    required int organisasiId,
    required int salesTipeId,
    required double ongkir,
    Database? dbOverride,
  }) async {
    final db = dbOverride ?? await LocalDatabase.instance.ensureInitialized();
    if (db == null) return;
    final safeOngkir = ongkir < 0 ? 0.0 : ongkir;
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
          'ongkir': safeOngkir,
          'updated_at': DateTime.now().millisecondsSinceEpoch,
        },
        where: 'store_id = ?',
        whereArgs: [storeId],
      );
    });
  }

  /// Simpan keterangan transaksi aktif di `local_cart_meta`.
  static Future<void> setKeterangan({
    required int storeId,
    required int organisasiId,
    required int salesTipeId,
    required String keterangan,
    Database? dbOverride,
  }) async {
    final db = dbOverride ?? await LocalDatabase.instance.ensureInitialized();
    if (db == null) return;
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
          'keterangan': keterangan.trim(),
          'updated_at': DateTime.now().millisecondsSinceEpoch,
        },
        where: 'store_id = ?',
        whereArgs: [storeId],
      );
    });
  }

  // ============================================================
  // KEMASAN / BOX LOKAL (PARITY `KemasanHandler.php`)
  // ============================================================

  /// Ambil hitungan box saat ini (auto atau manual override) + opsi master box.
  /// Format respons identik dengan `CartService.getKemasan`.
  static Future<Map<String, dynamic>> getKemasan({
    required int storeId,
    Database? dbOverride,
  }) async {
    final db = dbOverride ?? await LocalDatabase.instance.ensureInitialized();
    if (db == null) {
      return {'success': false, 'message': 'Database lokal tidak tersedia'};
    }

    final cartRows = await db.query(
      'local_cart_items',
      columns: ['dim_produk_id', 'qty'],
      where: 'store_id = ?',
      whereArgs: [storeId],
    );
    if (cartRows.isEmpty) {
      return {'success': true, 'cart_kosong': true};
    }

    final cartLines = cartRows
        .map(
          (r) => LocalKemasanCartLine(
            dimProdukId: (r['dim_produk_id'] as num?)?.toInt() ?? 0,
            qty: (r['qty'] as num?)?.toInt() ?? 0,
          ),
        )
        .toList();

    final mappingRows = await db.query(
      'local_kemasan_mapping',
      where: 'store_id = ?',
      whereArgs: [storeId],
    );
    final mappings = mappingRows.map(LocalKemasanMappingRule.fromRow).toList();

    final optionRows = await db.query(
      'local_kemasan_options',
      where: 'store_id = ?',
      whereArgs: [storeId],
      orderBy: 'nama ASC',
    );
    final options = optionRows.map(LocalKemasanOption.fromRow).toList();

    final overrideRowsRaw = await db.query(
      'local_cart_kemasan',
      where: 'store_id = ?',
      whereArgs: [storeId],
    );
    final overrideRows =
        overrideRowsRaw.map(LocalKemasanOverrideRow.fromRow).toList();

    final autoItems = LocalKemasanEngine.computeAutoKemasan(
      items: cartLines,
      mappings: mappings,
    );
    final resolved = LocalKemasanEngine.resolveFinalKemasan(
      overrideRows: overrideRows,
      autoItems: autoItems,
      options: options,
    );

    return {
      'success': true,
      'cart_kosong': false,
      'sumber': resolved.sumber,
      'items': resolved.toItemsList(),
      'opsi': options.map((o) => o.toApiMap()).toList(),
    };
  }

  /// Simpan override kemasan kasir ke `local_cart_kemasan`.
  /// List kosong disimpan sebagai baris sentinel `(kemasan_produk_id = 0, qty = 0)`
  /// untuk menandai pilihan eksplisit "tanpa box" (parity `KemasanHandler::simpanKemasan`).
  static Future<Map<String, dynamic>> saveKemasanOverride({
    required int storeId,
    required List<Map<String, dynamic>> items,
    Database? dbOverride,
  }) async {
    final db = dbOverride ?? await LocalDatabase.instance.ensureInitialized();
    if (db == null) {
      return {'success': false, 'message': 'Database lokal tidak tersedia'};
    }

    final merged = LocalKemasanEngine.normalizeManualSelection(items);
    final optionRows = await db.query(
      'local_kemasan_options',
      where: 'store_id = ?',
      whereArgs: [storeId],
    );
    final options = optionRows.map(LocalKemasanOption.fromRow).toList();

    if (!LocalKemasanEngine.validateManualSelection(
      normalized: merged,
      options: options,
    )) {
      return {
        'success': false,
        'message': 'Box tidak valid atau sudah tidak aktif.',
      };
    }

    try {
      await db.transaction((txn) async {
        await txn.delete(
          'local_cart_kemasan',
          where: 'store_id = ?',
          whereArgs: [storeId],
        );
        if (merged.isEmpty) {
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
      return {'success': true};
    } catch (e) {
      debugPrint('[LocalCartRepository] saveKemasanOverride error: $e');
      return {'success': false, 'message': 'Gagal menyimpan pilihan box.'};
    }
  }

  /// Hapus override kemasan agar kembali ke hitungan otomatis.
  static Future<Map<String, dynamic>> resetKemasanOverride({
    required int storeId,
    Database? dbOverride,
  }) async {
    final db = dbOverride ?? await LocalDatabase.instance.ensureInitialized();
    if (db == null) {
      return {'success': false, 'message': 'Database lokal tidak tersedia'};
    }
    await db.delete(
      'local_cart_kemasan',
      where: 'store_id = ?',
      whereArgs: [storeId],
    );
    return {'success': true};
  }

  // ============================================================
  // SNAPSHOT READ & CLEAR CART
  // ============================================================

  /// Ambil snapshot lengkap keranjang lokal (items, meta, summary, loyalty,
  /// status kemasan override) untuk sinkronisasi ke Riverpod `PenjualanNotifier`.
  static Future<LocalCartSnapshot> getCartSnapshot({
    required int storeId,
    required int organisasiId,
    Map<String, dynamic>? liveLoyaltyConfigOverride,
    int? liveMemberPointsOverride,
    Database? dbOverride,
  }) async {
    final db = dbOverride ?? await LocalDatabase.instance.ensureInitialized();
    if (db == null) {
      final emptyLoyalty = LocalLoyaltyEstimator.evaluate(
        items: const [],
        config: const LocalLoyaltyConfig(),
        memberId: 0,
        memberPoints: 0,
      );
      return LocalCartSnapshot(
        items: const [],
        meta: LocalCartMeta(storeId: storeId, organisasiId: organisasiId),
        summary: LocalSummaryEngine.compute(items: const [], taxPercent: 0),
        loyalty: emptyLoyalty,
        kemasanOverrideActive: false,
        kemasanSummary: '',
        paidGross: 0.0,
        hasPaidItems: false,
      );
    }

    final itemRows = await db.query(
      'local_cart_items',
      where: 'store_id = ?',
      whereArgs: [storeId],
      orderBy: 'id ASC',
    );
    final metaRows = await db.query(
      'local_cart_meta',
      where: 'store_id = ?',
      whereArgs: [storeId],
      limit: 1,
    );
    final meta = metaRows.isNotEmpty
        ? LocalCartMeta.fromRow(metaRows.first)
        : LocalCartMeta(storeId: storeId, organisasiId: organisasiId);

    final storeCfgRows = await db.query(
      'local_store_config',
      columns: ['tax', 'loyalty_config_json'],
      where: 'store_id = ?',
      whereArgs: [storeId],
      limit: 1,
    );

    double taxPercent = 0.0;
    LocalLoyaltyConfig loyaltyCfg = const LocalLoyaltyConfig();
    if (storeCfgRows.isNotEmpty) {
      taxPercent = (storeCfgRows.first['tax'] as num?)?.toDouble() ?? 0.0;
      loyaltyCfg = _parseLoyaltyConfigJson(
        storeCfgRows.first['loyalty_config_json']?.toString(),
      );
    }
    if (liveLoyaltyConfigOverride != null &&
        liveLoyaltyConfigOverride.isNotEmpty) {
      loyaltyCfg = LocalLoyaltyConfig.fromMap(liveLoyaltyConfigOverride);
    }

    final items = <CartItem>[];
    final loyaltyLines = <LocalLoyaltyCartLine>[];
    final summaryLines = <LocalSummaryLineInput>[];
    double paidGross = 0.0;
    bool hasPaidItems = false;

    for (final row in itemRows) {
      final isFree = ((row['is_free'] as num?)?.toInt() ?? 0) == 1;
      final qty = (row['qty'] as num?)?.toInt() ?? 0;
      final hpj = (row['hpj'] as num?)?.toDouble() ?? 0.0;
      final subtotal = (row['subtotal'] as num?)?.toDouble() ?? 0.0;
      final rawNotes = (row['packages_notes'] ?? '').toString();
      final rawKet = (row['keterangan'] ?? '').toString();
      final rawFreeReason = (row['free_reason'] ?? '').toString();
      final rawSrc = (row['diskon_source'] ?? '').toString().trim();
      final diskonSource =
          rawSrc.isNotEmpty ? rawSrc : (isFree ? 'is_free' : 'normal');

      if (!isFree && qty > 0) {
        hasPaidItems = true;
        paidGross += qty * hpj;
      }

      items.add(
        CartItem(
          id: (row['id'] as num?)?.toInt() ?? 0,
          kode: (row['kode'] ?? '').toString(),
          nama: (row['nama'] ?? '').toString(),
          qty: qty,
          hpj: hpj,
          packagesNotes: rawNotes.isNotEmpty ? rawNotes : null,
          packageAddonHarga:
              (row['package_addon_harga'] as num?)?.toDouble() ?? 0.0,
          keterangan: rawKet.isNotEmpty ? rawKet : null,
          diskonPersen: (row['diskon_persen'] as num?)?.toDouble() ?? 0.0,
          diskonNominal: (row['diskon_nominal'] as num?)?.toDouble() ?? 0.0,
          subtotal: subtotal,
          isFree: isFree,
          freeReason: rawFreeReason.isNotEmpty ? rawFreeReason : null,
          isGiftEligible: ((row['is_gift_eligible'] as num?)?.toInt() ?? 0) == 1,
          diskonSource: diskonSource,
        ),
      );

      loyaltyLines.add(
        LocalLoyaltyCartLine(
          qty: qty,
          hpj: hpj,
          subtotal: subtotal,
          isFree: isFree,
          diskonSource: diskonSource,
        ),
      );

      summaryLines.add(
        LocalSummaryLineInput(
          qty: qty,
          hpj: hpj,
          subtotal: subtotal,
        ),
      );
    }

    final effectiveMemberPoints =
        liveMemberPointsOverride ?? meta.memberActivePoint;
    final loyaltyEval = LocalLoyaltyEstimator.evaluate(
      items: loyaltyLines,
      config: loyaltyCfg,
      memberId: meta.memberId ?? 0,
      memberPoints: effectiveMemberPoints,
      voucherKode: meta.voucherKode,
      requestedRedeemPoints: meta.redeemPoints,
      strict: false,
    );

    // Sinkronkan balik redeem_points di SQLite bila auto-cap / auto-reset terjadi
    if (metaRows.isNotEmpty && loyaltyEval.redeemPoints != meta.redeemPoints) {
      await db.update(
        'local_cart_meta',
        {
          'redeem_points': loyaltyEval.redeemPoints,
          'updated_at': DateTime.now().millisecondsSinceEpoch,
        },
        where: 'store_id = ?',
        whereArgs: [storeId],
      );
    }

    final summary = LocalSummaryEngine.compute(
      items: summaryLines,
      taxPercent: taxPercent,
      redeemPoints: loyaltyEval.redeemPoints,
      redeemDiscount: loyaltyEval.redeemDiscount,
      ongkir: meta.ongkir,
    );

    // Status kemasan override untuk indikator header
    bool kemasanOverrideActive = false;
    String kemasanSummary = '';
    if (items.isNotEmpty) {
      final overrideRowsRaw = await db.query(
        'local_cart_kemasan',
        where: 'store_id = ?',
        whereArgs: [storeId],
      );
      if (overrideRowsRaw.isNotEmpty) {
        final optionRows = await db.query(
          'local_kemasan_options',
          where: 'store_id = ?',
          whereArgs: [storeId],
        );
        final options = optionRows.map(LocalKemasanOption.fromRow).toList();
        final resolved = LocalKemasanEngine.resolveFinalKemasan(
          overrideRows:
              overrideRowsRaw.map(LocalKemasanOverrideRow.fromRow).toList(),
          autoItems: const {},
          options: options,
        );
        kemasanOverrideActive = resolved.isManual;
        kemasanSummary = resolved.summary;
      }
    }

    final effectiveMeta = LocalCartMeta(
      storeId: meta.storeId,
      organisasiId: meta.organisasiId,
      salesTipeId: meta.salesTipeId,
      memberId: meta.memberId,
      memberNama: meta.memberNama,
      memberTelp: meta.memberTelp,
      memberEmail: meta.memberEmail,
      memberDiskonGrupBp: meta.memberDiskonGrupBp,
      memberActivePoint: effectiveMemberPoints,
      voucherKode: meta.voucherKode,
      voucherMeta: meta.voucherMeta,
      redeemPoints: loyaltyEval.redeemPoints,
      ongkir: meta.ongkir,
      keterangan: meta.keterangan,
    );

    return LocalCartSnapshot(
      items: items,
      meta: effectiveMeta,
      summary: summary,
      loyalty: loyaltyEval,
      kemasanOverrideActive: kemasanOverrideActive,
      kemasanSummary: kemasanSummary,
      paidGross: paidGross,
      hasPaidItems: hasPaidItems,
    );
  }

  /// Kosongkan seluruh keranjang lokal (items, meta, kemasan) untuk [storeId].
  static Future<void> clearCart(
    int storeId, {
    Database? dbOverride,
  }) async {
    if (storeId <= 0) return;
    final db = dbOverride ?? await LocalDatabase.instance.ensureInitialized();
    if (db == null) return;

    await db.transaction((txn) async {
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
    });
  }

  // ============================================================
  // INTERNAL HELPERS
  // ============================================================

  static Future<LocalCartMeta> _ensureCartMetaInTx(
    Transaction txn, {
    required int storeId,
    required int organisasiId,
    required int salesTipeId,
  }) async {
    final existing = await _loadCartMetaInTx(txn, storeId);
    if (existing != null) {
      if ((organisasiId > 0 && existing.organisasiId != organisasiId) ||
          (salesTipeId > 0 && existing.salesTipeId != salesTipeId)) {
        await txn.update(
          'local_cart_meta',
          {
            if (organisasiId > 0) 'organisasi_id': organisasiId,
            if (salesTipeId > 0) 'sales_tipe_id': salesTipeId,
            'updated_at': DateTime.now().millisecondsSinceEpoch,
          },
          where: 'store_id = ?',
          whereArgs: [storeId],
        );
        return (await _loadCartMetaInTx(txn, storeId))!;
      }
      return existing;
    }

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    await txn.insert(
      'local_cart_meta',
      {
        'store_id': storeId,
        'organisasi_id': organisasiId,
        'sales_tipe_id': salesTipeId,
        'member_id': null,
        'member_nama': '',
        'member_telp': '',
        'member_email': '',
        'member_diskon_grupbp': 0.0,
        'member_active_point': 0,
        'voucher_kode': '',
        'voucher_json': null,
        'redeem_points': 0,
        'ongkir': 0.0,
        'keterangan': '',
        'updated_at': nowMs,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );

    return LocalCartMeta(
      storeId: storeId,
      organisasiId: organisasiId,
      salesTipeId: salesTipeId,
    );
  }

  static Future<LocalCartMeta?> _loadCartMetaInTx(
    DatabaseExecutor db,
    int storeId,
  ) async {
    final rows = await db.query(
      'local_cart_meta',
      where: 'store_id = ?',
      whereArgs: [storeId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return LocalCartMeta.fromRow(rows.first);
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

  static Future<LocalDiscountResult> _recalculateDiscountsInTx(
    Transaction txn, {
    required int storeId,
    required int organisasiId,
    required DateTime now,
  }) async {
    final meta = await _ensureCartMetaInTx(
      txn,
      storeId: storeId,
      organisasiId: organisasiId,
      salesTipeId: 0,
    );

    final itemRows = await txn.query(
      'local_cart_items',
      where: 'store_id = ?',
      whereArgs: [storeId],
      orderBy: 'id ASC',
    );

    final inputs = itemRows
        .map(
          (r) => LocalDiscountLineInput(
            id: (r['id'] as num).toInt(),
            dimProdukId: (r['dim_produk_id'] as num?)?.toInt() ?? 0,
            qty: (r['qty'] as num?)?.toInt() ?? 0,
            hpj: (r['hpj'] as num?)?.toDouble() ?? 0.0,
            subtotal: (r['subtotal'] as num?)?.toDouble() ?? 0.0,
            isFree: ((r['is_free'] as num?)?.toInt() ?? 0) == 1,
            diskonPersen: (r['diskon_persen'] as num?)?.toDouble() ?? 0.0,
            diskonNominal: (r['diskon_nominal'] as num?)?.toDouble() ?? 0.0,
            diskonSource: (r['diskon_source'] ?? 'normal').toString(),
          ),
        )
        .toList();

    final prodIds = inputs
        .where((i) => !i.isFree && i.qty > 0 && i.dimProdukId > 0)
        .map((i) => i.dimProdukId)
        .toSet()
        .toList();

    final promosByProduct = await _loadPromosByProductIds(
      txn,
      storeId: storeId,
      productIds: prodIds,
    );

    final todaySqlDate =
        ClockService.formatWibDateSql(ClockService.toWibDateTime(now));

    final result = LocalDiscountEngine.applyDiscounts(
      items: inputs,
      promosByProductId: promosByProduct,
      memberDiskonPersen: meta.memberDiskonGrupBp,
      voucher: meta.voucherKode.isNotEmpty ? meta.voucherMeta : null,
      todaySqlDate: todaySqlDate,
    );

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    for (final line in result.lines) {
      await txn.update(
        'local_cart_items',
        {
          'diskon_persen': line.diskonPersen,
          'diskon_nominal': line.diskonNominal,
          'subtotal': line.subtotal,
          'diskon_source': line.diskonSource,
          'updated_at': nowMs,
        },
        where: 'id = ?',
        whereArgs: [line.id],
      );
    }

    if (result.voucherRemoved || itemRows.isEmpty) {
      final metaUpdates = <String, Object?>{'updated_at': nowMs};
      if (result.voucherRemoved) {
        metaUpdates['voucher_kode'] = '';
        metaUpdates['voucher_json'] = null;
      }
      if (itemRows.isEmpty) {
        metaUpdates['redeem_points'] = 0;
      }
      await txn.update(
        'local_cart_meta',
        metaUpdates,
        where: 'store_id = ?',
        whereArgs: [storeId],
      );
    }

    return result;
  }

  static Future<Map<String, Object?>?> _findProductBySku(
    DatabaseExecutor db, {
    required int storeId,
    required String sku,
  }) async {
    final cleanSku = sku.trim();
    if (cleanSku.isEmpty) return null;

    final exact = await db.query(
      'local_products',
      where: 'store_id = ? AND kode = ?',
      whereArgs: [storeId, cleanSku],
      limit: 1,
    );
    if (exact.isNotEmpty) return exact.first;

    final ci = await db.query(
      'local_products',
      where: 'store_id = ? AND LOWER(kode) = LOWER(?)',
      whereArgs: [storeId, cleanSku],
      limit: 1,
    );
    return ci.isNotEmpty ? ci.first : null;
  }

  static Future<Map<int, Map<int, double>>> _loadPriceTable(
    DatabaseExecutor db, {
    required int storeId,
    required int salesTipeId,
    List<int>? productIds,
  }) async {
    final whereParts = <String>['store_id = ?'];
    final args = <Object?>[storeId];

    if (salesTipeId > 0) {
      whereParts.add('dim_salestipe_id IN (0, ?)');
      args.add(salesTipeId);
    } else {
      whereParts.add('dim_salestipe_id = 0');
    }

    if (productIds != null && productIds.isNotEmpty) {
      final placeholders = List.filled(productIds.length, '?').join(',');
      whereParts.add('dim_produk_id IN ($placeholders)');
      args.addAll(productIds);
    }

    final rows = await db.query(
      'local_product_prices',
      columns: ['dim_produk_id', 'dim_salestipe_id', 'harga'],
      where: whereParts.join(' AND '),
      whereArgs: args,
    );

    final table = <int, Map<int, double>>{};
    for (final r in rows) {
      final pid = (r['dim_produk_id'] as num?)?.toInt() ?? 0;
      final stId = (r['dim_salestipe_id'] as num?)?.toInt() ?? 0;
      final harga = (r['harga'] as num?)?.toDouble() ?? 0.0;
      if (pid <= 0) continue;
      table.putIfAbsent(pid, () => {})[stId] = harga;
    }
    return table;
  }

  static Future<Map<int, double>> _loadProductBaseHpjMap(
    DatabaseExecutor db, {
    required int storeId,
    required List<int> productIds,
  }) async {
    if (productIds.isEmpty) return {};
    final placeholders = List.filled(productIds.length, '?').join(',');
    final rows = await db.query(
      'local_products',
      columns: ['dim_produk_id', 'hpj'],
      where: 'store_id = ? AND dim_produk_id IN ($placeholders)',
      whereArgs: [storeId, ...productIds],
    );
    return {
      for (final r in rows)
        (r['dim_produk_id'] as num).toInt():
            (r['hpj'] as num?)?.toDouble() ?? 0.0,
    };
  }

  static Future<Map<int, LocalAddonOption>> _loadValidAddonsMap(
    DatabaseExecutor db, {
    required int storeId,
    required int productId,
  }) async {
    final rows = await db.query(
      'local_package_addons',
      where: 'store_id = ? AND dim_produk_id = ?',
      whereArgs: [storeId, productId],
      orderBy: 'grup ASC, m_package_addon_id ASC',
    );
    final map = <int, LocalAddonOption>{};
    for (final r in rows) {
      final opt = LocalAddonOption.fromRow(r);
      if (opt.addonId > 0) {
        map[opt.addonId] = opt;
      }
    }
    return map;
  }

  static Future<Map<int, List<LocalPromoRule>>> _loadPromosByProductIds(
    DatabaseExecutor db, {
    required int storeId,
    required List<int> productIds,
  }) async {
    if (productIds.isEmpty) return {};
    final placeholders = List.filled(productIds.length, '?').join(',');
    final rows = await db.rawQuery(
      '''
      SELECT pi.dim_produk_id, p.tr_promo_id, p.nmpromo,
             p.tgl_awal, p.tgl_akhir, p.diskon_persen, p.diskon_nominal
      FROM local_promo_items pi
      INNER JOIN local_promos p
        ON p.store_id = pi.store_id AND p.tr_promo_id = pi.tr_promo_id
      WHERE pi.store_id = ?
        AND pi.dim_produk_id IN ($placeholders)
      ORDER BY p.tr_promo_id ASC
      ''',
      [storeId, ...productIds],
    );

    final out = <int, List<LocalPromoRule>>{};
    for (final r in rows) {
      final pid = (r['dim_produk_id'] as num?)?.toInt() ?? 0;
      if (pid <= 0) continue;
      out.putIfAbsent(pid, () => []).add(LocalPromoRule.fromRow(r));
    }
    return out;
  }

  static Future<LocalLoyaltyConfig> _loadStoreLoyaltyConfig(
    DatabaseExecutor db,
    int storeId,
  ) async {
    final rows = await db.query(
      'local_store_config',
      columns: ['loyalty_config_json'],
      where: 'store_id = ?',
      whereArgs: [storeId],
      limit: 1,
    );
    if (rows.isEmpty) return const LocalLoyaltyConfig();
    return _parseLoyaltyConfigJson(
      rows.first['loyalty_config_json']?.toString(),
    );
  }

  static LocalLoyaltyConfig _parseLoyaltyConfigJson(String? raw) {
    if (raw == null || raw.trim().isEmpty) {
      return const LocalLoyaltyConfig();
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return LocalLoyaltyConfig.fromMap(Map<String, dynamic>.from(decoded));
      }
    } catch (_) {}
    return const LocalLoyaltyConfig();
  }
}
