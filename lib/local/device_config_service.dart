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
  final bool requiresApproval;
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
    this.requiresApproval = false,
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

  static final Map<String, Future<DeviceRegistrationResult>>
      _inFlightRegistrations = {};
  static final Map<String, Future<DeviceRegistrationResult>>
      _inFlightStatusChecks = {};

  /// F2-9: Validasi format & kalender date_ymd (YYMMDD).
  static bool isValidDateYmd(String value) {
    final trimmed = value.trim();
    if (!RegExp(r'^\d{6}$').hasMatch(trimmed)) return false;
    final yy = int.parse(trimmed.substring(0, 2));
    final mm = int.parse(trimmed.substring(2, 4));
    final dd = int.parse(trimmed.substring(4, 6));
    if (yy < 20 || yy > 99) return false;
    if (mm < 1 || mm > 12) return false;
    final year = 2000 + yy;
    final dt = DateTime.utc(year, mm, dd);
    return dt.year == year && dt.month == mm && dt.day == dd;
  }

  /// F2-9: Validasi kode perangkat tunggal A–Z.
  static bool isValidDeviceCode(String value) {
    return RegExp(r'^[A-Z]$').hasMatch(value.trim().toUpperCase());
  }

  /// Daftarkan atau auto-reclaim kode device (`A`–`Z`) untuk [storeId].
  /// F2-9: Dilindungi in-flight guard konkuren agar pemanggilan paralel
  /// untuk (baseUrl, storeId, deviceToken) yang sama tidak balapan.
  static Future<DeviceRegistrationResult> registerDevice({
    required int storeId,
    required int organisasiId,
    String? approverUsername,
    String? approverPassword,
    String? approvalReason,
    Dio? dioOverride,
    String? deviceTokenOverride,
    DeviceIdentity? identityOverride,
    String? baseUrlOverride,
  }) async {
    if (storeId <= 0) {
      return const DeviceRegistrationResult(
        registered: false,
        offlineFirstEnabled: false,
        message: 'store_id tidak valid',
      );
    }

    final scopedUrl = (baseUrlOverride ?? ApiService.baseUrl).trim();
    final deviceToken = (deviceTokenOverride ??
            await _safeGetDeviceToken())
        .trim();
    if (deviceToken.isEmpty) {
      return const DeviceRegistrationResult(
        registered: false,
        offlineFirstEnabled: false,
        message: 'device_token kosong',
      );
    }

    final hasApprovalCreds =
        (approverUsername?.trim().isNotEmpty == true) &&
            (approverPassword?.isNotEmpty == true);
    final flightKey = hasApprovalCreds
        ? '$scopedUrl|$storeId|$deviceToken|approval'
        : '$scopedUrl|$storeId|$deviceToken';
    final existing = _inFlightRegistrations[flightKey];
    if (existing != null) {
      return existing;
    }

    final future = _runRegisterDevice(
      storeId: storeId,
      organisasiId: organisasiId,
      scopedUrl: scopedUrl,
      deviceToken: deviceToken,
      approverUsername: approverUsername,
      approverPassword: approverPassword,
      approvalReason: approvalReason,
      dioOverride: dioOverride,
      identityOverride: identityOverride,
    );
    _inFlightRegistrations[flightKey] = future;
    try {
      return await future;
    } finally {
      if (identical(_inFlightRegistrations[flightKey], future)) {
        _inFlightRegistrations.remove(flightKey);
      }
    }
  }

  static Future<DeviceRegistrationResult> _runRegisterDevice({
    required int storeId,
    required int organisasiId,
    required String scopedUrl,
    required String deviceToken,
    String? approverUsername,
    String? approverPassword,
    String? approvalReason,
    Dio? dioOverride,
    DeviceIdentity? identityOverride,
  }) async {

    final identity =
        identityOverride ?? await DeviceIdentityService.getIdentity();
    final sanitizedAndroidId =
        DeviceIdentityService.sanitizeAndroidId(identity.androidId);

    Map<String, dynamic> data;
    try {
      final dio = dioOverride ?? ApiService.getDio(autoLogoutOn401: false);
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
          if (approverUsername != null && approverUsername.trim().isNotEmpty)
            'approver_username': approverUsername.trim(),
          if (approverPassword != null && approverPassword.isNotEmpty)
            'approver_password': approverPassword,
          if (approvalReason != null && approvalReason.trim().isNotEmpty)
            'approval_reason': approvalReason.trim(),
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

      // F2-9 + F3: Error otorisasi/konflik (403/409, mis. DEVICE_REGISTRATION_APPROVAL_REQUIRED /
      // RECLAIM_APPROVAL_REQUIRED / STORE_ACCESS_DENIED) tidak boleh fallback diam-diam ke cache lokal.
      if (status == 403 || status == 409) {
        final errCode = (errMap?['error_code'] ?? '').toString().trim();
        final msg = (errMap?['message'] ?? e.message ?? 'Registrasi device ditolak')
            .toString();
        final reqApproval = errMap?['requires_approval'] == true ||
            errCode == 'DEVICE_REGISTRATION_APPROVAL_REQUIRED' ||
            errCode == 'RECLAIM_APPROVAL_REQUIRED';
        return DeviceRegistrationResult(
          registered: false,
          offlineFirstEnabled: false,
          requiresApproval: reqApproval,
          errorCode: errCode.isEmpty ? null : errCode,
          message: msg,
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
        requiresApproval: data['requires_approval'] == true ||
            errCode == 'DEVICE_REGISTRATION_APPROVAL_REQUIRED' ||
            errCode == 'RECLAIM_APPROVAL_REQUIRED',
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
      return const DeviceRegistrationResult(
        registered: false,
        offlineFirstEnabled: false,
        message: 'store_id tidak valid',
      );
    }
    if (dateYmd != null &&
        dateYmd.trim().isNotEmpty &&
        !isValidDateYmd(dateYmd)) {
      return const DeviceRegistrationResult(
        registered: false,
        offlineFirstEnabled: false,
        errorCode: 'INVALID_DATE_YMD',
        message: 'Format date_ymd tidak valid (wajib YYMMDD).',
      );
    }

    final scopedUrl = (baseUrlOverride ?? ApiService.baseUrl).trim();
    final deviceToken = (deviceTokenOverride ??
            await _safeGetDeviceToken())
        .trim();
    if (deviceToken.isEmpty) {
      return const DeviceRegistrationResult(
        registered: false,
        offlineFirstEnabled: false,
        message: 'device_token kosong',
      );
    }

    final flightKey = '$scopedUrl|$storeId|$deviceToken|${dateYmd?.trim() ?? ''}';
    final existingFlight = _inFlightStatusChecks[flightKey];
    if (existingFlight != null) {
      return existingFlight;
    }

    final future = _runRefreshDeviceSeriesStatus(
      storeId: storeId,
      dateYmd: dateYmd,
      scopedUrl: scopedUrl,
      deviceToken: deviceToken,
      dioOverride: dioOverride,
    );
    _inFlightStatusChecks[flightKey] = future;
    try {
      return await future;
    } finally {
      if (identical(_inFlightStatusChecks[flightKey], future)) {
        _inFlightStatusChecks.remove(flightKey);
      }
    }
  }

  static Future<DeviceRegistrationResult> _runRefreshDeviceSeriesStatus({
    required int storeId,
    required String? dateYmd,
    required String scopedUrl,
    required String deviceToken,
    Dio? dioOverride,
  }) async {

    Map<String, dynamic> data;
    try {
      final dio = dioOverride ?? ApiService.getDio(autoLogoutOn401: false);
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

  static Future<DeviceRegistrationResult> _persistServerDeviceResponse({
    required Map<String, dynamic> data,
    required String scopedUrl,
    required int fallbackStoreId,
    required int fallbackOrgId,
    required String deviceToken,
    required String? androidId,
  }) async {
    // F2-9: Validasi ketat deviceCode (tunggal A-Z), storeId cocok, dan dateYmd valid
    final deviceCode =
        (data['device_code'] ?? '').toString().trim().toUpperCase();
    if (deviceCode.isEmpty) {
      return const DeviceRegistrationResult(
        registered: false,
        unsupportedByServer: true,
        offlineFirstEnabled: false,
        message: 'Respons registerDevice tidak memuat device_code',
      );
    }
    if (!isValidDeviceCode(deviceCode)) {
      return DeviceRegistrationResult(
        registered: false,
        offlineFirstEnabled: false,
        errorCode: 'INVALID_DEVICE_CODE',
        message: 'Kode perangkat dari server tidak valid ($deviceCode).',
      );
    }

    final respStoreId = _parseInt(data['store_id'], fallbackStoreId);
    if (respStoreId <= 0 || respStoreId != fallbackStoreId) {
      return DeviceRegistrationResult(
        registered: false,
        offlineFirstEnabled: false,
        errorCode: 'STORE_ID_MISMATCH',
        message:
            'Store ID respons ($respStoreId) tidak cocok dengan store diminta ($fallbackStoreId).',
      );
    }
    final storeId = respStoreId;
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

    // Validasi date_ymd bila dikirim server (tolak nilai non-kosong yang rusak)
    final rawDateYmd = (data['date_ymd'] ?? '').toString().trim();
    if (rawDateYmd.isNotEmpty && !isValidDateYmd(rawDateYmd)) {
      return DeviceRegistrationResult(
        registered: false,
        offlineFirstEnabled: false,
        errorCode: 'INVALID_DATE_YMD',
        message: 'Format date_ymd dari server tidak valid ($rawDateYmd).',
      );
    }

    // Sinkronkan jam perangkat dengan waktu server
    final serverTimeMs = _parseNullableInt(data['server_time_ms']);
    final serverTimeIso = data['server_time']?.toString();
    await ClockService.instance.syncFromServer(
      serverTimeMs: serverTimeMs,
      serverTimeIso: serverTimeIso,
    );

    final effectiveNow = ClockService.instance.effectiveNow();
    final dateYmd = rawDateYmd.isNotEmpty
        ? rawDateYmd
        : ClockService.formatWibDateYmd(effectiveNow);
    if (!isValidDateYmd(dateYmd)) {
      return const DeviceRegistrationResult(
        registered: false,
        offlineFirstEnabled: false,
        errorCode: 'INVALID_DATE_YMD',
        message: 'Tanggal efektif perangkat tidak valid.',
      );
    }

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    int mergedSeries = serverLastSeries;
    int? preservedSnapshotAt;
    String? preservedSnapshotHash;

    final db = await LocalDatabase.instance.ensureInitialized();
    if (db == null) {
      // F2-9: Tanpa persist SQLite yang berhasil, wajib registered=false & offlineFirstEnabled=false
      return const DeviceRegistrationResult(
        config: null,
        registered: false,
        fromCache: false,
        unsupportedByServer: false,
        offlineFirstEnabled: false,
        errorCode: 'LOCAL_PERSIST_FAILED',
        message:
            'Database lokal SQLite tidak tersedia untuk menyimpan konfigurasi perangkat.',
      );
    }

    bool persisted = false;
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

        // F2-1 + F2-2: Simpan blok lease seri 50 nomor dari server jika tersedia
        final rawLease = data['series_lease'];
        if (rawLease is Map) {
          final lease = SeriesLeaseInfo.fromMap(
            Map<String, dynamic>.from(rawLease),
          );
          if (lease.seriesEnd > 0) {
            await LocalInvoiceNumberGenerator.saveSeriesLease(
              db: txn,
              storeId: storeId,
              lease: SeriesLeaseInfo(
                leaseId: lease.leaseId,
                dateYmd: lease.dateYmd.isNotEmpty ? lease.dateYmd : dateYmd,
                deviceCode: lease.deviceCode.isNotEmpty
                    ? lease.deviceCode
                    : deviceCode,
                seriesStart: lease.seriesStart,
                seriesEnd: lease.seriesEnd,
                blockSize: lease.blockSize,
              ),
              baseUrl: scopedUrl,
            );
            if (lease.seriesStart - 1 > mergedSeries) {
              mergedSeries = lease.seriesStart - 1;
            }
          }
        }
      });
      persisted = true;
    } catch (e) {
      debugPrint('[DeviceConfigService] Gagal simpan local_device_config: $e');
      persisted = false;
    }

    if (!persisted) {
      return const DeviceRegistrationResult(
        config: null,
        registered: false,
        fromCache: false,
        unsupportedByServer: false,
        offlineFirstEnabled: false,
        errorCode: 'LOCAL_PERSIST_FAILED',
        message: 'Gagal menyimpan konfigurasi perangkat ke SQLite lokal.',
      );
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
      offlineFirstEnabled: serverOfflineFlag && isActive,
      lastSeriesToday: mergedSeries,
      dateYmd: dateYmd,
    );
  }

  /// F2-1 + F2-2: Top-up blok reservasi seri (default 50 nomor) di server
  /// saat sisa seri di lease lokal < 10 atau ganti hari. Best-effort & aman
  /// dipanggil di background tanpa mengganggu alur kasir.
  static Future<SeriesLeaseInfo?> reserveSeriesBlockIfNeeded({
    required int storeId,
    required int currentSeries,
    String? dateYmd,
    bool forceNew = false,
    Dio? dioOverride,
    String? deviceTokenOverride,
    String? baseUrlOverride,
  }) async {
    if (storeId <= 0) return null;
    try {
      final scopedUrl = (baseUrlOverride ?? ApiService.baseUrl).trim();
      final deviceToken =
          (deviceTokenOverride ?? await _safeGetDeviceToken()).trim();
      if (deviceToken.isEmpty) return null;

      final targetDateYmd = (dateYmd != null && isValidDateYmd(dateYmd))
          ? dateYmd.trim()
          : ClockService.formatWibDateYmd(ClockService.instance.effectiveNow());

      final dio = dioOverride ?? ApiService.getDio(autoLogoutOn401: false);
      final response = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'reserveDeviceSeriesBlock',
          'store_id': storeId.toString(),
          'device_token': deviceToken,
          'date_ymd': targetDateYmd,
          'current_series': currentSeries.toString(),
          'min_remaining':
              LocalInvoiceNumberGenerator.leaseTopUpThreshold.toString(),
          if (forceNew) 'force_new': '1',
        }),
      );

      final parsed = _parseResponseMap(response.data);
      if (parsed == null || parsed['success'] != true) return null;
      final rawLease = parsed['series_lease'];
      if (rawLease is! Map) return null;

      final lease = SeriesLeaseInfo.fromMap(
        Map<String, dynamic>.from(rawLease),
      );
      if (lease.seriesEnd <= 0) return null;

      final db = await LocalDatabase.instance.ensureInitialized();
      if (db != null) {
        await db.transaction((txn) async {
          await LocalInvoiceNumberGenerator.saveSeriesLease(
            db: txn,
            storeId: storeId,
            lease: lease,
            baseUrl: scopedUrl,
          );
        });
      }
      return lease;
    } catch (e) {
      debugPrint('[DeviceConfigService] reserveSeriesBlockIfNeeded skip: $e');
      return null;
    }
  }

  /// F3 Admin: Ambil daftar perangkat terdaftar (slot A–Z) untuk [storeId].
  static Future<Map<String, dynamic>> getStoreDevices({
    required int storeId,
    Dio? dioOverride,
  }) async {
    try {
      final dio = dioOverride ?? ApiService.getDio();
      final resp = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'getStoreDevices',
          'store_id': storeId.toString(),
        }),
      );
      return _parseResponseMap(resp.data) ??
          {'success': false, 'message': 'Format respons tidak valid.'};
    } on DioException catch (e) {
      final errMap = _parseResponseMap(e.response?.data);
      return {
        'success': false,
        'http_status': e.response?.statusCode,
        'error_code': errMap?['error_code'],
        'message': (errMap?['message'] ??
                e.message ??
                'Gagal memuat daftar perangkat outlet.')
            .toString(),
      };
    } catch (e) {
      return {'success': false, 'message': e.toString()};
    }
  }

  /// F3 Admin: Lepas slot perangkat mati (`mode: 'release'`) atau nonaktifkan
  /// (`mode: 'deactivate'`) dengan alasan audit wajib.
  static Future<Map<String, dynamic>> releaseDeviceSlot({
    required int deviceId,
    int? storeId,
    required String reason,
    String mode = 'release',
    Dio? dioOverride,
  }) async {
    try {
      final dio = dioOverride ?? ApiService.getDio();
      final resp = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'releaseDeviceSlot',
          'device_id': deviceId.toString(),
          if (storeId != null && storeId > 0) 'store_id': storeId.toString(),
          'reason': reason.trim(),
          'mode': mode,
        }),
      );
      return _parseResponseMap(resp.data) ??
          {'success': false, 'message': 'Format respons tidak valid.'};
    } on DioException catch (e) {
      final errMap = _parseResponseMap(e.response?.data);
      return {
        'success': false,
        'http_status': e.response?.statusCode,
        'error_code': errMap?['error_code'],
        'message': (errMap?['message'] ??
                e.message ??
                'Gagal melepas slot perangkat.')
            .toString(),
      };
    } catch (e) {
      return {'success': false, 'message': e.toString()};
    }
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
