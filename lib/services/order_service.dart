import 'dart:convert';
import 'package:dio/dio.dart';
import 'api_service.dart';

class OrderService {
  // ============================================================
  // GET INVOICES — Ambil daftar invoice berdasarkan filter tanggal & store
  // RPC: POST /penjualan.php (action: getInvoiceList)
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
    final dio = ApiService.getDio();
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
        }),
      );
      responseData = response.data;
    } catch (_) {
      return [];
    }

    final data = _parseResponse(responseData);
    final rawList = data['data'] ?? data['invoices'] ?? data['orders'];
    if (rawList is List) {
      return List<Map<String, dynamic>>.from(
        rawList.whereType<Map>().map((e) => Map<String, dynamic>.from(e)),
      );
    }

    return [];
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
      throw Exception('Gagal mengambil detail invoice: $e');
    }

    final data = _parseResponse(responseData);
    final isSuccess = data['success'] == true ||
        data['success'] == 1 ||
        data['success'] == 'true';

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
  // TRACK PRINT — Tambah counter cetak invoice
  // RPC: POST /penjualan.php (action: trackPrint)
  // ============================================================
  static Future<int> trackPrint(String kode) async {
    final dio = ApiService.getDio();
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
    } catch (_) {
      return 1;
    }

    final data = _parseResponse(responseData);
    if (data['success'] == true || data['success'] == 1) {
      final rawCount = data['count'] ?? data['copy_count'];
      return (rawCount as num?)?.toInt() ?? 1;
    }

    return 1;
  }

  // ============================================================
  // VOID INVOICE — Kirim request pembatalan / void invoice
  // RPC: POST /penjualan.php (action: voidInvoice)
  // ============================================================
  static Future<Map<String, dynamic>> voidInvoice({
    required int invoiceId,
    required String notes,
    int? userId,
    bool boxTerpakai = false,
  }) async {
    final dio = ApiService.getDio();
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
    } catch (e) {
      return {
        'success': false,
        'message': 'Gagal terhubung ke server: $e',
      };
    }

    final data = _parseResponse(responseData);
    final isSuccess = data['success'] == true ||
        data['success'] == 1 ||
        data['success'] == 'true';

    return {
      'success': isSuccess,
      'message': data['message']?.toString() ??
          (isSuccess ? 'Request void berhasil dikirim!' : 'Gagal kirim request void'),
    };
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
      return {
        'success': false,
        'ambiguous_network_error': true,
        'client_tx_uuid': normalizedUuid,
        'message': 'Koneksi terputus saat memproses pembayaran: $e',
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
      return {
        'success': false,
        'network_error': true,
        'message':
            'Tidak dapat terhubung ke server untuk memeriksa status transaksi (${e.type.name}).',
      };
    } catch (e) {
      return {
        'success': false,
        'network_error': true,
        'message': 'Gagal memeriksa status transaksi: $e',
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
          : 'Gagal terhubung ke server: ${e.message ?? e}';
      return {'success': false, 'message': msg};
    } catch (e) {
      return {'success': false, 'message': 'Gagal mengirim email: $e'};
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
