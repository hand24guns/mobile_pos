import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

/// Database SQLite lokal (ACID, WAL mode) untuk layer Offline-First Mobile POS.
///
/// Seluruh inisialisasi dibungkus try/catch defensif: apabila storage perangkat
/// bermasalah (penuh / corrupt / izin), [isAvailable] bernilai `false` tanpa
/// pernah membuat aplikasi crash — kasir tetap dapat memakai mode Online Eksisting.
class LocalDatabase {
  LocalDatabase._();

  static final LocalDatabase instance = LocalDatabase._();

  static const String dbFileName = 'mobile_pos_offline.db';
  static const int schemaVersion = 2;

  Database? _db;
  Future<Database?>? _initFuture;
  bool _isAvailable = false;
  String? _lastInitError;

  bool get isAvailable => _isAvailable && _db != null && _db!.isOpen;
  String? get lastInitError => _lastInitError;
  Database? get databaseOrNull => (_db != null && _db!.isOpen) ? _db : null;

  /// Membuka atau mengembalikan instance SQLite yang sudah aktif.
  /// Aman dipanggil berulang kali maupun secara paralel saat startup.
  Future<Database?> ensureInitialized() async {
    if (_db != null && _db!.isOpen) {
      _isAvailable = true;
      return _db;
    }

    if (_initFuture != null) {
      return _initFuture;
    }

    _initFuture = _openInternal();
    final result = await _initFuture;
    if (result == null) {
      _initFuture = null;
    }
    return result;
  }

  Future<Database?> _openInternal() async {
    try {
      final dbDir = await getDatabasesPath();
      final dbPath = p.join(dbDir, dbFileName);

      final db = await openDatabase(
        dbPath,
        version: schemaVersion,
        onConfigure: configureDatabase,
        onCreate: (Database db, int version) async {
          await createSchemaV1(db);
          await upgradeV1ToV2(db);
        },
        onUpgrade: (Database db, int oldVersion, int newVersion) async {
          if (oldVersion < 2) {
            await upgradeV1ToV2(db);
          }
        },
      );

      _db = db;
      _isAvailable = true;
      _lastInitError = null;
      return db;
    } catch (e, st) {
      _db = null;
      _isAvailable = false;
      _lastInitError = e.toString();
      debugPrint('[LocalDatabase] Gagal inisialisasi SQLite: $e\n$st');
      return null;
    }
  }

  /// Konfigurasi PRAGMA per koneksi (WAL mode + foreign keys).
  /// Menggunakan `rawQuery` untuk PRAGMA yang mengembalikan baris hasil agar
  /// kompatibel di semua versi SQLite Android.
  static Future<void> configureDatabase(Database db) async {
    try {
      await db.execute('PRAGMA foreign_keys = ON');
    } catch (e) {
      debugPrint('[LocalDatabase] PRAGMA foreign_keys skipped: $e');
    }
    try {
      await db.rawQuery('PRAGMA journal_mode = WAL');
    } catch (e) {
      debugPrint('[LocalDatabase] PRAGMA journal_mode=WAL skipped: $e');
    }
    try {
      await db.rawQuery('PRAGMA synchronous = NORMAL');
    } catch (e) {
      debugPrint('[LocalDatabase] PRAGMA synchronous=NORMAL skipped: $e');
    }
  }

