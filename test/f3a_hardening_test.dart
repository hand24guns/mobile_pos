import 'dart:convert';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:mobile_pos/local/local_database.dart';
import 'package:mobile_pos/local/master_sync_service.dart';
import 'package:mobile_pos/models/cart_item.dart';
import 'package:mobile_pos/providers/penjualan_provider.dart';
import 'package:mobile_pos/screens/penjualan/penjualan_screen.dart';
import 'package:mobile_pos/services/auth_service.dart';
import 'package:mobile_pos/services/order_service.dart';
import 'package:mobile_pos/services/pending_order_service.dart';
import 'package:mobile_pos/services/report_service.dart';
import 'package:mobile_pos/utils/access_control.dart';
import 'package:mobile_pos/utils/input_validators.dart';

class _StubAdapter implements HttpClientAdapter {
  final Future<ResponseBody> Function(RequestOptions options) onFetch;
  _StubAdapter(this.onFetch);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) =>
      onFetch(options);

  @override
  void close({bool force = false}) {}
}

ResponseBody _jsonResp(Map<String, dynamic> data, {int statusCode = 200}) {
  return ResponseBody.fromString(
    jsonEncode(data),
    statusCode,
    headers: {
      Headers.contentTypeHeader: ['application/json; charset=utf-8'],
    },
  );
}

Dio _mockDio(Future<ResponseBody> Function(RequestOptions options) onFetch) {
  final dio = Dio(BaseOptions(baseUrl: 'https://pos.aibipi.com/api'));
  dio.httpClientAdapter = _StubAdapter(onFetch);
  return dio;
}

