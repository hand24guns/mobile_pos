import 'dart:math' as math;
import 'package:sqflite/sqflite.dart';
import '../services/api_service.dart';
import 'clock_service.dart';
import 'local_database.dart';

class SeriesLeaseInfo {
  final int leaseId;
  final String dateYmd;
  final String deviceCode;
  final int seriesStart;
  final int seriesEnd;
  final int blockSize;

  const SeriesLeaseInfo({
    required this.leaseId,
    required this.dateYmd,
    required this.deviceCode,
    required this.seriesStart,
    required this.seriesEnd,
    required this.blockSize,
  });

  int remainingAfter(int lastSeries) {
    final floor = math.max(lastSeries, seriesStart - 1);
    return math.max(0, seriesEnd - floor);
  }

  factory SeriesLeaseInfo.fromMap(Map<String, dynamic> map) {
    int pInt(dynamic v, int fb) =>
        v is num ? v.toInt() : (int.tryParse(v?.toString() ?? '') ?? fb);
    return SeriesLeaseInfo(
      leaseId: pInt(map['lease_id'], 0),
      dateYmd: (map['date_ymd'] ?? '').toString().trim(),
      deviceCode: (map['device_code'] ?? '').toString().trim().toUpperCase(),
      seriesStart: pInt(map['series_start'], 1),
      seriesEnd: pInt(map['series_end'], 0),
      blockSize: pInt(map['block_size'], 50),
    );
  }
}

/// C8: Exception batas keras ketika blok nomor seri offline pada perangkat
/// sudah habis atau belum tersedia untuk tanggal transaksi aktif.
class SeriesLeaseExhaustedException implements Exception {
  final int storeId;
  final String dateYmd;
  final String deviceCode;
  final int lastSeries;
  final int leaseEnd;
  final bool hasLease;
  final String message;

  const SeriesLeaseExhaustedException({
    required this.storeId,
    required this.dateYmd,
    required this.deviceCode,
    required this.lastSeries,
    required this.leaseEnd,
    required this.hasLease,
    required this.message,
  });

  @override
  String toString() => 'SeriesLeaseExhaustedException: $message';
}

/// C8: Status sisa blok lease nomor seri offline untuk peringatan proaktif kasir.
class SeriesLeaseStatus {
  final bool hasLease;
  final String dateYmd;
  final String deviceCode;
  final int seriesStart;
  final int seriesEnd;
  final int lastSeries;
  final int remaining;
  final bool isLow;
  final bool isExhausted;
  final String warningMessage;

  const SeriesLeaseStatus({
    required this.hasLease,
    required this.dateYmd,
    required this.deviceCode,
    required this.seriesStart,
    required this.seriesEnd,
    required this.lastSeries,
    required this.remaining,
    required this.isLow,
    required this.isExhausted,
    required this.warningMessage,
  });
}

class AllocatedInvoiceNumber {
  final String number;
  final String storeKode;
  final String dateYmd;
  final String deviceCode;
  final int series;
  final int leaseEnd;
  final int remainingInLease;
  final bool needsLeaseTopUp;

  const AllocatedInvoiceNumber({
    required this.number,
    required this.storeKode,
    required this.dateYmd,
    required this.deviceCode,
    required this.series,
    this.leaseEnd = 0,
    this.remainingInLease = 0,
    this.needsLeaseTopUp = false,
  });
}

/// Generator nomor invoice lokal format permanen per device:
/// `{storeKode}{yyMMdd}.{deviceCode}{5 digit}` — contoh: `TBT261207.A00076`.
///
/// - [previewNextNumber] bersifat read-only (tidak menaikkan counter).
/// - [allocateNextNumberInTx] dipanggil di dalam ACID transaction SQLite saat
///   checkout commit agar counter ikut rollback bila transaksi gagal.
/// - [syncCounterAtLeast] menjamin counter tidak pernah mundur:
///   `last_series = max(local_counter, server_last_series_today)`.
class LocalInvoiceNumberGenerator {
  LocalInvoiceNumberGenerator._();

  /// Format nomor invoice standar offline-first.
  static String formatInvoiceNumber({
    required String storeKode,
    required String dateYmd,
    required String deviceCode,
    required int series,
  }) {
    final safeStoreKode = storeKode.trim();
    final safeDateYmd = dateYmd.trim();
    final safeDeviceCode = deviceCode.trim().toUpperCase();
    final safeSeries = series < 1 ? 1 : series;
    final paddedSeries = safeSeries.toString().padLeft(5, '0');
    return '$safeStoreKode$safeDateYmd.$safeDeviceCode$paddedSeries';
  }