  /// Membuat seluruh tabel & indeks schema v1.
  /// Dipakai baik di `onCreate` produksi maupun unit test (`sqflite_common_ffi`).
  static Future<void> createSchemaV1(Database db) async {
    final batch = db.batch();

    // ── App Metadata (clock offset, high-water mark, dsb.) ──
    batch.execute('''
      CREATE TABLE IF NOT EXISTS local_app_meta (
        meta_key TEXT PRIMARY KEY,
        meta_value TEXT,
        updated_at INTEGER NOT NULL
      )
    ''');

    // ── Device Identity & Counter ──
    batch.execute('''
      CREATE TABLE IF NOT EXISTS local_device_config (
        base_url TEXT NOT NULL DEFAULT '',
        store_id INTEGER NOT NULL,
        organisasi_id INTEGER NOT NULL DEFAULT 0,
        device_id INTEGER NOT NULL DEFAULT 0,
        device_token TEXT NOT NULL,
        android_id TEXT,
        device_code TEXT NOT NULL,
        device_name TEXT,
        store_kode TEXT NOT NULL,
        offline_first_enabled INTEGER NOT NULL DEFAULT 0,
        is_active INTEGER NOT NULL DEFAULT 1,
        reclaimed INTEGER NOT NULL DEFAULT 0,
        last_registered_at INTEGER NOT NULL,
        last_snapshot_at INTEGER,
        snapshot_hash TEXT,
        PRIMARY KEY (base_url, store_id)
      )
    ''');

    batch.execute('''
      CREATE TABLE IF NOT EXISTS local_device_counters (
        base_url TEXT NOT NULL DEFAULT '',
        store_id INTEGER NOT NULL,
        date_ymd TEXT NOT NULL,
        device_code TEXT NOT NULL,
        last_series INTEGER NOT NULL DEFAULT 0,
        updated_at INTEGER NOT NULL,
        PRIMARY KEY (base_url, store_id, date_ymd, device_code)
      )
    ''');

    // ── Store & Konfigurasi Outlet ──
    batch.execute('''
      CREATE TABLE IF NOT EXISTS local_stores (
        store_id INTEGER PRIMARY KEY,
        organisasi_id INTEGER NOT NULL DEFAULT 0,
        kode TEXT NOT NULL DEFAULT '',
        nama TEXT NOT NULL DEFAULT '',
        dim_zona_id INTEGER,
        zona_kode TEXT NOT NULL DEFAULT '',
        zona_nama TEXT NOT NULL DEFAULT '',
        updated_at INTEGER NOT NULL
      )
    ''');

    batch.execute('''
      CREATE TABLE IF NOT EXISTS local_store_config (
        store_id INTEGER PRIMARY KEY,
        organisasi_id INTEGER NOT NULL,
        kode TEXT NOT NULL,
        nama TEXT NOT NULL,
        alamat TEXT NOT NULL DEFAULT '',
        telp TEXT NOT NULL DEFAULT '',
        npwp TEXT NOT NULL DEFAULT '',
        invoice_note TEXT NOT NULL DEFAULT '',
        tax REAL NOT NULL DEFAULT 0,
        wa INTEGER NOT NULL DEFAULT 0,
        wa_disconnected INTEGER NOT NULL DEFAULT 0,
        logo_file_name TEXT NOT NULL DEFAULT '',
        logo_url TEXT,
        logo_local_path TEXT,
        is_fnb INTEGER NOT NULL DEFAULT 0,
        business_type TEXT NOT NULL DEFAULT 'retail',
        use_kitchen_print INTEGER NOT NULL DEFAULT 0,
        dim_zona_id INTEGER,
        zona_kode TEXT NOT NULL DEFAULT '',
        zona_nama TEXT NOT NULL DEFAULT '',
        is_point INTEGER NOT NULL DEFAULT 0,
        loyalty_config_json TEXT,
        snapshot_hash TEXT,
        synced_at INTEGER NOT NULL
      )
    ''');

    // ── Master Channels, Cara Bayar, Kategori, Produk & Harga Zona ──
    batch.execute('''
      CREATE TABLE IF NOT EXISTS local_channels (
        store_id INTEGER NOT NULL,
        dim_salestipe_id INTEGER NOT NULL,
        organisasi_id INTEGER NOT NULL DEFAULT 0,
        nama TEXT NOT NULL,
        is_default INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY (store_id, dim_salestipe_id)
      )
    ''');

    batch.execute('''
      CREATE TABLE IF NOT EXISTS local_cara_bayar (
        store_id INTEGER NOT NULL,
        dim_carabayar_id INTEGER NOT NULL,
        organisasi_id INTEGER NOT NULL DEFAULT 0,
        nama TEXT NOT NULL,
        PRIMARY KEY (store_id, dim_carabayar_id)
      )
    ''');

    batch.execute('''
      CREATE TABLE IF NOT EXISTS local_categories (
        store_id INTEGER NOT NULL,
        dim_jnsproduk_id INTEGER NOT NULL,
        kode TEXT NOT NULL DEFAULT '',
        nama TEXT NOT NULL,
        PRIMARY KEY (store_id, dim_jnsproduk_id)
      )
    ''');

    batch.execute('''
      CREATE TABLE IF NOT EXISTS local_products (
        store_id INTEGER NOT NULL,
        dim_produk_id INTEGER NOT NULL,
        kode TEXT NOT NULL,
        nama TEXT NOT NULL,
        dim_jnsproduk_id INTEGER NOT NULL DEFAULT 0,
        image TEXT NOT NULL DEFAULT '',
        image_url TEXT,
        is_package INTEGER NOT NULL DEFAULT 0,
        is_gift INTEGER NOT NULL DEFAULT 0,
        isinventory INTEGER NOT NULL DEFAULT 1,
        hpj REAL NOT NULL DEFAULT 0,
        PRIMARY KEY (store_id, dim_produk_id)
      )
    ''');
    batch.execute(
      'CREATE INDEX IF NOT EXISTS idx_local_products_kode ON local_products (store_id, kode)',
    );
    batch.execute(
      'CREATE INDEX IF NOT EXISTS idx_local_products_nama ON local_products (store_id, nama)',
    );
    batch.execute(
      'CREATE INDEX IF NOT EXISTS idx_local_products_cat ON local_products (store_id, dim_jnsproduk_id)',
    );

    batch.execute('''
      CREATE TABLE IF NOT EXISTS local_product_prices (
        store_id INTEGER NOT NULL,
        dim_produk_id INTEGER NOT NULL,
        dim_salestipe_id INTEGER NOT NULL,
        harga REAL NOT NULL DEFAULT 0,
        PRIMARY KEY (store_id, dim_produk_id, dim_salestipe_id)
      )
    ''');

    // ── Master Package Isian & Add-on ──
    batch.execute('''
      CREATE TABLE IF NOT EXISTS local_package_isian (
        store_id INTEGER NOT NULL,
        dim_produk_id INTEGER NOT NULL,
        m_package_isian_id INTEGER NOT NULL,
        nama TEXT NOT NULL,
        PRIMARY KEY (store_id, dim_produk_id, m_package_isian_id)
      )
    ''');

    batch.execute('''
      CREATE TABLE IF NOT EXISTS local_package_addons (
        store_id INTEGER NOT NULL,
        dim_produk_id INTEGER NOT NULL,
        m_package_addon_id INTEGER NOT NULL,
        nama TEXT NOT NULL,
        harga_tambah REAL NOT NULL DEFAULT 0,
        grup TEXT NOT NULL DEFAULT 'extra',
        grup_label TEXT NOT NULL DEFAULT 'Extra',
        tipe_pilihan TEXT NOT NULL DEFAULT 'multiple',
        PRIMARY KEY (store_id, dim_produk_id, m_package_addon_id)
      )
    ''');

    // ── Master Promo ──
    batch.execute('''
      CREATE TABLE IF NOT EXISTS local_promos (
        store_id INTEGER NOT NULL,
        tr_promo_id INTEGER NOT NULL,
        nmpromo TEXT NOT NULL DEFAULT '',
        tgl_awal TEXT NOT NULL,
        tgl_akhir TEXT NOT NULL,
        diskon_persen REAL NOT NULL DEFAULT 0,
        diskon_nominal REAL NOT NULL DEFAULT 0,
        PRIMARY KEY (store_id, tr_promo_id)
      )
    ''');

    batch.execute('''
      CREATE TABLE IF NOT EXISTS local_promo_items (
        store_id INTEGER NOT NULL,
        tr_promo_id INTEGER NOT NULL,
        dim_produk_id INTEGER NOT NULL,
        PRIMARY KEY (store_id, tr_promo_id, dim_produk_id)
      )
    ''');
    batch.execute(
      'CREATE INDEX IF NOT EXISTS idx_local_promo_items_prod ON local_promo_items (store_id, dim_produk_id)',
    );

    // ── Master Kemasan / Box ──
    batch.execute('''
      CREATE TABLE IF NOT EXISTS local_kemasan_mapping (
        store_id INTEGER NOT NULL,
        dim_produk_id INTEGER NOT NULL,
        kemasan_produk_id INTEGER NOT NULL,
        qty REAL NOT NULL DEFAULT 0,
        PRIMARY KEY (store_id, dim_produk_id, kemasan_produk_id)
      )
    ''');

    batch.execute('''
      CREATE TABLE IF NOT EXISTS local_kemasan_options (
        store_id INTEGER NOT NULL,
        kemasan_produk_id INTEGER NOT NULL,
        kode TEXT NOT NULL DEFAULT '',
        nama TEXT NOT NULL,
        isactive INTEGER NOT NULL DEFAULT 1,
        stok INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY (store_id, kemasan_produk_id)
      )
    ''');

    // ── Cache Member (terindeks nama, telp, kode) ──
    batch.execute('''
      CREATE TABLE IF NOT EXISTS local_members (
        organisasi_id INTEGER NOT NULL,
        dim_bp_id INTEGER NOT NULL,
        kode TEXT NOT NULL DEFAULT '',
        nama TEXT NOT NULL DEFAULT '',
        telp TEXT NOT NULL DEFAULT '',
        email TEXT NOT NULL DEFAULT '',
        diskon_grupbp REAL NOT NULL DEFAULT 0,
        active_point INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY (organisasi_id, dim_bp_id)
      )
    ''');
    batch.execute(
      'CREATE INDEX IF NOT EXISTS idx_local_members_nama ON local_members (organisasi_id, nama)',
    );
    batch.execute(
      'CREATE INDEX IF NOT EXISTS idx_local_members_telp ON local_members (organisasi_id, telp)',
    );
    batch.execute(
      'CREATE INDEX IF NOT EXISTS idx_local_members_kode ON local_members (organisasi_id, kode)',
    );

    // ── Keranjang Lokal (Phase 3) ──
    batch.execute('''
      CREATE TABLE IF NOT EXISTS local_cart_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        store_id INTEGER NOT NULL,
        dim_produk_id INTEGER NOT NULL,
        kode TEXT NOT NULL,
        nama TEXT NOT NULL,
        qty INTEGER NOT NULL DEFAULT 1,
        base_hpj REAL NOT NULL DEFAULT 0,
        package_addon_harga REAL NOT NULL DEFAULT 0,
        hpj REAL NOT NULL DEFAULT 0,
        packages_notes TEXT,
        keterangan TEXT,
        diskon_persen REAL NOT NULL DEFAULT 0,
        diskon_nominal REAL NOT NULL DEFAULT 0,
        subtotal REAL NOT NULL DEFAULT 0,
        is_free INTEGER NOT NULL DEFAULT 0,
        free_reason TEXT,
        is_gift_eligible INTEGER NOT NULL DEFAULT 0,
        diskon_source TEXT NOT NULL DEFAULT 'normal',
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL
      )
    ''');
    batch.execute(
      'CREATE INDEX IF NOT EXISTS idx_local_cart_items_store ON local_cart_items (store_id)',
    );

    batch.execute('''
      CREATE TABLE IF NOT EXISTS local_cart_meta (
        store_id INTEGER PRIMARY KEY,
        organisasi_id INTEGER NOT NULL DEFAULT 0,
        sales_tipe_id INTEGER NOT NULL DEFAULT 0,
        member_id INTEGER,
        member_nama TEXT NOT NULL DEFAULT '',
        member_telp TEXT NOT NULL DEFAULT '',
        member_email TEXT NOT NULL DEFAULT '',
        member_diskon_grupbp REAL NOT NULL DEFAULT 0,
        member_active_point INTEGER NOT NULL DEFAULT 0,
        voucher_kode TEXT NOT NULL DEFAULT '',
        voucher_json TEXT,
        redeem_points INTEGER NOT NULL DEFAULT 0,
        ongkir REAL NOT NULL DEFAULT 0,
        keterangan TEXT NOT NULL DEFAULT '',
        updated_at INTEGER NOT NULL
      )
    ''');

    batch.execute('''
      CREATE TABLE IF NOT EXISTS local_cart_kemasan (
        store_id INTEGER NOT NULL,
        kemasan_produk_id INTEGER NOT NULL,
        qty INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY (store_id, kemasan_produk_id)
      )
    ''');

    // ── Transaksi Offline & Outbox Queues (Phase 4 & 5) ──
    batch.execute('''
      CREATE TABLE IF NOT EXISTS local_invoices (
        local_id INTEGER PRIMARY KEY AUTOINCREMENT,
        client_tx_uuid TEXT NOT NULL UNIQUE,
        base_url TEXT NOT NULL DEFAULT '',
        store_id INTEGER NOT NULL,
        organisasi_id INTEGER NOT NULL,
        user_id INTEGER NOT NULL,
        shift_id INTEGER NOT NULL DEFAULT 0,
        device_token TEXT NOT NULL,
        device_code TEXT NOT NULL,
        printed_kode TEXT NOT NULL,
        server_kode TEXT,
        server_invoice_id INTEGER,
        sales_tipe_id INTEGER NOT NULL DEFAULT 0,
        sales_tipe_nama TEXT NOT NULL DEFAULT '',
        cara_bayar_id INTEGER NOT NULL DEFAULT 0,
        cara_bayar_nama TEXT NOT NULL DEFAULT '',
        member_id INTEGER,
        member_nama TEXT NOT NULL DEFAULT '',
        member_telp TEXT NOT NULL DEFAULT '',
        member_email TEXT NOT NULL DEFAULT '',
        voucher_kode TEXT NOT NULL DEFAULT '',
        redeem_points INTEGER NOT NULL DEFAULT 0,
        redeem_discount REAL NOT NULL DEFAULT 0,
        estimated_earn_points INTEGER NOT NULL DEFAULT 0,
        server_earn_points INTEGER,
        gross REAL NOT NULL DEFAULT 0,
        diskon REAL NOT NULL DEFAULT 0,
        ongkir REAL NOT NULL DEFAULT 0,
        dpp REAL NOT NULL DEFAULT 0,
        pajak REAL NOT NULL DEFAULT 0,
        total REAL NOT NULL DEFAULT 0,
        nominal_bayar REAL NOT NULL DEFAULT 0,
        kembalian REAL NOT NULL DEFAULT 0,
        keterangan TEXT NOT NULL DEFAULT '',
        kemasan_sumber TEXT NOT NULL DEFAULT 'auto',
        strict_mode INTEGER NOT NULL DEFAULT 0,
        device_created_at TEXT NOT NULL,
        device_created_at_ms INTEGER NOT NULL,
        sync_status TEXT NOT NULL DEFAULT 'pending',
        sync_warnings TEXT,
        retry_count INTEGER NOT NULL DEFAULT 0,
        next_retry_at INTEGER,
        last_error TEXT,
        synced_at INTEGER,
        payload_json TEXT,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL
      )
    ''');
    batch.execute(
      'CREATE INDEX IF NOT EXISTS idx_local_invoices_store_time ON local_invoices (store_id, device_created_at_ms DESC)',
    );
    batch.execute(
      'CREATE INDEX IF NOT EXISTS idx_local_invoices_status ON local_invoices (sync_status, next_retry_at)',
    );
    batch.execute(
      'CREATE INDEX IF NOT EXISTS idx_local_invoices_printed ON local_invoices (printed_kode)',
    );
    batch.execute(
      'CREATE INDEX IF NOT EXISTS idx_local_invoices_server ON local_invoices (server_kode)',
    );

    batch.execute('''
      CREATE TABLE IF NOT EXISTS local_invoice_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        local_invoice_id INTEGER NOT NULL,
        dim_produk_id INTEGER NOT NULL,
        kode TEXT NOT NULL,
        nama TEXT NOT NULL,
        qty INTEGER NOT NULL,
        hpj REAL NOT NULL,
        package_addon_harga REAL NOT NULL DEFAULT 0,
        packages_notes TEXT,
        keterangan TEXT,
        diskon_persen REAL NOT NULL DEFAULT 0,
        diskon_nominal REAL NOT NULL DEFAULT 0,
        subtotal REAL NOT NULL,
        is_free INTEGER NOT NULL DEFAULT 0,
        free_reason TEXT,
        diskon_source TEXT NOT NULL DEFAULT 'normal'
      )
    ''');
    batch.execute(
      'CREATE INDEX IF NOT EXISTS idx_local_invoice_items_inv ON local_invoice_items (local_invoice_id)',
    );

    batch.execute('''
      CREATE TABLE IF NOT EXISTS local_invoice_kemasan (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        local_invoice_id INTEGER NOT NULL,
        kemasan_produk_id INTEGER NOT NULL,
        nama TEXT NOT NULL DEFAULT '',
        qty INTEGER NOT NULL
      )
    ''');
    batch.execute(
      'CREATE INDEX IF NOT EXISTS idx_local_invoice_kemasan_inv ON local_invoice_kemasan (local_invoice_id)',
    );

    batch.execute('''
      CREATE TABLE IF NOT EXISTS local_sync_queue (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        local_invoice_id INTEGER NOT NULL UNIQUE,
        client_tx_uuid TEXT NOT NULL UNIQUE,
        base_url TEXT NOT NULL DEFAULT '',
        store_id INTEGER NOT NULL,
        status TEXT NOT NULL DEFAULT 'pending',
        retry_count INTEGER NOT NULL DEFAULT 0,
        next_retry_at INTEGER,
        last_error TEXT,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL
      )
    ''');
    batch.execute(
      'CREATE INDEX IF NOT EXISTS idx_local_sync_queue_fifo ON local_sync_queue (status, next_retry_at, id)',
    );

    batch.execute('''
      CREATE TABLE IF NOT EXISTS local_notification_queue (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        local_invoice_id INTEGER NOT NULL,
        client_tx_uuid TEXT NOT NULL,
        base_url TEXT NOT NULL DEFAULT '',
        store_id INTEGER NOT NULL,
        organisasi_id INTEGER NOT NULL,
        channel TEXT NOT NULL,
        recipient TEXT NOT NULL DEFAULT '',
        payload_json TEXT,
        status TEXT NOT NULL DEFAULT 'queued',
        retry_count INTEGER NOT NULL DEFAULT 0,
        next_retry_at INTEGER,
        last_error TEXT,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL
      )
    ''');
    batch.execute(
      'CREATE INDEX IF NOT EXISTS idx_local_notif_queue_fifo ON local_notification_queue (status, next_retry_at, id)',
    );
    batch.execute(
      'CREATE INDEX IF NOT EXISTS idx_local_notif_queue_inv ON local_notification_queue (local_invoice_id)',
    );

    batch.execute('''
      CREATE TABLE IF NOT EXISTS local_print_queue (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        local_invoice_id INTEGER NOT NULL,
        client_tx_uuid TEXT NOT NULL,
        base_url TEXT NOT NULL DEFAULT '',
        store_id INTEGER NOT NULL,
        organisasi_id INTEGER NOT NULL,
        user_id INTEGER NOT NULL,
        print_type TEXT NOT NULL DEFAULT 'customer',
        printed_at TEXT NOT NULL,
        status TEXT NOT NULL DEFAULT 'queued',
        retry_count INTEGER NOT NULL DEFAULT 0,
        next_retry_at INTEGER,
        last_error TEXT,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL
      )
    ''');
    batch.execute(
      'CREATE INDEX IF NOT EXISTS idx_local_print_queue_fifo ON local_print_queue (status, next_retry_at, id)',
    );
    batch.execute(
      'CREATE INDEX IF NOT EXISTS idx_local_print_queue_inv ON local_print_queue (local_invoice_id)',
    );

    await batch.commit(noResult: true);
  }

