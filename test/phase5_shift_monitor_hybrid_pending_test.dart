import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_pos/local/clock_service.dart';
import 'package:mobile_pos/local/device_config_service.dart';
import 'package:mobile_pos/local/local_cart_repository.dart';
import 'package:mobile_pos/local/local_checkout_repository.dart';
import 'package:mobile_pos/local/local_database.dart';
import 'package:mobile_pos/local/local_invoice_history_repository.dart';
import 'package:mobile_pos/local/local_pending_order_repository.dart';
import 'package:mobile_pos/local/local_sync_monitor_repository.dart';
import 'package:mobile_pos/local/master_sync_service.dart';
import 'package:mobile_pos/screens/pengaturan_screen.dart';
import 'package:mobile_pos/screens/sync_queue_screen.dart';
import 'package:mobile_pos/services/api_service.dart';
import 'package:mobile_pos/services/connectivity_service.dart';
import 'package:mobile_pos/services/sync_engine.dart';
import 'package:mobile_pos/widgets/sync_status_chip.dart';
import 'package:mobile_pos/widgets/unsynced_guard_dialog.dart';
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

ResponseBody _jsonResponse(Map<String, dynamic> body, {int statusCode = 200}) {
  return ResponseBody.fromString(
    jsonEncode(body),
    statusCode,
    headers: {
      Headers.contentTypeHeader: ['application/json'],
    },
  );
}

