import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';

import '../services/api_service.dart';
import 'clock_service.dart';
import 'engines/local_kemasan_engine.dart';
import 'engines/local_loyalty_estimator.dart';
import 'engines/local_summary_engine.dart';
import 'local_cart_repository.dart';
import 'local_database.dart';
import 'local_invoice_number_generator.dart';

class LocalInvoiceSyncInfo {
  final int localInvoiceId;
  final String clientTxUuid;
  final String printedKode;
  final String? serverKode;
  final String syncStatus;

  const LocalInvoiceSyncInfo({
    required this.localInvoiceId,
    required this.clientTxUuid,
    required this.printedKode,
    required this.serverKode,
    required this.syncStatus,
  });

  bool get isSynced =>
      syncStatus == 'synced' || syncStatus == 'synced_with_warning';

  String get effectiveKode =>
      (serverKode != null && serverKode!.trim().isNotEmpty)
          ? serverKode!.trim()
          : printedKode;
}

class LocalCheckoutResult {
  final bool success;
  final String message;
  final int localInvoiceId;
  final String clientTxUuid;
  final String printedKode;
  final String? serverKode;
  final int? serverInvoiceId;
  final bool isSynced;
  final double gross;
  final double diskonItem;
  final double redeemDiscount;
  final double total;
  final double ongkir;
  final double grandTotal;
  final double dpp;
  final double pajak;
  final double nominalBayar;
  final double kembalian;
  final String deviceCreatedAt;
  final Map<String, dynamic>? loyaltySnapshot;
  final List<Map<String, dynamic>> warnings;

  const LocalCheckoutResult({
    required this.success,
    this.message = '',
    this.localInvoiceId = 0,
    this.clientTxUuid = '',
    this.printedKode = '',
    this.serverKode,
    this.serverInvoiceId,
    this.isSynced = false,
    this.gross = 0,
    this.diskonItem = 0,
    this.redeemDiscount = 0,
    this.total = 0,
    this.ongkir = 0,
    this.grandTotal = 0,
    this.dpp = 0,
    this.pajak = 0,
    this.nominalBayar = 0,
    this.kembalian = 0,
    this.deviceCreatedAt = '',
    this.loyaltySnapshot,
    this.warnings = const [],
  });

  String get displayKode =>
      (serverKode != null && serverKode!.trim().isNotEmpty)
          ? serverKode!.trim()
          : printedKode;
}

class PreparedStrictCheckout {
  final String clientTxUuid;
  final String printedKode;
  final String deviceCode;
  final String baseUrl;
  final int storeId;
  final int organisasiId;
  final int userId;
  final int shiftId;
  final String deviceToken;
  final int salesTipeId;
  final String salesTipeNama;
  final int caraBayarId;
  final String caraBayarNama;
  final bool isCash;
  final int? memberId;
  final String memberNama;
  final String memberTelp;
  final String memberEmail;
  final String voucherKode;
  final int redeemPoints;
  final double redeemDiscount;
  final int estimatedEarnPoints;
  final double gross;
  final double diskonItem;
  final double ongkir;
  final double dpp;
  final double pajak;
  final double total;
  final double grandTotal;
  final double nominalBayar;
  final double kembalian;
  final String keterangan;
  final String kemasanSumber;
  final String deviceCreatedAt;
  final int deviceCreatedAtMs;
  final int storeWa;
  final List<Map<String, Object?>> itemRows;
  final Map<int, int> kemasanItems;
  final Map<int, String> kemasanNamesById;
  final Map<String, dynamic> payload;

  const PreparedStrictCheckout({
    required this.clientTxUuid,
    required this.printedKode,
    required this.deviceCode,
    required this.baseUrl,
    required this.storeId,
    required this.organisasiId,
    required this.userId,
    required this.shiftId,
    required this.deviceToken,
    required this.salesTipeId,
    required this.salesTipeNama,
    required this.caraBayarId,
    required this.caraBayarNama,
    required this.isCash,
    required this.memberId,
    required this.memberNama,
    required this.memberTelp,
    required this.memberEmail,
    required this.voucherKode,
    required this.redeemPoints,
    required this.redeemDiscount,
    required this.estimatedEarnPoints,
    required this.gross,
    required this.diskonItem,
    required this.ongkir,
    required this.dpp,
    required this.pajak,
    required this.total,
    required this.grandTotal,
    required this.nominalBayar,
    required this.kembalian,
    required this.keterangan,
    required this.kemasanSumber,
    required this.deviceCreatedAt,
    required this.deviceCreatedAtMs,
    required this.storeWa,
    required this.itemRows,
    required this.kemasanItems,
    required this.kemasanNamesById,
    required this.payload,
  });
}

/// Repository ACID SQLite untuk eksekusi checkout Phase 4 (Jalur A standar
/// offline `< 100ms` & Jalur B strict online voucher/redeem) serta enqueue
/// antrean notifikasi WA/Email dan log cetak (`local_print_queue`).
class LocalCheckoutRepository {
  LocalCheckoutRepository._();

  static const Uuid _uuid = Uuid();

