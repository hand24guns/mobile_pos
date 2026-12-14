# Plan Implementasi Offline-First — Mobile POS Aibipi (Final)

Dokumen ini adalah rencana implementasi teknis **Offline-First** untuk aplikasi Flutter `mobile_pos` (saat ini `v1.8.0+62`) dan backend PHP **`d:/laragon/www/pos/api/`** (`MySQL/InnoDB`), yang seluruh keputusan desain utamanya sudah dikunci melalui sesi `/grill-me` beserta pembaruan aturan **Shift Lock 1 User 1 Session** dan **Safety Live Upgrade AAB**.

**Tujuan Utama:**
1. Transaksi kasir standar disimpan ke **SQLite lokal** terlebih dahulu hingga **sukses & print struk (< 100ms)** tanpa menunggu internet, lalu disinkronkan ke cloud di background beserta antrean WA/Email tanpa mengganggu kasir.
2. Penanda **kode device permanen (`A`–`Z`)** per outlet pada nomor invoice:
   - Format lama (APK eksisting / Web POS / Self Order QR): `(KodeOutlet)(yyMMdd).(6 digit)` → `TBT261207.000076`
   - Format baru (APK offline-first): `(KodeOutlet)(yyMMdd).(KodeDevice)(5 digit)` → `TBT261207.A00076`
3. **100% Backward Compatible** untuk dua arah:
   - Update backend `/api/` tidak mematahkan APK eksisting (`<= 1.8.0+62`), Web POS, maupun Self Order QR.
   - Update **AAB (App Bundle) live di Play Store** tetap kompatibel penuh dengan flow online eksisting (default safe + remote kill-switch + zero crash saat upgrade in-place di lapangan).

---

## 1. Keputusan Desain yang Sudah Dikunci

| # | Area | Keputusan Final |
| :--- | :--- | :--- |
| 1 | **Target Backend & Batas Repo** | Resmi memakai `d:/laragon/www/pos/api/`. **Jangan sentuh file Web POS di luar `/api/`** (`config/function.php`, `Penjualan.php`, `OrderLanding.php` dibiarkan; patch `getNumber()` Web POS hanya disediakan sebagai snippet opsional di lampiran). |
| 2 | **Scope & Assign Kode Device** | **Per outlet (`dim_divisi_id`)**, auto-assign otomatis oleh server **`A`–`Z`** (maks 26 device/outlet, 99.999 trx/hari/device) saat registrasi online pertama, dengan opsi override/edit di DB atau admin nanti. |
| 3 | **Uninstall / Clear Data** | **Auto-reclaim kode lama** (tetap `A`) via Android `Settings.Secure.ANDROID_ID` (persisten lintas uninstall/clear data pada signing key yang sama, dibaca via `MethodChannel` ringan tanpa permission khusus, disertai filter nilai invalid/OEM duplikat) + lanjut counter dari `max(local_counter, server_last_series_today) + 1`. |
| 4 | **Aturan Shift & Multi-Device** | **Shift tetap lock 1 user = 1 session aktif per outlet seperti eksisting** (`ShiftHandler::cekShift` TIDAK diubah — user lain tetap diblokir `status = 2`). **Saat masuk POS / memulai sesi, aplikasi WAJIB cek status shift ke online terlebih dahulu.** Baru setelah shift terverifikasi aktif milik user tersebut, transaksi POS berjalan offline-first (dan jika sinyal putus di tengah shift aktif, kasir tetap bisa lanjut transaksi). Untuk 2 tablet yang login memakai **akun kasir yang sama** pada shift tsb, `api_tokens` di-upgrade menjadi multi-device `(user_id, device_token)` agar tidak saling memutus token. |
| 5 | **Masa Aktif Token** | **Sliding token 14 hari** khusus APK baru yang mengirim `device_token` (diperpanjang otomatis di `middleware.php` saat sisa TTL < 13 hari); APK lama tetap **8 jam**. Jika tetap expired: pause sync + banner re-login halus tanpa wipe SQLite / kick kasir. |
| 6 | **Alur Checkout & WA/Email** | **Pure Offline-First**: transaksi standar selalu simpan SQLite & langsung sukses/print (< 100ms) baik online maupun offline; sync + auto WA/Email jalan otomatis di background. Untuk **Kirim Email manual**: tunggu singkat **2–3 detik** bila online & sync sedang berjalan; jika masih offline / belum ACK, antrekan ke `local_notification_queue`. |
| 7 | **Loyalty Point** | **Earn Point** selalu jalan offline (estimasi di struk, resmi saat sync). **Redeem Point** hanya aktif saat online dan **sync sinkron ke server saat klik Bayar** agar pemotongan FIFO lot atomik (anti *double-spend*). |
| 8 | **Voucher** | **Semua jenis voucher wajib online** (saat offline hanya promo otomatis & diskon grup member yang aktif). Transaksi yang memakai voucher **sync sinkron ke server saat klik Bayar**; jika sinyal putus saat bayar, tawarkan **"Coba Lagi"** atau **"Lepas Voucher & Bayar Offline"**. |
| 9 | **Conflict & Drift Policy** | **Zero stranded sales — semua transaksi offline diterima server**: perubahan harga/promo/produk nonaktif tetap memakai nominal sesuai struk cetak + catat di `sync_warnings` & `tr_offline_sync_log`. Jika terjadi bentrok `kode` ekstrem dengan `client_tx_uuid` berbeda, server simpan dengan **suffix konflik** (mis. `TBT261207.A00076-R1`) sambil mencatat nomor asli di `tr_invoice.printed_kode` + audit log. |
| 10 | **Member & Pending Order** | **MVP (Phase 1–4)**: cari member dari cache lokal (tambah member baru tetap online). **Pending Order lokal per device** menyusul di Phase 5b (pending lintas tablet tetap online via `tr_sales_order`). |
| 11 | **Guard Tutup Shift** | Klik Tutup Shift otomatis menjalankan **Sync Sekarang** hingga seluruh invoice lokal outlet tersinkronisasi. Jika masih ada invoice lokal belum sync, **Tutup Shift diblokir** (wajib sync dulu — tombol **"Sync Ulang"**, **"Lihat Antrean"**, atau **"Login Ulang"** bila token expired, tanpa opsi *force-close*), plus info `last_seen_at` tablet lain di outlet yang sama. |
| 12 | **Background Sync (Minimized)** | **In-app `SyncEngine`** (immediate post-checkout + `connectivity_plus` + timer 30–60 detik + lifecycle resume) **+ Android `workmanager`** (interval 15 menit saat app di-minimize) di Phase 6. |
| 13 | **Strategi Rollout & Live AAB Safety** | **Dual-mode dengan default aman = flow Online Eksisting (`offline_first_enabled = 0`)** yang dikontrol dari server (`m_pos_device`). Seluruh flow online eksisting tetap utuh sebagai fallback & kill-switch instan tanpa perlu update ulang Play Store. |
| 14 | **Proteksi Jam Tablet (Clock Skew)** | Simpan `clock_offset_ms = server_time - device_time` + high-water mark `last_known_server_time`. Selisih `> 5 menit` → banner peringatan; beda hari / tahun tidak wajar (mis. reset ke 2020) → pakai waktu terkoreksi offset / high-water mark + peringatan keras ke kasir. |

