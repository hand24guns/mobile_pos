# Instruction Set: Implementasi Harga POS per Zona (`mobile_pos` & `/api/`)

Dokumen ini adalah **panduan implementasi teknis lengkap** untuk project **`mobile_pos`** (aplikasi kasir Flutter **dan** backend `/api/` yang terhubung ke database `aibipi_accounting`), agar harga produk per zona, perbedaan harga per channel dalam tiap zona, dan perbedaan harga add-on package per zona berjalan identik dengan **Web POS** (`Penjualan.php`) dan **Self Order QR** (`OrderLanding.php`).

> [!IMPORTANT]
> **Kontrak Arsitektur & Batasan**
> 1. **Master Data Zona & Harga Zona dikelola di Web POS** (`MasterZona.php`, `MasterStore.php`, `ProdukZona.php`). Project `mobile_pos` berperan sebagai **konsumen (read & checkout)** terhadap konfigurasi zona tersebut.
> 2. **Prasyarat Database**: Seluruh DDL tabel/kolom zona (`dim_zona`, `dim_divisi.dim_zona_id`, `dim_produk_zona`, `m_package_addon_zona`) harus sudah dijalankan terlebih dahulu pada database `aibipi_accounting`. *(Tabel `tr_invoice` dan `tr_sales_order` tidak ditambah kolom `dim_zona_id`; pengelompokan laporan per zona mengambil relasi `dim_divisi.dim_zona_id` karena zona bersifat geografis tetap per outlet).*
> 3. **Lokasi File Backend `/api/`** (referensi struktur pada repo POS):
>    - `api/functions_sales.php` *(atau shared helper jika terhubung ke `config/function.php`)*
>    - `api/penjualan/MasterHandler.php`
>    - `api/penjualan/CartHandler.php`
>    - `api/penjualan/LaporanHandler.php` *(opsional untuk harga jual referensi onhand)*

---

## 1. Aturan Bisnis & Logika Fallback Harga

### A. Relasi Organisasi, Zona, dan Store
- 1 Organisasi (`dim_organisasi_id`) dapat memiliki beberapa Zona pada tabel `dim_zona`, dengan maksimal **1 Zona Default** (`is_default = 1 AND isactive = 1`).
- Setiap Store/Outlet (`dim_divisi`) terhubung ke 1 Zona melalui `dim_divisi.dim_zona_id` (nullable).
- **Resolusi Zona Aktif Store (`$storeZonaID`)**:
  - Jika `dim_divisi.dim_zona_id` terisi dan zona tersebut aktif (`dim_zona.isactive = 1`), pakai `dim_zona_id` tersebut.
  - Jika `dim_divisi.dim_zona_id` bernilai `NULL` atau nonaktif, fallback ke `defaultZonaID` milik organisasi (`dim_zona.is_default = 1 AND isactive = 1`).

### B. Fallback Harga Produk (6-Step Priority Chain)
Tabel `dim_produk_zona` menyimpan harga produk berdasarkan `(dim_organisasi_id, dim_zona_id, dim_produk_id, dim_salestipe_id)`, dengan konvensi **`dim_salestipe_id = 0`** berarti berlaku untuk **Semua Channel (Default Zona)** pada zona tersebut (menghindari jebakan `NULL` pada `UNIQUE INDEX` MySQL/MariaDB).

Untuk sebuah produk (`$produkID`) di organisasi (`$organisasiID`), store (`$divisiID` -> `$storeZonaID`), dan channel (`$salesTipeID`), harga unit dasar (`hpj`) ditentukan berdasarkan **nilai pertama yang ditemukan**:

1. `dim_produk_zona` untuk `dim_zona_id = $storeZonaID` AND `dim_salestipe_id = $salesTipeID` *(jika `$storeZonaID > 0 && $salesTipeID > 0`)*
2. `dim_produk_zona` untuk `dim_zona_id = $storeZonaID` AND `dim_salestipe_id = 0` *(jika `$storeZonaID > 0` — harga umum zona store)*
3. `dim_produk_zona` untuk `dim_zona_id = $defaultZonaID` AND `dim_salestipe_id = $salesTipeID` *(jika `$defaultZonaID > 0 && $defaultZonaID != $storeZonaID && $salesTipeID > 0` — fallback ke channel zona default)*
4. `dim_produk_salestipe` untuk `dim_produk_id = $produkID` AND `dim_salestipe_id = $salesTipeID` *(jika `$salesTipeID > 0` — fallback ke harga channel global eksisting)*
5. `dim_produk_zona` untuk `dim_zona_id = $defaultZonaID` AND `dim_salestipe_id = 0` *(jika `$defaultZonaID > 0` — fallback ke harga umum zona default)*
6. `dim_produk.hpj` *(fallback final ke harga dasar master produk)*

