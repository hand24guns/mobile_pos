import 'package:flutter/foundation.dart';
import 'local_database.dart';

enum ClockWarningLevel {
  none,
  drift,
  severe,
}

class ClockStatus {
  final ClockWarningLevel level;
  final int offsetMs;
  final bool hasSynced;
  final int? lastKnownServerTimeMs;
  final DateTime effectiveNow;
  final DateTime effectiveWib;
  final bool usedHighWaterMark;
  final bool jumpedBackward;
  final bool jumpedForward;
  final bool unreasonableDeviceYear;
  final String message;

  const ClockStatus({
    required this.level,
    required this.offsetMs,
    required this.hasSynced,
    required this.lastKnownServerTimeMs,
    required this.effectiveNow,
    required this.effectiveWib,
    required this.usedHighWaterMark,
    this.jumpedBackward = false,
    this.jumpedForward = false,
    this.unreasonableDeviceYear = false,
    required this.message,
  });

  bool get hasWarning => level != ClockWarningLevel.none;
  bool get isSevere => level == ClockWarningLevel.severe;
}

class OfflineClockGateResult {
  final bool allowed;
  final String? blockReason;
  final ClockStatus status;

  const OfflineClockGateResult({
    required this.allowed,
    required this.status,
    this.blockReason,
  });
}

/// Proteksi jam perangkat (Clock Skew) untuk penomoran invoice & timestamp offline.
///
/// - Menyimpan `clock_offset_ms = server_time_ms - device_time_ms`
/// - Menyimpan high-water mark `last_known_server_time_ms` (tidak pernah mundur)
/// - Deteksi drift > 5 menit (banner peringatan) dan beda hari / tahun tidak
///   wajar / jam mundur di bawah high-water mark (peringatan keras + koreksi).
class ClockService {
  ClockService._();

  static final ClockService instance = ClockService._();

  static const int driftThresholdMs = 5 * 60 * 1000; // 5 menit
  static const int backwardToleranceMs = 60 * 1000; // toleransi jitter 1 menit
  static const int forwardJumpThresholdMs = 24 * 60 * 60 * 1000; // lompat maju > 24 jam tanpa sync
  static const int minValidYear = 2024;
  static const int maxValidYear = 2100;
  // Rentang epoch ms valid untuk server_time (2024-01-01T00:00:00Z s/d 2100-01-01T00:00:00Z)
  static const int minValidServerEpochMs = 1704067200000;
  static const int maxValidServerEpochMs = 4102444800000;
  static const Duration wibOffset = Duration(hours: 7);

  static const String _metaOffsetMs = 'clock_offset_ms';
  static const String _metaHighWaterMs = 'clock_last_known_server_ms';
  static const String _metaSyncedDeviceMs = 'clock_last_synced_device_ms';

  bool _loaded = false;
  bool _hasSynced = false;
  int _clockOffsetMs = 0;
  int? _lastKnownServerTimeMs;
  int? _lastSyncedDeviceMs;
  String? _lastAuditSignature;

  bool get hasSynced => _hasSynced;
  int get clockOffsetMs => _clockOffsetMs;
  int? get lastKnownServerTimeMs => _lastKnownServerTimeMs;

  /// Muat state clock terakhir dari SQLite (`local_app_meta`).
  Future<void> init({bool forceReload = false}) async {
    if (_loaded && !forceReload) return;
    try {
      final rawOffset = await LocalDatabase.instance.getMeta(_metaOffsetMs);
      final rawHighWater =
          await LocalDatabase.instance.getMeta(_metaHighWaterMs);
      final rawSyncedDev =
          await LocalDatabase.instance.getMeta(_metaSyncedDeviceMs);

      if (rawOffset != null) {
        final parsed = int.tryParse(rawOffset);
        if (parsed != null) {
          _clockOffsetMs = parsed;
          _hasSynced = true;
        }
      }
      if (rawHighWater != null) {
        final parsed = int.tryParse(rawHighWater);
        if (parsed != null && parsed > 0) {
          _lastKnownServerTimeMs = parsed;
          _hasSynced = true;
        }
      }
      if (rawSyncedDev != null) {
        _lastSyncedDeviceMs = int.tryParse(rawSyncedDev);
      }
    } catch (e) {
      debugPrint('[ClockService] Gagal load metadata clock: $e');
    } finally {
      _loaded = true;
    }
  }