> [!NOTE]
> **Catatan Copy Lama `/api/`**: Di luar `d:/laragon/www/pos/api/`, masih ada copy lama (`2026-11-06`) di `d:/projects/api/`. Jangan sampai salah upload folder lama saat deploy ke production (`https://pos.aibipi.com/api`).

---

## 2. Strategi Safety Live Upgrade (AAB Play Store) & Zero-Crash Fallback

Karena project `d:/projects/mobile_pos` ini adalah repo live Play Store tanpa backup terpisah, setiap tahap implementasi **wajib mematuhi 6 pagar pengaman** berikut:

1. **Snapshot & Branching Sebelum Ubah 1 Baris Kode (Phase 0.0)**:
   - Buat git tag permanen baseline live saat ini di `d:/projects/mobile_pos`:
     `git tag -a pre-offline-v1.8.0+62 -m "Live baseline Play Store sebelum offline-first"`
   - Kerjakan seluruh perubahan di branch terpisah (`feat/offline-first`), bukan langsung di `main`. Merge ke `main` hanya setelah phase lulus verifikasi & uji build release.
   - Buat salinan backup folder `d:/laragon/www/pos/api/` (zip/folder bertanggal di luar direktori deploy) sebelum mengubah PHP apa pun.
2. **Dual-Mode Coexistence (Flow Online Eksisting 100% Utuh)**:
   - Seluruh service & alur online eksisting (`CartService`, `OrderService.checkoutOrder`, `PosDataService.getNextOrderNumber`, `ShiftService`, `StoreService`, jalur online di `PenjualanScreen`) **TIDAK dihapus dan TIDAK diubah kontraknya**.
   - Seluruh fitur offline-first diletakkan pada layer terpisah (`lib/local/...`, `SyncEngine`, `DeviceConfigService`, `MasterSyncService`) yang hanya aktif bila **`offline_first_enabled == true`** dari server **DAN** SQLite + `device_code` + master snapshot siap.
3. **Graceful Fallback terhadap Backend Lama / Custom URL**:
   - Karena aplikasi mendukung custom server URL (`lib/services/api_service.dart`), apabila AAB baru terhubung ke server `/api/` yang belum di-update (`registerDevice` / `getOfflineSnapshot` balas `'Action tidak dikenali'`, 404, atau error format), aplikasi **otomatis tetap berjalan di flow Online Eksisting** tanpa error dialog yang mengganggu dan tanpa crash.
4. **Remote Kill-Switch Instan (Zero Wait Play Store)**:
   - Jika ditemukan anomali pada outlet pilot di lapangan, cukup set `offline_first_enabled = 0` di tabel `m_pos_device`. Saat kasir buka/refresh POS berikutnya, tablet langsung kembali ke mode Online Eksisting — sementara transaksi yang terlanjur ada di `local_sync_queue` tetap otomatis dihabiskan sync-nya oleh `SyncEngine` di background agar tidak ada data tertinggal.
5. **In-Place Upgrade Safety (Update Play Store di atas `v1.8.0+62`)**:
   - **Dilarang mengubah nama key atau tipe data** di `SharedPreferences` & `flutter_secure_storage` (`token`, `user_id`, `nama`, `username`, `outlets`, `menus`, `editable`, `device_token`, `custom_base_url`, `printer_mac`, `printer_paper`, `printer_cols_override`, `printer_soft_center`). User yang update dari Play Store tidak ter-logout, tidak hilang setting printer, dan `device_token` lama otomatis terjaga.
   - Inisialisasi SQLite & `SyncEngine` di `main.dart` / startup **wajib dibungkus `try/catch` defensif** — kegagalan buka DB lokal (mis. storage tablet penuh) tidak boleh membuat app crash; app tetap bisa dipakai di mode Online Eksisting.
6. **Verifikasi Release AAB (R8 / ProGuard)**:
   - `android/app/build.gradle.kts` mengaktifkan `isMinifyEnabled = true` & `isShrinkResources = true`.
   - Setiap phase yang menambah plugin native (`sqflite`, `connectivity_plus`, `MethodChannel` di `MainActivity.kt`, `workmanager`) **wajib diuji dengan `flutter build appbundle --release` + `flutter build apk --release`**, serta diuji upgrade langsung di atas build `v1.8.0+62` di perangkat Android fisik (bukan hanya `flutter run` debug), ditambah keep-rules di `android/app/proguard-rules.pro` bila diperlukan.

---

## 3. Evaluasi Fondasi Kode Eksisting

| Aspek | Kondisi Eksisting | Pemanfaatan / Perubahan |
| :--- | :--- | :--- |
| **Keranjang (`Cart`)** | 100% server-driven via `temp_invoice` & `temp_kemasan` (`lib/services/cart_service.dart`, `api/penjualan/CartHandler.php`). | Dipindah ke SQLite lokal + pure-Dart engines **khusus saat `offline_first_enabled == true`**; flow lama tetap utuh untuk mode online & APK lama. |
| **Shift Lock** | `ShiftHandler::cekShift` mengunci 1 outlet = 1 user aktif (`status = 2` untuk user lain). Polling 5 menit di `lib/screens/penjualan/shift.dart` sudah mengabaikan error koneksi & verifikasi 3x sebelum force-close. | **Dipertahankan apa adanya.** Cek shift wajib online saat masuk POS; begitu terverifikasi aktif, transaksi berjalan offline-first. |
| **Local Storage** | `shared_preferences` & `flutter_secure_storage` (`pubspec.yaml`). | Tambah `sqflite` + `path` (ACID SQLite, WAL mode, tanpa codegen `build_runner`). |
| **Device Token** | `SessionService.getDeviceToken()` sudah permanen (`UUID v4`, tidak dihapus saat `clearSession()` / ganti URL). | Dipadukan dengan `ANDROID_ID` untuk auto-reclaim saat clear data / reinstall. |
| **Print Thermal** | ESC/POS Bluetooth lokal; logo sudah di-cache ke `<appDocs>/logos/`. `_handlePrint()` & `_printKitchenOnly()` masih memanggil `StoreService.getStoreData()` live (`lib/screens/penjualan/payment.dart`). | Ganti baca profil toko dari `local_store_config` SQLite (fallback ke `StoreService` jika mode online) & pre-download logo saat sync master. |
| **Cache Gambar Produk** | Sudah ada `productImageCacheManager` (`7 hari`, max `300` gambar di `lib/screens/penjualan/products.dart`). | Langsung dipakai ulang di grid offline. |
| **Routing Backend `/api/`** | `$handlerMap` berbasis `action` (`api/penjualan.php`). | Tambah `action` baru secara **additive-only**; semua `action` eksisting tidak berubah kontrak. |
| **Proteksi `getNumber()` di `/api/`** | `penjualan.php` me-`require_once '../config/function.php'` lebih dulu, sehingga fungsi `getNumber()` yang aktif berasal dari `config/function.php`. | Karena Web POS tidak disentuh, buat helper `getLegacyInvoiceNumber($storeID)` dengan `AND SUBSTRING(kode, -6) REGEXP '^[0-9]{6}$'` di `api/functions_sales.php` dan panggil dari handler `/api/` (`MasterHandler`, `CheckoutHandler`, `OrderHandler`). |
| **Join Invoice–Payment** | `InvoiceHandler.php` melakukan `LEFT JOIN tr_payment p ON i.kode = p.kode`. | Pada `syncOfflineInvoice`, baik `tr_invoice.kode` maupun `tr_payment.kode` **wajib** memakai `final_kode` yang identik (termasuk bila ada suffix `-R1`). |