> [!TIP]
> **Contoh Kasus Nyata (Item A: `dim_produk.hpj = 25000`)**:
> - Zona 1 (`is_default = 1`): Walk-in (`0`) = `25000`, GoFood (`2`) = `28000`
> - Zona 2 (`is_default = 0`): Walk-in (`0`) = `30000`, GoFood (`2`) = *tidak diset*; Item B = *sama sekali tidak diset di Zona 2*
> - **Hasil**:
>   - Store Zona 2 jual Item A (Walk-in) → **30.000** *(Step 2)*
>   - Store Zona 2 jual Item A (GoFood) → **30.000** *(Step 2 — tidak turun ke 28.000 milik Zona 1 karena Zona 2 sudah punya harga dasar zona)*
>   - Store Zona 2 jual Item B (Walk-in) → **25.000** *(Step 5/6 fallback ke Zona Default / HPJ)*
>   - Store Zona 2 jual Item B (GoFood) → **28.000** *(Step 3 fallback ke GoFood Zona Default)*

### C. Fallback Harga Add-on Package (3-Step Priority Chain)
Tabel `m_package_addon_zona` menyimpan override `harga_tambah` per `(dim_organisasi_id, dim_zona_id, m_package_addon_id)`.
Untuk setiap add-on (`$addonID`) pada store (`$divisiID` -> `$storeZonaID`):

1. `m_package_addon_zona.harga_tambah` untuk `dim_zona_id = $storeZonaID` *(jika `$storeZonaID > 0`)*
2. `m_package_addon_zona.harga_tambah` untuk `dim_zona_id = $defaultZonaID` *(jika `$defaultZonaID > 0 && $defaultZonaID != $storeZonaID`)*
3. `m_package_addon.harga_tambah` *(fallback final ke harga default master add-on)*

### D. Transaksi yang TIDAK Boleh Mengubah Harga Master Saat Ini
- **`getItems` & `getCartItemsAsIs`**: tetap baca `temp_invoice.hpj` as-is (jangan recalculate dari master).
- **`retrievePending`**: tetap baca `tr_sales_orderdetil.harga` dan `tr_sales_orderdetil.package_addon_harga` as-is.
- **`loadRetur`**: tetap baca `tr_invoicedetil.harga` dan `netto` invoice asal as-is.

---

## 2. Referensi Skema Database Baru

Pastikan tabel & kolom berikut sudah tersedia di database sebelum deploy `/api/` dan `mobile_pos`:

- `dim_zona` (`dim_zona_id`, `dim_organisasi_id`, `kode`, `nama`, `deskripsi`, `is_default`, `isactive`)
- `dim_divisi.dim_zona_id` (`INT NULL DEFAULT NULL`)
- `dim_produk_zona` (`dim_produk_zona_id`, `dim_organisasi_id`, `dim_zona_id`, `dim_produk_id`, `dim_salestipe_id` `DEFAULT 0`, `harga`)
- `m_package_addon_zona` (`m_package_addon_zona_id`, `dim_organisasi_id`, `dim_zona_id`, `m_package_addon_id`, `harga_tambah`)

> [!NOTE]
> `tr_invoice` dan `tr_sales_order` **tidak diubah**, sehingga `OrderHandler.php` (`simpanPending`) dan `CheckoutHandler.php` (`prosesBayar`) tidak perlu modifikasi kolom `INSERT`.

---

## 3. Perubahan Backend `/api/` (PHP)

### Langkah 3.1 — Tambahkan Helper Resolver Zona di `api/functions_sales.php` (atau `config/function.php`)

> [!NOTE]
> Jika repo `/api/` terpisah dari Web POS, tempatkan helper berikut di `api/functions_sales.php` dengan penjaga `if (!function_exists(...))` agar tidak bentrok bila `config/function.php` juga di-`require_once`.

Implementasikan 6 fungsi helper berikut:

```php
if (!function_exists('getDefaultZonaID')) {
  function getDefaultZonaID($organisasiID) {
    global $db;
    $organisasiID = (int)$organisasiID;
    if ($organisasiID <= 0) return 0;

    $stmt = $db->prepare("
      SELECT dim_zona_id
      FROM dim_zona
      WHERE dim_organisasi_id = ? AND isactive = 1 AND is_default = 1
      ORDER BY dim_zona_id ASC
      LIMIT 1
    ");
    if (!$stmt) return 0;
    $stmt->bind_param("i", $organisasiID);
    $stmt->execute();
    $stmt->bind_result($zonaID);
    $found = $stmt->fetch();
    $stmt->close();

    return ($found && (int)$zonaID > 0) ? (int)$zonaID : 0;
  }
}

if (!function_exists('getStoreZonaInfo')) {
  function getStoreZonaInfo($divisiID, $organisasiID = 0) {
    global $db;
    $divisiID     = (int)$divisiID;
    $organisasiID = (int)$organisasiID;

    $result = [
      'dim_zona_id'     => null,
      'zona_nama'       => '',
      'effective_id'    => 0,
      'default_zona_id' => 0,
    ];

    if ($divisiID > 0) {
      $stmt = $db->prepare("
        SELECT d.dim_organisasi_id, d.dim_zona_id, z.nama AS zona_nama, COALESCE(z.isactive, 0) AS zona_active
        FROM dim_divisi d
        LEFT JOIN dim_zona z ON z.dim_zona_id = d.dim_zona_id AND z.dim_organisasi_id = d.dim_organisasi_id
        WHERE d.dim_divisi_id = ?
        LIMIT 1
      ");
      if ($stmt) {
        $stmt->bind_param("i", $divisiID);
        $stmt->execute();
        $row = $stmt->get_result()->fetch_assoc();
        $stmt->close();

        if ($row) {
          if ($organisasiID <= 0) {
            $organisasiID = (int)($row['dim_organisasi_id'] ?? 0);
          }
          if (!empty($row['dim_zona_id']) && (int)($row['zona_active'] ?? 0) === 1) {
            $result['dim_zona_id']  = (int)$row['dim_zona_id'];
            $result['zona_nama']    = (string)($row['zona_nama'] ?? '');
            $result['effective_id'] = (int)$row['dim_zona_id'];
          }
        }
      }
    }

    $defaultZonaID = ($organisasiID > 0) ? getDefaultZonaID($organisasiID) : 0;
    $result['default_zona_id'] = $defaultZonaID;

    if ($result['effective_id'] <= 0 && $defaultZonaID > 0) {
      $result['effective_id'] = $defaultZonaID;
      $stmtDef = $db->prepare("SELECT nama FROM dim_zona WHERE dim_zona_id = ? LIMIT 1");
      if ($stmtDef) {
        $stmtDef->bind_param("i", $defaultZonaID);
        $stmtDef->execute();
        $stmtDef->bind_result($defNama);
        if ($stmtDef->fetch()) {
          $result['zona_nama'] = (string)$defNama;
        }
        $stmtDef->close();
      }
    }

    return $result;
  }
}

if (!function_exists('getStoreZonaID')) {
  function getStoreZonaID($divisiID, $organisasiID = 0) {
    $info = getStoreZonaInfo($divisiID, $organisasiID);
    return (int)$info['effective_id'];
  }
}

if (!function_exists('resolveProdukHargaBatch')) {
  /**
   * Resolve harga batch produk untuk (organisasiID, divisiID, salesTipeID).
   * Menghindari N+1 query pada daftar katalog / pencarian produk.
   *
   * @return array [dim_produk_id => float harga]
   */
  function resolveProdukHargaBatch(array $produkIDs, $organisasiID, $divisiID = 0, $salesTipeID = 0) {
    global $db;
    $organisasiID = (int)$organisasiID;
    $divisiID     = (int)$divisiID;
    $salesTipeID  = max(0, (int)$salesTipeID);

    $cleanIds = array_values(array_unique(array_filter(array_map('intval', $produkIDs), fn($id) => $id > 0)));
    if (empty($cleanIds) || $organisasiID <= 0) {
      return [];
    }

    $zonaInfo      = getStoreZonaInfo($divisiID, $organisasiID);
    $storeZonaID   = (int)$zonaInfo['effective_id'];
    $defaultZonaID = (int)$zonaInfo['default_zona_id'];

    $ph    = implode(',', array_fill(0, count($cleanIds), '?'));
    $types = 'i' . str_repeat('i', count($cleanIds));

    // 1. Ambil harga dasar dim_produk.hpj
    $basePrices = [];
    $stmtBase   = $db->prepare("SELECT dim_produk_id, COALESCE(hpj, 0) AS hpj FROM dim_produk WHERE dim_organisasi_id = ? AND dim_produk_id IN ($ph)");
    $stmtBase->bind_param($types, $organisasiID, ...$cleanIds);
    $stmtBase->execute();
    $resBase = $stmtBase->get_result();
    while ($r = $resBase->fetch_assoc()) {
      $basePrices[(int)$r['dim_produk_id']] = (float)$r['hpj'];
    }
    $stmtBase->close();

    // 2. Ambil harga channel global dim_produk_salestipe (jika salesTipeID > 0)
    $channelPrices = [];
    if ($salesTipeID > 0) {
      $stmtCh = $db->prepare("
        SELECT dim_produk_id, harga
        FROM dim_produk_salestipe
        WHERE dim_organisasi_id = ? AND dim_salestipe_id = ? AND dim_produk_id IN ($ph)
      ");
      $typesCh = 'ii' . str_repeat('i', count($cleanIds));
      $stmtCh->bind_param($typesCh, $organisasiID, $salesTipeID, ...$cleanIds);
      $stmtCh->execute();
      $resCh = $stmtCh->get_result();
      while ($r = $resCh->fetch_assoc()) {
        if ($r['harga'] !== null) {
          $channelPrices[(int)$r['dim_produk_id']] = (float)$r['harga'];
        }
      }
      $stmtCh->close();
    }

    // 3. Ambil harga zona (storeZonaID & defaultZonaID) untuk channel (salesTipeID & 0)
    $zonaMap  = []; // [zona_id][produk_id][salestipe_id] = float harga
    $zonaIds  = array_values(array_unique(array_filter([$storeZonaID, $defaultZonaID], fn($z) => $z > 0)));
    if (!empty($zonaIds)) {
      $stList = ($salesTipeID > 0) ? [0, $salesTipeID] : [0];
      $phZ    = implode(',', array_fill(0, count($zonaIds), '?'));
      $phSt   = implode(',', array_fill(0, count($stList), '?'));
      $sqlZ   = "
        SELECT dim_zona_id, dim_produk_id, dim_salestipe_id, harga
        FROM dim_produk_zona
        WHERE dim_organisasi_id = ?
          AND dim_zona_id IN ($phZ)
          AND dim_salestipe_id IN ($phSt)
          AND dim_produk_id IN ($ph)
      ";
      $typesZ  = 'i' . str_repeat('i', count($zonaIds)) . str_repeat('i', count($stList)) . str_repeat('i', count($cleanIds));
      $paramsZ = array_merge([$organisasiID], $zonaIds, $stList, $cleanIds);
      $stmtZ   = $db->prepare($sqlZ);
      $stmtZ->bind_param($typesZ, ...$paramsZ);
      $stmtZ->execute();
      $resZ = $stmtZ->get_result();
      while ($r = $resZ->fetch_assoc()) {
        $zonaMap[(int)$r['dim_zona_id']][(int)$r['dim_produk_id']][(int)$r['dim_salestipe_id']] = (float)$r['harga'];
      }
      $stmtZ->close();
    }

    // 4. Evaluasi 6-Step Priority Chain per produk
    $resolved = [];
    foreach ($cleanIds as $pid) {
      if ($storeZonaID > 0 && $salesTipeID > 0 && isset($zonaMap[$storeZonaID][$pid][$salesTipeID])) {
        $resolved[$pid] = $zonaMap[$storeZonaID][$pid][$salesTipeID];
      } elseif ($storeZonaID > 0 && isset($zonaMap[$storeZonaID][$pid][0])) {
        $resolved[$pid] = $zonaMap[$storeZonaID][$pid][0];
      } elseif ($defaultZonaID > 0 && $defaultZonaID !== $storeZonaID && $salesTipeID > 0 && isset($zonaMap[$defaultZonaID][$pid][$salesTipeID])) {
        $resolved[$pid] = $zonaMap[$defaultZonaID][$pid][$salesTipeID];
      } elseif ($salesTipeID > 0 && isset($channelPrices[$pid])) {
        $resolved[$pid] = $channelPrices[$pid];
      } elseif ($defaultZonaID > 0 && isset($zonaMap[$defaultZonaID][$pid][0])) {
        $resolved[$pid] = $zonaMap[$defaultZonaID][$pid][0];
      } else {
        $resolved[$pid] = $basePrices[$pid] ?? 0.0;
      }
    }

    return $resolved;
  }
}

if (!function_exists('resolveProdukHarga')) {
  function resolveProdukHarga($produkID, $organisasiID, $divisiID = 0, $salesTipeID = 0) {
    $produkID = (int)$produkID;
    if ($produkID <= 0) return 0.0;
    $map = resolveProdukHargaBatch([$produkID], $organisasiID, $divisiID, $salesTipeID);
    return (float)($map[$produkID] ?? 0.0);
  }
}

if (!function_exists('resolveAddonHargaBatch')) {
  /**
   * Resolve harga tambahan add-on package per zona:
   * (1) m_package_addon_zona (storeZonaID)
   * (2) m_package_addon_zona (defaultZonaID)
   * (3) m_package_addon.harga_tambah
   *
   * @return array [m_package_addon_id => float harga_tambah]
   */
  function resolveAddonHargaBatch(array $addonIDs, $organisasiID, $divisiID = 0) {
    global $db;
    $organisasiID = (int)$organisasiID;
    $divisiID     = (int)$divisiID;

    $cleanIds = array_values(array_unique(array_filter(array_map('intval', $addonIDs), fn($id) => $id > 0)));
    if (empty($cleanIds) || $organisasiID <= 0) {
      return [];
    }

    $zonaInfo      = getStoreZonaInfo($divisiID, $organisasiID);
    $storeZonaID   = (int)$zonaInfo['effective_id'];
    $defaultZonaID = (int)$zonaInfo['default_zona_id'];

    $ph    = implode(',', array_fill(0, count($cleanIds), '?'));
    $types = 'i' . str_repeat('i', count($cleanIds));

    // 1. Harga default dari m_package_addon
    $baseAddons = [];
    $stmtBase   = $db->prepare("SELECT m_package_addon_id, COALESCE(harga_tambah, 0) AS harga_tambah FROM m_package_addon WHERE dim_organisasi_id = ? AND m_package_addon_id IN ($ph)");
    $stmtBase->bind_param($types, $organisasiID, ...$cleanIds);
    $stmtBase->execute();
    $resBase = $stmtBase->get_result();
    while ($r = $resBase->fetch_assoc()) {
      $baseAddons[(int)$r['m_package_addon_id']] = (float)$r['harga_tambah'];
    }
    $stmtBase->close();

    // 2. Override dari m_package_addon_zona
    $zonaAddons = []; // [zona_id][addon_id] = float
    $zonaIds    = array_values(array_unique(array_filter([$storeZonaID, $defaultZonaID], fn($z) => $z > 0)));
    if (!empty($zonaIds)) {
      $phZ     = implode(',', array_fill(0, count($zonaIds), '?'));
      $sqlAZ   = "
        SELECT dim_zona_id, m_package_addon_id, harga_tambah
        FROM m_package_addon_zona
        WHERE dim_organisasi_id = ? AND dim_zona_id IN ($phZ) AND m_package_addon_id IN ($ph)
      ";
      $typesAZ  = 'i' . str_repeat('i', count($zonaIds)) . str_repeat('i', count($cleanIds));
      $paramsAZ = array_merge([$organisasiID], $zonaIds, $cleanIds);
      $stmtAZ   = $db->prepare($sqlAZ);
      $stmtAZ->bind_param($typesAZ, ...$paramsAZ);
      $stmtAZ->execute();
      $resAZ = $stmtAZ->get_result();
      while ($r = $resAZ->fetch_assoc()) {
        $zonaAddons[(int)$r['dim_zona_id']][(int)$r['m_package_addon_id']] = (float)$r['harga_tambah'];
      }
      $stmtAZ->close();
    }

    $resolved = [];
    foreach ($cleanIds as $aid) {
      if ($storeZonaID > 0 && isset($zonaAddons[$storeZonaID][$aid])) {
        $resolved[$aid] = $zonaAddons[$storeZonaID][$aid];
      } elseif ($defaultZonaID > 0 && $defaultZonaID !== $storeZonaID && isset($zonaAddons[$defaultZonaID][$aid])) {
        $resolved[$aid] = $zonaAddons[$defaultZonaID][$aid];
      } else {
        $resolved[$aid] = $baseAddons[$aid] ?? 0.0;
      }
    }

    return $resolved;
  }
}

if (!function_exists('resolveAddonHarga')) {
  function resolveAddonHarga($addonID, $organisasiID, $divisiID = 0) {
    $addonID = (int)$addonID;
    if ($addonID <= 0) return 0.0;
    $map = resolveAddonHargaBatch([$addonID], $organisasiID, $divisiID);
    return (float)($map[$addonID] ?? 0.0);
  }
}
```