  /// Sinkronkan counter lokal agar minimal sama dengan `serverLastSeries`.
  /// Mengembalikan nilai counter final yang tersimpan.
  static Future<int> syncCounterAtLeast({
    required DatabaseExecutor db,
    required int storeId,
    required String dateYmd,
    required String deviceCode,
    required int serverLastSeries,
    String? baseUrl,
  }) async {
    final scopedUrl = (baseUrl ?? ApiService.baseUrl).trim();
    final normalizedCode = deviceCode.trim().toUpperCase();
    final safeServer = serverLastSeries < 0 ? 0 : serverLastSeries;

    final existingRows = await db.query(
      'local_device_counters',
      columns: ['last_series'],
      where:
          'base_url = ? AND store_id = ? AND date_ymd = ? AND device_code = ?',
      whereArgs: [scopedUrl, storeId, dateYmd, normalizedCode],
      limit: 1,
    );

    final localSeries = existingRows.isNotEmpty
        ? ((existingRows.first['last_series'] as num?)?.toInt() ?? 0)
        : 0;
    final mergedSeries = math.max(localSeries, safeServer);

    if (existingRows.isEmpty || mergedSeries != localSeries) {
      await db.insert(
        'local_device_counters',
        {
          'base_url': scopedUrl,
          'store_id': storeId,
          'date_ymd': dateYmd,
          'device_code': normalizedCode,
          'last_series': mergedSeries,
          'updated_at': DateTime.now().millisecondsSinceEpoch,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }

    return mergedSeries;
  }

  static const int leaseTopUpThreshold = 10;

  /// Simpan atau perbarui blok reservasi seri dari server ke `local_series_leases`
  /// dan pastikan counter lokal minimal berada di `series_start - 1`.
  static Future<void> saveSeriesLease({
    required DatabaseExecutor db,
    required int storeId,
    required SeriesLeaseInfo lease,
    String? baseUrl,
  }) async {
    if (lease.seriesEnd <= 0 || lease.dateYmd.isEmpty || lease.deviceCode.isEmpty) {
      return;
    }
    final scopedUrl = (baseUrl ?? ApiService.baseUrl).trim();
    final normalizedCode = lease.deviceCode.trim().toUpperCase();

    final existing = await db.query(
      'local_series_leases',
      columns: ['series_end'],
      where:
          'base_url = ? AND store_id = ? AND date_ymd = ? AND device_code = ?',
      whereArgs: [scopedUrl, storeId, lease.dateYmd, normalizedCode],
      limit: 1,
    );
    final prevEnd = existing.isNotEmpty
        ? ((existing.first['series_end'] as num?)?.toInt() ?? 0)
        : 0;

    if (lease.seriesEnd >= prevEnd) {
      await db.insert(
        'local_series_leases',
        {
          'base_url': scopedUrl,
          'store_id': storeId,
          'date_ymd': lease.dateYmd,
          'device_code': normalizedCode,
          'lease_id': lease.leaseId,
          'series_start': lease.seriesStart,
          'series_end': lease.seriesEnd,
          'block_size': lease.blockSize,
          'updated_at': DateTime.now().millisecondsSinceEpoch,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }

    // Pastikan counter tidak pernah berada di bawah awal blok lease baru
    await syncCounterAtLeast(
      db: db,
      storeId: storeId,
      dateYmd: lease.dateYmd,
      deviceCode: normalizedCode,
      serverLastSeries: math.max(0, lease.seriesStart - 1),
      baseUrl: scopedUrl,
    );
  }

  /// Baca blok lease aktif di SQLite lokal untuk `(storeId, dateYmd, deviceCode)`.
  static Future<SeriesLeaseInfo?> getSeriesLease({
    required DatabaseExecutor db,
    required int storeId,
    required String dateYmd,
    required String deviceCode,
    String? baseUrl,
  }) async {
    try {
      final scopedUrl = (baseUrl ?? ApiService.baseUrl).trim();
      final normalizedCode = deviceCode.trim().toUpperCase();
      final rows = await db.query(
        'local_series_leases',
        where:
            'base_url = ? AND store_id = ? AND date_ymd = ? AND device_code = ?',
        whereArgs: [scopedUrl, storeId, dateYmd, normalizedCode],
        limit: 1,
      );
      if (rows.isEmpty) return null;
      return SeriesLeaseInfo.fromMap(Map<String, dynamic>.from(rows.first));
    } catch (_) {
      return null;
    }
  }

  /// Preview nomor invoice berikutnya secara read-only (tanpa increment counter).
  /// Mengembalikan `null` bila SQLite belum tersedia atau device belum terdaftar.
  static Future<String?> previewNextNumber({
    required int storeId,
    DateTime? effectiveNow,
    String? baseUrl,
    DatabaseExecutor? dbOverride,
  }) async {
    final db = dbOverride ?? await LocalDatabase.instance.ensureInitialized();
    if (db == null) return null;

    final scopedUrl = (baseUrl ?? ApiService.baseUrl).trim();
    final cfgRows = await db.query(
      'local_device_config',
      columns: ['store_kode', 'device_code'],
      where: 'base_url = ? AND store_id = ?',
      whereArgs: [scopedUrl, storeId],
      limit: 1,
    );
    if (cfgRows.isEmpty) return null;

    final storeKode = (cfgRows.first['store_kode'] ?? '').toString().trim();
    final deviceCode =
        (cfgRows.first['device_code'] ?? '').toString().trim().toUpperCase();
    if (storeKode.isEmpty || deviceCode.isEmpty) return null;

    final instant = effectiveNow ?? ClockService.instance.effectiveNow();
    final dateYmd = ClockService.formatWibDateYmd(instant);

    final counterRows = await db.query(
      'local_device_counters',
      columns: ['last_series'],
      where:
          'base_url = ? AND store_id = ? AND date_ymd = ? AND device_code = ?',
      whereArgs: [scopedUrl, storeId, dateYmd, deviceCode],
      limit: 1,
    );

    final lastSeries = counterRows.isNotEmpty
        ? ((counterRows.first['last_series'] as num?)?.toInt() ?? 0)
        : 0;
    final lease = await getSeriesLease(
      db: db,
      storeId: storeId,
      dateYmd: dateYmd,
      deviceCode: deviceCode,
      baseUrl: scopedUrl,
    );
    final floorSeries =
        lease != null ? math.max(lastSeries, lease.seriesStart - 1) : lastSeries;

    return formatInvoiceNumber(
      storeKode: storeKode,
      dateYmd: dateYmd,
      deviceCode: deviceCode,
      series: floorSeries + 1,
    );
  }

  /// C8: Evaluasi status sisa blok lease nomor seri offline untuk [storeId]
  /// agar kasir menerima peringatan jelas sebelum blok benar-benar habis.
  static Future<SeriesLeaseStatus?> getLeaseStatus({
    required int storeId,
    DateTime? effectiveNow,
    String? baseUrl,
    DatabaseExecutor? dbOverride,
  }) async {
    final db = dbOverride ?? await LocalDatabase.instance.ensureInitialized();
    if (db == null) return null;

    final scopedUrl = (baseUrl ?? ApiService.baseUrl).trim();
    final cfgRows = await db.query(
      'local_device_config',
      columns: ['device_code'],
      where: 'base_url = ? AND store_id = ?',
      whereArgs: [scopedUrl, storeId],
      limit: 1,
    );
    if (cfgRows.isEmpty) return null;
    final deviceCode =
        (cfgRows.first['device_code'] ?? '').toString().trim().toUpperCase();
    if (deviceCode.isEmpty) return null;

    final instant = effectiveNow ?? ClockService.instance.effectiveNow();
    final dateYmd = ClockService.formatWibDateYmd(instant);

    final counterRows = await db.query(
      'local_device_counters',
      columns: ['last_series'],
      where:
          'base_url = ? AND store_id = ? AND date_ymd = ? AND device_code = ?',
      whereArgs: [scopedUrl, storeId, dateYmd, deviceCode],
      limit: 1,
    );
    final lastSeries = counterRows.isNotEmpty
        ? ((counterRows.first['last_series'] as num?)?.toInt() ?? 0)
        : 0;

    final lease = await getSeriesLease(
      db: db,
      storeId: storeId,
      dateYmd: dateYmd,
      deviceCode: deviceCode,
      baseUrl: scopedUrl,
    );

    if (lease == null || lease.seriesEnd <= 0) {
      return SeriesLeaseStatus(
        hasLease: false,
        dateYmd: dateYmd,
        deviceCode: deviceCode,
        seriesStart: 0,
        seriesEnd: 0,
        lastSeries: lastSeries,
        remaining: 0,
        isLow: true,
        isExhausted: true,
        warningMessage:
            'Blok nomor invoice offline untuk hari ini ($dateYmd) belum tersedia. Hubungkan internet untuk meminta blok nomor baru.',
      );
    }

    final remaining = lease.remainingAfter(lastSeries);
    final isExhausted = remaining <= 0;
    final isLow = !isExhausted && remaining <= leaseTopUpThreshold;

    String msg = '';
    if (isExhausted) {
      msg =
          'Blok nomor invoice offline Dev $deviceCode (${lease.seriesStart}–${lease.seriesEnd}) sudah habis. Hubungkan internet lalu tekan "Minta Blok Nomor".';
    } else if (isLow) {
      msg =
          'Sisa blok nomor invoice offline Dev $deviceCode tinggal $remaining transaksi. Hubungkan internet untuk top-up otomatis.';
    }

    return SeriesLeaseStatus(
      hasLease: true,
      dateYmd: dateYmd,
      deviceCode: deviceCode,
      seriesStart: lease.seriesStart,
      seriesEnd: lease.seriesEnd,
      lastSeries: lastSeries,
      remaining: remaining,
      isLow: isLow,
      isExhausted: isExhausted,
      warningMessage: msg,
    );
  }

  /// Alokasikan nomor invoice berikutnya secara atomik di dalam [Transaction].
  /// Wajib dipanggil di dalam `db.transaction((txn) async { ... })` saat checkout.
  ///
  /// C8: Ketika [enforceLeaseHardLimit] = `true` (default), menolak alokasi
  /// dengan [SeriesLeaseExhaustedException] apabila belum ada lease untuk
  /// tanggal aktif atau counter telah melampaui `lease.seriesEnd`.
  static Future<AllocatedInvoiceNumber> allocateNextNumberInTx(
    Transaction txn, {
    required int storeId,
    DateTime? effectiveNow,
    String? baseUrl,
    bool enforceLeaseHardLimit = true,
  }) async {
    final scopedUrl = (baseUrl ?? ApiService.baseUrl).trim();
    final cfgRows = await txn.query(
      'local_device_config',
      columns: ['store_kode', 'device_code'],
      where: 'base_url = ? AND store_id = ?',
      whereArgs: [scopedUrl, storeId],
      limit: 1,
    );
    if (cfgRows.isEmpty) {
      throw StateError(
        'Device belum terdaftar di local_device_config untuk store_id=$storeId',
      );
    }

    final storeKode = (cfgRows.first['store_kode'] ?? '').toString().trim();
    final deviceCode =
        (cfgRows.first['device_code'] ?? '').toString().trim().toUpperCase();
    if (storeKode.isEmpty || deviceCode.isEmpty) {
      throw StateError(
        'Konfigurasi store_kode/device_code tidak valid untuk store_id=$storeId',
      );
    }

    final instant = effectiveNow ?? ClockService.instance.effectiveNow();
    final dateYmd = ClockService.formatWibDateYmd(instant);

    final counterRows = await txn.query(
      'local_device_counters',
      columns: ['last_series'],
      where:
          'base_url = ? AND store_id = ? AND date_ymd = ? AND device_code = ?',
      whereArgs: [scopedUrl, storeId, dateYmd, deviceCode],
      limit: 1,
    );

    final currentLast = counterRows.isNotEmpty
        ? ((counterRows.first['last_series'] as num?)?.toInt() ?? 0)
        : 0;
    final lease = await getSeriesLease(
      db: txn,
      storeId: storeId,
      dateYmd: dateYmd,
      deviceCode: deviceCode,
      baseUrl: scopedUrl,
    );

    if (enforceLeaseHardLimit) {
      if (lease == null || lease.seriesEnd <= 0) {
        throw SeriesLeaseExhaustedException(
          storeId: storeId,
          dateYmd: dateYmd,
          deviceCode: deviceCode,
          lastSeries: currentLast,
          leaseEnd: 0,
          hasLease: false,
          message:
              'Blok nomor invoice offline untuk Dev $deviceCode tanggal $dateYmd belum tersedia. Hubungkan internet untuk meminta blok nomor baru.',
        );
      }
      final candidateSeries = math.max(currentLast, lease.seriesStart - 1) + 1;
      if (candidateSeries > lease.seriesEnd) {
        throw SeriesLeaseExhaustedException(
          storeId: storeId,
          dateYmd: dateYmd,
          deviceCode: deviceCode,
          lastSeries: currentLast,
          leaseEnd: lease.seriesEnd,
          hasLease: true,
          message:
              'Blok nomor invoice offline Dev $deviceCode (${lease.seriesStart}–${lease.seriesEnd}) sudah habis. Hubungkan internet untuk meminta blok nomor baru.',
        );
      }
    }

    final effectiveLast =
        lease != null ? math.max(currentLast, lease.seriesStart - 1) : currentLast;
    final nextSeries = effectiveLast + 1;

    await txn.insert(
      'local_device_counters',
      {
        'base_url': scopedUrl,
        'store_id': storeId,
        'date_ymd': dateYmd,
        'device_code': deviceCode,
        'last_series': nextSeries,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );

    final number = formatInvoiceNumber(
      storeKode: storeKode,
      dateYmd: dateYmd,
      deviceCode: deviceCode,
      series: nextSeries,
    );

    final leaseEnd = lease?.seriesEnd ?? 0;
    final remainingAfter =
        leaseEnd > 0 ? math.max(0, leaseEnd - nextSeries) : 0;
    final needsTopUp =
        leaseEnd == 0 || remainingAfter < leaseTopUpThreshold;

    return AllocatedInvoiceNumber(
      number: number,
      storeKode: storeKode,
      dateYmd: dateYmd,
      deviceCode: deviceCode,
      series: nextSeries,
      leaseEnd: leaseEnd,
      remainingInLease: remainingAfter,
      needsLeaseTopUp: needsTopUp,
    );
  }
}
