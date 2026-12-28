import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_pos/screens/penjualan/penjualan_screen.dart';
import 'package:mobile_pos/services/order_service.dart';

class _StubAdapter implements HttpClientAdapter {
  final Future<ResponseBody> Function(RequestOptions options) handler;
  RequestOptions? lastRequest;

  _StubAdapter(this.handler);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    lastRequest = options;
    return handler(options);
  }

  @override
  void close({bool force = false}) {}
}

Map<String, String> _extractFormFields(RequestOptions options) {
  final map = <String, String>{};
  final data = options.data;
  if (data is FormData) {
    for (final entry in data.fields) {
      map[entry.key] = entry.value;
    }
  }
  return map;
}

void main() {
  group('F1-2 OrderService idempotency & ambiguous timeout handling', () {
    test('checkoutOrder sends client_tx_uuid and parses committed response',
        () async {
      final adapter = _StubAdapter((opts) async {
        final fields = _extractFormFields(opts);
        expect(fields['action'], 'prosesBayar');
        expect(fields['client_tx_uuid'], '11111111-2222-4333-8444-555555555555');
        return ResponseBody.fromString(
          jsonEncode({
            'success': true,
            'idempotent_replay': false,
            'invoice_id': 9001,
            'nomor_invoice': 'TBT261228.000001',
            'kembalian': 5000,
          }),
          200,
          headers: {
            Headers.contentTypeHeader: [Headers.jsonContentType],
          },
        );
      });
      final dio = Dio(BaseOptions(baseUrl: 'https://pos.aibipi.com/api'))
        ..httpClientAdapter = adapter;

      final res = await OrderService.checkoutOrder(
        number: 'TBT261228.000001',
        caraBayarId: 1,
        storeId: 62,
        organisasiId: 76,
        userId: 42,
        salesTipeId: 1,
        nominalBayar: 25000,
        deviceToken: 'dev-1',
        clientTxUuid: '11111111-2222-4333-8444-555555555555',
        dioOverride: dio,
      );

      expect(res['success'], true);
      expect(res['invoice_id'], 9001);
      expect(res['nomor_invoice'], 'TBT261228.000001');
    });

    test('checkoutOrder marks receiveTimeout as ambiguous_network_error=true',
        () async {
      final adapter = _StubAdapter((opts) async {
        throw DioException(
          requestOptions: opts,
          type: DioExceptionType.receiveTimeout,
          message: 'Receive timeout',
        );
      });
      final dio = Dio(BaseOptions(baseUrl: 'https://pos.aibipi.com/api'))
        ..httpClientAdapter = adapter;

      final res = await OrderService.checkoutOrder(
        number: 'TBT261228.000002',
        caraBayarId: 1,
        storeId: 62,
        organisasiId: 76,
        userId: 42,
        salesTipeId: 1,
        nominalBayar: 25000,
        deviceToken: 'dev-1',
        clientTxUuid: 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee',
        dioOverride: dio,
      );

      expect(res['success'], false);
      expect(res['ambiguous_network_error'], true);
      expect(res['client_tx_uuid'], 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee');
    });

    test('checkoutOrder marks HTTP 502 badResponse as ambiguous_network_error=true',
        () async {
      final adapter = _StubAdapter((opts) async {
        return ResponseBody.fromString('Bad Gateway', 502);
      });
      final dio = Dio(BaseOptions(baseUrl: 'https://pos.aibipi.com/api'))
        ..httpClientAdapter = adapter;

      final res = await OrderService.checkoutOrder(
        number: 'TBT261228.000003',
        caraBayarId: 1,
        storeId: 62,
        organisasiId: 76,
        userId: 42,
        salesTipeId: 1,
        nominalBayar: 25000,
        deviceToken: 'dev-1',
        clientTxUuid: 'aaaaaaaa-bbbb-4ccc-8ddd-ffffffffffff',
        dioOverride: dio,
      );

      expect(res['success'], false);
      expect(res['ambiguous_network_error'], true);
    });

    test('checkoutOrder marks HTTP 400 validation error as NOT ambiguous',
        () async {
      final adapter = _StubAdapter((opts) async {
        return ResponseBody.fromString(
          jsonEncode({
            'success': false,
            'message': 'Nominal bayar tidak valid',
          }),
          400,
          headers: {
            Headers.contentTypeHeader: [Headers.jsonContentType],
          },
        );
      });
      final dio = Dio(BaseOptions(baseUrl: 'https://pos.aibipi.com/api'))
        ..httpClientAdapter = adapter;

      final res = await OrderService.checkoutOrder(
        number: 'TBT261228.000004',
        caraBayarId: 1,
        storeId: 62,
        organisasiId: 76,
        userId: 42,
        salesTipeId: 1,
        nominalBayar: 100,
        deviceToken: 'dev-1',
        clientTxUuid: 'aaaaaaaa-bbbb-4ccc-8ddd-123456789012',
        dioOverride: dio,
      );

      expect(res['success'], false);
      expect(res['ambiguous_network_error'], false);
      expect(res['message'], 'Nominal bayar tidak valid');
    });

    test('checkCheckoutStatus queries cekStatusCheckout by client_tx_uuid',
        () async {
      final adapter = _StubAdapter((opts) async {
        final fields = _extractFormFields(opts);
        expect(fields['action'], 'cekStatusCheckout');
        expect(fields['client_tx_uuid'], '11111111-2222-4333-8444-555555555555');
        expect(fields['organisasi_id'], '76');
        expect(fields['store_id'], '62');
        return ResponseBody.fromString(
          jsonEncode({
            'success': true,
            'found': true,
            'status': 'committed',
            'invoice_id': 9001,
            'nomor_invoice': 'TBT261228.000001',
            'kembalian': 5000,
          }),
          200,
          headers: {
            Headers.contentTypeHeader: [Headers.jsonContentType],
          },
        );
      });
      final dio = Dio(BaseOptions(baseUrl: 'https://pos.aibipi.com/api'))
        ..httpClientAdapter = adapter;

      final res = await OrderService.checkCheckoutStatus(
        clientTxUuid: '11111111-2222-4333-8444-555555555555',
        organisasiId: 76,
        storeId: 62,
        dioOverride: dio,
      );

      expect(res['success'], true);
      expect(res['found'], true);
      expect(res['status'], 'committed');
      expect(res['nomor_invoice'], 'TBT261228.000001');
    });

    test('checkCheckoutStatus returns network_error=true when offline',
        () async {
      final adapter = _StubAdapter((opts) async {
        throw DioException(
          requestOptions: opts,
          type: DioExceptionType.connectionError,
          message: 'No internet',
        );
      });
      final dio = Dio(BaseOptions(baseUrl: 'https://pos.aibipi.com/api'))
        ..httpClientAdapter = adapter;

      final res = await OrderService.checkCheckoutStatus(
        clientTxUuid: '11111111-2222-4333-8444-555555555555',
        organisasiId: 76,
        dioOverride: dio,
      );

      expect(res['success'], false);
      expect(res['network_error'], true);
    });
  });

  group('F1-6 voucher snapshot cleanup before checkout', () {
    test('clears active voucher when all cart items are free', () {
      expect(
        resolveCheckoutVoucherSnapshot(
          isRetur: false,
          activeVoucher: 'HEMAT20',
          hasPaidItem: false,
        ),
        '',
      );
    });

    test('clears active voucher on retur transactions', () {
      expect(
        resolveCheckoutVoucherSnapshot(
          isRetur: true,
          activeVoucher: 'HEMAT20',
          hasPaidItem: true,
        ),
        '',
      );
    });

    test('preserves active voucher when at least one paid item exists', () {
      expect(
        resolveCheckoutVoucherSnapshot(
          isRetur: false,
          activeVoucher: 'HEMAT20',
          hasPaidItem: true,
        ),
        'HEMAT20',
      );
    });
  });
}
