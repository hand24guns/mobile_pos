import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_pos/local/clock_service.dart';
import 'package:mobile_pos/local/device_config_service.dart';
import 'package:mobile_pos/local/local_database.dart';
import 'package:mobile_pos/local/local_invoice_number_generator.dart';
import 'package:mobile_pos/local/master_sync_service.dart';
import 'package:mobile_pos/providers/penjualan_provider.dart';
import 'package:mobile_pos/services/device_identity_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

typedef _MockHandler = ResponseBody Function(
  RequestOptions options,
  Map<String, String> fields,
);

class _FakeHttpClientAdapter implements HttpClientAdapter {
  final _MockHandler handler;

  _FakeHttpClientAdapter(this.handler);

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final fields = <String, String>{};
    final data = options.data;
    if (data is FormData) {
      for (final entry in data.fields) {
        fields[entry.key] = entry.value;
      }
    } else if (data is Map) {
      data.forEach((k, v) => fields[k.toString()] = v?.toString() ?? '');
    }
    return handler(options, fields);
  }
}

Dio _buildMockDio(_MockHandler handler) {
  final dio = Dio(BaseOptions(baseUrl: 'https://test.aibipi.local/api'));
  dio.httpClientAdapter = _FakeHttpClientAdapter(handler);
  return dio;
}

ResponseBody _jsonResponse(Map<String, dynamic> body, {int statusCode = 200}) {
  return ResponseBody.fromString(
    jsonEncode(body),
    statusCode,
    headers: {
      Headers.contentTypeHeader: ['application/json'],
    },
  );
}

