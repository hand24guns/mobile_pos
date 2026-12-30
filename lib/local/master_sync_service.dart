import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import '../services/api_service.dart';
import '../services/session_service.dart';
import '../utils/product_image_cache.dart';
import '../utils/url_security.dart';
import 'clock_service.dart';
import 'local_database.dart';

class SnapshotAgeStatus {
  final int? syncedAtMs;
  final Duration? age;
  final Duration ttl;
  final bool isMissing;
  final bool isStale;
  final bool isAging;
  final String humanAgeLabel;
  final String warningMessage;

  const SnapshotAgeStatus({
    required this.syncedAtMs,
    required this.age,
    required this.ttl,
    required this.isMissing,
    required this.isStale,
    required this.isAging,
    required this.humanAgeLabel,
    required this.warningMessage,
  });
}

class MasterSyncResult {
  final bool success;
  final bool unsupportedByServer;
  final bool skippedBecauseFresh;
  final String? snapshotHash;
  final int syncedAtMs;
  final int productCount;
  final int priceCount;
  final int memberCount;
  final int promoCount;
  final String? logoLocalPath;
  final String? message;

  const MasterSyncResult({
    required this.success,
    this.unsupportedByServer = false,
    this.skippedBecauseFresh = false,
    this.snapshotHash,
    this.syncedAtMs = 0,
    this.productCount = 0,
    this.priceCount = 0,
    this.memberCount = 0,
    this.promoCount = 0,
    this.logoLocalPath,
    this.message,
  });
}

/// Sinkronisasi master snapshot offline (`getOfflineSnapshot`) ke SQLite secara
/// atomik, pre-download logo toko ke `<appDocs>/logos/`, dan pre-warm batch
/// gambar produk via `productImageCacheManager`.
class MasterSyncService {
  MasterSyncService._();

  static const int defaultMemberPageLimit = 1000;
  static const int maxMemberPages = 50;
  static const int maxPrewarmImages = 200;
  static const int prewarmBatchConcurrency = 4;

  /// F1: TTL snapshot master lokal default (24 jam). Melewati TTL menampilkan
  /// penanda umur untuk kasir & memaksa refresh saat online tanpa mengunci
  /// transaksi offline pada outlet yang jarang online.
  static const Duration defaultSnapshotTtl = Duration(hours: 24);
  static const Duration warningSnapshotAge = Duration(hours: 12);

  static final Map<int, Future<MasterSyncResult>> _inFlightByStore = {};

  /// F1 + F3-6: Evaluasi umur snapshot master lokal untuk [storeId]
  /// (di-scope per [organisasiId] bila diberikan) terhadap [ttl].
  static Future<SnapshotAgeStatus> getSnapshotAgeStatus(
    int storeId, {
    int? organisasiId,
    Duration ttl = defaultSnapshotTtl,
    Duration warningThreshold = warningSnapshotAge,
    DateTime? now,
  }) async {
    final syncedAtMs = await getLastSnapshotAt(
      storeId,
      organisasiId: organisasiId,
    );
    if (syncedAtMs == null || syncedAtMs <= 0) {
      return SnapshotAgeStatus(
        syncedAtMs: null,
        age: null,
        ttl: ttl,
        isMissing: true,
        isStale: true,
        isAging: true,
        humanAgeLabel: 'Belum tersinkron',
        warningMessage:
            'Master data lokal belum tersedia. Hubungkan internet untuk mengunduh katalog.',
      );
    }

    final nowMs = (now ?? DateTime.now()).millisecondsSinceEpoch;
    final diffMs = (nowMs - syncedAtMs).clamp(0, 1 << 62);
    final age = Duration(milliseconds: diffMs);
    final isStale = age >= ttl;
    final isAging = !isStale && age >= warningThreshold;

    String label;
    if (age.inMinutes < 1) {
      label = 'Baru saja';
    } else if (age.inHours < 1) {
      label = '${age.inMinutes} mnt lalu';
    } else if (age.inHours < 48) {
      label = '${age.inHours} jam lalu';
    } else {
      label = '${age.inDays} hari lalu';
    }

    String msg = '';
    if (isStale) {
      msg =
          'Katalog master lokal sudah berusia $label (melewati batas ${ttl.inHours} jam). Hubungkan internet & refresh agar harga/promo terbaru.';
    } else if (isAging) {
      msg =
          'Katalog master lokal terakhir diperbarui $label. Disarankan refresh saat online.';
    }

    return SnapshotAgeStatus(
      syncedAtMs: syncedAtMs,
      age: age,
      ttl: ttl,
      isMissing: false,
      isStale: isStale,
      isAging: isAging,
      humanAgeLabel: label,
      warningMessage: msg,
    );
  }

  /// Hitung jumlah produk lokal tersimpan untuk [storeId] (F1 + F3-6 org-scoped).
  static Future<int> getLocalProductCount(
    int storeId, {
    int? organisasiId,
  }) async {
    try {
      final db = await LocalDatabase.instance.ensureInitialized();
      if (db == null) return 0;
      if (organisasiId != null && organisasiId > 0) {
        final cfg = await getLocalStoreConfig(
          storeId,
          organisasiId: organisasiId,
        );
        if (cfg == null) return 0;
      }
      final rows = await db.rawQuery(
        'SELECT COUNT(*) AS cnt FROM local_products WHERE store_id = ?',
        [storeId],
      );
      return (rows.first['cnt'] as num?)?.toInt() ?? 0;
    } catch (_) {
      return 0;
    }
  }

  /// F2: Bersihkan cache member lokal (dipanggil saat logout / purge TTL).
  static Future<void> clearLocalMemberCache({int? organisasiId}) async {
    try {
      final db = await LocalDatabase.instance.ensureInitialized();
      if (db == null) return;
      if (organisasiId != null && organisasiId > 0) {
        await db.delete(
          'local_members',
          where: 'organisasi_id = ?',
          whereArgs: [organisasiId],
        );
      } else {
        await db.delete('local_members');
      }
    } catch (_) {}
  }

