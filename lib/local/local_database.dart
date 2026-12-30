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
  static const int schemaVersion = 4;

  /// F3-8: TTL cache member lokal (7 hari) & retensi log notif `sent` (7 hari).
  static const int memberCacheTtlDays = 7;
  static const int sentNotifRetentionDays = 7;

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
          await upgradeV2ToV3(db);
          await upgradeV3ToV4(db);
        },
        onUpgrade: (Database db, int oldVersion, int newVersion) async {
          if (oldVersion < 2) {
            await upgradeV1ToV2(db);
          }
          if (oldVersion < 3) {
            await upgradeV2ToV3(db);
          }
          if (oldVersion < 4) {
            await upgradeV3ToV4(db);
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

  /// Helper masking email (parity backend `posMaskEmail` — F2).
  static String maskEmail(String raw) {
    final clean = raw.trim();
    if (clean.isEmpty || !clean.contains('@')) return '';
    if (clean.contains('***')) return clean;
    final idx = clean.indexOf('@');
    final local = clean.substring(0, idx).trim();
    final domain = clean.substring(idx + 1).trim();
    if (local.isEmpty || domain.isEmpty) return '';
    final maskedLocal = local.length <= 1
        ? '*'
        : (local.length == 2
            ? '${local[0]}*'
            : '${local[0]}***${local[local.length - 1]}');
    final dotPos = domain.lastIndexOf('.');
    String maskedDom;
    if (dotPos > 0) {
      final domName = domain.substring(0, dotPos);
      final domTld = domain.substring(dotPos);
      maskedDom =
          '${domName.length <= 1 ? '*' : '${domName[0]}***'}$domTld';
    } else {
      maskedDom = domain.length <= 1 ? '*' : '${domain[0]}***';
    }
    return '$maskedLocal@$maskedDom';
  }

  /// Helper masking nomor telepon / WA (parity backend `posMaskPhone` — F2).
  static String maskPhone(String raw) {
    final clean = raw.trim();
    if (clean.isEmpty) return '';
    if (clean.contains('*')) return clean;
    final len = clean.length;
    if (len <= 4) return '*' * len;
    if (len <= 7) {
      return '${clean.substring(0, 2)}${'*' * (len - 4)}${clean.substring(len - 2)}';
    }
    final stars = (len - 7).clamp(1, 5);
    return '${clean.substring(0, 4)}${'*' * stars}${clean.substring(len - 3)}';
  }

  /// Ambil 4 digit terakhir nomor HP untuk pencarian offline terbatas (F2).
  static String extractPhoneLast4(String raw) {
    final digits = raw.replaceAll(RegExp(r'\D+'), '');
    if (digits.length < 4) return '';
    return digits.substring(digits.length - 4);
  }

  /// Migrasi aditif & idempoten v2 -> v3 (Fase 2.5 Gelombang 2 — F2 & C4):
  /// - F2: Tambah kolom metadata masking (`email_masked`, `has_email`, `has_telp`,
  ///   `telp_last4`, `synced_at`) pada `local_members` + `member_has_telp` /
  ///   `member_has_email` pada `local_cart_meta`, dan BERSIHKAN/MASKING seluruh
  ///   PII member mentah lama yang tersisa di SQLite perangkat!
  /// - C4: Tambah tabel `local_strict_pending` untuk persistensi UUID & payload
  ///   transaksi strict online (voucher/redeem) sebelum dikirim ke server.
  static Future<void> upgradeV2ToV3(Database db) async {
    await _addColumnIfMissing(
      db,
      'local_members',
      'email_masked',
      "TEXT NOT NULL DEFAULT ''",
    );
    await _addColumnIfMissing(
      db,
      'local_members',
      'has_email',
      'INTEGER NOT NULL DEFAULT 0',
    );
    await _addColumnIfMissing(
      db,
      'local_members',
      'has_telp',
      'INTEGER NOT NULL DEFAULT 0',
    );
    await _addColumnIfMissing(
      db,
      'local_members',
      'telp_last4',
      "TEXT NOT NULL DEFAULT ''",
    );
    await _addColumnIfMissing(
      db,
      'local_members',
      'synced_at',
      'INTEGER NOT NULL DEFAULT 0',
    );
    await _addColumnIfMissing(
      db,
      'local_cart_meta',
      'member_has_telp',
      'INTEGER NOT NULL DEFAULT 0',
    );
    await _addColumnIfMissing(
      db,
      'local_cart_meta',
      'member_has_email',
      'INTEGER NOT NULL DEFAULT 0',
    );

    final ddlBatch = db.batch();
    ddlBatch.execute(
      'CREATE INDEX IF NOT EXISTS idx_local_members_last4 ON local_members (organisasi_id, telp_last4)',
    );
    ddlBatch.execute('''
      CREATE TABLE IF NOT EXISTS local_strict_pending (
        client_tx_uuid TEXT PRIMARY KEY,
        base_url TEXT NOT NULL DEFAULT '',
        store_id INTEGER NOT NULL,
        organisasi_id INTEGER NOT NULL,
        user_id INTEGER NOT NULL,
        shift_id INTEGER NOT NULL DEFAULT 0,
        printed_kode TEXT NOT NULL,
        sales_tipe_id INTEGER NOT NULL DEFAULT 0,
        sales_tipe_nama TEXT NOT NULL DEFAULT '',
        cara_bayar_id INTEGER NOT NULL DEFAULT 0,
        cara_bayar_nama TEXT NOT NULL DEFAULT '',
        voucher_kode TEXT NOT NULL DEFAULT '',
        redeem_points INTEGER NOT NULL DEFAULT 0,
        ongkir REAL NOT NULL DEFAULT 0,
        total REAL NOT NULL DEFAULT 0,
        nominal_bayar REAL NOT NULL DEFAULT 0,
        is_cash INTEGER NOT NULL DEFAULT 0,
        keterangan TEXT NOT NULL DEFAULT '',
        status TEXT NOT NULL DEFAULT 'sending',
        payload_json TEXT NOT NULL,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL
      )
    ''');
    ddlBatch.execute(
      'CREATE INDEX IF NOT EXISTS idx_local_strict_pending_store ON local_strict_pending (base_url, store_id, status)',
    );
    await ddlBatch.commit(noResult: true);

    // F2 Scrub: Bersihkan PII mentah dari cache lokal perangkat saat upgrade
    await scrubLegacyMemberPii(db);
  }

  /// F2: Hapus/masking seluruh email & nomor HP mentah yang mungkin tersimpan
  /// pada cache perangkat versi lama (`local_members`, `local_cart_meta`,
  /// `local_invoices`, `local_notification_queue`). Aman & idempoten.
  static Future<void> scrubLegacyMemberPii(Database db) async {
    try {
      final memberRows = await db.query(
        'local_members',
        columns: [
          'organisasi_id',
          'dim_bp_id',
          'telp',
          'email',
          'email_masked',
          'has_email',
          'has_telp',
          'telp_last4',
        ],
      );
      if (memberRows.isNotEmpty) {
        final batch = db.batch();
        for (final r in memberRows) {
          final rawTelp = (r['telp'] ?? '').toString().trim();
          final rawEmail = (r['email'] ?? '').toString().trim();
          final existingEmailMasked =
              (r['email_masked'] ?? '').toString().trim();
          final existingLast4 = (r['telp_last4'] ?? '').toString().trim();
          final existingHasEmail = ((r['has_email'] as num?)?.toInt() ?? 0) == 1;
          final existingHasTelp = ((r['has_telp'] as num?)?.toInt() ?? 0) == 1;

          final needsScrub = rawEmail.isNotEmpty ||
              (rawTelp.isNotEmpty && !rawTelp.contains('*'));
          if (!needsScrub) continue;

          final maskedTelp = maskPhone(rawTelp);
          final maskedEmail = existingEmailMasked.isNotEmpty
              ? existingEmailMasked
              : maskEmail(rawEmail);
          final last4 = existingLast4.isNotEmpty
              ? existingLast4
              : extractPhoneLast4(rawTelp);
          final hasEmail =
              (existingHasEmail || rawEmail.isNotEmpty || maskedEmail.isNotEmpty)
                  ? 1
                  : 0;
          final hasTelp =
              (existingHasTelp || rawTelp.isNotEmpty || maskedTelp.isNotEmpty)
                  ? 1
                  : 0;

          batch.update(
            'local_members',
            {
              'telp': maskedTelp,
              'email': '',
              'email_masked': maskedEmail,
              'has_email': hasEmail,
              'has_telp': hasTelp,
              'telp_last4': last4,
            },
            where: 'organisasi_id = ? AND dim_bp_id = ?',
            whereArgs: [r['organisasi_id'], r['dim_bp_id']],
          );
        }
        await batch.commit(noResult: true);
      }

      // Scrub local_cart_meta
      final cartMetaRows = await db.query(
        'local_cart_meta',
        columns: [
          'store_id',
          'member_telp',
          'member_email',
          'member_has_telp',
          'member_has_email',
        ],
      );
      if (cartMetaRows.isNotEmpty) {
        final batch = db.batch();
        for (final r in cartMetaRows) {
          final rawTelp = (r['member_telp'] ?? '').toString().trim();
          final rawEmail = (r['member_email'] ?? '').toString().trim();
          final hasEmail =
              ((r['member_has_email'] as num?)?.toInt() ?? 0) == 1 ||
                  rawEmail.isNotEmpty;
          final hasTelp =
              ((r['member_has_telp'] as num?)?.toInt() ?? 0) == 1 ||
                  rawTelp.isNotEmpty;
          final maskedTelp = maskPhone(rawTelp);
          final maskedEmail = maskEmail(rawEmail);
          if (maskedTelp != rawTelp || maskedEmail != rawEmail) {
            batch.update(
              'local_cart_meta',
              {
                'member_telp': maskedTelp,
                'member_email': maskedEmail,
                'member_has_telp': hasTelp ? 1 : 0,
                'member_has_email': hasEmail ? 1 : 0,
              },
              where: 'store_id = ?',
              whereArgs: [r['store_id']],
            );
          }
        }
        await batch.commit(noResult: true);
      }

      // Scrub local_invoices member_telp / member_email
      final invRows = await db.query(
        'local_invoices',
        columns: ['local_id', 'member_telp', 'member_email'],
        where: "member_telp <> '' OR member_email <> ''",
      );
      if (invRows.isNotEmpty) {
        final batch = db.batch();
        for (final r in invRows) {
          final rawTelp = (r['member_telp'] ?? '').toString().trim();
          final rawEmail = (r['member_email'] ?? '').toString().trim();
          final maskedTelp = maskPhone(rawTelp);
          final maskedEmail = maskEmail(rawEmail);
          if (maskedTelp != rawTelp || maskedEmail != rawEmail) {
            batch.update(
              'local_invoices',
              {
                'member_telp': maskedTelp,
                'member_email': maskedEmail,
              },
              where: 'local_id = ?',
              whereArgs: [r['local_id']],
            );
          }
        }
        await batch.commit(noResult: true);
      }

      // Scrub recipient plaintext pada antrean WA/email_auto (kirimWA/kirimEmail pakai member_id)
      await db.rawUpdate(
        "UPDATE local_notification_queue SET recipient = '' WHERE channel IN ('wa', 'email_auto') AND recipient <> ''",
      );
    } catch (e) {
      debugPrint('[LocalDatabase] scrubLegacyMemberPii skipped: $e');
    }
  }

  /// Migrasi aditif v3 → v4 (Fase 3A — F3-2):
  /// - Tambah kolom `is_cash` pada `local_cara_bayar` (-1 = belum diketahui/legacy,
  ///   0 = non-tunai, 1 = tunai) agar deteksi tunai offline memakai flag server.
  static Future<void> upgradeV3ToV4(Database db) async {
    Future<void> addColumnIfMissing(
      String table,
      String column,
      String ddlType,
    ) async {
      final info = await db.rawQuery('PRAGMA table_info($table)');
      final exists = info.any((r) => r['name'] == column);
      if (!exists) {
        await db.execute('ALTER TABLE $table ADD COLUMN $column $ddlType');
      }
    }

    await addColumnIfMissing(
      'local_cara_bayar',
      'is_cash',
      'INTEGER NOT NULL DEFAULT -1',
    );
  }

  /// Helper untuk inisialisasi schema penuh (v1..v4) di unit test (`sqflite_common_ffi`).
  static Future<void> createLatestSchema(Database db) async {
    await createSchemaV1(db);
    await upgradeV1ToV2(db);
    await upgradeV2ToV3(db);
    await upgradeV3ToV4(db);
  }

  /// F3-8: Pengurangan PII lokal berkala (tanpa SQLCipher, aman upgrade in-place):
  /// 1. Hapus baris `local_members` yang melewati TTL [memberCacheTtlDays] (7 hari).
  /// 2. Kosongkan `payload_json`, `member_telp`, dan `member_email` pada
  ///    `local_invoices` yang sudah berstatus `synced`/`synced_with_warning`
  ///    (reprint memakai `local_invoice_items`, tidak butuh payload mentah).
  /// 3. Kosongkan `recipient` & `payload_json` pada `local_notification_queue`
  ///    berstatus `sent` dan hapus baris `sent` yang lebih tua dari 7 hari.
  /// 4. Hapus baris `local_strict_pending` yang sudah selesai (`status <> 'sending'`)
  ///    atau kedaluwarsa > 7 hari.
  ///
  /// TIDAK PERNAH menyentuh transaksi belum sync (`pending`/`syncing`/`failed_*`/
  /// `quarantined`) maupun antrean notifikasi/print yang masih `queued`.
  static Future<Map<String, int>> pruneLocalPii(
    Database db, {
    int? nowMsOverride,
  }) async {
    final nowMs = nowMsOverride ?? DateTime.now().millisecondsSinceEpoch;
    final memberCutoffMs =
        nowMs - const Duration(days: memberCacheTtlDays).inMilliseconds;
    final sentNotifCutoffMs =
        nowMs - const Duration(days: sentNotifRetentionDays).inMilliseconds;

    int expiredMembers = 0;
    int scrubbedInvoices = 0;
    int scrubbedNotifs = 0;
    int deletedSentNotifs = 0;
    int deletedStrict = 0;

    try {
      expiredMembers = await db.delete(
        'local_members',
        where: 'synced_at > 0 AND synced_at < ?',
        whereArgs: [memberCutoffMs],
      );
    } catch (e) {
      debugPrint('[LocalDatabase] pruneLocalPii local_members skipped: $e');
    }

    try {
      scrubbedInvoices = await db.rawUpdate('''
        UPDATE local_invoices
        SET payload_json = NULL,
            member_telp = '',
            member_email = ''
        WHERE sync_status IN ('synced', 'synced_with_warning')
          AND (
            payload_json IS NOT NULL
            OR member_telp <> ''
            OR member_email <> ''
          )
      ''');
    } catch (e) {
      debugPrint('[LocalDatabase] pruneLocalPii local_invoices skipped: $e');
    }

    try {
      scrubbedNotifs = await db.rawUpdate('''
        UPDATE local_notification_queue
        SET recipient = '',
            payload_json = NULL
        WHERE status = 'sent'
          AND (recipient <> '' OR payload_json IS NOT NULL)
      ''');
      deletedSentNotifs = await db.delete(
        'local_notification_queue',
        where: "status = 'sent' AND updated_at < ?",
        whereArgs: [sentNotifCutoffMs],
      );
    } catch (e) {
      debugPrint('[LocalDatabase] pruneLocalPii notif_queue skipped: $e');
    }

    try {
      deletedStrict = await db.delete(
        'local_strict_pending',
        where: "status <> 'sending' OR updated_at < ?",
        whereArgs: [sentNotifCutoffMs],
      );
    } catch (e) {
      debugPrint('[LocalDatabase] pruneLocalPii strict_pending skipped: $e');
    }

    return {
      'expired_members': expiredMembers,
      'scrubbed_invoices': scrubbedInvoices,
      'scrubbed_notifs': scrubbedNotifs,
      'deleted_sent_notifs': deletedSentNotifs,
      'deleted_strict': deletedStrict,
    };
  }

  /// F3-8: Bersihkan cache PII member & payload transaksi yang sudah tersinkron
  /// saat kasir logout — TANPA menghapus antrean transaksi offline belum sync.
  Future<void> purgeNonQueueMemberPiiOnLogout() async {
    try {
      final db = databaseOrNull ?? await ensureInitialized();
      if (db == null) return;
      await db.delete('local_members');
      await pruneLocalPii(db);
    } catch (e) {
      debugPrint('[LocalDatabase] purgeNonQueueMemberPiiOnLogout skipped: $e');
    }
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