  /// Jalur A — Transaksi Standar (`voucher.isEmpty && redeemPoints == 0`):
  /// Dalam 1 ACID SQLite transaction:
  /// 1. Alokasi nomor invoice permanen (`{storeKode}{yyMMdd}.{deviceCode}{5digit}`).
  /// 2. Simpan `local_invoices` (`sync_status = 'pending'`), `local_invoice_items`,
  ///    `local_invoice_kemasan`.
  /// 3. Masukkan ke `local_sync_queue` (`status = 'pending'`).
  /// 4. Enqueue `local_notification_queue` (auto WA jika `store.wa == 1` &
  ///    auto Email jika member punya email).
  /// 5. Kosongkan `local_cart_items`, `local_cart_meta`, `local_cart_kemasan`.
  static Future<LocalCheckoutResult> commitStandardOfflineCheckout({
    required int storeId,
    required int organisasiId,
    required int userId,
    required int shiftId,
    required int salesTipeId,
    required String salesTipeNama,
    required int caraBayarId,
    required String caraBayarNama,
    required bool isCash,
    required double nominalBayar,
    required double ongkir,
    required String keterangan,
    required String deviceToken,
    Map<String, dynamic>? liveLoyaltyConfigOverride,
    String? baseUrlOverride,
    DateTime? effectiveNowOverride,
    String? clientTxUuidOverride,
    Database? dbOverride,
  }) async {
    final db = dbOverride ?? await LocalDatabase.instance.ensureInitialized();
    if (db == null) {
      return const LocalCheckoutResult(
        success: false,
        message: 'Database lokal tidak tersedia.',
      );
    }

    final scopedUrl = (baseUrlOverride ?? ApiService.baseUrl).trim();
    final effectiveNow =
        effectiveNowOverride ?? ClockService.instance.effectiveNow();
    final deviceCreatedAt = ClockService.formatWibDateTimeSql(effectiveNow);
    final deviceCreatedAtMs = effectiveNow.millisecondsSinceEpoch;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final safeOngkir = ongkir < 0 ? 0.0 : ongkir;
    final cleanKet = keterangan.trim();

    try {
      return await db.transaction<LocalCheckoutResult>((txn) async {
        final itemRows = await txn.query(
          'local_cart_items',
          where: 'store_id = ?',
          whereArgs: [storeId],
          orderBy: 'id ASC',
        );
        if (itemRows.isEmpty) {
          return const LocalCheckoutResult(
            success: false,
            message: 'Keranjang belanja lokal kosong.',
          );
        }

        final meta = await _loadCartMeta(txn, storeId, organisasiId);
        final effectiveOrgId =
            organisasiId > 0 ? organisasiId : meta.organisasiId;
        final effectiveSalesTipeId =
            salesTipeId > 0 ? salesTipeId : meta.salesTipeId;

        final storeCfg = await _loadStoreConfigRow(txn, storeId);
        final taxPercent = (storeCfg?['tax'] as num?)?.toDouble() ?? 0.0;
        final storeWa = (storeCfg?['wa'] as num?)?.toInt() ?? 0;
        final loyaltyCfg = _resolveLoyaltyConfig(
          storeCfg?['loyalty_config_json']?.toString(),
          liveLoyaltyConfigOverride,
        );

        final kemasanBundle = await _resolveKemasanInTx(
          txn,
          storeId: storeId,
          itemRows: itemRows,
        );

        final summaryLines = <LocalSummaryLineInput>[];
        final loyaltyLines = <LocalLoyaltyCartLine>[];
        for (final row in itemRows) {
          final qty = (row['qty'] as num?)?.toInt() ?? 0;
          final hpj = (row['hpj'] as num?)?.toDouble() ?? 0.0;
          final subtotal = (row['subtotal'] as num?)?.toDouble() ?? 0.0;
          final isFree = ((row['is_free'] as num?)?.toInt() ?? 0) == 1;
          final rawSrc = (row['diskon_source'] ?? '').toString().trim();
          final src = rawSrc.isNotEmpty ? rawSrc : (isFree ? 'is_free' : 'normal');

          summaryLines.add(
            LocalSummaryLineInput(qty: qty, hpj: hpj, subtotal: subtotal),
          );
          loyaltyLines.add(
            LocalLoyaltyCartLine(
              qty: qty,
              hpj: hpj,
              subtotal: subtotal,
              isFree: isFree,
              diskonSource: src,
            ),
          );
        }

        final loyaltyEval = LocalLoyaltyEstimator.evaluate(
          items: loyaltyLines,
          config: loyaltyCfg,
          memberId: meta.memberId ?? 0,
          memberPoints: meta.memberActivePoint,
          voucherKode: '',
          requestedRedeemPoints: 0,
          strict: false,
        );

        final summary = LocalSummaryEngine.compute(
          items: summaryLines,
          taxPercent: taxPercent,
          redeemPoints: 0,
          redeemDiscount: 0.0,
          ongkir: safeOngkir,
        );

        final grandTotal = _round2(summary.grandTotal);
        final effectiveNominal = isCash ? _round2(nominalBayar) : grandTotal;
        final kembalian = isCash && grandTotal > 0
            ? math.max(0.0, _round2(effectiveNominal - grandTotal))
            : 0.0;

        // Alokasi nomor invoice secara atomik di dalam transaksi SQLite
        final allocated = await LocalInvoiceNumberGenerator.allocateNextNumberInTx(
          txn,
          storeId: storeId,
          effectiveNow: effectiveNow,
          baseUrl: scopedUrl,
        );

        final clientTxUuid = (clientTxUuidOverride?.trim().isNotEmpty == true)
            ? clientTxUuidOverride!.trim()
            : _uuid.v4();

        final payloadMap = _buildSyncPayload(
          clientTxUuid: clientTxUuid,
          kode: allocated.number,
          storeId: storeId,
          organisasiId: effectiveOrgId,
          userId: userId,
          salesTipeId: effectiveSalesTipeId,
          caraBayarId: caraBayarId,
          memberId: meta.memberId,
          voucher: '',
          redeemPoints: 0,
          nominalBayar: effectiveNominal,
          ongkir: safeOngkir,
          keterangan: cleanKet,
          deviceToken: deviceToken,
          deviceCode: allocated.deviceCode,
          strictMode: false,
          deviceCreatedAt: deviceCreatedAt,
          kemasanSumber: kemasanBundle.result.sumber,
          kemasanItems: kemasanBundle.result.items,
          itemRows: itemRows,
        );

        final localInvoiceId = await txn.insert('local_invoices', {
          'client_tx_uuid': clientTxUuid,
          'base_url': scopedUrl,
          'store_id': storeId,
          'organisasi_id': effectiveOrgId,
          'user_id': userId,
          'shift_id': shiftId,
          'device_token': deviceToken,
          'device_code': allocated.deviceCode,
          'printed_kode': allocated.number,
          'server_kode': null,
          'server_invoice_id': null,
          'sales_tipe_id': effectiveSalesTipeId,
          'sales_tipe_nama': salesTipeNama,
          'cara_bayar_id': caraBayarId,
          'cara_bayar_nama': caraBayarNama,
          'member_id': meta.memberId,
          'member_nama': meta.memberNama,
          'member_telp': meta.memberTelp,
          'member_email': meta.memberEmail,
          'voucher_kode': '',
          'redeem_points': 0,
          'redeem_discount': 0.0,
          'estimated_earn_points': loyaltyEval.pointsEarned,
          'server_earn_points': null,
          'gross': _round2(summary.gross),
          'diskon': _round2(summary.diskon),
          'ongkir': _round2(safeOngkir),
          'dpp': _round2(summary.dpp),
          'pajak': _round2(summary.pajak),
          'total': grandTotal,
          'nominal_bayar': effectiveNominal,
          'kembalian': kembalian,
          'keterangan': cleanKet,
          'kemasan_sumber': kemasanBundle.result.sumber,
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
          'created_at': nowMs,
          'updated_at': nowMs,
        });

        await _insertInvoiceChildrenInTx(
          txn,
          localInvoiceId: localInvoiceId,
          itemRows: itemRows,
          kemasanItems: kemasanBundle.result.items,
          kemasanNamesById: kemasanBundle.namesById,
        );

        // Enqueue ke local_sync_queue (FIFO)
        await txn.insert('local_sync_queue', {
          'local_invoice_id': localInvoiceId,
          'client_tx_uuid': clientTxUuid,
          'base_url': scopedUrl,
          'store_id': storeId,
          'status': 'pending',
          'retry_count': 0,
          'next_retry_at': null,
          'last_error': null,
          'created_at': nowMs,
          'updated_at': nowMs,
        });

        // Enqueue auto WA & auto Email
        await _enqueueAutoNotificationsInTx(
          txn,
          localInvoiceId: localInvoiceId,
          clientTxUuid: clientTxUuid,
          baseUrl: scopedUrl,
          storeId: storeId,
          organisasiId: effectiveOrgId,
          storeWa: storeWa,
          memberId: meta.memberId,
          memberNama: meta.memberNama,
          memberTelp: meta.memberTelp,
          memberEmail: meta.memberEmail,
          nowMs: nowMs,
        );

        // Bersihkan seluruh keranjang lokal secara atomik
        await _clearCartInTx(txn, storeId);

        // Bangun snapshot estimasi loyalty untuk dialog sukses, print, & share
        Map<String, dynamic>? loyaltySnapshot;
        if (loyaltyCfg.isActive && meta.memberId != null && meta.memberId! > 0) {
          final estEarn = loyaltyEval.pointsEarned;
          loyaltySnapshot = {
            'is_active': true,
            'is_retur': false,
            'is_estimated': true,
            'point_earned': estEarn,
            'point_redeemed': 0,
            'point_discount': 0.0,
            'active_points': meta.memberActivePoint + estEarn,
            if (estEarn > 0)
              'status_note': 'Estimasi poin (diproses saat sync)',
          };
        }

        return LocalCheckoutResult(
          success: true,
          localInvoiceId: localInvoiceId,
          clientTxUuid: clientTxUuid,
          printedKode: allocated.number,
          isSynced: false,
          gross: _round2(summary.gross),
          diskonItem: _round2(summary.diskon),
          redeemDiscount: 0.0,
          total: _round2(summary.total),
          ongkir: _round2(safeOngkir),
          grandTotal: grandTotal,
          dpp: _round2(summary.dpp),
          pajak: _round2(summary.pajak),
          nominalBayar: effectiveNominal,
          kembalian: kembalian,
          deviceCreatedAt: deviceCreatedAt,
          loyaltySnapshot: loyaltySnapshot,
        );
      });
    } catch (e, st) {
      debugPrint(
        '[LocalCheckoutRepository] commitStandardOfflineCheckout error: $e\n$st',
      );
      return LocalCheckoutResult(
        success: false,
        message: 'Gagal menyimpan transaksi lokal: $e',
      );
    }
  }