---

## 4. Arsitektur & Alur Transaksi

```mermaid
flowchart TD
    OpenPOS["Masuk PenjualanScreen"] --> CheckShift["Wajib Cek Shift Online (cekShiftUser / cekShift / bukaShift - Lock 1 User)"]
    CheckShift -- "Shift Milik User Lain (status=2)" --> BlockShift["Blokir & Kembali ke Home (perilaku eksisting)"]
    CheckShift -- "Shift OK" --> RegDev["registerDevice + cek offline_first_enabled"]
    RegDev -- "false / API lama / SQLite gagal" --> OnlineMode["Flow Online Eksisting (100% identik v1.8.0+62)"]
    RegDev -- "true (Offline-First Aktif)" --> LocalRepo["LocalCartRepository + LocalEngines"]
    LocalRepo --> SQLite[("SQLite (sqflite, WAL Mode)")]
    LocalRepo -- "Klik Bayar" --> Gate{"Pakai Voucher atau Redeem Poin?"}

    Gate -- "Tidak (Standar)" --> FastTx["1 ACID SQLite Transaction (< 100ms)"]
    FastTx --> GenNo1["Alokasi Nomor: TBT261207.A00076 + client_tx_uuid"]
    GenNo1 --> SaveLocal["local_invoices + items + kemasan + sync_queue + notif_queue"]
    SaveLocal --> SuccessUI["Dialog Sukses + Print Bluetooth (cache lokal)"]
    SuccessUI -. "Fire-and-forget" .-> SyncWorker["SyncEngine (FIFO + Mutex + Backoff)"]

    Gate -- "Ya (Strict Online)" --> StrictTx["Simpan draft lokal + Nomor & client_tx_uuid"]
    StrictTx -- "POST syncOfflineInvoice (strict_mode=1)" --> API["PHP /api/penjualan.php"]
    API -- "ACK Sukses" --> MarkSynced["Tandai synced di SQLite + enqueue WA/Email"]
    MarkSynced --> SuccessUI
    API -- "Gagal Jaringan / Kuota" --> FallbackDlg["Dialog: Coba Lagi atau Lepas Voucher/Redeem & Bayar Offline"]

    Conn["connectivity_plus + Timer + Lifecycle + WorkManager"] -. "Trigger" .-> SyncWorker
    SyncWorker --> SQLite
    SyncWorker -- "POST syncOfflineBatch" --> API
    API -- "Idempotent + Accept-All (-R1 jika kode bentrok)" --> MySQL[("MySQL aibipi_accounting")]
    SyncWorker -- "Setelah ACK (pakai final_kode)" --> NotifAPI["POST kirimWA / kirimEmail / trackPrint"]
    NotifAPI --> API
```

### State Machine Sync Queue

```mermaid
stateDiagram-v2
    [*] --> pending: Commit lokal (transaksi standar)
    pending --> syncing: SyncEngine ambil (FIFO + mutex)
    syncing --> synced: Server ACK OK / already_synced
    syncing --> synced_with_warning: Server ACK OK + drift / rename (-R1)
    syncing --> failed_retryable: Timeout / Offline / 5xx / Token Expired
    syncing --> failed_manual: Error struktural permanen (gudang hilang / payload korup)
    failed_retryable --> syncing: Retry otomatis (5s, 15s, 30s, 60s, 300s)
    failed_manual --> pending: Retry manual / Export JSON
    syncing --> pending: Recovery otomatis saat app restart
```

---

## 5. Desain Kode Device Permanen (`A`–`Z`) & Anti-Collision

- **Tabel MySQL `m_pos_device`**:
  - `device_id` (`BIGINT PK AUTO_INCREMENT`)
  - `dim_organisasi_id` (`INT NOT NULL`)
  - `dim_divisi_id` (`INT NOT NULL`) — binding per outlet
  - `device_token` (`VARCHAR(64) NOT NULL`) — UUID v4 per install
  - `android_id` (`VARCHAR(64) NULL`) — `Settings.Secure.ANDROID_ID` (di-lowercase/trim; `NULL` jika invalid/non-Android)
  - `device_code` (`CHAR(1) NOT NULL`) — `'A'`..`'Z'`
  - `device_name` (`VARCHAR(100) NULL`) — label tablet (mis. `"Samsung SM-T225"`)
  - `offline_first_enabled` (`TINYINT(1) NOT NULL DEFAULT 0`) — feature flag rollout & kill-switch
  - `is_active` (`TINYINT(1) NOT NULL DEFAULT 1`)
  - `last_seen_at` (`DATETIME NULL`), `created_at` (`DATETIME NOT NULL`), `updated_at` (`DATETIME NULL`)
  - `UNIQUE KEY uq_pos_device_store_code (dim_divisi_id, device_code)`
  - `UNIQUE KEY uq_pos_device_store_token (dim_divisi_id, device_token)`
  - `INDEX idx_pos_device_store_android (dim_divisi_id, android_id)`
- **Urutan lookup pada `registerDevice` (dalam transaksi `InnoDB` + lock per outlet)**:
  1. Cari `(dim_divisi_id, device_token)` → jika ketemu, **langsung kembalikan `device_code` tsb** (urutan login B sebelum A tidak pernah mengubah kode!).
  2. Jika tidak ketemu **dan** `android_id` valid (bukan kosong, panjang ≥ 8, bukan `9774d56d682e549c`, bukan karakter berulang `00000000...`/`ffffffff...`): cari `(dim_divisi_id, android_id, is_active = 1)` → **auto-reclaim** baris tsb, update `device_token` ke UUID baru, kembalikan `device_code` lama (`'A'`).
  3. Jika belum ada keduanya: alokasikan huruf terkecil `'A'..'Z'` yang belum ada di `m_pos_device` untuk `dim_divisi_id` tsb (jika semua 26 huruf penuh, balas error jelas agar admin menonaktifkan/membersihkan device lama).
  4. Hitung `last_series_today` dari `MAX(CAST(SUBSTRING(kode, LENGTH(prefix)+1, 5) AS UNSIGNED))` pada `tr_invoice` dan `tr_sales_order` untuk `dim_divisi_id = ?` dan `kode LIKE CONCAT(prefix, '%')`, dengan `prefix = "{storeKode}{yyMMdd}.{deviceCode}"`.
  5. Kembalikan `device_code`, `store_kode`, `offline_first_enabled`, `last_series_today`, `server_time` (ISO-8601 + epoch ms).
- **Android Auto Backup Exclusion**:
  - Tambahkan `data_extraction_rules.xml` (Android 12+) dan `full_backup_content.xml` (Android ≤ 11) di `android/app/src/main/res/xml/` dan daftarkan di `android/app/src/main/AndroidManifest.xml` untuk mengecualikan `sharedpref` & `database` agar restore akun Google ke tablet baru tidak mengkloning `device_token`.
