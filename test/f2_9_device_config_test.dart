import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_pos/local/clock_service.dart';
import 'package:mobile_pos/local/device_config_service.dart';
import 'package:mobile_pos/local/local_database.dart';
import 'package:mobile_pos/services/device_identity_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _FnAdapter implements HttpClientAdapter {
  final Future<ResponseBody> Function(RequestOptions options) handler;
  _FnAdapter(this.handler);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) =>
      handler(options);

  @override
  void close({bool force = false}) {}
}

ResponseBody _jsonResp(Map<String, dynamic> body, {int statusCode = 200}) {
  return ResponseBody.fromString(
    jsonEncode(body),
    statusCode,
    headers: {
      Headers.contentTypeHeader: ['application/json; charset=utf-8'],
    },
  );
}

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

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
        deviceName: 'Test Tablet',
        manufacturer: 'Test',
        model: 'Tab',
      ),
    );
  });

  tearDown(() async {
    DeviceIdentityService.setTestOverride(null);
    ClockService.instance.resetForTesting();
    await LocalDatabase.instance.closeAndResetForTesting();
  });

  group('F2-9 DeviceConfigService guards & validation', () {
    test('validates deviceCode and dateYmd strictly', () {
      expect(DeviceConfigService.isValidDeviceCode('A'), isTrue);
      expect(DeviceConfigService.isValidDeviceCode('z'), isTrue);
      expect(DeviceConfigService.isValidDeviceCode('AA'), isFalse);
      expect(DeviceConfigService.isValidDeviceCode('1'), isFalse);
      expect(DeviceConfigService.isValidDeviceCode('../A'), isFalse);

      expect(DeviceConfigService.isValidDateYmd('261228'), isTrue);
      expect(DeviceConfigService.isValidDateYmd('260229'), isFalse); // 2026 not leap year
      expect(DeviceConfigService.isValidDateYmd('240229'), isTrue); // 2024 leap year
      expect(DeviceConfigService.isValidDateYmd('991399'), isFalse);
      expect(DeviceConfigService.isValidDateYmd('2026-12-28'), isFalse);
    });

    test('deduplicates concurrent registerDevice calls via in-flight guard',
        () async {
      int httpCalls = 0;
      final gate = Completer<void>();
      final serverMs =
          DateTime.utc(2026, 12, 28, 3, 0, 0).millisecondsSinceEpoch;

      final dio = Dio(BaseOptions(baseUrl: 'https://test.aibipi.local/api'));
      dio.httpClientAdapter = _FnAdapter((options) async {
        httpCalls++;
        await gate.future;
        return _jsonResp({
          'success': true,
          'device_id': 77,
          'device_code': 'B',
          'store_id': 5,
          'organisasi_id': 2,
          'store_kode': 'TBT',
          'offline_first_enabled': 1,
          'is_active': 1,
          'date_ymd': '261228',
          'last_series_today': 10,
          'server_time_ms': serverMs,
        });
      });

      final f1 = DeviceConfigService.registerDevice(
        storeId: 5,
        organisasiId: 2,
        dioOverride: dio,
        deviceTokenOverride: 'tok-concurrent',
        baseUrlOverride: 'https://test.aibipi.local/api',
      );
      final f2 = DeviceConfigService.registerDevice(
        storeId: 5,
        organisasiId: 2,
        dioOverride: dio,
        deviceTokenOverride: 'tok-concurrent',
        baseUrlOverride: 'https://test.aibipi.local/api',
      );

      gate.complete();
      final results = await Future.wait([f1, f2]);

      expect(httpCalls, 1);
      expect(results[0].registered, isTrue);
      expect(results[1].registered, isTrue);
      expect(results[0].deviceCode, 'B');
      expect(results[1].deviceCode, 'B');
    });

    test(
      'rejects invalid deviceCode, mismatched storeId, and invalid dateYmd from server',
      () async {
        final serverMs =
            DateTime.utc(2026, 12, 28, 3, 0, 0).millisecondsSinceEpoch;

        // 1. Invalid device_code
        var dio = Dio(BaseOptions(baseUrl: 'https://test.aibipi.local/api'));
        dio.httpClientAdapter = _FnAdapter((_) async => _jsonResp({
              'success': true,
              'device_id': 1,
              'device_code': 'AB',
              'store_id': 5,
              'organisasi_id': 2,
              'offline_first_enabled': 1,
              'date_ymd': '261228',
              'server_time_ms': serverMs,
            }));
        var res = await DeviceConfigService.registerDevice(
          storeId: 5,
          organisasiId: 2,
          dioOverride: dio,
          deviceTokenOverride: 'tok-1',
          baseUrlOverride: 'https://test.aibipi.local/api',
        );
        expect(res.registered, isFalse);
        expect(res.offlineFirstEnabled, isFalse);
        expect(res.errorCode, 'INVALID_DEVICE_CODE');

        // 2. Mismatched store_id
        dio = Dio(BaseOptions(baseUrl: 'https://test.aibipi.local/api'));
        dio.httpClientAdapter = _FnAdapter((_) async => _jsonResp({
              'success': true,
              'device_id': 1,
              'device_code': 'A',
              'store_id': 999,
              'organisasi_id': 2,
              'offline_first_enabled': 1,
              'date_ymd': '261228',
              'server_time_ms': serverMs,
            }));
        res = await DeviceConfigService.registerDevice(
          storeId: 5,
          organisasiId: 2,
          dioOverride: dio,
          deviceTokenOverride: 'tok-2',
          baseUrlOverride: 'https://test.aibipi.local/api',
        );
        expect(res.registered, isFalse);
        expect(res.offlineFirstEnabled, isFalse);
        expect(res.errorCode, 'STORE_ID_MISMATCH');

        // 3. Invalid date_ymd
        dio = Dio(BaseOptions(baseUrl: 'https://test.aibipi.local/api'));
        dio.httpClientAdapter = _FnAdapter((_) async => _jsonResp({
              'success': true,
              'device_id': 1,
              'device_code': 'A',
              'store_id': 5,
              'organisasi_id': 2,
              'offline_first_enabled': 1,
              'date_ymd': '261399',
              'server_time_ms': serverMs,
            }));
        res = await DeviceConfigService.registerDevice(
          storeId: 5,
          organisasiId: 2,
          dioOverride: dio,
          deviceTokenOverride: 'tok-3',
          baseUrlOverride: 'https://test.aibipi.local/api',
        );
        expect(res.registered, isFalse);
        expect(res.offlineFirstEnabled, isFalse);
        expect(res.errorCode, 'INVALID_DATE_YMD');
      },
    );

    test(
      'returns registered=false and offlineFirstEnabled=false when SQLite persist fails',
      () async {
        // Drop local_device_config table to force SQLite write failure
        await db.execute('DROP TABLE local_device_config');

        final serverMs =
            DateTime.utc(2026, 12, 28, 3, 0, 0).millisecondsSinceEpoch;
        final dio = Dio(BaseOptions(baseUrl: 'https://test.aibipi.local/api'));
        dio.httpClientAdapter = _FnAdapter((_) async => _jsonResp({
              'success': true,
              'device_id': 12,
              'device_code': 'C',
              'store_id': 5,
              'organisasi_id': 2,
              'store_kode': 'TBT',
              'offline_first_enabled': 1,
              'is_active': 1,
              'date_ymd': '261228',
              'last_series_today': 5,
              'server_time_ms': serverMs,
            }));

        final res = await DeviceConfigService.registerDevice(
          storeId: 5,
          organisasiId: 2,
          dioOverride: dio,
          deviceTokenOverride: 'tok-persist-fail',
          baseUrlOverride: 'https://test.aibipi.local/api',
        );

        expect(res.registered, isFalse);
        expect(res.offlineFirstEnabled, isFalse);
        expect(res.config, isNull);
        expect(res.errorCode, 'LOCAL_PERSIST_FAILED');
      },
    );

    test(
      'does not fall back to cache on HTTP 409 RECLAIM_APPROVAL_REQUIRED',
      () async {
        // Seed cached config first
        await db.insert('local_device_config', {
          'base_url': 'https://test.aibipi.local/api',
          'store_id': 5,
          'organisasi_id': 2,
          'device_id': 1,
          'device_token': 'old-tok',
          'device_code': 'A',
          'store_kode': 'TBT',
          'offline_first_enabled': 1,
          'is_active': 1,
          'reclaimed': 0,
          'last_registered_at': DateTime.now().millisecondsSinceEpoch,
        });

        final dio = Dio(BaseOptions(baseUrl: 'https://test.aibipi.local/api'));
        dio.httpClientAdapter = _FnAdapter((_) async => _jsonResp(
              {
                'success': false,
                'error_code': 'RECLAIM_APPROVAL_REQUIRED',
                'message': 'Reclaim butuh approval admin',
              },
              statusCode: 409,
            ));

        final res = await DeviceConfigService.registerDevice(
          storeId: 5,
          organisasiId: 2,
          dioOverride: dio,
          deviceTokenOverride: 'new-tok',
          baseUrlOverride: 'https://test.aibipi.local/api',
        );

        expect(res.registered, isFalse);
        expect(res.offlineFirstEnabled, isFalse);
        expect(res.fromCache, isFalse);
        expect(res.errorCode, 'RECLAIM_APPROVAL_REQUIRED');
      },
    );
  });
}
