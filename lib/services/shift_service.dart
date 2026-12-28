import 'dart:convert';
import 'package:dio/dio.dart';
import 'api_service.dart';

/// Status shift di divisi
enum ShiftStatus {
  /// Belum ada shift aktif → user harus buka shift
  tidakAda,

  /// Shift aktif milik user ini → bisa langsung masuk
  milikSaya,

  /// Shift aktif tapi milik user lain → blokir
  milikOrangLain,

  /// Gagal terhubung ke server (offline, timeout, dsb)
  error,
}

class ShiftResult {
  final ShiftStatus status;
  final int shiftID;
  final double modalKasir;
  final String kasirNama; // diisi jika status == milikOrangLain

  const ShiftResult({
    required this.status,
    this.shiftID = 0,
    this.modalKasir = 0,
    this.kasirNama = '',
  });
}

class ShiftService {
  // ============================================================
  // CEK SHIFT AKTIF
  // RPC: POST /penjualan.php (action: cekShift)
  // ============================================================
  static Future<ShiftResult> cekShift({
    String? token,
    required int storeID,
    required int organisasiID,
    required int userID,
  }) async {
    final dio = ApiService.getDio(token: token);
    dynamic responseData;

    try {
      final res = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'cekShift',
          'store_id': storeID,
          'organisasi_id': organisasiID,
          'user_id': userID,
        }),
      );
      responseData = res.data;
    } catch (_) {
      return const ShiftResult(status: ShiftStatus.error);
    }

    final data = _parseData(responseData);
    if (data.isEmpty ||
        (data['success'] != true &&
            data['success'] != 1 &&
            data['success'] != 'true')) {
      return const ShiftResult(status: ShiftStatus.error);
    }

    final int statusCode =
        int.tryParse(data['status']?.toString() ?? '') ?? -1;

    switch (statusCode) {
      case 1:
        return ShiftResult(
          status: ShiftStatus.milikSaya,
          shiftID: int.tryParse(data['shift_id']?.toString() ?? '') ?? 0,
          modalKasir: (data['modal_kasir'] as num?)?.toDouble() ?? 0,
        );
      case 2:
        return ShiftResult(
          status: ShiftStatus.milikOrangLain,
          shiftID: int.tryParse(data['shift_id']?.toString() ?? '') ?? 0,
          kasirNama: data['kasir_nama']?.toString() ?? 'User lain',
        );
      case 0:
        return const ShiftResult(status: ShiftStatus.tidakAda);
      default:
        return const ShiftResult(status: ShiftStatus.error);
    }
  }

  // ============================================================
  // BUKA SHIFT
  // RPC: POST /penjualan.php (action: bukaShift)
  // ============================================================
  static Future<int> bukaShift({
    String? token,
    required int storeID,
    required int organisasiID,
    required int userID,
    required double modalKasir,
  }) async {
    final dio = ApiService.getDio(token: token);
    dynamic responseData;

    try {
      final res = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'bukaShift',
          'store_id': storeID,
          'organisasi_id': organisasiID,
          'user_id': userID,
          'modal_kasir': modalKasir,
        }),
      );
      responseData = res.data;
    } catch (_) {
      return 0;
    }

    final data = _parseData(responseData);
    if (data['success'] == true || data['status'] == 'success') {
      final payload = (data['data'] is Map<String, dynamic>)
          ? data['data'] as Map<String, dynamic>
          : data;
      return int.tryParse(payload['shift_id']?.toString() ?? '') ?? 0;
    }
    return 0;
  }

  // ============================================================
  // GET REKAP SHIFT
  // RPC: POST /penjualan.php (action: getRekapShift)
  // ============================================================
  static Future<Map<String, dynamic>> getRekapShift({
    String? token,
    required int shiftID,
    required int storeID,
    required int organisasiID,
  }) async {
    final dio = ApiService.getDio(token: token);
    dynamic responseData;

    try {
      final res = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'getRekapShift',
          'shift_id': shiftID,
          'store_id': storeID,
          'organisasi_id': organisasiID,
        }),
      );
      responseData = res.data;
    } catch (_) {
      return {};
    }

    final data = _parseData(responseData);
    if (data['success'] == true || data['status'] == 'success') {
      final payload = (data['data'] is Map<String, dynamic>)
          ? data['data'] as Map<String, dynamic>
          : data;
      return {
        'open_shift': payload['open_shift'] ?? '',
        'modal_kasir': (payload['modal_kasir'] as num?)?.toDouble() ?? 0,
        'jumlah_invoice': payload['jumlah_invoice'] ?? 0,
        'total_sales': (payload['total_sales'] as num?)?.toDouble() ?? 0,
      };
    }
    return {};
  }

  // ============================================================
  // TUTUP SHIFT (dengan hasil rinci total server-side untuk F2-8)
  // RPC: POST /penjualan.php (action: tutupShift)
  // ============================================================
  static Future<
      ({
        bool success,
        double? totalSales,
        int? jumlahInvoice,
        String? message,
      })> tutupShiftDetailed({
    String? token,
    required int shiftID,
    required int storeID,
    required int organisasiID,
    required double totalSales,
    required int jumlahInvoice,
    Dio? dioOverride,
  }) async {
    final dio = dioOverride ?? ApiService.getDio(token: token);
    dynamic responseData;

    try {
      final res = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'tutupShift',
          'shift_id': shiftID,
          'store_id': storeID,
          'organisasi_id': organisasiID,
          'total_sales': totalSales,
          'jumlah_invoice': jumlahInvoice,
        }),
      );
      responseData = res.data;
    } on DioException catch (e) {
      final body = _parseData(e.response?.data);
      return (
        success: false,
        totalSales: null,
        jumlahInvoice: null,
        message: body['message']?.toString() ?? 'Gagal terhubung ke server',
      );
    } catch (_) {
      return (
        success: false,
        totalSales: null,
        jumlahInvoice: null,
        message: 'Gagal menutup shift',
      );
    }

    final data = _parseData(responseData);
    final ok = data['success'] == true || data['status'] == 'success';
    final serverSales = (data['total_sales'] as num?)?.toDouble();
    final serverInv = int.tryParse(data['jumlah_invoice']?.toString() ?? '');
    return (
      success: ok,
      totalSales: serverSales,
      jumlahInvoice: serverInv,
      message: data['message']?.toString(),
    );
  }

  static Future<bool> tutupShift({
    String? token,
    required int shiftID,
    required int storeID,
    required int organisasiID,
    required double totalSales,
    required int jumlahInvoice,
    Dio? dioOverride,
  }) async {
    final res = await tutupShiftDetailed(
      token: token,
      shiftID: shiftID,
      storeID: storeID,
      organisasiID: organisasiID,
      totalSales: totalSales,
      jumlahInvoice: jumlahInvoice,
      dioOverride: dioOverride,
    );
    return res.success;
  }

  // ============================================================
  // F2-8: Helper membedakan error jaringan/server vs "tidak ada shift"
  // ============================================================
  static bool isShiftUserCheckFailed(Map<String, dynamic> res) {
    if (res.isEmpty) return true;
    if (res['network_error'] == true) return true;
    if (res['success'] == false) return true;
    return false;
  }

  // ============================================================
  // CEK SHIFT USER — Cek apakah user memiliki shift aktif di store manapun
  // RPC: POST /penjualan.php (action: cekShiftUser)
  // F2-8: Bedakan error jaringan/API (network_error: true, success: false)
  //       dari kondisi "tidak ada shift" (success: true, has_shift: false).
  // ============================================================
  static Future<Map<String, dynamic>> cekShiftUser({
    int? userId,
    Dio? dioOverride,
  }) async {
    final dio = dioOverride ?? ApiService.getDio();
    dynamic responseData;

    try {
      final res = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'cekShiftUser',
          if (userId != null && userId > 0) 'user_id': userId,
        }),
      );
      responseData = res.data;
    } catch (_) {
      return {
        'success': false,
        'network_error': true,
        'has_shift': false,
        'message': 'Gagal terhubung ke server saat memeriksa status shift aktif.',
      };
    }

    final data = _parseData(responseData);
    if (data.isEmpty ||
        data['success'] == false ||
        (data['success'] != true &&
            data['success'] != 1 &&
            data['success'] != 'true' &&
            !data.containsKey('has_shift'))) {
      return {
        'success': false,
        'network_error': true,
        'has_shift': false,
        'message': data['message']?.toString().isNotEmpty == true
            ? data['message'].toString()
            : 'Respons status shift dari server tidak valid.',
      };
    }

    final payload = (data['data'] is Map<String, dynamic>)
        ? data['data'] as Map<String, dynamic>
        : data;

    final hasShift = payload['has_shift'] == true ||
        payload['has_shift'] == 1 ||
        payload['has_shift'] == '1';

    final rawZonaId = int.tryParse(payload['dim_zona_id']?.toString() ?? '');
    return {
      'success': true,
      'network_error': false,
      'has_shift': hasShift,
      'shift_id': int.tryParse(payload['shift_id']?.toString() ?? '') ?? 0,
      'store_id': int.tryParse(payload['store_id']?.toString() ?? '') ?? 0,
      'store_nama':
          (payload['store_nama'] ?? payload['store_name'] ?? '').toString(),
      'organisasi_id':
          int.tryParse(payload['organisasi_id']?.toString() ?? '') ?? 0,
      'is_fnb': payload['is_fnb'] == 1 ||
          payload['is_fnb'] == true ||
          payload['is_fnb'] == '1',
      'dim_zona_id': (rawZonaId != null && rawZonaId > 0) ? rawZonaId : null,
      'zona_kode': (payload['zona_kode'] ?? '').toString().trim(),
      'zona_nama': (payload['zona_nama'] ?? '').toString().trim(),
    };
  }

  static Map<String, dynamic> _parseData(dynamic rawData) {
    if (rawData is Map<String, dynamic>) {
      return rawData;
    } else if (rawData is Map) {
      return Map<String, dynamic>.from(rawData);
    } else if (rawData is String && rawData.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(rawData);
        if (decoded is Map) {
          return Map<String, dynamic>.from(decoded);
        }
      } catch (_) {}
    }
    return {};
  }
}