- **Suffix Konflik `-R1` (Accept-All Policy)**:
  - Saat `syncOfflineInvoice` mendeteksi `kode` sudah ada di `tr_invoice` untuk `dim_organisasi_id` tersebut **dengan `client_tx_uuid` berbeda**:
    - Simpan nomor asli di `tr_invoice.printed_kode = $originalKode`.
    - Cari suffix terkecil `{$originalKode}-R1`, `-R2`, ..., `-R99` yang belum terpakai.
    - Insert `tr_invoice` dan `tr_payment` memakai `final_kode = {$originalKode}-R1`, tambahkan warning `DUPLICATE_CODE_RENAMED` ke `sync_warnings` & `tr_offline_sync_log`.
    - Kembalikan `final_kode` ke mobile; `SyncEngine` memperbarui `local_invoices.server_kode` dan memakai `final_kode` saat memanggil `kirimWA`, `kirimEmail`, dan `trackPrint`.
  - Karena panjang `TBT261207.A00076-R1` adalah **19 karakter** (atau 20–22 jika kode outlet 4–5 karakter & `-R10`), **Phase 0 wajib mengaudit & memastikan kolom `kode` minimal `VARCHAR(32)`**.

---

## 6. Matriks Scope Fitur

| Fitur / Modul | Mode | Aturan Eksekusi |
| :--- | :--- | :--- |
| **Login & Verifikasi Shift Masuk POS** | **Wajib Online** | Lock 1 user = 1 shift aktif per outlet seperti eksisting (`cekShiftUser` / `cekShift` / `bukaShift`). Setelah shift terverifikasi, sesi POS masuk mode offline-first. |
| **Katalog Produk, Kategori, Harga Zona (6-step), Package & Addon (3-step)** | **Full Offline** | Server **pre-resolve** harga untuk semua channel aktif di outlet via `resolveProdukHargaBatch()` & `resolveAddonHargaBatch()` dalam `getOfflineSnapshot` → 0 duplikasi logika 6-step di Dart. |
| **Cart, Qty, Notes, Gift/Free Item (`is_free`), Ongkir, DPP & Pajak** | **Full Offline** | SQLite lokal; respon instan (~0ms). |
| **Diskon Promo Otomatis & Diskon Grup Member** | **Full Offline** | `LocalDiscountEngine` (parity 2-pass `applyDiskon()` di `functions_sales.php`). |
| **Voucher (semua jenis)** | **Online-Only (Strict)** | Tombol voucher nonaktif saat offline. Apply → validasi online (return metadata diskon untuk preview lokal). Bayar → **sync sinkron** (`strict_mode = 1`). |
| **Loyalty — Earn Point** | **Full Offline (Estimasi)** | Cetak estimasi poin di struk (*"diproses saat sync"*); lot `EARN` resmi dicatat server saat sync. |
| **Loyalty — Redeem Point** | **Online-Only (Strict)** | Tombol redeem nonaktif saat offline. Bayar → **sync sinkron** (`strict_mode = 1`) untuk lock & potong lot FIFO atomik. |
| **Kemasan / Box (Auto & Override Manual)** | **Full Offline** | Mapping `dim_produk_kemasan` & opsi box aktif di snapshot; override dikirim di payload sync. |
| **Print Struk Customer & Kitchen (Bluetooth)** | **Full Offline** | Baca profil toko dari `local_store_config` SQLite & logo dari `<appDocs>/logos/`. |
| **Kirim WA & Email (Auto Member)** | **Queued Background** | Antre di `local_notification_queue`, otomatis terkirim setelah invoice di-ACK server. |
| **Kirim Email Manual (Dialog)** | **Smart Queue** | Jika online & sync in-flight → tunggu 2–3 detik lalu kirim langsung; jika offline / belum ACK → antrekan ke `local_notification_queue`. |
| **Share Invoice (`Share ...`)** | **Offline-Ready** | Jika belum `synced`, sertakan daftar item & total di teks share + catatan link `InvoiceLanding.php` aktif setelah sync. |
| **Cari Member** | **Full Offline (Cache)** | Query ke `local_members` (indexed `nama`, `telp`, `kode`). |
| **Tambah Member Baru** | **Online-Only (MVP)** | Tetap pakai `insertMember` eksisting; begitu berhasil, langsung upsert juga ke `local_members`. |
| **Invoice List, Reprint & Antrean Sync** | **Hybrid (Bisa Dibuka Offline)** | Gabungkan `local_invoices` + API `getInvoiceList` (dedup by `kode`/`client_tx_uuid`). Reprint invoice lokal & pantau antrean sync tetap jalan walau internet mati. |
| **Pending Order (Hold/Retrieve)** | **Phase 5b Lokal / Lintas Device Online** | MVP tetap online; Phase 5b tambah pending lokal per device di SQLite. |
| **Retur & Void Invoice Cloud** | **Online-Only** | Butuh validasi 48 jam, status `VO`/`REQ VO`, reversal loyalty FIFO. |
| **Adjustment, Petty Cash, Transfer Order, Laporan, Outlet Setting** | **Online-Only** | Di luar jalur antrean kasir utama. |

---

## 7. Rencana Implementasi Bertahap (Phase 0 – Phase 6)

**Dependency tambahan di `pubspec.yaml`:**
- `sqflite` + `path` (Phase 2 — database lokal ACID)
- `connectivity_plus` (Phase 2 — listener status koneksi)
- `workmanager` (Phase 6 — background flush Android tiap 15 menit saat app di-minimize)
- *(Identitas `ANDROID_ID` & `Build.MODEL` dibaca lewat 1 `MethodChannel` kecil di `MainActivity.kt` — tanpa menambah plugin native tambahan.)*

---

### Phase 0 — Backup Safety, Audit Schema & Migrasi Database (Additive-Only)
**Tujuan:** Mengamankan baseline project live, menyiapkan struktur DB baru, dan mengamankan penomoran legacy di `/api/` tanpa risiko ke APK eksisting maupun Web POS.

1. **Backup & Git Safety (Wajib Langkah Pertama)**:
   - Di `d:/projects/mobile_pos`: buat git tag `pre-offline-v1.8.0+62` di commit `main` saat ini, lalu checkout branch `feat/offline-first`.
   - Backup penuh folder `d:/laragon/www/pos/api/` ke arsip/direktori backup bertanggal di luar folder aktif.
2. **Audit Schema & File Migrasi SQL** (`d:/laragon/www/pos/api/migrations/2026_12_offline_first.sql`):
   - Audit tipe & panjang kolom `tr_invoice.kode`, `tr_payment.kode`, `tr_loyalty.invoice_kode`, `tr_invoice_printlog.invoice_kode` → perlebar ke `VARCHAR(32)` **hanya jika** saat ini `< 32` (agar aman untuk suffix `-R1`..`-R99`).
   - Audit indeks unik `tr_invoice (dim_organisasi_id, kode)` dan indeks `api_tokens`.
