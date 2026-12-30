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

/// C4: Snapshot transaksi strict online (voucher/redeem) yang dipersist ke
/// `local_strict_pending` SEBELUM request dikirim ke server agar bertahan
/// melintasi app kill / crash dan dapat diverifikasi saat startup.
class StrictPendingRecord {
  final String clientTxUuid;
  final String baseUrl;
  final int storeId;
  final int organisasiId;
  final int userId;
  final int shiftId;
  final String printedKode;
  final int salesTipeId;
  final String salesTipeNama;
  final int caraBayarId;
  final String caraBayarNama;
  final String voucherKode;
  final int redeemPoints;
  final double ongkir;
  final double total;
  final double nominalBayar;
  final bool isCash;
  final String keterangan;
  final String status; // sending | ambiguous
  final Map<String, dynamic> payload;
  final int createdAt;
  final int updatedAt;

  const StrictPendingRecord({
    required this.clientTxUuid,
    required this.baseUrl,
    required this.storeId,
    required this.organisasiId,
    required this.userId,
    required this.shiftId,
    required this.printedKode,
    required this.salesTipeId,
    required this.salesTipeNama,
    required this.caraBayarId,
    required this.caraBayarNama,
    required this.voucherKode,
    required this.redeemPoints,
    required this.ongkir,
    required this.total,
    required this.nominalBayar,
    required this.isCash,
    required this.keterangan,
    required this.status,
    required this.payload,
    required this.createdAt,
    required this.updatedAt,
  });

  factory StrictPendingRecord.fromRow(Map<String, Object?> row) {
    Map<String, dynamic> parsedPayload = {};
    final raw = (row['payload_json'] ?? '').toString();
    if (raw.isNotEmpty) {
      try {
        final dec = jsonDecode(raw);
        if (dec is Map) parsedPayload = Map<String, dynamic>.from(dec);
      } catch (_) {}
    }
    return StrictPendingRecord(
      clientTxUuid: (row['client_tx_uuid'] ?? '').toString(),
      baseUrl: (row['base_url'] ?? '').toString(),
      storeId: (row['store_id'] as num?)?.toInt() ?? 0,
      organisasiId: (row['organisasi_id'] as num?)?.toInt() ?? 0,
      userId: (row['user_id'] as num?)?.toInt() ?? 0,
      shiftId: (row['shift_id'] as num?)?.toInt() ?? 0,
      printedKode: (row['printed_kode'] ?? '').toString(),
      salesTipeId: (row['sales_tipe_id'] as num?)?.toInt() ?? 0,
      salesTipeNama: (row['sales_tipe_nama'] ?? '').toString(),
      caraBayarId: (row['cara_bayar_id'] as num?)?.toInt() ?? 0,
      caraBayarNama: (row['cara_bayar_nama'] ?? '').toString(),
      voucherKode: (row['voucher_kode'] ?? '').toString(),
      redeemPoints: (row['redeem_points'] as num?)?.toInt() ?? 0,
      ongkir: (row['ongkir'] as num?)?.toDouble() ?? 0,
      total: (row['total'] as num?)?.toDouble() ?? 0,
      nominalBayar: (row['nominal_bayar'] as num?)?.toDouble() ?? 0,
      isCash: ((row['is_cash'] as num?)?.toInt() ?? 0) == 1,
      keterangan: (row['keterangan'] ?? '').toString(),
      status: (row['status'] ?? 'sending').toString(),
      payload: parsedPayload,
      createdAt: (row['created_at'] as num?)?.toInt() ?? 0,
      updatedAt: (row['updated_at'] as num?)?.toInt() ?? 0,
    );
  }
}

class OfflineCheckoutResult {
  final bool success;
  final bool isStrictOnline;
  final bool isNetworkError;
  final bool requestDispatched;
  final bool isAmbiguous;
  final bool isQuarantined;
  final int? quarantineId;
  final String quarantineStatus;
  final List<String> quarantineReasons;
  final bool voucherInvalid;
  final bool redeemInvalid;
  final bool blockedByClock;
  final bool blockedByLease;
  final int remainingInLease;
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
    this.requestDispatched = false,
    this.isAmbiguous = false,
    this.isQuarantined = false,
    this.quarantineId,
    this.quarantineStatus = '',
    this.quarantineReasons = const [],
    this.voucherInvalid = false,
    this.redeemInvalid = false,
    this.blockedByClock = false,
    this.blockedByLease = false,
    this.remainingInLease = -1,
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
    String? existingPrintedKode,
    Map<String, dynamic>? strippedStrictMeta,
    String? baseUrlOverride,
    Dio? dioOverride,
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