  /// Jalur B (Tahap 1) — Persiapan payload transaksi Strict Online
  /// (`voucher.isNotEmpty || redeemPoints > 0`):
  /// Mengalokasikan `client_tx_uuid` & nomor invoice permanen secara atomik
  /// (dipertahankan lintas retry agar idempotent di server), TANPA menghapus
  /// `local_cart_*` sebelum server mengonfirmasi ACK.
  static Future<PreparedStrictCheckout?> prepareStrictOnlineCheckout({
    required int storeId,
    required int organisasiId,
    required int userId,
    required int shiftId,
    required int salesTipeId,
    required String salesTipeNama,
    required int caraBayarId,
    required String caraBayarNama,
    required bool isCash,
    required double nominalBayar,
    required double ongkir,
    required String keterangan,
    required String deviceToken,
    required String voucherKode,
    required int redeemPoints,
    Map<String, dynamic>? liveLoyaltyConfigOverride,
    String? baseUrlOverride,
    DateTime? effectiveNowOverride,
    String? clientTxUuidOverride,
    Database? dbOverride,
  }) async {
    final db = dbOverride ?? await LocalDatabase.instance.ensureInitialized();
    if (db == null) return null;

    final scopedUrl = (baseUrlOverride ?? ApiService.baseUrl).trim();
    final effectiveNow =
        effectiveNowOverride ?? ClockService.instance.effectiveNow();
    final deviceCreatedAt = ClockService.formatWibDateTimeSql(effectiveNow);
    final deviceCreatedAtMs = effectiveNow.millisecondsSinceEpoch;
    final safeOngkir = ongkir < 0 ? 0.0 : ongkir;
    final cleanKet = keterangan.trim();
    final cleanVoucher = voucherKode.trim();
    final safeRedeem = redeemPoints < 0 ? 0 : redeemPoints;

    return db.transaction<PreparedStrictCheckout?>((txn) async {
      final itemRows = await txn.query(
        'local_cart_items',
        where: 'store_id = ?',
        whereArgs: [storeId],
        orderBy: 'id ASC',
      );
      if (itemRows.isEmpty) return null;

      final meta = await _loadCartMeta(txn, storeId, organisasiId);
      final effectiveOrgId =
          organisasiId > 0 ? organisasiId : meta.organisasiId;
      final effectiveSalesTipeId =
          salesTipeId > 0 ? salesTipeId : meta.salesTipeId;

      final storeCfg = await _loadStoreConfigRow(txn, storeId);
      final taxPercent = (storeCfg?['tax'] as num?)?.toDouble() ?? 0.0;
      final storeWa = (storeCfg?['wa'] as num?)?.toInt() ?? 0;
      final loyaltyCfg = _resolveLoyaltyConfig(
        storeCfg?['loyalty_config_json']?.toString(),
        liveLoyaltyConfigOverride,
      );

      final kemasanBundle = await _resolveKemasanInTx(
        txn,
        storeId: storeId,
        itemRows: itemRows,
      );

      final summaryLines = <LocalSummaryLineInput>[];
      final loyaltyLines = <LocalLoyaltyCartLine>[];
      for (final row in itemRows) {
        final qty = (row['qty'] as num?)?.toInt() ?? 0;
        final hpj = (row['hpj'] as num?)?.toDouble() ?? 0.0;
        final subtotal = (row['subtotal'] as num?)?.toDouble() ?? 0.0;
        final isFree = ((row['is_free'] as num?)?.toInt() ?? 0) == 1;
        final rawSrc = (row['diskon_source'] ?? '').toString().trim();
        final src = rawSrc.isNotEmpty ? rawSrc : (isFree ? 'is_free' : 'normal');

        summaryLines.add(
          LocalSummaryLineInput(qty: qty, hpj: hpj, subtotal: subtotal),
        );
        loyaltyLines.add(
          LocalLoyaltyCartLine(
            qty: qty,
            hpj: hpj,
            subtotal: subtotal,
            isFree: isFree,
            diskonSource: src,
          ),
        );
      }

      final loyaltyEval = LocalLoyaltyEstimator.evaluate(
        items: loyaltyLines,
        config: loyaltyCfg,
        memberId: meta.memberId ?? 0,
        memberPoints: meta.memberActivePoint,
        voucherKode: cleanVoucher,
        requestedRedeemPoints: safeRedeem,
        strict: false,
      );

      final effectiveRedeemPoints =
          safeRedeem > 0 ? safeRedeem : loyaltyEval.redeemPoints;
      final effectiveRedeemDiscount = effectiveRedeemPoints > 0 &&
              loyaltyCfg.redeemValuePerPoint > 0
          ? _round2(effectiveRedeemPoints * loyaltyCfg.redeemValuePerPoint)
          : loyaltyEval.redeemDiscount;

      final summary = LocalSummaryEngine.compute(
        items: summaryLines,
        taxPercent: taxPercent,
        redeemPoints: effectiveRedeemPoints,
        redeemDiscount: effectiveRedeemDiscount,
        ongkir: safeOngkir,
      );

      final grandTotal = _round2(summary.grandTotal);
      final effectiveNominal = isCash ? _round2(nominalBayar) : grandTotal;
      final kembalian = isCash && grandTotal > 0
          ? math.max(0.0, _round2(effectiveNominal - grandTotal))
          : 0.0;

      final allocated = await LocalInvoiceNumberGenerator.allocateNextNumberInTx(
        txn,
        storeId: storeId,
        effectiveNow: effectiveNow,
        baseUrl: scopedUrl,
      );

      final clientTxUuid = (clientTxUuidOverride?.trim().isNotEmpty == true)
          ? clientTxUuidOverride!.trim()
          : _uuid.v4();

      final payload = _buildSyncPayload(
        clientTxUuid: clientTxUuid,
        kode: allocated.number,
        storeId: storeId,
        organisasiId: effectiveOrgId,
        userId: userId,
        salesTipeId: effectiveSalesTipeId,
        caraBayarId: caraBayarId,
        memberId: meta.memberId,
        voucher: cleanVoucher,
        redeemPoints: effectiveRedeemPoints,
        nominalBayar: effectiveNominal,
        ongkir: safeOngkir,
        keterangan: cleanKet,
        deviceToken: deviceToken,
        deviceCode: allocated.deviceCode,
        strictMode: true,
        deviceCreatedAt: deviceCreatedAt,
        kemasanSumber: kemasanBundle.result.sumber,
        kemasanItems: kemasanBundle.result.items,
        itemRows: itemRows,
      );

      return PreparedStrictCheckout(
        clientTxUuid: clientTxUuid,
        printedKode: allocated.number,
        deviceCode: allocated.deviceCode,
        baseUrl: scopedUrl,
        storeId: storeId,
        organisasiId: effectiveOrgId,
        userId: userId,
        shiftId: shiftId,
        deviceToken: deviceToken,
        salesTipeId: effectiveSalesTipeId,
        salesTipeNama: salesTipeNama,
        caraBayarId: caraBayarId,
        caraBayarNama: caraBayarNama,
        isCash: isCash,
        memberId: meta.memberId,
        memberNama: meta.memberNama,
        memberTelp: meta.memberTelp,
        memberEmail: meta.memberEmail,
        voucherKode: cleanVoucher,
        redeemPoints: effectiveRedeemPoints,
        redeemDiscount: effectiveRedeemDiscount,
        estimatedEarnPoints: loyaltyEval.pointsEarned,
        gross: _round2(summary.gross),
        diskonItem: _round2(summary.diskon),
        ongkir: _round2(safeOngkir),
        dpp: _round2(summary.dpp),
        pajak: _round2(summary.pajak),
        total: _round2(summary.total),
        grandTotal: grandTotal,
        nominalBayar: effectiveNominal,
        kembalian: kembalian,
        keterangan: cleanKet,
        kemasanSumber: kemasanBundle.result.sumber,
        deviceCreatedAt: deviceCreatedAt,
        deviceCreatedAtMs: deviceCreatedAtMs,
        storeWa: storeWa,
        itemRows: itemRows,
        kemasanItems: kemasanBundle.result.items,
        kemasanNamesById: kemasanBundle.namesById,
        payload: payload,
      );
    });
  }