3. **DDL Additive-Only**:
   - `CREATE TABLE IF NOT EXISTS m_pos_device (...)` (dengan `uq_pos_device_store_code`, `uq_pos_device_store_token`, `idx_pos_device_store_android`).
   - `CREATE TABLE IF NOT EXISTS tr_offline_sync_log (...)` (mencatat `dim_organisasi_id`, `dim_divisi_id`, `device_token`, `device_code`, `client_tx_uuid`, `printed_kode`, `final_kode`, `tr_invoice_id`, `status`, `warnings_json`, `error_message`, `created_at`).
   - `ALTER TABLE tr_invoice`:
     - `client_tx_uuid CHAR(36) NULL` + `UNIQUE KEY uq_tr_invoice_client_uuid (dim_organisasi_id, client_tx_uuid)`
     - `printed_kode VARCHAR(32) NULL`
     - `device_code VARCHAR(4) NULL`
     - `device_token VARCHAR(64) NULL`
     - `device_created_at DATETIME NULL`
     - `synced_at DATETIME NULL`
     - `sync_warnings TEXT NULL`
   - `ALTER TABLE api_tokens`:
     - `device_token VARCHAR(64) NOT NULL DEFAULT 'legacy'`
     - Ganti unique key `(user_id)` menjadi `UNIQUE KEY uq_api_tokens_user_device (user_id, device_token)`.
4. **Helper `getLegacyInvoiceNumber($storeID)` di `d:/laragon/www/pos/api/functions_sales.php`**:
   - Menambahkan `AND SUBSTRING(kode, -6) REGEXP '^[0-9]{6}$'` pada `tr_invoice` & `tr_sales_order`.
   - Arahkan pemanggilan `getNumber(...)` di dalam folder `/api/` saja (`MasterHandler.php`, `CheckoutHandler.php`, `OrderHandler.php`) ke `getLegacyInvoiceNumber(...)` **tanpa mengubah `config/function.php`, `Penjualan.php`, atau `OrderLanding.php`**.
5. **Field `kode` outlet (additive)** di `getStores` & `getStoreData` (`d:/laragon/www/pos/api/penjualan/MasterHandler.php`).

**Exit Criteria:** Tag git & backup `/api/` tersimpan; migrasi SQL sukses tanpa error; APK eksisting (`<= 1.8.0+62`) & Web POS tetap menghasilkan nomor 6 digit normal (`TBT261207.000076`).

---

### Phase 1 — Backend `/api/`: Device Identity, Multi-Device Auth, Snapshot & Sync
**Tujuan:** Menyediakan seluruh API baru di `d:/laragon/www/pos/api/` secara terisolasi.

1. **Multi-Device Auth & Sliding Token 14 Hari (`api/auth.php`, `api/middleware.php`)**:
   - Di `auth.php`: terima `device_token` opsional.
     - Kosong (APK lama) → `device_token = 'legacy'`, `expired_at = +8 hours`.
     - Terisi (APK baru) → upsert pada `(user_id, device_token)`, `expired_at = +14 days` (agar 2 tablet akun sama tidak saling kick token).
   - Di `middleware.php`:
     - Saat token valid & `device_token != 'legacy'` & sisa TTL `< 13 days` → perpanjang `expired_at = +14 days` (sliding, hemat write DB).
     - Saat expired/invalid → tetap pertahankan format `success: false, message: ...`, tambahkan field opsional `'error_code' => 'TOKEN_EXPIRED'` / `'TOKEN_INVALID'`.
2. **Shift Handler (`api/penjualan/ShiftHandler.php`)**:
   - **`cekShift` TIDAK diubah** — tetap lock 1 user = 1 session aktif per outlet (`status = 2` untuk user lain).
   - Tambahan additive ringan pada `getRekapShift`: sertakan field opsional `other_devices` (daftar `device_code`, `device_name`, `last_seen_at` dari `m_pos_device` aktif di `dim_divisi_id` tsb) sebagai pengingat cek tablet lain sebelum Tutup Shift.
3. **Handler baru `api/penjualan/DeviceHandler.php`**:
   - `registerDevice` (`store_id`, `organisasi_id`, `device_token`, `android_id`, `device_name`) → transaksi InnoDB, lookup by `device_token` → fallback auto-reclaim `android_id` valid → assign huruf baru `A`–`Z` → kembalikan `device_code`, `store_kode`, `offline_first_enabled`, `last_series_today`, `server_time`, `server_time_ms`.
   - `getDeviceSeriesStatus` (`store_id`, `device_token`, `date_ymd` opsional) → recovery counter, cek `clock_offset`, & status `offline_first_enabled`.
4. **Handler baru `api/penjualan/OfflineSyncHandler.php`**:
   - `getOfflineSnapshot` (`store_id`, `organisasi_id`, `member_page` opsional):
     - Profil store (`kode`, `nama`, `alamat`, `telp`, `npwp`, `invoice_note`, `tax`, `wa`, `wa_disconnected`, `logo_file_name`, `logo_url`, zona, `loyalty_config`).
     - Channels (`dim_salestipe` aktif), Cara Bayar (`dim_carabayar`).
     - Kategori (`dim_jnsproduk`) & seluruh produk aktif (`dim_produk`: `id`, `kode`, `nama`, `jnsproduk_id`, `image`, `is_package`, `is_gift`, `isinventory`, `hpj`).
     - **Harga pre-resolved**: `product_prices` (`dim_produk_id`, `dim_salestipe_id`, `harga`) via `resolveProdukHargaBatch()`.
     - **Package & Add-on pre-resolved**: `package_isian` & `package_addons` via `resolveAddonHargaBatch()`.
     - Promo aktif (`tr_promo`, `tr_promo_detil`, `tr_promo_divisi`, rentang hari ini s/d +7 hari).
     - Kemasan mapping (`dim_produk_kemasan`) & opsi box (`getKemasanOpsi`).
     - Cache member aktif (`dim_bp_id`, `kode`, `nama`, `telp`, `email`, `diskon_grupbp`, `active_point`).
     - `server_time`, `server_time_ms`, `snapshot_hash`.
   - `validateVoucherOffline` (`code`, `organisasi_id`, `store_id`, `paid_gross`, `has_paid_items`):
     - Re-use `validateVoucherForCart()` (`api/functions_sales.php`) tanpa `temp_invoice`, kembalikan metadata voucher untuk preview 2-pass lokal.
   - `syncOfflineInvoice` & `syncOfflineBatch` (max 20 trx/request; tiap trx punya `begin_transaction()`/`commit()` sendiri):
     - Terima `strict_mode` (`1` untuk transaksi voucher / redeem point yang dieksekusi online saat Bayar; `0` untuk transaksi offline standar).
     - Cek **idempotency** `client_tx_uuid` → jika ada, langsung kembalikan `status: 'already_synced'`, `invoice_id`, `final_kode`, `loyalty`.
     - Cek bentrok `kode` (dengan `client_tx_uuid` berbeda):
       - Alokasikan `final_kode = {$kode}-R1` (dst.), isi `printed_kode = $kode`, tambah warning `DUPLICATE_CODE_RENAMED`.
     - Validasi voucher & loyalty:
       - `strict_mode == 1`: validasi ketat + lock `tr_voucher FOR UPDATE` & `dim_bp FOR UPDATE` + lazy expiry + FIFO deduction (identik `CheckoutHandler.php`); tolak dengan rollback jika gagal (`redeem_invalid` / `voucher_invalid`).
       - `strict_mode == 0`: terima nominal sesuai struk cetak; cek drift terhadap harga master & status aktif produk untuk `sync_warnings` (`PRICE_DRIFT`, `PRODUCT_INACTIVE`); proses **Loyalty `EARN`** via helper `config/function.php`.
     - Simpan header `tr_invoice` (`tanggal = device_created_at`, `created_date = device_created_at`, `device_created_at`, `synced_at = CURRENT_TIMESTAMP`, `created_by = $txUserID`, `ongkir`, `penanggung_ongkir = 2`), `tr_invoicedetil`, `tr_inventory`, update `tr_onhand`, `tr_invoice_kemasan` + inventory kemasan (`sumber = 'manual'` atau `'auto'`), `tr_payment` (`kode = $finalKode`), `tr_loyalty`, update `m_pos_device.last_seen_at`, dan catat `tr_offline_sync_log`.
