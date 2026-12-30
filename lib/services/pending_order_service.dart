import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import '../utils/input_validators.dart';
import 'api_service.dart';

class PendingOrdersResult {
  final bool success;
  final List<Map<String, dynamic>> orders;
  final String? message;

  const PendingOrdersResult({
    required this.success,
    this.orders = const [],
    this.message,
  });
}

class PendingOrderService {
  // ============================================================
  // SIMPAN / UPDATE PENDING ORDER
  // RPC: POST /penjualan.php (action: simpanPending)
  // F2-4: Ikut kirim komponen voucher, ongkir, & redeem_points untuk snapshot.
  // ============================================================
  static Future<Map<String, dynamic>> savePending({
    required String number,
    required int storeId,
    required int organisasiId,
    int memberId = 0,
    required dynamic userId,
    String label = '',
    required String deviceToken,
    required int salesTipeId,
    String keterangan = '',
    String voucher = '',
    double ongkir = 0,
    int redeemPoints = 0,
    int? pendingOrderId,
  }) async {
    final dio = ApiService.getDio();
    dynamic responseData;

    final payload = {
      'number': number,
      'store_id': storeId,
      'organisasi_id': organisasiId,
      'member_id': memberId,
      'user_id': userId,
      'label': label,
      'device_token': deviceToken,
      'salestipe_id': salesTipeId,
      'keterangan': keterangan,
      if (voucher.trim().isNotEmpty) 'voucher': voucher.trim(),
      if (ongkir > 0) 'ongkir': ongkir,
      if (redeemPoints > 0) 'redeem_points': redeemPoints,
      if (pendingOrderId != null) 'pending_order_id': pendingOrderId,
    };

    try {
      final res = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'simpanPending',
          ...payload,
        }),
      );
      responseData = res.data;
    } catch (_) {
      return {'success': false, 'message': 'Gagal terhubung ke server'};
    }

    return _parseData(responseData);
  }

  // ============================================================
  // GET DAFTAR PENDING ORDERS RESULT (F3-6) — Bedakan error vs kosong
  // RPC: POST /penjualan.php (action: getPendingOrders)
  // ============================================================
  static Future<PendingOrdersResult> getPendingOrdersResult({
    required int storeId,
    String deviceToken = '',
    Dio? dioOverride,
  }) async {
    final dio = dioOverride ?? ApiService.getDio();
    dynamic responseData;

    try {
      final res = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'getPendingOrders',
          'store_id': storeId,
          if (deviceToken.isNotEmpty) 'device_token': deviceToken,
        }),
      );
      responseData = res.data;
    } on DioException catch (e) {
      debugPrint('[PendingOrderService.getPendingOrdersResult] dio error: ${e.message}');
      final body = _parseData(e.response?.data);
      final msg = body['message']?.toString().trim();
      return PendingOrdersResult(
        success: false,
        message: (msg != null && msg.isNotEmpty)
            ? msg
            : 'Gagal memuat daftar pending order. Periksa koneksi internet.',
      );
    } catch (e) {
      debugPrint('[PendingOrderService.getPendingOrdersResult] error: $e');
      return const PendingOrdersResult(
        success: false,
        message: 'Gagal memuat daftar pending order dari server.',
      );
    }

    final data = _parseData(responseData);
    if (data.isEmpty ||
        (data.containsKey('success') &&
            !PaymentParsing.isSuccessFlag(data['success']))) {
      return PendingOrdersResult(
        success: false,
        message: data['message']?.toString().trim().isNotEmpty == true
            ? data['message'].toString().trim()
            : 'Gagal memuat daftar pending order.',
      );
    }

    final raw = data['data'] ?? data['orders'] ?? [];
    final orders = (raw is List)
        ? raw
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList()
        : <Map<String, dynamic>>[];

    return PendingOrdersResult(success: true, orders: orders);
  }

  // ============================================================
  // GET DAFTAR PENDING ORDERS — Wrapper kompatibilitas
  // ============================================================
  static Future<List<Map<String, dynamic>>> getPendingOrders({
    required int storeId,
    String deviceToken = '',
  }) async {
    final res = await getPendingOrdersResult(
      storeId: storeId,
      deviceToken: deviceToken,
    );
    return res.orders;
  }

  // ============================================================
  // RETRIEVE PENDING ORDER
  // RPC: POST /penjualan.php (action: retrievePending)
  // ============================================================
  static Future<Map<String, dynamic>> retrievePending({
    required int salesOrderId,
    required String number,
    required String deviceToken,
  }) async {
    final dio = ApiService.getDio();
    dynamic responseData;

    final payload = {
      'sales_order_id': salesOrderId,
      'number': number,
      'device_token': deviceToken,
    };

    try {
      final res = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'retrievePending',
          ...payload,
        }),
      );
      responseData = res.data;
    } on DioException catch (e) {
      final body = _parseData(e.response?.data);
      if (body.isNotEmpty) {
        return {
          ...body,
          'success': false,
          'status_code': e.response?.statusCode,
        };
      }
      return {'success': false, 'message': 'Gagal terhubung ke server'};
    } catch (e) {
      return {'success': false, 'message': 'Gagal retrieve order: $e'};
    }

    return _parseData(responseData);
  }

  /// F2-4: Hitung selisih total antara snapshot saat hold dan total saat ini.
  /// Mengembalikan null bila tidak ada snapshot atau selisih < Rp 1.
  static ({double snapshotTotal, double currentTotal, double diff})?
      computePendingTotalDiscrepancy({
    required Map<String, dynamic> retrieveResponse,
    required double currentComputedTotal,
  }) {
    final rawSnap = retrieveResponse['snapshot_total'];
    if (rawSnap == null) return null;
    final snapVal = double.tryParse(rawSnap.toString());
    if (snapVal == null) return null;

    final diff = currentComputedTotal - snapVal;
    if (diff.abs() < 1.0) return null;
    return (
      snapshotTotal: snapVal,
      currentTotal: currentComputedTotal,
      diff: diff,
    );
  }

  // ============================================================
  // DELETE / VOID PENDING ORDER
  // RPC: POST /penjualan.php (action: deletePending)
  // ============================================================
  static Future<bool> deletePending({
    required int salesOrderId,
    required dynamic userId,
  }) async {
    final dio = ApiService.getDio();
    dynamic responseData;

    try {
      final res = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'deletePending',
          'sales_order_id': salesOrderId,
          'user_id': userId,
        }),
      );
      responseData = res.data;
    } catch (_) {
      return false;
    }

    final data = _parseData(responseData);
    return data['success'] == true;
  }

  // ============================================================
  // GET PENDING ORDER ITEMS
  // RPC: POST /penjualan.php (action: getPendingOrderItems)
  // ============================================================
  static Future<Map<String, dynamic>> getPendingOrderItems({
    required int salesOrderId,
  }) async {
    final dio = ApiService.getDio();
    dynamic responseData;

    try {
      final res = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'getPendingOrderItems',
          'sales_order_id': salesOrderId,
        }),
      );
      responseData = res.data;
    } catch (_) {
      return {'success': false, 'items': []};
    }

    return _parseData(responseData);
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