  /// Jalur B (Tahap 2) — Setelah `syncOfflineInvoice (strict_mode = 1)` ACK sukses:
  /// Simpan `local_invoices` (`sync_status = 'synced'` / `'synced_with_warning'`),
  /// `local_invoice_items`, `local_invoice_kemasan`, enqueue auto WA/Email ke
  /// `local_notification_queue`, perbarui cache poin member, & hapus `local_cart_*`.
  static Future<LocalCheckoutResult> commitStrictOnlineSuccess({
    required PreparedStrictCheckout prepared,
    required Map<String, dynamic> serverResponse,
    Database? dbOverride,
  }) async {
    final db = dbOverride ?? await LocalDatabase.instance.ensureInitialized();
    if (db == null) {
      return const LocalCheckoutResult(
        success: false,
        message: 'Database lokal tidak tersedia.',
      );
    }

    final rawFinalKode = (serverResponse['final_kode'] ??
            serverResponse['number'] ??
            serverResponse['nomor_invoice'] ??
            '')
        .toString()
        .trim();
    final finalKode =
        rawFinalKode.isNotEmpty ? rawFinalKode : prepared.printedKode;
    final serverInvoiceId =
        (serverResponse['invoice_id'] as num?)?.toInt();

    final warnings = <Map<String, dynamic>>[];
    if (serverResponse['warnings'] is List) {
      for (final w in serverResponse['warnings'] as List) {
        if (w is Map) warnings.add(Map<String, dynamic>.from(w));
      }
    }
    final statusStr = (serverResponse['status'] ?? '').toString().trim();
    final syncStatus = (statusStr == 'synced_with_warning' || warnings.isNotEmpty)
        ? 'synced_with_warning'
        : 'synced';
    final warningsJson = warnings.isNotEmpty ? jsonEncode(warnings) : null;

    final Map<String, dynamic>? loyaltySnapshot =
        serverResponse['loyalty'] is Map
            ? Map<String, dynamic>.from(serverResponse['loyalty'] as Map)
            : null;
    final serverEarnPoints =
        (loyaltySnapshot?['point_earned'] as num?)?.toInt();
    final serverRedeemPoints =
        (loyaltySnapshot?['point_redeemed'] as num?)?.toInt() ??
            prepared.redeemPoints;
    final serverRedeemDiscount =
        (loyaltySnapshot?['point_discount'] as num?)?.toDouble() ??
            prepared.redeemDiscount;
    final serverActivePoints =
        (loyaltySnapshot?['active_points'] as num?)?.toInt();

    final serverGross =
        (serverResponse['gross'] as num?)?.toDouble() ?? prepared.gross;
    final serverDiskon = (serverResponse['diskon'] as num?)?.toDouble() ??
        _round2(prepared.diskonItem + serverRedeemDiscount);
    final serverTotal =
        (serverResponse['total'] as num?)?.toDouble() ?? prepared.grandTotal;
    final serverBayar =
        (serverResponse['bayar'] as num?)?.toDouble() ?? prepared.nominalBayar;
    final serverKembalian =
        (serverResponse['kembalian'] as num?)?.toDouble() ?? prepared.kembalian;

    final nowMs = DateTime.now().millisecondsSinceEpoch;

    try {
      final localInvoiceId = await db.transaction<int>((txn) async {
        // Idempotent guard bila pernah tersimpan lokal sebelumnya
        final existing = await txn.query(
          'local_invoices',
          columns: ['local_id'],
          where: 'client_tx_uuid = ?',
          whereArgs: [prepared.clientTxUuid],
          limit: 1,
        );

        int invoiceRowId;
        if (existing.isNotEmpty) {
          invoiceRowId = (existing.first['local_id'] as num).toInt();
          await txn.update(
            'local_invoices',
            {
              'server_kode': finalKode,
              'server_invoice_id': serverInvoiceId,
              'server_earn_points': serverEarnPoints,
              'sync_status': syncStatus,
              'sync_warnings': warningsJson,
              'synced_at': nowMs,
              'updated_at': nowMs,
            },
            where: 'local_id = ?',
            whereArgs: [invoiceRowId],
          );
        } else {
          invoiceRowId = await txn.insert('local_invoices', {
            'client_tx_uuid': prepared.clientTxUuid,
            'base_url': prepared.baseUrl,
            'store_id': prepared.storeId,
            'organisasi_id': prepared.organisasiId,
            'user_id': prepared.userId,
            'shift_id': prepared.shiftId,
            'device_token': prepared.deviceToken,
            'device_code': prepared.deviceCode,
            'printed_kode': prepared.printedKode,
            'server_kode': finalKode,
            'server_invoice_id': serverInvoiceId,
            'sales_tipe_id': prepared.salesTipeId,
            'sales_tipe_nama': prepared.salesTipeNama,
            'cara_bayar_id': prepared.caraBayarId,
            'cara_bayar_nama': prepared.caraBayarNama,
            'member_id': prepared.memberId,
            'member_nama': prepared.memberNama,
            'member_telp': prepared.memberTelp,
            'member_email': prepared.memberEmail,
            'voucher_kode': prepared.voucherKode,
            'redeem_points': serverRedeemPoints,
            'redeem_discount': serverRedeemDiscount,
            'estimated_earn_points': prepared.estimatedEarnPoints,
            'server_earn_points': serverEarnPoints,
            'gross': serverGross,
            'diskon': serverDiskon,
            'ongkir': prepared.ongkir,
            'dpp': prepared.dpp,
            'pajak': prepared.pajak,
            'total': serverTotal,
            'nominal_bayar': serverBayar,
            'kembalian': serverKembalian,
            'keterangan': prepared.keterangan,
            'kemasan_sumber': prepared.kemasanSumber,
            'strict_mode': 1,
            'device_created_at': prepared.deviceCreatedAt,
            'device_created_at_ms': prepared.deviceCreatedAtMs,
            'sync_status': syncStatus,
            'sync_warnings': warningsJson,
            'retry_count': 0,
            'next_retry_at': null,
            'last_error': null,
            'synced_at': nowMs,
            'payload_json': jsonEncode(prepared.payload),
            'created_at': nowMs,
            'updated_at': nowMs,
          });

          await _insertInvoiceChildrenInTx(
            txn,
            localInvoiceId: invoiceRowId,
            itemRows: prepared.itemRows,
            kemasanItems: prepared.kemasanItems,
            kemasanNamesById: prepared.kemasanNamesById,
          );

          await _enqueueAutoNotificationsInTx(
            txn,
            localInvoiceId: invoiceRowId,
            clientTxUuid: prepared.clientTxUuid,
            baseUrl: prepared.baseUrl,
            storeId: prepared.storeId,
            organisasiId: prepared.organisasiId,
            storeWa: prepared.storeWa,
            memberId: prepared.memberId,
            memberNama: prepared.memberNama,
            memberTelp: prepared.memberTelp,
            memberEmail: prepared.memberEmail,
            nowMs: nowMs,
          );
        }

        // Sinkronkan saldo poin aktif member di cache lokal
        if (prepared.memberId != null &&
            prepared.memberId! > 0 &&
            serverActivePoints != null) {
          await txn.update(
            'local_members',
            {'active_point': math.max(0, serverActivePoints)},
            where: 'organisasi_id = ? AND dim_bp_id = ?',
            whereArgs: [prepared.organisasiId, prepared.memberId],
          );
        }

        await _clearCartInTx(txn, prepared.storeId);
        return invoiceRowId;
      });

      return LocalCheckoutResult(
        success: true,
        localInvoiceId: localInvoiceId,
        clientTxUuid: prepared.clientTxUuid,
        printedKode: prepared.printedKode,
        serverKode: finalKode,
        serverInvoiceId: serverInvoiceId,
        isSynced: true,
        gross: serverGross,
        diskonItem: prepared.diskonItem,
        redeemDiscount: serverRedeemDiscount,
        total: prepared.total,
        ongkir: prepared.ongkir,
        grandTotal: serverTotal,
        dpp: prepared.dpp,
        pajak: prepared.pajak,
        nominalBayar: serverBayar,
        kembalian: serverKembalian,
        deviceCreatedAt: prepared.deviceCreatedAt,
        loyaltySnapshot: loyaltySnapshot,
        warnings: warnings,
      );
    } catch (e, st) {
      debugPrint(
        '[LocalCheckoutRepository] commitStrictOnlineSuccess error: $e\n$st',
      );
      // Server sudah commit; tetap kembalikan sukses agar kasir tahu transaksi tercatat
      return LocalCheckoutResult(
        success: true,
        localInvoiceId: 0,
        clientTxUuid: prepared.clientTxUuid,
        printedKode: prepared.printedKode,
        serverKode: finalKode,
        serverInvoiceId: serverInvoiceId,
        isSynced: true,
        gross: serverGross,
        diskonItem: prepared.diskonItem,
        redeemDiscount: serverRedeemDiscount,
        total: prepared.total,
        ongkir: prepared.ongkir,
        grandTotal: serverTotal,
        dpp: prepared.dpp,
        pajak: prepared.pajak,
        nominalBayar: serverBayar,
        kembalian: serverKembalian,
        deviceCreatedAt: prepared.deviceCreatedAt,
        loyaltySnapshot: loyaltySnapshot,
        warnings: warnings,
      );
    }
  }