void main() {
  sqfliteFfiInit();

  late Database db;

  setUp(() async {
    db = await databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: LocalDatabase.schemaVersion,
        onConfigure: LocalDatabase.configureDatabase,
        onCreate: (database, version) => LocalDatabase.createLatestSchema(database),
      ),
    );
    LocalDatabase.instance.setTestDatabase(db);
    ClockService.instance.resetForTesting();
    DeviceIdentityService.setTestOverride(
      const DeviceIdentity(
        androidId: 'a1b2c3d4e5f60718',
        deviceName: 'Samsung SM-T225',
        manufacturer: 'Samsung',
        model: 'SM-T225',
      ),
    );
  });

  tearDown(() async {
    DeviceIdentityService.setTestOverride(null);
    ClockService.instance.resetForTesting();
    await LocalDatabase.instance.closeAndResetForTesting();
  });

  group('LocalDatabase schema v1', () {
    test('creates all required offline-first tables and indexes', () async {
      final tableRows = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'table'",
      );
      final tables = tableRows.map((r) => r['name'].toString()).toSet();

      const expectedTables = [
        'local_app_meta',
        'local_device_config',
        'local_device_counters',
        'local_stores',
        'local_store_config',
        'local_channels',
        'local_cara_bayar',
        'local_categories',
        'local_products',
        'local_product_prices',
        'local_package_isian',
        'local_package_addons',
        'local_promos',
        'local_promo_items',
        'local_kemasan_mapping',
        'local_kemasan_options',
        'local_members',
        'local_cart_items',
        'local_cart_meta',
        'local_cart_kemasan',
        'local_invoices',
        'local_invoice_items',
        'local_invoice_kemasan',
        'local_sync_queue',
        'local_notification_queue',
        'local_print_queue',
      ];

      for (final table in expectedTables) {
        expect(tables, contains(table), reason: 'Missing table $table');
      }

      final indexRows = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'index'",
      );
      final indexes = indexRows.map((r) => r['name'].toString()).toSet();
      expect(indexes, contains('idx_local_members_nama'));
      expect(indexes, contains('idx_local_members_telp'));
      expect(indexes, contains('idx_local_members_kode'));
      expect(indexes, contains('idx_local_sync_queue_fifo'));
    });

    test('enforces UNIQUE client_tx_uuid on local_invoices', () async {
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final row = {
        'client_tx_uuid': '11111111-2222-3333-4444-555555555555',
        'base_url': 'https://test.aibipi.local/api',
        'store_id': 1,
        'organisasi_id': 1,
        'user_id': 10,
        'device_token': 'dev-tok-1',
        'device_code': 'A',
        'printed_kode': 'TBT261214.A00001',
        'device_created_at': '2026-12-14 10:00:00',
        'device_created_at_ms': nowMs,
        'created_at': nowMs,
        'updated_at': nowMs,
      };
      await db.insert('local_invoices', row);
      await expectLater(
        db.insert('local_invoices', row),
        throwsA(isA<DatabaseException>()),
      );
    });
  });

  group('DeviceIdentityService.sanitizeAndroidId', () {
    test('accepts valid ANDROID_ID and rejects OEM/invalid placeholders', () {
      expect(
        DeviceIdentityService.sanitizeAndroidId('  A1B2C3D4E5F60718  '),
        'a1b2c3d4e5f60718',
      );
      expect(DeviceIdentityService.sanitizeAndroidId(''), isNull);
      expect(DeviceIdentityService.sanitizeAndroidId('1234567'), isNull);
      expect(
        DeviceIdentityService.sanitizeAndroidId('9774d56d682e549c'),
        isNull,
      );
      expect(
        DeviceIdentityService.sanitizeAndroidId('0123456789abcdef'),
        isNull,
      );
      expect(
        DeviceIdentityService.sanitizeAndroidId('0000000000000000'),
        isNull,
      );
      expect(
        DeviceIdentityService.sanitizeAndroidId('ffffffffffffffff'),
        isNull,
      );
      expect(DeviceIdentityService.sanitizeAndroidId('unknown'), isNull);
      expect(DeviceIdentityService.sanitizeAndroidId('invalid!@#id'), isNull);
    });
  });

  group('ClockService', () {
    test('detects normal sync, >5min drift, and severe 2020 clock reset',
        () async {
      // Server: 2026-12-14 17:00:00 WIB (= 10:00:00 UTC)
      final serverInstant = DateTime.utc(2026, 12, 14, 10, 0, 0);

      // 1. Normal sync (2 seconds offset)
      final normalStatus = await ClockService.instance.syncFromServer(
        serverTimeMs: serverInstant.millisecondsSinceEpoch,
        deviceNow: serverInstant.subtract(const Duration(seconds: 2)),
      );
      expect(normalStatus.level, ClockWarningLevel.none);
      expect(ClockService.formatWibDateYmd(normalStatus.effectiveNow), '261214');

      // 2. Drift > 5 menit (12 menit terlambat, hari sama)
      ClockService.instance.resetForTesting();
      final driftStatus = await ClockService.instance.syncFromServer(
        serverTimeMs: serverInstant.millisecondsSinceEpoch,
        deviceNow: serverInstant.subtract(const Duration(minutes: 12)),
      );
      expect(driftStatus.level, ClockWarningLevel.drift);
      expect(driftStatus.message, contains('12 menit'));
      expect(
        ClockService.formatWibDateTimeSql(driftStatus.effectiveNow),
        '2026-12-14 17:00:00',
      );

      // 3. Reset jam ke tahun 2020 saat offline (setelah pernah sync 2026)
      final reset2020 = DateTime.utc(2020, 1, 1, 0, 0, 0);
      final severeStatus =
          ClockService.instance.evaluateStatus(deviceNow: reset2020);
      expect(severeStatus.level, ClockWarningLevel.severe);
      expect(severeStatus.usedHighWaterMark, isTrue);
      // Nomor invoice tidak boleh memakai 200101!
      expect(ClockService.formatWibDateYmd(severeStatus.effectiveNow), '261214');
    });

    test('persists offset & high-water mark to SQLite across restarts',
        () async {
      final serverInstant = DateTime.utc(2026, 12, 14, 10, 0, 0);
      final deviceInstant = serverInstant.subtract(const Duration(minutes: 8));

      await ClockService.instance.syncFromServer(
        serverTimeMs: serverInstant.millisecondsSinceEpoch,
        deviceNow: deviceInstant,
      );

      ClockService.instance.resetForTesting();
      await ClockService.instance.init();

      expect(ClockService.instance.hasSynced, isTrue);
      expect(ClockService.instance.clockOffsetMs, 8 * 60 * 1000);
      expect(
        ClockService.instance.lastKnownServerTimeMs,
        serverInstant.millisecondsSinceEpoch,
      );
    });
  });

  group('LocalInvoiceNumberGenerator', () {
    Future<void> seedDeviceConfig({
      String baseUrl = 'https://test.aibipi.local/api',
      int storeId = 5,
      String storeKode = 'TBT',
      String deviceCode = 'A',
    }) async {
      await db.insert('local_device_config', {
        'base_url': baseUrl,
        'store_id': storeId,
        'organisasi_id': 1,
        'device_id': 10,
        'device_token': 'tok-a',
        'device_code': deviceCode,
        'store_kode': storeKode,
        'offline_first_enabled': 1,
        'is_active': 1,
        'reclaimed': 0,
        'last_registered_at': DateTime.now().millisecondsSinceEpoch,
      });
    }

    test('preview is read-only and allocateNextNumberInTx is atomic', () async {
      const baseUrl = 'https://test.aibipi.local/api';
      await seedDeviceConfig(baseUrl: baseUrl);
      // C8: Seed lease blok nomor seri aktif untuk hari uji (261207)
      await LocalInvoiceNumberGenerator.saveSeriesLease(
        db: db,
        storeId: 5,
        baseUrl: baseUrl,
        lease: const SeriesLeaseInfo(
          leaseId: 1,
          dateYmd: '261207',
          deviceCode: 'A',
          seriesStart: 1,
          seriesEnd: 50,
          blockSize: 50,
        ),
      );

      // 2026-12-07 12:00 WIB (= 05:00 UTC)
      final day1 = DateTime.utc(2026, 12, 7, 5, 0, 0);

      // Preview 2x harus tetap 00001
      expect(
        await LocalInvoiceNumberGenerator.previewNextNumber(
          storeId: 5,
          effectiveNow: day1,
          baseUrl: baseUrl,
        ),
        'TBT261207.A00001',
      );
      expect(
        await LocalInvoiceNumberGenerator.previewNextNumber(
          storeId: 5,
          effectiveNow: day1,
          baseUrl: baseUrl,
        ),
        'TBT261207.A00001',
      );

      // Alokasi commit pertama -> 00001
      final alloc1 = await db.transaction(
        (txn) => LocalInvoiceNumberGenerator.allocateNextNumberInTx(
          txn,
          storeId: 5,
          effectiveNow: day1,
          baseUrl: baseUrl,
        ),
      );
      expect(alloc1.number, 'TBT261207.A00001');
      expect(alloc1.series, 1);

      // Alokasi gagal / rollback -> counter tidak ikut naik!
      await expectLater(
        db.transaction((txn) async {
          await LocalInvoiceNumberGenerator.allocateNextNumberInTx(
            txn,
            storeId: 5,
            effectiveNow: day1,
            baseUrl: baseUrl,
          );
          throw StateError('Simulated checkout failure');
        }),
        throwsStateError,
      );

      // Alokasi berikutnya tetap 00002 (tidak loncat ke 00003)
      final alloc2 = await db.transaction(
        (txn) => LocalInvoiceNumberGenerator.allocateNextNumberInTx(
          txn,
          storeId: 5,
          effectiveNow: day1,
          baseUrl: baseUrl,
        ),
      );
      expect(alloc2.number, 'TBT261207.A00002');
      expect(alloc2.series, 2);

      // Ganti hari -> mulai dari 00001 lagi
      final day2 = DateTime.utc(2026, 12, 8, 5, 0, 0);
      expect(
        await LocalInvoiceNumberGenerator.previewNextNumber(
          storeId: 5,
          effectiveNow: day2,
          baseUrl: baseUrl,
        ),
        'TBT261208.A00001',
      );
    });

    test('syncCounterAtLeast keeps max(local, server)', () async {
      const baseUrl = 'https://test.aibipi.local/api';
      await seedDeviceConfig(baseUrl: baseUrl);

      final merged1 = await LocalInvoiceNumberGenerator.syncCounterAtLeast(
        db: db,
        storeId: 5,
        dateYmd: '261207',
        deviceCode: 'A',
        serverLastSeries: 75,
        baseUrl: baseUrl,
      );
      expect(merged1, 75);

      // Server masih melaporkan 70 (karena ada transaksi lokal belum sync) -> tetap 75
      final merged2 = await LocalInvoiceNumberGenerator.syncCounterAtLeast(
        db: db,
        storeId: 5,
        dateYmd: '261207',
        deviceCode: 'A',
        serverLastSeries: 70,
        baseUrl: baseUrl,
      );
      expect(merged2, 75);

      final day = DateTime.utc(2026, 12, 7, 5, 0, 0);
      expect(
        await LocalInvoiceNumberGenerator.previewNextNumber(
          storeId: 5,
          effectiveNow: day,
          baseUrl: baseUrl,
        ),
        'TBT261207.A00076',
      );
    });
  });

  group('DeviceConfigService', () {
    test('registers device, reclaims counter, and persists config', () async {
      const baseUrl = 'https://test.aibipi.local/api';
      final serverMs = DateTime.utc(2026, 12, 14, 10, 0, 0).millisecondsSinceEpoch;

      final dio = _buildMockDio((options, fields) {
        expect(fields['action'], 'registerDevice');
        expect(fields['device_token'], 'uuid-tablet-a');
        expect(fields['android_id'], 'a1b2c3d4e5f60718');
        expect(fields['device_name'], 'Samsung SM-T225');
        return _jsonResponse({
          'success': true,
          'device_id': 99,
          'device_code': 'A',
          'device_name': 'Samsung SM-T225',
          'store_id': 5,
          'organisasi_id': 2,
          'store_kode': 'TBT',
          'offline_first_enabled': 1,
          'is_active': 1,
          'reclaimed': true,
          'date_ymd': '261214',
          'last_series_today': 75,
          'server_time': '2026-12-14T17:00:00+07:00',
          'server_time_ms': serverMs,
        });
      });

      final res = await DeviceConfigService.registerDevice(
        storeId: 5,
        organisasiId: 2,
        dioOverride: dio,
        deviceTokenOverride: 'uuid-tablet-a',
        baseUrlOverride: baseUrl,
      );

      expect(res.registered, isTrue);
      expect(res.unsupportedByServer, isFalse);
      expect(res.offlineFirstEnabled, isTrue);
      expect(res.deviceCode, 'A');
      expect(res.config?.reclaimed, isTrue);
      expect(res.lastSeriesToday, 75);

      final nextPreview = await LocalInvoiceNumberGenerator.previewNextNumber(
        storeId: 5,
        effectiveNow: DateTime.utc(2026, 12, 14, 10, 0, 0),
        baseUrl: baseUrl,
      );
      expect(nextPreview, 'TBT261214.A00076');
    });

    test('falls back safely when legacy server replies Action tidak dikenali',
        () async {
      final dio = _buildMockDio((options, fields) {
        return _jsonResponse({
          'success': false,
          'message': 'Action tidak dikenali',
        });
      });

      final res = await DeviceConfigService.registerDevice(
        storeId: 5,
        organisasiId: 2,
        dioOverride: dio,
        deviceTokenOverride: 'uuid-tablet-a',
        baseUrlOverride: 'https://legacy.aibipi.local/api',
      );

      expect(res.registered, isFalse);
      expect(res.unsupportedByServer, isTrue);
      expect(res.offlineFirstEnabled, isFalse);
      expect(res.deviceCode, '');
    });
  });

  group('MasterSyncService', () {
    test('syncs paginated snapshot atomically into SQLite & respects debounce',
        () async {
      const baseUrl = 'https://test.aibipi.local/api';
      final serverMs = DateTime.utc(2026, 12, 14, 10, 0, 0).millisecondsSinceEpoch;
      int requestCount = 0;

      final dio = _buildMockDio((options, fields) {
        requestCount++;
        expect(fields['action'], 'getOfflineSnapshot');
        final page = int.parse(fields['member_page'] ?? '1');
        if (page == 1) {
          return _jsonResponse({
            'success': true,
            'store': {
              'store_id': 5,
              'organisasi_id': 2,
              'kode': 'TBT',
              'nama': 'Tebet',
              'alamat': 'Jl. Tebet Raya',
              'telp': '08123456',
              'npwp': '',
              'invoice_note': 'Terima kasih',
              'tax': 11,
              'wa': 1,
              'wa_disconnected': 0,
              'logo_file_name': 'org_logo.png',
              'logo_url': 'https://test.aibipi.local/dist/img/logo/org/org_logo.png',
              'is_fnb': 1,
              'business_type': 'fnb',
              'use_kitchen_print': 1,
              'dim_zona_id': 3,
              'zona_kode': 'Z1',
              'zona_nama': 'Jabodetabek',
              'is_point': 1,
              'loyalty_config': {
                'is_active': true,
                'can_earn': true,
                'can_redeem': true,
                'earn_nominal_per_point': 10000,
                'redeem_value_per_point': 100,
              },
            },
            'channels': [
              {'dim_salestipe_id': 1, 'nama': 'Walk In', 'is_default': 1},
              {'dim_salestipe_id': 2, 'nama': 'GoFood', 'is_default': 0},
            ],
            'cara_bayar': [
              {'dim_carabayar_id': 1, 'nama': 'Cash'},
              {'dim_carabayar_id': 2, 'nama': 'QRIS'},
            ],
            'categories': [
              {'dim_jnsproduk_id': 10, 'kode': 'CAKE', 'nama': 'Cake'},
            ],
            'products': [
              {
                'dim_produk_id': 101,
                'kode': 'CK-01',
                'nama': 'Brownies',
                'dim_jnsproduk_id': 10,
                'image': 'brownies.webp',
                'image_url': 'https://test.aibipi.local/dist/img/produk/brownies.webp?w=200',
                'is_package': 1,
                'is_gift': 1,
                'isinventory': 1,
                'hpj': 50000,
              },
            ],
            'product_prices': [
              {'dim_produk_id': 101, 'dim_salestipe_id': 0, 'harga': 50000},
              {'dim_produk_id': 101, 'dim_salestipe_id': 1, 'harga': 52000},
              {'dim_produk_id': 101, 'dim_salestipe_id': 2, 'harga': 60000},
            ],
            'package_isian': [
              {'dim_produk_id': 101, 'm_package_isian_id': 1, 'nama': 'Coklat'},
            ],
            'package_addons': [
              {
                'dim_produk_id': 101,
                'm_package_addon_id': 11,
                'nama': 'Keju Extra',
                'harga_tambah': 5000,
                'grup': 'topping',
                'grup_label': 'Topping',
                'tipe_pilihan': 'multiple',
              },
            ],
            'promos': [
              {
                'tr_promo_id': 7,
                'nmpromo': 'Promo Desember',
                'tgl_awal': '2026-12-01',
                'tgl_akhir': '2026-12-31',
                'diskon_persen': 10,
                'diskon_nominal': 0,
              },
            ],
            'promo_items': [
              {'tr_promo_id': 7, 'dim_produk_id': 101},
            ],
            'kemasan_mapping': [
              {'dim_produk_id': 101, 'kemasan_produk_id': 901, 'qty': 0.5},
            ],
            'kemasan_options': [
              {
                'id': 901,
                'kode': 'BOX-S',
                'nama': 'Box Kecil',
                'isactive': 1,
                'stok': 40,
              },
            ],
            'members': [
              {
                'dim_bp_id': 1001,
                'kode': 'M001',
                'nama': 'Budi',
                'telp': '081111',
                'email': 'budi@mail.com',
                'diskon_grupbp': 5,
                'active_point': 120,
              },
            ],
            'member_pagination': {
              'page': 1,
              'per_page': 1000,
              'total': 2,
              'total_pages': 2,
              'has_more': true,
            },
            'snapshot_hash': 'hash-v1',
            'server_time': '2026-12-14T17:00:00+07:00',
            'server_time_ms': serverMs,
          });
        }
        return _jsonResponse({
          'success': true,
          'members': [
            {
              'dim_bp_id': 1002,
              'kode': 'M002',
              'nama': 'Siti',
              'telp': '082222',
              'email': 'siti@mail.com',
              'diskon_grupbp': 10,
              'active_point': 250,
            },
          ],
          'member_pagination': {
            'page': 2,
            'per_page': 1000,
            'total': 2,
            'total_pages': 2,
            'has_more': false,
          },
          'server_time': '2026-12-14T17:00:00+07:00',
          'server_time_ms': serverMs,
        });
      });

      final res = await MasterSyncService.syncSnapshot(
        storeId: 5,
        organisasiId: 2,
        prewarmImages: false,
        dioOverride: dio,
        deviceTokenOverride: 'uuid-tablet-a',
        baseUrlOverride: baseUrl,
        logoDownloaderOverride: (name, url) async => '/mock/logos/$name',
      );

      expect(res.success, isTrue);
      expect(res.productCount, 1);
      expect(res.priceCount, 3);
      expect(res.memberCount, 2);
      expect(res.promoCount, 1);
      expect(res.logoLocalPath, '/mock/logos/org_logo.png');
      expect(requestCount, 2);

      // Verifikasi seluruh data tersimpan benar di SQLite
      expect(await MasterSyncService.hasLocalSnapshot(5), isTrue);
      final storeCfg = await MasterSyncService.getLocalStoreConfig(5);
      expect(storeCfg?['kode'], 'TBT');
      expect(storeCfg?['logo_local_path'], '/mock/logos/org_logo.png');
      expect(
        (storeCfg?['loyalty_config'] as Map?)?['earn_nominal_per_point'],
        10000,
      );

      final prices = await db.query('local_product_prices', where: 'store_id = 5');
      expect(prices.length, 3);
      final members = await db.query('local_members', where: 'organisasi_id = 2');
      expect(members.length, 2);
      final addons = await db.query('local_package_addons', where: 'store_id = 5');
      expect(addons.first['harga_tambah'], 5000.0);

      // Uji debounce minInterval: sync kedua dalam 5 menit dilewati tanpa hit API
      final debounced = await MasterSyncService.syncSnapshot(
        storeId: 5,
        organisasiId: 2,
        prewarmImages: false,
        minInterval: const Duration(minutes: 5),
        dioOverride: dio,
        deviceTokenOverride: 'uuid-tablet-a',
        baseUrlOverride: baseUrl,
      );
      expect(debounced.success, isTrue);
      expect(debounced.skippedBecauseFresh, isTrue);
      expect(requestCount, 2);
    });
  });

  group('PenjualanNotifier device config state', () {
    test('preserves deviceCode across member change and same-store reset', () {
      final notifier = PenjualanNotifier();
      notifier.setDeviceConfig(deviceCode: 'a', offlineFirstEnabled: true);
      expect(notifier.state.deviceCode, 'A');
      expect(notifier.state.offlineFirstEnabled, isTrue);

      notifier.setMember(42, 'Budi');
      expect(notifier.state.deviceCode, 'A');
      expect(notifier.state.offlineFirstEnabled, isTrue);

      notifier.reset(preserveLoyaltyConfig: true);
      expect(notifier.state.deviceCode, 'A');
      expect(notifier.state.offlineFirstEnabled, isTrue);

      notifier.reset(preserveLoyaltyConfig: false);
      expect(notifier.state.deviceCode, '');
      expect(notifier.state.offlineFirstEnabled, isFalse);
    });
  });
}