5. **Update additive `trackPrint` (`api/penjualan/InvoiceHandler.php`)**: terima parameter opsional `printed_at` (fallback `NOW()`).
6. **Daftarkan action baru di `$handlerMap` (`api/penjualan.php`)**.

**Exit Criteria:** Script/Postman test memverifikasi semua action baru, sliding token 14 hari + legacy 8 jam, `cekShift` tetap lock 1 user, dan regresi `prosesBayar` APK lama 100% lulus.

---

### Phase 2 — Mobile Foundation: SQLite, `ANDROID_ID`, Registrasi Device & Snapshot Cache
**Tujuan:** Menyiapkan layer data lokal & identitas device di `mobile_pos`. **Flow kasir masih 100% online eksisting** sehingga nol risiko ke operasional & lulus build AAB release.

1. Tambah `sqflite`, `path`, `connectivity_plus` di `pubspec.yaml`.
2. Tambahkan `MethodChannel` (`com.aibipi.pos/device`) di `MainActivity.kt` untuk mengambil `Settings.Secure.ANDROID_ID` & label perangkat (`Build.MANUFACTURER` + `Build.MODEL`) + tambahkan aturan ProGuard keep jika dibutuhkan di `android/app/proguard-rules.pro`.
3. Tambahkan aturan exclude Auto Backup (`data_extraction_rules.xml` & `full_backup_content.xml`) di `android/app/src/main/AndroidManifest.xml`.
4. Kirim `device_token` saat login di `lib/services/auth_service.dart` (tanpa mengubah key storage lama).
5. Bangun `lib/local/local_database.dart` (`sqflite`, WAL mode, schema v1, dengan `try/catch` init guard agar tidak crash jika storage bermasalah):
   - `local_device_config`, `local_device_counters`
   - `local_stores`, `local_store_config`
   - `local_channels`, `local_cara_bayar`, `local_categories`, `local_products`, `local_product_prices`
   - `local_package_isian`, `local_package_addons`
   - `local_promos`, `local_promo_items`
   - `local_kemasan_mapping`, `local_kemasan_options`
   - `local_members` (index `nama`, `telp`, `kode`)
   - `local_cart_items`, `local_cart_meta`, `local_cart_kemasan`
   - `local_invoices` (`client_tx_uuid UNIQUE`, `printed_kode`, `server_kode`, `sync_status`, `sync_warnings`, `retry_count`, `next_retry_at`, `last_error`)
   - `local_invoice_items`, `local_invoice_kemasan`
   - `local_sync_queue`, `local_notification_queue`, `local_print_queue`
6. Bangun `ClockService` (hitung `clock_offset_ms`, deteksi drift `> 5 menit`, deteksi reset/mundur di bawah `last_known_server_time_ms`, keluarkan `effectiveNow()` + status warning).
7. Bangun `DeviceConfigService` (`registerDevice` dengan fallback aman jika server lama membalas `'Action tidak dikenali'` → `offlineFirstEnabled = false`; simpan `device_code` + sinkronkan `last_series = max(local, server)`).
8. Bangun `LocalInvoiceNumberGenerator`:
   - `previewNextNumber(storeId, effectiveNow)` (read-only).
   - `allocateNextNumberInTx(txn, storeId, effectiveNow)` (atomik saat checkout commit → format `${storeKode}${yyMMdd}.${deviceCode}${series.padLeft(5, '0')}`).
9. Bangun `MasterSyncService` (fetch `getOfflineSnapshot`, replace atomik dalam SQLite transaction, pre-download logo ke `<appDocs>/logos/`, pre-warm batch gambar via `productImageCacheManager`).
10. Tampilkan badge kecil `Dev A` di header POS (hanya bila registrasi device berhasil) & uji `flutter build appbundle --release`.

**Exit Criteria:** Build AAB release sukses & install upgrade di atas `v1.8.0+62` tanpa logout/crash; 2 tablet akun sama & beda urutan login → Tablet A selalu `Dev A`, Tablet B selalu `Dev B`; uninstall/reinstall Tablet A → otomatis kembali `Dev A` dengan counter `last_series_today + 1`.

---

### Phase 3 — Mobile Local Cart & Pricing/Discount Engine (Parity Penuh)
**Tujuan:** Memindahkan interaksi keranjang ke SQLite lokal **khusus saat `offline_first_enabled == true`** agar **instan (~0ms) & jalan penuh saat koneksi putus di tengah shift**, sambil menjaga jalur online eksisting 100% utuh.

1. Bangun engine pure-Dart di `lib/local/engines/`:
   - `local_pricing_engine.dart`: lookup `(dim_produk_id, dim_salestipe_id)` + addon pre-resolved; ganti channel recalc lokal.
   - `local_discount_engine.dart`: parity 2-pass `applyDiskon()` (`api/functions_sales.php`) — `is_free`, `promo` vs `member` vs `voucher` (saat online), cap `maksimal_discount`, auto-lepas voucher.
   - `local_summary_engine.dart`: `gross`, `diskon`, `redeem_discount`, `total`, `dpp`, `pajak`, ongkir non-pajak.
   - `local_kemasan_engine.dart`: `ceil(SUM(qty * k.qty))`, override manual `local_cart_kemasan`, reset saat item/qty berubah.
   - `local_package_formatter.dart`: JSON `packages_notes` & `namaDisplay` + merge qty saat kombinasi identik.
   - `local_loyalty_estimator.dart`: estimasi `points_earned` lokal (menghormati 3 flag double-discount di `loyalty_config`).
2. Buat `LocalCartRepository` & integrasikan secara **dual-mode (`if (_isOfflineFirstMode)`)** di `PenjualanScreen` (`cart.dart`, `products.dart`, `kemasan.dart`, `widgets_header.dart`):
   - Saat `_isOfflineFirstMode == false`: eksekusi **100% jalur online eksisting** tanpa perubahan!
   - Saat `_isOfflineFirstMode == true` dan koneksi sedang **offline**: nonaktifkan tombol **Voucher**, **Redeem Poin**, **Retur**, dan **Tambah Member Baru** dengan keterangan singkat (*"Butuh koneksi internet"*).
   - Saat `_isOfflineFirstMode == true` dan **online**: Voucher memanggil `validateVoucherOffline`; Redeem memanggil `getMemberLoyaltyStatus`; Tambah Member Baru memanggil `insertMember` + upsert ke `local_members`.
3. Tulis unit test parity (`test/local_discount_engine_test.dart`, `test/local_summary_engine_test.dart`, `test/local_kemasan_engine_test.dart`, `test/local_invoice_number_test.dart`).

**Exit Criteria:** Semua unit test parity hijau; mode online (`offline_first_enabled = 0`) identik 100% dengan `v1.8.0+62`; mode offline-first berjalan mulus saat Airplane Mode diaktifkan di tengah shift.

---