    AllocatedInvoiceNumber? allocated;
    late int localInvoiceId;
    final reusedKode = (existingPrintedKode ?? '').trim();
    String finalDeviceCode = '';

    // C8: Jika blok lease habis saat perangkat sedang online, coba 1x top-up
    // sinkron sebelum menolak checkout agar transisi blok berjalan mulus.
    Future<void> runCommitTx() async {
      await db.transaction((txn) async {
        String numberToUse = reusedKode;
        if (numberToUse.isEmpty) {
          final alloc = await LocalInvoiceNumberGenerator.allocateNextNumberInTx(
            txn,
            storeId: storeId,
            effectiveNow: effectiveNow,
            baseUrl: scopedUrl,
          );
          allocated = alloc;
          numberToUse = alloc.number;
          finalDeviceCode = alloc.deviceCode;
        } else {
          final cfgRows = await txn.query(
            'local_device_config',
            columns: ['device_code'],
            where: 'base_url = ? AND store_id = ?',
            whereArgs: [scopedUrl, storeId],
            limit: 1,
          );
          finalDeviceCode = cfgRows.isNotEmpty
              ? (cfgRows.first['device_code'] ?? '').toString().toUpperCase()
              : '';
        }

        final payloadMap = buildSyncPayload(
          clientTxUuid: txUuid,
          printedKode: numberToUse,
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
          deviceCode: finalDeviceCode,
          deviceCreatedAt: deviceCreatedAt,
          kemasanSumber: cart.kemasanSumber,
          kemasanItems: cart.kemasanItems,
          items: cart.items,
          produkIdByRowId: cart.produkIdByRowId,
          clockSkewAudit: clockAuditMap,
          strippedStrictMeta: strippedStrictMeta,
        );

        final safeMemberTelp = LocalDatabase.maskPhone(cart.memberTelp);
        final safeMemberEmail = LocalDatabase.maskEmail(cart.memberEmail);

        localInvoiceId = await txn.insert('local_invoices', {
          'client_tx_uuid': txUuid,
          'base_url': scopedUrl,
          'store_id': storeId,
          'organisasi_id': organisasiId,
          'user_id': userId,
          'shift_id': shiftId,
          'device_token': deviceToken,
          'device_code': finalDeviceCode,
          'printed_kode': numberToUse,
          'server_kode': null,
          'server_invoice_id': null,
          'sales_tipe_id': cart.salesTipeId,
          'sales_tipe_nama': salesTipeNama,
          'cara_bayar_id': caraBayarId,
          'cara_bayar_nama': caraBayarNama,
          'member_id': cart.memberId,
          'member_nama': cart.memberNama,
          'member_telp': safeMemberTelp,
          'member_email': safeMemberEmail,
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

        // Antrekan auto WA & auto Email member (F2: pakai member_id tanpa simpan PII mentah)
        if (cart.memberId != null && cart.memberId! > 0) {
          final shouldQueueWa = waEnabled &&
              (cart.memberHasTelp || cart.memberTelp.trim().isNotEmpty);
          if (shouldQueueWa) {
            await txn.insert('local_notification_queue', {
              'local_invoice_id': localInvoiceId,
              'client_tx_uuid': txUuid,
              'base_url': scopedUrl,
              'store_id': storeId,
              'organisasi_id': organisasiId,
              'channel': 'wa',
              'recipient': '', // F2: kirimWA membaca nomor HP langsung dari DB server by member_id
              'payload_json': jsonEncode({'member_id': cart.memberId}),
              'status': 'queued',
              'retry_count': 0,
              'next_retry_at': null,
              'last_error': null,
              'created_at': nowMs,
              'updated_at': nowMs,
            });
          }
          final shouldQueueEmail =
              cart.memberHasEmail || cart.memberEmail.trim().isNotEmpty;
          if (shouldQueueEmail) {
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

        // Bersihkan catatan strict pending bila konversi dari confirmed-not-found strict (C3)
        await txn.delete(
          'local_strict_pending',
          where: 'client_tx_uuid = ?',
          whereArgs: [txUuid],
        );

        await LocalCartRepository.clearCartInTx(txn, storeId);
      });
    }

    try {
      await runCommitTx();
    } on SeriesLeaseExhaustedException catch (leaseErr) {
      if (ConnectivityService.instance.isOnline) {
        final renewed = await DeviceConfigService.reserveSeriesBlockIfNeeded(
          storeId: storeId,
          currentSeries: leaseErr.lastSeries,
          dateYmd: leaseErr.dateYmd,
          forceNew: true,
          dioOverride: dioOverride,
          deviceTokenOverride: deviceToken,
          baseUrlOverride: scopedUrl,
        );
        if (renewed != null && renewed.seriesEnd > 0) {
          try {
            await runCommitTx();
          } on SeriesLeaseExhaustedException catch (e2) {
            return OfflineCheckoutResult(
              success: false,
              blockedByLease: true,
              message: e2.message,
            );
          } catch (e2) {
            return OfflineCheckoutResult(
              success: false,
              message: 'Gagal menyimpan transaksi lokal: $e2',
            );
          }
        } else {
          return OfflineCheckoutResult(
            success: false,
            blockedByLease: true,
            message: leaseErr.message,
          );
        }
      } else {
        return OfflineCheckoutResult(
          success: false,
          blockedByLease: true,
          message: leaseErr.message,
        );
      }
    } catch (e, st) {
      debugPrint('[OfflineCheckoutService] ACID commit gagal: $e\n$st');
      return OfflineCheckoutResult(
        success: false,
        message: 'Gagal menyimpan transaksi lokal: $e',
      );
    }

    final committedKode = allocated?.number ?? reusedKode;
    // Fire-and-forget top-up lease blok seri bila sisa < 10 & sedang online
    if (allocated != null &&
        allocated!.needsLeaseTopUp &&
        ConnectivityService.instance.isOnline) {
      unawaited(DeviceConfigService.reserveSeriesBlockIfNeeded(
        storeId: storeId,
        currentSeries: allocated!.series,
        dateYmd: allocated!.dateYmd,
        dioOverride: dioOverride,
        deviceTokenOverride: deviceToken,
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
      printedKode: committedKode,
      finalKode: committedKode,
      gross: cart.summary.gross,
      diskon: cart.summary.diskonItem,
      ongkir: safeOngkir,
      total: grandTotal,
      nominalBayar: effectiveBayar,
      kembalian: kembalian,
      estimatedEarnPoints: estimatedEarnPts,
      remainingInLease: allocated?.remainingInLease ?? -1,
      syncStatus: 'pending',
    );
  }

  /// Jalur B: Checkout Strict Online (Voucher atau Redeem Point) — sync sinkron
  /// ke `syncOfflineInvoice` agar pemotongan kuota voucher & FIFO lot poin atomik.
  ///
  /// C3 + C4:
  /// - Jika perangkat jelas offline sebelum dikirim (`!isOnline`), kembalikan
  ///   `requestDispatched: false, isAmbiguous: false` tanpa mengunci cart.
  /// - Jika online: PERSIST UUID & payload ke `local_strict_pending` (`sending`)
  ///   SEBELUM request HTTP dikirim ke server agar bertahan melintasi app kill.
  /// - Respons karantina (`status: quarantined`) ditangani eksplisit (`isQuarantined: true`).
  /// - Kegagalan pasca-kirim tanpa kepastian server menandai `ambiguous` (`isAmbiguous: true`)
  ///   agar UI menampilkan "Status Transaksi Belum Diketahui" dan melarang strip-offline
  ///   sebelum status request pertama dipastikan.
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
    final txUuid = (existingClientTxUuid?.trim().isNotEmpty == true)
        ? existingClientTxUuid!.trim()
        : _uuidGen.v4();

    // C3: Cek pre-send — bila perangkat jelas offline sebelum request dikirim,
    // request belum pernah menyentuh server sehingga aman dibatalkan atau
    // dilepas voucher/redeem-nya dengan UUID yang sama.
    if (dioOverride == null && !ConnectivityService.instance.isOnline) {
      return OfflineCheckoutResult(
        success: false,
        isStrictOnline: true,
        isNetworkError: true,
        requestDispatched: false,
        isAmbiguous: false,
        clientTxUuid: txUuid,
        printedKode: (existingPrintedKode ?? '').trim(),
        message:
            'Perangkat sedang offline. Voucher / redeem poin memerlukan koneksi internet.',
      );
    }

    final effectiveNow = ClockService.instance.effectiveNow();
    final deviceCreatedAt = ClockService.formatWibDateTimeSql(effectiveNow);
    final deviceCreatedAtMs = effectiveNow.millisecondsSinceEpoch;

    // Alokasi nomor hanya sekali (dipertahankan pada retry untuk idempotensi)
    String printedKode = (existingPrintedKode ?? '').trim();
    String deviceCode = '';
    int remainingAfter = -1;
    if (printedKode.isEmpty) {
      Future<AllocatedInvoiceNumber> allocOnce() async {
        late AllocatedInvoiceNumber alloc;
        await db.transaction((txn) async {
          alloc = await LocalInvoiceNumberGenerator.allocateNextNumberInTx(
            txn,
            storeId: storeId,
            effectiveNow: effectiveNow,
            baseUrl: scopedUrl,
          );
        });
        return alloc;
      }

      AllocatedInvoiceNumber? alloc;
      try {
        alloc = await allocOnce();
      } on SeriesLeaseExhaustedException catch (leaseErr) {
        final renewed = await DeviceConfigService.reserveSeriesBlockIfNeeded(
          storeId: storeId,
          currentSeries: leaseErr.lastSeries,
          dateYmd: leaseErr.dateYmd,
          forceNew: true,
          dioOverride: dioOverride,
          deviceTokenOverride: deviceToken,
          baseUrlOverride: scopedUrl,
        );
        if (renewed != null && renewed.seriesEnd > 0) {
          try {
            alloc = await allocOnce();
          } on SeriesLeaseExhaustedException catch (e2) {
            return OfflineCheckoutResult(
              success: false,
              isStrictOnline: true,
              blockedByLease: true,
              clientTxUuid: txUuid,
              message: e2.message,
            );
          }
        } else {
          return OfflineCheckoutResult(
            success: false,
            isStrictOnline: true,
            blockedByLease: true,
            clientTxUuid: txUuid,
            message: leaseErr.message,
          );
        }
      }
      printedKode = alloc.number;
      deviceCode = alloc.deviceCode;
      remainingAfter = alloc.remainingInLease;
      if (alloc.needsLeaseTopUp) {
        unawaited(DeviceConfigService.reserveSeriesBlockIfNeeded(
          storeId: storeId,
          currentSeries: alloc.series,
          dateYmd: alloc.dateYmd,
          dioOverride: dioOverride,
          deviceTokenOverride: deviceToken,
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

    // C4: PERSIST UUID & payload strict ke SQLite (`local_strict_pending`)
    // SEBELUM request pertama dikirim ke server agar bertahan melintasi app kill.
    final nowBeforeSend = DateTime.now().millisecondsSinceEpoch;
    await db.insert(
      'local_strict_pending',
      {
        'client_tx_uuid': txUuid,
        'base_url': scopedUrl,
        'store_id': storeId,
        'organisasi_id': organisasiId,
        'user_id': userId,
        'shift_id': shiftId,
        'printed_kode': printedKode,
        'sales_tipe_id': cart.salesTipeId,
        'sales_tipe_nama': salesTipeNama,
        'cara_bayar_id': caraBayarId,
        'cara_bayar_nama': caraBayarNama,
        'voucher_kode': voucherKode.trim(),
        'redeem_points': redeemPoints,
        'ongkir': safeOngkir,
        'total': grandTotal,
        'nominal_bayar': effectiveBayar,
        'is_cash': isCash ? 1 : 0,
        'keterangan': keterangan.trim(),
        'status': 'sending',
        'payload_json': jsonEncode(payloadMap),
        'created_at': nowBeforeSend,
        'updated_at': nowBeforeSend,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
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
      // Cek apakah server mengirim respons JSON terstruktur (mis. 400/422 definitif vs 503 retryable)
      Map<String, dynamic>? errMap;
      if (e.response?.data is Map) {
        errMap = Map<String, dynamic>.from(e.response!.data as Map);
      } else if (e.response?.data is String) {
        try {
          final dec = jsonDecode(e.response!.data as String);
          if (dec is Map) errMap = Map<String, dynamic>.from(dec);
        } catch (_) {}
      }
      final httpCode = e.response?.statusCode ?? 0;
      if (errMap != null &&
          httpCode >= 400 &&
          httpCode < 500 &&
          errMap['success'] == false &&
          (errMap['voucher_invalid'] == true ||
              errMap['redeem_invalid'] == true ||
              errMap['status'] == 'failed_manual')) {
        await clearStrictPending(txUuid);
        return OfflineCheckoutResult(
          success: false,
          isStrictOnline: true,
          requestDispatched: true,
          isAmbiguous: false,
          voucherInvalid: errMap['voucher_invalid'] == true,
          redeemInvalid: errMap['redeem_invalid'] == true,
          clientTxUuid: txUuid,
          printedKode: printedKode,
          message:
              (errMap['message'] ?? 'Transaksi ditolak oleh server.').toString(),
        );
      }

      // C3 + C4: Gangguan pasca-kirim tanpa kepastian -> tandai ambiguous (JANGAN hapus!)
      await markStrictPendingAmbiguous(txUuid);
      return OfflineCheckoutResult(
        success: false,
        isStrictOnline: true,
        isNetworkError: true,
        requestDispatched: true,
        isAmbiguous: true,
        clientTxUuid: txUuid,
        printedKode: printedKode,
        message: (errMap?['message'] ??
                e.message ??
                'Status transaksi belum dapat dipastikan karena gangguan jaringan.')
            .toString(),
      );
    } catch (e) {
      await markStrictPendingAmbiguous(txUuid);
      return OfflineCheckoutResult(
        success: false,
        isStrictOnline: true,
        isNetworkError: true,
        requestDispatched: true,
        isAmbiguous: true,
        clientTxUuid: txUuid,
        printedKode: printedKode,
        message:
            'Terjadi gangguan setelah pembayaran dikirim ($e). Periksa status di server.',
      );
    }

    // C4: Tangani respons karantina secara eksplisit (BUKAN "Transaksi Gagal")
    final respStatus = (respMap['status'] ?? '').toString().trim();
    if (respStatus == 'quarantined' ||
        respStatus == 'quarantined_rejected' ||
        respMap['quarantined'] == true) {
      final qId = (respMap['quarantine_id'] as num?)?.toInt();
      final qStatus = (respMap['quarantine_status'] ??
              (respStatus == 'quarantined_rejected'
                  ? 'rejected'
                  : 'pending_review'))
          .toString();
      final qReasonsList = <String>[];
      if (respMap['reasons'] is List) {
        for (final r in respMap['reasons'] as List) {
          if (r is Map && r['message'] != null) {
            qReasonsList.add(r['message'].toString());
          } else if (r != null) {
            qReasonsList.add(r.toString());
          }
        }
      }
      final invSyncSt = respStatus == 'quarantined_rejected'
          ? 'quarantined_rejected'
          : 'quarantined';
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final safeMemberTelp = LocalDatabase.maskPhone(cart.memberTelp);
      final safeMemberEmail = LocalDatabase.maskEmail(cart.memberEmail);
      late int qLocalInvId;

      await db.transaction((txn) async {
        qLocalInvId = await txn.insert(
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
            'server_kode': null,
            'server_invoice_id': null,
            'sales_tipe_id': cart.salesTipeId,
            'sales_tipe_nama': salesTipeNama,
            'cara_bayar_id': caraBayarId,
            'cara_bayar_nama': caraBayarNama,
            'member_id': cart.memberId,
            'member_nama': cart.memberNama,
            'member_telp': safeMemberTelp,
            'member_email': safeMemberEmail,
            'voucher_kode': voucherKode.trim(),
            'redeem_points': redeemPoints,
            'redeem_discount': cart.summary.redeemDiscount,
            'estimated_earn_points': 0,
            'gross': cart.summary.gross,
            'diskon': cart.summary.totalDiskon,
            'ongkir': safeOngkir,
            'dpp': cart.summary.dpp,
            'pajak': cart.summary.pajak,
            'total': grandTotal,
            'nominal_bayar': effectiveBayar,
            'kembalian': 0.0,
            'keterangan': keterangan.trim(),
            'kemasan_sumber': cart.kemasanSumber,
            'strict_mode': 1,
            'device_created_at': deviceCreatedAt,
            'device_created_at_ms': deviceCreatedAtMs,
            'sync_status': invSyncSt,
            'quarantine_id': qId,
            'quarantine_status': qStatus,
            'sync_warnings': respMap['reasons'] is List
                ? jsonEncode(respMap['reasons'])
                : null,
            'last_error': (respMap['message'] ?? '').toString(),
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
            'local_invoice_id': qLocalInvId,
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

        await txn.delete(
          'local_strict_pending',
          where: 'client_tx_uuid = ?',
          whereArgs: [txUuid],
        );
        await LocalCartRepository.clearCartInTx(txn, storeId);
      });

      unawaited(SyncEngine.instance.refreshSummary());

      return OfflineCheckoutResult(
        success: false,
        isStrictOnline: true,
        requestDispatched: true,
        isAmbiguous: false,
        isQuarantined: true,
        quarantineId: qId,
        quarantineStatus: qStatus,
        quarantineReasons: qReasonsList,
        localInvoiceId: qLocalInvId,
        clientTxUuid: txUuid,
        printedKode: printedKode,
        remainingInLease: remainingAfter,
        syncStatus: invSyncSt,
        message: (respMap['message'] ??
                'Transaksi masuk karantina review supervisor.')
            .toString(),
      );
    }

    if (respMap['success'] != true) {
      // C4 + C6: Respons tanpa field success atau retryable (mis. QUARANTINE_PERSIST_FAILED)
      // dianggap ambiguous -> tetap simpan di local_strict_pending untuk verifikasi.
      final isRetryableOrMalformed = !respMap.containsKey('success') ||
          respStatus == 'failed_retryable' ||
          respMap['retryable'] == true ||
          respMap['error_code'] == 'QUARANTINE_PERSIST_FAILED';
      if (isRetryableOrMalformed) {
        await markStrictPendingAmbiguous(txUuid);
        return OfflineCheckoutResult(
          success: false,
          isStrictOnline: true,
          isNetworkError: true,
          requestDispatched: true,
          isAmbiguous: true,
          clientTxUuid: txUuid,
          printedKode: printedKode,
          message: (respMap['message'] ??
                  'Status transaksi belum dapat dipastikan di server.')
              .toString(),
        );
      }

      // Penolakan definitif server sebelum commit (mis. voucher_invalid / redeem_invalid / failed_manual)
      await clearStrictPending(txUuid);
      return OfflineCheckoutResult(
        success: false,
        isStrictOnline: true,
        requestDispatched: true,
        isAmbiguous: false,
        voucherInvalid: respMap['voucher_invalid'] == true,
        redeemInvalid: respMap['redeem_invalid'] == true,
        clientTxUuid: txUuid,
        printedKode: printedKode,
        message: (respMap['message'] ?? 'Transaksi gagal diproses server.')
            .toString(),
      );
    }

    // Server ACK sukses -> simpan catatan synced di SQLite + enqueue WA/Email + bersihkan cart & strict_pending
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
    final safeMemberTelp = LocalDatabase.maskPhone(cart.memberTelp);
    final safeMemberEmail = LocalDatabase.maskEmail(cart.memberEmail);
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
          'member_telp': safeMemberTelp,
          'member_email': safeMemberEmail,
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
        final shouldQueueWa = waEnabled &&
            (cart.memberHasTelp || cart.memberTelp.trim().isNotEmpty);
        if (shouldQueueWa) {
          await txn.insert('local_notification_queue', {
            'local_invoice_id': localInvoiceId,
            'client_tx_uuid': txUuid,
            'base_url': scopedUrl,
            'store_id': storeId,
            'organisasi_id': organisasiId,
            'channel': 'wa',
            'recipient': '', // F2: kirimWA membaca nomor HP di server by member_id
            'payload_json': jsonEncode({'member_id': cart.memberId}),
            'status': 'queued',
            'retry_count': 0,
            'next_retry_at': null,
            'last_error': null,
            'created_at': nowMs,
            'updated_at': nowMs,
          });
        }
        final shouldQueueEmail =
            cart.memberHasEmail || cart.memberEmail.trim().isNotEmpty;
        if (shouldQueueEmail) {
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

      await txn.delete(
        'local_strict_pending',
        where: 'client_tx_uuid = ?',
        whereArgs: [txUuid],
      );
      await LocalCartRepository.clearCartInTx(txn, storeId);
    });

    unawaited(SyncEngine.instance.triggerSync());

    return OfflineCheckoutResult(
      success: true,
      isStrictOnline: true,
      requestDispatched: true,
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
      remainingInLease: remainingAfter,
      syncStatus: syncStatus,
    );
  }

  /// C4: Tandai transaksi strict di `local_strict_pending` sebagai `ambiguous`.
  static Future<void> markStrictPendingAmbiguous(String clientTxUuid) async {
    final clean = clientTxUuid.trim();
    if (clean.isEmpty) return;
    try {
      final db = await LocalDatabase.instance.ensureInitialized();
      if (db == null) return;
      await db.update(
        'local_strict_pending',
        {
          'status': 'ambiguous',
          'updated_at': DateTime.now().millisecondsSinceEpoch,
        },
        where: 'client_tx_uuid = ?',
        whereArgs: [clean],
      );
    } catch (_) {}
  }

  /// C4: Muat transaksi strict yang belum terkonfirmasi untuk [storeId] (dipakai
  /// saat startup recovery setelah app crash / kill di tengah strict checkout).
  static Future<StrictPendingRecord?> loadUnverifiedStrictPending({
    required int storeId,
    required int organisasiId,
    String? baseUrl,
  }) async {
    try {
      final db = await LocalDatabase.instance.ensureInitialized();
      if (db == null) return null;
      final scopedUrl = (baseUrl ?? ApiService.baseUrl).trim();
      final rows = await db.query(
        'local_strict_pending',
        where:
            "base_url = ? AND store_id = ? AND organisasi_id = ? AND status IN ('sending', 'ambiguous')",
        whereArgs: [scopedUrl, storeId, organisasiId],
        orderBy: 'updated_at DESC',
        limit: 1,
      );
      if (rows.isEmpty) return null;
      return StrictPendingRecord.fromRow(rows.first);
    } catch (_) {
      return null;
    }
  }

  /// C4: Bersihkan record strict pending hanya setelah status terkonfirmasi.
  static Future<void> clearStrictPending(String clientTxUuid) async {
    final clean = clientTxUuid.trim();
    if (clean.isEmpty) return;
    try {
      final db = await LocalDatabase.instance.ensureInitialized();
      if (db == null) return;
      await db.delete(
        'local_strict_pending',
        where: 'client_tx_uuid = ?',
        whereArgs: [clean],
      );
    } catch (_) {}
  }

  /// C4: Catat hasil verifikasi (`cekStatusCheckout`) untuk transaksi strict
  /// yang ternyata sudah `committed` atau `quarantined` di server, lalu
  /// bersihkan `local_strict_pending` dan keranjang lokal.
  static Future<int> recordStrictOutcomeFromVerification({
    required String clientTxUuid,
    required int storeId,
    required int organisasiId,
    required Map<String, dynamic> statusRes,
    String? baseUrlOverride,
  }) async {
    final db = await LocalDatabase.instance.ensureInitialized();
    if (db == null) return 0;

    final scopedUrl = (baseUrlOverride ?? ApiService.baseUrl).trim();
    final pendingRows = await db.query(
      'local_strict_pending',
      where: 'client_tx_uuid = ?',
      whereArgs: [clientTxUuid],
      limit: 1,
    );
    final pending = pendingRows.isNotEmpty
        ? StrictPendingRecord.fromRow(pendingRows.first)
        : null;

    final isQuar = statusRes['quarantined'] == true ||
        statusRes['status'] == 'quarantined' ||
        statusRes['status'] == 'quarantined_rejected';
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final printedKode = (pending?.printedKode.isNotEmpty == true)
        ? pending!.printedKode
        : (statusRes['printed_kode'] ?? statusRes['nomor_invoice'] ?? '')
            .toString()
            .trim();
    final finalKode =
        (statusRes['nomor_invoice'] ?? statusRes['number'] ?? printedKode)
            .toString()
            .trim();
    final serverInvId = (statusRes['invoice_id'] as num?)?.toInt();
    final qId = (statusRes['quarantine_id'] as num?)?.toInt();
    final qStatus = (statusRes['quarantine_status'] ?? '').toString();
    final syncStatus = isQuar
        ? (statusRes['status'] == 'quarantined_rejected'
            ? 'quarantined_rejected'
            : 'quarantined')
        : 'synced';

    int localInvId = 0;
    await db.transaction((txn) async {
      final existing = await txn.query(
        'local_invoices',
        columns: ['local_id'],
        where: 'client_tx_uuid = ?',
        whereArgs: [clientTxUuid],
        limit: 1,
      );
      if (existing.isEmpty) {
        final payload = pending?.payload ?? const <String, dynamic>{};
        final devCreatedAt = (payload['device_created_at'] ?? '').toString();
        localInvId = await txn.insert('local_invoices', {
          'client_tx_uuid': clientTxUuid,
          'base_url': scopedUrl,
          'store_id': storeId,
          'organisasi_id': organisasiId,
          'user_id': pending?.userId ?? 0,
          'shift_id': pending?.shiftId ?? 0,
          'device_token': (payload['device_token'] ?? '').toString(),
          'device_code': (payload['device_code'] ?? '').toString(),
          'printed_kode': printedKode.isNotEmpty ? printedKode : finalKode,
          'server_kode': isQuar ? null : finalKode,
          'server_invoice_id': isQuar ? null : serverInvId,
          'sales_tipe_id': pending?.salesTipeId ?? 0,
          'sales_tipe_nama': pending?.salesTipeNama ?? '',
          'cara_bayar_id': pending?.caraBayarId ?? 0,
          'cara_bayar_nama': pending?.caraBayarNama ?? '',
          'member_id': (payload['member_id'] as num?)?.toInt(),
          'member_nama': '',
          'member_telp': '',
          'member_email': '',
          'voucher_kode': pending?.voucherKode ?? '',
          'redeem_points': pending?.redeemPoints ?? 0,
          'redeem_discount': 0.0,
          'estimated_earn_points': 0,
          'gross': (statusRes['gross'] as num?)?.toDouble() ?? 0.0,
          'diskon': (statusRes['diskon'] as num?)?.toDouble() ?? 0.0,
          'ongkir': pending?.ongkir ??
              (statusRes['ongkir'] as num?)?.toDouble() ??
              0.0,
          'dpp': 0.0,
          'pajak': 0.0,
          'total': (statusRes['total'] as num?)?.toDouble() ??
              pending?.total ??
              0.0,
          'nominal_bayar': pending?.nominalBayar ??
              (statusRes['bayar'] as num?)?.toDouble() ??
              0.0,
          'kembalian': (statusRes['kembalian'] as num?)?.toDouble() ?? 0.0,
          'keterangan': pending?.keterangan ?? '',
          'kemasan_sumber': (payload['kemasan_sumber'] ?? 'auto').toString(),
          'strict_mode': 1,
          'device_created_at': devCreatedAt.isNotEmpty
              ? devCreatedAt
              : ClockService.formatWibDateTimeSql(
                  ClockService.instance.effectiveNow(),
                ),
          'device_created_at_ms': pending?.createdAt ?? nowMs,
          'sync_status': syncStatus,
          'quarantine_id': qId,
          'quarantine_status': qStatus.isNotEmpty ? qStatus : null,
          'sync_warnings': statusRes['reasons'] is List
              ? jsonEncode(statusRes['reasons'])
              : null,
          'last_error': isQuar ? (statusRes['message'] ?? '').toString() : null,
          'synced_at': isQuar ? null : nowMs,
          'payload_json': jsonEncode(payload),
          'created_at': nowMs,
          'updated_at': nowMs,
        });
      } else {
        localInvId = (existing.first['local_id'] as num).toInt();
        await txn.update(
          'local_invoices',
          {
            'server_kode': isQuar ? null : finalKode,
            'server_invoice_id': isQuar ? null : serverInvId,
            'sync_status': syncStatus,
            'quarantine_id': qId,
            'quarantine_status': qStatus.isNotEmpty ? qStatus : null,
            'synced_at': isQuar ? null : nowMs,
            'updated_at': nowMs,
          },
          where: 'local_id = ?',
          whereArgs: [localInvId],
        );
      }

      await txn.delete(
        'local_strict_pending',
        where: 'client_tx_uuid = ?',
        whereArgs: [clientTxUuid],
      );
      await LocalCartRepository.clearCartInTx(txn, storeId);
    });

    unawaited(SyncEngine.instance.refreshSummary());
    return localInvId;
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
    Map<String, dynamic>? strippedStrictMeta,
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
      if (strippedStrictMeta != null && strippedStrictMeta.isNotEmpty)
        'stripped_strict_meta': strippedStrictMeta,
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
