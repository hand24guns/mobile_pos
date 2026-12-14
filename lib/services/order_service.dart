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
  // Parameter opsional [userId] & [printedAt] dipakai oleh SyncEngine
  // saat mem-flush `local_print_queue` (backward compatible 100%).
  // ============================================================
  static Future<int> trackPrint(
    String kode, {
    int? userId,
    String? printedAt,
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
          if (userId != null && userId > 0) 'user_id': userId.toString(),
          if (printedAt != null && printedAt.trim().isNotEmpty)
            'printed_at': printedAt.trim(),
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
  }) async {
    final dio = ApiService.getDio();
    dynamic responseData;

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
    } catch (e) {
      return {'success': false, 'message': 'Gagal memproses pembayaran: $e'};
    }

    return _parseResponse(responseData);
  }

  // ============================================================
  // SYNC OFFLINE INVOICE — tunggal (dipakai Jalur B strict_mode=1)
  // RPC: POST /penjualan.php (action: syncOfflineInvoice)
  //
  // Menggunakan `suppressAutoLogout: true` agar token expired saat
  // transaksi offline-first tidak langsung menendang kasir / wipe SQLite.
  // ============================================================
  static Future<Map<String, dynamic>> syncOfflineInvoice(
    Map<String, dynamic> payload, {
    Dio? dioOverride,
  }) async {
    final dio = dioOverride ?? ApiService.getDio(suppressAutoLogout: true);

    try {
      final res = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'syncOfflineInvoice',
          'payload': jsonEncode(payload),
        }),
        options: Options(
          sendTimeout: const Duration(seconds: 20),
          receiveTimeout: const Duration(seconds: 25),
          extra: const {'suppress_auto_logout': true},
        ),
      );

      final parsed = _parseResponse(res.data);
      if (ApiService.isTokenExpiredResponse(
        parsed.isNotEmpty ? parsed : res.data,
        statusCode: res.statusCode,
      )) {
        return {
          'success': false,
          'auth_expired': true,
          'status': 'auth_expired',
          'message': parsed['message']?.toString() ??
              'Sesi login berakhir, silakan login ulang.',
        };
      }
      if (parsed.isEmpty) {
        return {
          'success': false,
          'network_error': true,
          'status': 'failed_retryable',
          'message': 'Respons server tidak valid saat sinkronisasi transaksi.',
        };
      }
      return parsed;
    } on DioException catch (e) {
      final status = e.response?.statusCode;
      final errParsed = _parseResponse(e.response?.data);
      if (ApiService.isTokenExpiredResponse(
        errParsed.isNotEmpty ? errParsed : e.response?.data,
        statusCode: status,
      )) {
        return {
          'success': false,
          'auth_expired': true,
          'status': 'auth_expired',
          'message': errParsed['message']?.toString() ??
              'Sesi login berakhir, silakan login ulang.',
        };
      }
      final isNetwork = e.type == DioExceptionType.connectionTimeout ||
          e.type == DioExceptionType.sendTimeout ||
          e.type == DioExceptionType.receiveTimeout ||
          e.type == DioExceptionType.connectionError ||
          status == null ||
          status >= 500;
      return {
        'success': false,
        'network_error': isNetwork,
        'status': 'failed_retryable',
        'message': errParsed['message']?.toString().isNotEmpty == true
            ? errParsed['message'].toString()
            : (isNetwork
                ? 'Koneksi ke server bermasalah atau timeout.'
                : 'Gagal menghubungi server: ${e.message ?? e}'),
      };
    } catch (e) {
      return {
        'success': false,
        'network_error': true,
        'status': 'failed_retryable',
        'message': 'Gagal memproses sinkronisasi transaksi: $e',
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
  // SEND INVOICE EMAIL (manual ke alamat email tujuan + PDF)
  // RPC: POST /penjualan.php (action: kirimEmail)
  // ============================================================
  static Future<Map<String, dynamic>> sendInvoiceEmail({
    required String invoiceNumber,
    required int storeId,
    required int organisasiId,
    required String email,
    int memberId = 0,
    String nama = '',
    Dio? dioOverride,
  }) async {
    final dio = dioOverride ?? ApiService.getDio();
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
          'email': email.trim(),
          if (nama.trim().isNotEmpty) 'nama': nama.trim(),
        }),
        options: Options(
          sendTimeout: const Duration(seconds: 20),
          receiveTimeout: const Duration(seconds: 35),
        ),
      );
      responseData = res.data;
    } on DioException catch (e) {
      final status = e.response?.statusCode;
      final isNetwork = e.type == DioExceptionType.receiveTimeout ||
          e.type == DioExceptionType.connectionTimeout ||
          e.type == DioExceptionType.sendTimeout ||
          e.type == DioExceptionType.connectionError ||
          status == null ||
          status >= 500;
      final msg = e.type == DioExceptionType.receiveTimeout ||
              e.type == DioExceptionType.connectionTimeout
          ? 'Koneksi ke server timeout saat mengirim email'
          : 'Gagal terhubung ke server: ${e.message ?? e}';
      return {'success': false, 'network_error': isNetwork, 'message': msg};
    } catch (e) {
      return {
        'success': false,
        'network_error': true,
        'message': 'Gagal mengirim email: $e',
      };
    }

    final data = _parseResponse(responseData);
    final isSuccess = data['success'] == true ||
        data['success'] == 1 ||
        data['success'] == 'true';

    return {
      'success': isSuccess,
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