  /// Antrekan pengiriman Email manual dari `SendInvoiceEmailDialog` ke
  /// `local_notification_queue` agar otomatis terkirim oleh `SyncEngine`
  /// setelah invoice di-ACK server (dengan `server_kode` / `-R1` final).
  static Future<bool> enqueueManualEmail({
    required int localInvoiceId,
    required String clientTxUuid,
    required int storeId,
    required int organisasiId,
    required String email,
    int memberId = 0,
    String memberNama = '',
    String? baseUrlOverride,
    Database? dbOverride,
  }) async {
    final cleanEmail = email.trim();
    if (localInvoiceId <= 0 || cleanEmail.isEmpty) return false;
    final db = dbOverride ?? await LocalDatabase.instance.ensureInitialized();
    if (db == null) return false;

    final scopedUrl = (baseUrlOverride ?? ApiService.baseUrl).trim();
    final nowMs = DateTime.now().millisecondsSinceEpoch;

    try {
      // Hindari duplikasi baris antrean identik yang masih aktif
      final existing = await db.query(
        'local_notification_queue',
        columns: ['id'],
        where:
            "local_invoice_id = ? AND channel = 'email' AND LOWER(recipient) = LOWER(?) AND status IN ('queued', 'sending', 'failed_retryable')",
        whereArgs: [localInvoiceId, cleanEmail],
        limit: 1,
      );
      if (existing.isNotEmpty) {
        return true;
      }

      await db.insert('local_notification_queue', {
        'local_invoice_id': localInvoiceId,
        'client_tx_uuid': clientTxUuid,
        'base_url': scopedUrl,
        'store_id': storeId,
        'organisasi_id': organisasiId,
        'channel': 'email',
        'recipient': cleanEmail,
        'payload_json': jsonEncode({
          'member_id': memberId,
          'email': cleanEmail,
          'nama': memberNama.trim(),
          'auto': false,
        }),
        'status': 'queued',
        'retry_count': 0,
        'next_retry_at': null,
        'last_error': null,
        'created_at': nowMs,
        'updated_at': nowMs,
      });
      return true;
    } catch (e) {
      debugPrint('[LocalCheckoutRepository] enqueueManualEmail error: $e');
      return false;
    }
  }

