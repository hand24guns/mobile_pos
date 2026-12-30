import 'dart:convert';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:mobile_pos/local/clock_service.dart';
import 'package:mobile_pos/local/device_config_service.dart';
import 'package:mobile_pos/local/local_cart_repository.dart';
import 'package:mobile_pos/local/local_database.dart';
import 'package:mobile_pos/local/local_invoice_number_generator.dart';
import 'package:mobile_pos/local/master_sync_service.dart';
import 'package:mobile_pos/local/offline_checkout_service.dart';
import 'package:mobile_pos/local/offline_quarantine_service.dart';
import 'package:mobile_pos/local/sync_engine.dart';
import 'package:mobile_pos/services/connectivity_service.dart';
import 'package:mobile_pos/services/device_identity_service.dart';
import 'package:mobile_pos/services/pending_checkout_store.dart';

class _CapturedReq {
  final String action;
  final Map<String, String> fields;
  _CapturedReq(this.action, this.fields);
}

class _MockAdapter implements HttpClientAdapter {
  final Future<ResponseBody> Function(RequestOptions opts, _CapturedReq req)
      onFetch;
  final List<_CapturedReq> calls = [];

  _MockAdapter(this.onFetch);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final fields = <String, String>{};
    if (options.data is FormData) {
      for (final f in (options.data as FormData).fields) {
        fields[f.key] = f.value;
      }
    }
    final req = _CapturedReq(fields['action'] ?? '', fields);
    calls.add(req);
    return onFetch(options, req);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _json(Map<String, dynamic> body, {int statusCode = 200}) {
  return ResponseBody.fromString(
    jsonEncode(body),
    statusCode,
    headers: {
      Headers.contentTypeHeader: ['application/json; charset=utf-8'],
    },
  );
}

Future<Database> _openLatestInMemoryDb() async {
  final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
  await LocalDatabase.createLatestSchema(db);
  LocalDatabase.instance.setTestDatabase(db);
  return db;
}

Future<void> _seedDeviceAndCatalog(
  Database db, {
  String baseUrl = 'https://pos.aibipi.com/api',
  int storeId = 62,
  int orgId = 76,
  String dateYmd = '261230',
  int? leaseStart = 1,
  int? leaseEnd = 50,
}) async {
  final nowMs = DateTime.now().millisecondsSinceEpoch;
  await db.insert('local_device_config', {
    'base_url': baseUrl,
    'store_id': storeId,
    'organisasi_id': orgId,
    'device_id': 1,
    'device_token': 'dev-tok-w2',
    'android_id': 'aabbccdd11223344',
    'device_code': 'A',
    'device_name': 'Samsung Tab W2',
    'store_kode': 'TBT',
    'offline_first_enabled': 1,
    'is_active': 1,
    'reclaimed': 0,
    'last_registered_at': nowMs,
  });

  if (leaseStart != null && leaseEnd != null) {
    await LocalInvoiceNumberGenerator.saveSeriesLease(
      db: db,
      storeId: storeId,
      baseUrl: baseUrl,
      lease: SeriesLeaseInfo(
        leaseId: 10,
        dateYmd: dateYmd,
        deviceCode: 'A',
        seriesStart: leaseStart,
        seriesEnd: leaseEnd,
        blockSize: leaseEnd - leaseStart + 1,
      ),
    );
  }

  await db.insert('local_store_config', {
    'store_id': storeId,
    'organisasi_id': orgId,
    'kode': 'TBT',
    'nama': 'Outlet Tebet',
    'alamat': 'Jl. Tebet',
    'telp': '0211234',
    'npwp': '',
    'invoice_note': 'Terima kasih',
    'tax': 0.0,
    'wa': 1,
    'wa_disconnected': 0,
    'logo_file_name': '',
    'is_fnb': 0,
    'business_type': 'retail',
    'use_kitchen_print': 0,
    'is_point': 1,
    'loyalty_config_json': jsonEncode({
      'is_active': true,
      'can_earn': true,
      'can_redeem': true,
      'earn_nominal_per_point': 10000,
      'redeem_value_per_point': 1000,
    }),
    'synced_at': nowMs,
  });

  await db.insert('local_products', {
    'store_id': storeId,
    'dim_produk_id': 101,
    'kode': 'SKU01',
    'nama': 'Bolu Pisang',
    'dim_jnsproduk_id': 1,
    'image': '',
    'is_package': 0,
    'is_gift': 0,
    'isinventory': 1,
    'hpj': 50000.0,
  });
  await db.insert('local_product_prices', {
    'store_id': storeId,
    'dim_produk_id': 101,
    'dim_salestipe_id': 4,
    'harga': 50000.0,
  });
  await db.insert('local_members', {
    'organisasi_id': orgId,
    'dim_bp_id': 9001,
    'kode': 'MBR01',
    'nama': 'Budi Santoso',
    'telp': '0812*****890',
    'email': '',
    'email_masked': 'b***i@e***.com',
    'has_email': 1,
    'has_telp': 1,
    'telp_last4': '7890',
    'diskon_grupbp': 0.0,
    'active_point': 50,
    'synced_at': nowMs,
  });
}

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ClockService.instance.resetForTesting();
    SyncEngine.instance.resetForTesting();
    ConnectivityService.instance.setOnlineForTesting(true);
    DeviceIdentityService.setTestOverride(
      const DeviceIdentity(
        androidId: 'a1b2c3d4e5f60718',
        deviceName: 'Tab W2',
        manufacturer: 'Samsung',
        model: 'Tab W2',
      ),
    );
  });

  tearDown(() async {
    DeviceIdentityService.setTestOverride(null);
    SyncEngine.instance.resetForTesting();
    ClockService.instance.resetForTesting();
    await LocalDatabase.instance.closeAndResetForTesting();
  });

  group('F2: SQLite v2 -> v3 PII Scrub & Masked Offline Member Search', () {
    test('scrubs legacy plaintext email/telp across local tables and keeps last4 search + notif queueing',
        () async {
      final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      await LocalDatabase.createSchemaV1(db);
      await LocalDatabase.upgradeV1ToV2(db);

      final nowMs = DateTime.now().millisecondsSinceEpoch;
      await db.insert('local_members', {
        'organisasi_id': 76,
        'dim_bp_id': 501,
        'kode': 'M501',
        'nama': 'Siti Rahma',
        'telp': '081234567890',
        'email': 'siti.rahma@gmail.com',
        'diskon_grupbp': 5.0,
        'active_point': 20,
      });
      await db.insert('local_cart_meta', {
        'store_id': 62,
        'organisasi_id': 76,
        'sales_tipe_id': 4,
        'member_id': 501,
        'member_nama': 'Siti Rahma',
        'member_telp': '081234567890',
        'member_email': 'siti.rahma@gmail.com',
        'member_diskon_grupbp': 5.0,
        'member_active_point': 20,
        'voucher_kode': '',
        'redeem_points': 0,
        'ongkir': 0.0,
        'keterangan': '',
        'updated_at': nowMs,
      });
      final invId = await db.insert('local_invoices', {
        'client_tx_uuid': 'pii-scrub-uuid-1',
        'base_url': 'https://pos.aibipi.com/api',
        'store_id': 62,
        'organisasi_id': 76,
        'user_id': 1,
        'device_token': 'dev-1',
        'device_code': 'A',
        'printed_kode': 'TBT261230.A00001',
        'member_id': 501,
        'member_nama': 'Siti Rahma',
        'member_telp': '081234567890',
        'member_email': 'siti.rahma@gmail.com',
        'device_created_at': '2026-12-30 09:00:00',
        'device_created_at_ms': nowMs,
        'created_at': nowMs,
        'updated_at': nowMs,
      });
      await db.insert('local_notification_queue', {
        'local_invoice_id': invId,
        'client_tx_uuid': 'pii-scrub-uuid-1',
        'base_url': 'https://pos.aibipi.com/api',
        'store_id': 62,
        'organisasi_id': 76,
        'channel': 'wa',
        'recipient': '081234567890',
        'status': 'queued',
        'created_at': nowMs,
        'updated_at': nowMs,
      });

      // Jalankan upgrade v2 -> v3 dua kali (idempoten!)
      await LocalDatabase.upgradeV2ToV3(db);
      await LocalDatabase.upgradeV2ToV3(db);
      LocalDatabase.instance.setTestDatabase(db);

      final mRow = (await db.query('local_members')).first;
      expect(mRow['email'], '');
      expect((mRow['email_masked'] ?? '').toString(), contains('***'));
      expect(mRow['has_email'], 1);
      expect(mRow['has_telp'], 1);
      expect(mRow['telp_last4'], '7890');
      expect((mRow['telp'] ?? '').toString(), isNot('081234567890'));
      expect((mRow['telp'] ?? '').toString(), contains('*'));

      final nRow = (await db.query('local_notification_queue')).first;
      expect(nRow['recipient'], '');

      // Cari offline berdasarkan 4 digit terakhir nomor HP tetap bekerja tanpa PII mentah
      final foundByLast4 = await LocalCartRepository.searchMembers(
        organisasiId: 76,
        keyword: '7890',
      );
      expect(foundByLast4.length, 1);
      expect(foundByLast4.first['email'], '');
      expect(foundByLast4.first['email_masked'], contains('***'));
      expect(foundByLast4.first['has_email'], isTrue);
      expect(foundByLast4.first['has_telp'], isTrue);
    });
  });

  group('F1: Master Snapshot TTL & Empty Product Catalog Guard', () {
    test('evaluates snapshot age/TTL and forces refresh past 24h TTL', () async {
      final db = await _openLatestInMemoryDb();
      final now = DateTime.utc(2026, 12, 30, 8, 0);
      final staleTs = now.subtract(const Duration(hours: 26)).millisecondsSinceEpoch;
      await db.insert('local_store_config', {
        'store_id': 62,
        'organisasi_id': 76,
        'kode': 'TBT',
        'nama': 'Tebet',
        'synced_at': staleTs,
      });

      final status = await MasterSyncService.getSnapshotAgeStatus(
        62,
        now: now,
      );
      expect(status.isMissing, isFalse);
      expect(status.isStale, isTrue);
      expect(status.humanAgeLabel, contains('26 jam'));
      expect(status.warningMessage, contains('24 jam'));
    });

    test('rejects empty products snapshot from overwriting populated local catalog',
        () async {
      final db = await _openLatestInMemoryDb();
      await _seedDeviceAndCatalog(db);

      final dio = Dio(BaseOptions(baseUrl: 'https://pos.aibipi.com/api'));
      dio.httpClientAdapter = _MockAdapter((_, __) async {
        return _json({
          'success': true,
          'store': {
            'store_id': 62,
            'organisasi_id': 76,
            'kode': 'TBT',
            'nama': 'Outlet Tebet',
          },
          'channels': [
            {'dim_salestipe_id': 4, 'nama': 'Walk In', 'is_default': 1},
          ],
          'cara_bayar': [
            {'dim_carabayar_id': 1, 'nama': 'Cash'},
          ],
          'products': [], // Kosong!
          'catalog_empty_confirmed': true,
          'members': [],
          'member_pagination': {
            'page': 1,
            'per_page': 1000,
            'total': 0,
            'total_pages': 1,
            'has_more': false,
          },
          'snapshot_hash': 'hash-empty-123456',
          'server_time_ms': DateTime.utc(2026, 12, 30, 3, 0).millisecondsSinceEpoch,
        });
      });

      final res = await MasterSyncService.syncSnapshot(
        storeId: 62,
        organisasiId: 76,
        prewarmImages: false,
        dioOverride: dio,
        deviceTokenOverride: 'dev-tok-w2',
      );
      expect(res.success, isFalse);
      expect(res.message, contains('produk kosong'));

      // Produk lokal eksisting WAJIB utuh!
      final count = await MasterSyncService.getLocalProductCount(62);
      expect(count, 1);
    });
  });

  group('C8: Hard Series Block Lease Limit in Mobile', () {
    test('hard-stops allocation when lease missing or exhausted and auto-tops-up when online',
        () async {
      final db = await _openLatestInMemoryDb();
      final nowUtc = DateTime.utc(2026, 12, 30, 3, 0); // 10:00 WIB -> 261230
      await ClockService.instance.syncFromServer(
        serverTimeMs: nowUtc.millisecondsSinceEpoch,
        deviceNow: nowUtc,
      );
      await _seedDeviceAndCatalog(
        db,
        dateYmd: '261230',
        leaseStart: 51,
        leaseEnd: 52,
      );

      // Alokasi 51 & 52 sukses
      final a1 = await db.transaction(
        (txn) => LocalInvoiceNumberGenerator.allocateNextNumberInTx(
          txn,
          storeId: 62,
          effectiveNow: nowUtc,
        ),
      );
      expect(a1.number, 'TBT261230.A00051');
      expect(a1.remainingInLease, 1);

      final a2 = await db.transaction(
        (txn) => LocalInvoiceNumberGenerator.allocateNextNumberInTx(
          txn,
          storeId: 62,
          effectiveNow: nowUtc,
        ),
      );
      expect(a2.number, 'TBT261230.A00052');
      expect(a2.remainingInLease, 0);

      // Status harus isExhausted = true
      final leaseSt = await LocalInvoiceNumberGenerator.getLeaseStatus(
        storeId: 62,
        effectiveNow: nowUtc,
      );
      expect(leaseSt?.isExhausted, isTrue);

      // Alokasi ke-3 (53) WAJIB ditolak keras (SeriesLeaseExhaustedException)
      await expectLater(
        db.transaction(
          (txn) => LocalInvoiceNumberGenerator.allocateNextNumberInTx(
            txn,
            storeId: 62,
            effectiveNow: nowUtc,
          ),
        ),
        throwsA(isA<SeriesLeaseExhaustedException>()),
      );

      // Saat offline & blok habis -> commitStandardOfflineCheckout balas blockedByLease=true & cart utuh
      ConnectivityService.instance.setOnlineForTesting(false);
      await LocalCartRepository.addItem(
        storeId: 62,
        organisasiId: 76,
        sku: 'SKU01',
        salesTipeId: 4,
      );
      final snap = await LocalCartRepository.recalculateAndGetSnapshot(storeId: 62);
      final blockedRes = await OfflineCheckoutService.commitStandardOfflineCheckout(
        cart: snap,
        storeId: 62,
        organisasiId: 76,
        userId: 10,
        shiftId: 1,
        deviceToken: 'dev-tok-w2',
        caraBayarId: 1,
        caraBayarNama: 'Cash',
        salesTipeNama: 'Walk-in',
        ongkir: 0,
        nominalBayar: 50000,
        keterangan: '',
        isCash: true,
        triggerSyncAfter: false,
      );
      expect(blockedRes.success, isFalse);
      expect(blockedRes.blockedByLease, isTrue);

      // Saat online kembali -> otomatis top-up blok baru (53..102) & commit sukses!
      ConnectivityService.instance.setOnlineForTesting(true);
      final dio = Dio(BaseOptions(baseUrl: 'https://pos.aibipi.com/api'));
      dio.httpClientAdapter = _MockAdapter((_, req) async {
        expect(req.action, 'reserveDeviceSeriesBlock');
        return _json({
          'success': true,
          'series_lease': {
            'lease_id': 11,
            'date_ymd': '261230',
            'device_code': 'A',
            'series_start': 53,
            'series_end': 102,
            'block_size': 50,
          },
        });
      });

      final okRes = await OfflineCheckoutService.commitStandardOfflineCheckout(
        cart: snap,
        storeId: 62,
        organisasiId: 76,
        userId: 10,
        shiftId: 1,
        deviceToken: 'dev-tok-w2',
        caraBayarId: 1,
        caraBayarNama: 'Cash',
        salesTipeNama: 'Walk-in',
        ongkir: 0,
        nominalBayar: 50000,
        keterangan: '',
        isCash: true,
        dioOverride: dio,
        triggerSyncAfter: false,
      );
      expect(okRes.success, isTrue);
      expect(okRes.printedKode, 'TBT261230.A00053');
    });
  });

  group('C7: Strict UUID-Only Batch Mapping & Immediate Stranded Syncing Recovery', () {
    test('does not fall back to index and immediately reverts omitted rows to failed_retryable',
        () async {
      final db = await _openLatestInMemoryDb();
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      const uuid1 = 'c7-uuid-first-0001';
      const uuid2 = 'c7-uuid-second-0002';

      for (final pair in [
        [uuid1, 'TBT261230.A00001'],
        [uuid2, 'TBT261230.A00002'],
      ]) {
        final invId = await db.insert('local_invoices', {
          'client_tx_uuid': pair[0],
          'base_url': 'https://pos.aibipi.com/api',
          'store_id': 62,
          'organisasi_id': 76,
          'user_id': 10,
          'device_token': 'dev-tok-w2',
          'device_code': 'A',
          'printed_kode': pair[1],
          'device_created_at': '2026-12-30 10:00:00',
          'device_created_at_ms': nowMs,
          'sync_status': 'pending',
          'payload_json': jsonEncode({'client_tx_uuid': pair[0]}),
          'created_at': nowMs,
          'updated_at': nowMs,
        });
        await db.insert('local_sync_queue', {
          'local_invoice_id': invId,
          'client_tx_uuid': pair[0],
          'base_url': 'https://pos.aibipi.com/api',
          'store_id': 62,
          'status': 'pending',
          'retry_count': 0,
          'created_at': nowMs,
          'updated_at': nowMs,
        });
      }

      // Batch parsial: server HANYA mengembalikan hasil uuid2 di indeks 0 (uuid1 hilang!)
      // Plus 1 hasil dengan UUID tak dikenal yang wajib diabaikan.
      final dioPartial = Dio(BaseOptions(baseUrl: 'https://pos.aibipi.com/api'));
      dioPartial.httpClientAdapter = _MockAdapter((_, __) async {
        return _json({
          'success': true,
          'results': [
            {
              'client_tx_uuid': uuid2,
              'success': true,
              'status': 'synced',
              'invoice_id': 2002,
              'final_kode': 'TBT261230.A00002',
            },
            {
              'client_tx_uuid': 'unknown-foreign-uuid',
              'success': true,
              'status': 'synced',
              'invoice_id': 9999,
              'final_kode': 'FOREIGN',
            },
          ],
        });
      });

      final sumPartial = await SyncEngine.instance.syncNow(dioOverride: dioPartial);
      // TIDAK boleh ada baris tersisa di status 'syncing'!
      expect(sumPartial.syncingCount, 0);
      expect(sumPartial.syncedCount, 1);
      expect(sumPartial.pendingCount, 1);

      final inv1 = await OfflineCheckoutService.findLocalInvoice(uuid1);
      final inv2 = await OfflineCheckoutService.findLocalInvoice(uuid2);
      expect(inv2?['sync_status'], 'synced');
      expect(inv2?['server_invoice_id'], 2002);
      // uuid1 TIDAK salah ditandai synced; langsung pulih ke failed_retryable dengan backoff!
      expect(inv1?['sync_status'], 'failed_retryable');
      expect(inv1?['retry_count'], 1);
      expect(inv1?['next_retry_at'], isNotNull);

      // Siklus berikutnya (tanpa restart app!) mengupload uuid1 sampai sukses!
      final dioSecond = Dio(BaseOptions(baseUrl: 'https://pos.aibipi.com/api'));
      dioSecond.httpClientAdapter = _MockAdapter((_, __) async {
        return _json({
          'success': true,
          'results': [
            {
              'client_tx_uuid': uuid1,
              'success': true,
              'status': 'synced',
              'invoice_id': 2001,
              'final_kode': 'TBT261230.A00001',
            },
          ],
        });
      });
      final sumDone = await SyncEngine.instance.syncNow(dioOverride: dioSecond);
      expect(sumDone.syncedCount, 2);
      expect(sumDone.unsyncedCount, 0);
    });
  });

  group('C3 + C4: Strict Offline Persist-Before-Send, Quarantine & Safe Strip-Offline', () {
    test('persists strict pending before send, marks ambiguous on timeout, handles quarantine, and preserves UUID on safe strip',
        () async {
      final db = await _openLatestInMemoryDb();
      final nowUtc = DateTime.utc(2026, 12, 30, 3, 0);
      await ClockService.instance.syncFromServer(
        serverTimeMs: nowUtc.millisecondsSinceEpoch,
        deviceNow: nowUtc,
      );
      await _seedDeviceAndCatalog(db, dateYmd: '261230');

      await LocalCartRepository.addItem(
        storeId: 62,
        organisasiId: 76,
        sku: 'SKU01',
        salesTipeId: 4,
      );
      final snap = await LocalCartRepository.recalculateAndGetSnapshot(storeId: 62);

      // 1) Simulasi timeout pasca-kirim -> local_strict_pending harus tersimpan berstatus 'ambiguous'
      final dioTimeout = Dio(BaseOptions(baseUrl: 'https://pos.aibipi.com/api'));
      dioTimeout.httpClientAdapter = _MockAdapter((opts, __) async {
        throw DioException(
          requestOptions: opts,
          type: DioExceptionType.receiveTimeout,
          message: 'Receive timeout after commit',
        );
      });

      const txUuid1 = 'c4-strict-uuid-0001';
      final ambRes = await OfflineCheckoutService.executeStrictOnlineCheckout(
        cart: snap,
        storeId: 62,
        organisasiId: 76,
        userId: 10,
        shiftId: 1,
        deviceToken: 'dev-tok-w2',
        caraBayarId: 1,
        caraBayarNama: 'Cash',
        salesTipeNama: 'Walk-in',
        ongkir: 0,
        nominalBayar: 50000,
        keterangan: 'Strict test',
        isCash: true,
        voucherKode: 'PROMO10',
        redeemPoints: 0,
        existingClientTxUuid: txUuid1,
        dioOverride: dioTimeout,
      );
      expect(ambRes.success, isFalse);
      expect(ambRes.requestDispatched, isTrue);
      expect(ambRes.isAmbiguous, isTrue);
      expect(ambRes.printedKode, 'TBT261230.A00001');

      // Startup recovery menemukan transaksi strict yang belum terverifikasi!
      final recovered = await OfflineCheckoutService.loadUnverifiedStrictPending(
        storeId: 62,
        organisasiId: 76,
      );
      expect(recovered, isNotNull);
      expect(recovered?.clientTxUuid, txUuid1);
      expect(recovered?.status, 'ambiguous');
      expect(recovered?.voucherKode, 'PROMO10');

      // 2) Simulasi setelah cekStatusCheckout memastikan NOT_FOUND -> konversi offline memakai UUID & kode SAMA!
      final strippedRes =
          await OfflineCheckoutService.commitStandardOfflineCheckout(
        cart: snap,
        storeId: 62,
        organisasiId: 76,
        userId: 10,
        shiftId: 1,
        deviceToken: 'dev-tok-w2',
        caraBayarId: 1,
        caraBayarNama: 'Cash',
        salesTipeNama: 'Walk-in',
        ongkir: 0,
        nominalBayar: 50000,
        keterangan: 'Stripped after not_found',
        isCash: true,
        clientTxUuidOverride: txUuid1,
        existingPrintedKode: ambRes.printedKode,
        strippedStrictMeta: const {
          'previous_voucher': 'PROMO10',
          'reason_code': 'CONFIRMED_NOT_FOUND_FALLBACK_OFFLINE',
        },
        triggerSyncAfter: false,
      );
      expect(strippedRes.success, isTrue);
      expect(strippedRes.clientTxUuid, txUuid1);
      expect(strippedRes.printedKode, 'TBT261230.A00001');
      // local_strict_pending otomatis bersih & payload memuat stripped_strict_meta
      expect(
        await OfflineCheckoutService.loadUnverifiedStrictPending(
          storeId: 62,
          organisasiId: 76,
        ),
        isNull,
      );
      final savedInv = await OfflineCheckoutService.findLocalInvoice(txUuid1);
      expect((savedInv?['payload_json'] ?? '').toString(),
          contains('CONFIRMED_NOT_FOUND_FALLBACK_OFFLINE'));

      // 3) Simulasi respons karantina eksplisit pada strict checkout -> isQuarantined=true (BUKAN Transaksi Gagal)
      await LocalCartRepository.addItem(
        storeId: 62,
        organisasiId: 76,
        sku: 'SKU01',
        salesTipeId: 4,
      );
      final snap2 = await LocalCartRepository.recalculateAndGetSnapshot(storeId: 62);
      final dioQuar = Dio(BaseOptions(baseUrl: 'https://pos.aibipi.com/api'));
      dioQuar.httpClientAdapter = _MockAdapter((_, __) async {
        return _json({
          'success': false,
          'status': 'quarantined',
          'quarantined': true,
          'quarantine_id': 88,
          'quarantine_status': 'pending_review',
          'reasons': [
            {'code': 'DATE_OUT_OF_RANGE', 'message': 'Tanggal mundur 10 hari'},
          ],
          'message': 'Transaksi masuk karantina (#88).',
        });
      });
      final qRes = await OfflineCheckoutService.executeStrictOnlineCheckout(
        cart: snap2,
        storeId: 62,
        organisasiId: 76,
        userId: 10,
        shiftId: 1,
        deviceToken: 'dev-tok-w2',
        caraBayarId: 1,
        caraBayarNama: 'Cash',
        salesTipeNama: 'Walk-in',
        ongkir: 0,
        nominalBayar: 50000,
        keterangan: '',
        isCash: true,
        voucherKode: 'PROMO10',
        redeemPoints: 0,
        dioOverride: dioQuar,
      );
      expect(qRes.success, isFalse);
      expect(qRes.isQuarantined, isTrue);
      expect(qRes.isAmbiguous, isFalse);
      expect(qRes.quarantineId, 88);
      expect(qRes.quarantineReasons, contains('Tanggal mundur 10 hari'));
      expect(await db.query('local_cart_items'), isEmpty);

      // 4) PendingCheckoutStore round-trip isStrictOffline & redeemPoints
      const rec = PendingCheckoutRecord(
        clientTxUuid: 'rec-strict-1',
        number: 'TBT261230.A00005',
        storeId: 62,
        organisasiId: 76,
        status: PendingCheckoutStatus.ambiguous,
        voucher: 'V1',
        redeemPoints: 15,
        isStrictOffline: true,
        updatedAt: '2026-12-30T10:00:00',
      );
      await PendingCheckoutStore.save(rec);
      final loaded = await PendingCheckoutStore.loadUnverified(
        storeId: 62,
        organisasiId: 76,
      );
      expect(loaded?.isStrictOffline, isTrue);
      expect(loaded?.redeemPoints, 15);
    });
  });

  group('F3 + C5: Device Provisioning Approval, Slot Release & Quarantine Mapping API Contracts',
      () {
    test('DeviceConfigService handles 403 DEVICE_REGISTRATION_APPROVAL_REQUIRED and releaseDeviceSlot',
        () async {
      await _openLatestInMemoryDb();
      final dio = Dio(BaseOptions(baseUrl: 'https://pos.aibipi.com/api'));
      final adapter = _MockAdapter((_, req) async {
        if (req.action == 'registerDevice' &&
            (req.fields['approver_username'] ?? '').isEmpty) {
          return _json(
            {
              'success': false,
              'error_code': 'DEVICE_REGISTRATION_APPROVAL_REQUIRED',
              'requires_approval': true,
              'message': 'Butuh persetujuan admin outlet.',
            },
            statusCode: 403,
          );
        }
        if (req.action == 'releaseDeviceSlot') {
          return _json({
            'success': true,
            'device_id': 7,
            'device_code': 'B',
            'slot_freed': true,
          });
        }
        return _json({'success': true, 'devices': [], 'slot_summary': {'max_slots': 26}});
      });
      dio.httpClientAdapter = adapter;

      final denied = await DeviceConfigService.registerDevice(
        storeId: 62,
        organisasiId: 76,
        deviceTokenOverride: 'new-dev-tok',
        dioOverride: dio,
      );
      expect(denied.registered, isFalse);
      expect(denied.requiresApproval, isTrue);
      expect(denied.errorCode, 'DEVICE_REGISTRATION_APPROVAL_REQUIRED');

      final rel = await DeviceConfigService.releaseDeviceSlot(
        deviceId: 7,
        storeId: 62,
        reason: 'Tablet rusak permanen',
        dioOverride: dio,
      );
      expect(rel['success'], isTrue);
      expect(rel['slot_freed'], isTrue);
    });

    test('OfflineQuarantineService forwards product_mappings & markOfflineRejectReconciled',
        () async {
      final dio = Dio(BaseOptions(baseUrl: 'https://pos.aibipi.com/api'));
      final adapter = _MockAdapter((_, req) async {
        if (req.action == 'resolveOfflineQuarantine') {
          final parsed = jsonDecode(req.fields['product_mappings'] ?? '[]');
          expect(parsed, isA<List>());
          expect(parsed[0]['target_produk_id'], 101);
          return _json({'success': true, 'status': 'approved_adjusted'});
        }
        if (req.action == 'markOfflineRejectReconciled') {
          expect(req.fields['reconcile_note'], 'Uang & stok sudah dicek');
          return _json({'success': true, 'reconcile_status': 'reconciled'});
        }
        return _json({'success': false});
      });
      dio.httpClientAdapter = adapter;

      final r1 = await OfflineQuarantineService.resolveQuarantine(
        quarantineId: 55,
        action: 'approve_adjusted',
        note: 'Dipetakan ke master',
        productMappings: const [
          {'item_index': 1, 'target_produk_id': 101},
        ],
        dioOverride: dio,
      );
      expect(r1['success'], isTrue);

      final r2 = await OfflineQuarantineService.markRejectReconciled(
        quarantineId: 56,
        note: 'Uang & stok sudah dicek',
        dioOverride: dio,
      );
      expect(r2['success'], isTrue);
      expect(r2['reconcile_status'], 'reconciled');
    });
  });
}
