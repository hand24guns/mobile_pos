import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_pos/local/clock_service.dart';
import 'package:mobile_pos/local/local_cart_repository.dart';
import 'package:mobile_pos/local/local_checkout_repository.dart';
import 'package:mobile_pos/local/local_database.dart';
import 'package:mobile_pos/local/engines/local_discount_engine.dart';
import 'package:mobile_pos/models/cart_item.dart';
import 'package:mobile_pos/screens/penjualan/penjualan_screen.dart';
import 'package:mobile_pos/services/api_service.dart';
import 'package:mobile_pos/services/connectivity_service.dart';
import 'package:mobile_pos/services/sync_engine.dart';
import 'package:mobile_pos/utils/printer_helper.dart';
import 'package:mobile_pos/widgets/send_invoice_email_dialog.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

typedef _MockHttpHandler = Future<ResponseBody> Function(
  RequestOptions options,
  Map<String, String> fields,
);

class _FakeAdapter implements HttpClientAdapter {
  final _MockHttpHandler handler;

  _FakeAdapter(this.handler);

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

Dio _buildMockDio(_MockHttpHandler handler) {
  final dio = Dio(BaseOptions(baseUrl: 'https://test.aibipi.local/api'));
  dio.httpClientAdapter = _FakeAdapter(handler);
  return dio;
}

ResponseBody _jsonBody(Map<String, dynamic> body, {int statusCode = 200}) {
  return ResponseBody.fromString(
    jsonEncode(body),
    statusCode,
    headers: {
      Headers.contentTypeHeader: ['application/json'],
    },
  );
}

String _decodeAscii(List<int> bytes) {
  final sb = StringBuffer();
  for (final b in bytes) {
    if (b == 0x0A) {
      sb.write('\n');
    } else if (b >= 0x20 && b <= 0x7E) {
      sb.writeCharCode(b);
    }
  }
  return sb.toString();
}

void main() {
  sqfliteFfiInit();
  TestWidgetsFlutterBinding.ensureInitialized();

  const baseUrl = 'https://test.aibipi.local/api';
  final fixedNow = DateTime.utc(2026, 12, 14, 5, 30, 0); // 12:30 WIB

  late Database db;

  Future<void> seedStoreAndCatalog({
    int storeWa = 1,
    String memberEmail = 'andi@example.com',
    String scopedBaseUrl = baseUrl,
  }) async {
    final nowMs = DateTime.now().millisecondsSinceEpoch;

    await db.insert('local_device_config', {
      'base_url': scopedBaseUrl,
      'store_id': 5,
      'organisasi_id': 2,
      'device_id': 1,
      'device_token': 'dev-token-aaa',
      'android_id': 'a1b2c3d4e5f60718',
      'device_code': 'A',
      'device_name': 'Samsung SM-T225',
      'store_kode': 'TBT',
      'offline_first_enabled': 1,
      'is_active': 1,
      'reclaimed': 0,
      'last_registered_at': nowMs,
      'last_snapshot_at': nowMs,
    });

    await db.insert('local_store_config', {
      'store_id': 5,
      'organisasi_id': 2,
      'kode': 'TBT',
      'nama': 'Outlet Tebet',
      'alamat': 'Jl. Tebet Raya No. 1',
      'telp': '021-8888999',
      'npwp': '01.234.567.8-901.000',
      'invoice_note': 'Terima kasih telah berbelanja',
      'tax': 11,
      'wa': storeWa,
      'wa_disconnected': 0,
      'is_point': 1,
      'loyalty_config_json': jsonEncode({
        'is_active': true,
        'can_earn': true,
        'can_redeem': true,
        'earn_nominal_per_point': 10000,
        'redeem_value_per_point': 100,
        'allow_redeem_with_promo': 0,
        'allow_redeem_with_voucher': 0,
        'allow_redeem_with_member_disc': 1,
      }),
      'synced_at': nowMs,
    });

    await db.insert('local_products', {
      'store_id': 5,
      'dim_produk_id': 101,
      'kode': 'BRW-01',
      'nama': 'Brownies Classic',
      'dim_jnsproduk_id': 10,
      'image': 'brownies.webp',
      'is_package': 0,
      'is_gift': 1,
      'hpj': 50000,
    });
    await db.insert('local_product_prices', {
      'store_id': 5,
      'dim_produk_id': 101,
      'dim_salestipe_id': 1,
      'harga': 50000.0,
    });

    await db.insert('local_kemasan_options', {
      'store_id': 5,
      'kemasan_produk_id': 901,
      'kode': 'BOX-M',
      'nama': 'Box Medium',
      'isactive': 1,
      'stok': 50,
    });
    await db.insert('local_kemasan_mapping', {
      'store_id': 5,
      'dim_produk_id': 101,
      'kemasan_produk_id': 901,
      'qty': 0.5,
    });

    await db.insert('local_members', {
      'organisasi_id': 2,
      'dim_bp_id': 77,
      'kode': '081234567890',
      'nama': 'Andi Member',
      'telp': '081234567890',
      'email': memberEmail,
      'diskon_grupbp': 0.0,
      'active_point': 120,
    });
  }

  Future<void> addSampleCart({
    bool withMember = true,
    String memberEmail = 'andi@example.com',
    int qty = 2,
  }) async {
    await LocalCartRepository.addItem(
      storeId: 5,
      organisasiId: 2,
      sku: 'BRW-01',
      salesTipeId: 1,
      nowOverride: fixedNow,
      dbOverride: db,
    );
    if (qty > 1) {
      final snap = await LocalCartRepository.getCartSnapshot(
        storeId: 5,
        organisasiId: 2,
        dbOverride: db,
      );
      await LocalCartRepository.updateQty(
        storeId: 5,
        organisasiId: 2,
        itemId: snap.items.first.id,
        qty: qty,
        nowOverride: fixedNow,
        dbOverride: db,
      );
    }
    if (withMember) {
      await LocalCartRepository.setMember(
        storeId: 5,
        organisasiId: 2,
        salesTipeId: 1,
        memberId: 77,
        memberNama: 'Andi Member',
        memberTelp: '081234567890',
        memberEmail: memberEmail,
        diskonGrupBp: 0.0,
        activePoint: 120,
        nowOverride: fixedNow,
        dbOverride: db,
      );
    }
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = await databaseFactoryFfiNoIsolate.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: LocalDatabase.schemaVersion,
        onConfigure: LocalDatabase.configureDatabase,
        onCreate: (database, version) => LocalDatabase.createSchemaV1(database),
      ),
    );
    LocalDatabase.instance.setTestDatabase(db);
    ClockService.instance.resetForTesting();
    ConnectivityService.instance.setOnlineForTesting(true);
    await SyncEngine.instance.resetForTesting();
  });

  tearDown(() async {
    PrinterHelper.debugWriteBytes = null;
    await SyncEngine.instance.resetForTesting();
    ClockService.instance.resetForTesting();
    await LocalDatabase.instance.closeAndResetForTesting();
  });

  group('LocalCheckoutRepository — Jalur A (Standard Offline Checkout)', () {
    test(
        'commits invoice, items, kemasan, sync_queue, auto WA/Email, and clears cart in 1 ACID tx',
        () async {
      await seedStoreAndCatalog(storeWa: 1);
      await addSampleCart(withMember: true, qty: 2);

      // Override box menjadi manual: 3x Box Medium
      await LocalCartRepository.saveKemasanOverride(
        storeId: 5,
        items: const [
          {'id': 901, 'qty': 3},
        ],
        dbOverride: db,
      );

      final res = await LocalCheckoutRepository.commitStandardOfflineCheckout(
        storeId: 5,
        organisasiId: 2,
        userId: 11,
        shiftId: 99,
        salesTipeId: 1,
        salesTipeNama: 'Walk In',
        caraBayarId: 1,
        caraBayarNama: 'Cash',
        isCash: true,
        nominalBayar: 150000,
        ongkir: 10000,
        keterangan: 'Bungkus rapi',
        deviceToken: 'dev-token-aaa',
        baseUrlOverride: baseUrl,
        effectiveNowOverride: fixedNow,
        clientTxUuidOverride: 'uuid-tx-001',
        dbOverride: db,
      );

      expect(res.success, isTrue);
      expect(res.printedKode, 'TBT261214.A00001');
      expect(res.isSynced, isFalse);
      expect(res.gross, 100000);
      expect(res.ongkir, 10000);
      expect(res.grandTotal, 110000);
      expect(res.kembalian, 40000);

      // Estimasi loyalty offline (100.000 / 10.000 = 10 poin)
      expect(res.loyaltySnapshot, isNotNull);
      expect(res.loyaltySnapshot!['is_estimated'], isTrue);
      expect(res.loyaltySnapshot!['point_earned'], 10);
      expect(res.loyaltySnapshot!['active_points'], 130);
      expect(
        res.loyaltySnapshot!['status_note'],
        'Estimasi poin (diproses saat sync)',
      );

      // Verifikasi seluruh tabel tersimpan & cart bersih
      final invRows = await db.query('local_invoices');
      expect(invRows, hasLength(1));
      expect(invRows.first['sync_status'], 'pending');
      expect(invRows.first['kemasan_sumber'], 'manual');
      expect(invRows.first['device_created_at'], '2026-12-14 12:30:00');

      final payload =
          jsonDecode(invRows.first['payload_json'] as String) as Map<String, dynamic>;
      expect(payload['strict_mode'], 0);
      expect(payload['kode'], 'TBT261214.A00001');
      expect(payload['kemasan_sumber'], 'manual');
      expect(payload['kemasan'], [
        {'kemasan_produk_id': 901, 'qty': 3},
      ]);
      expect((payload['items'] as List).single['dim_produk_id'], 101);

      expect(await db.query('local_invoice_items'), hasLength(1));
      expect(await db.query('local_invoice_kemasan'), hasLength(1));
      expect(await db.query('local_sync_queue'), hasLength(1));

      // Auto WA & Auto Email masuk local_notification_queue
      final notifRows =
          await db.query('local_notification_queue', orderBy: 'id ASC');
      expect(notifRows, hasLength(2));
      expect(notifRows[0]['channel'], 'wa');
      expect(notifRows[0]['status'], 'queued');
      expect(notifRows[1]['channel'], 'email');
      expect(notifRows[1]['recipient'], 'andi@example.com');

      // Keranjang kosong
      expect(await db.query('local_cart_items'), isEmpty);
      expect(await db.query('local_cart_meta'), isEmpty);
      expect(await db.query('local_cart_kemasan'), isEmpty);
    });

    test('skips auto WA when store.wa == 0 and skips auto email when empty',
        () async {
      await seedStoreAndCatalog(storeWa: 0, memberEmail: '');
      await addSampleCart(withMember: true, memberEmail: '', qty: 1);

      final res = await LocalCheckoutRepository.commitStandardOfflineCheckout(
        storeId: 5,
        organisasiId: 2,
        userId: 11,
        shiftId: 99,
        salesTipeId: 1,
        salesTipeNama: 'Walk In',
        caraBayarId: 2,
        caraBayarNama: 'QRIS',
        isCash: false,
        nominalBayar: 50000,
        ongkir: 0,
        keterangan: '',
        deviceToken: 'dev-token-aaa',
        baseUrlOverride: baseUrl,
        effectiveNowOverride: fixedNow,
        dbOverride: db,
      );

      expect(res.success, isTrue);
      expect(res.kembalian, 0);
      expect(await db.query('local_notification_queue'), isEmpty);
    });
  });

  group('LocalCheckoutRepository — Jalur B (Strict Online Checkout)', () {
    test(
        'prepareStrictOnlineCheckout preserves cart until commitStrictOnlineSuccess and supports -R1 rename',
        () async {
      await seedStoreAndCatalog(storeWa: 1);
      await addSampleCart(withMember: true, qty: 2);

      // Terapkan voucher lokal untuk preview
      await LocalCartRepository.applyValidatedVoucher(
        storeId: 5,
        organisasiId: 2,
        salesTipeId: 1,
        voucher: const LocalVoucherMeta(
          kode: 'HEMAT10',
          discountType: 'percentage',
          discountValue: 10,
        ),
        nowOverride: fixedNow,
        dbOverride: db,
      );

      final prepared =
          await LocalCheckoutRepository.prepareStrictOnlineCheckout(
        storeId: 5,
        organisasiId: 2,
        userId: 11,
        shiftId: 99,
        salesTipeId: 1,
        salesTipeNama: 'Walk In',
        caraBayarId: 1,
        caraBayarNama: 'Cash',
        isCash: true,
        nominalBayar: 100000,
        ongkir: 0,
        keterangan: '',
        deviceToken: 'dev-token-aaa',
        voucherKode: 'HEMAT10',
        redeemPoints: 0,
        baseUrlOverride: baseUrl,
        effectiveNowOverride: fixedNow,
        clientTxUuidOverride: 'uuid-strict-001',
        dbOverride: db,
      );

      expect(prepared, isNotNull);
      expect(prepared!.printedKode, 'TBT261214.A00001');
      expect(prepared.clientTxUuid, 'uuid-strict-001');
      expect(prepared.payload['strict_mode'], 1);
      expect(prepared.payload['voucher'], 'HEMAT10');

      // Cart BELUM dihapus sebelum ACK server (aman untuk retry / lepas voucher)
      expect(await db.query('local_cart_items'), hasLength(1));

      final committed = await LocalCheckoutRepository.commitStrictOnlineSuccess(
        prepared: prepared,
        serverResponse: {
          'success': true,
          'status': 'synced_with_warning',
          'invoice_id': 5001,
          'final_kode': 'TBT261214.A00001-R1',
          'warnings': [
            {'code': 'DUPLICATE_CODE_RENAMED', 'message': 'Renamed'},
          ],
          'gross': 100000,
          'diskon': 10000,
          'total': 90000,
          'bayar': 100000,
          'kembalian': 10000,
          'loyalty': {
            'is_active': true,
            'is_retur': false,
            'point_earned': 9,
            'point_redeemed': 0,
            'point_discount': 0,
            'active_points': 129,
          },
        },
        dbOverride: db,
      );

      expect(committed.success, isTrue);
      expect(committed.isSynced, isTrue);
      expect(committed.displayKode, 'TBT261214.A00001-R1');
      expect(committed.serverInvoiceId, 5001);

      // Tidak masuk local_sync_queue (sudah synced), tapi auto WA & Email tetap masuk antrean
      expect(await db.query('local_sync_queue'), isEmpty);
      expect(await db.query('local_notification_queue'), hasLength(2));
      expect(await db.query('local_cart_items'), isEmpty);

      // Saldo member lokal ter-update sesuai respons server
      final memberRow = (await db.query(
        'local_members',
        where: 'dim_bp_id = 77',
      ))
          .single;
      expect(memberRow['active_point'], 129);
    });
  });

  group('SyncEngine — FIFO, Dependency Chain, -R1 Propagation & Resilience', () {
    test(
        'syncs FIFO, propagates -R1 rename to kirimWA, kirimEmail & trackPrint, and updates member points',
        () async {
      await seedStoreAndCatalog(storeWa: 1);

      // Buat 2 transaksi offline berurutan
      await addSampleCart(withMember: true, qty: 1);
      final tx1 = await LocalCheckoutRepository.commitStandardOfflineCheckout(
        storeId: 5,
        organisasiId: 2,
        userId: 11,
        shiftId: 99,
        salesTipeId: 1,
        salesTipeNama: 'Walk In',
        caraBayarId: 1,
        caraBayarNama: 'Cash',
        isCash: true,
        nominalBayar: 50000,
        ongkir: 0,
        keterangan: '',
        deviceToken: 'dev-token-aaa',
        baseUrlOverride: baseUrl,
        effectiveNowOverride: fixedNow,
        clientTxUuidOverride: 'uuid-fifo-1',
        dbOverride: db,
      );

      await LocalCheckoutRepository.enqueuePrintLog(
        localInvoiceId: tx1.localInvoiceId,
        clientTxUuid: tx1.clientTxUuid,
        storeId: 5,
        organisasiId: 2,
        userId: 11,
        printType: 'customer',
        printedAt: '2026-12-14 12:30:05',
        baseUrlOverride: baseUrl,
        dbOverride: db,
      );

      await addSampleCart(withMember: false, qty: 1);
      final tx2 = await LocalCheckoutRepository.commitStandardOfflineCheckout(
        storeId: 5,
        organisasiId: 2,
        userId: 11,
        shiftId: 99,
        salesTipeId: 1,
        salesTipeNama: 'Walk In',
        caraBayarId: 1,
        caraBayarNama: 'Cash',
        isCash: true,
        nominalBayar: 50000,
        ongkir: 0,
        keterangan: '',
        deviceToken: 'dev-token-aaa',
        baseUrlOverride: baseUrl,
        effectiveNowOverride: fixedNow,
        clientTxUuidOverride: 'uuid-fifo-2',
        dbOverride: db,
      );

      final callLog = <Map<String, String>>[];
      List<String> batchUuids = [];

      final dio = _buildMockDio((options, fields) async {
        final action = fields['action'] ?? '';
        callLog.add({'action': action, ...fields});

        if (action == 'syncOfflineBatch') {
          final list = jsonDecode(fields['transactions']!) as List;
          batchUuids = list
              .map((e) => (e as Map)['client_tx_uuid'].toString())
              .toList();
          return _jsonBody({
            'success': true,
            'server_time_ms': fixedNow.millisecondsSinceEpoch,
            'results': [
              {
                'success': true,
                'status': 'synced_with_warning',
                'client_tx_uuid': 'uuid-fifo-1',
                'invoice_id': 9001,
                'printed_kode': tx1.printedKode,
                'final_kode': '${tx1.printedKode}-R1',
                'warnings': [
                  {
                    'code': 'DUPLICATE_CODE_RENAMED',
                    'message': 'Renamed to -R1',
                  },
                ],
                'loyalty': {
                  'is_active': true,
                  'point_earned': 5,
                  'active_points': 125,
                },
              },
              {
                'success': true,
                'status': 'already_synced',
                'client_tx_uuid': 'uuid-fifo-2',
                'invoice_id': 9002,
                'printed_kode': tx2.printedKode,
                'final_kode': tx2.printedKode,
                'warnings': [],
              },
            ],
          });
        }
        if (action == 'kirimWA' || action == 'kirimEmail') {
          return _jsonBody({'success': true});
        }
        if (action == 'trackPrint') {
          return _jsonBody({'success': true, 'count': 1});
        }
        return _jsonBody({'success': false, 'message': 'unexpected'});
      });

      final summary = await SyncEngine.instance.syncNow(
        dioOverride: dio,
        tokenOverride: 'valid-token',
        isOnlineOverride: true,
        baseUrlOverride: baseUrl,
        dbOverride: db,
      );

      // Verifikasi urutan FIFO
      expect(batchUuids, ['uuid-fifo-1', 'uuid-fifo-2']);

      expect(summary.invoicesSynced, 1); // tx2 (already_synced -> synced)
      expect(summary.invoicesWithWarning, 1); // tx1 (-R1 warning)
      expect(summary.notificationsSent, 2); // WA + Email
      expect(summary.printsSent, 1); // trackPrint

      // Verifikasi urutan dependency chain: batch dulu, baru WA/Email, lalu trackPrint
      expect(
        callLog.map((e) => e['action']).toList(),
        ['syncOfflineBatch', 'kirimWA', 'kirimEmail', 'trackPrint'],
      );

      // Seluruh side-effect WA, Email, dan trackPrint memakai `-R1`
      final expectedRenamed = '${tx1.printedKode}-R1';
      expect(callLog[1]['number'], expectedRenamed);
      expect(callLog[2]['number'], expectedRenamed);
      expect(callLog[2]['email'], 'andi@example.com');
      expect(callLog[3]['kode'], expectedRenamed);
      expect(callLog[3]['printed_at'], '2026-12-14 12:30:05');

      // Member active_point ter-update di SQLite
      final m = (await db.query('local_members', where: 'dim_bp_id = 77')).single;
      expect(m['active_point'], 125);
    });

    test('applies exponential backoff 5s -> 15s -> 30s -> 60s -> 300s', () async {
      expect(SyncEngine.backoffForRetry(1), const Duration(seconds: 5));
      expect(SyncEngine.backoffForRetry(2), const Duration(seconds: 15));
      expect(SyncEngine.backoffForRetry(3), const Duration(seconds: 30));
      expect(SyncEngine.backoffForRetry(4), const Duration(seconds: 60));
      expect(SyncEngine.backoffForRetry(5), const Duration(seconds: 300));
      expect(SyncEngine.backoffForRetry(9), const Duration(seconds: 300));

      await seedStoreAndCatalog(storeWa: 0);
      await addSampleCart(withMember: false, qty: 1);
      await LocalCheckoutRepository.commitStandardOfflineCheckout(
        storeId: 5,
        organisasiId: 2,
        userId: 11,
        shiftId: 99,
        salesTipeId: 1,
        salesTipeNama: 'Walk In',
        caraBayarId: 1,
        caraBayarNama: 'Cash',
        isCash: true,
        nominalBayar: 50000,
        ongkir: 0,
        keterangan: '',
        deviceToken: 'dev-token-aaa',
        baseUrlOverride: baseUrl,
        effectiveNowOverride: fixedNow,
        dbOverride: db,
      );

      int attempts = 0;
      final failingDio = _buildMockDio((options, fields) async {
        attempts++;
        throw DioException.connectionTimeout(
          timeout: const Duration(seconds: 10),
          requestOptions: options,
        );
      });

      const t0 = 1700000000000;
      final r1 = await SyncEngine.instance.syncNow(
        dioOverride: failingDio,
        tokenOverride: 'valid-token',
        isOnlineOverride: true,
        baseUrlOverride: baseUrl,
        nowMsOverride: t0,
        dbOverride: db,
      );
      expect(r1.invoicesFailedRetryable, 1);
      expect(attempts, 1);

      var qRow = (await db.query('local_sync_queue')).single;
      expect(qRow['status'], 'failed_retryable');
      expect(qRow['retry_count'], 1);
      expect(qRow['next_retry_at'], t0 + 5000);

      // 2 detik kemudian (< 5s), non-forced sync harus melewati item yang masih backoff
      await SyncEngine.instance.syncNow(
        dioOverride: failingDio,
        tokenOverride: 'valid-token',
        isOnlineOverride: true,
        baseUrlOverride: baseUrl,
        nowMsOverride: t0 + 2000,
        dbOverride: db,
      );
      expect(attempts, 1);

      // Setelah 5 detik berlalu, retry ke-2 -> backoff 15s
      await SyncEngine.instance.syncNow(
        dioOverride: failingDio,
        tokenOverride: 'valid-token',
        isOnlineOverride: true,
        baseUrlOverride: baseUrl,
        nowMsOverride: t0 + 5000,
        dbOverride: db,
      );
      expect(attempts, 2);
      qRow = (await db.query('local_sync_queue')).single;
      expect(qRow['retry_count'], 2);
      expect(qRow['next_retry_at'], t0 + 5000 + 15000);
    });

    test('recovers stuck syncing/sending rows on startup', () async {
      await seedStoreAndCatalog(storeWa: 1);
      await addSampleCart(withMember: true, qty: 1);
      final tx = await LocalCheckoutRepository.commitStandardOfflineCheckout(
        storeId: 5,
        organisasiId: 2,
        userId: 11,
        shiftId: 99,
        salesTipeId: 1,
        salesTipeNama: 'Walk In',
        caraBayarId: 1,
        caraBayarNama: 'Cash',
        isCash: true,
        nominalBayar: 50000,
        ongkir: 0,
        keterangan: '',
        deviceToken: 'dev-token-aaa',
        baseUrlOverride: baseUrl,
        effectiveNowOverride: fixedNow,
        dbOverride: db,
      );
      await LocalCheckoutRepository.enqueuePrintLog(
        localInvoiceId: tx.localInvoiceId,
        clientTxUuid: tx.clientTxUuid,
        storeId: 5,
        organisasiId: 2,
        userId: 11,
        baseUrlOverride: baseUrl,
        dbOverride: db,
      );

      // Simulasi crash di tengah request HTTP
      await db.update('local_sync_queue', {'status': 'syncing'});
      await db.update('local_invoices', {'sync_status': 'syncing'});
      await db.update('local_notification_queue', {'status': 'sending'});
      await db.update('local_print_queue', {'status': 'sending'});

      await SyncEngine.instance.recoverStuckInFlight(dbOverride: db);

      expect((await db.query('local_sync_queue')).single['status'], 'pending');
      expect(
        (await db.query('local_invoices')).single['sync_status'],
        'pending',
      );
      expect(
        (await db.query('local_notification_queue')).first['status'],
        'queued',
      );
      expect((await db.query('local_print_queue')).single['status'], 'queued');
    });

    test(
        'pauses with authRequired on TOKEN_EXPIRED / 401 without deleting SQLite, and resumes on notifyAuthRestored',
        () async {
      await seedStoreAndCatalog(storeWa: 0);
      await addSampleCart(withMember: false, qty: 1);
      await LocalCheckoutRepository.commitStandardOfflineCheckout(
        storeId: 5,
        organisasiId: 2,
        userId: 11,
        shiftId: 99,
        salesTipeId: 1,
        salesTipeNama: 'Walk In',
        caraBayarId: 1,
        caraBayarNama: 'Cash',
        isCash: true,
        nominalBayar: 50000,
        ongkir: 0,
        keterangan: '',
        deviceToken: 'dev-token-aaa',
        baseUrlOverride: baseUrl,
        effectiveNowOverride: fixedNow,
        clientTxUuidOverride: 'uuid-auth-1',
        dbOverride: db,
      );

      // Simulasi PHP middleware HTTP 200 dengan error_code TOKEN_EXPIRED
      final expiredDio = _buildMockDio((options, fields) async {
        return _jsonBody({
          'success': false,
          'error_code': 'TOKEN_EXPIRED',
          'message': 'Token expired, silahkan login ulang',
        });
      });

      final r1 = await SyncEngine.instance.syncNow(
        dioOverride: expiredDio,
        tokenOverride: 'old-token',
        isOnlineOverride: true,
        baseUrlOverride: baseUrl,
        dbOverride: db,
      );

      expect(r1.pausedForAuth, isTrue);
      expect(SyncEngine.instance.state.authRequired, isTrue);

      // SQLite UTUH & status kembali ke 'pending' dengan retry_count = 0
      final qRow = (await db.query('local_sync_queue')).single;
      expect(qRow['status'], 'pending');
      expect(qRow['retry_count'], 0);

      // Deteksi HTTP 401 juga dikenali
      expect(ApiService.isTokenExpiredResponse(null, statusCode: 401), isTrue);
      expect(
        ApiService.isTokenExpiredResponse(
          {'success': false, 'error_code': 'TOKEN_EXPIRED'},
          statusCode: 200,
        ),
        isTrue,
      );

      // Selama authRequired, sync non-forced di-pause
      int callsWhilePaused = 0;
      final okDio = _buildMockDio((options, fields) async {
        callsWhilePaused++;
        return _jsonBody({
          'success': true,
          'results': [
            {
              'success': true,
              'status': 'synced',
              'client_tx_uuid': 'uuid-auth-1',
              'invoice_id': 7001,
              'final_kode': 'TBT261214.A00001',
              'warnings': [],
            },
          ],
        });
      });

      final rPaused = await SyncEngine.instance.syncNow(
        dioOverride: okDio,
        tokenOverride: 'old-token',
        isOnlineOverride: true,
        baseUrlOverride: baseUrl,
        dbOverride: db,
      );
      expect(rPaused.pausedForAuth, isTrue);
      expect(callsWhilePaused, 0);

      // Setelah re-login -> notifyAuthRestored -> sync berjalan normal
      SyncEngine.instance.notifyAuthRestored(triggerImmediateSync: false);
      expect(SyncEngine.instance.state.authRequired, isFalse);

      final rResumed = await SyncEngine.instance.syncNow(
        dioOverride: okDio,
        tokenOverride: 'new-token',
        isOnlineOverride: true,
        baseUrlOverride: baseUrl,
        dbOverride: db,
      );
      expect(rResumed.invoicesSynced, 1);
      expect(callsWhilePaused, 1);
    });

    test('drains pending outbox even after offline_first_enabled kill-switch is turned off',
        () async {
      await seedStoreAndCatalog(storeWa: 0);
      await addSampleCart(withMember: false, qty: 1);
      await LocalCheckoutRepository.commitStandardOfflineCheckout(
        storeId: 5,
        organisasiId: 2,
        userId: 11,
        shiftId: 99,
        salesTipeId: 1,
        salesTipeNama: 'Walk In',
        caraBayarId: 1,
        caraBayarNama: 'Cash',
        isCash: true,
        nominalBayar: 50000,
        ongkir: 0,
        keterangan: '',
        deviceToken: 'dev-token-aaa',
        baseUrlOverride: baseUrl,
        effectiveNowOverride: fixedNow,
        clientTxUuidOverride: 'uuid-killswitch-1',
        dbOverride: db,
      );

      // Aktifkan kill-switch: offline_first_enabled = 0
      await db.update(
        'local_device_config',
        {'offline_first_enabled': 0},
        where: 'store_id = 5',
      );

      final dio = _buildMockDio((options, fields) async {
        return _jsonBody({
          'success': true,
          'results': [
            {
              'success': true,
              'status': 'synced',
              'client_tx_uuid': 'uuid-killswitch-1',
              'invoice_id': 8001,
              'final_kode': 'TBT261214.A00001',
              'warnings': [],
            },
          ],
        });
      });

      final res = await SyncEngine.instance.syncNow(
        dioOverride: dio,
        tokenOverride: 'valid-token',
        isOnlineOverride: true,
        baseUrlOverride: baseUrl,
        dbOverride: db,
      );

      expect(res.invoicesSynced, 1);
      expect((await db.query('local_sync_queue')).single['status'], 'synced');
    });

    test('enforces single-flight mutex on concurrent syncNow calls', () async {
      await seedStoreAndCatalog(storeWa: 0);
      await addSampleCart(withMember: false, qty: 1);
      await LocalCheckoutRepository.commitStandardOfflineCheckout(
        storeId: 5,
        organisasiId: 2,
        userId: 11,
        shiftId: 99,
        salesTipeId: 1,
        salesTipeNama: 'Walk In',
        caraBayarId: 1,
        caraBayarNama: 'Cash',
        isCash: true,
        nominalBayar: 50000,
        ongkir: 0,
        keterangan: '',
        deviceToken: 'dev-token-aaa',
        baseUrlOverride: baseUrl,
        effectiveNowOverride: fixedNow,
        clientTxUuidOverride: 'uuid-mutex-1',
        dbOverride: db,
      );

      int httpCount = 0;
      final dio = _buildMockDio((options, fields) async {
        httpCount++;
        await Future<void>.delayed(const Duration(milliseconds: 50));
        return _jsonBody({
          'success': true,
          'results': [
            {
              'success': true,
              'status': 'synced',
              'client_tx_uuid': 'uuid-mutex-1',
              'invoice_id': 8100,
              'final_kode': 'TBT261214.A00001',
              'warnings': [],
            },
          ],
        });
      });

      final results = await Future.wait([
        SyncEngine.instance.syncNow(
          dioOverride: dio,
          tokenOverride: 'valid-token',
          isOnlineOverride: true,
          baseUrlOverride: baseUrl,
          dbOverride: db,
        ),
        SyncEngine.instance.syncNow(
          dioOverride: dio,
          tokenOverride: 'valid-token',
          isOnlineOverride: true,
          baseUrlOverride: baseUrl,
          dbOverride: db,
        ),
      ]);

      expect(httpCount, 1);
      expect(results[0].invoicesSynced, 1);
      expect(results[1].invoicesSynced, 1);
    });

    test('marks permanent WA validation error as failed_permanent (no endless retry)',
        () async {
      await seedStoreAndCatalog(storeWa: 1, memberEmail: '');
      await addSampleCart(withMember: true, memberEmail: '', qty: 1);
      await LocalCheckoutRepository.commitStandardOfflineCheckout(
        storeId: 5,
        organisasiId: 2,
        userId: 11,
        shiftId: 99,
        salesTipeId: 1,
        salesTipeNama: 'Walk In',
        caraBayarId: 1,
        caraBayarNama: 'Cash',
        isCash: true,
        nominalBayar: 50000,
        ongkir: 0,
        keterangan: '',
        deviceToken: 'dev-token-aaa',
        baseUrlOverride: baseUrl,
        effectiveNowOverride: fixedNow,
        clientTxUuidOverride: 'uuid-perm-wa',
        dbOverride: db,
      );

      final dio = _buildMockDio((options, fields) async {
        if (fields['action'] == 'syncOfflineBatch') {
          return _jsonBody({
            'success': true,
            'results': [
              {
                'success': true,
                'status': 'synced',
                'client_tx_uuid': 'uuid-perm-wa',
                'invoice_id': 8200,
                'final_kode': 'TBT261214.A00001',
                'warnings': [],
              },
            ],
          });
        }
        return _jsonBody({'success': false, 'message': 'No WA ga valid'});
      });

      await SyncEngine.instance.syncNow(
        dioOverride: dio,
        tokenOverride: 'valid-token',
        isOnlineOverride: true,
        baseUrlOverride: baseUrl,
        dbOverride: db,
      );

      final nRow = (await db.query('local_notification_queue')).single;
      expect(nRow['status'], 'failed_permanent');
    });
  });

  group('Offline Print, Share Text & SendInvoiceEmailDialog Smart Queue', () {
    test('offline customer receipt prints estimated loyalty note; kitchen copy omits it',
        () async {
      final jobs = <List<int>>[];
      PrinterHelper.debugWriteBytes = (bytes) async {
        jobs.add(List<int>.from(bytes));
        return true;
      };

      final res = await executePostPaymentPrint(
        printCustomer: true,
        printKitchen: true,
        storeName: 'Outlet Tebet',
        storeAddress: 'Jl. Tebet Raya No. 1',
        invoiceNumber: 'TBT261214.A00001',
        tanggal: '2026-12-14 12:30',
        kasir: 'Budi',
        memberNama: 'Andi Member',
        items: [
          {
            'nama': 'Brownies Classic',
            'qty': 2,
            'hpj': 50000.0,
            'subtotal': 100000.0,
          },
        ],
        gross: 100000,
        diskon: 0,
        total: 100000,
        dpp: 90090,
        pajak: 9910,
        caraBayar: 'Cash',
        nominalBayar: 100000,
        kembalian: 0,
        storeTax: 11,
        showLoyalty: true,
        pointEarned: 10,
        activePoints: 130,
        loyaltyStatusNote: 'Estimasi poin (diproses saat sync)',
      );

      expect(res, (customer: true, kitchen: true));
      expect(jobs, hasLength(2));

      final customerText = _decodeAscii(jobs[0]);
      final kitchenText = _decodeAscii(jobs[1]);

      expect(customerText, contains('TBT261214.A00001'));
      // Pada kertas 58mm (32 kolom), catatan ter-wrap di batas kata
      expect(
        customerText.replaceAll('\n', ' '),
        contains('Estimasi poin (diproses saat'),
      );
      expect(customerText, contains('sync)'));
      expect(kitchenText, isNot(contains('Estimasi poin')));
    });

    test('buildShareInvoiceText includes item list & sync caveat when unsynced', () {
      final unsyncedText = buildShareInvoiceText(
        baseUrl: 'https://pos.aibipi.com/api',
        invoiceNumber: 'TBT261214.A00001',
        storeName: 'Outlet Tebet',
        items: [
          CartItem(
            id: 1,
            kode: 'BRW-01',
            nama: 'Brownies Classic',
            qty: 2,
            hpj: 50000,
            subtotal: 100000,
          ),
        ],
        gross: 100000,
        diskon: 0,
        total: 100000,
        memberSelected: true,
        loyaltyInfo: {
          'is_active': true,
          'is_retur': false,
          'is_estimated': true,
          'point_earned': 10,
          'point_redeemed': 0,
          'point_discount': 0,
          'active_points': 130,
        },
        isSynced: false,
        deviceCreatedAt: '2026-12-14 12:30:00',
      );

      expect(unsyncedText, contains('*Detail Item:*'));
      expect(unsyncedText, contains('Brownies Classic'));
      expect(unsyncedText, contains('Subtotal: Rp 100.000'));
      expect(unsyncedText, contains('Estimasi poin (diproses saat sync)'));
      expect(unsyncedText, contains('aktif setelah tersinkronisasi'));
      expect(
        unsyncedText,
        contains('https://pos.aibipi.com/InvoiceLanding.php?number=TBT261214.A00001'),
      );

      final syncedText = buildShareInvoiceText(
        baseUrl: 'https://pos.aibipi.com/api',
        invoiceNumber: 'TBT261214.A00001',
        storeName: 'Outlet Tebet',
        items: [
          CartItem(
            id: 1,
            kode: 'BRW-01',
            nama: 'Brownies Classic',
            qty: 2,
            hpj: 50000,
            subtotal: 100000,
          ),
        ],
        gross: 100000,
        diskon: 0,
        total: 100000,
        isSynced: true,
        deviceCreatedAt: '2026-12-14 12:30:00',
      );

      expect(syncedText, isNot(contains('*Detail Item:*')));
      expect(syncedText, isNot(contains('aktif setelah tersinkronisasi')));
      expect(syncedText, contains('Lihat invoice:'));
    });

    testWidgets(
        'SendInvoiceEmailDialog queues manual email into local_notification_queue when offline',
        (tester) async {
      final tx = await tester.runAsync(() async {
        await seedStoreAndCatalog(
          storeWa: 0,
          memberEmail: '',
          scopedBaseUrl: ApiService.baseUrl,
        );
        await addSampleCart(withMember: false, qty: 1);
        return LocalCheckoutRepository.commitStandardOfflineCheckout(
          storeId: 5,
          organisasiId: 2,
          userId: 11,
          shiftId: 99,
          salesTipeId: 1,
          salesTipeNama: 'Walk In',
          caraBayarId: 1,
          caraBayarNama: 'Cash',
          isCash: true,
          nominalBayar: 50000,
          ongkir: 0,
          keterangan: '',
          deviceToken: 'dev-token-aaa',
          baseUrlOverride: ApiService.baseUrl,
          effectiveNowOverride: fixedNow,
          clientTxUuidOverride: 'uuid-email-offline',
          dbOverride: db,
        );
      });
      expect(tx, isNotNull);
      expect(tx!.success, isTrue);

      ConnectivityService.instance.setOnlineForTesting(false);

      SendInvoiceEmailResult? dialogRes;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (ctx) => Scaffold(
              body: ElevatedButton(
                onPressed: () async {
                  dialogRes = await showSendInvoiceEmailResultDialog(
                    context: ctx,
                    invoiceNumber: tx.printedKode,
                    storeId: 5,
                    organisasiId: 2,
                    initialEmail: 'cust@example.com',
                    localInvoiceId: tx.localInvoiceId,
                    clientTxUuid: tx.clientTxUuid,
                  );
                },
                child: const Text('Open Email'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open Email'));
      await tester.pumpAndSettle();

      expect(find.text('Antrekan Email'), findsOneWidget);
      await tester.tap(find.text('Antrekan Email'));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 150)),
      );
      await tester.pumpAndSettle();

      expect(dialogRes, isNotNull);
      expect(dialogRes!.queued, isTrue);
      expect(dialogRes!.email, 'cust@example.com');

      final queuedRows = await tester.runAsync(
        () => db.query('local_notification_queue'),
      );
      expect(queuedRows, hasLength(1));
      expect(queuedRows!.single['channel'], 'email');
      expect(queuedRows.single['recipient'], 'cust@example.com');
      expect(queuedRows.single['status'], 'queued');
    });

    test(
        'SyncEngine.waitForInvoiceSync resolves ACK with -R1 final_kode when online and returns unsynced when offline',
        () async {
      await seedStoreAndCatalog(storeWa: 0);
      await addSampleCart(withMember: false, qty: 1);
      final tx = await LocalCheckoutRepository.commitStandardOfflineCheckout(
        storeId: 5,
        organisasiId: 2,
        userId: 11,
        shiftId: 99,
        salesTipeId: 1,
        salesTipeNama: 'Walk In',
        caraBayarId: 1,
        caraBayarNama: 'Cash',
        isCash: true,
        nominalBayar: 50000,
        ongkir: 0,
        keterangan: '',
        deviceToken: 'dev-token-aaa',
        baseUrlOverride: baseUrl,
        effectiveNowOverride: fixedNow,
        clientTxUuidOverride: 'uuid-wait-sync',
        dbOverride: db,
      );

      // Saat offline -> langsung kembalikan belum synced tanpa timeout panjang
      final offlineInfo = await SyncEngine.instance.waitForInvoiceSync(
        tx.localInvoiceId,
        timeout: const Duration(seconds: 2),
        isOnlineOverride: false,
        baseUrlOverride: baseUrl,
        dbOverride: db,
      );
      expect(offlineInfo, isNotNull);
      expect(offlineInfo!.isSynced, isFalse);

      // Saat online -> trigger sync & kembalikan final_kode hasil rename -R1
      final dio = _buildMockDio((options, fields) async {
        return _jsonBody({
          'success': true,
          'results': [
            {
              'success': true,
              'status': 'synced_with_warning',
              'client_tx_uuid': 'uuid-wait-sync',
              'invoice_id': 9500,
              'printed_kode': tx.printedKode,
              'final_kode': '${tx.printedKode}-R1',
              'warnings': [
                {'code': 'DUPLICATE_CODE_RENAMED', 'message': 'Renamed'},
              ],
            },
          ],
        });
      });

      final onlineInfo = await SyncEngine.instance.waitForInvoiceSync(
        tx.localInvoiceId,
        timeout: const Duration(seconds: 3),
        dioOverride: dio,
        tokenOverride: 'valid-token',
        isOnlineOverride: true,
        baseUrlOverride: baseUrl,
        dbOverride: db,
      );
      expect(onlineInfo, isNotNull);
      expect(onlineInfo!.isSynced, isTrue);
      expect(onlineInfo.effectiveKode, '${tx.printedKode}-R1');
    });

    testWidgets(
        'SendInvoiceEmailDialog sends directly using server_kode (-R1) when invoice is already synced and online',
        (tester) async {
      final tx = await tester.runAsync(() async {
        await seedStoreAndCatalog(
          storeWa: 0,
          memberEmail: '',
          scopedBaseUrl: ApiService.baseUrl,
        );
        await addSampleCart(withMember: false, qty: 1);
        final committed =
            await LocalCheckoutRepository.commitStandardOfflineCheckout(
          storeId: 5,
          organisasiId: 2,
          userId: 11,
          shiftId: 99,
          salesTipeId: 1,
          salesTipeNama: 'Walk In',
          caraBayarId: 1,
          caraBayarNama: 'Cash',
          isCash: true,
          nominalBayar: 50000,
          ongkir: 0,
          keterangan: '',
          deviceToken: 'dev-token-aaa',
          baseUrlOverride: ApiService.baseUrl,
          effectiveNowOverride: fixedNow,
          clientTxUuidOverride: 'uuid-email-synced',
          dbOverride: db,
        );
        await db.update(
          'local_invoices',
          {
            'sync_status': 'synced_with_warning',
            'server_kode': '${committed.printedKode}-R1',
            'server_invoice_id': 9600,
          },
          where: 'local_id = ?',
          whereArgs: [committed.localInvoiceId],
        );
        return committed;
      });
      expect(tx, isNotNull);
      expect(tx!.success, isTrue);

      ConnectivityService.instance.setOnlineForTesting(true);
      String? sentInvoiceNumber;
      String? sentEmail;
      final dio = _buildMockDio((options, fields) async {
        sentInvoiceNumber = fields['number'];
        sentEmail = fields['email'];
        return _jsonBody({'success': true, 'message': 'OK'});
      });

      SendInvoiceEmailResult? dialogRes;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (ctx) => Scaffold(
              body: ElevatedButton(
                onPressed: () async {
                  dialogRes = await showSendInvoiceEmailResultDialog(
                    context: ctx,
                    invoiceNumber: tx.printedKode,
                    storeId: 5,
                    organisasiId: 2,
                    initialEmail: 'direct@example.com',
                    localInvoiceId: tx.localInvoiceId,
                    clientTxUuid: tx.clientTxUuid,
                    dioOverride: dio,
                  );
                },
                child: const Text('Open Email'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open Email'));
      await tester.pumpAndSettle();

      expect(find.text('Kirim Email'), findsOneWidget);
      await tester.tap(find.text('Kirim Email'));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 150)),
      );
      await tester.pumpAndSettle();

      expect(dialogRes, isNotNull);
      expect(dialogRes!.queued, isFalse);
      expect(dialogRes!.email, 'direct@example.com');
      expect(dialogRes!.invoiceNumber, '${tx.printedKode}-R1');
      expect(sentInvoiceNumber, '${tx.printedKode}-R1');
      expect(sentEmail, 'direct@example.com');
      expect(
        await tester.runAsync(() => db.query('local_notification_queue')),
        isEmpty,
      );
    });
  });
}