### Phase 4 — Offline-First Checkout, Instant Print & Background Sync + Notif Outbox
**Tujuan:** Mengaktifkan eksekusi checkout ganda (standar `< 100ms` lokal vs strict online untuk voucher/redeem), instant offline print, dan background sync + antrean WA/Email.

1. **Dual-Mode `_prosesBayar()` (`lib/screens/penjualan/payment.dart`)**:
   - Jika `_isOfflineFirstMode == false` → jalankan kode eksisting `OrderService.checkoutOrder()` tanpa perubahan.
   - Jika `_isOfflineFirstMode == true`:
     - **Jalur A — Transaksi Standar** (`voucher.isEmpty && redeemPoints == 0`):
       - 1 SQLite ACID transaction: alokasi nomor `TBT261207.A00076`, buat `client_tx_uuid`, simpan `local_invoices` (`sync_status = 'pending'`), `local_invoice_items`, `local_invoice_kemasan`, `local_sync_queue`, `local_notification_queue` (auto WA jika `store.wa == 1` & auto Email jika member punya email), hapus `local_cart_*`.
       - **Langsung tampilkan dialog "Transaksi Berhasil!" (< 100ms)** dengan nomor final & kembalian.
       - Trigger `SyncEngine.triggerSync()` fire-and-forget di background.
     - **Jalur B — Transaksi Strict Online** (`voucher.isNotEmpty || redeemPoints > 0`):
       - Alokasi `client_tx_uuid` & nomor `TBT261207.A00076` (dipertahankan pada retry agar idempotent).
       - Kirim sinkron `POST syncOfflineInvoice (strict_mode = 1)`.
       - Jika sukses → simpan `local_invoices` (`sync_status = 'synced'`), hapus `local_cart_*`, enqueue auto WA/Email, tampilkan dialog "Transaksi Berhasil!".
       - Jika gagal validasi (`voucher_invalid` / `redeem_invalid`) → tampilkan alasan & reset voucher/redeem.
       - Jika gagal jaringan / timeout → tampilkan dialog pilihan: **"Coba Lagi"** (UUID sama) atau **"Lepas Voucher/Redeem & Bayar Offline"**.
2. **Instant Offline Print (`lib/screens/penjualan/payment.dart`)**:
   - Di mode offline-first, `_handlePrint()` & `_printKitchenOnly()` membaca profil toko dari `local_store_config` SQLite (mode online tetap memakai `StoreService.getStoreData()`).
   - Catat log print ke `local_print_queue` untuk disync ke `trackPrint` setelah invoice ACK.
   - Pada struk customer yang memiliki estimasi earn poin offline, tampilkan label singkat *"Estimasi poin (diproses saat sync)"*.
3. **Kirim Email Manual, Auto WA/Email & Share**:
   - Update `lib/widgets/send_invoice_email_dialog.dart`: bila invoice offline belum `synced` & sedang online → trigger sync & tunggu singkat **2–3 detik**; jika sudah ACK → kirim langsung; jika masih offline / belum ACK → antrekan ke `local_notification_queue` (*"Email masuk antrean — otomatis terkirim setelah sync"*).
   - Update `_shareInvoice()` (`lib/screens/penjualan/payment.dart`): jika belum `synced`, sertakan daftar item & subtotal pada teks share + catatan link `InvoiceLanding.php` aktif setelah tersinkronisasi.
4. **Reset Transaksi Instan (`lib/screens/penjualan/payment.dart`)**: di mode offline-first, reset Riverpod state + preview nomor berikutnya dari lokal tanpa menunggu API.
5. **Bangun `SyncEngine` (`lib/services/sync_engine.dart` + Riverpod provider)**:
   - Single-flight mutex, recovery startup (`syncing → pending`), urutan FIFO (`ORDER BY local_id ASC`).
   - Dependency chain per transaksi: `syncOfflineBatch` → `local_notification_queue` (`kirimWA` & `kirimEmail` memakai `server_kode`) → `local_print_queue` (`trackPrint`).
   - Exponential backoff: `5s → 15s → 30s → 60s → 300s`.
   - **Tetap habiskan outbox meskipun `offline_first_enabled` dimatikan** (remote kill-switch tidak pernah menelantarkan transaksi lokal!).
   - Handling token expired (`lib/services/api_service.dart`): deteksi HTTP `401` dan `error_code == 'TOKEN_EXPIRED'`; saat dipicu oleh `SyncEngine`, **jangan auto-kick / hapus SQLite** — pause worker & set state `authRequired` agar muncul banner re-login halus.

**Exit Criteria:** Transaksi standar & print Customer/Kitchen sukses penuh saat internet diputus di tengah shift; saat online kembali, batch sync + auto WA + queued email terkirim otomatis dengan `final_kode` yang benar.

---

### Phase 5 — Shift-Aware Entry, Invoice List Hybrid, Shift Guard & Sync Monitor UI
**Tujuan:** Melengkapi seluruh pengalaman operasional kasir & alat pantau antrean dengan tetap menegakkan **shift lock 1 user 1 session online check**.

1. **Verifikasi Shift Online Saat Masuk POS (`lib/screens/penjualan/data.dart`)**:
   - Saat membuka `PenjualanScreen`, aplikasi **selalu menjalankan `cekShiftUser` → `cekShift` → `bukaShift` secara online terlebih dahulu** (lock 1 user = 1 session persis eksisting).
   - Bila internet mati saat baru mau masuk `PenjualanScreen`, tampilkan layar info yang jelas (*"Verifikasi shift membutuhkan koneksi internet"*) disertai tombol **Coba Lagi** dan pintasan ke **Antrean Sync / Invoice Lokal** (tidak mem-bypass lock shift secara offline).
   - Setelah shift terverifikasi online → `registerDevice` → jika `offline_first_enabled == true`, refresh master snapshot (bila snapshot gagal di tengah sinyal lemah tetapi snapshot lokal untuk outlet & versi tsb sudah tersedia, tetap bisa masuk POS dengan banner info).
   - Saat app hanya di-minimize & di-resume (`AppLifecycleState.resumed`) dengan `PenjualanScreen` masih aktif pada shift terverifikasi, polling shift di `lib/screens/penjualan/shift.dart` tetap mengabaikan error koneksi sehingga kasir tidak terganggu.
   - Tampilkan banner clock skew bila jam tablet melenceng `> 5 menit` atau reset.
2. **Indikator Header & Badge Sync**:
   - Chip di AppBar `PenjualanScreen` & `HomeScreen`: `Dev A` + dot hijau (online) / oranye (offline) + badge jumlah antrean (`pending` / warning / `authRequired`). Tap → buka `SyncQueueScreen`.
3. **Halaman Antrean Sync (`lib/screens/sync_queue_screen.dart`)**:
   - Dapat diakses dari chip AppBar, layar gagal koneksi, & sidebar `lib/screens/pengaturan_screen.dart`.
   - Menampilkan ringkasan (`Pending`, `Tersinkron`, `Warning/Rename`, `Gagal`, `Antrean WA/Email`), waktu terakhir refresh master, info `device_code` & mode aktif (`Offline-First` / `Online`), tombol **Sync Sekarang**, **Refresh Master Data**, **Retry** per item, detail `sync_warnings` (termasuk info `-R1`), dan **Export Backup Antrean (JSON)** via `share_plus`.
