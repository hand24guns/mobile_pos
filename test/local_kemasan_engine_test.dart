import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_pos/local/engines/local_kemasan_engine.dart';
import 'package:mobile_pos/local/local_cart_repository.dart';
import 'package:mobile_pos/local/local_database.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  group('LocalKemasanEngine — parity functions_kemasan.php', () {
    const options = [
      LocalKemasanOption(
        kemasanProdukId: 901,
        kode: 'BOX-S',
        nama: 'Box Kecil',
        isActive: true,
        stok: 50,
      ),
      LocalKemasanOption(
        kemasanProdukId: 902,
        kode: 'BOX-L',
        nama: 'Box Besar',
        isActive: true,
        stok: 20,
      ),
      LocalKemasanOption(
        kemasanProdukId: 903,
        kode: 'BOX-OLD',
        nama: 'Box Nonaktif',
        isActive: false,
        stok: 5,
      ),
    ];

    test('computes ceil(SUM(qty * k.qty)) across multiple products sharing a box',
        () {
      // Produk 101 (qty 3) * 0.25 = 0.75 Box Kecil
      // Produk 102 (qty 2) * 0.25 = 0.50 Box Kecil -> sum = 1.25 -> ceil = 2
      // Produk 102 (qty 2) * 0.50 = 1.00 Box Besar -> ceil = 1
      final auto = LocalKemasanEngine.computeAutoKemasan(
        items: const [
          LocalKemasanCartLine(dimProdukId: 101, qty: 3),
          LocalKemasanCartLine(dimProdukId: 102, qty: 2),
        ],
        mappings: const [
          LocalKemasanMappingRule(
            dimProdukId: 101,
            kemasanProdukId: 901,
            qty: 0.25,
          ),
          LocalKemasanMappingRule(
            dimProdukId: 102,
            kemasanProdukId: 901,
            qty: 0.25,
          ),
          LocalKemasanMappingRule(
            dimProdukId: 102,
            kemasanProdukId: 902,
            qty: 0.5,
          ),
        ],
      );

      expect(auto, {901: 2, 902: 1});
    });

    test('avoids IEEE-754 floating-point over-rounding on exact decimal sums', () {
      // 3 * 0.2 + 2 * 0.2 = 1.0 (not 2); 10 * 0.1 = 1.0 (not 2)
      final auto = LocalKemasanEngine.computeAutoKemasan(
        items: const [
          LocalKemasanCartLine(dimProdukId: 101, qty: 3),
          LocalKemasanCartLine(dimProdukId: 102, qty: 2),
          LocalKemasanCartLine(dimProdukId: 103, qty: 10),
        ],
        mappings: const [
          LocalKemasanMappingRule(
            dimProdukId: 101,
            kemasanProdukId: 901,
            qty: 0.2,
          ),
          LocalKemasanMappingRule(
            dimProdukId: 102,
            kemasanProdukId: 901,
            qty: 0.2,
          ),
          LocalKemasanMappingRule(
            dimProdukId: 103,
            kemasanProdukId: 902,
            qty: 0.1,
          ),
        ],
      );

      expect(auto, {901: 1, 902: 1});
    });

    test('resolves manual override including sentinel (0,0) = tanpa box', () {
      final autoItems = {901: 2};

      // Tanpa override -> auto
      final autoRes = LocalKemasanEngine.resolveFinalKemasan(
        overrideRows: const [],
        autoItems: autoItems,
        options: options,
      );
      expect(autoRes.sumber, 'auto');
      expect(autoRes.isManual, isFalse);
      expect(autoRes.items, {901: 2});
      expect(autoRes.summary, '2x Box Kecil');

      // Override manual "tanpa box" (sentinel kemasan_produk_id = 0, qty = 0)
      final noBoxRes = LocalKemasanEngine.resolveFinalKemasan(
        overrideRows: const [
          LocalKemasanOverrideRow(kemasanProdukId: 0, qty: 0),
        ],
        autoItems: autoItems,
        options: options,
      );
      expect(noBoxRes.sumber, 'manual');
      expect(noBoxRes.isManual, isTrue);
      expect(noBoxRes.items, isEmpty);
      expect(noBoxRes.summary, 'tanpa box');

      // Override manual pilih 1x Box Besar
      final manualRes = LocalKemasanEngine.resolveFinalKemasan(
        overrideRows: const [
          LocalKemasanOverrideRow(kemasanProdukId: 902, qty: 1),
        ],
        autoItems: autoItems,
        options: options,
      );
      expect(manualRes.sumber, 'manual');
      expect(manualRes.items, {902: 1});
      expect(manualRes.summary, '1x Box Besar');
    });

    test('validates manual box choices against active options and merges duplicates',
        () {
      final merged = LocalKemasanEngine.normalizeManualSelection([
        {'id': 901, 'qty': 1},
        {'id': 901, 'qty': 2},
        {'id': 0, 'qty': 5},
        {'id': 902, 'qty': 0},
      ]);
      expect(merged, {901: 3});
      expect(
        LocalKemasanEngine.validateManualSelection(
          normalized: merged,
          options: options,
        ),
        isTrue,
      );

      // Box nonaktif (903) harus ditolak
      expect(
        LocalKemasanEngine.validateManualSelection(
          normalized: {903: 1},
          options: options,
        ),
        isFalse,
      );
    });
  });

  group('LocalCartRepository kemasan override & auto-reset on cart mutation', () {
    sqfliteFfiInit();
    late Database db;

    setUp(() async {
      db = await databaseFactoryFfi.openDatabase(
        inMemoryDatabasePath,
        options: OpenDatabaseOptions(
          version: LocalDatabase.schemaVersion,
          onConfigure: LocalDatabase.configureDatabase,
          onCreate: (database, version) =>
              LocalDatabase.createSchemaV1(database),
        ),
      );
      LocalDatabase.instance.setTestDatabase(db);

      await db.insert('local_store_config', {
        'store_id': 5,
        'organisasi_id': 2,
        'kode': 'TBT',
        'nama': 'Tebet',
        'tax': 0,
        'synced_at': DateTime.now().millisecondsSinceEpoch,
      });
      await db.insert('local_products', {
        'store_id': 5,
        'dim_produk_id': 101,
        'kode': 'P01',
        'nama': 'Kue Coklat',
        'dim_jnsproduk_id': 1,
        'is_package': 0,
        'is_gift': 1,
        'hpj': 25000,
      });
      await db.insert('local_kemasan_mapping', {
        'store_id': 5,
        'dim_produk_id': 101,
        'kemasan_produk_id': 901,
        'qty': 0.5,
      });
      await db.insert('local_kemasan_options', {
        'store_id': 5,
        'kemasan_produk_id': 901,
        'kode': 'BOX-S',
        'nama': 'Box Kecil',
        'isactive': 1,
        'stok': 30,
      });
      await db.insert('local_kemasan_options', {
        'store_id': 5,
        'kemasan_produk_id': 902,
        'kode': 'BOX-L',
        'nama': 'Box Besar',
        'isactive': 1,
        'stok': 15,
      });
    });

    tearDown(() async {
      await LocalDatabase.instance.closeAndResetForTesting();
    });

    test('saves manual override and resets it when item qty changes', () async {
      final addRes = await LocalCartRepository.addItem(
        storeId: 5,
        organisasiId: 2,
        sku: 'P01',
        salesTipeId: 1,
      );
      expect(addRes.success, isTrue);

      // Default auto: 1 * 0.5 -> ceil = 1x Box Kecil
      final autoRes = await LocalCartRepository.getKemasan(storeId: 5);
      expect(autoRes['sumber'], 'auto');
      expect(autoRes['items'], [
        {'kemasan_produk_id': 901, 'qty': 1},
      ]);

      // Override manual ke 2x Box Besar
      final saveRes = await LocalCartRepository.saveKemasanOverride(
        storeId: 5,
        items: [
          {'id': 902, 'qty': 2},
        ],
      );
      expect(saveRes['success'], isTrue);

      final manualRes = await LocalCartRepository.getKemasan(storeId: 5);
      expect(manualRes['sumber'], 'manual');
      expect(manualRes['items'], [
        {'kemasan_produk_id': 902, 'qty': 2},
      ]);

      // setItemFree TIDAK mereset kemasan (parity CartHandler.php)
      final itemId = addRes.snapshot!.items.single.id;
      final freeRes = await LocalCartRepository.setItemFree(
        storeId: 5,
        organisasiId: 2,
        itemId: itemId,
        isFree: true,
        reason: 'Sample / Promosi',
      );
      expect(freeRes.kemasanReset, isFalse);
      final stillManual = await LocalCartRepository.getKemasan(storeId: 5);
      expect(stillManual['sumber'], 'manual');

      // Kembalikan ke normal lalu ubah qty -> override otomatis direset!
      await LocalCartRepository.setItemFree(
        storeId: 5,
        organisasiId: 2,
        itemId: itemId,
        isFree: false,
      );
      final qtyRes = await LocalCartRepository.updateQty(
        storeId: 5,
        organisasiId: 2,
        itemId: itemId,
        qty: 3,
      );
      expect(qtyRes.success, isTrue);
      expect(qtyRes.kemasanReset, isTrue);

      // Hitungan balik ke auto: 3 * 0.5 = 1.5 -> ceil = 2x Box Kecil
      final afterReset = await LocalCartRepository.getKemasan(storeId: 5);
      expect(afterReset['sumber'], 'auto');
      expect(afterReset['items'], [
        {'kemasan_produk_id': 901, 'qty': 2},
      ]);
    });
  });
}