---

### Langkah 3.2 — Update `api/penjualan/MasterHandler.php`

1. **`case 'getOrganisasiID'`**:
   - Panggil `getStoreZonaInfo($storeID, $orgID)` dan tambahkan ke response JSON:
     - `'dim_zona_id' => $zonaInfo['effective_id'] > 0 ? $zonaInfo['effective_id'] : null`
     - `'zona_nama' => $zonaInfo['zona_nama']`
2. **`case 'getStores'`**:
   - Opsional namun direkomendasikan: sertakan `'dim_zona_id'` dan `'zona_nama'` per item store dari `getStoreZonaInfo($outletID)` sehingga dropdown pilih outlet di Flutter bisa langsung menampilkan zona masing-masing toko.
3. **`case 'getStoreData'`**:
   - Sertakan `'dim_zona_id'` dan `'zona_nama'` di payload response agar UI pengaturan / info store di Flutter menampilkan zona store aktif.
4. **`case 'searchProduk'`**:
   - Ambil `$storeID = (int)($_POST['store_id'] ?? $_POST['divisi_id'] ?? 0);`
   - Select `p.dim_produk_id, p.kode, p.nama, p.is_gift` (tanpa mengandalkan `COALESCE(s.harga, p.hpj)` SQL lama).
   - Kumpulkan `dim_produk_id`, panggil `$priceMap = resolveProdukHargaBatch($prodIds, $organisasiID, $storeID, $salesTipeID);`, lalu isi `'hpj' => (float)($priceMap[$pid] ?? 0)`.
   - *(Opsional)* Hilangkan `dim_produk_id` dari payload response jika Flutter tidak membutuhkannya, atau tetap sertakan — pastikan field `'kode'`, `'nama'`, `'is_gift'`, `'hpj'` tetap konsisten!
