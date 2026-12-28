import 'dart:convert';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_pos/services/shift_service.dart';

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
  group('F2-8 ShiftService.cekShiftUser network error vs no-shift distinction',
      () {
    test('marks network error distinctly instead of pretending no shift exists',
        () async {
      final dio = Dio(BaseOptions(baseUrl: 'https://pos.aibipi.com/api'));
      dio.httpClientAdapter = _FnAdapter((options) async {
        throw DioException(
          requestOptions: options,
          type: DioExceptionType.connectionTimeout,
          message: 'timeout',
        );
      });

      final res = await ShiftService.cekShiftUser(userId: 42, dioOverride: dio);
      expect(ShiftService.isShiftUserCheckFailed(res), isTrue);
      expect(res['network_error'], isTrue);
      expect(res['success'], isFalse);
    });

    test('distinguishes legitimate no-shift response from network error',
        () async {
      final dio = Dio(BaseOptions(baseUrl: 'https://pos.aibipi.com/api'));
      dio.httpClientAdapter = _FnAdapter(
        (_) async => _jsonResp({'success': true, 'has_shift': false}),
      );

      final res = await ShiftService.cekShiftUser(userId: 42, dioOverride: dio);
      expect(ShiftService.isShiftUserCheckFailed(res), isFalse);
      expect(res['network_error'], isFalse);
      expect(res['success'], isTrue);
      expect(res['has_shift'], isFalse);
    });

    test('parses active shift cleanly when server returns has_shift=true',
        () async {
      final dio = Dio(BaseOptions(baseUrl: 'https://pos.aibipi.com/api'));
      dio.httpClientAdapter = _FnAdapter(
        (_) async => _jsonResp({
          'success': true,
          'has_shift': true,
          'shift_id': 701,
          'store_id': 62,
          'organisasi_id': 76,
          'store_nama': 'Outlet Utama',
          'is_fnb': 1,
        }),
      );

      final res = await ShiftService.cekShiftUser(userId: 42, dioOverride: dio);
      expect(ShiftService.isShiftUserCheckFailed(res), isFalse);
      expect(res['has_shift'], isTrue);
      expect(res['shift_id'], 701);
      expect(res['store_id'], 62);
    });

    test('tutupShiftDetailed surfaces server-authoritative totals', () async {
      final dio = Dio(BaseOptions(baseUrl: 'https://pos.aibipi.com/api'));
      dio.httpClientAdapter = _FnAdapter(
        (_) async => _jsonResp({
          'success': true,
          'shift_id': 701,
          'total_sales': 1250000,
          'jumlah_invoice': 18,
        }),
      );

      final res = await ShiftService.tutupShiftDetailed(
        shiftID: 701,
        storeID: 62,
        organisasiID: 76,
        totalSales: 0,
        jumlahInvoice: 0,
        dioOverride: dio,
      );
      expect(res.success, isTrue);
      expect(res.totalSales, 1250000.0);
      expect(res.jumlahInvoice, 18);
    });
  });
}