  /// Fetch `getOfflineSnapshot` (termasuk seluruh halaman member), replace
  /// atomik dalam 1 SQLite transaction, cache logo toko, dan pre-warm gambar.
  ///
  /// Bila [minInterval] diisi dan snapshot untuk [storeId] masih lebih baru
  /// dari interval tsb, sync dilewati (`skippedBecauseFresh: true`).
  static Future<MasterSyncResult> syncSnapshot({
    required int storeId,
    required int organisasiId,
    bool prewarmImages = true,
    Duration? minInterval,
    Dio? dioOverride,
    String? deviceTokenOverride,
    String? baseUrlOverride,
    BaseCacheManager? imageCacheOverride,
    Future<String?> Function(String logoFileName, String logoUrl)?
        logoDownloaderOverride,
    int? maxMemberPagesOverride,
  }) async {
    if (storeId <= 0) {
      return const MasterSyncResult(
        success: false,
        message: 'store_id tidak valid',
      );
    }

    // Jika ada sync untuk storeId sama yang sedang berjalan, tunggu hasilnya
    final existingFuture = _inFlightByStore[storeId];
    if (existingFuture != null) {
      return existingFuture;
    }

    final future = _runSyncSnapshot(
      storeId: storeId,
      organisasiId: organisasiId,
      prewarmImages: prewarmImages,
      minInterval: minInterval,
      dioOverride: dioOverride,
      deviceTokenOverride: deviceTokenOverride,
      baseUrlOverride: baseUrlOverride,
      imageCacheOverride: imageCacheOverride,
      logoDownloaderOverride: logoDownloaderOverride,
      maxMemberPagesOverride: maxMemberPagesOverride,
    );

    _inFlightByStore[storeId] = future;
    try {
      return await future;
    } finally {
      if (identical(_inFlightByStore[storeId], future)) {
        _inFlightByStore.remove(storeId);
      }
    }
  }