5. **`case 'getImageProducts'`**:
   - Ambil `$storeID = (int)($_POST['store_id'] ?? $_POST['divisi_id'] ?? 0);`
   - Pada query per kategori maupun blok fallback `if (empty($categories))`, ikut ambil `p.dim_produk_id`, lalu hitung harga seluruh produk dengan `resolveProdukHargaBatch($allProductIds, $organisasiID, $storeID, $salesTipeID)`.
   - Jangan lupa blok fallback `if (empty($categories))` juga **wajib** memakai `resolveProdukHargaBatch` (sebelumnya hanya membaca `SELECT kode, nama, hpj ...`).

---

### Langkah 3.3 — Update `api/penjualan/CartHandler.php`

1. **`case 'insertItem'`**:
   - `$divisiID` (`store_id`) dan `$salesTipeID` (`salestipe_id`) sudah tersedia.
   - Ambil `p.dim_produk_id, p.nama` dari `dim_produk` (`WHERE p.kode = ? AND p.dim_organisasi_id = ? AND p.isactive = 1 AND p.is_kemasan = 0`), lalu hitung:
     ```php
     $hpj = resolveProdukHarga($produkID, $organisasiID, $divisiID, $salesTipeID);
     ```
2. **`case 'cekPackage'`**:
   - Ambil `$divisiID = (int)($_POST['store_id'] ?? $_POST['divisi_id'] ?? 0);`
   - Ambil `p.dim_produk_id, p.nama, p.is_package` dari `dim_produk`, lalu hitung harga dasar package:
     ```php
     $hpjDasar = resolveProdukHarga($produkID, $organisasiID, $divisiID, $salesTipeID);
     ```
   - Kumpulkan seluruh `m_package_addon_id` dari `$stmtAddon`, lalu resolve harganya sekaligus:
     ```php
     $addonPriceMap = resolveAddonHargaBatch($addonIds, $organisasiID, $divisiID);
     ```
   - Gunakan `(float)($addonPriceMap[$addonId] ?? $row['harga_tambah'])` untuk field `'harga_tambah'` di setiap item pada `addon_groups`!
