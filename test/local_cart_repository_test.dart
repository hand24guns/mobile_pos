import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_pos/local/engines/local_discount_engine.dart';
import 'package:mobile_pos/local/engines/local_package_formatter.dart';
import 'package:mobile_pos/local/local_cart_repository.dart';
import 'package:mobile_pos/local/local_database.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();

  late Database db;
  final fixedNow = DateTime.utc(2026, 12, 14, 5, 0, 0); // 12:00 WIB

  Future<void> seedMaster() async {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    await db.insert('local_store_config', {
      'store_id': 5,
      'organisasi_id': 2,
      'kode': 'TBT',
      'nama': 'Outlet Tebet',
      'tax': 11,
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

    await db.insert('local_categories', {
      'store_id': 5,
      'dim_jnsproduk_id': 10,
      'kode': 'CAKE',
      'nama': 'Cake',
    });

    // Produk normal + gift-eligible
    await db.insert('local_products', {
      'store_id': 5,
      'dim_produk_id': 101,
      'kode': 'BRW-01',
      'nama': 'Brownies Classic',
      'dim_jnsproduk_id': 10,
      'image': 'brownies.webp',
      'image_url': 'https://cdn.test/brownies.webp?w=200',
      'is_package': 0,
      'is_gift': 1,
      'hpj': 50000,
    });

    // Produk package
    await db.insert('local_products', {
      'store_id': 5,
      'dim_produk_id': 102,
      'kode': 'PKG-01',
      'nama': 'Paket Kopi',
      'dim_jnsproduk_id': 10,
      'image': 'kopi.webp',
      'image_url': 'https://cdn.test/kopi.webp?w=200',
      'is_package': 1,
      'is_gift': 0,
      'hpj': 30000,
    });

    // Pre-resolved prices: channel 1 = Walk In, channel 2 = GoFood
    for (final row in [
      {'dim_produk_id': 101, 'dim_salestipe_id': 0, 'harga': 50000.0},
      {'dim_produk_id': 101, 'dim_salestipe_id': 1, 'harga': 50000.0},
      {'dim_produk_id': 101, 'dim_salestipe_id': 2, 'harga': 60000.0},
      {'dim_produk_id': 102, 'dim_salestipe_id': 0, 'harga': 30000.0},
      {'dim_produk_id': 102, 'dim_salestipe_id': 1, 'harga': 30000.0},
      {'dim_produk_id': 102, 'dim_salestipe_id': 2, 'harga': 38000.0},
    ]) {
      await db.insert('local_product_prices', {'store_id': 5, ...row});
    }

    // Package isian & addon (1 grup single + 1 grup multiple)
    for (final row in [
      {'m_package_isian_id': 1, 'nama': 'Arabica'},
      {'m_package_isian_id': 2, 'nama': 'Robusta'},
    ]) {
      await db.insert('local_package_isian', {
        'store_id': 5,
        'dim_produk_id': 102,
        ...row,
      });
    }
    for (final row in [
      {
        'm_package_addon_id': 11,
        'nama': 'Less Sugar',
        'harga_tambah': 0.0,
        'grup': 'gula',
        'grup_label': 'Gula',
        'tipe_pilihan': 'single',
      },
      {
        'm_package_addon_id': 12,
        'nama': 'Normal Sugar',
        'harga_tambah': 0.0,
        'grup': 'gula',
        'grup_label': 'Gula',
        'tipe_pilihan': 'single',
      },
      {
        'm_package_addon_id': 21,
        'nama': 'Oat Milk',
        'harga_tambah': 7000.0,
        'grup': 'extra',
        'grup_label': 'Extra',
        'tipe_pilihan': 'multiple',
      },
      {
        'm_package_addon_id': 22,
        'nama': 'Extra Shot',
        'harga_tambah': 5000.0,
        'grup': 'extra',
        'grup_label': 'Extra',
        'tipe_pilihan': 'multiple',
      },
    ]) {
      await db.insert('local_package_addons', {
        'store_id': 5,
        'dim_produk_id': 102,
        ...row,
      });
    }

    // Promo aktif 10% pada BRW-01
    await db.insert('local_promos', {
      'store_id': 5,
      'tr_promo_id': 7,
      'nmpromo': 'Promo Brownies 10%',
      'tgl_awal': '2026-12-01',
      'tgl_akhir': '2026-12-31',
      'diskon_persen': 10.0,
      'diskon_nominal': 0.0,
    });
    await db.insert('local_promo_items', {
      'store_id': 5,
      'tr_promo_id': 7,
      'dim_produk_id': 101,
    });

    // Member cache
    await db.insert('local_members', {
      'organisasi_id': 2,
      'dim_bp_id': 501,
      'kode': '0811112222',
      'nama': 'Budi Santoso',
      'telp': '0811112222',
      'email': 'budi@mail.com',
      'diskon_grupbp': 5.0,
      'active_point': 150,
    });
  }

  setUp(() async {
    db = await databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: LocalDatabase.schemaVersion,
        onConfigure: LocalDatabase.configureDatabase,
        onCreate: (database, version) => LocalDatabase.createSchemaV1(database),
      ),
    );
    LocalDatabase.instance.setTestDatabase(db);
    await seedMaster();
  });

  tearDown(() async {
    await LocalDatabase.instance.closeAndResetForTesting();
  });

  test('image grid, product search, package add/edit/merge & channel recalc work offline',
      () async {
    // 1. Image products Walk In vs GoFood
    final walkInGrid = await LocalCartRepository.getImageProducts(
      storeId: 5,
      salesTipeId: 1,
    );
    expect(walkInGrid, hasLength(1));
    final walkInProds = walkInGrid.first['produk'] as List;
    expect(walkInProds.firstWhere((p) => p['kode'] == 'BRW-01')['hpj'], 50000.0);

    final goFoodGrid = await LocalCartRepository.getImageProducts(
      storeId: 5,
      salesTipeId: 2,
    );
    final goFoodProds = goFoodGrid.first['produk'] as List;
    expect(goFoodProds.firstWhere((p) => p['kode'] == 'BRW-01')['hpj'], 60000.0);

    // 2. checkPackage builds exact PackageDialog contract
    final pkgData = await LocalCartRepository.checkPackage(
      storeId: 5,
      salesTipeId: 1,
      sku: 'PKG-01',
    );
    expect(pkgData['is_package'], isTrue);
    expect(pkgData['hpj'], 30000.0);
    expect((pkgData['isian'] as List).length, 2);
    final addonGroups = pkgData['addon_groups'] as Map;
    expect(addonGroups.keys, containsAll(['gula', 'extra']));
    expect(addonGroups['gula']['tipe_pilihan'], 'single');

    // 3. Add package #1: Arabica + Less Sugar (0) + Oat Milk (7000) -> hpj = 37.000
    final pkgAdd1 = await LocalCartRepository.addPackage(
      storeId: 5,
      organisasiId: 2,
      sku: 'PKG-01',
      salesTipeId: 1,
      isianDipilih: [
        {'id': 1, 'nama': 'Arabica'},
      ],
      addonDipilih: [
        {'id': 11, 'nama': 'Less Sugar', 'harga': 0.0},
        {'id': 21, 'nama': 'Oat Milk', 'harga': 7000.0},
      ],
      keterangan: 'Es dikit',
      nowOverride: fixedNow,
    );
    expect(pkgAdd1.success, isTrue);
    expect(pkgAdd1.snapshot!.items, hasLength(1));
    final row1 = pkgAdd1.snapshot!.items.first;
    expect(row1.nama, 'Paket Kopi [Arabica] + Oat Milk');
    expect(row1.hpj, 37000.0);
    expect(row1.packageAddonHarga, 7000.0);
    expect(row1.qty, 1);

    // 4. Add package identical combo -> merges qty to 2
    final pkgAddDup = await LocalCartRepository.addPackage(
      storeId: 5,
      organisasiId: 2,
      sku: 'PKG-01',
      salesTipeId: 1,
      isianDipilih: [
        {'id': 1, 'nama': 'Arabica'},
      ],
      addonDipilih: [
        {'id': 11, 'nama': 'Less Sugar', 'harga': 0.0},
        {'id': 21, 'nama': 'Oat Milk', 'harga': 7000.0},
      ],
      nowOverride: fixedNow,
    );
    expect(pkgAddDup.snapshot!.items, hasLength(1));
    expect(pkgAddDup.snapshot!.items.first.qty, 2);

    // 5. Add package different combo -> creates second row (Robusta + Extra Shot 5000 = 35.000)
    final pkgAdd2 = await LocalCartRepository.addPackage(
      storeId: 5,
      organisasiId: 2,
      sku: 'PKG-01',
      salesTipeId: 1,
      isianDipilih: [
        {'id': 2, 'nama': 'Robusta'},
      ],
      addonDipilih: [
        {'id': 22, 'nama': 'Extra Shot', 'harga': 5000.0},
      ],
      nowOverride: fixedNow,
    );
    expect(pkgAdd2.snapshot!.items, hasLength(2));
    final row2 = pkgAdd2.snapshot!.items[1];
    expect(row2.hpj, 35000.0);

    // 6. Edit row2 to match row1 -> merges into 1 row with qty 3!
    final editMerge = await LocalCartRepository.editPackage(
      storeId: 5,
      organisasiId: 2,
      itemId: row2.id,
      sku: 'PKG-01',
      oldPackagesNotes: row2.packagesNotes!,
      salesTipeId: 1,
      isianDipilih: [
        {'id': 1, 'nama': 'Arabica'},
      ],
      addonDipilih: [
        {'id': 11, 'nama': 'Less Sugar', 'harga': 0.0},
        {'id': 21, 'nama': 'Oat Milk', 'harga': 7000.0},
      ],
      nowOverride: fixedNow,
    );
    expect(editMerge.success, isTrue);
    expect(editMerge.snapshot!.items, hasLength(1));
    expect(editMerge.snapshot!.items.single.qty, 3);

    // 7. Recalculate channel to GoFood (base 38.000 + addon 7.000 = 45.000)
    final chRes = await LocalCartRepository.recalculateChannel(
      storeId: 5,
      organisasiId: 2,
      salesTipeId: 2,
      nowOverride: fixedNow,
    );
    expect(chRes.success, isTrue);
    expect(chRes.snapshot!.items.single.hpj, 45000.0);
    expect(chRes.snapshot!.summary.total, 135000.0);

    // 8. Parse package IDs back for edit prefill
    final parsed = LocalPackageFormatter.parseSelectedIds(
      chRes.snapshot!.items.single.packagesNotes,
    );
    expect(parsed.isianIds, {1});
    expect(parsed.addonIds, {11, 21});
  });

  test('member search/upsert, gift row, voucher auto-release & loyalty estimation work locally',
      () async {
    // 1. Add BRW-01 (50.000, promo 10% -> 45.000) and PKG-01 (30.000, normal)
    await LocalCartRepository.addItem(
      storeId: 5,
      organisasiId: 2,
      sku: 'BRW-01',
      salesTipeId: 1,
      nowOverride: fixedNow,
    );
    await LocalCartRepository.addItem(
      storeId: 5,
      organisasiId: 2,
      sku: 'PKG-01',
      salesTipeId: 1,
      nowOverride: fixedNow,
    );

    // 2. Add separate gift row of BRW-01 via insertItemNewRow
    final giftRes = await LocalCartRepository.insertItemNewRow(
      storeId: 5,
      organisasiId: 2,
      sku: 'BRW-01',
      salesTipeId: 1,
      qty: 3, // harus dikunci menjadi 1
      isFree: true,
      reason: 'Mendekati ED',
      nowOverride: fixedNow,
    );
    expect(giftRes.success, isTrue);
    expect(giftRes.snapshot!.items, hasLength(3));
    final giftItem = giftRes.snapshot!.items.last;
    expect(giftItem.isFree, isTrue);
    expect(giftItem.qty, 1);
    expect(giftItem.subtotal, 0.0);

    // Menambah gift kedua harus ditolak
    final secondGift = await LocalCartRepository.insertItemNewRow(
      storeId: 5,
      organisasiId: 2,
      sku: 'BRW-01',
      salesTipeId: 1,
      isFree: true,
      reason: 'Sample / Promosi',
      nowOverride: fixedNow,
    );
    expect(secondGift.success, isFalse);

    // 3. Search member offline & select Budi (diskon grup 5%, 150 poin)
    final foundMembers = await LocalCartRepository.searchMembers(
      organisasiId: 2,
      storeId: 5,
      keyword: 'budi',
    );
    expect(foundMembers, hasLength(1));
    expect(foundMembers.first['point'], 150);

    final memRes = await LocalCartRepository.setMember(
      storeId: 5,
      organisasiId: 2,
      salesTipeId: 1,
      memberId: 501,
      nowOverride: fixedNow,
    );
    expect(memRes.success, isTrue);
    final snap1 = memRes.snapshot!;
    // BRW-01 tetap pakai promo 10% (45.000), PKG-01 pakai member 5% (28.500)
    expect(snap1.items[0].diskonSource, 'promo');
    expect(snap1.items[0].subtotal, 45000.0);
    expect(snap1.items[1].diskonSource, 'member');
    expect(snap1.items[1].subtotal, 28500.0);
    // Loyalty: allow_redeem_with_promo = 0, allow_redeem_with_member_disc = 1
    // -> eligibleRedeemSubtotal = 28.500 -> maxRedeemPoints = min(150, 285) = 150
    expect(snap1.loyalty.canRedeem, isTrue);
    expect(snap1.loyalty.eligibleRedeemSubtotal, 28500.0);
    expect(snap1.loyalty.maxRedeemPoints, 150);
    // Earn: floor((45000 + 28500) / 10000) = 7 poin
    expect(snap1.loyalty.pointsEarned, 7);

    // 4. Apply validated voucher (min 70.000, 20% off) -> paidGross = 80.000 OK!
    const voucher = LocalVoucherMeta(
      voucherId: 9,
      kode: 'VIP20',
      discountType: 'percentage',
      discountValue: 20,
      minimalBelanja: 70000,
      tglAwal: '2026-12-01',
      tglAkhir: '2026-12-31',
    );
    final vRes = await LocalCartRepository.applyValidatedVoucher(
      storeId: 5,
      organisasiId: 2,
      salesTipeId: 1,
      voucher: voucher,
      nowOverride: fixedNow,
    );
    expect(vRes.success, isTrue);
    expect(vRes.voucherValid, isTrue);
    expect(vRes.snapshot!.items[0].diskonSource, 'voucher');
    expect(vRes.snapshot!.items[1].diskonSource, 'voucher');
    // allow_redeem_with_voucher = 0 -> redeem terblokir
    expect(vRes.snapshot!.loyalty.canRedeem, isFalse);

    // 5. Hapus PKG-01 -> paidGross turun jadi 50.000 < 70.000 -> voucher auto-dilepas!
    final delRes = await LocalCartRepository.deleteItem(
      storeId: 5,
      organisasiId: 2,
      itemId: snap1.items[1].id,
      nowOverride: fixedNow,
    );
    expect(delRes.success, isTrue);
    expect(delRes.voucherRemoved, isTrue);
    expect(delRes.removedVoucherKode, 'VIP20');
    expect(delRes.snapshot!.meta.voucherKode, '');
    expect(delRes.snapshot!.items[0].diskonSource, 'promo');

    // 6. Upsert member baru -> langsung bisa dicari lokal
    await LocalCartRepository.upsertMember(
      organisasiId: 2,
      memberId: 502,
      nama: 'Siti Rahma',
      telp: '0855556666',
      email: 'siti@mail.com',
    );
    final newMemSearch = await LocalCartRepository.searchMembers(
      organisasiId: 2,
      storeId: 5,
      keyword: '085555',
    );
    expect(newMemSearch, hasLength(1));
    expect(newMemSearch.first['nama'], 'Siti Rahma');
  });
}
