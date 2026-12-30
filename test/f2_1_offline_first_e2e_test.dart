import 'dart:convert';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:mobile_pos/local/clock_service.dart';
import 'package:mobile_pos/local/device_config_service.dart';
import 'package:mobile_pos/local/engines/local_discount_engine.dart';
import 'package:mobile_pos/local/engines/local_kemasan_engine.dart';
import 'package:mobile_pos/local/engines/local_loyalty_estimator.dart';
import 'package:mobile_pos/local/engines/local_package_formatter.dart';
import 'package:mobile_pos/local/engines/local_pricing_engine.dart';
import 'package:mobile_pos/local/engines/local_summary_engine.dart';
import 'package:mobile_pos/local/local_cart_repository.dart';
import 'package:mobile_pos/local/local_database.dart';
import 'package:mobile_pos/local/local_invoice_number_generator.dart';
import 'package:mobile_pos/local/offline_checkout_service.dart';
import 'package:mobile_pos/local/sync_engine.dart';
import 'package:mobile_pos/models/cart_item.dart';
import 'package:mobile_pos/services/connectivity_service.dart';
import 'package:mobile_pos/services/device_identity_service.dart';
import 'package:mobile_pos/utils/access_control.dart';

class _CapturedCall {
  final String action;
  final Map<String, String> fields;
  _CapturedCall(this.action, this.fields);
}

class _FakeDioAdapter implements HttpClientAdapter {
  final Future<ResponseBody> Function(RequestOptions options, _CapturedCall call)
      handler;
  final List<_CapturedCall> calls = [];

