import 'dart:async';
import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';
import '../models/cart_item.dart';
import '../services/api_service.dart';
import '../services/connectivity_service.dart';
import 'clock_service.dart';
import 'device_config_service.dart';
import 'local_cart_repository.dart';
import 'local_database.dart';
import 'local_invoice_number_generator.dart';
import 'master_sync_service.dart';
import 'sync_engine.dart';

class OfflineCheckoutResult {
  final bool success;
  final bool isStrictOnline;
  final bool isNetworkError;
  final bool voucherInvalid;
  final bool redeemInvalid;
  final bool blockedByClock;
  final int localInvoiceId;
  final int? serverInvoiceId;
  final String clientTxUuid;
  final String printedKode;
  final String finalKode;
  final double gross;
  final double diskon;
  final double ongkir;
  final double total;
  final double nominalBayar;
  final double kembalian;
  final int estimatedEarnPoints;
  final Map<String, dynamic>? serverLoyalty;
  final String syncStatus;
  final String? message;

  const OfflineCheckoutResult({
    required this.success,
    this.isStrictOnline = false,
    this.isNetworkError = false,
    this.voucherInvalid = false,
    this.redeemInvalid = false,
    this.blockedByClock = false,
    this.localInvoiceId = 0,
    this.serverInvoiceId,
    this.clientTxUuid = '',
    this.printedKode = '',
    this.finalKode = '',
    this.gross = 0,
    this.diskon = 0,
    this.ongkir = 0,
    this.total = 0,
    this.nominalBayar = 0,
    this.kembalian = 0,
    this.estimatedEarnPoints = 0,
    this.serverLoyalty,
    this.syncStatus = 'pending',
    this.message,
  });
}

/// Eksekusi checkout Offline-First (Phase 4 / F2-1):
/// - **Jalur A (Standar — tanpa voucher & redeem poin):**
///   1 ACID SQLite transaction (< 100ms): alokasi nomor permanen `TBT261228.A00001`,
///   simpan `local_invoices`, `local_invoice_items`, `local_invoice_kemasan`,
///   `local_sync_queue`, `local_notification_queue`, hapus `local_cart_*`,
///   lalu trigger `SyncEngine` di background.
/// - **Jalur B (Strict Online — memakai voucher atau redeem poin):**
///   Kirim sinkron `POST syncOfflineInvoice` dengan `client_tx_uuid` idempoten;
///   bila sinyal putus, simpan nomor/UUID agar retry aman atau tawarkan lepas voucher/redeem.
class OfflineCheckoutService {
  OfflineCheckoutService._();

  static const Uuid _uuidGen = Uuid();