  /// Helper aditif idempoten: tambahkan kolom hanya jika belum ada di tabel.
  static Future<void> _addColumnIfMissing(
    Database db,
    String table,
    String column,
    String definition,
  ) async {
    final cols = await db.rawQuery('PRAGMA table_info($table)');
    final exists = cols.any(
      (c) => (c['name'] ?? '').toString().toLowerCase() == column.toLowerCase(),
    );
    if (!exists) {
      await db.execute('ALTER TABLE $table ADD COLUMN $column $definition');
    }
  }

  /// Migrasi aditif & idempoten v1 -> v2 (Fase 2B / F2-1):
  /// - Tambah kolom `tipe_promo` di `local_promos` dan `harga_fix` di `local_promo_items`
  ///   agar parity penuh dengan promo fixed_price & nominal backend.
  /// - Tambah `quarantine_id`, `quarantine_status`, `clock_skew_audit_json` di `local_invoices`.
  /// - Tambah tabel `local_series_leases` (reservasi blok 50 nomor dari server)
  ///   dan `local_clock_audit_log` (audit lompatan jam & pemulihan high-water mark).
  static Future<void> upgradeV1ToV2(Database db) async {
    await _addColumnIfMissing(
      db,
      'local_promos',
      'tipe_promo',
      "TEXT NOT NULL DEFAULT 'percentage'",
    );
    await _addColumnIfMissing(
      db,
      'local_promo_items',
      'harga_fix',
      'REAL',
    );
    await _addColumnIfMissing(
      db,
      'local_invoices',
      'quarantine_id',
      'INTEGER',
    );
    await _addColumnIfMissing(
      db,
      'local_invoices',
      'quarantine_status',
      'TEXT',
    );
    await _addColumnIfMissing(
      db,
      'local_invoices',
      'clock_skew_audit_json',
      'TEXT',
    );

    final batch = db.batch();
    batch.execute('''
      CREATE TABLE IF NOT EXISTS local_series_leases (
        base_url TEXT NOT NULL DEFAULT '',
        store_id INTEGER NOT NULL,
        date_ymd TEXT NOT NULL,
        device_code TEXT NOT NULL,
        lease_id INTEGER NOT NULL DEFAULT 0,
        series_start INTEGER NOT NULL DEFAULT 1,
        series_end INTEGER NOT NULL DEFAULT 0,
        block_size INTEGER NOT NULL DEFAULT 50,
        updated_at INTEGER NOT NULL,
        PRIMARY KEY (base_url, store_id, date_ymd, device_code)
      )
    ''');
    batch.execute('''
      CREATE TABLE IF NOT EXISTS local_clock_audit_log (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        event_type TEXT NOT NULL,
        device_ms INTEGER NOT NULL,
        effective_ms INTEGER NOT NULL,
        offset_ms INTEGER NOT NULL,
        high_water_ms INTEGER,
        detail TEXT NOT NULL DEFAULT '',
        created_at INTEGER NOT NULL
      )
    ''');
    batch.execute(
      'CREATE INDEX IF NOT EXISTS idx_local_clock_audit_time ON local_clock_audit_log (created_at DESC)',
    );
    await batch.commit(noResult: true);
  }