void main() {
  sqfliteFfiInit();

  group('F3-1: Sanitasi error autentikasi & anti-enumerasi', () {
    test('menormalkan pesan enumerasi username/password ke pesan seragam', () {
      expect(
        AuthService.sanitizeAuthErrorMessage({
          'success': false,
          'message': 'Username tidak ditemukan di database',
        }),
        'Username atau password salah',
      );
      expect(
        AuthService.sanitizeAuthErrorMessage({
          'success': false,
          'message': 'Password salah untuk akun ini',
        }),
        'Username atau password salah',
      );
      expect(
        AuthService.sanitizeAuthErrorMessage({
          'success': false,
          'message': 'SQLSTATE[42S02]: Table not found',
        }),
        'Login gagal. Periksa koneksi atau coba lagi.',
      );
    });

    test('mempertahankan pesan operasional penting (trial, rate limit, legacy)', () {
      expect(
        AuthService.sanitizeAuthErrorMessage({
          'success': false,
          'error_code': 'LOGIN_RATE_LIMITED',
          'message': 'Terlalu banyak percobaan login gagal.',
        }),
        'Terlalu banyak percobaan login gagal.',
      );
      expect(
        AuthService.sanitizeAuthErrorMessage({
          'success': false,
          'trial_ended': true,
          'message': 'Masa trial telah habis.',
        }),
        'Masa trial telah habis.',
      );
    });
  });

  group('F3-2: Parsing defensif pembayaran & deteksi is_cash', () {
    test('isSuccessFlag menerima bool true, int 1, dan string 1/true', () {
      expect(PaymentParsing.isSuccessFlag(true), isTrue);
      expect(PaymentParsing.isSuccessFlag(1), isTrue);
      expect(PaymentParsing.isSuccessFlag('1'), isTrue);
      expect(PaymentParsing.isSuccessFlag('true'), isTrue);
      expect(PaymentParsing.isSuccessFlag(false), isFalse);
      expect(PaymentParsing.isSuccessFlag(0), isFalse);
      expect(PaymentParsing.isSuccessFlag('0'), isFalse);
      expect(PaymentParsing.isSuccessFlag(null), isFalse);
    });

    test('parseAmount aman terhadap format Indonesia, US, Rp, dan nilai rusak', () {
      expect(PaymentParsing.parseAmount(15000), 15000.0);
      expect(PaymentParsing.parseAmount('15.000'), 15000.0);
      expect(PaymentParsing.parseAmount('1.250.000,50'), 1250000.50);
      expect(PaymentParsing.parseAmount('Rp 25.500'), 25500.0);
      expect(PaymentParsing.parseAmount('1,250,000.75'), 1250000.75);
      expect(PaymentParsing.parseAmount('15,5'), 15.5);
      expect(PaymentParsing.parseAmount(double.nan, fallback: 0), 0.0);
      expect(PaymentParsing.parseAmount('abc', fallback: -1), -1.0);
    });

    test('isCashPaymentMethod utamakan flag server & tolak Non Tunai/Cashless', () {
      expect(
        PaymentParsing.isCashPaymentMethod({'nama': 'Custom', 'is_cash': 1}),
        isTrue,
      );
      expect(
        PaymentParsing.isCashPaymentMethod({'nama': 'CASH', 'is_cash': 0}),
        isFalse,
      );
      // Fallback ketika server lama tidak mengirim is_cash
      expect(PaymentParsing.isCashPaymentMethod({'nama': 'CASH'}), isTrue);
      expect(PaymentParsing.isCashPaymentMethod({'nama': 'Tunai'}), isTrue);
      expect(PaymentParsing.isCashPaymentMethod({'nama': 'Non Tunai'}), isFalse);
      expect(PaymentParsing.isCashPaymentMethod({'nama': 'Non-Tunai QRIS'}), isFalse);
      expect(PaymentParsing.isCashPaymentMethod({'nama': 'Cashless'}), isFalse);
      expect(PaymentParsing.isCashPaymentMethod({'nama': 'e-Cash'}), isFalse);
      expect(PaymentParsing.isCashPaymentMethod({'nama': 'BANK TRANSFER'}), isFalse);
    });

    test('validator form outlet, NPWP, email, kas kecil, dan adjustment', () {
      expect(InputValidators.validateOutletTax(''), isNull);
      expect(InputValidators.validateOutletTax('11'), isNull);
      expect(InputValidators.validateOutletTax('100'), isNull);
      expect(InputValidators.validateOutletTax('-1'), isNotNull);
      expect(InputValidators.validateOutletTax('105'), isNotNull);
      expect(InputValidators.validateOutletTax('abc'), isNotNull);

      expect(InputValidators.validateOptionalNpwp(''), isNull);
      expect(InputValidators.validateOptionalNpwp('01.234.567.8-901.000'), isNull);
      expect(InputValidators.validateOptionalNpwp('1234567890123456'), isNull);
      expect(InputValidators.validateOptionalNpwp('12345'), isNotNull);
      expect(InputValidators.validateOptionalNpwp('01.234.ABC.8-901.000'), isNotNull);

      expect(InputValidators.validateOptionalEmail(''), isNull);
      expect(InputValidators.validateOptionalEmail('kasir@aibipi.com'), isNull);
      expect(InputValidators.validateOptionalEmail('bukan-email'), isNotNull);

      final refNow = DateTime(2026, 12, 30);
      expect(InputValidators.validatePettyCashDate(DateTime(2026, 12, 30), now: refNow), isNull);
      expect(InputValidators.validatePettyCashDate(DateTime(2026, 12, 31), now: refNow), isNotNull);
      expect(InputValidators.validatePettyCashDate(DateTime(2026, 9, 1), now: refNow), isNotNull);

      expect(InputValidators.validatePettyCashNominal(50000), isNull);
      expect(InputValidators.validatePettyCashNominal(0), isNotNull);
      expect(InputValidators.validatePettyCashNominal(200000000), isNotNull);

      expect(InputValidators.validateAdjustmentQty(12.25, allowNegative: false), isNull);
      expect(InputValidators.validateAdjustmentQty(-5, allowNegative: false), isNotNull);
      expect(InputValidators.validateAdjustmentQty(-5, allowNegative: true), isNull);
      expect(InputValidators.validateAdjustmentQty(1.234, allowNegative: true), isNotNull);
      expect(InputValidators.validateAdjustmentQty(200000, allowNegative: true), isNotNull);
    });

    test('migrasi aditif SQLite v3 -> v4 menambahkan local_cara_bayar.is_cash', () async {
      final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      try {
        await LocalDatabase.createSchemaV1(db);
        await LocalDatabase.upgradeV1ToV2(db);
        await LocalDatabase.upgradeV2ToV3(db);
        await db.insert('local_cara_bayar', {
          'store_id': 62,
          'dim_carabayar_id': 13,
          'organisasi_id': 76,
          'nama': 'CASH',
        });

        await LocalDatabase.upgradeV3ToV4(db);

        final rows = await db.query('local_cara_bayar', where: 'dim_carabayar_id = 13');
        expect(rows.length, 1);
        expect(rows.first['is_cash'], -1);
      } finally {
        await db.close();
      }
    });
  });

  group('F3-3: Permission dashboard & pagination laporan', () {
    test('hasDashboardOmsetAccess fail-closed sebelum sesi dimuat dan untuk role non-sales', () {
      expect(
        AccessControl.hasDashboardOmsetAccess(['Penjualan'], [62], sessionLoaded: false),
        isFalse,
      );
      expect(
        AccessControl.hasDashboardOmsetAccess(['Penjualan'], const [], sessionLoaded: true),
        isFalse,
      );
      expect(
        AccessControl.hasDashboardOmsetAccess(['penyesuaian/Adjustment'], [62], sessionLoaded: true),
        isFalse,
      );
      expect(
        AccessControl.hasDashboardOmsetAccess(['Penjualan'], [62], sessionLoaded: true),
        isTrue,
      );
      expect(
        AccessControl.hasDashboardOmsetAccess(['PenjualanList'], [62], sessionLoaded: true),
        isTrue,
      );
    });

    test('ReportService mem-parse pagination & membedakan error dari kosong', () async {
      final dioPaged = _mockDio((opts) async => _jsonResp({
            'success': true,
            'items': [
              {'kode': 'P1', 'nama': 'Produk 1', 'qty': 5, 'hpj': 10000},
            ],
            'summary': {'total_item': 25, 'total_onhand': 100, 'total_nominal': 1000000},
            'pagination': {
              'page': 1,
              'per_page': 1,
              'total': 25,
              'total_pages': 25,
              'has_more': true,
            },
          }));
      final res = await ReportService.getOnhandReport(
        storeId: 62,
        page: 1,
        perPage: 1,
        dioOverride: dioPaged,
      );
      expect(res.success, isTrue);
      expect(res.pagination?.hasMore, isTrue);
      expect(res.pagination?.total, 25);

      final dioFail = _mockDio((opts) async => throw DioException(
            requestOptions: opts,
            type: DioExceptionType.connectionError,
          ));
      final payFail = await ReportService.getPaymentReport(
        storeIds: '62',
        startDate: '2026-12-01',
        endDate: '2026-12-30',
        dioOverride: dioFail,
      );
      expect(payFail.success, isFalse);
      expect(payFail.message, isNotEmpty);
    });
  });

  group('F3-6: Struk data final server, trackPrint, void verify & snapshot', () {
    test('ReceiptFinalData mengutamakan angka, item & timestamp server di atas snapshot client', () {
      final fallbackState = PenjualanState(
        number: 'TBT261230.000001',
        storeID: 62,
        storeName: 'Tebet',
        organisasiID: 76,
        gross: 50000,
        diskon: 0,
        total: 50000,
        dpp: 50000,
        pajak: 0,
        nominalBayar: 100000,
        items: [
          CartItem(
            id: 1,
            kode: 'SKU1',
            nama: 'Client Item',
            qty: 1,
            hpj: 50000,
            subtotal: 50000,
          ),
        ],
      );

      final resolved = ReceiptFinalData.resolve(
        res: {
          'success': 1,
          'number': 'TBT261230.000099',
          'created_date': '2026-12-30 14:25:10',
          'gross': 55000,
          'diskon': 5000,
          'ongkir': 10000,
          'total': 60000,
          'dpp': 45045.05,
          'pajak': 4954.95,
          'bayar': 100000,
          'kembalian': '40.000',
          'cara_bayar': 'CASH',
          'items': [
            {
              'nama': 'Server Final Item',
              'qty': 1,
              'hpj': 55000,
              'subtotal': 50000,
              'diskon_persen': 0,
              'diskon_nominal': 5000,
            },
          ],
        },
        fallbackState: fallbackState,
        fallbackOngkir: 0,
        fallbackCaraBayar: 'Non Tunai',
        fallbackNow: DateTime(2020, 1, 1, 0, 0),
      );

      expect(resolved.fromServer, isTrue);
      expect(resolved.invoiceNumber, 'TBT261230.000099');
      expect(resolved.total, 60000.0);
      expect(resolved.gross, 55000.0);
      expect(resolved.diskon, 5000.0);
      expect(resolved.kembalian, 40000.0);
      expect(resolved.caraBayar, 'CASH');
      expect(resolved.tanggalPrint, '2026-12-30 14:25');
      expect(resolved.jamTransaksi, '14:25');
      expect(resolved.tanggalShare, '30/12/2026 14:25');
      expect(resolved.items.first['nama'], 'Server Final Item');
    });

    test('trackPrint tidak mengembalikan sukses palsu 1 saat request gagal', () async {
      final dioErr = _mockDio((opts) async => throw DioException(
            requestOptions: opts,
            type: DioExceptionType.receiveTimeout,
          ));
      final resErr = await OrderService.trackPrintResult(
        'TBT261230.000001',
        dioOverride: dioErr,
      );
      expect(resErr.success, isFalse);
      expect(resErr.count, isNull);
      expect(
        await OrderService.trackPrint('TBT261230.000001', dioOverride: dioErr),
        isNull,
      );

      final dioOk = _mockDio((opts) async => _jsonResp({'success': true, 'count': 3}));
      final resOk = await OrderService.trackPrintResult(
        'TBT261230.000001',
        dioOverride: dioOk,
      );
      expect(resOk.success, isTrue);
      expect(resOk.count, 3);
    });

    test('voidInvoice menandai timeout sebagai ambiguous & checkInvoiceVoidStatus verifikasi status', () async {
      final dioTimeout = _mockDio((opts) async => throw DioException(
            requestOptions: opts,
            type: DioExceptionType.receiveTimeout,
          ));
      final voidRes = await OrderService.voidInvoice(
        invoiceId: 123,
        notes: 'Salah Cara Bayar',
        dioOverride: dioTimeout,
      );
      expect(voidRes['success'], isFalse);
      expect(voidRes['ambiguous_network_error'], isTrue);

      final dioReqVo = _mockDio((opts) async => _jsonResp({
            'success': false,
            'status': 'REQ VO',
            'message': 'Invoice ini sedang/sudah di-void, tidak bisa dicetak',
          }));
      final checkRes = await OrderService.checkInvoiceVoidStatus(
        invoiceId: 123,
        dioOverride: dioReqVo,
      );
      expect(checkRes['checked'], isTrue);
      expect(checkRes['void_recorded'], isTrue);
      expect(checkRes['status'], 'REQ VO');
    });

    test('getInvoicesResult & getPendingOrdersResult membedakan error jaringan dari kosong', () async {
      final dioErr = _mockDio((opts) async => throw DioException(
            requestOptions: opts,
            type: DioExceptionType.connectionError,
          ));
      final invErr = await OrderService.getInvoicesResult(
        dateFrom: '2026-12-01',
        dateTo: '2026-12-30',
        dioOverride: dioErr,
      );
      expect(invErr.success, isFalse);

      final pendErr = await PendingOrderService.getPendingOrdersResult(
        storeId: 62,
        dioOverride: dioErr,
      );
      expect(pendErr.success, isFalse);
    });

    test('MasterSyncService menolak nilai negatif pada tax/promo/kemasan/member & scope per org', () async {
      final basePage1 = {
        'success': true,
        'snapshot_hash': 'hash-valid-12345',
        'store': {
          'store_id': 62,
          'organisasi_id': 76,
          'nama': 'Tebet',
          'tax': -5,
        },
        'channels': [
          {'dim_salestipe_id': 1, 'nama': 'Walk-In'},
        ],
        'cara_bayar': [
          {'dim_carabayar_id': 1, 'nama': 'CASH', 'is_cash': 1},
        ],
        'products': [
          {'dim_produk_id': 1, 'kode': 'P1', 'nama': 'Item', 'hpj': 10000},
        ],
      };

      expect(
        MasterSyncService.validateSnapshotPage1(
          page1: basePage1,
          expectedStoreId: 62,
          expectedOrganisasiId: 76,
        ),
        isNotNull,
      );

      // Uji scope organisasi pada getLastSnapshotAt / getLocalStoreConfig
      final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      await LocalDatabase.createLatestSchema(db);
      LocalDatabase.instance.setTestDatabase(db);
      try {
        await db.insert('local_store_config', {
          'store_id': 62,
          'organisasi_id': 76,
          'kode': 'TBT',
          'nama': 'Tebet',
          'synced_at': DateTime.now().millisecondsSinceEpoch,
        });
        expect(await MasterSyncService.getLastSnapshotAt(62, organisasiId: 76), isNotNull);
        expect(await MasterSyncService.getLastSnapshotAt(62, organisasiId: 99), isNull);
        expect(await MasterSyncService.getLocalStoreConfig(62, organisasiId: 99), isNull);
      } finally {
        await LocalDatabase.instance.closeAndResetForTesting();
      }
    });
  });
}
