import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import '../utils/input_validators.dart';
import 'api_service.dart';
import 'report_service.dart';

class InvoiceListResult {
  final bool success;
  final List<Map<String, dynamic>> data;
  final String? message;
  final ReportPagination? pagination;

  const InvoiceListResult({
    required this.success,
    this.data = const [],
    this.message,
    this.pagination,
  });
}

class TrackPrintResult {
  final bool success;
  final int? count;
  final String? message;

  const TrackPrintResult({
    required this.success,
    this.count,
    this.message,
  });
}

class OrderService {
  // ============================================================
  // GET INVOICES RESULT (F3-3 + F3-6) — Bedakan error jaringan/server
  // dari daftar kosong betulan + dukung pagination opsional.
  // ============================================================
  static Future<InvoiceListResult> getInvoicesResult({
    int? userId,
    int? organisasiId,
    int? storeId,
    required String dateFrom,
    required String dateTo,
    String? caraBayar,
    String? search,
    int? page,
    int? perPage,
    Dio? dioOverride,
  }) async {
    final dio = dioOverride ?? ApiService.getDio();
    dynamic responseData;

    try {
      final response = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'getInvoiceList',
          'user_id': userId,
          'organisasi_id': organisasiId,
          'date_from': dateFrom,
          'date_to': dateTo,
          if (storeId != null && storeId > 0) 'store_id': storeId,
          if (caraBayar != null && caraBayar.isNotEmpty)
            'cara_bayar': caraBayar,
          if (search != null && search.isNotEmpty) 'search': search,
          if (page != null && page > 0) 'page': page.toString(),
          if (perPage != null && perPage > 0) 'per_page': perPage.toString(),
        }),
      );
      responseData = response.data;
    } on DioException catch (e) {
      debugPrint('[OrderService.getInvoicesResult] dio error: ${e.message}');
      final body = _parseResponse(e.response?.data);
      final msg = body['message']?.toString().trim();
      return InvoiceListResult(
        success: false,
        message: (msg != null && msg.isNotEmpty)
            ? msg
            : 'Gagal memuat daftar invoice dari server. Periksa koneksi internet.',
      );
    } catch (e) {
      debugPrint('[OrderService.getInvoicesResult] error: $e');
      return const InvoiceListResult(
        success: false,
        message: 'Gagal memuat daftar invoice dari server.',
      );
    }

    final data = _parseResponse(responseData);
    if (data.isEmpty ||
        (data.containsKey('success') &&
            !PaymentParsing.isSuccessFlag(data['success']))) {
      return InvoiceListResult(
        success: false,
        message: data['message']?.toString().trim().isNotEmpty == true
            ? data['message'].toString().trim()
            : 'Gagal memuat daftar invoice dari server.',
      );
    }

    final rawList = data['data'] ?? data['invoices'] ?? data['orders'];
    final list = (rawList is List)
        ? List<Map<String, dynamic>>.from(
            rawList.whereType<Map>().map((e) => Map<String, dynamic>.from(e)),
          )
        : <Map<String, dynamic>>[];

    ReportPagination? pagination;
    if (data['pagination'] is Map) {
      pagination = ReportPagination.fromJson(
        Map<String, dynamic>.from(data['pagination'] as Map),
      );
    }

    return InvoiceListResult(
      success: true,
      data: list,
      pagination: pagination,
    );
  }

  // ============================================================
  // GET INVOICES — Wrapper kompatibilitas
  // ============================================================
  static Future<List<Map<String, dynamic>>> getInvoices({
    int? userId,
    int? organisasiId,
    int? storeId,
    required String dateFrom,
    required String dateTo,
    String? caraBayar,
    String? search,
  }) async {
    final res = await getInvoicesResult(
      userId: userId,
      organisasiId: organisasiId,
      storeId: storeId,
      dateFrom: dateFrom,
      dateTo: dateTo,
      caraBayar: caraBayar,
      search: search,
    );
    return res.data;
  }

  // ============================================================
  // GET INVOICE DETAIL — Ambil item produk dan keterangan invoice
  // RPC: POST /penjualan.php (action: getInvoiceDetail)
  // ============================================================
  static Future<Map<String, dynamic>> getInvoiceDetail(int invoiceId) async {
    final dio = ApiService.getDio();
    dynamic responseData;

    try {
      final response = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'getInvoiceDetail',
          'invoice_id': invoiceId,
        }),
      );
      responseData = response.data;
    } catch (e) {
      debugPrint('[OrderService.getInvoiceDetail] error: $e');
      throw Exception('Gagal mengambil detail invoice dari server.');
    }

    final data = _parseResponse(responseData);
    final isSuccess = PaymentParsing.isSuccessFlag(data['success']);

    if (!isSuccess && data.containsKey('message')) {
      throw Exception(data['message'] ?? 'Invoice tidak bisa dicetak');
    }

    final payload = (data['data'] is Map<String, dynamic>)
        ? data['data'] as Map<String, dynamic>
        : data;

    final rawItems = payload['items'] ?? data['items'] ?? data['data'];
    final items = (rawItems is List)
        ? List<Map<String, dynamic>>.from(
            rawItems.whereType<Map>().map((e) => Map<String, dynamic>.from(e)),
          )
        : <Map<String, dynamic>>[];

    final keterangan =
        payload['keterangan'] ?? data['keterangan']?.toString() ?? '';

    final ongkir = double.tryParse(
          (payload['ongkir'] ?? data['ongkir'] ?? 0).toString(),
        ) ??
        0;

    final rawLoyaltySummary =
        payload['loyalty_summary'] ?? data['loyalty_summary'];
    final Map<String, dynamic>? loyaltySummary = rawLoyaltySummary is Map
        ? Map<String, dynamic>.from(rawLoyaltySummary)
        : null;

    return {
      'items': items,
      'keterangan': keterangan,
      'ongkir': ongkir,
      'loyalty_summary': loyaltySummary,
    };
  }

  // ============================================================
  // TRACK PRINT RESULT (F3-6) — Tidak mengembalikan sukses palsu `1`
  // saat request jaringan/server gagal.
  // ============================================================
  static Future<TrackPrintResult> trackPrintResult(
    String kode, {
    Dio? dioOverride,
  }) async {
    final dio = dioOverride ?? ApiService.getDio();
    dynamic responseData;

    try {
      final response = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'trackPrint',
          'kode': kode,
        }),
      );
      responseData = response.data;
    } catch (e) {
      debugPrint('[OrderService.trackPrintResult] error: $e');
      return const TrackPrintResult(
        success: false,
        message: 'Gagal mencatat log cetak ke server.',
      );
    }

    final data = _parseResponse(responseData);
    if (PaymentParsing.isSuccessFlag(data['success'])) {
      final rawCount = data['count'] ?? data['copy_count'];
      final parsedCount = PaymentParsing.parseIntSafe(rawCount, fallback: 0);
      if (parsedCount > 0) {
        return TrackPrintResult(success: true, count: parsedCount);
      }
      return const TrackPrintResult(
        success: false,
        message: 'Counter cetak dari server tidak valid.',
      );
    }

    return TrackPrintResult(
      success: false,
      message: data['message']?.toString() ?? 'Gagal mencatat log cetak.',
    );
  }

  // ============================================================
  // TRACK PRINT — Mengembalikan null bila gagal (tidak lagi sukses palsu 1)
  // ============================================================
  static Future<int?> trackPrint(
    String kode, {
    Dio? dioOverride,
  }) async {
    final res = await trackPrintResult(kode, dioOverride: dioOverride);
    return res.success ? res.count : null;
  }

  // ============================================================
  // VOID INVOICE (F3-6) — Bedakan timeout/error jaringan ambigu pasca-kirim
  // dari penolakan definitif agar kasir bisa memverifikasi status di server.
  // RPC: POST /penjualan.php (action: voidInvoice)
  // ============================================================
  static Future<Map<String, dynamic>> voidInvoice({
    required int invoiceId,
    required String notes,
    int? userId,
    bool boxTerpakai = false,
    Dio? dioOverride,
  }) async {
    final dio = dioOverride ?? ApiService.getDio();
    dynamic responseData;

    try {
      final response = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'voidInvoice',
          'id': invoiceId,
          'notes': notes,
          'box_terpakai': boxTerpakai ? '1' : '0',
          if (userId != null && userId > 0) 'userID': userId,
        }),
      );
      responseData = response.data;
    } on DioException catch (e) {
      debugPrint('[OrderService.voidInvoice] dio error: ${e.type} ${e.message}');
      if (isAmbiguousCheckoutError(e)) {
        return {
          'success': false,
          'ambiguous_network_error': true,
          'message':
              'Koneksi terputus atau timeout setelah mengirim request void. Periksa status invoice di server.',
        };
      }
      final body = _parseResponse(e.response?.data);
      return {
        'success': false,
        'ambiguous_network_error': false,
        'message': body['message']?.toString().isNotEmpty == true
            ? body['message'].toString()
            : 'Gagal mengirim request void.',
      };
    } catch (e) {
      debugPrint('[OrderService.voidInvoice] unexpected error: $e');
      return {
        'success': false,
        'ambiguous_network_error': true,
        'message':
            'Terjadi gangguan setelah mengirim request void. Periksa status invoice di server.',
      };
    }

    final data = _parseResponse(responseData);
    if (data.isEmpty || !data.containsKey('success')) {
      return {
        'success': false,
        'ambiguous_network_error': true,
        'message':
            'Respons server tidak dapat dibaca setelah mengirim request void. Periksa status invoice di server.',
      };
    }

    final isSuccess = PaymentParsing.isSuccessFlag(data['success']);

    return {
      'success': isSuccess,
      'ambiguous_network_error': false,
      'message': data['message']?.toString() ??
          (isSuccess ? 'Request void berhasil dikirim!' : 'Gagal kirim request void'),
    };
  }

  // ============================================================
  // CEK STATUS VOID INVOICE (F3-6) — Verifikasi status aktual invoice
  // setelah timeout/gangguan jaringan pada voidInvoice.
  // ============================================================
  static Future<Map<String, dynamic>> checkInvoiceVoidStatus({
    required int invoiceId,
    Dio? dioOverride,
  }) async {
    final dio = dioOverride ?? ApiService.getDio();
    try {
      final response = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'getInvoiceDetail',
          'invoice_id': invoiceId,
        }),
      );
      final data = _parseResponse(response.data);
      final status = (data['status'] ?? '').toString().trim().toUpperCase();
      final msg = (data['message'] ?? '').toString().toLowerCase();
      final isVoidedOrRequested = status == 'REQ VO' ||
          status == 'VO' ||
          msg.contains('di-void') ||
          msg.contains('void');
      if (isVoidedOrRequested) {
        return {
          'checked': true,
          'void_recorded': true,
          'status': status.isNotEmpty ? status : 'REQ VO',
          'message': 'Invoice sudah berstatus ${status.isNotEmpty ? status : 'REQ VO'} di server.',
        };
      }
      if (PaymentParsing.isSuccessFlag(data['success'])) {
        return {
          'checked': true,
          'void_recorded': false,
          'status': status,
          'message': 'Invoice masih aktif di server (request void belum tercatat).',
        };
      }
      return {
        'checked': false,
        'void_recorded': false,
        'message': data['message']?.toString() ??
            'Belum dapat memastikan status void di server.',
      };
    } catch (e) {
      debugPrint('[OrderService.checkInvoiceVoidStatus] error: $e');
      return {
        'checked': false,
        'void_recorded': false,
        'message': 'Gagal terhubung ke server untuk memeriksa status void.',
      };
    }
  }

  // ============================================================
  // HELPER F1-2: Deteksi error jaringan/timeout pasca-kirim
  // (server mungkin sudah commit walau response tidak diterima client)
  // ============================================================
  static bool isAmbiguousCheckoutError(DioException e) {
    switch (e.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.connectionError:
      case DioExceptionType.unknown:
        return true;
      case DioExceptionType.badResponse:
        final code = e.response?.statusCode ?? 0;
        return code >= 500 || code == 0;
      case DioExceptionType.badCertificate:
      case DioExceptionType.cancel:
        return false;
      default:
        return true;
    }
  }

  // ============================================================
  // CHECKOUT ORDER (Proses Bayar / Simpan Penjualan)
  // RPC: POST /penjualan.php (action: prosesBayar)
  // ============================================================
  static Future<Map<String, dynamic>> checkoutOrder({
    required String number,
    required int caraBayarId,
    required int storeId,
    required int organisasiId,
    required dynamic userId,
    required int salesTipeId,
    int memberId = 0,
    String voucher = '',
    String? returSource,
    required double nominalBayar,
    required String deviceToken,
    String keterangan = '',
    int pendingOrderId = 0,
    double ongkir = 0, // ongkos kirim (0 = tanpa ongkir)
    int redeemPoints = 0, // jumlah poin loyalty yang diredeem
    String? clientTxUuid, // F1-2: idempotency key per transaksi
    bool returApproveOver48h = false, // D2: approval atasan retur > 48 jam
    String returApproverUsername = '',
    String returApproverPassword = '',
    String returApprovalReason = '',
    Dio? dioOverride,
  }) async {
    final dio = dioOverride ?? ApiService.getDio();
    dynamic responseData;

    final normalizedUuid = (clientTxUuid ?? '').trim();
    final payload = {
      'number': number,
      'cara_bayar_id': caraBayarId,
      'store_id': storeId,
      'organisasi_id': organisasiId,
      'user_id': userId,
      'sales_tipe_id': salesTipeId,
      'member_id': memberId,
      'voucher': voucher,
      if (returSource != null && returSource.isNotEmpty)
        'retur_source': returSource,
      'nominal_bayar': nominalBayar,
      'device_token': deviceToken,
      'keterangan': keterangan,
      'pending_order_id': pendingOrderId,
      'ongkir': ongkir,
      'redeem_points': redeemPoints,
      if (normalizedUuid.isNotEmpty) 'client_tx_uuid': normalizedUuid,
      if (returApproveOver48h) 'approve_over_48h': '1',
      if (returApproverUsername.trim().isNotEmpty)
        'approver_username': returApproverUsername.trim(),
      if (returApproverPassword.isNotEmpty)
        'approver_password': returApproverPassword,
      if (returApprovalReason.trim().isNotEmpty)
        'approval_reason': returApprovalReason.trim(),
    };

    try {
      final res = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'prosesBayar',
          ...payload,
        }),
      );
      responseData = res.data;
    } on DioException catch (e) {
      if (isAmbiguousCheckoutError(e)) {
        return {
          'success': false,
          'ambiguous_network_error': true,
          'client_tx_uuid': normalizedUuid,
          'message':
              'Koneksi terputus atau timeout setelah mengirim pembayaran. Status transaksi di server belum dapat dipastikan.',
        };
      }
      final parsed = _parseResponse(e.response?.data);
      return {
        ...parsed,
        'success': false,
        'ambiguous_network_error': false,
        'message': parsed['message']?.toString().isNotEmpty == true
            ? parsed['message']
            : 'Gagal memproses pembayaran (${e.response?.statusCode ?? e.type.name}).',
      };
    } catch (e) {
      debugPrint('[OrderService.checkoutOrder] unexpected error: $e');
      return {
        'success': false,
        'ambiguous_network_error': true,
        'client_tx_uuid': normalizedUuid,
        'message':
            'Koneksi terputus saat memproses pembayaran. Status transaksi belum dapat dipastikan.',
      };
    }

    final parsed = _parseResponse(responseData);
    // F3: Jika response HTTP 200 kosong/terpotong/tidak memiliki field boolean
    // `success` (mis. body rusak/HTML proxy setelah server commit), perlakukan
    // sebagai status belum diketahui agar UI tidak menampilkan "Transaksi Gagal".
    if (parsed.isEmpty || !parsed.containsKey('success')) {
      return {
        'success': false,
        'ambiguous_network_error': true,
        'client_tx_uuid': normalizedUuid,
        'message':
            'Respons server tidak dapat dibaca setelah pembayaran dikirim. Status transaksi belum dapat dipastikan.',
      };
    }
    // F3-2: Normalisasi flag success (1 / '1' / 'true' -> true) agar semua caller konsisten
    parsed['success'] = PaymentParsing.isSuccessFlag(parsed['success']);
    return parsed;
  }

  // ============================================================
  // CEK STATUS CHECKOUT BY client_tx_uuid (F1-2)
  // RPC: POST /penjualan.php (action: cekStatusCheckout)
  // ============================================================
  static Future<Map<String, dynamic>> checkCheckoutStatus({
    required String clientTxUuid,
    required int organisasiId,
    int? storeId,
    Dio? dioOverride,
  }) async {
    final dio = dioOverride ?? ApiService.getDio();
    final normalizedUuid = clientTxUuid.trim();
    if (normalizedUuid.isEmpty) {
      return {
        'success': false,
        'found': false,
        'message': 'ID transaksi tidak tersedia.',
      };
    }

    try {
      final res = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'cekStatusCheckout',
          'client_tx_uuid': normalizedUuid,
          'organisasi_id': organisasiId,
          if (storeId != null && storeId > 0) 'store_id': storeId,
        }),
      );
      return _parseResponse(res.data);
    } on DioException catch (e) {
      debugPrint('[OrderService.checkCheckoutStatus] dio error: ${e.type}');
      return {
        'success': false,
        'network_error': true,
        'message':
            'Tidak dapat terhubung ke server untuk memeriksa status transaksi.',
      };
    } catch (e) {
      debugPrint('[OrderService.checkCheckoutStatus] error: $e');
      return {
        'success': false,
        'network_error': true,
        'message': 'Gagal memeriksa status transaksi di server.',
      };
    }
  }

  // ============================================================
  // SEND RECEIPT WHATSAPP
  // RPC: POST /penjualan.php (action: kirimWA)
  // ============================================================
  static Future<bool> sendReceiptWhatsApp({
    required String invoiceNumber,
    required int storeId,
    required int organisasiId,
    required int memberId,
  }) async {
    final dio = ApiService.getDio();
    try {
      final res = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'kirimWA',
          'number': invoiceNumber,
          'store_id': storeId,
          'organisasi_id': organisasiId,
          'member_id': memberId,
        }),
      );
      final data = _parseResponse(res.data);
      return data['success'] == true;
    } catch (_) {
      return false;
    }
  }

  // ============================================================
  // SEND RECEIPT EMAIL
  // RPC: POST /penjualan.php (action: kirimEmail)
  // ============================================================
  static Future<bool> sendReceiptEmail({
    required String invoiceNumber,
    required int storeId,
    required int organisasiId,
    required int memberId,
  }) async {
    final dio = ApiService.getDio();
    try {
      final res = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'kirimEmail',
          'number': invoiceNumber,
          'store_id': storeId,
          'organisasi_id': organisasiId,
          'member_id': memberId,
        }),
      );
      final data = _parseResponse(res.data);
      return data['success'] == true;
    } catch (_) {
      return false;
    }
  }

  // ============================================================
  // SEND INVOICE EMAIL (manual ke alamat email tujuan + PDF,
  // atau server-side resolve email terdaftar member bila useMemberEmail=true)
  // RPC: POST /penjualan.php (action: kirimEmail)
  // ============================================================
  static Future<Map<String, dynamic>> sendInvoiceEmail({
    required String invoiceNumber,
    required int storeId,
    required int organisasiId,
    required String email,
    int memberId = 0,
    String nama = '',
    bool useMemberEmail = false,
  }) async {
    final dio = ApiService.getDio();
    dynamic responseData;

    try {
      final res = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'kirimEmail',
          'number': invoiceNumber,
          'store_id': storeId,
          'organisasi_id': organisasiId,
          'member_id': memberId,
          'email': useMemberEmail ? '' : email.trim(),
          if (useMemberEmail) 'use_member_email': '1',
          if (nama.trim().isNotEmpty) 'nama': nama.trim(),
        }),
        options: Options(
          sendTimeout: const Duration(seconds: 20),
          receiveTimeout: const Duration(seconds: 35),
        ),
      );
      responseData = res.data;
    } on DioException catch (e) {
      final statusCode = e.response?.statusCode;
      if (statusCode == 429) {
        final body = _parseResponse(e.response?.data);
        return {
          'success': false,
          'error_code': 'RATE_LIMITED',
          'message': body['message']?.toString().isNotEmpty == true
              ? body['message'].toString()
              : 'Terlalu banyak pengiriman email. Silakan coba beberapa menit lagi.',
        };
      }
      final msg = e.type == DioExceptionType.receiveTimeout ||
              e.type == DioExceptionType.connectionTimeout
          ? 'Koneksi ke server timeout saat mengirim email'
          : 'Gagal terhubung ke server saat mengirim email';
      debugPrint('[OrderService.sendInvoiceEmail] dio error: ${e.message}');
      return {'success': false, 'message': msg};
    } catch (e) {
      debugPrint('[OrderService.sendInvoiceEmail] error: $e');
      return {'success': false, 'message': 'Gagal mengirim email invoice.'};
    }

    final data = _parseResponse(responseData);
    final isSuccess = data['success'] == true ||
        data['success'] == 1 ||
        data['success'] == 'true';

    return {
      'success': isSuccess,
      'error_code': data['error_code']?.toString() ?? '',
      'sent_to_masked': data['sent_to_masked']?.toString() ?? '',
      'message': data['message']?.toString() ??
          (isSuccess
              ? 'Email invoice berhasil dikirim'
              : 'Gagal mengirim email invoice'),
    };
  }

  // ── Helper parsing response JSON / Map ─────────────────────
  static Map<String, dynamic> _parseResponse(dynamic rawData) {
    if (rawData is Map<String, dynamic>) {
      return rawData;
    } else if (rawData is String && rawData.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(rawData);
        if (decoded is Map<String, dynamic>) {
          return decoded;
        }
      } catch (_) {}
    }
    return {};
  }
}