  /// Helper untuk inisialisasi schema penuh (v1 + v2) di unit test (`sqflite_common_ffi`).
  static Future<void> createLatestSchema(Database db) async {
    await createSchemaV1(db);
    await upgradeV1ToV2(db);
  }

  /// Helper key-value untuk `local_app_meta` (aman dipanggil walau DB belum siap).
  Future<String?> getMeta(String key) async {
    try {
      final db = await ensureInitialized();
      if (db == null) return null;
      final rows = await db.query(
        'local_app_meta',
        columns: ['meta_value'],
        where: 'meta_key = ?',
        whereArgs: [key],
        limit: 1,
      );
      if (rows.isEmpty) return null;
      return rows.first['meta_value']?.toString();
    } catch (_) {
      return null;
    }
  }

  Future<void> setMeta(String key, String value) async {
    try {
      final db = await ensureInitialized();
      if (db == null) return;
      await db.insert(
        'local_app_meta',
        {
          'meta_key': key,
          'meta_value': value,
          'updated_at': DateTime.now().millisecondsSinceEpoch,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    } catch (_) {}
  }

  /// Inject database in-memory untuk unit test (`sqflite_common_ffi`).
  @visibleForTesting
  void setTestDatabase(Database? db) {
    _db = db;
    _initFuture = null;
    _isAvailable = db != null && db.isOpen;
    _lastInitError = null;
  }

  /// Tutup & reset instance (untuk unit test).
  @visibleForTesting
  Future<void> closeAndResetForTesting() async {
    final current = _db;
    _db = null;
    _initFuture = null;
    _isAvailable = false;
    _lastInitError = null;
    if (current != null && current.isOpen) {
      await current.close();
    }
  }
}