  /// Catat event cetak thermal ke `local_print_queue` untuk disinkronkan ke
  /// `trackPrint` setelah invoice di-ACK server.
  static Future<bool> enqueuePrintLog({
    required int localInvoiceId,
    required String clientTxUuid,
    required int storeId,
    required int organisasiId,
    required int userId,
    String printType = 'customer',
    String? printedAt,
    String? baseUrlOverride,
    Database? dbOverride,
  }) async {
    if (localInvoiceId <= 0) return false;
    final db = dbOverride ?? await LocalDatabase.instance.ensureInitialized();
    if (db == null) return false;

    final scopedUrl = (baseUrlOverride ?? ApiService.baseUrl).trim();
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final resolvedPrintedAt = (printedAt != null && printedAt.trim().isNotEmpty)
        ? printedAt.trim()
        : ClockService.formatWibDateTimeSql(ClockService.instance.effectiveNow());

    try {
      await db.insert('local_print_queue', {
        'local_invoice_id': localInvoiceId,
        'client_tx_uuid': clientTxUuid,
        'base_url': scopedUrl,
        'store_id': storeId,
        'organisasi_id': organisasiId,
        'user_id': userId,
        'print_type': printType,
        'printed_at': resolvedPrintedAt,
        'status': 'queued',
        'retry_count': 0,
        'next_retry_at': null,
        'last_error': null,
        'created_at': nowMs,
        'updated_at': nowMs,
      });
      return true;
    } catch (e) {
      debugPrint('[LocalCheckoutRepository] enqueuePrintLog error: $e');
      return false;
    }
  }