  /// Sinkronkan jam dengan waktu server dari respons API (`server_time_ms` / `server_time`).
  Future<ClockStatus> syncFromServer({
    int? serverTimeMs,
    String? serverTimeIso,
    DateTime? deviceNow,
  }) async {
    await init();

    final resolvedServerMs = parseServerTimeMs(
      serverTimeMs: serverTimeMs,
      serverTimeIso: serverTimeIso,
    );
    if (resolvedServerMs == null) {
      if (serverTimeMs != null ||
          (serverTimeIso != null && serverTimeIso.trim().isNotEmpty)) {
        await recordAuditEvent(
          eventType: 'REJECTED_SERVER_TIME',
          deviceMs: (deviceNow ?? DateTime.now()).millisecondsSinceEpoch,
          effectiveMs: effectiveNow(deviceNow: deviceNow).millisecondsSinceEpoch,
          detail:
              'server_time di luar rentang valid ($minValidYear-$maxValidYear): ms=$serverTimeMs iso=$serverTimeIso',
        );
      }
      return evaluateStatus(deviceNow: deviceNow);
    }

    final now = deviceNow ?? DateTime.now();
    final deviceMs = now.millisecondsSinceEpoch;
    final prevHighWater = _lastKnownServerTimeMs;

    _clockOffsetMs = resolvedServerMs - deviceMs;
    _lastSyncedDeviceMs = deviceMs;
    _hasSynced = true;

    if (_lastKnownServerTimeMs == null ||
        resolvedServerMs > _lastKnownServerTimeMs!) {
      _lastKnownServerTimeMs = resolvedServerMs;
    } else if (_lastKnownServerTimeMs! - resolvedServerMs >
        backwardToleranceMs) {
      // Server time lebih mundur dari high-water mark sebelumnya (mis. HWM pernah teracuni
      // atau jam server dikoreksi): lakukan pemulihan high-water mark yang teraudit.
      _lastKnownServerTimeMs = resolvedServerMs;
      await recordAuditEvent(
        eventType: 'HIGH_WATER_RECOVERED',
        deviceMs: deviceMs,
        effectiveMs: resolvedServerMs,
        detail:
            'High-water mark dipulihkan dari $prevHighWater ke waktu server terverifikasi $resolvedServerMs',
      );
    }

    // Persist best-effort ke SQLite
    await LocalDatabase.instance.setMeta(_metaOffsetMs, '$_clockOffsetMs');
    await LocalDatabase.instance
        .setMeta(_metaHighWaterMs, '${_lastKnownServerTimeMs!}');
    await LocalDatabase.instance
        .setMeta(_metaSyncedDeviceMs, '${_lastSyncedDeviceMs!}');

    return evaluateStatus(deviceNow: now);
  }

  /// Waktu efektif yang sudah dikoreksi offset + high-water mark (dalam local DateTime).
  DateTime effectiveNow({DateTime? deviceNow}) {
    return evaluateStatus(deviceNow: deviceNow).effectiveNow;
  }

  /// Waktu efektif dalam komponen wall-clock WIB (`Asia/Jakarta`, UTC+7).
  DateTime effectiveWibNow({DateTime? deviceNow}) {
    return evaluateStatus(deviceNow: deviceNow).effectiveWib;
  }