  _FakeDioAdapter(this.handler);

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
    final call = _CapturedCall(fields['action'] ?? '', fields);
    calls.add(call);
    return handler(options, call);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _jsonResponse(Map<String, dynamic> body, {int statusCode = 200}) {
  return ResponseBody.fromString(
    jsonEncode(body),
    statusCode,
    headers: {
      Headers.contentTypeHeader: [Headers.jsonContentType],
    },
  );
}

Future<Database> _openInMemoryV2Db() async {
  final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
  await LocalDatabase.createLatestSchema(db);
  LocalDatabase.instance.setTestDatabase(db);
  return db;
}

Future<void> _seedStoreMaster(Database db) async {
  final nowMs = DateTime.now().millisecondsSinceEpoch;
  await db.insert('local_device_config', {
    'base_url': 'https://pos.aibipi.com/api',
    'store_id': 62,
    'organisasi_id': 76,
    'device_id': 1,
    'device_token': 'dev-tok-a',
    'android_id': 'aabbccdd11223344',
    'device_code': 'A',
    'device_name': 'Samsung Tab',
    'store_kode': 'TBT',
    'offline_first_enabled': 1,
    'is_active': 1,
    'reclaimed': 0,
    'last_registered_at': nowMs,
  });

  // C8: Seed lease blok nomor seri aktif untuk tanggal efektif hari ini & tanggal mock server test (261228)
  final todayYmd = ClockService.formatWibDateYmd(
    ClockService.instance.effectiveNow(),
  );
  for (final ymd in {todayYmd, '261228'}) {
    await LocalInvoiceNumberGenerator.saveSeriesLease(
      db: db,
      storeId: 62,
      baseUrl: 'https://pos.aibipi.com/api',
      lease: SeriesLeaseInfo(
        leaseId: 1,
        dateYmd: ymd,
        deviceCode: 'A',
        seriesStart: 1,
        seriesEnd: 50,
        blockSize: 50,
      ),
    );
  }

  await db.insert('local_store_config', {
    'store_id': 62,
    'organisasi_id': 76,
    'kode': 'TBT',
    'nama': 'Outlet Tebet',
    'alamat': 'Jl. Tebet No. 1',
    'telp': '08123456',
    'npwp': '',
    'invoice_note': 'Terima kasih',
    'tax': 10.0,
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
      'redeem_value_per_point': 1000,
      'allow_redeem_with_promo': 0,
      'allow_redeem_with_voucher': 0,
      'allow_redeem_with_member_disc': 1,
    }),
    'synced_at': nowMs,
  });

  await db.insert('local_products', {
    'store_id': 62,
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
  await db.insert('local_products', {
    'store_id': 62,
    'dim_produk_id': 102,
    'kode': 'GIFT01',
    'nama': 'Sample Brownies',
    'dim_jnsproduk_id': 1,
    'image': '',
    'is_package': 0,
    'is_gift': 1,
    'isinventory': 1,
    'hpj': 15000.0,
  });
  await db.insert('local_products', {
    'store_id': 62,
    'dim_produk_id': 103,
    'kode': 'PKG01',
    'nama': 'Paket Hampers',
    'dim_jnsproduk_id': 1,
    'image': '',
    'is_package': 1,
    'is_gift': 0,
    'isinventory': 1,
    'hpj': 80000.0,
  });

  await db.insert('local_product_prices', {
    'store_id': 62,
    'dim_produk_id': 101,
    'dim_salestipe_id': 4,
    'harga': 50000.0,
  });
  await db.insert('local_product_prices', {
    'store_id': 62,
    'dim_produk_id': 101,
    'dim_salestipe_id': 5,
    'harga': 55000.0,
  });
  await db.insert('local_product_prices', {
    'store_id': 62,
    'dim_produk_id': 103,
    'dim_salestipe_id': 4,
    'harga': 80000.0,
  });

  await db.insert('local_package_isian', {
    'store_id': 62,
    'dim_produk_id': 103,
    'm_package_isian_id': 11,
    'nama': 'Original',
  });
  await db.insert('local_package_addons', {
    'store_id': 62,
    'dim_produk_id': 103,
    'm_package_addon_id': 21,
    'nama': 'Extra Keju',
    'harga_tambah': 10000.0,
    'grup': 'extra',
    'grup_label': 'Extra',
    'tipe_pilihan': 'multiple',
  });

  await db.insert('local_kemasan_options', {
    'store_id': 62,
    'kemasan_produk_id': 501,
    'kode': 'BOX1',
    'nama': 'Box Besar',
    'isactive': 1,
    'stok': 100,
  });
  await db.insert('local_kemasan_mapping', {
    'store_id': 62,
    'dim_produk_id': 101,
    'kemasan_produk_id': 501,
    'qty': 0.5,
  });

  await db.insert('local_members', {
    'organisasi_id': 76,
    'dim_bp_id': 9001,
    'kode': 'MBR01',
    'nama': 'Budi Santoso',
    'telp': '081299998888',
    'email': 'budi@example.com',
    'diskon_grupbp': 0.0,
    'active_point': 50,
  });
}

void main() {
  sqfliteFfiInit();

  tearDown(() async {
    SyncEngine.instance.resetForTesting();
    ClockService.instance.resetForTesting();
    await LocalDatabase.instance.closeAndResetForTesting();
  });

  group('F2-1 Schema Migration v1 -> v2 (Additive & Idempotent)', () {
    test('preserves existing v1 rows and adds v2 columns & tables safely', () async {
      final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      await LocalDatabase.createSchemaV1(db);

      await db.insert('local_promos', {
        'store_id': 62,
        'tr_promo_id': 1,
        'nmpromo': 'Promo Lama',
        'tgl_awal': '2026-12-01',
        'tgl_akhir': '2026-12-31',
        'diskon_persen': 10.0,
        'diskon_nominal': 0.0,
      });

      // Jalankan migrasi 2x untuk pastikan 100% idempoten
      await LocalDatabase.upgradeV1ToV2(db);
      await LocalDatabase.upgradeV1ToV2(db);

      final promos = await db.query('local_promos');
      expect(promos.length, 1);
      expect(promos.first['nmpromo'], 'Promo Lama');
      expect(promos.first['tipe_promo'], 'percentage');

      final tables = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table' AND name IN ('local_series_leases', 'local_clock_audit_log')",
      );
      expect(tables.length, 2);

      await db.close();
    });
  });

  group('F2-1 ClockService Hardening (Decision #9)', () {
    test('rejects corrupted server_time, detects jumps, and gates offline checkout accurately', () async {
      final db = await _openInMemoryV2Db();

      // 1. Belum pernah sync + tahun tidak wajar (2020) -> BLOKIR checkout offline
      final gateBlocked = ClockService.instance.canAllowOfflineCheckout(
        deviceNow: DateTime.utc(2020, 1, 1, 5, 0),
      );
      expect(gateBlocked.allowed, isFalse);
      expect(gateBlocked.blockReason, isNotNull);

      // 2. server_time di luar rentang (2019) ditolak & tercatat di audit log
      await ClockService.instance.syncFromServer(
        serverTimeIso: '2019-05-01T10:00:00+07:00',
        deviceNow: DateTime.utc(2026, 12, 28, 4, 0),
      );
      expect(ClockService.instance.hasSynced, isFalse);
      final auditAfterReject = await db.query('local_clock_audit_log');
      expect(auditAfterReject.any((r) => r['event_type'] == 'REJECTED_SERVER_TIME'), isTrue);

      // 3. Sync waktu server valid (2026-12-28 11:00 WIB)
      final validServer = DateTime.utc(2026, 12, 28, 4, 0);
      await ClockService.instance.syncFromServer(
        serverTimeMs: validServer.millisecondsSinceEpoch,
        deviceNow: validServer,
      );
      expect(ClockService.instance.hasSynced, isTrue);

      // 4. Jika setelah sync jam tablet reset ke 2020: IZINKAN checkout memakai high-water mark + severe audit
      final gateResetAfterSync = ClockService.instance.canAllowOfflineCheckout(
        deviceNow: DateTime.utc(2020, 1, 1, 0, 0),
      );
      expect(gateResetAfterSync.allowed, isTrue);
      expect(gateResetAfterSync.status.isSevere, isTrue);
      expect(gateResetAfterSync.status.usedHighWaterMark, isTrue);
      expect(gateResetAfterSync.status.effectiveWib.year, 2026);
      final auditPayload = ClockService.instance.buildAuditPayload(
        deviceNow: DateTime.utc(2020, 1, 1, 0, 0),
      );
      expect(auditPayload?['is_severe'], isTrue);

      // 5. Deteksi lompatan wall-clock maju > 24 jam tanpa sync
      final jumpForwardStatus = ClockService.instance.evaluateStatus(
        deviceNow: validServer.add(const Duration(hours: 30)),
      );
      expect(jumpForwardStatus.isSevere, isTrue);
      expect(jumpForwardStatus.jumpedForward, isTrue);
    });
  });

  group('F2-1 Series Block Lease & Anti-Collision on Reinstall', () {
    test('saves 50-number lease, jumps block on reclaim, and signals top-up when remaining < 10', () async {
      final db = await _openInMemoryV2Db();

      // Simulasi registerDevice membalas lease blok 51..100 (mis. pasca reclaim)
      final dio = Dio(BaseOptions(baseUrl: 'https://pos.aibipi.com/api'));
      dio.httpClientAdapter = _FakeDioAdapter((opts, call) async {
        if (call.action == 'registerDevice') {
          return _jsonResponse({
            'success': true,
            'device_id': 9,
            'device_code': 'A',
            'store_id': 62,
            'organisasi_id': 76,
            'store_kode': 'TBT',
            'offline_first_enabled': 1,
            'is_active': 1,
            'reclaimed': true,
            'date_ymd': '261228',
            'last_series_today': 50,
            'series_lease': {
              'lease_id': 2,
              'date_ymd': '261228',
              'device_code': 'A',
              'series_start': 51,
              'series_end': 100,
              'block_size': 50,
            },
            'server_time_ms': DateTime.utc(2026, 12, 28, 4, 0).millisecondsSinceEpoch,
          });
        }
        if (call.action == 'reserveDeviceSeriesBlock') {
          return _jsonResponse({
            'success': true,
            'series_lease': {
              'lease_id': 3,
              'date_ymd': '261228',
              'device_code': 'A',
              'series_start': 101,
              'series_end': 150,
              'block_size': 50,
            },
          });
        }
        return _jsonResponse({'success': false});
      });

      final reg = await DeviceConfigService.registerDevice(
        storeId: 62,
        organisasiId: 76,
        dioOverride: dio,
        deviceTokenOverride: 'new-tok-after-reinstall',
        identityOverride: const DeviceIdentity(
          androidId: 'aabbccdd11223344',
          deviceName: 'Tab A',
        ),
      );
      expect(reg.registered, isTrue);
      expect(reg.lastSeriesToday, 50);

      final instant = DateTime.utc(2026, 12, 28, 4, 0);
      late AllocatedInvoiceNumber firstAlloc;
      await db.transaction((txn) async {
        firstAlloc = await LocalInvoiceNumberGenerator.allocateNextNumberInTx(
          txn,
          storeId: 62,
          effectiveNow: instant,
        );
      });
      // Harus mulai dari A00051 (bukan A00001!) -> anti-collision
      expect(firstAlloc.number, 'TBT261228.A00051');
      expect(firstAlloc.needsLeaseTopUp, isFalse);

      // Majukan counter ke 91 (sisa 9 < 10) -> harus menandai needsLeaseTopUp = true
      await LocalInvoiceNumberGenerator.syncCounterAtLeast(
        db: db,
        storeId: 62,
        dateYmd: '261228',
        deviceCode: 'A',
        serverLastSeries: 90,
      );
      late AllocatedInvoiceNumber lowAlloc;
      await db.transaction((txn) async {
        lowAlloc = await LocalInvoiceNumberGenerator.allocateNextNumberInTx(
          txn,
          storeId: 62,
          effectiveNow: instant,
        );
      });
      expect(lowAlloc.number, 'TBT261228.A00091');
      expect(lowAlloc.needsLeaseTopUp, isTrue);

      // Top-up blok berikutnya (101..150)
      final nextLease = await DeviceConfigService.reserveSeriesBlockIfNeeded(
        storeId: 62,
        currentSeries: 91,
        dateYmd: '261228',
        dioOverride: dio,
        deviceTokenOverride: 'new-tok-after-reinstall',
      );
      expect(nextLease?.seriesStart, 101);
      expect(nextLease?.seriesEnd, 150);
    });
  });

  group('F2-1 Pure-Dart Engines Parity (Pricing, Discount, Summary, Kemasan, Loyalty)', () {
    test('LocalDiscountEngine matches 2-pass applyDiskon (fixed_price, nominal, member, capped voucher)', () {
      final nowWib = DateTime.utc(2026, 12, 28, 12, 0);
      const items = [
        // Item 1: package 80k base + 10k addon = 90k, qty 2. Promo fixed_price 70k -> disc (80k-70k)*2 = 20k
        LocalDiscountItemInput(
          rowId: 1,
          produkId: 103,
          qty: 2,
          hpj: 90000,
          packageAddonHarga: 10000,
        ),
        // Item 2: normal 50k, qty 2 = 100k. Voucher 30% = 30k vs member 10% = 10k -> voucher wins, capped at 25k!
        LocalDiscountItemInput(
          rowId: 2,
          produkId: 101,
          qty: 2,
          hpj: 50000,
        ),
        // Item 3: gift item -> subtotal 0, source is_free
        LocalDiscountItemInput(
          rowId: 3,
          produkId: 102,
          qty: 1,
          hpj: 15000,
          isFree: true,
        ),
      ];

      final res = LocalDiscountEngine.compute(
        items: items,
        promosByProduct: {
          103: const [
            LocalPromoRule(
              promoId: 1,
              nama: 'Promo Fix 70k',
              tipePromo: 'fixed_price',
              tglAwal: '2026-12-01',
              tglAkhir: '2026-12-31',
              hargaFix: 70000,
            ),
          ],
        },
        nowWib: nowWib,
        memberDiskonPersen: 10,
        voucher: const LocalVoucherRule(
          kode: 'DISC30',
          discountType: 'percentage',
          discountValue: 30,
          minimalBelanja: 100000,
          maksimalDiscount: 25000,
        ),
      );

      expect(res.voucherValid, isTrue);
      // Item 1: voucher 30% of 180k = 54k > promo 20k -> voucher wins!
      // Both item 1 (180k) and item 2 (100k) win voucher; grossVoucher = 280k; cap = 25k proportional!
      expect(res.byRowId[1]!.diskonSource, 'voucher');
      expect(res.byRowId[2]!.diskonSource, 'voucher');
      expect(res.byRowId[3]!.diskonSource, 'is_free');
      expect(res.byRowId[3]!.subtotal, 0);
      final totalVoucherApplied =
          res.byRowId[1]!.diskonNominal + res.byRowId[2]!.diskonNominal;
      expect(totalVoucherApplied, closeTo(25000, 1.0));
    });

    test('LocalSummaryEngine & LocalKemasanEngine & LocalLoyaltyEstimator match backend formulas', () {
      final items = [
        CartItem(
          id: 1,
          kode: 'SKU01',
          nama: 'Bolu',
          qty: 3,
          hpj: 50000,
          subtotal: 150000,
          diskonSource: 'normal',
        ),
      ];
      // Tax 10% -> taxRate = 1.1 -> dpp = round(110000 / 1.1) = 100000, pajak = 10000
      final sum = LocalSummaryEngine.compute(
        items: [
          CartItem(id: 1, kode: 'A', nama: 'A', qty: 1, hpj: 110000, subtotal: 110000),
        ],
        taxPercent: 10,
      );
      expect(sum.dpp, 100000);
      expect(sum.pajak, 10000);

      // Kemasan ceil(3 * 0.5) = ceil(1.5) = 2 boxes
      final boxes = LocalKemasanEngine.computeAutoKemasan(
        qtyByProduct: const {101: 3},
        mappings: const [
          LocalKemasanMappingRow(produkId: 101, kemasanProdukId: 501, qtyRatio: 0.5),
        ],
      );
      expect(boxes[501], 2);

      // Loyalty estimator: 150.000 / 10.000 = 15 earn points; redeem blocked on promo
      final loy = LocalLoyaltyEstimator.evaluate(
        items: items,
        loyaltyConfig: const {
          'is_active': true,
          'can_earn': true,
          'can_redeem': true,
          'earn_nominal_per_point': 10000,
          'redeem_value_per_point': 1000,
          'allow_redeem_with_promo': 0,
        },
        memberId: 9001,
        memberActivePoints: 50,
        activeVoucher: '',
        requestedRedeemPoints: 10,
      );
      expect(loy['redeem_points'], 10);
      expect(loy['redeem_discount'], 10000);
      expect(loy['points_earned'], 14); // (150k - 10k) / 10k = 14

      // Package canonical key merges regardless of order
      final k1 = LocalPackageFormatter.canonicalKey(
        '{"isian":[{"id":2,"nama":"B"},{"id":1,"nama":"A"}],"addon":[{"id":5,"nama":"X","harga":1000}]}',
      );
      final k2 = LocalPackageFormatter.canonicalKey(
        '{"isian":[{"id":1,"nama":"A"},{"id":2,"nama":"B"}],"addon":[{"id":5,"nama":"X","harga":1000}]}',
      );
      expect(k1, k2);
      expect(
        LocalPricingEngine.resolveBasePrice(
          produkId: 101,
          salesTipeId: 5,
          pricesByProduct: const {101: {4: 50000, 5: 55000}},
          fallbackHpj: 40000,
        ),
        55000,
      );
    });
  });

  group('F2-1 End-to-End Airplane Mode Checkout -> SyncEngine (-R1, Quarantine, 401 Pause, Kill-Switch)', () {
    test('commits ACID offline sale, syncs batch with -R1 propagation to WA/Email/Print, handles quarantine & 401 pause', () async {
      final db = await _openInMemoryV2Db();
      await _seedStoreMaster(db);
      final nowUtc = DateTime.utc(2026, 12, 28, 4, 0);
      await ClockService.instance.syncFromServer(
        serverTimeMs: nowUtc.millisecondsSinceEpoch,
        deviceNow: nowUtc,
      );
      ConnectivityService.instance.setOnlineForTesting(false);

      // 1. Offline: Tambah produk normal + package + gift + member + manual box
      await LocalCartRepository.addItem(
        storeId: 62,
        organisasiId: 76,
        sku: 'SKU01',
        salesTipeId: 4,
      );
      await LocalCartRepository.addPackage(
        storeId: 62,
        organisasiId: 76,
        sku: 'PKG01',
        salesTipeId: 4,
        isianDipilih: const [{'id': 11, 'nama': 'Original'}],
        addonDipilih: const [{'id': 21, 'nama': 'Extra Keju', 'harga': 10000}],
      );
      await LocalCartRepository.addItemNewRow(
        storeId: 62,
        organisasiId: 76,
        sku: 'GIFT01',
        salesTipeId: 4,
        qty: 1,
        isFree: true,
        freeReason: 'Sample / Promosi',
      );
      await LocalCartRepository.setMember(
        storeId: 62,
        organisasiId: 76,
        salesTipeId: 4,
        memberId: 9001,
        nama: 'Budi Santoso',
      );
      final cartSnap = await LocalCartRepository.recalculateAndGetSnapshot(storeId: 62);
      expect(cartSnap.items.length, 3);
      expect(cartSnap.summary.total, 140000); // 50k + (80k+10k) + 0(gift)

      // 2. ACID Checkout offline
      final checkoutRes = await OfflineCheckoutService.commitStandardOfflineCheckout(
        cart: cartSnap,
        storeId: 62,
        organisasiId: 76,
        userId: 10,
        shiftId: 5,
        deviceToken: 'dev-tok-a',
        caraBayarId: 1,
        caraBayarNama: 'Cash',
        salesTipeNama: 'Walk-in',
        ongkir: 5000,
        nominalBayar: 150000,
        keterangan: 'Offline test',
        isCash: true,
        triggerSyncAfter: false,
      );
      expect(checkoutRes.success, isTrue);
      expect(checkoutRes.printedKode, startsWith('TBT'));
      expect(checkoutRes.printedKode, endsWith('.A00001'));
      expect(checkoutRes.kembalian, 5000);

      // Pastikan local_cart_items sudah bersih pasca commit
      final remainingCart = await db.query('local_cart_items');
      expect(remainingCart, isEmpty);

      // Antrekan print log lokal
      await OfflineCheckoutService.enqueuePrintLog(
        localInvoiceId: checkoutRes.localInvoiceId,
        clientTxUuid: checkoutRes.clientTxUuid,
        storeId: 62,
        organisasiId: 76,
        userId: 10,
      );

      // Simulasi kill-switch: matikan offline_first_enabled = 0 -> outbox TETAP harus disync!
      await db.update('local_device_config', {'offline_first_enabled': 0});

      // 3. Reconnect -> SyncEngine upload batch & server balas rename -R1!
      ConnectivityService.instance.setOnlineForTesting(true);
      final renamedKode = '${checkoutRes.printedKode}-R1';
      final adapter = _FakeDioAdapter((opts, call) async {
        if (call.action == 'syncOfflineBatch') {
          return _jsonResponse({
            'success': true,
            'server_time_ms': nowUtc.millisecondsSinceEpoch,
            'results': [
              {
                'success': true,
                'status': 'synced_with_warning',
                'client_tx_uuid': checkoutRes.clientTxUuid,
                'invoice_id': 99901,
                'printed_kode': checkoutRes.printedKode,
                'final_kode': renamedKode,
                'warnings': [
                  {'code': 'DUPLICATE_CODE_RENAMED', 'message': 'Renamed to -R1'},
                ],
                'loyalty': {'point_earned': 14},
              },
            ],
          });
        }
        return _jsonResponse({'success': true});
      });
      final dio = Dio(BaseOptions(baseUrl: 'https://pos.aibipi.com/api'));
      dio.httpClientAdapter = adapter;

      final summary = await SyncEngine.instance.syncNow(dioOverride: dio);
      expect(summary.warningCount, 1);
      expect(summary.unsyncedCount, 0);
      expect(summary.queuedNotifCount, 0);
      expect(summary.queuedPrintCount, 0);

      // Verifikasi kirimWA, kirimEmail, dan trackPrint SEMUA memakai final_kode (-R1)!
      final waCalls = adapter.calls.where((c) => c.action == 'kirimWA').toList();
      final emailCalls = adapter.calls.where((c) => c.action == 'kirimEmail').toList();
      final printCalls = adapter.calls.where((c) => c.action == 'trackPrint').toList();
      expect(waCalls.length, 1);
      expect(waCalls.first.fields['number'], renamedKode);
      expect(emailCalls.length, 1);
      expect(emailCalls.first.fields['number'], renamedKode);
      expect(printCalls.length, 1);
      expect(printCalls.first.fields['kode'], renamedKode);

      // 4. Uji Quarantine & 401 TOKEN_EXPIRED Pause tanpa hapus SQLite
      await LocalCartRepository.addItem(
        storeId: 62,
        organisasiId: 76,
        sku: 'SKU01',
        salesTipeId: 4,
      );
      final snap2 = await LocalCartRepository.recalculateAndGetSnapshot(storeId: 62);
      final tx2 = await OfflineCheckoutService.commitStandardOfflineCheckout(
        cart: snap2,
        storeId: 62,
        organisasiId: 76,
        userId: 10,
        shiftId: 5,
        deviceToken: 'dev-tok-a',
        caraBayarId: 1,
        caraBayarNama: 'Cash',
        salesTipeNama: 'Walk-in',
        ongkir: 0,
        nominalBayar: 50000,
        keterangan: '',
        isCash: true,
        triggerSyncAfter: false,
      );

      // 4a. Server balas 401 TOKEN_EXPIRED -> pause authRequired, SQLite utuh, status kembali pending
      final dio401 = Dio(BaseOptions(baseUrl: 'https://pos.aibipi.com/api'));
      dio401.httpClientAdapter = _FakeDioAdapter((opts, call) async {
        return _jsonResponse(
          {'success': false, 'error_code': 'TOKEN_EXPIRED', 'message': 'Expired'},
          statusCode: 401,
        );
      });
      final sum401 = await SyncEngine.instance.syncNow(dioOverride: dio401);
      expect(sum401.authRequired, isTrue);
      expect(sum401.pendingCount, 1);

      // 4b. Setelah re-auth, server balas quarantined -> status lokal menjadi quarantined & quarantine_id tercatat
      await SyncEngine.instance.onReauthenticated(triggerSyncAfter: false);
      final dioQuar = Dio(BaseOptions(baseUrl: 'https://pos.aibipi.com/api'));
      dioQuar.httpClientAdapter = _FakeDioAdapter((opts, call) async {
        return _jsonResponse({
          'success': true,
          'results': [
            {
              'success': false,
              'status': 'quarantined',
              'quarantined': true,
              'quarantine_id': 77,
              'quarantine_status': 'pending_review',
              'client_tx_uuid': tx2.clientTxUuid,
              'message': 'Masuk karantina review supervisor',
            },
          ],
        });
      });
      final sumQuar = await SyncEngine.instance.syncNow(dioOverride: dioQuar);
      expect(sumQuar.authRequired, isFalse);
      expect(sumQuar.quarantinedCount, 1);
      final qInv = await OfflineCheckoutService.findLocalInvoice(tx2.clientTxUuid);
      expect(qInv?['quarantine_id'], 77);
      expect(qInv?['sync_status'], 'quarantined');
    });

    test('AccessControl.hasOfflineQuarantineReviewAccess is strictly fail-closed', () {
      expect(
        AccessControl.hasOfflineQuarantineReviewAccess(
          const ['PenjualanList'],
          const ['PenjualanList'],
          sessionLoaded: false,
        ),
        isFalse,
      );
      expect(
        AccessControl.hasOfflineQuarantineReviewAccess(
          const ['Penjualan', 'PenjualanList'],
          const [],
          sessionLoaded: true,
        ),
        isFalse,
      );
      expect(
        AccessControl.hasOfflineQuarantineReviewAccess(
          const ['PenjualanList'],
          const ['PenjualanList'],
          sessionLoaded: true,
        ),
        isTrue,
      );
      expect(
        AccessControl.hasOfflineQuarantineReviewAccess(
          const ['konfigurasi/MasterStore'],
          const ['konfigurasi/MasterStore'],
          sessionLoaded: true,
        ),
        isTrue,
      );
    });
  });
}
