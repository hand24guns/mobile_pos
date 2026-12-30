import 'dart:convert';
import 'package:dio/dio.dart';
import '../local/local_database.dart';
import 'api_service.dart';

class StoreService {
  // ============================================================
  // GET STORES — Ambil daftar outlet/store yang dapat diakses user
  // RPC: POST /penjualan.php (action: getStores)
  // ============================================================
  static Future<List<Map<String, dynamic>>> getStores({int? userId}) async {
    final dio = ApiService.getDio();
    dynamic responseData;

    try {
      final response = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'getStores',
          if (userId != null && userId > 0) 'user_id': userId,
        }),
      );
      responseData = response.data;
    } catch (_) {
      return [];
    }

    final data = _parseResponse(responseData);
    final rawList = data['data'] ?? data['stores'];
    if (rawList is List) {
      return List<Map<String, dynamic>>.from(
        rawList.whereType<Map>().map((e) => Map<String, dynamic>.from(e)),
      );
    }

    return [];
  }

  // ============================================================
  // GET ORGANISASI ID — Ambil ID organisasi & status FnB suatu store
  // RPC: POST /penjualan.php (action: getOrganisasiID)
  // ============================================================
  static Future<Map<String, dynamic>> getOrganisasiId(int storeId) async {
    final dio = ApiService.getDio();
    dynamic responseData;

    try {
      final response = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'getOrganisasiID',
          'store_id': storeId,
        }),
      );
      responseData = response.data;
    } catch (_) {
      return {
        'organisasi_id': 0,
        'is_fnb': false,
        'dim_zona_id': null,
        'zona_kode': '',
        'zona_nama': '',
      };
    }

    final data = _parseResponse(responseData);
    final payload = (data['data'] is Map<String, dynamic>)
        ? data['data'] as Map<String, dynamic>
        : data;

    final rawOrgId = payload['organisasi_id'] ?? data['organisasi_id'];
    final organisasiId = int.tryParse(rawOrgId?.toString() ?? '') ?? 0;
    final rawIsFnb = payload['is_fnb'] ?? data['is_fnb'];
    final bool isFnb = rawIsFnb == 1 || rawIsFnb == true || rawIsFnb == '1';
    final rawIsPoint = payload['is_point'] ?? data['is_point'];
    final int isPoint = int.tryParse(rawIsPoint?.toString() ?? '') ?? 0;
    final rawLoyaltyCfg = payload['loyalty_config'] ?? data['loyalty_config'];
    final Map<String, dynamic>? loyaltyConfig = rawLoyaltyCfg is Map
        ? Map<String, dynamic>.from(rawLoyaltyCfg)
        : null;
    final int? dimZonaId =
        _parseNullableZonaId(payload['dim_zona_id'] ?? data['dim_zona_id']);
    final String zonaKode =
        (payload['zona_kode'] ?? data['zona_kode'] ?? '').toString().trim();
    final String zonaNama =
        (payload['zona_nama'] ?? data['zona_nama'] ?? '').toString().trim();

    return {
      'organisasi_id': organisasiId,
      'is_fnb': isFnb,
      'dim_zona_id': dimZonaId,
      'zona_kode': zonaKode,
      'zona_nama': zonaNama,
      'is_point': isPoint,
      if (loyaltyConfig != null) 'loyalty_config': loyaltyConfig,
    };
  }

  // ============================================================
  // GET STORE DATA — Ambil detail profil store (nama, alamat, logo, dll)
  // RPC: POST /penjualan.php (action: getStoreData)
  // ============================================================
  static Future<Map<String, dynamic>> getStoreData(int storeId) async {
    final dio = ApiService.getDio();
    dynamic responseData;

    try {
      final response = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'getStoreData',
          'store_id': storeId,
        }),
      );
      responseData = response.data;
    } catch (_) {
      return {};
    }

    final data = _parseResponse(responseData);
    final result = (data['data'] is Map<String, dynamic>)
        ? Map<String, dynamic>.from(data['data'] as Map<String, dynamic>)
        : Map<String, dynamic>.from(data);

    if (result['loyalty_config'] is Map) {
      result['loyalty_config'] =
          Map<String, dynamic>.from(result['loyalty_config'] as Map);
    }
    result['dim_zona_id'] = _parseNullableZonaId(result['dim_zona_id']);
    result['zona_kode'] = (result['zona_kode'] ?? '').toString().trim();
    result['zona_nama'] = (result['zona_nama'] ?? '').toString().trim();
    return result;
  }

  // ============================================================
  // GET OUTLET SETTINGS — Ambil setting lengkap outlet yang dapat diakses user
  // RPC: POST /penjualan.php (action: getOutletSetting)
  // ============================================================
  static Future<List<Map<String, dynamic>>> getOutletSettings({int? userId}) async {
    final dio = ApiService.getDio();
    dynamic responseData;

    try {
      final response = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'getOutletSetting',
          if (userId != null && userId > 0) 'user_id': userId,
        }),
      );
      responseData = response.data;
    } catch (_) {
      return [];
    }

    final data = _parseResponse(responseData);
    final rawList = data['stores'] ?? data['data'];
    if (rawList is List) {
      return List<Map<String, dynamic>>.from(
        rawList.whereType<Map>().map((e) => Map<String, dynamic>.from(e)),
      );
    }

    return [];
  }

  // ============================================================
  // UPDATE OUTLET SETTING — Update setting outlet (No HP, Alamat, NPWP, WA, Tax, Note)
  // RPC: POST /penjualan.php (action: updateOutletSetting)
  // ============================================================
  static Future<Map<String, dynamic>> updateOutletSetting({
    required int storeId,
    required String telp,
    required String alamat,
    required String npwp,
    required bool wa,
    required double tax,
    required String note,
  }) async {
    final dio = ApiService.getDio();
    dynamic responseData;

    try {
      final response = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'updateOutletSetting',
          'store_id': storeId.toString(),
          'telp': telp,
          'alamat': alamat,
          'npwp': npwp,
          'wa': wa ? '1' : '0',
          'tax': tax.toString(),
          'note': note,
        }),
      );
      responseData = response.data;
    } catch (_) {
      return {'success': false, 'message': 'Gagal menyimpan data outlet'};
    }

    return _parseResponse(responseData);
  }

  // ── Helper parsing store id & nama ─────────────────────────
  /// Ekstrak store ID (`id` / `dim_divisi_id` / `store_id`) secara aman.
  static int? parseStoreId(Map<String, dynamic> store) {
    final raw = store['id'] ?? store['dim_divisi_id'] ?? store['store_id'];
    final id = int.tryParse(raw?.toString().trim() ?? '');
    return (id != null && id > 0) ? id : null;
  }

  /// Ekstrak nama toko (`nama` / `store_name` / `name`) tanpa fallback kode.
  static String parseStoreName(Map<String, dynamic> store) {
    final raw = store['nama'] ?? store['store_name'] ?? store['name'] ?? '';
    return raw.toString().trim();
  }

  /// Ambil cache nama toko (`store_id -> nama`) dari SQLite `local_stores`
  /// sebagai fallback bila `getStores` sedang tidak dapat diakses / offline.
  static Future<Map<int, String>> getLocalStoreNames() async {
    try {
      final db = await LocalDatabase.instance.ensureInitialized();
      if (db == null) return const {};
      final rows = await db.query('local_stores', columns: ['store_id', 'nama']);
      final map = <int, String>{};
      for (final row in rows) {
        final id = int.tryParse(row['store_id']?.toString() ?? '');
        final nama = (row['nama'] ?? '').toString().trim();
        if (id != null && id > 0 && nama.isNotEmpty) {
          map[id] = nama;
        }
      }
      return map;
    } catch (_) {
      return const {};
    }
  }

  /// Memetakan hasil [getStores] menjadi daftar outlet valid & map `id -> nama`,
  /// ter-filter ketat sesuai [allowedOutlets] dari session (fail-closed bila
  /// [allowedOutlets] kosong).
  ///
  /// Jika [rawStores] berisi store yang cocok dengan [allowedOutlets], daftar
  /// outlet mengikuti hasil server (sesuai organisasi & status aktif user)
  /// sehingga ID store non-aktif / di luar organisasi tidak muncul sebagai kode.
  /// Jika [rawStores] kosong/gagal, daftar [allowedOutlets] dipertahankan dan
  /// nama tetap dilengkapi dari [fallbackNames] bila tersedia.
  static ({List<int> outlets, Map<int, String> names}) resolveAccessibleStores({
    required List<int> allowedOutlets,
    required List<Map<String, dynamic>> rawStores,
    Map<int, String> fallbackNames = const {},
  }) {
    final uniqueAllowed = <int>[];
    for (final id in allowedOutlets) {
      if (id > 0 && !uniqueAllowed.contains(id)) {
        uniqueAllowed.add(id);
      }
    }
    if (uniqueAllowed.isEmpty) {
      return (outlets: const <int>[], names: const <int, String>{});
    }
    final allowedSet = uniqueAllowed.toSet();

    final matchedOutlets = <int>[];
    final names = <int, String>{};

    for (final s in rawStores) {
      final id = parseStoreId(s);
      if (id == null || !allowedSet.contains(id)) continue;
      if (!matchedOutlets.contains(id)) {
        matchedOutlets.add(id);
      }
      final nama = parseStoreName(s);
      if (nama.isNotEmpty) {
        names[id] = nama;
      }
    }

    for (final entry in fallbackNames.entries) {
      final trimmed = entry.value.trim();
      if (trimmed.isEmpty || !allowedSet.contains(entry.key)) continue;
      names.putIfAbsent(entry.key, () => trimmed);
    }

    final resolvedOutlets =
        matchedOutlets.isNotEmpty ? matchedOutlets : uniqueAllowed;

    return (outlets: resolvedOutlets, names: names);
  }

  // ── Helper parsing zona ID nullable ────────────────────────
  static int? _parseNullableZonaId(dynamic raw) {
    final parsed = int.tryParse(raw?.toString() ?? '');
    return (parsed != null && parsed > 0) ? parsed : null;
  }

  // ── Helper parsing response JSON / Map ─────────────────────
  static Map<String, dynamic> _parseResponse(dynamic rawData) {
    if (rawData is Map<String, dynamic>) {
      return rawData;
    } else if (rawData is Map) {
      return Map<String, dynamic>.from(rawData);
    } else if (rawData is String && rawData.trim().isNotEmpty) {
      final jsonStart = rawData.indexOf('{');
      if (jsonStart >= 0) {
        try {
          final decoded = jsonDecode(rawData.substring(jsonStart));
          if (decoded is Map) {
            return Map<String, dynamic>.from(decoded);
          }
        } catch (_) {}
      }
    }
    return {};
  }
}