  /// Ambil status sinkronisasi terkini untuk `localInvoiceId`.
  static Future<LocalInvoiceSyncInfo?> getInvoiceSyncInfo(
    int localInvoiceId, {
    Database? dbOverride,
  }) async {
    if (localInvoiceId <= 0) return null;
    final db = dbOverride ?? await LocalDatabase.instance.ensureInitialized();
    if (db == null) return null;

    try {
      final rows = await db.query(
        'local_invoices',
        columns: [
          'local_id',
          'client_tx_uuid',
          'printed_kode',
          'server_kode',
          'sync_status',
        ],
        where: 'local_id = ?',
        whereArgs: [localInvoiceId],
        limit: 1,
      );
      if (rows.isEmpty) return null;
      final r = rows.first;
      return LocalInvoiceSyncInfo(
        localInvoiceId: (r['local_id'] as num).toInt(),
        clientTxUuid: (r['client_tx_uuid'] ?? '').toString(),
        printedKode: (r['printed_kode'] ?? '').toString(),
        serverKode: r['server_kode']?.toString(),
        syncStatus: (r['sync_status'] ?? 'pending').toString(),
      );
    } catch (_) {
      return null;
    }
  }

  // ============================================================
  // INTERNAL HELPERS
  // ============================================================

  static Future<LocalCartMeta> _loadCartMeta(
    DatabaseExecutor db,
    int storeId,
    int fallbackOrgId,
  ) async {
    final rows = await db.query(
      'local_cart_meta',
      where: 'store_id = ?',
      whereArgs: [storeId],
      limit: 1,
    );
    if (rows.isEmpty) {
      return LocalCartMeta(storeId: storeId, organisasiId: fallbackOrgId);
    }
    return LocalCartMeta.fromRow(rows.first);
  }

  static Future<Map<String, Object?>?> _loadStoreConfigRow(
    DatabaseExecutor db,
    int storeId,
  ) async {
    final rows = await db.query(
      'local_store_config',
      where: 'store_id = ?',
      whereArgs: [storeId],
      limit: 1,
    );
    return rows.isNotEmpty ? rows.first : null;
  }

