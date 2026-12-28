import 'dart:convert';
import 'package:dio/dio.dart';
import 'api_service.dart';

class PosDataService {
  // ============================================================
  // GET NEXT ORDER / INVOICE NUMBER
  // RPC: POST /penjualan.php (action: getNumber)
  // ============================================================
  static Future<String> getNextOrderNumber({
    required int storeId,
    required String deviceToken,
  }) async {
    final dio = ApiService.getDio();
    dynamic responseData;

    try {
      final res = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'getNumber',
          'store_id': storeId,
          'device_token': deviceToken,
        }),
      );
      responseData = res.data;
    } catch (_) {
      return '';
    }

    final data = _parseData(responseData);
    final payload = (data['data'] is Map<String, dynamic>)
        ? data['data'] as Map<String, dynamic>
        : data;

    return (payload['number'] ?? payload['invoice_number'] ?? '').toString();
  }

  // ============================================================
  // GET CHANNELS (Sales Types: Dine In, Takeaway, Delivery, etc.)
  // RPC: POST /penjualan.php (action: getChannels)
  // ============================================================
  static Future<List<Map<String, dynamic>>> getChannels({
    required int organisasiId,
  }) async {
    final dio = ApiService.getDio();
    dynamic responseData;

    try {
      final res = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'getChannels',
          'organisasi_id': organisasiId,
        }),
      );
      responseData = res.data;
    } catch (_) {
      return [];
    }

    final data = _parseData(responseData);
    final raw = data['data'] ?? data['channels'] ?? [];
    if (raw is List) {
      return raw
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    }
    return [];
  }

  // ============================================================
  // GET CARA BAYAR (Payment Methods: Cash, EDC, QRIS, Transfer, etc.)
  // RPC: POST /penjualan.php (action: getCaraBayar)
  // ============================================================
  static Future<List<Map<String, dynamic>>> getCaraBayar({
    required int organisasiId,
  }) async {
    final dio = ApiService.getDio();
    dynamic responseData;

    try {
      final res = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'getCaraBayar',
          'organisasi_id': organisasiId,
        }),
      );
      responseData = res.data;
    } catch (_) {
      return [];
    }

    final data = _parseData(responseData);
    final raw = data['data'] ?? data['payment_methods'] ?? [];
    if (raw is List) {
      return raw
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    }
    return [];
  }

  // ============================================================
  // F2-3: Helper Masking PII Member (Nama & Email)
  // ============================================================
  static String maskName(String raw) {
    final clean = raw.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (clean.isEmpty) return '';
    if (clean.contains('*')) return clean;
    final parts = clean.split(' ');
    return parts.map((part) {
      if (part.length <= 1) return '*';
      if (part.length == 2) return '${part[0]}*';
      final stars = '*' * (part.length - 2 > 4 ? 4 : part.length - 2);
      return '${part[0]}$stars${part[part.length - 1]}';
    }).join(' ');
  }

  static String maskEmail(String raw) {
    final clean = raw.trim();
    if (clean.isEmpty || !clean.contains('@')) return '';
    if (clean.contains('*')) return clean;
    final idx = clean.indexOf('@');
    final local = clean.substring(0, idx).trim();
    final domain = clean.substring(idx + 1).trim();
    if (local.isEmpty || domain.isEmpty) return '';

    final String maskedLocal;
    if (local.length <= 1) {
      maskedLocal = '*';
    } else if (local.length == 2) {
      maskedLocal = '${local[0]}*';
    } else {
      maskedLocal = '${local[0]}***${local[local.length - 1]}';
    }

    final dotIdx = domain.lastIndexOf('.');
    final String maskedDom;
    if (dotIdx > 0) {
      final domName = domain.substring(0, dotIdx);
      final domTld = domain.substring(dotIdx);
      maskedDom = '${domName.length <= 1 ? '*' : '${domName[0]}***'}$domTld';
    } else {
      maskedDom = domain.length <= 1 ? '*' : '${domain[0]}***';
    }
    return '$maskedLocal@$maskedDom';
  }

  // ============================================================
  // SEARCH MEMBER / CUSTOMER
  // RPC: POST /penjualan.php (action: searchMember)
  // F2-3: Tidak menarik email mentah massal; gunakan email_masked/has_email.
  // ============================================================
  static Future<List<Map<String, dynamic>>> searchMember({
    required String keyword,
    required int organisasiId,
    int storeId = 0,
  }) async {
    final dio = ApiService.getDio();
    dynamic responseData;

    try {
      final res = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'searchMember',
          'keyword': keyword,
          'term': keyword,
          'organisasi_id': organisasiId,
          'include_email': '0',
          if (storeId > 0) 'store_id': storeId,
        }),
      );
      responseData = res.data;
    } catch (_) {
      return [];
    }

    final data = _parseData(responseData);
    final raw = data['data'] ?? data['members'] ?? [];
    if (raw is List) {
      return raw.whereType<Map>().map((e) {
        final m = Map<String, dynamic>.from(e);
        final rawEmail = (m['email'] ?? '').toString().trim();
        final serverMasked = (m['email_masked'] ?? '').toString().trim();
        final maskedEmail =
            serverMasked.isNotEmpty ? serverMasked : maskEmail(rawEmail);
        final hasEmail = m['has_email'] == true ||
            m['has_email'] == 1 ||
            maskedEmail.isNotEmpty;
        // Jangan ekspos email mentah ke UI/state daftar pencarian member
        m['email'] = '';
        m['email_masked'] = maskedEmail;
        m['has_email'] = hasEmail;
        return m;
      }).toList();
    }
    return [];
  }

  // ============================================================
  // CEK HP MEMBER
  // RPC: POST /penjualan.php (action: cekHPMember)
  // F2-3: Normalisasi nama termasking agar PII tidak pernah tampil penuh.
  // ============================================================
  static Future<Map<String, dynamic>> checkMemberHp({
    required String hp,
    required int organisasiId,
  }) async {
    final dio = ApiService.getDio();
    dynamic responseData;

    try {
      final res = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'cekHPMember',
          'hp': hp,
          'organisasi_id': organisasiId,
        }),
      );
      responseData = res.data;
    } catch (_) {
      return {
        'success': false,
        'exists': false,
        'network_error': true,
        'message': 'Gagal terhubung ke server',
      };
    }

    final parsed = _parseData(responseData);
    final exists = parsed['exists'] == true || parsed['success'] == true;
    final rawNama =
        (parsed['nama_masked'] ?? parsed['nama'] ?? '').toString().trim();
    final maskedNama = rawNama.isNotEmpty ? maskName(rawNama) : '';
    return {
      ...parsed,
      'success': exists,
      'exists': exists,
      'nama': maskedNama,
      'nama_masked': maskedNama,
    };
  }

  // ============================================================
  // INSERT MEMBER BARU
  // RPC: POST /penjualan.php (action: insertMember)
  // ============================================================
  static Future<Map<String, dynamic>> createMember({
    required String nama,
    required String hp,
    String? email,
    String? ig,
    String? tglLahir,
    required int organisasiId,
    int storeId = 0,
  }) async {
    final dio = ApiService.getDio();
    dynamic responseData;

    final body = {
      'nama': nama,
      'hp': hp,
      'email': email ?? '',
      'ig': ig ?? '',
      'tgl_lahir': tglLahir ?? '',
      'organisasi_id': organisasiId,
      if (storeId > 0) 'store_id': storeId,
    };

    try {
      final res = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'insertMember',
          ...body,
        }),
      );
      responseData = res.data;
    } catch (_) {
      return {'success': false, 'message': 'Gagal terhubung ke server'};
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