3. **`case 'insertPackage'` & `case 'editPackage'`**:
   - `$divisiID` (`store_id`) dan `$salesTipeID` (`salestipe_id`) sudah tersedia.
   - Hitung `$hpjDasar = resolveProdukHarga($produkID, $organisasiID, $divisiID, $salesTipeID);`.
   - **Validasi & hitung ulang `$addonHarga` di server (Penting!)**:
     Jangan percaya mentah-mentah `$_POST['addon_harga']` atau `$addon['harga']` dari payload client. Ambil ID add-on yang dipilih (`$addon['id'] ?? $addon['m_package_addon_id'] ?? 0`), panggil `resolveAddonHargaBatch($selectedAddonIds, $organisasiID, $divisiID)`, lalu hitung ulang:
     - `harga` per add-on di dalam JSON `packages_notes` (`$addonDetail[]['harga']`)
     - total `$addonHargaServer` yang disimpan ke `temp_invoice.package_addon_harga`
     - `$hpjFinal = $hpjDasar + $addonHargaServer`
     *(Fallback: jika ada payload APK sangat lama yang mengirim `addon` tanpa `id`, pakai `(float)($addon['harga'] ?? 0)` hanya ketika `id <= 0`)*.
4. **`case 'quickAdd'`**:
   - `$divisiID` dan `$salesTipeID` sudah tersedia.
   - Hitung `$hpj = resolveProdukHarga($produkID, $organisasiID, $divisiID, $salesTipeID);` (untuk `$isFree === 1`, `subtotalAwal` tetap `0`, sedangkan `hpj` mencerminkan harga zona normal item tersebut).