  /// Validasi voucher online secara stateless (tanpa `temp_invoice`) untuk preview lokal.
  static Future<Map<String, dynamic>> validateVoucherForLocalCart({
    required String code,
    required int storeId,
    required int organisasiId,
    required List<CartItem> items,
    required Map<int, int> produkIdByRowId,
    Dio? dioOverride,
  }) async {
    double paidGross = 0;
    bool hasPaid = false;
    final payloadItems = <Map<String, dynamic>>[];

    for (final it in items) {
      if (it.isFree || it.qty <= 0) continue;
      hasPaid = true;
      paidGross += it.qty * it.hpj;
      payloadItems.add({
        'dim_produk_id': produkIdByRowId[it.id] ?? 0,
        'qty': it.qty,
        'hpj': it.hpj,
        'package_addon_harga': it.packageAddonHarga,
      });
    }

    try {
      final dio = dioOverride ?? ApiService.getDio();
      final resp = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'validateVoucherOffline',
          'code': code.trim(),
          'store_id': storeId.toString(),
          'organisasi_id': organisasiId.toString(),
          'paid_gross': paidGross.toStringAsFixed(2),
          'has_paid_items': hasPaid ? '1' : '0',
          'items': jsonEncode(payloadItems),
        }),
      );
      if (resp.data is Map) {
        return Map<String, dynamic>.from(resp.data as Map);
      }
      return {'success': false, 'valid': false, 'message': 'Respons tidak valid'};
    } on DioException catch (e) {
      return {
        'success': false,
        'valid': false,
        'network_error': true,
        'message': e.message ?? 'Koneksi terganggu saat validasi voucher.',
      };
    } catch (e) {
      return {'success': false, 'valid': false, 'message': e.toString()};
    }
  }

  /// Jalur A: Checkout Offline-First Standar dalam 1 transaksi SQLite ACID (< 100ms).
  static Future<OfflineCheckoutResult> commitStandardOfflineCheckout({
    required LocalCartSnapshot cart,
    required int storeId,
    required int organisasiId,
    required int userId,
    required int shiftId,
    required String deviceToken,
    required int caraBayarId,
    required String caraBayarNama,
    required String salesTipeNama,
    required double ongkir,
    required double nominalBayar,
    required String keterangan,
    required bool isCash,
    String? clientTxUuidOverride,
    String? baseUrlOverride,
    bool triggerSyncAfter = true,
  }) async {
    if (cart.items.isEmpty) {
      return const OfflineCheckoutResult(
        success: false,
        message: 'Keranjang masih kosong.',
      );
    }

    // Keputusan F2-1 #9: Gate ClockService (hanya blokir jika belum pernah sync & tahun tidak wajar)
    final clockGate = ClockService.instance.canAllowOfflineCheckout();
    if (!clockGate.allowed) {
      return OfflineCheckoutResult(
        success: false,
        blockedByClock: true,
        message: clockGate.blockReason ?? 'Tanggal perangkat tidak valid.',
      );
    }

    final db = await LocalDatabase.instance.ensureInitialized();
    if (db == null) {
      return const OfflineCheckoutResult(
        success: false,
        message: 'Database SQLite lokal tidak tersedia.',
      );
    }

    final scopedUrl = (baseUrlOverride ?? ApiService.baseUrl).trim();
    final txUuid = (clientTxUuidOverride?.trim().isNotEmpty == true)
        ? clientTxUuidOverride!.trim()
        : _uuidGen.v4();

    final effectiveNow = clockGate.status.effectiveNow;
    final deviceCreatedAt = ClockService.formatWibDateTimeSql(effectiveNow);
    final deviceCreatedAtMs = effectiveNow.millisecondsSinceEpoch;
    final nowMs = DateTime.now().millisecondsSinceEpoch;

    final clockAuditMap = ClockService.instance.buildAuditPayload();
    final clockAuditJson =
        clockAuditMap != null ? jsonEncode(clockAuditMap) : null;
    if (clockGate.status.isSevere) {
      unawaited(ClockService.instance.recordAuditEvent(
        eventType: 'OFFLINE_CHECKOUT_WITH_SEVERE_CLOCK',
        deviceMs: nowMs,
        effectiveMs: deviceCreatedAtMs,
        detail: clockGate.status.message,
      ));
    }

    final safeOngkir = ongkir > 0 ? _round2(ongkir) : 0.0;
    final grandTotal = _round2(cart.summary.total + safeOngkir);
    final effectiveBayar = isCash ? _round2(nominalBayar) : grandTotal;
    final kembalian = isCash
        ? (grandTotal > 0 ? _round2((effectiveBayar - grandTotal).clamp(0.0, double.infinity)) : 0.0)
        : 0.0;
    final estimatedEarnPts =
        (cart.loyalty['points_earned'] as num?)?.toInt() ?? 0;

    final storeCfg = await MasterSyncService.getLocalStoreConfig(storeId);
    final waEnabled = ((storeCfg?['wa'] as num?)?.toInt() ?? 0) == 1;

    // Siapkan nama kemasan dari master lokal
    final boxOptionRows = await db.query(
      'local_kemasan_options',
      columns: ['kemasan_produk_id', 'nama'],
      where: 'store_id = ?',
      whereArgs: [storeId],
    );
    final boxNameById = <int, String>{
      for (final r in boxOptionRows)
        ((r['kemasan_produk_id'] as num?)?.toInt() ?? 0):
            (r['nama'] ?? '').toString(),
    };

    late AllocatedInvoiceNumber allocated;
    late int localInvoiceId;

    try {
      await db.transaction((txn) async {
        allocated = await LocalInvoiceNumberGenerator.allocateNextNumberInTx(
          txn,
          storeId: storeId,
          effectiveNow: effectiveNow,
          baseUrl: scopedUrl,
        );

        final payloadMap = buildSyncPayload(
          clientTxUuid: txUuid,
          printedKode: allocated.number,
          storeId: storeId,
          organisasiId: organisasiId,
          userId: userId,
          salesTipeId: cart.salesTipeId,
          caraBayarId: caraBayarId,
          memberId: cart.memberId,
          voucherKode: '',
          redeemPoints: 0,
          ongkir: safeOngkir,
          nominalBayar: effectiveBayar,
          keterangan: keterangan.trim(),
          deviceToken: deviceToken,
          deviceCode: allocated.deviceCode,
          deviceCreatedAt: deviceCreatedAt,
          kemasanSumber: cart.kemasanSumber,
          kemasanItems: cart.kemasanItems,
          items: cart.items,
          produkIdByRowId: cart.produkIdByRowId,
          clockSkewAudit: clockAuditMap,
        );

        localInvoiceId = await txn.insert('local_invoices', {
          'client_tx_uuid': txUuid,
          'base_url': scopedUrl,
          'store_id': storeId,
          'organisasi_id': organisasiId,
          'user_id': userId,
          'shift_id': shiftId,
          'device_token': deviceToken,
          'device_code': allocated.deviceCode,
          'printed_kode': allocated.number,
          'server_kode': null,
          'server_invoice_id': null,
          'sales_tipe_id': cart.salesTipeId,
          'sales_tipe_nama': salesTipeNama,
          'cara_bayar_id': caraBayarId,
          'cara_bayar_nama': caraBayarNama,
          'member_id': cart.memberId,
          'member_nama': cart.memberNama,
          'member_telp': cart.memberTelp,
          'member_email': cart.memberEmail,
          'voucher_kode': '',
          'redeem_points': 0,
          'redeem_discount': 0.0,
          'estimated_earn_points': estimatedEarnPts,
          'server_earn_points': null,
          'gross': cart.summary.gross,
          'diskon': cart.summary.diskonItem,
          'ongkir': safeOngkir,
          'dpp': cart.summary.dpp,
          'pajak': cart.summary.pajak,
          'total': grandTotal,
          'nominal_bayar': effectiveBayar,
          'kembalian': kembalian,
          'keterangan': keterangan.trim(),
          'kemasan_sumber': cart.kemasanSumber,
          'strict_mode': 0,
          'device_created_at': deviceCreatedAt,
          'device_created_at_ms': deviceCreatedAtMs,
          'sync_status': 'pending',
          'sync_warnings': null,
          'retry_count': 0,
          'next_retry_at': null,
          'last_error': null,
          'synced_at': null,
          'payload_json': jsonEncode(payloadMap),
          'clock_skew_audit_json': clockAuditJson,
          'created_at': nowMs,
          'updated_at': nowMs,
        });

        for (final it in cart.items) {
          await txn.insert('local_invoice_items', {
            'local_invoice_id': localInvoiceId,
            'dim_produk_id': cart.produkIdByRowId[it.id] ?? 0,
            'kode': it.kode,
            'nama': it.nama,
            'qty': it.qty,
            'hpj': it.hpj,
            'package_addon_harga': it.packageAddonHarga,
            'packages_notes': it.packagesNotes,
            'keterangan': it.keterangan,
            'diskon_persen': it.diskonPersen,
            'diskon_nominal': it.diskonNominal,
            'subtotal': it.subtotal,
            'is_free': it.isFree ? 1 : 0,
            'free_reason': it.freeReason,
            'diskon_source': it.diskonSource,
          });
        }

        for (final entry in cart.kemasanItems.entries) {
          if (entry.key <= 0 || entry.value <= 0) continue;
          await txn.insert('local_invoice_kemasan', {
            'local_invoice_id': localInvoiceId,
            'kemasan_produk_id': entry.key,
            'nama': boxNameById[entry.key] ?? 'Box #${entry.key}',
            'qty': entry.value,
          });
        }

        await txn.insert('local_sync_queue', {
          'local_invoice_id': localInvoiceId,
          'client_tx_uuid': txUuid,
          'base_url': scopedUrl,
          'store_id': storeId,
          'status': 'pending',
          'retry_count': 0,
          'next_retry_at': null,
          'last_error': null,
          'created_at': nowMs,
          'updated_at': nowMs,
        });

        // Antrekan auto WA & auto Email member (akan dieksekusi setelah invoice ACK server)
        if (cart.memberId != null && cart.memberId! > 0) {
          if (waEnabled && cart.memberTelp.trim().isNotEmpty) {
            await txn.insert('local_notification_queue', {
              'local_invoice_id': localInvoiceId,
              'client_tx_uuid': txUuid,
              'base_url': scopedUrl,
              'store_id': storeId,
              'organisasi_id': organisasiId,
              'channel': 'wa',
              'recipient': cart.memberTelp.trim(),
              'payload_json': jsonEncode({'member_id': cart.memberId}),
              'status': 'queued',
              'retry_count': 0,
              'next_retry_at': null,
              'last_error': null,
              'created_at': nowMs,
              'updated_at': nowMs,
            });
          }
          if (cart.memberEmail.trim().isNotEmpty) {
            await txn.insert('local_notification_queue', {
              'local_invoice_id': localInvoiceId,
              'client_tx_uuid': txUuid,
              'base_url': scopedUrl,
              'store_id': storeId,
              'organisasi_id': organisasiId,
              'channel': 'email_auto',
              'recipient': '',
              'payload_json': jsonEncode({
                'member_id': cart.memberId,
                'use_member_email': 1,
              }),
              'status': 'queued',
              'retry_count': 0,
              'next_retry_at': null,
              'last_error': null,
              'created_at': nowMs,
              'updated_at': nowMs,
            });
          }
        }

        await LocalCartRepository.clearCartInTx(txn, storeId);
      });
    } catch (e, st) {
      debugPrint('[OfflineCheckoutService] ACID commit gagal: $e\n$st');
      return OfflineCheckoutResult(
        success: false,
        message: 'Gagal menyimpan transaksi lokal: $e',
      );
    }

    // Fire-and-forget top-up lease blok seri bila sisa < 10 & sedang online
    if (allocated.needsLeaseTopUp && ConnectivityService.instance.isOnline) {
      unawaited(DeviceConfigService.reserveSeriesBlockIfNeeded(
        storeId: storeId,
        currentSeries: allocated.series,
        dateYmd: allocated.dateYmd,
        baseUrlOverride: scopedUrl,
      ));
    }

    if (triggerSyncAfter) {
      unawaited(SyncEngine.instance.triggerSync());
    }

    return OfflineCheckoutResult(
      success: true,
      isStrictOnline: false,
      localInvoiceId: localInvoiceId,
      clientTxUuid: txUuid,
      printedKode: allocated.number,
      finalKode: allocated.number,
      gross: cart.summary.gross,
      diskon: cart.summary.diskonItem,
      ongkir: safeOngkir,
      total: grandTotal,
      nominalBayar: effectiveBayar,
      kembalian: kembalian,
      estimatedEarnPoints: estimatedEarnPts,
      syncStatus: 'pending',
    );
  }

  /// Jalur B: Checkout Strict Online (Voucher atau Redeem Point) — sync sinkron
  /// ke `syncOfflineInvoice` agar pemotongan kuota voucher & FIFO lot poin atomik.
  static Future<OfflineCheckoutResult> executeStrictOnlineCheckout({
    required LocalCartSnapshot cart,
    required int storeId,
    required int organisasiId,
    required int userId,
    required int shiftId,
    required String deviceToken,
    required int caraBayarId,
    required String caraBayarNama,
    required String salesTipeNama,
    required double ongkir,
    required double nominalBayar,
    required String keterangan,
    required bool isCash,
    required String voucherKode,
    required int redeemPoints,
    String? existingClientTxUuid,
    String? existingPrintedKode,
    String? baseUrlOverride,
    Dio? dioOverride,
  }) async {
    final db = await LocalDatabase.instance.ensureInitialized();
    if (db == null) {
      return const OfflineCheckoutResult(
        success: false,
        isStrictOnline: true,
        message: 'Database SQLite lokal tidak tersedia.',
      );
    }

    final scopedUrl = (baseUrlOverride ?? ApiService.baseUrl).trim();
    final effectiveNow = ClockService.instance.effectiveNow();
    final deviceCreatedAt = ClockService.formatWibDateTimeSql(effectiveNow);
    final deviceCreatedAtMs = effectiveNow.millisecondsSinceEpoch;
    final txUuid = (existingClientTxUuid?.trim().isNotEmpty == true)
        ? existingClientTxUuid!.trim()
        : _uuidGen.v4();

    // Alokasi nomor hanya sekali (dipertahankan pada retry untuk idempotensi)
    String printedKode = (existingPrintedKode ?? '').trim();
    String deviceCode = '';
    if (printedKode.isEmpty) {
      late AllocatedInvoiceNumber alloc;
      await db.transaction((txn) async {
        alloc = await LocalInvoiceNumberGenerator.allocateNextNumberInTx(
          txn,
          storeId: storeId,
          effectiveNow: effectiveNow,
          baseUrl: scopedUrl,
        );
      });
      printedKode = alloc.number;
      deviceCode = alloc.deviceCode;
      if (alloc.needsLeaseTopUp) {
        unawaited(DeviceConfigService.reserveSeriesBlockIfNeeded(
          storeId: storeId,
          currentSeries: alloc.series,
          dateYmd: alloc.dateYmd,
          baseUrlOverride: scopedUrl,
        ));
      }
    } else {
      final cfg = await DeviceConfigService.getCachedConfig(
        storeId,
        baseUrl: scopedUrl,
      );
      deviceCode = cfg?.deviceCode ?? '';
    }

    final safeOngkir = ongkir > 0 ? _round2(ongkir) : 0.0;
    final grandTotal = _round2(cart.summary.total + safeOngkir);
    final effectiveBayar = isCash ? _round2(nominalBayar) : grandTotal;
    final clockAuditMap = ClockService.instance.buildAuditPayload();

    final payloadMap = buildSyncPayload(
      clientTxUuid: txUuid,
      printedKode: printedKode,
      storeId: storeId,
      organisasiId: organisasiId,
      userId: userId,
      salesTipeId: cart.salesTipeId,
      caraBayarId: caraBayarId,
      memberId: cart.memberId,
      voucherKode: voucherKode.trim(),
      redeemPoints: redeemPoints,
      ongkir: safeOngkir,
      nominalBayar: effectiveBayar,
      keterangan: keterangan.trim(),
      deviceToken: deviceToken,
      deviceCode: deviceCode,
      deviceCreatedAt: deviceCreatedAt,
      kemasanSumber: cart.kemasanSumber,
      kemasanItems: cart.kemasanItems,
      items: cart.items,
      produkIdByRowId: cart.produkIdByRowId,
      clockSkewAudit: clockAuditMap,
    );

    Map<String, dynamic> respMap;
    try {
      final dio = dioOverride ?? ApiService.getDio();
      final response = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'syncOfflineInvoice',
          'payload': jsonEncode(payloadMap),
        }),
        options: Options(receiveTimeout: const Duration(seconds: 25)),
      );
      if (response.data is Map) {
        respMap = Map<String, dynamic>.from(response.data as Map);
      } else if (response.data is String) {
        final dec = jsonDecode(response.data as String);
        respMap = dec is Map ? Map<String, dynamic>.from(dec) : {};
      } else {
        respMap = {};
      }
    } on DioException catch (e) {
      return OfflineCheckoutResult(
        success: false,
        isStrictOnline: true,
        isNetworkError: true,
        clientTxUuid: txUuid,
        printedKode: printedKode,
        message: e.message ??
            'Koneksi terputus saat memvalidasi voucher/poin ke server.',
      );
    } catch (e) {
      return OfflineCheckoutResult(
        success: false,
        isStrictOnline: true,
        isNetworkError: true,
        clientTxUuid: txUuid,
        printedKode: printedKode,
        message: 'Gangguan jaringan: $e',
      );
    }

    if (respMap['success'] != true) {
      return OfflineCheckoutResult(
        success: false,
        isStrictOnline: true,
        isNetworkError: !respMap.containsKey('success'),
        voucherInvalid: respMap['voucher_invalid'] == true,
        redeemInvalid: respMap['redeem_invalid'] == true,
        clientTxUuid: txUuid,
        printedKode: printedKode,
        message: (respMap['message'] ?? 'Transaksi gagal diproses server.')
            .toString(),
      );
    }

    // Server ACK sukses -> simpan catatan synced di SQLite + enqueue WA/Email + bersihkan cart
    final finalKode =
        (respMap['final_kode'] ?? respMap['nomor_invoice'] ?? printedKode)
            .toString()
            .trim();
    final serverInvoiceId = (respMap['invoice_id'] as num?)?.toInt();
    final kembalian = (respMap['kembalian'] as num?)?.toDouble() ??
        (isCash ? _round2((effectiveBayar - grandTotal).clamp(0.0, double.infinity)) : 0.0);
    final serverLoyalty = respMap['loyalty'] is Map
        ? Map<String, dynamic>.from(respMap['loyalty'] as Map)
        : null;
    final syncStatus = (respMap['status'] ?? 'synced').toString() == 'synced_with_warning'
        ? 'synced_with_warning'
        : 'synced';
    final warningsJson = respMap['warnings'] is List && (respMap['warnings'] as List).isNotEmpty
        ? jsonEncode(respMap['warnings'])
        : null;

    final storeCfg = await MasterSyncService.getLocalStoreConfig(storeId);
    final waEnabled = ((storeCfg?['wa'] as num?)?.toInt() ?? 0) == 1;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    late int localInvoiceId;

    await db.transaction((txn) async {
      localInvoiceId = await txn.insert(
        'local_invoices',
        {
          'client_tx_uuid': txUuid,
          'base_url': scopedUrl,
          'store_id': storeId,
          'organisasi_id': organisasiId,
          'user_id': userId,
          'shift_id': shiftId,
          'device_token': deviceToken,
          'device_code': deviceCode,
          'printed_kode': printedKode,
          'server_kode': finalKode,
          'server_invoice_id': serverInvoiceId,
          'sales_tipe_id': cart.salesTipeId,
          'sales_tipe_nama': salesTipeNama,
          'cara_bayar_id': caraBayarId,
          'cara_bayar_nama': caraBayarNama,
          'member_id': cart.memberId,
          'member_nama': cart.memberNama,
          'member_telp': cart.memberTelp,
          'member_email': cart.memberEmail,
          'voucher_kode': voucherKode.trim(),
          'redeem_points': redeemPoints,
          'redeem_discount': cart.summary.redeemDiscount,
          'estimated_earn_points':
              (serverLoyalty?['point_earned'] as num?)?.toInt() ?? 0,
          'server_earn_points':
              (serverLoyalty?['point_earned'] as num?)?.toInt(),
          'gross': (respMap['gross'] as num?)?.toDouble() ?? cart.summary.gross,
          'diskon':
              (respMap['diskon'] as num?)?.toDouble() ?? cart.summary.totalDiskon,
          'ongkir': safeOngkir,
          'dpp': cart.summary.dpp,
          'pajak': cart.summary.pajak,
          'total': (respMap['total'] as num?)?.toDouble() ?? grandTotal,
          'nominal_bayar': effectiveBayar,
          'kembalian': kembalian,
          'keterangan': keterangan.trim(),
          'kemasan_sumber': cart.kemasanSumber,
          'strict_mode': 1,
          'device_created_at': deviceCreatedAt,
          'device_created_at_ms': deviceCreatedAtMs,
          'sync_status': syncStatus,
          'sync_warnings': warningsJson,
          'retry_count': 0,
          'next_retry_at': null,
          'last_error': null,
          'synced_at': nowMs,
          'payload_json': jsonEncode(payloadMap),
          'clock_skew_audit_json':
              clockAuditMap != null ? jsonEncode(clockAuditMap) : null,
          'created_at': nowMs,
          'updated_at': nowMs,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );

      for (final it in cart.items) {
        await txn.insert('local_invoice_items', {
          'local_invoice_id': localInvoiceId,
          'dim_produk_id': cart.produkIdByRowId[it.id] ?? 0,
          'kode': it.kode,
          'nama': it.nama,
          'qty': it.qty,
          'hpj': it.hpj,
          'package_addon_harga': it.packageAddonHarga,
          'packages_notes': it.packagesNotes,
          'keterangan': it.keterangan,
          'diskon_persen': it.diskonPersen,
          'diskon_nominal': it.diskonNominal,
          'subtotal': it.subtotal,
          'is_free': it.isFree ? 1 : 0,
          'free_reason': it.freeReason,
          'diskon_source': it.diskonSource,
        });
      }

      if (cart.memberId != null && cart.memberId! > 0) {
        if (waEnabled && cart.memberTelp.trim().isNotEmpty) {
          await txn.insert('local_notification_queue', {
            'local_invoice_id': localInvoiceId,
            'client_tx_uuid': txUuid,
            'base_url': scopedUrl,
            'store_id': storeId,
            'organisasi_id': organisasiId,
            'channel': 'wa',
            'recipient': cart.memberTelp.trim(),
            'payload_json': jsonEncode({'member_id': cart.memberId}),
            'status': 'queued',
            'retry_count': 0,
            'next_retry_at': null,
            'last_error': null,
            'created_at': nowMs,
            'updated_at': nowMs,
          });
        }
        if (cart.memberEmail.trim().isNotEmpty) {
          await txn.insert('local_notification_queue', {
            'local_invoice_id': localInvoiceId,
            'client_tx_uuid': txUuid,
            'base_url': scopedUrl,
            'store_id': storeId,
            'organisasi_id': organisasiId,
            'channel': 'email_auto',
            'recipient': '',
            'payload_json': jsonEncode({
              'member_id': cart.memberId,
              'use_member_email': 1,
            }),
            'status': 'queued',
            'retry_count': 0,
            'next_retry_at': null,
            'last_error': null,
            'created_at': nowMs,
            'updated_at': nowMs,
          });
        }
      }

      await LocalCartRepository.clearCartInTx(txn, storeId);
    });

    unawaited(SyncEngine.instance.triggerSync());

    return OfflineCheckoutResult(
      success: true,
      isStrictOnline: true,
      localInvoiceId: localInvoiceId,
      serverInvoiceId: serverInvoiceId,
      clientTxUuid: txUuid,
      printedKode: printedKode,
      finalKode: finalKode,
      gross: (respMap['gross'] as num?)?.toDouble() ?? cart.summary.gross,
      diskon: (respMap['diskon'] as num?)?.toDouble() ?? cart.summary.totalDiskon,
      ongkir: safeOngkir,
      total: (respMap['total'] as num?)?.toDouble() ?? grandTotal,
      nominalBayar: effectiveBayar,
      kembalian: kembalian,
      estimatedEarnPoints:
          (serverLoyalty?['point_earned'] as num?)?.toInt() ?? 0,
      serverLoyalty: serverLoyalty,
      syncStatus: syncStatus,
    );
  }

  /// Susun payload JSON standar yang diterima `OfflineSyncHandler::processOfflineInvoiceSync`.
  static Map<String, dynamic> buildSyncPayload({
    required String clientTxUuid,
    required String printedKode,
    required int storeId,
    required int organisasiId,
    required int userId,
    required int salesTipeId,
    required int caraBayarId,
    required int? memberId,
    required String voucherKode,
    required int redeemPoints,
    required double ongkir,
    required double nominalBayar,
    required String keterangan,
    required String deviceToken,
    required String deviceCode,
    required String deviceCreatedAt,
    required String kemasanSumber,
    required Map<int, int> kemasanItems,
    required List<CartItem> items,
    required Map<int, int> produkIdByRowId,
    Map<String, dynamic>? clockSkewAudit,
  }) {
    return {
      'client_tx_uuid': clientTxUuid,
      'kode': printedKode,
      'printed_kode': printedKode,
      'store_id': storeId,
      'organisasi_id': organisasiId,
      'user_id': userId,
      'sales_tipe_id': salesTipeId,
      'cara_bayar_id': caraBayarId,
      if (memberId != null && memberId > 0) 'member_id': memberId,
      if (voucherKode.isNotEmpty) 'voucher': voucherKode,
      if (redeemPoints > 0) 'redeem_points': redeemPoints,
      'ongkir': ongkir,
      'nominal_bayar': nominalBayar,
      'keterangan': keterangan,
      'device_token': deviceToken,
      'device_code': deviceCode,
      'device_created_at': deviceCreatedAt,
      'kemasan_sumber': kemasanSumber,
      'kemasan': kemasanItems.entries
          .where((e) => e.key > 0 && e.value > 0)
          .map((e) => {'kemasan_produk_id': e.key, 'qty': e.value})
          .toList(),
      if (clockSkewAudit != null) 'clock_skew_audit': clockSkewAudit,
      'items': items
          .map((it) => {
                'dim_produk_id': produkIdByRowId[it.id] ?? 0,
                'kode': it.kode,
                'nama': it.nama,
                'qty': it.qty,
                'hpj': it.hpj,
                'package_addon_harga': it.packageAddonHarga,
                'packages_notes': it.packagesNotes ?? '',
                'keterangan': it.keterangan ?? '',
                'diskon_persen': it.diskonPersen,
                'diskon_nominal': it.diskonNominal,
                'subtotal': it.subtotal,
                'is_free': it.isFree ? 1 : 0,
                if (it.freeReason != null && it.freeReason!.isNotEmpty)
                  'free_reason': it.freeReason,
                'diskon_source': it.diskonSource,
              })
          .toList(),
    };
  }

  /// Antrekan log cetak struk ke `local_print_queue` untuk disync ke `trackPrint`.
  static Future<void> enqueuePrintLog({
    required int localInvoiceId,
    required String clientTxUuid,
    required int storeId,
    required int organisasiId,
    required int userId,
    String printType = 'customer',
    bool triggerSyncAfter = true,
  }) async {
    try {
      final db = await LocalDatabase.instance.ensureInitialized();
      if (db == null || localInvoiceId <= 0) return;
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final printedAt =
          ClockService.formatWibDateTimeSql(ClockService.instance.effectiveNow());
      await db.insert('local_print_queue', {
        'local_invoice_id': localInvoiceId,
        'client_tx_uuid': clientTxUuid,
        'base_url': ApiService.baseUrl.trim(),
        'store_id': storeId,
        'organisasi_id': organisasiId,
        'user_id': userId,
        'print_type': printType,
        'printed_at': printedAt,
        'status': 'queued',
        'retry_count': 0,
        'next_retry_at': null,
        'last_error': null,
        'created_at': nowMs,
        'updated_at': nowMs,
      });
      if (triggerSyncAfter && ConnectivityService.instance.isOnline) {
        unawaited(SyncEngine.instance.triggerSync());
      }
    } catch (_) {}
  }

  /// Antrekan pengiriman email manual ke `local_notification_queue` bila invoice
  /// belum selesai sync atau tablet sedang offline.
  static Future<bool> enqueueManualEmail({
    required int localInvoiceId,
    required String clientTxUuid,
    required int storeId,
    required int organisasiId,
    required String recipientEmail,
    int memberId = 0,
    bool triggerSyncAfter = true,
  }) async {
    try {
      final db = await LocalDatabase.instance.ensureInitialized();
      if (db == null || localInvoiceId <= 0) return false;
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      await db.insert('local_notification_queue', {
        'local_invoice_id': localInvoiceId,
        'client_tx_uuid': clientTxUuid,
        'base_url': ApiService.baseUrl.trim(),
        'store_id': storeId,
        'organisasi_id': organisasiId,
        'channel': 'email_manual',
        'recipient': recipientEmail.trim(),
        'payload_json': jsonEncode({
          'member_id': memberId,
          'email': recipientEmail.trim(),
        }),
        'status': 'queued',
        'retry_count': 0,
        'next_retry_at': null,
        'last_error': null,
        'created_at': nowMs,
        'updated_at': nowMs,
      });
      if (triggerSyncAfter && ConnectivityService.instance.isOnline) {
        unawaited(SyncEngine.instance.triggerSync());
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Cari baris `local_invoices` berdasarkan `client_tx_uuid`, `printed_kode`, atau `server_kode`.
  static Future<Map<String, dynamic>?> findLocalInvoice(String key) async {
    final clean = key.trim();
    if (clean.isEmpty) return null;
    try {
      final db = await LocalDatabase.instance.ensureInitialized();
      if (db == null) return null;
      final rows = await db.query(
        'local_invoices',
        where:
            'client_tx_uuid = ? OR printed_kode = ? OR server_kode = ?',
        whereArgs: [clean, clean, clean],
        limit: 1,
      );
      if (rows.isEmpty) return null;
      return Map<String, dynamic>.from(rows.first);
    } catch (_) {
      return null;
    }
  }

  /// Ambil daftar item milik sebuah `local_invoices.local_id` untuk reprint offline.
  static Future<List<Map<String, dynamic>>> getLocalInvoiceItems(
    int localInvoiceId,
  ) async {
    try {
      final db = await LocalDatabase.instance.ensureInitialized();
      if (db == null) return const [];
      final rows = await db.query(
        'local_invoice_items',
        where: 'local_invoice_id = ?',
        whereArgs: [localInvoiceId],
        orderBy: 'id ASC',
      );
      return rows.map((r) => Map<String, dynamic>.from(r)).toList();
    } catch (_) {
      return const [];
    }
  }

  static double _round2(double v) => double.parse(v.toStringAsFixed(2));
}
