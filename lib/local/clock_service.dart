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
  final String message;

  const ClockStatus({
    required this.level,
    required this.offsetMs,
    required this.hasSynced,
    required this.lastKnownServerTimeMs,
    required this.effectiveNow,
    required this.effectiveWib,
    required this.usedHighWaterMark,
    required this.message,
  });

  bool get hasWarning => level != ClockWarningLevel.none;
  bool get isSevere => level == ClockWarningLevel.severe;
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
  static const int minValidYear = 2024;
  static const int maxValidYear = 2100;
  static const Duration wibOffset = Duration(hours: 7);

  static const String _metaOffsetMs = 'clock_offset_ms';
  static const String _metaHighWaterMs = 'clock_last_known_server_ms';
  static const String _metaSyncedDeviceMs = 'clock_last_synced_device_ms';

  bool _loaded = false;
  bool _hasSynced = false;
  int _clockOffsetMs = 0;
  int? _lastKnownServerTimeMs;
  int? _lastSyncedDeviceMs;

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
      return evaluateStatus(deviceNow: deviceNow);
    }

    final now = deviceNow ?? DateTime.now();
    final deviceMs = now.millisecondsSinceEpoch;

    _clockOffsetMs = resolvedServerMs - deviceMs;
    _lastSyncedDeviceMs = deviceMs;
    _hasSynced = true;

    if (_lastKnownServerTimeMs == null ||
        resolvedServerMs > _lastKnownServerTimeMs!) {
      _lastKnownServerTimeMs = resolvedServerMs;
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

    if (unreasonableDeviceYear || jumpedBackward || differentCalendarDay) {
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
      message: message,
    );
  }

  /// Parsing `server_time_ms` atau fallback ISO-8601 `server_time` dari API.
  static int? parseServerTimeMs({int? serverTimeMs, String? serverTimeIso}) {
    if (serverTimeMs != null && serverTimeMs > 1577836800000) {
      // > 2020-01-01T00:00:00Z
      return serverTimeMs;
    }
    final raw = serverTimeIso?.trim() ?? '';
    if (raw.isEmpty) return null;
    final parsed = DateTime.tryParse(raw);
    if (parsed == null) return null;
    final ms = parsed.millisecondsSinceEpoch;
    return ms > 1577836800000 ? ms : null;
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
  }
}
