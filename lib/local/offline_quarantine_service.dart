import 'dart:convert';
import 'package:dio/dio.dart';
import '../services/api_service.dart';

/// Client API untuk manajemen transaksi karantina offline & laporan rekonsiliasi
/// harian (F2-2: `getOfflineQuarantineList`, `getOfflineQuarantineDetail`,
/// `resolveOfflineQuarantine`, `getOfflineSyncReport`).
class OfflineQuarantineService {
  OfflineQuarantineService._();

  static Future<Map<String, dynamic>> getQuarantineList({
    int? storeId,
    String status = 'pending_review',
    String? startDate,
    String? endDate,
    int limit = 50,
    Dio? dioOverride,
  }) async {
    try {
      final dio = dioOverride ?? ApiService.getDio();
      final resp = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'getOfflineQuarantineList',
          if (storeId != null && storeId > 0) 'store_id': storeId.toString(),
          'status': status,
          if (startDate != null && startDate.isNotEmpty) 'start_date': startDate,
          if (endDate != null && endDate.isNotEmpty) 'end_date': endDate,
          'limit': limit.toString(),
        }),
      );
      return _parseMap(resp.data) ??
          {'success': false, 'message': 'Format respons tidak valid'};
    } on DioException catch (e) {
      final errMap = _parseMap(e.response?.data);
      return {
        'success': false,
        'http_status': e.response?.statusCode,
        'message': (errMap?['message'] ?? e.message ?? 'Gagal memuat karantina')
            .toString(),
      };
    } catch (e) {
      return {'success': false, 'message': e.toString()};
    }
  }

  static Future<Map<String, dynamic>> getQuarantineDetail(
    int quarantineId, {
    Dio? dioOverride,
  }) async {
    try {
      final dio = dioOverride ?? ApiService.getDio();
      final resp = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'getOfflineQuarantineDetail',
          'quarantine_id': quarantineId.toString(),
        }),
      );
      return _parseMap(resp.data) ??
          {'success': false, 'message': 'Format respons tidak valid'};
    } on DioException catch (e) {
      final errMap = _parseMap(e.response?.data);
      return {
        'success': false,
        'http_status': e.response?.statusCode,
        'message': (errMap?['message'] ?? e.message ?? 'Gagal memuat detail')
            .toString(),
      };
    } catch (e) {
      return {'success': false, 'message': e.toString()};
    }
  }

  /// Resolusi transaksi karantina oleh supervisor/admin (F2-2 + C5):
  /// [action] = `'approve_as_printed'` | `'approve_adjusted'` | `'reject'`.
  /// Untuk transaksi berisi produk tak dikenal (`PRODUCT_UNRESOLVED_QUARANTINED`),
  /// kirim [productMappings] (list `{'item_index': int, 'target_produk_id': int}`).
  static Future<Map<String, dynamic>> resolveQuarantine({
    required int quarantineId,
    required String action,
    required String note,
    List<Map<String, dynamic>>? productMappings,
    Dio? dioOverride,
  }) async {
    try {
      final dio = dioOverride ?? ApiService.getDio();
      final resp = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'resolveOfflineQuarantine',
          'quarantine_id': quarantineId.toString(),
          'resolution_action': action,
          'resolution_note': note.trim(),
          if (productMappings != null && productMappings.isNotEmpty)
            'product_mappings': jsonEncode(productMappings),
        }),
      );
      return _parseMap(resp.data) ??
          {'success': false, 'message': 'Format respons tidak valid'};
    } on DioException catch (e) {
      final errMap = _parseMap(e.response?.data);
      return {
        'success': false,
        'http_status': e.response?.statusCode,
        'error_code': errMap?['error_code'],
        'message':
            (errMap?['message'] ?? e.message ?? 'Gagal menindaklanjuti karantina')
                .toString(),
      };
    } catch (e) {
      return {'success': false, 'message': e.toString()};
    }
  }

  /// C5: Tandai rekonsiliasi manual untuk transaksi karantina berstatus `rejected`
  /// (uang kas, stok fisik, arsip struk) sebagai selesai dengan catatan audit.
  static Future<Map<String, dynamic>> markRejectReconciled({
    required int quarantineId,
    required String note,
    Dio? dioOverride,
  }) async {
    try {
      final dio = dioOverride ?? ApiService.getDio();
      final resp = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'markOfflineRejectReconciled',
          'quarantine_id': quarantineId.toString(),
          'reconcile_note': note.trim(),
        }),
      );
      return _parseMap(resp.data) ??
          {'success': false, 'message': 'Format respons tidak valid'};
    } on DioException catch (e) {
      final errMap = _parseMap(e.response?.data);
      return {
        'success': false,
        'http_status': e.response?.statusCode,
        'error_code': errMap?['error_code'],
        'message': (errMap?['message'] ??
                e.message ??
                'Gagal menyimpan status rekonsiliasi')
            .toString(),
      };
    } catch (e) {
      return {'success': false, 'message': e.toString()};
    }
  }

  /// C5: Cari produk master organisasi untuk memetakan item tak dikenal di karantina.
  static Future<List<Map<String, dynamic>>> searchMasterProducts({
    String keyword = '',
    int limit = 25,
    Dio? dioOverride,
  }) async {
    try {
      final dio = dioOverride ?? ApiService.getDio();
      final resp = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'searchMasterProductsForQuarantine',
          'keyword': keyword.trim(),
          'limit': limit.toString(),
        }),
      );
      final map = _parseMap(resp.data);
      if (map == null || map['success'] != true || map['items'] is! List) {
        return const [];
      }
      return (map['items'] as List)
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    } catch (_) {
      return const [];
    }
  }

  static Future<Map<String, dynamic>> getSyncReport({
    int? storeId,
    String? startDate,
    String? endDate,
    Dio? dioOverride,
  }) async {
    try {
      final dio = dioOverride ?? ApiService.getDio();
      final resp = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'getOfflineSyncReport',
          if (storeId != null && storeId > 0) 'store_id': storeId.toString(),
          if (startDate != null && startDate.isNotEmpty) 'start_date': startDate,
          if (endDate != null && endDate.isNotEmpty) 'end_date': endDate,
        }),
      );
      return _parseMap(resp.data) ??
          {'success': false, 'message': 'Format respons tidak valid'};
    } on DioException catch (e) {
      final errMap = _parseMap(e.response?.data);
      return {
        'success': false,
        'http_status': e.response?.statusCode,
        'message': (errMap?['message'] ?? e.message ?? 'Gagal memuat laporan sync')
            .toString(),
      };
    } catch (e) {
      return {'success': false, 'message': e.toString()};
    }
  }

  static Map<String, dynamic>? _parseMap(dynamic raw) {
    if (raw is Map<String, dynamic>) return raw;
    if (raw is Map) return Map<String, dynamic>.from(raw);
    if (raw is String && raw.trim().isNotEmpty) {
      try {
        final dec = jsonDecode(raw);
        if (dec is Map) return Map<String, dynamic>.from(dec);
      } catch (_) {}
    }
    return null;
  }
}
