import 'dart:convert';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:mobile_pos/local/local_database.dart';
import 'package:mobile_pos/local/sync_engine.dart';
import 'package:mobile_pos/services/api_service.dart';
import 'package:mobile_pos/services/cart_service.dart';
import 'package:mobile_pos/services/order_service.dart';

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
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  group('E3: 401 background sync does not kick cashier to Login', () {
    setUp(() async {
      SharedPreferences.setMockInitialValues({
        'token': 'valid-session-token-e3',
        'user_id': 42,
        'nama': 'Kasir E3',
        'username': 'kasir_e3',
      });
      SyncEngine.instance.resetForTesting();
    });

    testWidgets(
      'ApiService.getDio(autoLogoutOn401: false) keeps session and route on HTTP 401',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: ApiService.navigatorKey,
            home: const Scaffold(body: Text('KASIR_SCREEN_ACTIVE')),
          ),
        );

        final bgDio = ApiService.getDio(
          token: 'expired-token',
          autoLogoutOn401: false,
        );
        bgDio.httpClientAdapter = _StubAdapter((options) async {
          return _jsonResponse(
            {
              'success': false,
              'error_code': 'TOKEN_EXPIRED',
              'message': 'Token expired',
            },
            statusCode: 401,
          );
        });

        Object? caughtError;
        await tester.runAsync(() async {
          try {
            await bgDio.post(
              '/penjualan.php',
              data: {'action': 'syncOfflineBatch'},
            );
          } on DioException catch (e) {
            caughtError = e;
          }
        });
        await tester.pumpAndSettle();

        expect(caughtError, isA<DioException>());
        // Kasir tetap berada di layar aktif, TIDAK ditendang ke LoginScreen
        expect(find.text('KASIR_SCREEN_ACTIVE'), findsOneWidget);
        // Sesi lokal TIDAK dihapus oleh background 401
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getString('token'), 'valid-session-token-e3');
      },
    );

    test(
      'SyncEngine pauses on HTTP 401 with authRequired=true, preserves outbox, and resumes after reauth',
      () async {
        final db = await LocalDatabase.instance.ensureInitialized();
        expect(db, isNotNull);

        final nowMs = DateTime.now().millisecondsSinceEpoch;
        final testUuid = 'e3-uuid-$nowMs';
        final invId = await db!.insert('local_invoices', {
          'client_tx_uuid': testUuid,
          'base_url': ApiService.baseUrl,
          'store_id': 1,
          'organisasi_id': 76,
          'user_id': 42,
          'shift_id': 1,
          'device_token': 'dev-e3',
          'device_code': 'A',
          'printed_kode': 'TBT261229.A00001',
          'device_created_at': '2026-12-29 10:00:00',
          'device_created_at_ms': nowMs,
          'sync_status': 'pending',
          'payload_json': jsonEncode({
            'client_tx_uuid': testUuid,
            'printed_kode': 'TBT261229.A00001',
            'store_id': 1,
            'organisasi_id': 76,
          }),
          'created_at': nowMs,
          'updated_at': nowMs,
        });
        await db.insert('local_sync_queue', {
          'local_invoice_id': invId,
          'client_tx_uuid': testUuid,
          'base_url': ApiService.baseUrl,
          'store_id': 1,
          'status': 'pending',
          'retry_count': 0,
          'created_at': nowMs,
          'updated_at': nowMs,
        });

        try {
          // 1) Simulasi 401 saat sync background
          final dio401 = ApiService.getDio(
            token: 'expired-tok',
            autoLogoutOn401: false,
          );
          dio401.httpClientAdapter = _StubAdapter((_) async {
            return _jsonResponse(
              {
                'success': false,
                'error_code': 'TOKEN_EXPIRED',
                'message': 'Sesi berakhir',
              },
              statusCode: 401,
            );
          });

          final summaryAfter401 =
              await SyncEngine.instance.syncNow(dioOverride: dio401);
          expect(summaryAfter401.authRequired, isTrue);

          // Pastikan baris outbox tetap utuh berstatus pending (tidak hilang / macet syncing)
          final qRows = await db.query(
            'local_sync_queue',
            where: 'local_invoice_id = ?',
            whereArgs: [invId],
          );
          expect(qRows.length, 1);
          expect(qRows.first['status'], 'pending');

          // 2) Simulasi login ulang -> onReauthenticated -> sync sukses
          await SyncEngine.instance.onReauthenticated(triggerSyncAfter: false);
          expect(SyncEngine.instance.authRequired, isFalse);

          final dioOk = ApiService.getDio(
            token: 'fresh-tok',
            autoLogoutOn401: false,
          );
          dioOk.httpClientAdapter = _StubAdapter((_) async {
            return _jsonResponse({
              'success': true,
              'results': [
                {
                  'client_tx_uuid': testUuid,
                  'success': true,
                  'status': 'synced',
                  'invoice_id': 9876,
                  'final_kode': 'TBT261229.A00001',
                },
              ],
            });
          });

          final summaryAfterOk =
              await SyncEngine.instance.syncNow(dioOverride: dioOk);
          expect(summaryAfterOk.authRequired, isFalse);

          final qRowsDone = await db.query(
            'local_sync_queue',
            where: 'local_invoice_id = ?',
            whereArgs: [invId],
          );
          expect(qRowsDone.first['status'], 'synced');
        } finally {
          await db.delete('local_sync_queue',
              where: 'local_invoice_id = ?', whereArgs: [invId]);
          await db.delete('local_invoices',
              where: 'local_id = ?', whereArgs: [invId]);
        }
      },
    );
  });

  group('D1 + D2 + A3: Partial retur & over-48h approval service contracts', () {
    test('CartService.checkReturn sends approval fields and parses requires_approval',
        () async {
      final capturedFields = <String, String>{};
      final dio = ApiService.getDio(token: 'tok', autoLogoutOn401: false);
      dio.httpClientAdapter = _StubAdapter((options) async {
        final fd = options.data as FormData;
        for (final f in fd.fields) {
          capturedFields[f.key] = f.value;
        }
        return _jsonResponse({
          'success': false,
          'error_code': 'RETUR_OVER_48H_APPROVAL_REQUIRED',
          'requires_approval': true,
          'can_self_approve': false,
          'hours_elapsed': 60.5,
          'message': 'Transaksi lebih dari 2x24 jam, butuh persetujuan atasan.',
        });
      });

      final res = await CartService.checkReturn(
        nomorInvoice: 'INV-001',
        storeId: 10,
        organisasiId: 76,
        approverUsername: 'spv_outlet',
        approverPassword: 'secret',
        approvalReason: 'Kemasan rusak',
        dioOverride: dio,
      );

      expect(capturedFields['action'], 'cekRetur');
      expect(capturedFields['approver_username'], 'spv_outlet');
      expect(capturedFields['approval_reason'], 'Kemasan rusak');
      expect(res['requires_approval'], isTrue);
      expect(res['hours_elapsed'], 60.5);
    });

    test('CartService.loadReturn sends retur_items JSON & parses HTTP 400 error message',
        () async {
      final capturedFields = <String, String>{};
      final dio = ApiService.getDio(token: 'tok', autoLogoutOn401: false);
      dio.httpClientAdapter = _StubAdapter((options) async {
        final fd = options.data as FormData;
        for (final f in fd.fields) {
          capturedFields[f.key] = f.value;
        }
        return _jsonResponse(
          {
            'success': false,
            'message': 'Qty retur melebihi sisa yang dapat diretur (2)',
          },
          statusCode: 400,
        );
      });

      final res = await CartService.loadReturn(
        nomorInvoice: 'INV-001',
        number: 'RTR-001',
        organisasiId: 76,
        storeId: 10,
        deviceToken: 'dev-1',
        salesTipeId: 1,
        returItems: [
          {'dim_produk_id': 11, 'qty': 3, 'packages_notes': '', 'is_free': 0},
        ],
        dioOverride: dio,
      );

      expect(capturedFields['action'], 'loadRetur');
      expect(jsonDecode(capturedFields['retur_items']!), isA<List>());
      expect(res['success'], isFalse);
      expect(res['message'], contains('melebihi sisa'));
    });

    test('CartService.updateQty sends negative qty & retur_source for partial retur',
        () async {
      final capturedFields = <String, String>{};
      final dio = ApiService.getDio(token: 'tok', autoLogoutOn401: false);
      dio.httpClientAdapter = _StubAdapter((options) async {
        final fd = options.data as FormData;
        for (final f in fd.fields) {
          capturedFields[f.key] = f.value;
        }
        return _jsonResponse({'success': true});
      });

      final res = await CartService.updateQty(
        itemId: 55,
        qty: -2,
        number: 'RTR-001',
        deviceToken: 'dev-1',
        organisasiId: 76,
        storeId: 10,
        salesTipeId: 1,
        returSource: 'INV-001',
        dioOverride: dio,
      );

      expect(res['success'], isTrue);
      expect(capturedFields['qty'], '-2');
      expect(capturedFields['retur_source'], 'INV-001');
    });

    test('OrderService.checkoutOrder forwards D2 approval fields when set',
        () async {
      final capturedFields = <String, String>{};
      final dio = ApiService.getDio(token: 'tok', autoLogoutOn401: false);
      dio.httpClientAdapter = _StubAdapter((options) async {
        final fd = options.data as FormData;
        for (final f in fd.fields) {
          capturedFields[f.key] = f.value;
        }
        return _jsonResponse({
          'success': true,
          'nomor_invoice': 'RTR-001',
          'total': -20000,
        });
      });

      final res = await OrderService.checkoutOrder(
        number: 'RTR-001',
        caraBayarId: 1,
        storeId: 10,
        organisasiId: 76,
        userId: 42,
        salesTipeId: 1,
        returSource: 'INV-001',
        nominalBayar: -20000,
        deviceToken: 'dev-1',
        returApproveOver48h: true,
        returApproverUsername: 'admin_toko',
        returApproverPassword: 'pw',
        returApprovalReason: 'Disetujui SPV hari ke-3',
        dioOverride: dio,
      );

      expect(res['success'], isTrue);
      expect(capturedFields['retur_source'], 'INV-001');
      expect(capturedFields['approve_over_48h'], '1');
      expect(capturedFields['approver_username'], 'admin_toko');
      expect(capturedFields['approval_reason'], 'Disetujui SPV hari ke-3');
    });
  });
}
