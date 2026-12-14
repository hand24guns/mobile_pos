import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';
import '../services/api_service.dart';
import '../services/device_identity_service.dart';
import '../services/session_service.dart';
import 'clock_service.dart';
import 'local_database.dart';
import 'local_invoice_number_generator.dart';

class LocalDeviceConfig {
  final String baseUrl;
  final int storeId;
  final int organisasiId;
  final int deviceId;
  final String deviceToken;
  final String? androidId;
  final String deviceCode;
  final String deviceName;
  final String storeKode;
  final bool offlineFirstEnabled;
  final bool isActive;
  final bool reclaimed;
  final int lastRegisteredAt;
  final int? lastSnapshotAt;
  final String? snapshotHash;

  const LocalDeviceConfig({
    required this.baseUrl,
    required this.storeId,
    required this.organisasiId,
    required this.deviceId,
    required this.deviceToken,
    required this.androidId,
    required this.deviceCode,
    required this.deviceName,
    required this.storeKode,
    required this.offlineFirstEnabled,
    required this.isActive,
    required this.reclaimed,
    required this.lastRegisteredAt,
    this.lastSnapshotAt,
    this.snapshotHash,
  });

  String get badgeLabel => deviceCode.isNotEmpty ? 'Dev $deviceCode' : '';

  factory LocalDeviceConfig.fromRow(Map<String, Object?> row) {
    return LocalDeviceConfig(
      baseUrl: (row['base_url'] ?? '').toString(),
      storeId: (row['store_id'] as num?)?.toInt() ?? 0,
      organisasiId: (row['organisasi_id'] as num?)?.toInt() ?? 0,
      deviceId: (row['device_id'] as num?)?.toInt() ?? 0,
      deviceToken: (row['device_token'] ?? '').toString(),
      androidId: row['android_id']?.toString(),
      deviceCode: (row['device_code'] ?? '').toString().toUpperCase(),
      deviceName: (row['device_name'] ?? '').toString(),
      storeKode: (row['store_kode'] ?? '').toString(),
      offlineFirstEnabled: ((row['offline_first_enabled'] as num?)?.toInt() ?? 0) == 1,
      isActive: ((row['is_active'] as num?)?.toInt() ?? 1) == 1,
      reclaimed: ((row['reclaimed'] as num?)?.toInt() ?? 0) == 1,
      lastRegisteredAt: (row['last_registered_at'] as num?)?.toInt() ?? 0,
      lastSnapshotAt: (row['last_snapshot_at'] as num?)?.toInt(),
      snapshotHash: row['snapshot_hash']?.toString(),
    );
  }
}

class DeviceRegistrationResult {
  final LocalDeviceConfig? config;
  final bool registered;
  final bool fromCache;
  final bool unsupportedByServer;
  final bool offlineFirstEnabled;
  final int lastSeriesToday;
  final String? dateYmd;
  final String? errorCode;
  final String? message;

  const DeviceRegistrationResult({
    this.config,
    this.registered = false,
    this.fromCache = false,
    this.unsupportedByServer = false,
    this.offlineFirstEnabled = false,
    this.lastSeriesToday = 0,
    this.dateYmd,
    this.errorCode,
    this.message,
  });

  String get deviceCode => config?.deviceCode ?? '';
}

/// Manajemen registrasi perangkat permanen (`A`–`Z`) per outlet dan
/// sinkronisasi status `offline_first_enabled` + counter seri harian.
///
/// Selalu aman terhadap backend versi lama / custom URL: bila server membalas
/// `'Action tidak dikenali'`, HTTP 404, atau format tak dikenal, mengembalikan
/// `unsupportedByServer: true, offlineFirstEnabled: false` tanpa melempar error.
class DeviceConfigService {
  DeviceConfigService._();