  /// Evaluasi status clock skew saat ini dan hasilkan waktu efektif yang aman.
  ClockStatus evaluateStatus({DateTime? deviceNow}) {
    final now = deviceNow ?? DateTime.now();
    final deviceMs = now.millisecondsSinceEpoch;
    final deviceWib = toWibDateTime(now);

    int candidateMs = _hasSynced ? (deviceMs + _clockOffsetMs) : deviceMs;
    bool usedHighWaterMark = false;
    bool jumpedBackward = false;
    bool jumpedForward = false;

    // Deteksi lompatan wall-clock maju ekstrem sejak sync server terakhir
    if (_hasSynced && _lastSyncedDeviceMs != null) {
      final elapsedDeviceMs = deviceMs - _lastSyncedDeviceMs!;
      if (elapsedDeviceMs > forwardJumpThresholdMs) {
        jumpedForward = true;
      } else if (elapsedDeviceMs < -backwardToleranceMs) {
        jumpedBackward = true;
      }
    }

    if (_lastKnownServerTimeMs != null &&
        candidateMs < _lastKnownServerTimeMs!) {
      if (_lastKnownServerTimeMs! - candidateMs > backwardToleranceMs) {
        jumpedBackward = true;
      }
      candidateMs = _lastKnownServerTimeMs!;
      usedHighWaterMark = true;
    }

    final effectiveInstant = DateTime.fromMillisecondsSinceEpoch(candidateMs);
    final effectiveWib = toWibDateTime(effectiveInstant);

    final bool unreasonableDeviceYear =
        deviceWib.year < minValidYear || deviceWib.year > maxValidYear;

    final bool differentCalendarDay = _hasSynced &&
        (deviceWib.year != effectiveWib.year ||
            deviceWib.month != effectiveWib.month ||
            deviceWib.day != effectiveWib.day);

    final int effectiveDiffMs = candidateMs - deviceMs;
    final int absDiffMs = effectiveDiffMs.abs();

    ClockWarningLevel level = ClockWarningLevel.none;
    String message = '';

    if (unreasonableDeviceYear ||
        jumpedBackward ||
        jumpedForward ||
        differentCalendarDay) {
      level = ClockWarningLevel.severe;
      if (unreasonableDeviceYear) {
        message =
            'Tanggal perangkat tidak wajar (${formatWibDateSql(deviceWib)}). '
            'Aplikasi menggunakan waktu terkoreksi (${formatWibDateTimeSql(effectiveInstant)} WIB). '
            'Segera perbaiki jam tablet di Pengaturan Android.';
      } else if (jumpedBackward) {
        message =
            'Jam perangkat terdeteksi mundur dari waktu server terakhir. '
            'Aplikasi menahan tanggal transaksi ke ${formatWibDateTimeSql(effectiveInstant)} WIB. '
            'Segera perbaiki jam tablet di Pengaturan Android.';
      } else if (jumpedForward) {
        message =
            'Jam perangkat terdeteksi melompat maju >24 jam sejak sinkronisasi terakhir. '
            'Periksa pengaturan Tanggal & Waktu tablet dan sinkronkan ulang ke server.';
      } else {
        message =
            'Tanggal perangkat berbeda hari dengan server. '
            'Aplikasi menggunakan tanggal terkoreksi (${formatWibDateTimeSql(effectiveInstant)} WIB). '
            'Segera perbaiki jam tablet.';
      }
    } else if (_hasSynced && absDiffMs > driftThresholdMs) {
      level = ClockWarningLevel.drift;
      final diffMinutes = (absDiffMs / 60000).round();
      final direction = effectiveDiffMs > 0 ? 'terlambat' : 'lebih cepat';
      message =
          'Jam tablet $direction ~$diffMinutes menit dari waktu server. '
          'Disarankan aktifkan Tanggal & Waktu Otomatis.';
    }

    return ClockStatus(
      level: level,
      offsetMs: _clockOffsetMs,
      hasSynced: _hasSynced,
      lastKnownServerTimeMs: _lastKnownServerTimeMs,
      effectiveNow: effectiveInstant,
      effectiveWib: effectiveWib,
      usedHighWaterMark: usedHighWaterMark,
      jumpedBackward: jumpedBackward,
      jumpedForward: jumpedForward,
      unreasonableDeviceYear: unreasonableDeviceYear,
      message: message,
    );
  }

  /// Keputusan F2-1 #9:
  /// - Tetap izinkan checkout offline memakai waktu terkoreksi + peringatan keras + audit flag.
  /// - Blokir checkout offline HANYA jika ClockService belum pernah sync waktu server sama sekali
  ///   DAN tahun perangkat tidak wajar (< 2024 atau > 2100).
  OfflineClockGateResult canAllowOfflineCheckout({DateTime? deviceNow}) {
    final status = evaluateStatus(deviceNow: deviceNow);
    if (!status.hasSynced && status.unreasonableDeviceYear) {
      return OfflineClockGateResult(
        allowed: false,
        status: status,
        blockReason:
            'Tanggal perangkat tidak valid (${formatWibDateSql(toWibDateTime(deviceNow ?? DateTime.now()))}) '
            'dan belum pernah tersinkronisasi dengan waktu server. '
            'Perbaiki jam tablet atau hubungkan ke internet terlebih dahulu sebelum checkout offline.',
      );
    }
    return OfflineClockGateResult(
      allowed: true,
      status: status,
    );
  }

