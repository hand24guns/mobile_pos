import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_pos/local/clock_service.dart';
import 'package:mobile_pos/local/local_database.dart';
import 'package:mobile_pos/local/local_invoice_number_generator.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();

  late Database db;
  const baseUrl = 'https://pos.aibipi.test/api';

  Future<void> seedDevice({
    int storeId = 5,
    String storeKode = 'TBT',
    String deviceCode = 'A',
  }) async {
    await db.insert('local_device_config', {
      'base_url': baseUrl,
      'store_id': storeId,
      'organisasi_id': 1,
      'device_id': 1,
      'device_token': 'tok-device-$deviceCode',
      'device_code': deviceCode,
      'store_kode': storeKode,
      'offline_first_enabled': 1,
      'is_active': 1,
      'reclaimed': 0,
      'last_registered_at': DateTime.now().millisecondsSinceEpoch,
    });
  }

  setUp(() async {
    db = await databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: LocalDatabase.schemaVersion,
        onConfigure: LocalDatabase.configureDatabase,
        onCreate: (database, version) => LocalDatabase.createSchemaV1(database),
      ),
    );
    LocalDatabase.instance.setTestDatabase(db);
    ClockService.instance.resetForTesting();
  });

  tearDown(() async {
    ClockService.instance.resetForTesting();
    await LocalDatabase.instance.closeAndResetForTesting();
  });

  group('LocalInvoiceNumberGenerator', () {
    test('formats invoice number as {storeKode}{yyMMdd}.{deviceCode}{5-digit}',
        () {
      expect(
        LocalInvoiceNumberGenerator.formatInvoiceNumber(
          storeKode: 'TBT',
          dateYmd: '261207',
          deviceCode: 'a',
          series: 76,
        ),
        'TBT261207.A00076',
      );
      expect(
        LocalInvoiceNumberGenerator.formatInvoiceNumber(
          storeKode: 'BDG1',
          dateYmd: '261214',
          deviceCode: 'Z',
          series: 99999,
        ),
        'BDG1261214.Z99999',
      );
      // Series < 1 dijaga minimal 1
      expect(
        LocalInvoiceNumberGenerator.formatInvoiceNumber(
          storeKode: 'TBT',
          dateYmd: '261214',
          deviceCode: 'B',
          series: 0,
        ),
        'TBT261214.B00001',
      );
    });

    test('previewNextNumber is read-only and allocateNextNumberInTx rolls back on error',
        () async {
      await seedDevice();
      // 2026-12-07 10:00 WIB (= 03:00 UTC)
      final instant = DateTime.utc(2026, 12, 7, 3, 0, 0);

      expect(
        await LocalInvoiceNumberGenerator.previewNextNumber(
          storeId: 5,
          effectiveNow: instant,
          baseUrl: baseUrl,
        ),
        'TBT261207.A00001',
      );
      expect(
        await LocalInvoiceNumberGenerator.previewNextNumber(
          storeId: 5,
          effectiveNow: instant,
          baseUrl: baseUrl,
        ),
        'TBT261207.A00001',
      );

      final first = await db.transaction(
        (txn) => LocalInvoiceNumberGenerator.allocateNextNumberInTx(
          txn,
          storeId: 5,
          effectiveNow: instant,
          baseUrl: baseUrl,
        ),
      );
      expect(first.number, 'TBT261207.A00001');
      expect(first.series, 1);

      // Gagal commit -> counter ikut rollback
      await expectLater(
        db.transaction((txn) async {
          await LocalInvoiceNumberGenerator.allocateNextNumberInTx(
            txn,
            storeId: 5,
            effectiveNow: instant,
            baseUrl: baseUrl,
          );
          throw StateError('Simulated SQLite rollback');
        }),
        throwsStateError,
      );

      final second = await db.transaction(
        (txn) => LocalInvoiceNumberGenerator.allocateNextNumberInTx(
          txn,
          storeId: 5,
          effectiveNow: instant,
          baseUrl: baseUrl,
        ),
      );
      expect(second.number, 'TBT261207.A00002');
      expect(second.series, 2);
    });

    test('rolls counter at WIB midnight boundary (17:00 UTC)', () async {
      await seedDevice();

      // 2026-12-07 23:59:00 WIB (= 16:59:00 UTC)
      final beforeMidnightWib = DateTime.utc(2026, 12, 7, 16, 59, 0);
      final a1 = await db.transaction(
        (txn) => LocalInvoiceNumberGenerator.allocateNextNumberInTx(
          txn,
          storeId: 5,
          effectiveNow: beforeMidnightWib,
          baseUrl: baseUrl,
        ),
      );
      expect(a1.number, 'TBT261207.A00001');

      // 2026-12-08 00:01:00 WIB (= 17:01:00 UTC) -> seri reset ke 00001
      final afterMidnightWib = DateTime.utc(2026, 12, 7, 17, 1, 0);
      final a2 = await db.transaction(
        (txn) => LocalInvoiceNumberGenerator.allocateNextNumberInTx(
          txn,
          storeId: 5,
          effectiveNow: afterMidnightWib,
          baseUrl: baseUrl,
        ),
      );
      expect(a2.number, 'TBT261208.A00001');
    });

    test('syncCounterAtLeast preserves max(local, server) and guards clock reset',
        () async {
      await seedDevice(deviceCode: 'B');

      // Auto-reclaim setelah reinstall: server melaporkan last_series_today = 75
      final merged = await LocalInvoiceNumberGenerator.syncCounterAtLeast(
        db: db,
        storeId: 5,
        dateYmd: '261214',
        deviceCode: 'B',
        serverLastSeries: 75,
        baseUrl: baseUrl,
      );
      expect(merged, 75);

      // Sync clock server 2026-12-14 14:00 WIB, lalu jam tablet reset ke 2020
      final serverInstant = DateTime.utc(2026, 12, 14, 7, 0, 0);
      await ClockService.instance.syncFromServer(
        serverTimeMs: serverInstant.millisecondsSinceEpoch,
        deviceNow: serverInstant,
      );
      final resetClockEffective = ClockService.instance.effectiveNow(
        deviceNow: DateTime.utc(2020, 1, 1, 0, 0, 0),
      );

      // Nomor tetap 261214.B00076, tidak pernah mundur ke 200101!
      final preview = await LocalInvoiceNumberGenerator.previewNextNumber(
        storeId: 5,
        effectiveNow: resetClockEffective,
        baseUrl: baseUrl,
      );
      expect(preview, 'TBT261214.B00076');
    });
  });
}