  /// Daftarkan atau auto-reclaim kode device (`A`–`Z`) untuk [storeId].
  static Future<DeviceRegistrationResult> registerDevice({
    required int storeId,
    required int organisasiId,
    Dio? dioOverride,
    String? deviceTokenOverride,
    DeviceIdentity? identityOverride,
    String? baseUrlOverride,
  }) async {
    if (storeId <= 0) {
      return const DeviceRegistrationResult(
        message: 'store_id tidak valid',
      );
    }

    final scopedUrl = (baseUrlOverride ?? ApiService.baseUrl).trim();
    final deviceToken = (deviceTokenOverride ??
            await _safeGetDeviceToken())
        .trim();
    if (deviceToken.isEmpty) {
      return const DeviceRegistrationResult(
        message: 'device_token kosong',
      );
    }

    final identity =
        identityOverride ?? await DeviceIdentityService.getIdentity();
    final sanitizedAndroidId =
        DeviceIdentityService.sanitizeAndroidId(identity.androidId);

    Map<String, dynamic> data;
    try {
      final dio = dioOverride ?? ApiService.getDio();
      final response = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'registerDevice',
          'store_id': storeId.toString(),
          if (organisasiId > 0) 'organisasi_id': organisasiId.toString(),
          'device_token': deviceToken,
          if (sanitizedAndroidId != null) 'android_id': sanitizedAndroidId,
          if (identity.deviceName.isNotEmpty)
            'device_name': identity.deviceName,
        }),
      );

      final parsed = _parseResponseMap(response.data);
      if (parsed == null) {
        return const DeviceRegistrationResult(
          unsupportedByServer: true,
          offlineFirstEnabled: false,
          message: 'Respons registerDevice tidak dikenali',
        );
      }
      data = parsed;
    } on DioException catch (e) {
      final status = e.response?.statusCode;
      if (status == 404 || status == 405) {
        return const DeviceRegistrationResult(
          unsupportedByServer: true,
          offlineFirstEnabled: false,
          message: 'Server belum mendukung endpoint offline-first',
        );
      }

      // Cek apakah server lama mengembalikan body error 'Action tidak dikenali'
      final errMap = _parseResponseMap(e.response?.data);
      if (errMap != null && _isUnsupportedActionResponse(errMap)) {
        return const DeviceRegistrationResult(
          unsupportedByServer: true,
          offlineFirstEnabled: false,
          message: 'Server versi lama (action registerDevice belum tersedia)',
        );
      }

      // Network / timeout -> fallback baca cache lokal jika ada
      final cached = await getCachedConfig(storeId, baseUrl: scopedUrl);
      if (cached != null) {
        final dbReady = LocalDatabase.instance.isAvailable;
        return DeviceRegistrationResult(
          config: cached,
          registered: true,
          fromCache: true,
          offlineFirstEnabled:
              cached.offlineFirstEnabled && cached.isActive && dbReady,
          message: e.message ?? 'Menggunakan cache konfigurasi device',
        );
      }

      return DeviceRegistrationResult(
        offlineFirstEnabled: false,
        message: e.message ?? 'Gagal menghubungi server untuk registerDevice',
      );
    } catch (e) {
      debugPrint('[DeviceConfigService] registerDevice error: $e');
      return DeviceRegistrationResult(
        offlineFirstEnabled: false,
        message: e.toString(),
      );
    }

    // Respons berhasil diterima dari server
    if (_isUnsupportedActionResponse(data)) {
      return const DeviceRegistrationResult(
        unsupportedByServer: true,
        offlineFirstEnabled: false,
        message: 'Server belum mendukung registerDevice',
      );
    }

    if (data['success'] != true) {
      final errCode = (data['error_code'] ?? '').toString().trim();
      final msg = (data['message'] ?? 'Registrasi device gagal').toString();

      if (errCode == 'DEVICE_INACTIVE') {
        await _markDeviceInactiveLocally(storeId, scopedUrl);
      }

      return DeviceRegistrationResult(
        registered: false,
        offlineFirstEnabled: false,
        errorCode: errCode.isEmpty ? null : errCode,
        message: msg,
      );
    }

    return _persistServerDeviceResponse(
      data: data,
      scopedUrl: scopedUrl,
      fallbackStoreId: storeId,
      fallbackOrgId: organisasiId,
      deviceToken: deviceToken,
      androidId: sanitizedAndroidId,
    );
  }

  /// Cek status terbaru `offline_first_enabled`, `clock_offset`, dan
  /// `last_series_today` untuk perangkat yang sudah terdaftar.
  static Future<DeviceRegistrationResult> refreshDeviceSeriesStatus({
    required int storeId,
    String? dateYmd,
    Dio? dioOverride,
    String? deviceTokenOverride,
    String? baseUrlOverride,
  }) async {
    if (storeId <= 0) {
      return const DeviceRegistrationResult(message: 'store_id tidak valid');
    }

    final scopedUrl = (baseUrlOverride ?? ApiService.baseUrl).trim();
    final deviceToken = (deviceTokenOverride ??
            await _safeGetDeviceToken())
        .trim();
    if (deviceToken.isEmpty) {
      return const DeviceRegistrationResult(message: 'device_token kosong');
    }

    Map<String, dynamic> data;
    try {
      final dio = dioOverride ?? ApiService.getDio();
      final response = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'getDeviceSeriesStatus',
          'store_id': storeId.toString(),
          'device_token': deviceToken,
          if (dateYmd != null && dateYmd.trim().isNotEmpty)
            'date_ymd': dateYmd.trim(),
        }),
      );

      final parsed = _parseResponseMap(response.data);
      if (parsed == null) {
        return const DeviceRegistrationResult(
          unsupportedByServer: true,
          offlineFirstEnabled: false,
        );
      }
      data = parsed;
    } on DioException catch (e) {
      final status = e.response?.statusCode;
      if (status == 404 || status == 405) {
        return const DeviceRegistrationResult(
          unsupportedByServer: true,
          offlineFirstEnabled: false,
        );
      }
      final cached = await getCachedConfig(storeId, baseUrl: scopedUrl);
      return DeviceRegistrationResult(
        config: cached,
        registered: cached != null,
        fromCache: cached != null,
        offlineFirstEnabled: (cached?.offlineFirstEnabled ?? false) &&
            (cached?.isActive ?? false) &&
            LocalDatabase.instance.isAvailable,
        message: e.message,
      );
    } catch (e) {
      return DeviceRegistrationResult(
        offlineFirstEnabled: false,
        message: e.toString(),
      );
    }

    if (_isUnsupportedActionResponse(data)) {
      return const DeviceRegistrationResult(
        unsupportedByServer: true,
        offlineFirstEnabled: false,
      );
    }

    if (data['success'] != true) {
      final errCode = (data['error_code'] ?? '').toString().trim();
      return DeviceRegistrationResult(
        registered: false,
        offlineFirstEnabled: false,
        errorCode: errCode.isEmpty ? null : errCode,
        message: (data['message'] ?? '').toString(),
      );
    }

    final existing = await getCachedConfig(storeId, baseUrl: scopedUrl);
    return _persistServerDeviceResponse(
      data: data,
      scopedUrl: scopedUrl,
      fallbackStoreId: storeId,
      fallbackOrgId: existing?.organisasiId ?? 0,
      deviceToken: deviceToken,
      androidId: existing?.androidId,
    );
  }

  /// Baca konfigurasi device tersimpan di SQLite untuk [storeId].
  static Future<LocalDeviceConfig?> getCachedConfig(
    int storeId, {
    String? baseUrl,
  }) async {
    try {
      final db = await LocalDatabase.instance.ensureInitialized();
      if (db == null) return null;
      final scopedUrl = (baseUrl ?? ApiService.baseUrl).trim();
      final rows = await db.query(
        'local_device_config',
        where: 'base_url = ? AND store_id = ?',
        whereArgs: [scopedUrl, storeId],
        limit: 1,
      );
      if (rows.isEmpty) return null;
      return LocalDeviceConfig.fromRow(rows.first);
    } catch (e) {
      debugPrint('[DeviceConfigService] getCachedConfig error: $e');
      return null;
    }
  }

  /// Ambil semua konfigurasi device tersimpan untuk [baseUrl] aktif.
  static Future<List<LocalDeviceConfig>> getAllCachedConfigs({
    String? baseUrl,
    Database? dbOverride,
  }) async {
    try {
      final db = dbOverride ?? await LocalDatabase.instance.ensureInitialized();
      if (db == null) return [];
      final scopedUrl = (baseUrl ?? ApiService.baseUrl).trim();
      final rows = await db.query(
        'local_device_config',
        where: "(base_url = '' OR base_url = ?)",
        whereArgs: [scopedUrl],
        orderBy: 'last_registered_at DESC',
      );
      return rows.map(LocalDeviceConfig.fromRow).toList();
    } catch (e) {
      debugPrint('[DeviceConfigService] getAllCachedConfigs error: $e');
      return [];
    }
  }

  /// Ambil 1 konfigurasi device aktif terbaru (memprioritaskan outlet milik user
  /// di [preferredStoreIds]) — dipakai untuk menampilkan chip `Dev A` di HomeScreen.
  static Future<LocalDeviceConfig?> getPrimaryCachedConfig({
    List<int>? preferredStoreIds,
    String? baseUrl,
    Database? dbOverride,
  }) async {
    final configs = await getAllCachedConfigs(
      baseUrl: baseUrl,
      dbOverride: dbOverride,
    );
    if (configs.isEmpty) return null;
    final active = configs.where((c) => c.isActive && c.deviceCode.isNotEmpty);
    if (preferredStoreIds != null && preferredStoreIds.isNotEmpty) {
      final allowed = preferredStoreIds.toSet();
      for (final c in active) {
        if (allowed.contains(c.storeId)) return c;
      }
    }
    return active.isNotEmpty ? active.first : configs.first;
  }

  static Future<DeviceRegistrationResult> _persistServerDeviceResponse({
    required Map<String, dynamic> data,
    required String scopedUrl,
    required int fallbackStoreId,
    required int fallbackOrgId,
    required String deviceToken,
    required String? androidId,
  }) async {
    final deviceCode =
        (data['device_code'] ?? '').toString().trim().toUpperCase();
    if (deviceCode.isEmpty) {
      return const DeviceRegistrationResult(
        unsupportedByServer: true,
        offlineFirstEnabled: false,
        message: 'Respons registerDevice tidak memuat device_code',
      );
    }

    final storeId = _parseInt(data['store_id'], fallbackStoreId);
    final orgId = _parseInt(data['organisasi_id'], fallbackOrgId);
    final deviceId = _parseInt(data['device_id'], 0);
    final storeKode = (data['store_kode'] ?? '').toString().trim().isNotEmpty
        ? (data['store_kode'] ?? '').toString().trim()
        : storeId.toString();
    final deviceName = (data['device_name'] ?? '').toString().trim();
    final serverOfflineFlag = _parseBool(data['offline_first_enabled']);
    final isActive =
        data.containsKey('is_active') ? _parseBool(data['is_active']) : true;
    final reclaimed = _parseBool(data['reclaimed']);
    final serverLastSeries = _parseInt(
      data['last_series_today'] ?? data['last_series'],
      0,
    );

    // Sinkronkan jam perangkat dengan waktu server
    final serverTimeMs = _parseNullableInt(data['server_time_ms']);
    final serverTimeIso = data['server_time']?.toString();
    await ClockService.instance.syncFromServer(
      serverTimeMs: serverTimeMs,
      serverTimeIso: serverTimeIso,
    );

    final effectiveNow = ClockService.instance.effectiveNow();
    final rawDateYmd = (data['date_ymd'] ?? '').toString().trim();
    final dateYmd = RegExp(r'^\d{6}$').hasMatch(rawDateYmd)
        ? rawDateYmd
        : ClockService.formatWibDateYmd(effectiveNow);

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    int mergedSeries = serverLastSeries;
    int? preservedSnapshotAt;
    String? preservedSnapshotHash;

    final db = await LocalDatabase.instance.ensureInitialized();
    final dbReady = db != null;

    if (db != null) {
      try {
        await db.transaction((txn) async {
          // Pertahankan metadata snapshot yang sudah ada (SQLite 3.8 compatible)
          final existingRows = await txn.query(
            'local_device_config',
            columns: ['last_snapshot_at', 'snapshot_hash', 'android_id'],
            where: 'base_url = ? AND store_id = ?',
            whereArgs: [scopedUrl, storeId],
            limit: 1,
          );
          String? persistedAndroidId = androidId;
          if (existingRows.isNotEmpty) {
            preservedSnapshotAt =
                (existingRows.first['last_snapshot_at'] as num?)?.toInt();
            preservedSnapshotHash =
                existingRows.first['snapshot_hash']?.toString();
            persistedAndroidId ??= existingRows.first['android_id']?.toString();
          }

          await txn.insert(
            'local_device_config',
            {
              'base_url': scopedUrl,
              'store_id': storeId,
              'organisasi_id': orgId,
              'device_id': deviceId,
              'device_token': deviceToken,
              'android_id': persistedAndroidId,
              'device_code': deviceCode,
              'device_name': deviceName,
              'store_kode': storeKode,
              'offline_first_enabled': serverOfflineFlag ? 1 : 0,
              'is_active': isActive ? 1 : 0,
              'reclaimed': reclaimed ? 1 : 0,
              'last_registered_at': nowMs,
              'last_snapshot_at': preservedSnapshotAt,
              'snapshot_hash': preservedSnapshotHash,
            },
            conflictAlgorithm: ConflictAlgorithm.replace,
          );

          mergedSeries = await LocalInvoiceNumberGenerator.syncCounterAtLeast(
            db: txn,
            storeId: storeId,
            dateYmd: dateYmd,
            deviceCode: deviceCode,
            serverLastSeries: serverLastSeries,
            baseUrl: scopedUrl,
          );
        });
      } catch (e) {
        debugPrint('[DeviceConfigService] Gagal simpan local_device_config: $e');
      }
    }

    final config = LocalDeviceConfig(
      baseUrl: scopedUrl,
      storeId: storeId,
      organisasiId: orgId,
      deviceId: deviceId,
      deviceToken: deviceToken,
      androidId: androidId,
      deviceCode: deviceCode,
      deviceName: deviceName,
      storeKode: storeKode,
      offlineFirstEnabled: serverOfflineFlag,
      isActive: isActive,
      reclaimed: reclaimed,
      lastRegisteredAt: nowMs,
      lastSnapshotAt: preservedSnapshotAt,
      snapshotHash: preservedSnapshotHash,
    );

    return DeviceRegistrationResult(
      config: config,
      registered: true,
      fromCache: false,
      unsupportedByServer: false,
      offlineFirstEnabled: serverOfflineFlag && isActive && dbReady,
      lastSeriesToday: mergedSeries,
      dateYmd: dateYmd,
    );
  }

  static Future<void> _markDeviceInactiveLocally(
    int storeId,
    String scopedUrl,
  ) async {
    try {
      final db = await LocalDatabase.instance.ensureInitialized();
      if (db == null) return;
      await db.update(
        'local_device_config',
        {'is_active': 0, 'offline_first_enabled': 0},
        where: 'base_url = ? AND store_id = ?',
        whereArgs: [scopedUrl, storeId],
      );
    } catch (_) {}
  }

  static Future<String> _safeGetDeviceToken() async {
    try {
      return await SessionService.getDeviceToken();
    } catch (_) {
      return '';
    }
  }

  static bool _isUnsupportedActionResponse(Map<String, dynamic> data) {
    if (data['success'] == true) return false;
    final msg = (data['message'] ?? '').toString().toLowerCase();
    return msg.contains('action tidak dikenali') ||
        msg.contains('unknown action') ||
        msg.contains('not found');
  }

  static Map<String, dynamic>? _parseResponseMap(dynamic raw) {
    if (raw is Map<String, dynamic>) return raw;
    if (raw is Map) return Map<String, dynamic>.from(raw);
    if (raw is String && raw.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) return decoded;
        if (decoded is Map) return Map<String, dynamic>.from(decoded);
      } catch (_) {}
    }
    return null;
  }

  static bool _parseBool(dynamic v) =>
      v == true || v == 1 || v == '1' || v == 'true';

  static int _parseInt(dynamic v, int fallback) {
    if (v is num) return v.toInt();
    return int.tryParse(v?.toString() ?? '') ?? fallback;
  }

  static int? _parseNullableInt(dynamic v) {
    if (v == null) return null;
    if (v is num) return v.toInt();
    return int.tryParse(v.toString());
  }
}