  /// Susun payload audit clock skew untuk dikirim bersama transaksi offline.
  Map<String, dynamic>? buildAuditPayload({DateTime? deviceNow}) {
    final now = deviceNow ?? DateTime.now();
    final status = evaluateStatus(deviceNow: now);
    if (!status.hasWarning && !status.usedHighWaterMark) {
      return null;
    }
    return {
      'level': status.level.name,
      'is_severe': status.isSevere,
      'has_synced': status.hasSynced,
      'offset_ms': status.offsetMs,
      'used_high_water_mark': status.usedHighWaterMark,
      'jumped_backward': status.jumpedBackward,
      'jumped_forward': status.jumpedForward,
      'unreasonable_device_year': status.unreasonableDeviceYear,
      'device_time_wib': formatWibDateTimeSql(now),
      'effective_time_wib': formatWibDateTimeSql(status.effectiveNow),
      'message': status.message,
    };
  }

  /// Catat anomali jam / pemulihan high-water mark ke `local_clock_audit_log`.
  Future<void> recordAuditEvent({
    required String eventType,
    required int deviceMs,
    required int effectiveMs,
    required String detail,
  }) async {
    try {
      final sig = '$eventType|${effectiveMs ~/ 60000}|$detail';
      if (_lastAuditSignature == sig) return;
      _lastAuditSignature = sig;
      final db = await LocalDatabase.instance.ensureInitialized();
      if (db == null) return;
      await db.insert('local_clock_audit_log', {
        'event_type': eventType,
        'device_ms': deviceMs,
        'effective_ms': effectiveMs,
        'offset_ms': _clockOffsetMs,
        'high_water_ms': _lastKnownServerTimeMs,
        'detail': detail,
        'created_at': DateTime.now().millisecondsSinceEpoch,
      });
    } catch (_) {}
  }

  /// Parsing `server_time_ms` atau fallback ISO-8601 `server_time` dari API.
  /// F2-1 Hardening: Validasi ketat rentang 2024-01-01 .. 2100-01-01 agar nilai
  /// rusak tidak meracuni clock_offset_ms maupun high-water mark.
  static int? parseServerTimeMs({int? serverTimeMs, String? serverTimeIso}) {
    if (serverTimeMs != null &&
        serverTimeMs >= minValidServerEpochMs &&
        serverTimeMs <= maxValidServerEpochMs) {
      return serverTimeMs;
    }
    final raw = serverTimeIso?.trim() ?? '';
    if (raw.isEmpty) return null;
    final parsed = DateTime.tryParse(raw);
    if (parsed == null) return null;
    final ms = parsed.millisecondsSinceEpoch;
    return (ms >= minValidServerEpochMs && ms <= maxValidServerEpochMs)
        ? ms
        : null;
  }

  /// Konversi instant [DateTime] ke komponen wall-clock WIB (`Asia/Jakarta`, UTC+7).
  /// Mengembalikan `DateTime` dengan field `year/month/day/hour/minute/second` = WIB.
  static DateTime toWibDateTime(DateTime instant) {
    return instant.toUtc().add(wibOffset);
  }

  /// Format tanggal WIB sebagai `yyMMdd` (contoh: `261214`) — parity backend `offlineGetServerTimePayload()`.
  static String formatWibDateYmd(DateTime instant) {
    final wib = toWibDateTime(instant);
    final yy = (wib.year % 100).toString().padLeft(2, '0');
    final mm = wib.month.toString().padLeft(2, '0');
    final dd = wib.day.toString().padLeft(2, '0');
    return '$yy$mm$dd';
  }

  /// Format tanggal WIB sebagai `YYYY-MM-DD`.
  static String formatWibDateSql(DateTime wibComponents) {
    final yyyy = wibComponents.year.toString().padLeft(4, '0');
    final mm = wibComponents.month.toString().padLeft(2, '0');
    final dd = wibComponents.day.toString().padLeft(2, '0');
    return '$yyyy-$mm-$dd';
  }

  /// Format waktu WIB sebagai `YYYY-MM-DD HH:mm:ss` untuk `device_created_at` & `printed_at`.
  static String formatWibDateTimeSql(DateTime instant) {
    final wib = toWibDateTime(instant);
    final yyyy = wib.year.toString().padLeft(4, '0');
    final mm = wib.month.toString().padLeft(2, '0');
    final dd = wib.day.toString().padLeft(2, '0');
    final hh = wib.hour.toString().padLeft(2, '0');
    final mi = wib.minute.toString().padLeft(2, '0');
    final ss = wib.second.toString().padLeft(2, '0');
    return '$yyyy-$mm-$dd $hh:$mi:$ss';
  }

  @visibleForTesting
  void resetForTesting() {
    _loaded = false;
    _hasSynced = false;
    _clockOffsetMs = 0;
    _lastKnownServerTimeMs = null;
    _lastSyncedDeviceMs = null;
    _lastAuditSignature = null;
  }
}
