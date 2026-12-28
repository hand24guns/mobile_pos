import 'dart:convert';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_pos/services/auth_service.dart';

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
  group('F2-6 AuthService login empty-token rejection & logout revoke', () {
    test('rejects login and does NOT save session when token is empty',
        () async {
      bool savedCalled = false;
      final dio = Dio(BaseOptions(baseUrl: 'https://pos.aibipi.com/api'));
      dio.httpClientAdapter = _FnAdapter((_) async => _jsonResp({
            'success': true,
            'user_id': 42,
            'nama': 'Kasir Uji',
            'username': 'kasir',
            'token': '   ',
            'outlets': [62],
            'menus': ['Penjualan'],
            'editable': ['Penjualan'],
          }));

      final res = await AuthService.login(
        'kasir',
        'Password123!',
        dioOverride: dio,
        deviceTokenOverride: 'dev-test',
        saveSessionOverride: ({
          required String token,
          required int userID,
          required String nama,
          required String username,
          required List<int> outlets,
          required List<String> menus,
          required List<String> editable,
        }) async {
          savedCalled = true;
        },
      );

      expect(res['success'], isFalse);
      expect(res['error_code'], 'TOKEN_MISSING');
      expect(savedCalled, isFalse);
    });

    test('calls server logout/revoke BEFORE clearing local session', () async {
      final events = <String>[];
      String? capturedAuthHeader;
      String? capturedAction;

      final dio = Dio(BaseOptions(baseUrl: 'https://pos.aibipi.com/api'));
      dio.httpClientAdapter = _FnAdapter((options) async {
        events.add('revoke_api');
        capturedAuthHeader = options.headers['Authorization']?.toString();
        final fd = options.data as FormData;
        capturedAction =
            fd.fields.firstWhere((e) => e.key == 'action').value;
        return _jsonResp({'success': true, 'revoked': true});
      });

      await AuthService.logout(
        dioOverride: dio,
        getTokenOverride: () async => 'secret-session-token',
        clearSessionOverride: () async {
          events.add('clear_session');
        },
      );

      expect(events, ['revoke_api', 'clear_session']);
      expect(capturedAuthHeader, 'Bearer secret-session-token');
      expect(capturedAction, 'logout');
    });

    test('still clears local session when server revoke fails (best-effort)',
        () async {
      bool cleared = false;
      final dio = Dio(BaseOptions(baseUrl: 'https://pos.aibipi.com/api'));
      dio.httpClientAdapter = _FnAdapter((options) async {
        throw DioException(
          requestOptions: options,
          type: DioExceptionType.connectionError,
          message: 'offline',
        );
      });

      await AuthService.logout(
        dioOverride: dio,
        getTokenOverride: () async => 'secret-session-token',
        clearSessionOverride: () async {
          cleared = true;
        },
      );

      expect(cleared, isTrue);
    });
  });
}