5. **`case 'recalculateChannel'`**:
   - `$divisiID` (`store_id`) dan `$salesTipeID` (`salestipe_id`) sudah tersedia.
   - Pada loop item `temp_invoice` (`SELECT dim_produk_id, kode, packages_notes, package_addon_harga FROM temp_invoice ...`):
     ```php
     $baseHarga  = resolveProdukHarga((int)$item['dim_produk_id'], $organisasiID, $divisiID, $salesTipeID);
     $hargaFinal = $baseHarga + (float)($item['package_addon_harga'] ?? 0);
     ```
     *(Catatan: pastikan query `SELECT` di `recalculateChannel` juga mengambil `dim_produk_id`, atau lookup `dim_produk_id` jika kosong).*
6. **`case 'getItems'`, `case 'getCartItemsAsIs'`, `case 'loadRetur'`**:
   - **TIDAK diubah** — harga tetap membaca `temp_invoice.hpj` / `tr_invoicedetil.harga` as-is.

---

### Langkah 3.4 — Verifikasi `api/penjualan/OrderHandler.php` & `api/penjualan/CheckoutHandler.php`

- **`OrderHandler.php` (`simpanPending` & `retrievePending`)**: Tidak perlu ubah skema `INSERT`; pastikan `retrievePending` tetap membaca `tr_sales_orderdetil.harga` dan `package_addon_harga` apa adanya (tidak overwrite harga pending order).
- **`CheckoutHandler.php` (`prosesBayar`)**: Tidak perlu ubah query `INSERT INTO tr_invoice`; harga final dari `temp_invoice.hpj` otomatis tersimpan ke `tr_invoicedetil.harga` dan `tr_invoice.gross`.

---

## 4. Perubahan Aplikasi Flutter (`mobile_pos`)

### Langkah 4.1 — Model & Session Store
1. Pada model `Store` / `StoreSetting` / `OrganizationSession`:
   - Tambahkan field opsional:
     - `int? dimZonaId` (parsing dari `json['dim_zona_id']`)
     - `String zonaNama` (parsing dari `json['zona_nama'] ?? ''`)
2. Pastikan nilai `dimZonaId` dan `zonaNama` di-update setiap kali:
   - App memanggil `getOrganisasiID` setelah login / pilih outlet.
   - App memanggil `getStoreData` atau `getStores`.