  static LocalLoyaltyConfig _resolveLoyaltyConfig(
    String? rawJson,
    Map<String, dynamic>? liveOverride,
  ) {
    if (liveOverride != null && liveOverride.isNotEmpty) {
      return LocalLoyaltyConfig.fromMap(liveOverride);
    }
    if (rawJson != null && rawJson.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(rawJson);
        if (decoded is Map) {
          return LocalLoyaltyConfig.fromMap(Map<String, dynamic>.from(decoded));
        }
      } catch (_) {}
    }
    return const LocalLoyaltyConfig();
  }

  static Future<({LocalKemasanResult result, Map<int, String> namesById})>
      _resolveKemasanInTx(
    DatabaseExecutor db, {
    required int storeId,
    required List<Map<String, Object?>> itemRows,
  }) async {
    final cartLines = itemRows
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
    );
    final options = optionRows.map(LocalKemasanOption.fromRow).toList();
    final namesById = {
      for (final o in options) o.kemasanProdukId: o.nama,
    };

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

    return (result: resolved, namesById: namesById);
  }

  static Map<String, dynamic> _buildSyncPayload({
    required String clientTxUuid,
    required String kode,
    required int storeId,
    required int organisasiId,
    required int userId,
    required int salesTipeId,
    required int caraBayarId,
    required int? memberId,
    required String voucher,
    required int redeemPoints,
    required double nominalBayar,
    required double ongkir,
    required String keterangan,
    required String deviceToken,
    required String deviceCode,
    required bool strictMode,
    required String deviceCreatedAt,
    required String kemasanSumber,
    required Map<int, int> kemasanItems,
    required List<Map<String, Object?>> itemRows,
  }) {
    final payload = <String, dynamic>{
      'client_tx_uuid': clientTxUuid,
      'kode': kode,
      'printed_kode': kode,
      'store_id': storeId,
      'organisasi_id': organisasiId,
      'user_id': userId,
      'sales_tipe_id': salesTipeId,
      'cara_bayar_id': caraBayarId,
      if (memberId != null && memberId > 0) 'member_id': memberId,
      'voucher': voucher,
      'redeem_points': redeemPoints,
      'nominal_bayar': nominalBayar,
      'ongkir': ongkir,
      'keterangan': keterangan,
      'device_token': deviceToken,
      'device_code': deviceCode,
      'strict_mode': strictMode ? 1 : 0,
      'device_created_at': deviceCreatedAt,
      'kemasan_sumber': kemasanSumber,
      'items': [
        for (final r in itemRows)
          {
            'dim_produk_id': (r['dim_produk_id'] as num?)?.toInt() ?? 0,
            'kode': (r['kode'] ?? '').toString(),
            'qty': (r['qty'] as num?)?.toInt() ?? 0,
            'hpj': (r['hpj'] as num?)?.toDouble() ?? 0.0,
            'diskon_persen': (r['diskon_persen'] as num?)?.toDouble() ?? 0.0,
            'diskon_nominal': (r['diskon_nominal'] as num?)?.toDouble() ?? 0.0,
            'subtotal': (r['subtotal'] as num?)?.toDouble() ?? 0.0,
            'diskon_source': (r['diskon_source'] ?? 'normal').toString(),
            'packages_notes': (r['packages_notes'] ?? '').toString(),
            'package_addon_harga':
                (r['package_addon_harga'] as num?)?.toDouble() ?? 0.0,
            'keterangan': (r['keterangan'] ?? '').toString(),
            'is_free': (r['is_free'] as num?)?.toInt() ?? 0,
            'free_reason': r['free_reason'],
          },
      ],
    };

    // Untuk manual override, SELALU sertakan key `kemasan` (array kosong = eksplisit "tanpa box").
    // Untuk auto, sertakan jika ada hasil hitungan lokal; jika kosong, biarkan server fallback auto.
    if (kemasanSumber == 'manual' || kemasanItems.isNotEmpty) {
      payload['kemasan'] = [
        for (final entry in kemasanItems.entries)
          {
            'kemasan_produk_id': entry.key,
            'qty': entry.value,
          },
      ];
    }

    return payload;
  }

  static Future<void> _insertInvoiceChildrenInTx(
    Transaction txn, {
    required int localInvoiceId,
    required List<Map<String, Object?>> itemRows,
    required Map<int, int> kemasanItems,
    required Map<int, String> kemasanNamesById,
  }) async {
    for (final r in itemRows) {
      await txn.insert('local_invoice_items', {
        'local_invoice_id': localInvoiceId,
        'dim_produk_id': (r['dim_produk_id'] as num?)?.toInt() ?? 0,
        'kode': (r['kode'] ?? '').toString(),
        'nama': (r['nama'] ?? '').toString(),
        'qty': (r['qty'] as num?)?.toInt() ?? 0,
        'hpj': (r['hpj'] as num?)?.toDouble() ?? 0.0,
        'package_addon_harga':
            (r['package_addon_harga'] as num?)?.toDouble() ?? 0.0,
        'packages_notes': (r['packages_notes'] ?? '').toString(),
        'keterangan': (r['keterangan'] ?? '').toString(),
        'diskon_persen': (r['diskon_persen'] as num?)?.toDouble() ?? 0.0,
        'diskon_nominal': (r['diskon_nominal'] as num?)?.toDouble() ?? 0.0,
        'subtotal': (r['subtotal'] as num?)?.toDouble() ?? 0.0,
        'is_free': (r['is_free'] as num?)?.toInt() ?? 0,
        'free_reason': r['free_reason'],
        'diskon_source': (r['diskon_source'] ?? 'normal').toString(),
      });
    }

    for (final entry in kemasanItems.entries) {
      if (entry.key <= 0 || entry.value <= 0) continue;
      await txn.insert('local_invoice_kemasan', {
        'local_invoice_id': localInvoiceId,
        'kemasan_produk_id': entry.key,
        'nama': kemasanNamesById[entry.key] ?? '',
        'qty': entry.value,
      });
    }
  }

  static Future<void> _enqueueAutoNotificationsInTx(
    Transaction txn, {
    required int localInvoiceId,
    required String clientTxUuid,
    required String baseUrl,
    required int storeId,
    required int organisasiId,
    required int storeWa,
    required int? memberId,
    required String memberNama,
    required String memberTelp,
    required String memberEmail,
    required int nowMs,
  }) async {
    if (memberId == null || memberId <= 0) return;

    if (storeWa == 1) {
      await txn.insert('local_notification_queue', {
        'local_invoice_id': localInvoiceId,
        'client_tx_uuid': clientTxUuid,
        'base_url': baseUrl,
        'store_id': storeId,
        'organisasi_id': organisasiId,
        'channel': 'wa',
        'recipient': memberTelp.trim(),
        'payload_json': jsonEncode({
          'member_id': memberId,
          'auto': true,
        }),
        'status': 'queued',
        'retry_count': 0,
        'next_retry_at': null,
        'last_error': null,
        'created_at': nowMs,
        'updated_at': nowMs,
      });
    }

    final cleanEmail = memberEmail.trim();
    if (cleanEmail.isNotEmpty) {
      await txn.insert('local_notification_queue', {
        'local_invoice_id': localInvoiceId,
        'client_tx_uuid': clientTxUuid,
        'base_url': baseUrl,
        'store_id': storeId,
        'organisasi_id': organisasiId,
        'channel': 'email',
        'recipient': cleanEmail,
        'payload_json': jsonEncode({
          'member_id': memberId,
          'email': cleanEmail,
          'nama': memberNama.trim(),
          'auto': true,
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

  static Future<void> _clearCartInTx(Transaction txn, int storeId) async {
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
  }

  static double _round2(double v) => (v * 100).roundToDouble() / 100.0;
}