  static Future<MasterSyncResult> _runSyncSnapshot({
    required int storeId,
    required int organisasiId,
    required bool prewarmImages,
    Duration? minInterval,
    Dio? dioOverride,
    String? deviceTokenOverride,
    String? baseUrlOverride,
    BaseCacheManager? imageCacheOverride,
    Future<String?> Function(String logoFileName, String logoUrl)?
        logoDownloaderOverride,
    int? maxMemberPagesOverride,
  }) async {
    final db = await LocalDatabase.instance.ensureInitialized();
    if (db == null) {
      return const MasterSyncResult(
        success: false,
        message: 'SQLite lokal tidak tersedia',
      );
    }

    if (minInterval != null) {
      final lastSyncedAt = await getLastSnapshotAt(
        storeId,
        organisasiId: organisasiId > 0 ? organisasiId : null,
      );
      if (lastSyncedAt != null && lastSyncedAt > 0) {
        final ageMs = DateTime.now().millisecondsSinceEpoch - lastSyncedAt;
        // F1: Jika umur snapshot sudah melewati TTL (default 24 jam), paksa refresh
        // walaupun minInterval diberikan.
        final isPastTtl = ageMs >= defaultSnapshotTtl.inMilliseconds;
        if (!isPastTtl && ageMs >= 0 && ageMs < minInterval.inMilliseconds) {
          return MasterSyncResult(
            success: true,
            skippedBecauseFresh: true,
            syncedAtMs: lastSyncedAt,
          );
        }
      }
    }

    final scopedUrl = (baseUrlOverride ?? ApiService.baseUrl).trim();
    final deviceToken =
        (deviceTokenOverride ?? await _safeGetDeviceToken()).trim();
    final dio = dioOverride ?? ApiService.getDio(autoLogoutOn401: false);

    // ── 1. Fetch halaman 1 (seluruh master + member halaman 1) ──
    Map<String, dynamic> page1;
    try {
      final response = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'getOfflineSnapshot',
          'store_id': storeId.toString(),
          if (organisasiId > 0) 'organisasi_id': organisasiId.toString(),
          'member_page': '1',
          'member_limit': defaultMemberPageLimit.toString(),
          if (deviceToken.isNotEmpty) 'device_token': deviceToken,
        }),
        options: Options(receiveTimeout: const Duration(seconds: 30)),
      );

      final parsed = _parseResponseMap(response.data);
      if (parsed == null) {
        return const MasterSyncResult(
          success: false,
          unsupportedByServer: true,
          message: 'Format respons getOfflineSnapshot tidak dikenali',
        );
      }
      page1 = parsed;
    } on DioException catch (e) {
      final status = e.response?.statusCode;
      if (status == 404 || status == 405) {
        return const MasterSyncResult(
          success: false,
          unsupportedByServer: true,
          message: 'Server belum mendukung getOfflineSnapshot',
        );
      }
      final errMap = _parseResponseMap(e.response?.data);
      if (errMap != null && _isUnsupportedActionResponse(errMap)) {
        return const MasterSyncResult(
          success: false,
          unsupportedByServer: true,
          message: 'Server versi lama belum mendukung getOfflineSnapshot',
        );
      }
      return MasterSyncResult(
        success: false,
        message: e.message ?? 'Gagal mengambil snapshot master dari server',
      );
    } catch (e) {
      return MasterSyncResult(
        success: false,
        message: 'Gagal mengambil snapshot master: $e',
      );
    }

    if (_isUnsupportedActionResponse(page1)) {
      return const MasterSyncResult(
        success: false,
        unsupportedByServer: true,
        message: 'Server belum mendukung getOfflineSnapshot',
      );
    }

    if (page1['success'] != true || page1['store'] is! Map) {
      return MasterSyncResult(
        success: false,
        message: (page1['message'] ?? 'Snapshot master tidak valid').toString(),
      );
    }

    // F1 + F2-5 + F3-6: Hitung katalog produk lokal yang sudah ada (di-scope per org)
    final existingLocalProducts = await getLocalProductCount(
      storeId,
      organisasiId: organisasiId > 0 ? organisasiId : null,
    );

    // F2-5 + F1: Validasi skema, snapshot_hash, & empty-catalog guard SEBELUM replace SQLite
    final schemaError = validateSnapshotPage1(
      page1: page1,
      expectedStoreId: storeId,
      expectedOrganisasiId: organisasiId,
      existingLocalProductCount: existingLocalProducts,
    );
    if (schemaError != null) {
      return MasterSyncResult(
        success: false,
        message: schemaError,
      );
    }

    final snapshotHash = (page1['snapshot_hash'] ?? '').toString().trim();

    // Sinkronkan waktu server dari snapshot
    await ClockService.instance.syncFromServer(
      serverTimeMs: _parseNullableInt(page1['server_time_ms']),
      serverTimeIso: page1['server_time']?.toString(),
    );

    final storeMap = Map<String, dynamic>.from(page1['store'] as Map);
    final effectiveOrgId = _parseInt(storeMap['organisasi_id'], organisasiId);
    final channels = _asMapList(page1['channels']);
    final caraBayar = _asMapList(page1['cara_bayar']);
    final categories = _asMapList(page1['categories']);
    final products = _asMapList(page1['products']);
    final productPrices = _asMapList(page1['product_prices']);
    final packageIsian = _asMapList(page1['package_isian']);
    final packageAddons = _asMapList(page1['package_addons']);
    final promos = _asMapList(page1['promos']);
    final promoItems = _asMapList(page1['promo_items']);
    final kemasanMapping = _asMapList(page1['kemasan_mapping']);
    final kemasanOptions = _asMapList(page1['kemasan_options']);
    final allMembers = <Map<String, dynamic>>[
      ..._asMapList(page1['members']),
    ];

    // ── 2. Fetch halaman member ke-2 dst jika has_more == true ──
    final effectiveMaxPages =
        (maxMemberPagesOverride != null && maxMemberPagesOverride > 0)
            ? maxMemberPagesOverride
            : maxMemberPages;
    var pagination = page1['member_pagination'] is Map
        ? Map<String, dynamic>.from(page1['member_pagination'] as Map)
        : <String, dynamic>{};
    var hasMore = _parseBool(pagination['has_more']);
    var currentPage = _parseInt(pagination['page'], 1);

    while (hasMore && currentPage < effectiveMaxPages) {
      final nextPage = currentPage + 1;
      try {
        final nextResp = await dio.post(
          '/penjualan.php',
          data: FormData.fromMap({
            'action': 'getOfflineSnapshot',
            'store_id': storeId.toString(),
            if (effectiveOrgId > 0)
              'organisasi_id': effectiveOrgId.toString(),
            'member_page': nextPage.toString(),
            'member_limit': defaultMemberPageLimit.toString(),
            if (deviceToken.isNotEmpty) 'device_token': deviceToken,
          }),
          options: Options(receiveTimeout: const Duration(seconds: 30)),
        );
        final nextData = _parseResponseMap(nextResp.data);
        if (nextData == null || nextData['success'] != true) {
          return MasterSyncResult(
            success: false,
            message:
                'Gagal memuat halaman member ke-$nextPage saat sync snapshot',
          );
        }
        if (nextData['members'] is! List) {
          return MasterSyncResult(
            success: false,
            message:
                'Skema halaman member ke-$nextPage tidak valid; replace SQLite dibatalkan',
          );
        }
        // Cek konsistensi snapshot_hash bila server mengirimnya pada halaman lanjutan
        final nextHash = (nextData['snapshot_hash'] ?? '').toString().trim();
        if (nextHash.isNotEmpty && nextHash != snapshotHash) {
          return const MasterSyncResult(
            success: false,
            message:
                'Hash snapshot berubah di tengah pagination member; replace SQLite dibatalkan',
          );
        }
        allMembers.addAll(_asMapList(nextData['members']));
        pagination = nextData['member_pagination'] is Map
            ? Map<String, dynamic>.from(nextData['member_pagination'] as Map)
            : <String, dynamic>{};
        hasMore = _parseBool(pagination['has_more']);
        currentPage = nextPage;
      } catch (e) {
        return MasterSyncResult(
          success: false,
          message: 'Gagal memuat halaman member ke-$nextPage: $e',
        );
      }
    }

    // F2-5: Gagalkan replace SQLite jika pagination member terpotong maxMemberPages
    // atau jumlah member / expected_counts tidak cocok.
    final completenessError = validateSnapshotCompleteness(
      page1: page1,
      finalPagination: pagination,
      hasMoreAfterLoop: hasMore,
      currentPage: currentPage,
      maxPagesLimit: effectiveMaxPages,
      channels: channels,
      caraBayar: caraBayar,
      products: products,
      productPrices: productPrices,
      allMembers: allMembers,
    );
    if (completenessError != null) {
      return MasterSyncResult(
        success: false,
        message: completenessError,
      );
    }

    // ── 3. Pre-download logo toko ke <appDocs>/logos/<logo_file_name> ──
    final logoFileName = (storeMap['logo_file_name'] ?? '').toString().trim();
    final logoUrl = (storeMap['logo_url'] ?? '').toString().trim();
    String? logoLocalPath;
    if (logoFileName.isNotEmpty && logoUrl.isNotEmpty) {
      try {
        if (logoDownloaderOverride != null) {
          logoLocalPath = await logoDownloaderOverride(logoFileName, logoUrl);
        } else {
          logoLocalPath = await _preDownloadLogo(
            logoFileName: logoFileName,
            logoUrl: logoUrl,
          );
        }
      } catch (e) {
        debugPrint('[MasterSyncService] Pre-download logo dilewati: $e');
      }
    }

    // ── 4. Replace atomik seluruh data master dalam 1 SQLite transaction ──
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final loyaltyConfigJson = storeMap['loyalty_config'] is Map
        ? jsonEncode(storeMap['loyalty_config'])
        : null;

    try {
      await db.transaction((txn) async {
        final batch = txn.batch();

        // Store summary & config
        batch.insert(
          'local_stores',
          {
            'store_id': storeId,
            'organisasi_id': effectiveOrgId,
            'kode': (storeMap['kode'] ?? storeId.toString()).toString(),
            'nama': (storeMap['nama'] ?? '').toString(),
            'dim_zona_id': _parseNullableInt(storeMap['dim_zona_id']),
            'zona_kode': (storeMap['zona_kode'] ?? '').toString(),
            'zona_nama': (storeMap['zona_nama'] ?? '').toString(),
            'updated_at': nowMs,
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );

        batch.insert(
          'local_store_config',
          {
            'store_id': storeId,
            'organisasi_id': effectiveOrgId,
            'kode': (storeMap['kode'] ?? storeId.toString()).toString(),
            'nama': (storeMap['nama'] ?? '').toString(),
            'alamat': (storeMap['alamat'] ?? '').toString(),
            'telp': (storeMap['telp'] ?? '').toString(),
            'npwp': (storeMap['npwp'] ?? '').toString(),
            'invoice_note': (storeMap['invoice_note'] ?? '').toString(),
            'tax': _parseDouble(storeMap['tax']),
            'wa': _parseInt(storeMap['wa'], 0),
            'wa_disconnected': _parseInt(storeMap['wa_disconnected'], 0),
            'logo_file_name': logoFileName,
            'logo_url': logoUrl.isEmpty ? null : logoUrl,
            'logo_local_path': logoLocalPath,
            'is_fnb': _parseInt(storeMap['is_fnb'], 0),
            'business_type':
                (storeMap['business_type'] ?? 'retail').toString(),
            'use_kitchen_print': _parseInt(storeMap['use_kitchen_print'], 0),
            'dim_zona_id': _parseNullableInt(storeMap['dim_zona_id']),
            'zona_kode': (storeMap['zona_kode'] ?? '').toString(),
            'zona_nama': (storeMap['zona_nama'] ?? '').toString(),
            'is_point': _parseInt(storeMap['is_point'], 0),
            'loyalty_config_json': loyaltyConfigJson,
            'snapshot_hash': snapshotHash.isEmpty ? null : snapshotHash,
            'synced_at': nowMs,
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );

        // Channels
        batch.delete(
          'local_channels',
          where: 'store_id = ?',
          whereArgs: [storeId],
        );
        for (final ch in channels) {
          final id = _parseInt(ch['dim_salestipe_id'], 0);
          if (id <= 0) continue;
          batch.insert(
            'local_channels',
            {
              'store_id': storeId,
              'dim_salestipe_id': id,
              'organisasi_id': effectiveOrgId,
              'nama': (ch['nama'] ?? '').toString(),
              'is_default': _parseInt(ch['is_default'], 0),
            },
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }

        // Cara Bayar
        batch.delete(
          'local_cara_bayar',
          where: 'store_id = ?',
          whereArgs: [storeId],
        );
        for (final cb in caraBayar) {
          final id = _parseInt(cb['dim_carabayar_id'], 0);
          if (id <= 0) continue;
          final rawIsCash = cb['is_cash'];
          final int isCashVal;
          if (rawIsCash == null) {
            isCashVal = -1;
          } else {
            isCashVal = _parseBool(rawIsCash) ? 1 : 0;
          }
          batch.insert(
            'local_cara_bayar',
            {
              'store_id': storeId,
              'dim_carabayar_id': id,
              'organisasi_id': effectiveOrgId,
              'nama': (cb['nama'] ?? '').toString(),
              'is_cash': isCashVal,
            },
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }

        // Categories
        batch.delete(
          'local_categories',
          where: 'store_id = ?',
          whereArgs: [storeId],
        );
        for (final cat in categories) {
          final id = _parseInt(cat['dim_jnsproduk_id'], 0);
          if (id <= 0) continue;
          batch.insert(
            'local_categories',
            {
              'store_id': storeId,
              'dim_jnsproduk_id': id,
              'kode': (cat['kode'] ?? '').toString(),
              'nama': (cat['nama'] ?? '').toString(),
            },
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }

        // Products
        batch.delete(
          'local_products',
          where: 'store_id = ?',
          whereArgs: [storeId],
        );
        for (final prod in products) {
          final id = _parseInt(prod['dim_produk_id'], 0);
          if (id <= 0) continue;
          final imgUrl = (prod['image_url'] ?? '').toString().trim();
          batch.insert(
            'local_products',
            {
              'store_id': storeId,
              'dim_produk_id': id,
              'kode': (prod['kode'] ?? '').toString(),
              'nama': (prod['nama'] ?? '').toString(),
              'dim_jnsproduk_id': _parseInt(prod['dim_jnsproduk_id'], 0),
              'image': (prod['image'] ?? '').toString(),
              'image_url': imgUrl.isEmpty ? null : imgUrl,
              'is_package': _parseInt(prod['is_package'], 0),
              'is_gift': _parseInt(prod['is_gift'], 0),
              'isinventory': _parseInt(prod['isinventory'], 1),
              'hpj': _parseDouble(prod['hpj']),
            },
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }

        // Pre-resolved Product Prices
        batch.delete(
          'local_product_prices',
          where: 'store_id = ?',
          whereArgs: [storeId],
        );
        for (final pr in productPrices) {
          final pid = _parseInt(pr['dim_produk_id'], 0);
          if (pid <= 0) continue;
          batch.insert(
            'local_product_prices',
            {
              'store_id': storeId,
              'dim_produk_id': pid,
              'dim_salestipe_id': _parseInt(pr['dim_salestipe_id'], 0),
              'harga': _parseDouble(pr['harga']),
            },
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }

        // Package Isian
        batch.delete(
          'local_package_isian',
          where: 'store_id = ?',
          whereArgs: [storeId],
        );
        for (final isi in packageIsian) {
          final pid = _parseInt(isi['dim_produk_id'], 0);
          final isiId = _parseInt(isi['m_package_isian_id'], 0);
          if (pid <= 0 || isiId <= 0) continue;
          batch.insert(
            'local_package_isian',
            {
              'store_id': storeId,
              'dim_produk_id': pid,
              'm_package_isian_id': isiId,
              'nama': (isi['nama'] ?? '').toString(),
            },
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }

        // Package Addons (pre-resolved 3-step harga)
        batch.delete(
          'local_package_addons',
          where: 'store_id = ?',
          whereArgs: [storeId],
        );
        for (final ad in packageAddons) {
          final pid = _parseInt(ad['dim_produk_id'], 0);
          final adId = _parseInt(ad['m_package_addon_id'], 0);
          if (pid <= 0 || adId <= 0) continue;
          batch.insert(
            'local_package_addons',
            {
              'store_id': storeId,
              'dim_produk_id': pid,
              'm_package_addon_id': adId,
              'nama': (ad['nama'] ?? '').toString(),
              'harga_tambah': _parseDouble(ad['harga_tambah']),
              'grup': (ad['grup'] ?? 'extra').toString(),
              'grup_label': (ad['grup_label'] ?? 'Extra').toString(),
              'tipe_pilihan': (ad['tipe_pilihan'] ?? 'multiple').toString(),
            },
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }

        // Promos & Promo Items
        batch.delete(
          'local_promos',
          where: 'store_id = ?',
          whereArgs: [storeId],
        );
        for (final pr in promos) {
          final prId = _parseInt(pr['tr_promo_id'], 0);
          if (prId <= 0) continue;
          final pct = _parseDouble(pr['diskon_persen']);
          final nom = _parseDouble(pr['diskon_nominal']);
          final rawTipe = (pr['tipe_promo'] ?? '').toString().trim().toLowerCase();
          final tipePromo = rawTipe.isNotEmpty
              ? rawTipe
              : (nom > 0 && pct <= 0 ? 'nominal' : 'percentage');
          batch.insert(
            'local_promos',
            {
              'store_id': storeId,
              'tr_promo_id': prId,
              'nmpromo': (pr['nmpromo'] ?? '').toString(),
              'tipe_promo': tipePromo,
              'tgl_awal': (pr['tgl_awal'] ?? '').toString(),
              'tgl_akhir': (pr['tgl_akhir'] ?? '').toString(),
              'diskon_persen': pct,
              'diskon_nominal': nom,
            },
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }

        batch.delete(
          'local_promo_items',
          where: 'store_id = ?',
          whereArgs: [storeId],
        );
        for (final pi in promoItems) {
          final prId = _parseInt(pi['tr_promo_id'], 0);
          final pid = _parseInt(pi['dim_produk_id'], 0);
          if (prId <= 0 || pid <= 0) continue;
          final rawHargaFix = pi['harga_fix'];
          final hargaFix =
              rawHargaFix == null ? null : _parseDouble(rawHargaFix);
          batch.insert(
            'local_promo_items',
            {
              'store_id': storeId,
              'tr_promo_id': prId,
              'dim_produk_id': pid,
              'harga_fix': hargaFix,
            },
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }

        // Kemasan Mapping & Options
        batch.delete(
          'local_kemasan_mapping',
          where: 'store_id = ?',
          whereArgs: [storeId],
        );
        for (final km in kemasanMapping) {
          final pid = _parseInt(km['dim_produk_id'], 0);
          final boxId = _parseInt(km['kemasan_produk_id'], 0);
          if (pid <= 0 || boxId <= 0) continue;
          batch.insert(
            'local_kemasan_mapping',
            {
              'store_id': storeId,
              'dim_produk_id': pid,
              'kemasan_produk_id': boxId,
              'qty': _parseDouble(km['qty']),
            },
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }

        batch.delete(
          'local_kemasan_options',
          where: 'store_id = ?',
          whereArgs: [storeId],
        );
        for (final ko in kemasanOptions) {
          final boxId = _parseInt(ko['id'] ?? ko['kemasan_produk_id'], 0);
          if (boxId <= 0) continue;
          batch.insert(
            'local_kemasan_options',
            {
              'store_id': storeId,
              'kemasan_produk_id': boxId,
              'kode': (ko['kode'] ?? '').toString(),
              'nama': (ko['nama'] ?? '').toString(),
              'isactive': _parseInt(ko['isactive'], 1),
              'stok': _parseInt(ko['stok'], 0),
            },
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }

        // Members (scoped per organisasi_id — F2: hanya simpan PII termasking, nol plaintext)
        if (effectiveOrgId > 0) {
          batch.delete(
            'local_members',
            where: 'organisasi_id = ?',
            whereArgs: [effectiveOrgId],
          );
          for (final m in allMembers) {
            final bpId = _parseInt(m['dim_bp_id'], 0);
            if (bpId <= 0) continue;
            final rawTelp =
                (m['telp_masked'] ?? m['telp'] ?? '').toString().trim();
            final rawEmail = (m['email'] ?? '').toString().trim();
            final rawEmailMasked = (m['email_masked'] ?? '').toString().trim();
            final maskedTelp = LocalDatabase.maskPhone(rawTelp);
            final maskedEmail = rawEmailMasked.isNotEmpty
                ? rawEmailMasked
                : LocalDatabase.maskEmail(rawEmail);
            final rawLast4 = (m['telp_last4'] ?? '').toString().trim();
            final last4 = rawLast4.isNotEmpty
                ? rawLast4
                : LocalDatabase.extractPhoneLast4(
                    (m['telp'] ?? '').toString(),
                  );
            final hasEmail = _parseBool(m['has_email']) ||
                rawEmail.isNotEmpty ||
                maskedEmail.isNotEmpty;
            final hasTelp = _parseBool(m['has_telp']) ||
                rawTelp.isNotEmpty ||
                maskedTelp.isNotEmpty;

            batch.insert(
              'local_members',
              {
                'organisasi_id': effectiveOrgId,
                'dim_bp_id': bpId,
                'kode': (m['kode'] ?? '').toString(),
                'nama': (m['nama'] ?? '').toString(),
                'telp': maskedTelp,
                'email': '', // F2: Dilarang simpan email mentah di SQLite
                'email_masked': maskedEmail,
                'has_email': hasEmail ? 1 : 0,
                'has_telp': hasTelp ? 1 : 0,
                'telp_last4': last4,
                'diskon_grupbp': _parseDouble(m['diskon_grupbp']),
                'active_point': _parseInt(m['active_point'], 0),
                'synced_at': nowMs,
              },
              conflictAlgorithm: ConflictAlgorithm.replace,
            );
          }
        }

        // Catat timestamp & hash snapshot pada local_device_config (jika ada)
        batch.update(
          'local_device_config',
          {
            'last_snapshot_at': nowMs,
            'snapshot_hash': snapshotHash.isEmpty ? null : snapshotHash,
          },
          where: 'base_url = ? AND store_id = ?',
          whereArgs: [scopedUrl, storeId],
        );

        await batch.commit(noResult: true);
      });
    } catch (e) {
      debugPrint('[MasterSyncService] Gagal simpan snapshot ke SQLite: $e');
      return MasterSyncResult(
        success: false,
        message: 'Gagal menyimpan snapshot lokal: $e',
      );
    }

    // ── 5. Pre-warm batch gambar produk (background fire-and-forget) ──
    if (prewarmImages) {
      final imageUrls = <String>[];
      final seen = <String>{};
      for (final prod in products) {
        final safeUrl = UrlSecurity.sanitizeMediaUrl(
          (prod['image_url'] ?? '').toString(),
        );
        if (safeUrl != null && seen.add(safeUrl)) {
          imageUrls.add(safeUrl);
          if (imageUrls.length >= maxPrewarmImages) break;
        }
      }
      if (imageUrls.isNotEmpty) {
        unawaited(
          prewarmProductImages(
            imageUrls,
            cacheManager: imageCacheOverride ?? productImageCacheManager,
          ),
        );
      }
    }

    return MasterSyncResult(
      success: true,
      snapshotHash: snapshotHash.isEmpty ? null : snapshotHash,
      syncedAtMs: nowMs,
      productCount: products.length,
      priceCount: productPrices.length,
      memberCount: allMembers.length,
      promoCount: promos.length,
      logoLocalPath: logoLocalPath,
    );
  }

  /// Pre-download logo organisasi ke `<appDocs>/logos/<logoFileName>`
  /// (jalur file identik dengan `PrinterHelper._getLogoImage()`).
  /// F3-4: Hanya izinkan URL media dari host resmi (`UrlSecurity.validateMediaUri`)
  /// dan nama file lokal bebas path traversal (`UrlSecurity.sanitizeSafeFileName`).
  static Future<String?> _preDownloadLogo({
    required String logoFileName,
    required String logoUrl,
  }) async {
    final safeName = UrlSecurity.sanitizeSafeFileName(p.basename(logoFileName));
    if (safeName == null) return null;

    final safeUri = UrlSecurity.validateMediaUri(logoUrl);
    if (safeUri == null) return null;

    final dir = await getApplicationDocumentsDirectory();
    final localPath = '${dir.path}/logos/$safeName';
    final localFile = File(localPath);

    if (await localFile.exists() && await localFile.length() > 0) {
      return localPath;
    }

    final response = await http
        .get(safeUri)
        .timeout(const Duration(seconds: 8));
    if (response.statusCode != 200 ||
        response.bodyBytes.isEmpty ||
        response.bodyBytes.length > UrlSecurity.maxLogoDownloadBytes) {
      return null;
    }

    await localFile.parent.create(recursive: true);
    await localFile.writeAsBytes(response.bodyBytes, flush: true);
    return localPath;
  }

  /// Pre-warm gambar produk ke `productImageCacheManager` secara paralel
  /// terkontrol (maks [prewarmBatchConcurrency] sekaligus) agar tidak
  /// membebani bandwidth atau UI thread.
  static Future<int> prewarmProductImages(
    List<String> urls, {
    BaseCacheManager? cacheManager,
  }) async {
    final manager = cacheManager ?? productImageCacheManager;
    final safeUrls = urls
        .map((u) => UrlSecurity.sanitizeMediaUrl(u))
        .whereType<String>()
        .toList();
    int warmed = 0;

    for (var i = 0; i < safeUrls.length; i += prewarmBatchConcurrency) {
      final chunk = safeUrls.sublist(
        i,
        (i + prewarmBatchConcurrency).clamp(0, safeUrls.length),
      );
      await Future.wait(
        chunk.map((url) async {
          try {
            final existing = await manager.getFileFromCache(url);
            if (existing != null) {
              return;
            }
            await manager
                .downloadFile(url)
                .timeout(const Duration(seconds: 10));
            warmed++;
          } catch (_) {
            // Abaikan error per gambar agar batch lanjut mulus
          }
        }),
      );
    }

    return warmed;
  }

  /// Cek apakah snapshot master untuk [storeId] (dan opsional [organisasiId])
  /// sudah tersedia di SQLite lokal.
  static Future<bool> hasLocalSnapshot(
    int storeId, {
    int? organisasiId,
  }) async {
    final ts = await getLastSnapshotAt(storeId, organisasiId: organisasiId);
    return ts != null && ts > 0;
  }

  /// Ambil timestamp `synced_at` (epoch ms) terakhir untuk [storeId]
  /// (F3-6: di-scope per organisasi bila [organisasiId] diberikan).
  static Future<int?> getLastSnapshotAt(
    int storeId, {
    int? organisasiId,
  }) async {
    try {
      final db = await LocalDatabase.instance.ensureInitialized();
      if (db == null) return null;
      final useOrg = organisasiId != null && organisasiId > 0;
      final rows = await db.query(
        'local_store_config',
        columns: ['synced_at'],
        where: useOrg ? 'store_id = ? AND organisasi_id = ?' : 'store_id = ?',
        whereArgs: useOrg ? [storeId, organisasiId] : [storeId],
        limit: 1,
      );
      if (rows.isEmpty) return null;
      return (rows.first['synced_at'] as num?)?.toInt();
    } catch (_) {
      return null;
    }
  }

  /// Upsert 1 member baru ke `local_members` setelah dibuat online
  /// agar langsung tersedia di pencarian offline (F2: selalu termasking).
  static Future<void> upsertLocalMember({
    required int organisasiId,
    required int dimBpId,
    String kode = '',
    required String nama,
    String telp = '',
    String email = '',
    double diskonGrupBp = 0,
    int activePoint = 0,
  }) async {
    if (organisasiId <= 0 || dimBpId <= 0) return;
    try {
      final db = await LocalDatabase.instance.ensureInitialized();
      if (db == null) return;
      final cleanTelp = telp.trim();
      final cleanEmail = email.trim();
      await db.insert(
        'local_members',
        {
          'organisasi_id': organisasiId,
          'dim_bp_id': dimBpId,
          'kode': kode,
          'nama': nama,
          'telp': LocalDatabase.maskPhone(cleanTelp),
          'email': '',
          'email_masked': LocalDatabase.maskEmail(cleanEmail),
          'has_email': cleanEmail.isNotEmpty ? 1 : 0,
          'has_telp': cleanTelp.isNotEmpty ? 1 : 0,
          'telp_last4': LocalDatabase.extractPhoneLast4(cleanTelp),
          'diskon_grupbp': diskonGrupBp,
          'active_point': activePoint,
          'synced_at': DateTime.now().millisecondsSinceEpoch,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    } catch (_) {}
  }

  /// Ambil profil toko lokal dari `local_store_config` (F3-6: mendukung scope organisasi).
  static Future<Map<String, dynamic>?> getLocalStoreConfig(
    int storeId, {
    int? organisasiId,
  }) async {
    try {
      final db = await LocalDatabase.instance.ensureInitialized();
      if (db == null) return null;
      final useOrg = organisasiId != null && organisasiId > 0;
      final rows = await db.query(
        'local_store_config',
        where: useOrg ? 'store_id = ? AND organisasi_id = ?' : 'store_id = ?',
        whereArgs: useOrg ? [storeId, organisasiId] : [storeId],
        limit: 1,
      );
      if (rows.isEmpty) return null;
      final map = Map<String, dynamic>.from(rows.first);
      final rawLoyalty = map['loyalty_config_json']?.toString();
      if (rawLoyalty != null && rawLoyalty.isNotEmpty) {
        try {
          final decoded = jsonDecode(rawLoyalty);
          if (decoded is Map) {
            map['loyalty_config'] = Map<String, dynamic>.from(decoded);
          }
        } catch (_) {}
      }
      return map;
    } catch (_) {
      return null;
    }
  }

  static Future<String> _safeGetDeviceToken() async {
    try {
      return await SessionService.getDeviceToken();
    } catch (_) {
      return '';
    }
  }

  static bool _isUnsupportedActionResponse(Map<String, dynamic> data) {
    if (data['success'] == true) return false;
    final msg = (data['message'] ?? '').toString().toLowerCase();
    return msg.contains('action tidak dikenali') ||
        msg.contains('unknown action') ||
        msg.contains('not found');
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

  static List<Map<String, dynamic>> _asMapList(dynamic raw) {
    if (raw is! List) return const [];
    return raw
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }

  static bool _parseBool(dynamic v) =>
      v == true || v == 1 || v == '1' || v == 'true';

  static int _parseInt(dynamic v, int fallback) {
    if (v is num) return v.toInt();
    return int.tryParse(v?.toString() ?? '') ?? fallback;
  }

  static int? _parseNullableInt(dynamic v) {
    if (v == null) return null;
    if (v is num) return v.toInt();
    final parsed = int.tryParse(v.toString());
    return (parsed != null && parsed > 0) ? parsed : null;
  }

  static double _parseDouble(dynamic v) {
    if (v is num) return v.toDouble();
    return double.tryParse((v?.toString() ?? '').replaceAll(',', '')) ?? 0.0;
  }

  /// F2-5 + F1: Validasi skema dasar, snapshot_hash, dan proteksi produk kosong
  /// pada halaman pertama snapshot sebelum mengganti data lokal SQLite.
  static String? validateSnapshotPage1({
    required Map<String, dynamic> page1,
    required int expectedStoreId,
    required int expectedOrganisasiId,
    int existingLocalProductCount = 0,
  }) {
    final storeRaw = page1['store'];
    if (storeRaw is! Map) {
      return 'Skema snapshot tidak valid: objek store hilang.';
    }
    final storeMap = Map<String, dynamic>.from(storeRaw);
    final respStoreId = _parseInt(storeMap['store_id'], 0);
    if (respStoreId > 0 && respStoreId != expectedStoreId) {
      return 'Store ID snapshot ($respStoreId) tidak cocok dengan store diminta ($expectedStoreId).';
    }
    final respOrgId = _parseInt(storeMap['organisasi_id'], 0);
    if (respOrgId <= 0) {
      return 'Skema snapshot tidak valid: organisasi_id store kosong.';
    }
    if (expectedOrganisasiId > 0 && respOrgId != expectedOrganisasiId) {
      return 'Organisasi snapshot ($respOrgId) tidak cocok dengan organisasi diminta ($expectedOrganisasiId).';
    }
    if ((storeMap['nama'] ?? '').toString().trim().isEmpty) {
      return 'Skema snapshot tidak valid: nama store kosong.';
    }

    // Validasi hash snapshot wajib ada & tidak malformed
    final snapshotHash = (page1['snapshot_hash'] ?? '').toString().trim();
    if (snapshotHash.isEmpty ||
        !RegExp(r'^[a-zA-Z0-9._:-]{6,128}$').hasMatch(snapshotHash)) {
      return 'Snapshot ditolak: snapshot_hash kosong atau tidak valid.';
    }

    // Field koleksi wajib bertipe List
    const requiredLists = ['channels', 'cara_bayar', 'products'];
    for (final key in requiredLists) {
      if (page1[key] is! List) {
        return 'Skema snapshot tidak valid: field "$key" bukan daftar.';
      }
    }
    const optionalLists = [
      'categories',
      'product_prices',
      'package_isian',
      'package_addons',
      'promos',
      'promo_items',
      'kemasan_mapping',
      'kemasan_options',
      'members',
    ];
    for (final key in optionalLists) {
      if (page1.containsKey(key) && page1[key] != null && page1[key] is! List) {
        return 'Skema snapshot tidak valid: field "$key" rusak (bukan daftar).';
      }
    }

    final channels = _asMapList(page1['channels']);
    final caraBayar = _asMapList(page1['cara_bayar']);
    if (channels.isEmpty || caraBayar.isEmpty) {
      return 'Snapshot tidak lengkap: daftar channel atau cara bayar kosong.';
    }

    // F1: Tolak snapshot produk kosong agar tidak mengosongkan katalog lokal.
    // Hanya boleh kosong bila katalog lokal juga kosong DAN server mengonfirmasi
    // `catalog_empty_confirmed == true`.
    final productsList = _asMapList(page1['products']);
    if (productsList.isEmpty) {
      final confirmedEmpty = _parseBool(page1['catalog_empty_confirmed']);
      if (existingLocalProductCount > 0) {
        return 'Snapshot ditolak: daftar produk kosong tidak boleh menimpa $existingLocalProductCount produk lokal.';
      }
      if (!confirmedEmpty) {
        return 'Snapshot ditolak: daftar produk kosong tanpa konfirmasi server.';
      }
    }

    // Tolak nilai negatif/NaN pada store, master harga, promo, kemasan, & member (F3-6)
    final storeTax = _parseDouble(storeMap['tax']);
    if (storeTax.isNaN || storeTax.isInfinite || storeTax < 0 || storeTax > 100) {
      return 'Skema snapshot tidak valid: tarif pajak store di luar rentang 0-100%.';
    }
    for (final prod in productsList) {
      final hpj = _parseDouble(prod['hpj']);
      if (hpj.isNaN || hpj.isInfinite || hpj < 0) {
        return 'Skema snapshot tidak valid: harga produk negatif/NaN.';
      }
    }
    for (final pr in _asMapList(page1['product_prices'])) {
      final harga = _parseDouble(pr['harga']);
      if (harga.isNaN || harga.isInfinite || harga < 0) {
        return 'Skema snapshot tidak valid: harga channel/zona negatif/NaN.';
      }
    }
    for (final ad in _asMapList(page1['package_addons'])) {
      final addHarga = _parseDouble(ad['harga_tambah']);
      if (addHarga.isNaN || addHarga.isInfinite || addHarga < 0) {
        return 'Skema snapshot tidak valid: harga addon negatif/NaN.';
      }
    }
    for (final promo in _asMapList(page1['promos'])) {
      for (final field in ['diskon_persen', 'nilai_diskon', 'maksimal_discount', 'min_belanja']) {
        if (promo.containsKey(field) && promo[field] != null) {
          final v = _parseDouble(promo[field]);
          if (v.isNaN || v.isInfinite || v < 0) {
            return 'Skema snapshot tidak valid: nilai promo ($field) negatif/NaN.';
          }
        }
      }
    }
    for (final pi in _asMapList(page1['promo_items'])) {
      for (final field in ['harga_fix', 'diskon_persen', 'nilai_diskon']) {
        if (pi.containsKey(field) && pi[field] != null) {
          final v = _parseDouble(pi[field]);
          if (v.isNaN || v.isInfinite || v < 0) {
            return 'Skema snapshot tidak valid: nilai item promo ($field) negatif/NaN.';
          }
        }
      }
    }
    for (final km in _asMapList(page1['kemasan_mapping'])) {
      final q = _parseDouble(km['qty']);
      if (q.isNaN || q.isInfinite || q < 0) {
        return 'Skema snapshot tidak valid: rasio kemasan negatif/NaN.';
      }
    }
    for (final mb in _asMapList(page1['members'])) {
      final disc = _parseDouble(mb['diskon_grupbp']);
      if (disc.isNaN || disc.isInfinite || disc < 0 || disc > 100) {
        return 'Skema snapshot tidak valid: diskon grup member di luar 0-100%.';
      }
      final pts = _parseInt(mb['active_point'], 0);
      if (pts < 0) {
        return 'Skema snapshot tidak valid: saldo poin member negatif.';
      }
    }

    return null;
  }

  /// F2-5: Validasi kelengkapan pagination member & expected counts sebelum
  /// melakukan atomic replace di SQLite.
  static String? validateSnapshotCompleteness({
    required Map<String, dynamic> page1,
    required Map<String, dynamic> finalPagination,
    required bool hasMoreAfterLoop,
    required int currentPage,
    required int maxPagesLimit,
    required List<Map<String, dynamic>> channels,
    required List<Map<String, dynamic>> caraBayar,
    required List<Map<String, dynamic>> products,
    required List<Map<String, dynamic>> productPrices,
    required List<Map<String, dynamic>> allMembers,
  }) {
    if (hasMoreAfterLoop) {
      return 'Pagination member terpotong batas maksimal ($maxPagesLimit halaman); replace SQLite dibatalkan agar data member lokal tidak terpotong.';
    }

    final expectedTotalPages =
        _parseInt(finalPagination['total_pages'], 0);
    if (expectedTotalPages > 0 && currentPage < expectedTotalPages) {
      return 'Pagination member belum selesai ($currentPage/$expectedTotalPages halaman); replace SQLite dibatalkan.';
    }

    final rawTotalMembers = finalPagination['total'];
    if (rawTotalMembers != null) {
      final expectedTotalMembers = _parseInt(rawTotalMembers, -1);
      if (expectedTotalMembers > 0) {
        final uniqueMemberIds = <int>{};
        for (final m in allMembers) {
          final id = _parseInt(m['dim_bp_id'], 0);
          if (id > 0) uniqueMemberIds.add(id);
        }
        if (uniqueMemberIds.length < expectedTotalMembers) {
          return 'Jumlah member tidak lengkap (${uniqueMemberIds.length}/$expectedTotalMembers); replace SQLite dibatalkan.';
        }
      }
    }

    // Validasi expected_counts / counts opsional dari server
    final rawExpectedCounts = page1['expected_counts'] ?? page1['counts'];
    if (rawExpectedCounts is Map) {
      final counts = Map<String, dynamic>.from(rawExpectedCounts);
      final actualByKey = <String, int>{
        'channels': channels.length,
        'cara_bayar': caraBayar.length,
        'products': products.length,
        'product_prices': productPrices.length,
        'members': allMembers.length,
      };
      for (final entry in actualByKey.entries) {
        if (counts.containsKey(entry.key) && counts[entry.key] != null) {
          final expected = _parseInt(counts[entry.key], -1);
          if (expected >= 0 && entry.value != expected) {
            return 'Jumlah ${entry.key} tidak sesuai expected count (${entry.value}/$expected); replace SQLite dibatalkan.';
          }
        }
      }
    }

    return null;
  }
}