### Langkah 4.2 — Kirim `store_id` di Semua Endpoint Harga & Katalog
Periksa seluruh service API di project `mobile_pos` dan pastikan parameter **`store_id`** selalu dikirim pada request berikut:
1. **`action=searchProduk`**:
   - Tambahkan `'store_id': activeStoreId.toString()` pada body POST (selain `organisasi_id`, `salestipe_id`, `term`).
2. **`action=getImageProducts`**:
   - Tambahkan `'store_id': activeStoreId.toString()` pada body POST (selain `organisasi_id`, `salestipe_id`).
3. **`action=cekPackage`**:
   - Tambahkan `'store_id': activeStoreId.toString()` pada body POST (selain `sku`, `organisasi_id`, `salestipe_id`).
4. **`action=insertItem`, `insertPackage`, `editPackage`, `quickAdd`, `recalculateChannel`**:
   - Verifikasi seluruhnya sudah mengirim `store_id` dan `salestipe_id` yang berasal dari state store & channel aktif saat ini.

### Langkah 4.3 — Manajemen Cache & Siklus Ganti Store / Channel
1. **Saat User Mengganti Store Aktif (`store_id`)**:
   - Clear cache daftar produk bergambar (`getImageProducts`), cache autocomplete `searchProduk`, dan cache detail package jika ada.
   - Reload `getOrganisasiID` + `getImageProducts` untuk `store_id` baru agar harga produk & badge zona langsung berubah sesuai zona toko baru.
   - Jika terdapat item di keranjang aktif (`temp_invoice`) dan user mencoba ganti store ke store dengan `dimZonaId` berbeda, tampilkan konfirmasi/peringatan untuk menyelesaikan atau mengosongkan keranjang terlebih dahulu agar tidak terjadi pencampuran harga antar zona dalam 1 invoice.
2. **Saat User Mengganti Channel (`salestipe_id`)**:
   - Tetap panggil `recalculateChannel` (jika keranjang tidak kosong) dan reload `getImageProducts` agar grid menu juga menampilkan harga channel pada zona store aktif.
3. **Package & Add-on Modal**:
   - Selalu render harga dasar package (`hpj`) dan tambahan harga tiap add-on (`harga_tambah`) langsung dari respons `cekPackage` terbaru (jangan gunakan snapshot master add-on global yang di-cache saat startup).

### Langkah 4.4 — Penyesuaian UI Kasir (Non-Intrusif)
- Tampilkan **badge/chip informasi zona** (read-only) di dekat nama store pada layar POS atau halaman Info Toko jika `zonaNama.isNotEmpty` (contoh: `Outlet Bandung · Zona 1`).
- **Jangan** menyediakan dropdown ubah zona di layar kasir agar kasir tidak bisa mengubah zona harga secara manual.
- Jika `zonaNama` kosong (`dim_zona_id == null`), sembunyikan badge tanpa error (backward compatible untuk organisasi yang belum mengaktifkan zona).

---

## 5. Checklist Uji Verifikasi (`mobile_pos`)

- [ ] **Store Zona 1 vs Zona 2**: Login/pilih Store Zona 1 → `searchProduk` & `getImageProducts` menampilkan `25.000`; pindah ke Store Zona 2 → menampilkan `30.000`.
- [ ] **Channel Berbeda per Zona**: Di Store Zona 2, ubah Channel dari `Walk-In` ke `GoFood` → harga produk baru dan item di cart (`recalculateChannel`) berubah sesuai override `(Zona 2, GoFood)`.
- [ ] **Fallback ke Zona Default**: Item B yang tidak di-set di Zona 2 otomatis memakai harga Zona Default (`is_default = 1`), lalu ke `dim_produk_salestipe`, lalu `dim_produk.hpj`.
- [ ] **Add-on Package per Zona**: Buka modal package (`cekPackage`) di Zona 2 → harga dasar package dan `harga_tambah` tiap add-on sesuai zona (dan add-on yang belum di-set di Zona 2 fallback ke Zona Default / `m_package_addon.harga_tambah`).
- [ ] **Edit Package & Hold/Retrieve**: Simpan pending order (`simpanPending`), ubah harga di master zona, lalu `retrievePending` → harga tetap mempertahankan snapshot saat pesan; `editPackage` memakai harga zona aktif.
- [ ] **Checkout & Retur**: `prosesBayar` sukses menyimpan `tr_invoicedetil.harga` dan `tr_invoice.gross` sesuai harga zona store; `loadRetur` tetap memakai harga invoice asal.
