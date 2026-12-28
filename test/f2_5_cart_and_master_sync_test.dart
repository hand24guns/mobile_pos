import 'dart:convert';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_pos/local/clock_service.dart';
import 'package:mobile_pos/local/local_database.dart';
import 'package:mobile_pos/local/master_sync_service.dart';
import 'package:mobile_pos/services/cart_service.dart';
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

Map<String, dynamic> _validPage1({
  String snapshotHash = 'sha256-valid-hash-1234',
  Map<String, dynamic>? memberPagination,
  List<Map<String, dynamic>>? members,
  Map<String, dynamic>? expectedCounts,
}) {
  return {
    'success': true,
    'store': {
      'store_id': 5,
      'organisasi_id': 2,
      'kode': 'TBT',
      'nama': 'Outlet Tebet',
      'tax': 11,
      'wa': 0,
      'wa_disconnected': 0,
      'is_fnb': 0,
      'business_type': 'retail',
      'use_kitchen_print': 0,
      'is_point': 0,
    },
    'channels': [
      {'dim_salestipe_id': 1, 'nama': 'Walk In', 'is_default': 1},
    ],
    'cara_bayar': [
      {'dim_carabayar_id': 1, 'nama': 'Cash'},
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
        'hpj': 50000,
      },
    ],
    'product_prices': [
      {'dim_produk_id': 101, 'dim_salestipe_id': 0, 'harga': 50000},
    ],
    'members': members ??
        [
          {
            'dim_bp_id': 1001,
            'kode': 'M001',
            'nama': 'Budi',
            'telp': '081111',
            'email': '',
            'diskon_grupbp': 0,
            'active_point': 0,
          },
        ],
    'member_pagination': memberPagination ??
        {
          'page': 1,
          'per_page': 1000,
          'total': 1,
          'total_pages': 1,
          'has_more': false,
        },
    if (expectedCounts != null) 'expected_counts': expectedCounts,
    'snapshot_hash': snapshotHash,
    'server_time': '2026-12-28T10:00:00+07:00',
    'server_time_ms': DateTime.utc(2026, 12, 28, 3, 0, 0).millisecondsSinceEpoch,
  };
}

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Database db;

  setUp(() async {
    ClockService.instance.resetForTesting();
    db = await databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: LocalDatabase.schemaVersion,
        onConfigure: LocalDatabase.configureDatabase,
        onCreate: (database, version) => LocalDatabase.createLatestSchema(database),
      ),
    );
    LocalDatabase.instance.setTestDatabase(db);
  });

  tearDown(() async {
    ClockService.instance.resetForTesting();
    await LocalDatabase.instance.closeAndResetForTesting();
  });

  group('F2-5 CartService network error vs empty cart distinction', () {
    test('distinguishes empty cart success from network/API error', () {
      expect(
        CartService.isCartItemsSuccess({'success': true, 'data': []}),
        isTrue,
      );
      expect(
        CartService.isCartItemsSuccess({
          'success': false,
          'network_error': true,
          'data': [],
        }),
        isFalse,
      );
      expect(CartService.isCartItemsSuccess({}), isFalse);

      expect(
        CartService.isCartSummarySuccess({'success': true, 'gross': 0, 'total': 0}),
        isTrue,
      );
      expect(
        CartService.isCartSummarySuccess({'success': false, 'network_error': true}),
        isFalse,
      );
      expect(CartService.isCartSummarySuccess({}), isFalse);
    });
  });

  group('F2-5 MasterSyncService schema, count, hash & pagination truncation guards',
      () {
    Future<void> seedExistingProduct() async {
      await db.insert('local_products', {
        'store_id': 5,
        'dim_produk_id': 999,
        'kode': 'EXISTING-SAFE',
        'nama': 'Existing Product Must Survive Failed Sync',
        'dim_jnsproduk_id': 10,
        'image': '',
        'is_package': 0,
        'is_gift': 0,
        'isinventory': 1,
        'hpj': 25000.0,
      });
    }

    test(
      'aborts before SQLite replace when member pagination is truncated by maxMemberPages',
      () async {
        await seedExistingProduct();

        final dio = Dio(BaseOptions(baseUrl: 'https://test.aibipi.local/api'));
        dio.httpClientAdapter = _FnAdapter((options) async {
          final fd = options.data as FormData;
          final page = fd.fields.firstWhere((e) => e.key == 'member_page').value;
          if (page == '1') {
            return _jsonResp(_validPage1(
              memberPagination: {
                'page': 1,
                'per_page': 1,
                'total': 3,
                'total_pages': 3,
                'has_more': true,
              },
            ));
          }
          return _jsonResp({
            'success': true,
            'members': [
              {
                'dim_bp_id': 1002,
                'kode': 'M002',
                'nama': 'Siti',
                'telp': '082222',
                'email': '',
                'diskon_grupbp': 0,
                'active_point': 0,
              },
            ],
            'member_pagination': {
              'page': 2,
              'per_page': 1,
              'total': 3,
              'total_pages': 3,
              'has_more': true, // Still more pages when hitting maxMemberPagesOverride=2!
            },
          });
        });

        final res = await MasterSyncService.syncSnapshot(
          storeId: 5,
          organisasiId: 2,
          prewarmImages: false,
          dioOverride: dio,
          deviceTokenOverride: 'dev-tok',
          baseUrlOverride: 'https://test.aibipi.local/api',
          maxMemberPagesOverride: 2,
        );

        expect(res.success, isFalse);
        expect(res.message, contains('terpotong'));

        // Existing SQLite data must remain intact (NOT wiped!)
        final rows = await db.query('local_products', where: 'store_id = 5');
        expect(rows.length, 1);
        expect(rows.first['kode'], 'EXISTING-SAFE');
      },
    );

    test('rejects missing/empty snapshot_hash without touching SQLite', () async {
      await seedExistingProduct();

      final dio = Dio(BaseOptions(baseUrl: 'https://test.aibipi.local/api'));
      dio.httpClientAdapter = _FnAdapter(
        (_) async => _jsonResp(_validPage1(snapshotHash: '')),
      );

      final res = await MasterSyncService.syncSnapshot(
        storeId: 5,
        organisasiId: 2,
        prewarmImages: false,
        dioOverride: dio,
        deviceTokenOverride: 'dev-tok',
        baseUrlOverride: 'https://test.aibipi.local/api',
      );

      expect(res.success, isFalse);
      expect(res.message, contains('snapshot_hash'));
      final rows = await db.query('local_products', where: 'store_id = 5');
      expect(rows.first['kode'], 'EXISTING-SAFE');
    });

    test('rejects expected_counts mismatch without touching SQLite', () async {
      await seedExistingProduct();

      final dio = Dio(BaseOptions(baseUrl: 'https://test.aibipi.local/api'));
      dio.httpClientAdapter = _FnAdapter(
        (_) async => _jsonResp(_validPage1(expectedCounts: {'products': 99})),
      );

      final res = await MasterSyncService.syncSnapshot(
        storeId: 5,
        organisasiId: 2,
        prewarmImages: false,
        dioOverride: dio,
        deviceTokenOverride: 'dev-tok',
        baseUrlOverride: 'https://test.aibipi.local/api',
      );

      expect(res.success, isFalse);
      expect(res.message, contains('expected count'));
      final rows = await db.query('local_products', where: 'store_id = 5');
      expect(rows.first['kode'], 'EXISTING-SAFE');
    });

    test('rejects negative product price in schema validation', () async {
      await seedExistingProduct();
      final bad = _validPage1();
      (bad['products'] as List)[0]['hpj'] = -5000;

      final dio = Dio(BaseOptions(baseUrl: 'https://test.aibipi.local/api'));
      dio.httpClientAdapter = _FnAdapter((_) async => _jsonResp(bad));

      final res = await MasterSyncService.syncSnapshot(
        storeId: 5,
        organisasiId: 2,
        prewarmImages: false,
        dioOverride: dio,
        deviceTokenOverride: 'dev-tok',
        baseUrlOverride: 'https://test.aibipi.local/api',
      );

      expect(res.success, isFalse);
      expect(res.message, contains('negatif'));
      final rows = await db.query('local_products', where: 'store_id = 5');
      expect(rows.first['kode'], 'EXISTING-SAFE');
    });
  });
}