Future<void> _seedBaseMaster(Database db, {String baseUrl = ''}) async {
  final nowMs = DateTime.now().millisecondsSinceEpoch;
  final scopedUrl = baseUrl.isEmpty ? ApiService.baseUrl : baseUrl;

  await db.insert('local_device_config', {
    'base_url': scopedUrl,
    'store_id': 10,
    'organisasi_id': 1,
    'device_id': 501,
    'device_token': 'dev-token-phase5',
    'android_id': 'android-phase5-001',
    'device_code': 'A',
    'device_name': 'Samsung Tab A8',
    'store_kode': 'TBT',
    'offline_first_enabled': 1,
    'is_active': 1,
    'reclaimed': 0,
    'last_registered_at': nowMs,
    'last_snapshot_at': nowMs,
    'snapshot_hash': 'hash-p5',
  });

  await db.insert('local_stores', {
    'store_id': 10,
    'organisasi_id': 1,
    'kode': 'TBT',
    'nama': 'Outlet Tebet',
    'updated_at': nowMs,
  });

  await db.insert('local_store_config', {
    'store_id': 10,
    'organisasi_id': 1,
    'kode': 'TBT',
    'nama': 'Outlet Tebet',
    'alamat': 'Jl. Tebet Raya No. 1',
    'telp': '08123456789',
    'npwp': '12.345.678.9',
    'invoice_note': 'Terima kasih',
    'tax': 11.0,
    'wa': 1,
    'wa_disconnected': 0,
    'logo_file_name': '',
    'is_fnb': 1,
    'business_type': 'fnb',
    'use_kitchen_print': 1,
    'is_point': 1,
    'loyalty_config_json': jsonEncode({
      'is_active': true,
      'can_earn': true,
      'can_redeem': true,
      'earn_nominal_per_point': 10000,
      'redeem_value_per_point': 100,
    }),
    'synced_at': nowMs,
  });

  await db.insert('local_channels', {
    'store_id': 10,
    'dim_salestipe_id': 1,
    'organisasi_id': 1,
    'nama': 'Dine In',
    'is_default': 1,
  });

  await db.insert('local_cara_bayar', {
    'store_id': 10,
    'dim_carabayar_id': 1,
    'organisasi_id': 1,
    'nama': 'Cash',
  });

  await db.insert('local_products', {
    'store_id': 10,
    'dim_produk_id': 101,
    'kode': 'BRN-01',
    'nama': 'Brownies Coklat',
    'dim_jnsproduk_id': 1,
    'image': 'brn.jpg',
    'is_package': 0,
    'is_gift': 1,
    'isinventory': 1,
    'hpj': 50000.0,
  });

  await db.insert('local_product_prices', {
    'store_id': 10,
    'dim_produk_id': 101,
    'dim_salestipe_id': 1,
    'harga': 50000.0,
  });

  await db.insert('local_members', {
    'organisasi_id': 1,
    'dim_bp_id': 77,
    'kode': 'M077',
    'nama': 'Budi Santoso',
    'telp': '081200011122',
    'email': 'budi@example.com',
    'diskon_grupbp': 0.0,
    'active_point': 50,
  });
}

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Database db;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    ClockService.instance.resetForTesting();
    await SyncEngine.instance.resetForTesting();
    ConnectivityService.instance.setOnlineForTesting(true);

    db = await openDatabase(
      inMemoryDatabasePath,
      version: LocalDatabase.schemaVersion,
      onCreate: (database, version) => LocalDatabase.createAllSchemas(database),
    );
    LocalDatabase.instance.setTestDatabase(db);
    await _seedBaseMaster(db);
  });

  tearDown(() async {
    await SyncEngine.instance.resetForTesting();
    await LocalDatabase.instance.closeAndResetForTesting();
    ClockService.instance.resetForTesting();
  });

  group('Phase 5 — SQLite v1 -> v2 Migration & Master Lookups', () {
    test('createSchemaV2 upgrades v1 database without losing existing rows',
        () async {
      final v1Db = await openDatabase(
        inMemoryDatabasePath,
        version: 1,
        singleInstance: false,
        onCreate: (d, _) => LocalDatabase.createSchemaV1(d),
      );
      await v1Db.insert('local_stores', {
        'store_id': 99,
        'organisasi_id': 1,
        'kode': 'KMY',
        'nama': 'Outlet Kemayoran',
        'updated_at': 123456,
      });

      await LocalDatabase.createSchemaV2(v1Db);

      final stores = await v1Db.query('local_stores');
      expect(stores.length, 1);
      expect(stores.first['nama'], 'Outlet Kemayoran');

      final tables = await v1Db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'table' AND name IN ('local_pending_orders', 'local_pending_order_items')",
      );
      expect(tables.length, 2);
      await v1Db.close();
    });

    test('MasterSyncService reads local channels & cara bayar and DeviceConfigService returns primary config',
        () async {
      final channels = await MasterSyncService.getLocalChannels(10);
      final caraBayar = await MasterSyncService.getLocalCaraBayar(10);
      final primary = await DeviceConfigService.getPrimaryCachedConfig(
        preferredStoreIds: const [10],
      );

      expect(channels.length, 1);
      expect(channels.first['nama'], 'Dine In');
      expect(caraBayar.length, 1);
      expect(caraBayar.first['nama'], 'Cash');
      expect(primary?.deviceCode, 'A');
      expect(primary?.offlineFirstEnabled, isTrue);
    });
  });

  group('Phase 5b — LocalPendingOrderRepository (100% Offline Hold/Retrieve)', () {
    test('save, list, update, retrieve, print data, merge with cloud, and delete work offline',
        () async {
      ConnectivityService.instance.setOnlineForTesting(false);

      // Tambah item + member + ongkir + keterangan ke cart lokal
      final addRes = await LocalCartRepository.addItem(
        storeId: 10,
        organisasiId: 1,
        sku: 'BRN-01',
        salesTipeId: 1,
      );
      expect(addRes.success, isTrue);

      await LocalCartRepository.setMember(
        storeId: 10,
        organisasiId: 1,
        salesTipeId: 1,
        memberId: 77,
        memberNama: 'Budi Santoso',
        memberTelp: '081200011122',
        memberEmail: 'budi@example.com',
        activePoint: 50,
      );
      await LocalCartRepository.setOngkir(
        storeId: 10,
        organisasiId: 1,
        salesTipeId: 1,
        ongkir: 15000,
      );

      // 1. Save pending lokal
      final saveRes = await LocalPendingOrderRepository.savePendingFromLocalCart(
        storeId: 10,
        organisasiId: 1,
        userId: 5,
        salesTipeId: 1,
        salesTipeNama: 'Dine In',
        label: 'Meja 04',
        keterangan: 'Tanpa kacang',
        ongkir: 15000,
        deviceCode: 'A',
        effectiveNowOverride: DateTime.utc(2026, 12, 15, 4, 30, 0),
      );
      expect(saveRes['success'], isTrue);
      expect(saveRes['source'], 'local');
      final pendingId = saveRes['id'] as int;
      expect(pendingId, greaterThan(0));

      // Cart lokal harus otomatis kosong setelah hold
      final emptyCart = await LocalCartRepository.getCartSnapshot(
        storeId: 10,
        organisasiId: 1,
      );
      expect(emptyCart.items, isEmpty);

      // 2. List & merge dengan cloud pending order
      final localList = await LocalPendingOrderRepository.listPendingOrders(
        storeId: 10,
      );
      expect(localList.length, 1);
      expect(localList.first['source'], 'local');
      expect(localList.first['label'], 'Meja 04');
      expect(localList.first['member'], 'Budi Santoso');

      final merged = LocalPendingOrderRepository.mergePendingOrders(
        localOrders: localList,
        cloudOrders: [
          {
            'id': 900,
            'kode': 'TBT261215.000010',
            'label': 'Meja Cloud 9',
            'member': 'Andi',
            'created_date': '2026-12-15 11:00:00',
            'status': 'SO',
          },
        ],
      );
      expect(merged.length, 2);
      expect(merged.map((e) => e['source']).toSet(), {'local', 'cloud'});

      // 3. Offline print data
      final printData =
          await LocalPendingOrderRepository.getLocalPendingOrderItems(
        localPendingOrderId: pendingId,
      );
      expect(printData['success'], isTrue);
      expect((printData['data'] as List).length, 1);
      expect(printData['salestipe_nama'], 'Dine In');
      expect(printData['keterangan_order'], 'Tanpa kacang');
      expect(printData['total'], 50000.0);

      // 4. Retrieve ke local cart (100% offline)
      final retrieveRes =
          await LocalPendingOrderRepository.retrievePendingToLocalCart(
        localPendingOrderId: pendingId,
        storeId: 10,
        organisasiId: 1,
      );
      expect(retrieveRes['success'], isTrue);
      expect(retrieveRes['order_nama'], 'Meja 04');
      expect(retrieveRes['member_id'], 77);
      expect(retrieveRes['ongkir'], 15000.0);

      final restoredCart = await LocalCartRepository.getCartSnapshot(
        storeId: 10,
        organisasiId: 1,
      );
      expect(restoredCart.items.length, 1);
      expect(restoredCart.items.first.kode, 'BRN-01');
      expect(restoredCart.meta.memberId, 77);
      expect(restoredCart.meta.ongkir, 15000.0);
      expect(restoredCart.meta.keterangan, 'Tanpa kacang');

      // 5. Update pending lokal yang sama
      final updRes = await LocalPendingOrderRepository.savePendingFromLocalCart(
        storeId: 10,
        organisasiId: 1,
        userId: 5,
        salesTipeId: 1,
        label: 'Meja 04 VIP',
        localPendingOrderId: pendingId,
      );
      expect(updRes['success'], isTrue);
      expect(updRes['id'], pendingId);

      // 6. Delete pending lokal
      final deleted =
          await LocalPendingOrderRepository.deletePendingOrder(pendingId);
      expect(deleted, isTrue);
      final afterDel = await LocalPendingOrderRepository.listPendingOrders(
        storeId: 10,
      );
      expect(afterDel, isEmpty);
    });
  });

  group('Phase 5 — Hybrid Invoice List & Offline Reprint Details', () {
    test('mergeHybridInvoices deduplicates by server_kode (-R1), printed_kode, and server_invoice_id',
        () async {
      await LocalCartRepository.addItem(
        storeId: 10,
        organisasiId: 1,
        sku: 'BRN-01',
        salesTipeId: 1,
      );
      await LocalCartRepository.setMember(
        storeId: 10,
        organisasiId: 1,
        salesTipeId: 1,
        memberId: 77,
        memberNama: 'Budi Santoso',
        memberTelp: '081200011122',
        memberEmail: 'budi@example.com',
        activePoint: 50,
      );

      final tx1 = await LocalCheckoutRepository.commitStandardOfflineCheckout(
        storeId: 10,
        organisasiId: 1,
        userId: 5,
        shiftId: 1,
        salesTipeId: 1,
        salesTipeNama: 'Dine In',
        caraBayarId: 1,
        caraBayarNama: 'Cash',
        isCash: true,
        nominalBayar: 50000,
        ongkir: 0,
        keterangan: 'Offline tx 1',
        deviceToken: 'dev-token-phase5',
        effectiveNowOverride: DateTime.utc(2026, 12, 15, 3, 0, 0),
      );
      expect(tx1.success, isTrue);

      // Simulasikan tx1 sudah synced tapi di-rename menjadi -R1 di server
      await db.update(
        'local_invoices',
        {
          'server_kode': '${tx1.printedKode}-R1',
          'server_invoice_id': 888,
          'sync_status': 'synced_with_warning',
          'sync_warnings': jsonEncode([
            {
              'code': 'DUPLICATE_CODE_RENAMED',
              'message': 'Kode diubah menjadi ${tx1.printedKode}-R1',
            },
          ]),
        },
        where: 'local_id = ?',
        whereArgs: [tx1.localInvoiceId],
      );

      // Buat tx2 yang masih pending lokal
      await LocalCartRepository.addItem(
        storeId: 10,
        organisasiId: 1,
        sku: 'BRN-01',
        salesTipeId: 1,
      );
      final tx2 = await LocalCheckoutRepository.commitStandardOfflineCheckout(
        storeId: 10,
        organisasiId: 1,
        userId: 5,
        shiftId: 1,
        salesTipeId: 1,
        salesTipeNama: 'Dine In',
        caraBayarId: 1,
        caraBayarNama: 'Cash',
        isCash: true,
        nominalBayar: 50000,
        ongkir: 0,
        keterangan: 'Offline tx 2',
        deviceToken: 'dev-token-phase5',
        effectiveNowOverride: DateTime.utc(2026, 12, 15, 3, 5, 0),
      );
      expect(tx2.success, isTrue);

      // Cek isInvoiceUnsyncedLocally untuk guard Retur
      expect(
        await LocalInvoiceHistoryRepository.isInvoiceUnsyncedLocally(
          tx2.printedKode,
        ),
        isTrue,
      );
      expect(
        await LocalInvoiceHistoryRepository.isInvoiceUnsyncedLocally(
          '${tx1.printedKode}-R1',
        ),
        isFalse,
      );

      final localRows = await LocalInvoiceHistoryRepository.getLocalInvoices(
        dateFrom: '2026-12-15',
        dateTo: '2026-12-15',
        currentUserId: 5,
        currentKasirNama: 'Kasir Rina',
      );
      expect(localRows.length, 2);

      // Simulasikan API getInvoiceList mengembalikan tx1 (-R1) + 1 invoice dari tablet lain
      final remoteRows = [
        {
          'id': 888,
          'kode': '${tx1.printedKode}-R1',
          'store': 'Outlet Tebet',
          'store_id': 10,
          'tanggal': '2026-12-15 10:00:00',
          'created_date': '2026-12-15 10:00:00',
          'gross': 50000.0,
          'diskon': 0.0,
          'total': 50000.0,
          'bayar': 50000.0,
          'kembalian': 0.0,
          'cara_bayar': 'Cash',
          'sales_tipe': 'Dine In',
          'channel_id': 1,
          'kasir': 'Kasir Rina',
          'status': '',
        },
        {
          'id': 889,
          'kode': 'TBT261215.B00001',
          'store': 'Outlet Tebet',
          'store_id': 10,
          'tanggal': '2026-12-15 10:02:00',
          'created_date': '2026-12-15 10:02:00',
          'gross': 25000.0,
          'diskon': 0.0,
          'total': 25000.0,
          'bayar': 25000.0,
          'kembalian': 0.0,
          'cara_bayar': 'QRIS',
          'sales_tipe': 'Dine In',
          'channel_id': 1,
          'kasir': 'Kasir Budi',
          'status': 'REQ VO',
        },
      ];

      final merged = LocalInvoiceHistoryRepository.mergeHybridInvoices(
        localInvoices: localRows,
        remoteInvoices: remoteRows,
      );

      // Total unik harus 3 (tx1 tidak terduplikasi!), REQ VO paling atas
      expect(merged.length, 3);
      expect(merged.first['kode'], 'TBT261215.B00001');
      expect(merged.first['status'], 'REQ VO');

      final renamedRow = merged.firstWhere(
        (m) => m['kode'] == '${tx1.printedKode}-R1',
      );
      expect(renamedRow['is_renamed'], isTrue);
      expect(renamedRow['printed_kode'], tx1.printedKode);
      expect(renamedRow['sync_status'], 'synced_with_warning');
      expect((renamedRow['sync_warnings'] as List).length, 1);

      final pendingRow = merged.firstWhere(
        (m) => m['kode'] == tx2.printedKode,
      );
      expect(pendingRow['sync_status'], 'pending');
      expect(pendingRow['id'], 0);

      // Offline reprint detail lokal untuk tx2
      final detail = await LocalInvoiceHistoryRepository.getLocalInvoiceDetail(
        tx2.localInvoiceId,
      );
      expect(detail, isNotNull);
      expect((detail!['items'] as List).length, 1);
      expect(detail['keterangan'], 'Offline tx 2');
    });
  });

  group('Phase 5 — Sync Monitor, Per-Item Retry, Guard Counts & Backup JSON', () {
    test('retryInvoice & retryNotification reset failed_manual items and sync cleanly',
        () async {
      await LocalCartRepository.addItem(
        storeId: 10,
        organisasiId: 1,
        sku: 'BRN-01',
        salesTipeId: 1,
      );
      await LocalCartRepository.setMember(
        storeId: 10,
        organisasiId: 1,
        salesTipeId: 1,
        memberId: 77,
        memberNama: 'Budi Santoso',
        memberTelp: '081200011122',
        memberEmail: 'budi@example.com',
        activePoint: 50,
      );
      final tx = await LocalCheckoutRepository.commitStandardOfflineCheckout(
        storeId: 10,
        organisasiId: 1,
        userId: 5,
        shiftId: 1,
        salesTipeId: 1,
        salesTipeNama: 'Dine In',
        caraBayarId: 1,
        caraBayarNama: 'Cash',
        isCash: true,
        nominalBayar: 50000,
        ongkir: 0,
        keterangan: '',
        deviceToken: 'dev-token-phase5',
        effectiveNowOverride: DateTime.utc(2026, 12, 15, 3, 10, 0),
      );
      expect(tx.success, isTrue);

      // Paksa status menjadi failed_manual (mis. error struktural sebelumnya)
      await db.update(
        'local_invoices',
        {'sync_status': 'failed_manual', 'last_error': 'Gudang belum aktif'},
        where: 'local_id = ?',
        whereArgs: [tx.localInvoiceId],
      );
      await db.update(
        'local_sync_queue',
        {'status': 'failed_manual', 'last_error': 'Gudang belum aktif'},
        where: 'local_invoice_id = ?',
        whereArgs: [tx.localInvoiceId],
      );

      // Guard summary harus menghitung 1 failed_manual + 2 notif (WA + Email)
      final guardBefore = await LocalSyncMonitorRepository.getUnsyncedSummary(
        storeId: 10,
      );
      expect(guardBefore.unsyncedInvoices, 1);
      expect(guardBefore.failedManualInvoices, 1);
      expect(guardBefore.unsyncedTotal, 50000.0);
      expect(guardBefore.queuedNotifications, 2);

      // Build JSON backup dan verifikasi struktur lengkap
      final backupStr = await LocalSyncMonitorRepository.buildQueueBackupJson(
        storeId: 10,
      );
      final backupJson = jsonDecode(backupStr) as Map<String, dynamic>;
      expect(backupJson['schema'], 'mobile_pos_sync_backup_v1');
      expect((backupJson['invoices'] as List).length, 1);
      expect((backupJson['notification_queue'] as List).length, 2);

      // Retry invoice dari failed_manual → pending
      final retried = await SyncEngine.instance.retryInvoice(
        tx.localInvoiceId,
        triggerImmediateSync: false,
      );
      expect(retried, isTrue);

      final mockDio = _buildMockDio((options, fields) async {
        final action = fields['action'];
        if (action == 'syncOfflineBatch') {
          return _jsonResponse({
            'success': true,
            'server_time_ms': DateTime.now().millisecondsSinceEpoch,
            'results': [
              {
                'success': true,
                'status': 'synced',
                'client_tx_uuid': tx.clientTxUuid,
                'final_kode': tx.printedKode,
                'invoice_id': 9123,
              },
            ],
          });
        }
        if (action == 'kirimWA' || action == 'kirimEmail') {
          return _jsonResponse({'success': true});
        }
        return _jsonResponse({'success': true});
      });

      final runRes = await SyncEngine.instance.syncNow(
        force: true,
        dioOverride: mockDio,
        tokenOverride: 'tok-test',
        isOnlineOverride: true,
      );
      expect(runRes.invoicesSynced, 1);
      expect(runRes.notificationsSent, 2);

      final guardAfter = await LocalSyncMonitorRepository.getUnsyncedSummary(
        storeId: 10,
      );
      expect(guardAfter.hasAnyUnsynced, isFalse);

      // Uji retryNotification pada 1 notif yang gagal
      final notifRows = await db.query('local_notification_queue', limit: 1);
      final notifId = (notifRows.first['id'] as num).toInt();
      await db.update(
        'local_notification_queue',
        {'status': 'failed_manual', 'last_error': 'SMTP error'},
        where: 'id = ?',
        whereArgs: [notifId],
      );
      final notifRetried = await SyncEngine.instance.retryNotification(
        notifId,
        triggerImmediateSync: false,
      );
      expect(notifRetried, isTrue);
      final notifAfter = await db.query(
        'local_notification_queue',
        where: 'id = ?',
        whereArgs: [notifId],
      );
      expect(notifAfter.first['status'], 'queued');
    });

    test('ApiService.normalizeBaseUrl preserves scheme and strips trailing slashes',
        () {
      expect(ApiService.normalizeBaseUrl(null), ApiService.defaultBaseUrl);
      expect(ApiService.normalizeBaseUrl('  '), ApiService.defaultBaseUrl);
      expect(
        ApiService.normalizeBaseUrl('pos2.aibipi.com/api///'),
        'https://pos2.aibipi.com/api',
      );
    });
  });

  group('Phase 5 — Widget Tests (SyncStatusChip, SyncQueueScreen, Pengaturan, Guard Dialog)',
      () {
    testWidgets(
      'SyncStatusChip renders Dev A, badge count, and opens SyncQueueScreen on tap',
      (tester) async {
        await tester.runAsync(() async {
          await LocalCartRepository.addItem(
            storeId: 10,
            organisasiId: 1,
            sku: 'BRN-01',
            salesTipeId: 1,
          );
          await LocalCheckoutRepository.commitStandardOfflineCheckout(
            storeId: 10,
            organisasiId: 1,
            userId: 5,
            shiftId: 1,
            salesTipeId: 1,
            salesTipeNama: 'Dine In',
            caraBayarId: 1,
            caraBayarNama: 'Cash',
            isCash: true,
            nominalBayar: 50000,
            ongkir: 0,
            keterangan: '',
            deviceToken: 'dev-token-phase5',
          );
          await SyncEngine.instance.refreshCounts();
        });
        ConnectivityService.instance.setOnlineForTesting(false);

        await tester.pumpWidget(
          const ProviderScope(
            child: MaterialApp(
              home: Scaffold(
                backgroundColor: Color(0xFF1D273B),
                body: Center(
                  child: SyncStatusChip(
                    deviceCode: 'A',
                    storeId: 10,
                    organisasiId: 1,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(find.text('Dev A'), findsOneWidget);
        expect(find.text('1'), findsOneWidget);

        await tester.tap(find.text('Dev A'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pump();

        expect(find.text('Antrean Sync'), findsOneWidget);
        expect(find.text('Offline-First Aktif'), findsOneWidget);
        expect(find.text('Sync Sekarang'), findsOneWidget);
        expect(find.text('Refresh Master Data'), findsOneWidget);
        expect(find.text('Export Backup JSON'), findsOneWidget);
      },
    );

    testWidgets(
      'SyncQueueScreen exports JSON backup and PengaturanScreen embeds Sync sidebar item',
      (tester) async {
        String? exportedJson;
        String? exportedFileName;

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              home: SyncQueueScreen(
                storeId: 10,
                organisasiId: 1,
                onExportOverride: (jsonStr, fileName) async {
                  exportedJson = jsonStr;
                  exportedFileName = fileName;
                },
              ),
            ),
          ),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pump();

        expect(find.text('Export Backup JSON'), findsOneWidget);
        await tester.tap(find.text('Export Backup JSON'));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pump();

        expect(exportedJson, isNotNull);
        expect(exportedFileName, startsWith('pos_sync_backup_'));
        expect(exportedFileName, endsWith('.json'));

        // Uji sidebar PengaturanScreen membuka SyncQueueScreen embedded
        await tester.pumpWidget(
          const ProviderScope(
            child: MaterialApp(
              home: Scaffold(
                body: PengaturanScreen(
                  outlets: [10],
                  menus: ['konfigurasi/MasterStore'],
                  editable: ['konfigurasi/MasterStore'],
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        expect(find.text('Sync'), findsOneWidget);
        await tester.tap(find.text('Sync'));
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pump();

        expect(find.text('Antrean Sync & Mode Offline'), findsOneWidget);
      },
    );

    testWidgets(
      'showUnsyncedOutboxWarningDialog displays counts and preserves SQLite outbox',
      (tester) async {
        bool? dialogResult;
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: ElevatedButton(
                  onPressed: () async {
                    dialogResult = await showUnsyncedOutboxWarningDialog(
                      context: context,
                      summary: const UnsyncedOutboxSummary(
                        unsyncedInvoices: 2,
                        pendingInvoices: 2,
                        unsyncedTotal: 120000,
                        queuedNotifications: 1,
                      ),
                      actionTitle: 'Keluar — Ada Antrean Belum Sync',
                      confirmLabel: 'Tetap Keluar',
                      explanation: 'Masih ada transaksi lokal.',
                    );
                  },
                  child: const Text('Trigger'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Trigger'));
        await tester.pumpAndSettle();

        expect(
          find.textContaining('2 transaksi lokal belum tersinkronisasi'),
          findsOneWidget,
        );
        expect(
          find.textContaining('Data antrean lokal TIDAK dihapus'),
          findsOneWidget,
        );

        await tester.tap(find.text('Tetap Keluar'));
        await tester.pumpAndSettle();
        expect(dialogResult, isTrue);
      },
    );

    testWidgets(
      'SyncStatusChip displays ! badge on authRequired and SyncQueueScreen shows -R1 warning detail',
      (tester) async {
        await tester.runAsync(() async {
          await LocalCartRepository.addItem(
            storeId: 10,
            organisasiId: 1,
            sku: 'BRN-01',
            salesTipeId: 1,
          );
          final tx = await LocalCheckoutRepository.commitStandardOfflineCheckout(
            storeId: 10,
            organisasiId: 1,
            userId: 5,
            shiftId: 1,
            salesTipeId: 1,
            salesTipeNama: 'Dine In',
            caraBayarId: 1,
            caraBayarNama: 'Cash',
            isCash: true,
            nominalBayar: 50000,
            ongkir: 0,
            keterangan: '',
            deviceToken: 'dev-token-phase5',
            effectiveNowOverride: DateTime.utc(2026, 12, 15, 4, 0, 0),
          );
          await db.update(
            'local_invoices',
            {
              'server_kode': '${tx.printedKode}-R1',
              'sync_status': 'synced_with_warning',
              'sync_warnings': jsonEncode([
                {
                  'code': 'DUPLICATE_CODE_RENAMED',
                  'message': 'Bentrok kode: disimpan sebagai ${tx.printedKode}-R1',
                },
              ]),
            },
            where: 'local_id = ?',
            whereArgs: [tx.localInvoiceId],
          );
          await db.update(
            'local_sync_queue',
            {'status': 'synced'},
            where: 'local_invoice_id = ?',
            whereArgs: [tx.localInvoiceId],
          );
          await SyncEngine.instance.refreshCounts();
        });

        SyncEngine.instance.markAuthRequired('Token expired');

        await tester.pumpWidget(
          const ProviderScope(
            child: MaterialApp(
              home: Scaffold(
                backgroundColor: Color(0xFF1D273B),
                body: Center(
                  child: SyncStatusChip(deviceCode: 'A', storeId: 10),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(find.text('Dev A'), findsOneWidget);
        expect(find.text('!'), findsOneWidget);

        // Buka SyncQueueScreen dan lihat warning -R1 + banner Login Ulang
        await tester.pumpWidget(
          const ProviderScope(
            child: MaterialApp(
              home: SyncQueueScreen(storeId: 10, organisasiId: 1),
            ),
          ),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pump();

        expect(find.text('Login Ulang'), findsOneWidget);
        final warningFinder = find.textContaining('Rename -R1');
        await tester.scrollUntilVisible(
          warningFinder,
          250,
          scrollable: find.byType(Scrollable).first,
        );
        expect(warningFinder, findsOneWidget);

        await tester.tap(warningFinder);
        await tester.pumpAndSettle();

        expect(find.text('DUPLICATE_CODE_RENAMED'), findsOneWidget);
      },
    );
  });
}