4. **Hybrid `lib/screens/invoice_list_screen.dart`**:
   - Gabungkan `local_invoices` + API `getInvoiceList` (dedup by `server_kode`/`printed_kode`). Tetap terbuka & bisa reprint saat offline!
   - Badge status per baris (`Menunggu Sync`, `Tersinkron`, `Warning / Renamed`, `Gagal Sync`).
   - Void / Retur dinonaktifkan sementara untuk baris yang belum `synced`.
5. **Guard Tutup Shift & Logout (`lib/screens/penjualan/shift.dart`, `lib/screens/penjualan/data.dart`)**:
   - Saat klik **Tutup Shift**: wajib jalankan sinkronisasi penuh (`syncAndVerifyBeforeCloseShift`) dulu. Jika masih ada invoice lokal belum sync, **blokir Tutup Shift** (tanpa opsi *Tetap Tutup* — tawarkan **"Sync Ulang"**, **"Lihat Antrean"**, atau **"Login Ulang"**) plus hard guard di `ShiftService.tutupShift()`. Tampilkan juga daftar `other_devices` + `last_seen_at` dari `getRekapShift`.
   - Saat **Logout** / ganti base URL (`setBaseUrl`): tampilkan warning bila ada transaksi belum sync; **outbox SQLite TIDAK dihapus** sehingga otomatis dilanjutkan setelah login ulang.
6. **Phase 5b — Pending Order Lokal per Device**:
   - Tambah tabel `local_pending_orders` & `local_pending_order_items` agar Hold/Retrieve di tablet yang sama bisa berjalan 100% offline; saat online tetap tampilkan gabungan pending lokal + cloud (`tr_sales_order`) dengan label sumber.

---

### Phase 6 — QA Matrix, `WorkManager`, Release AAB Testing & Staged Rollout
**Tujuan:** Memastikan ketahanan produksi & kompatibilitas upgrade AAB di perangkat nyata sebelum dibuka ke seluruh outlet.

1. **Android `workmanager`**:
   - Daftarkan periodic background task (interval 15 menit, `NetworkType.connected`) untuk mem-flush `local_sync_queue` & `local_notification_queue` saat app di-minimize, lengkap dengan ProGuard keep-rules untuk callback dispatcher.
2. **Auto-Prune Storage**:
   - Hapus otomatis `local_invoices` berstatus `synced` (tanpa notif/print yang masih `queued`) berumur **> 30 hari**. Baris `pending`, `failed_*`, atau `queued` **tidak pernah** dihapus otomatis.
3. **Automated Tests (`flutter_test`)**:
   - `LocalInvoiceNumberGenerator`, `ClockService`, `LocalDiscountEngine` (parity vs `functions_sales.php`), `LocalSummaryEngine`, `LocalKemasanEngine`, `SyncEngine` (FIFO, idempotency, backoff, `-R1` rename propagation ke notif queue, recovery `syncing -> pending`, token expired pause, kill-switch outbox drain).
4. **Matrix Uji Lapangan & Live Upgrade AAB (Manual QA)**:
   - **Upgrade In-Place AAB**: install `v1.8.0+62` (login, set printer, set custom URL bila perlu) → timpa langsung dengan build AAB/APK release baru (R8 minified) → pastikan tidak crash, tidak ter-logout, setting printer utuh, dan outlet `offline_first_enabled = 0` berjalan 100% normal di mode Online Eksisting.
   - **Backward Compat Server Lama**: arahkan AAB baru ke `/api/` versi lama (tanpa `registerDevice`) → pastikan fallback mulus ke mode Online Eksisting tanpa crash.
   - **Shift Lock Verification**: User 1 buka shift di Outlet A → User 2 coba masuk Outlet A → tetap terblokir (`status = 2`). Masuk POS saat offline total → tetap meminta koneksi untuk verifikasi shift.
   - **Mid-Shift Airplane Mode E2E**: masuk POS (shift terverifikasi online) → aktifkan Airplane Mode → produk biasa + package + gift + ongkir + box override → bayar → print Customer & Kitchen → antre email manual → matikan Airplane Mode → cek auto-sync, WA/Email, stok/onhand/kemasan/loyalty `EARN`.
   - **Dual-Tablet Reverse Login (Akun Kasir Sama)**: Tablet A (`A`) & Tablet B (`B`) login bergantian (B dulu baru A) → B tetap `*.B000xx`, A tetap `*.A000xx`, token tidak saling kick.
   - **Mixed-Version Coexistence**: Tablet A APK baru (`*.A00001`) + Tablet C APK lama (`*.000076`) + Web POS (`*.000077`) + Self Order QR (`*.000078`) di outlet & hari yang sama.
   - **Strict Online Flow**: transaksi voucher & redeem poin saat online sukses sinkron; saat sinyal putus tepat saat Bayar → dialog retry / lepas & bayar offline; timeout *after commit* → retry UUID sama → 0 duplikat.
   - **Reinstall / Clear Data Tengah Hari**: auto-reclaim `A` via `ANDROID_ID` + counter lanjut `last_series_today + 1`.
   - **Bentrok Kode Ekstrem (`client_tx_uuid` beda)**: server terima sebagai `TBT261207.A00076-R1`, `printed_kode` tersimpan, WA/Email & `trackPrint` memakai `-R1`.
   - **Clock Skew**: set jam tablet ke 2020 → peringatan keras & nomor tidak memakai `200101`.
   - **Kill-Switch Test**: saat masih ada 2 transaksi `pending`, ubah `offline_first_enabled = 0` di server → nyalakan internet → pastikan 2 transaksi tetap tersinkronisasi sampai habis, dan transaksi baru kembali ke mode Online Eksisting.
5. **Urutan Deploy & Staged Rollout**:
   1. Jalankan SQL migrasi & deploy `d:/laragon/www/pos/api/` (Phase 0 & 1) → pantau 2–3 hari terhadap APK lama & Web POS.
   2. Build AAB release (`flutter build appbundle --release`), rilis ke Internal/Closed Testing Play Store; uji di outlet non-pilot (`offline_first_enabled = 0`) dulu untuk memastikan zero regression mode online.
   3. Aktifkan `offline_first_enabled = 1` hanya untuk **1–2 outlet pilot** di `m_pos_device`, pantau 1–2 minggu.
   4. Staged rollout Play Store (`10% → 25% → 50% → 100%`) dan aktifkan `offline_first_enabled = 1` bertahap per gelombang outlet sambil memantau `tr_offline_sync_log`.

---

## 8. Lampiran Opsional — Patch Manual Web POS (Tidak Dikerjakan Otomatis)

Sesuai kesepakatan, file Web POS di luar `/api/` **tidak akan diubah**. Apabila suatu hari ingin menghilangkan SQL truncation warning `CAST('A00076' AS UNSIGNED)` di sisi Web POS & Self Order QR, cukup tambahkan 1 baris filter berikut pada query `getNumber()` di `d:/laragon/www/pos/config/function.php`, `d:/laragon/www/pos/Penjualan.php`, dan `d:/laragon/www/pos/OrderLanding.php`:

```sql
AND SUBSTRING(kode, -6) REGEXP '^[0-9]{6}$'
```

*(Selama belum dipatch, MySQL/MariaDB pada `SELECT CAST('A00076' AS UNSIGNED)` mengembalikan `0` sehingga tidak menaikkan/mengacaukan `MAX(kode_num)` untuk seri 6 digit numerik.)*
