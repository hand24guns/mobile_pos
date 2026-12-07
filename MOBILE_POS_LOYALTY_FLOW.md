# Spesifikasi Flow & Aksi Perubahan Loyalty Point pada Input Penjualan (API & Flutter `mobile_pos`)

Dokumen ini menjadi acuan teknis untuk mengimplementasikan fitur **Loyalty Point Member (Phase 2B beserta aturan Phase 2A/2C & output Phase 2D yang melekat pada alur Input Penjualan, Struk, Notifikasi, Laporan Penjualan, dan Tutup Shift)** pada:
1. Backend API: `/api/` (`d:\laragon\www\pos\api\`)
2. Aplikasi Mobile Flutter: `D:\projects\mobile_pos`

> [!NOTE]
> **Status Phase Pengembangan:**
> - **Phase 2A–2D (`Modul VII — Loyalty Point Member`)** pada Web POS sudah **Selesai (`4/4`)**.
> - **Phase 2 lanjutan** pada [`PLAN_PENGEMBANGAN.md`](./PLAN_PENGEMBANGAN.md) adalah modul berbeda (**II. Integrasi Marketplace, Sync Stok & Jurnal Harian Accounting** `II.a–II.d`).
> - Dokumen ini fokus pada penyelarasan penuh alur **Input Penjualan**, **Struk/PDF/Notifikasi**, **Void/Retur**, **Shift**, dan **Laporan Penjualan** di `/api/` + `D:\projects\mobile_pos` agar berbagi engine, data, dan perhitungan yang identik dengan Web POS.

---

## 1. Prinsip Arsitektur & Single Source of Truth

Seluruh aturan bisnis inti Loyalty Point **sudah tersedia** di [`config/function.php`](./config/function.php) dan di-load otomatis oleh [`api/penjualan.php`](./api/penjualan.php) (`require_once '../config/function.php';`).

Agar Web POS dan Flutter `mobile_pos` **tidak memiliki logika ganda atau selisih angka**, backend `/api/` wajib memanggil helper bersama di [`config/function.php`](./config/function.php):

| Fungsi di [`config/function.php`](./config/function.php) | Peran |
| :--- | :--- |
| `getLoyaltyConfig($organisasiID, $divisiID)` | Cek aktivasi organisasi (`m_loyalty`) + store (`dim_divisi.is_point`), tarif earn & redeem, 3 kebijakan double-discount, dan mode expired. |
| `getMemberActiveLoyaltyPoints($bpID, $organisasiID)` | Hitung saldo aktif real-time dari lot `EARN` dengan `point_sisa > 0` yang belum kadaluwarsa (`expired_at IS NULL OR expired_at >= NOW()`). |
| `getMemberActiveLoyaltyLots($bpID, $organisasiID, $forUpdate)` | Ambil daftar lot aktif urutan FIFO (expired terdekat lebih dulu; `NULL` paling akhir), mendukung `FOR UPDATE` saat transaksi checkout. |
| `expireMemberLoyaltyPointsInTx($bpID, $organisasiID, $userID)` | Lazy expiration atomik sebelum validasi redeem di transaksi DB. |
| `evaluateCartLoyaltyEligibility(...)` | Evaluasi isi `temp_invoice` (`diskon_source`), voucher, member discount, item promo/gratis, mode retur, dan hitung `eligible_redeem_subtotal`, `max_redeem_points`, `eligible_earn_nominal`. |
| `resolveLoyaltyPointsForCart($eligibility, $requestedPoints, $strict)` | Menghitung `redeem_points`, `redeem_discount`, dan estimasi `points_earned`; pada mode `$strict = false` melakukan auto-cap/reset UI, sedangkan `$strict = true` melempar validasi gagal saat checkout. |
| `computeLoyaltyExpiredAt($config, $baseDateTime)` | Hitung tanggal kadaluwarsa lot (`never`, `fixed_yearly`, `activity_based`). |
| `extendMemberActiveLotsExpiryInTx(...)` | Perpanjang masa berlaku lot aktif saat `expiry_mode = 'activity_based'` & `extend_expiry_on_earn = 1`. |
| `syncMemberLoyaltyBalanceInTx($bpID, $organisasiID)` | Sinkronisasi cache saldo `dim_bp.point` agar selalu sama dengan total lot aktif. |
| `reverseLoyaltyOnReturInTx(...)` & `reverseLoyaltyOnVoidInTx(...)` | Pembalikan poin saat retur / approve void (tarik `EARN` terpakai & kembalikan `REDEEM` sesuai kondisi expired lot). |
| `getInvoiceLoyaltySummary($invoiceRow)` | Ringkasan loyalty untuk struk customer, email, WA, dan reprint (`show_loyalty`, `diskon_item`, `point_discount`, `point_redeemed`, `point_earned`, `active_points`, `status_note`). |
| `getSalesShiftData($userID, $storeID, $organisasiID, $openShift)` | Perhitungan penjualan shift sesuai `tr_payment.totalbayar` dan mengecualikan `'VO'`. |

> [!IMPORTANT]
> **Aturan Diskon Header (`tr_invoice.diskon`):**
> Di Web POS, `tr_invoice.diskon` menyimpan **total gabungan** `diskon_item + point_discount`.  
> Akibatnya:
> - Total tagihan invoice adalah `gross - diskon + COALESCE(ongkir, 0) - COALESCE(fee, 0)` (**jangan** mengurangi `point_discount` dua kali).
> - Pada tampilan struk/laporan yang memisahkan baris, `diskon_item = max(0, invoice.diskon - invoice.point_discount)`.

---

## 2. Audit Gap Kondisi Saat Ini (`/api/` vs `mobile_pos` vs Web POS)

Hasil penelusuran kode aktual menemukan beberapa gap sekaligus **bug eksisting** di `/api/` yang wajib diperbaiki bersamaan dengan implementasi Loyalty Point:

| Area | Kondisi Eksisting di `/api/` & `mobile_pos` | Target Setelah Diselaraskan dengan Web POS |
| :--- | :--- | :--- |
| **Konfigurasi Store & Org** | `MasterHandler::getStoreData` & `getOrganisasiID` belum mengirim status loyalty (`is_point`, tarif, policy). | Kirim `loyalty_config` dari `getLoyaltyConfig($organisasiID, $storeID)`. |
| **Pencarian & Pemilihan Member** | 1. `MasterHandler::searchMember` & `MemberHandler` hardcode `dim_grupbp_id = 2`, tanpa info saldo poin.<br>2. `widgets_header.dart` saat pilih/hapus member **tidak memanggil** `CartService.recalculate` + `_refreshFromApi()` (hanya `add_member_sheet` yang memanggil). | 1. Gunakan filter grup `kategori_bp_id = 1 OR LOWER(TRIM(nama)) IN ('customer','member')` + hitung saldo aktif non-expired `active_point`.<br>2. Pilih/hapus member wajib trigger `recalculate`, reset/revalidasi `redeemPoints`, dan refresh summary + loyalty UI. |
| **Diskon Item & `diskon_source`** | `api/functions_sales.php::applyDiskon()` masih versi lama: tidak mengisi `temp_invoice.diskon_source` (`normal`, `promo`, `member`, `voucher`, `is_free`), tidak meng-handle baris retur `qty <= 0`, dan `CartHandler::setItemFree` tidak mengeset `diskon_source = 'is_free'`. | Samakan `applyDiskon()` dengan [`proses/getDataSales.php`](./proses/getDataSales.php) agar mengisi `diskon_source` per baris dan mengembalikan blok `loyalty` + `voucher_reason`. |
| **Summary Cart** | `CartHandler::getSummary` & `CartService.getCartSummary` hanya menerima `number, store_id, device_token` dan mengabaikan `member_id`, `voucher`, `retur_source`, `redeem_points`. | Kirim parameter konteks cart ke `getSummary`, evaluasi `evaluateCartLoyaltyEligibility` + `resolveLoyaltyPointsForCart`, hitung DPP/Pajak dari `nettoAfterRedeem`, dan kembalikan field `redeem_points`, `redeem_discount`, serta objek `loyalty`. |
| **Endpoint Status Loyalty** | Belum ada action khusus untuk membuka modal/sheet Redeem di mobile. | Tambahkan `action: getMemberLoyaltyStatus` di [`api/penjualan.php`](./api/penjualan.php) -> `CartHandler.php`. |
| **Checkout (`prosesBayar`)** | `CheckoutHandler::prosesBayar` belum menerima `redeem_points`, belum lock `dim_bp` + lazy expiry + FIFO deduction + earn lot, belum memanggil `reverseLoyaltyOnReturInTx`, dan tidak menulis `point_earned`, `point_redeemed`, `point_discount` ke `tr_invoice`. | Implementasi penuh atomik dalam DB transaction (identik dengan [`prosesPenjualan`](./proses/getDataSales.php)) termasuk `redeem_invalid` flag jika terjadi race condition. |
| **Alur Retur (`cekRetur` & `loadRetur`)** | **Bug eksisting:**<br>1. `OrderHandler::cekRetur` tidak mengecek `status IN ('VO','REQ VO')`, tidak mengecek `retur_source != ''`, dan menghitung retur yang sudah di-`VO`.<br>2. `CartHandler::loadRetur` baris 1083 mengalikan `$row['netto'] * $row['qty'] * -1` (double-qty bug!) dan mengabaikan proporsi `point_discount` serta tidak mengembalikan data member/loyalty invoice asal. | Samakan dengan `cekReturNumber` & `getReturItems` Web POS: kurangi proporsi `point_discount` secara prorata pada baris berbayar, tanpa dikali `qty` lagi, kembalikan `member` + `loyalty_orig`, dan auto-set member pada state Flutter. |
| **Pending Order (`simpanPending` & `retrievePending`)** | `retrievePending` tidak memulihkan `diskon_source` di `temp_invoice` dan `pending.dart` memakai `_loadItemsFromTemp` tanpa refresh status loyalty member. | Pastikan `redeemPoints` selalu di-reset ke `0` saat hold/retrieve pending; panggil `getMemberLoyaltyStatus` setelah retrieve bila ada member, dan jamin `diskon_source` terisi saat evaluasi redeem. |
| **Struk Thermal Bluetooth (`PrinterHelper`)** | `PrinterHelper.printInvoice` hanya menerima `diskon` tunggal tanpa memisahkan `diskonItem` vs `pointDiscount` serta tanpa seksi *Loyalty Point*. | Tambah parameter opsional `pointRedeemed`, `pointDiscount`, `pointEarned`, `activePoints`, `loyaltyStatusNote`, `showLoyalty` hanya di Customer Copy (`printInvoice` / `printBoth`); **biarkan `printKitchen` tetap tidak berubah**. |
| **Notifikasi Email & WA (`NotificationHandler.php`)** | **Bug eksisting:**<br>1. `kirimEmail` baris 144 memakai `$item['netto'] * $item['qty']` (padahal `netto` sudah total baris).<br>2. Baik `kirimEmail` maupun `kirimWA` belum memanggil `getInvoiceLoyaltySummary()` dan belum memisahkan `Diskon` vs `Redeem Point`. | Perbaiki subtotal menjadi `$item['netto']`, gunakan `getInvoiceLoyaltySummary($invoice)`, pisahkan `Diskon` & `Redeem Point`, dan tambahkan blok informasi Loyalty Point di Email HTML, AltBody, dan pesan WA. |
| **Daftar Invoice, Reprint & Void (`InvoiceHandler.php`)** | **Bug eksisting:**<br>1. `getInvoiceList` baris 40 & 86 menghitung `(i.gross - i.diskon - COALESCE(i.fee, 0)) AS total` (**kurang `+ COALESCE(i.ongkir, 0)`**) dan tidak mengembalikan `i.ongkir` maupun kolom `point_*`.<br>2. `getInvoiceDetail` tidak mengembalikan ringkasan loyalty untuk kebutuhan reprint thermal. | Perbaiki formula `total` di `getInvoiceList`, tambahkan `ongkir`, `point_earned`, `point_redeemed`, `point_discount`, `retur_source`, serta kembalikan `loyalty_summary` di `getInvoiceDetail`. (`voidInvoice` tetap mengirim `REQ VO`, sementara reversal loyalty dijalankan saat `approveVoid` di Web POS [`getData.php`](./getData.php)). |
| **Tutup Shift & Laporan (`ShiftHandler.php` & `LaporanHandler.php`)** | **Bug eksisting:**<br>1. `ShiftHandler::getRekapShift` memakai `SUM(gross - diskon)` (mengabaikan `+ COALESCE(ongkir, 0) - COALESCE(fee, 0)`).<br>2. `LaporanHandler::getChannelTerjual` memakai `SUM(i.gross - i.diskon)` (tanpa `+ COALESCE(i.ongkir, 0) - COALESCE(i.fee, 0)`) dan filter `i.tanggal BETWEEN ? AND ?` tanpa `DATE(i.tanggal)`. | Selaraskan `getRekapShift` dengan `getSalesShiftData()` dan selaraskan `getChannelTerjual` dengan `(i.gross - i.diskon + COALESCE(i.ongkir, 0) - COALESCE(i.fee, 0))` serta `DATE(i.tanggal)`. |

---

## 3. Flow Lengkap Input Penjualan + Loyalty Point (End-to-End)

```
┌─────────────────────────────────────────────────────────────────────────┐
│ 1. INIT POS (_loadPosData)                                              │
│    getStoreData / getOrganisasiID -> muat `loyalty_config`              │
│    Apakah `is_active == true` (m_loyalty ada & dim_divisi.is_point=1)?  │
│      ├─ Tidak -> UI loyalty tersembunyi, checkout tanpa earn/redeem     │
│      └─ Ya    -> Simpan flags (can_earn, can_redeem, rate, policies)    │
└───────────────────────────────┬─────────────────────────────────────────┘
                                ▼
┌─────────────────────────────────────────────────────────────────────────┐
│ 2. PILIH / TAMBAH / HAPUS MEMBER (widgets_header / add_member_sheet)    │
│    searchMember -> tampilkan badge "(X Poin)"                           │
│    On Select / Clear / Create Member:                                   │
│      ├─ Reset redeemPoints = 0 (bila member berubah/dihapus)            │
│      ├─ Panggil CartService.recalculate(...) [update member diskon]     │
│      └─ Panggil _refreshFromApi() [items + summary + status loyalty]    │
└───────────────────────────────┬─────────────────────────────────────────┘
                                ▼
┌─────────────────────────────────────────────────────────────────────────┐
│ 3. MUTASI KERANJANG (insert / package / qty / hapus / voucher /         │
│    channel / setItemFree)                                               │
│    Server jalankan applyDiskon():                                       │
│      ├─ Tentukan pemenang diskon item: promo vs member vs voucher       │
│      ├─ Simpan `diskon_source` (`normal`|`promo`|`member`|`voucher`|    │
│      │  `is_free`) ke `temp_invoice`                                    │
│    Flutter panggil _refreshFromApi() -> getSummary(redeem_points=...):  │
│      ├─ Server panggil evaluateCartLoyaltyEligibility +                 │
│      │  resolveLoyaltyPointsForCart(..., strict=false)                  │
│      ├─ Hitung ulang `redeem_points` (auto-cap/reset jika cart berubah) │
│      ├─ Hitung `nettoAfterRedeem = max(0, subtotal - redeem_discount)`  │
│      ├─ Hitung `dpp` & `tax` dari `nettoAfterRedeem`                    │
│      └─ Kembalikan `loyalty` (member_points, max_redeem_points,         │
│         can_redeem, redeem_block_reason, points_earned, adjusted, dst)  │
└───────────────────────────────┬─────────────────────────────────────────┘
                                ▼
┌─────────────────────────────────────────────────────────────────────────┐
│ 4. REDEEM POINT DI KASIR (BottomSheet / Dialog Redeem Poin)             │
│    Syarat UI tombol aktif: `is_active && can_redeem && memberID != null │
│    && returSource == '' && max_redeem_points > 0`                       │
│    Tap tombol "Redeem Poin" / badge edit:                               │
│      ├─ Panggil `getMemberLoyaltyStatus` -> validasi real-time &        │
│      │  ambil `member_points`, `redeem_value_per_point`,                │
│      │  `max_redeem_points`, `max_redeem_nominal`, `redeem_policy_note` │
│      ├─ Kasir input jumlah poin (atau tap tombol "Maks")                │
│      ├─ Preview nominal potongan = poin * rate (real-time di UI)        │
│      └─ Tap "Terapkan" -> set `state.redeemPoints = pts` ->             │
│         panggil `_refreshFromApi()` (update Summary + Nominal Non-Cash) │
└───────────────────────────────┬─────────────────────────────────────────┘
                                ▼
┌─────────────────────────────────────────────────────────────────────────┐
│ 5. CHECKOUT / BAYAR (CheckoutHandler::prosesBayar)                      │
│    Flutter kirim `redeem_points: state.redeemPoints` + `ongkir`         │
│    Di dalam DB Transaction:                                             │
│      ├─ Jika `retur_source != ''`:                                      │
│      │    • Lock invoice asal `FOR UPDATE`, validasi bukan VO/REQ VO/    │
│      │      retur/sudah diretur                                         │
│      │    • Paksa `voucher = ''`, `redeem_points = 0`, `ongkir = 0`     │
│      ├─ Jika transaksi normal & `is_active`:                            │
│      │    • Lock `dim_bp FOR UPDATE`                                    │
│      │    • `expireMemberLoyaltyPointsInTx()` (lazy expiration atomik)  │
│      │    • `getMemberActiveLoyaltyLots(..., $forUpdate=true)`          │
│      │    • `resolveLoyaltyPointsForCart(..., $strict=true)`            │
│      │      (gagal -> rollback & kirim `redeem_invalid: true`)          │
│      ├─ Simpan `tr_invoice` (`diskon = diskonItem + pointDiscount`,     │
│      │  `point_earned`, `point_redeemed`, `point_discount`, `ongkir`)   │
│      ├─ Simpan `tr_payment` (`totalbayar = max(0, gross-diskon+ongkir)`)│
│      ├─ Eksekusi mutasi `tr_loyalty`:                                 │
│      │    • Jika retur: `reverseLoyaltyOnReturInTx(...)`                │
│      │    • Jika normal & redeem > 0: potong lot FIFO (`REDEEM`)        │
│      │    • Jika normal & earn > 0: insert lot `EARN` (+ extend jika    │
│      │      `activity_based` & `extend_expiry_on_earn=1`)               │
│      │    • `syncMemberLoyaltyBalanceInTx($bpID, $organisasiID)`         │
│      └─ Commit -> kembalikan `loyalty` payload ke Flutter               │
└───────────────────────────────┬─────────────────────────────────────────┘
                                ▼
┌─────────────────────────────────────────────────────────────────────────┐
│ 6. PASCA BAYAR (Dialog Sukses, Thermal Print, Share, Email & WA)        │
│    • Dialog Sukses: tampilkan chip Redeem (-X Poin), Earn (+Y Poin),    │
│      Saldo Akhir (Z Poin), atau ringkasan reversal jika mode Retur      │
│    • Thermal Customer Copy (langsung & reprint):                        │
│        Gross / Diskon Item / Redeem Point (-X Poin) / Voucher / Ongkir  │
│        TOTAL / Bayar / Kembali / DPP-Pajak / [LOYALTY POINT section]    │
│    • Thermal Kitchen Copy: TIDAK DIUBAH                                 │
│    • WA & Email Invoice (server): gunakan `getInvoiceLoyaltySummary()`  │
└─────────────────────────────────────────────────────────────────────────┘
```

---

## 4. Aturan Perhitungan yang Harus Dijaga Konsisten

1. **Kelayakan Item untuk Redeem (3 Checkbox Kebijakan di `m_loyalty`)**:
   - Item gratis (`is_free = 1` / `diskon_source = 'is_free'`) dan item retur (`qty <= 0`) **tidak pernah** masuk `eligible_redeem_subtotal` dan **tidak** menghasilkan poin earn.
   - Jika `allow_redeem_with_member_disc == 0` dan keranjang memiliki diskon grup member (`diskon_source = 'member'` atau `diskon_grupbp > 0` yang aktif), maka redeem **diblokir seluruhnya**.
   - Jika `allow_redeem_with_voucher == 0` dan transaksi menggunakan voucher (`kodeVoucher != ''`), maka redeem **diblokir seluruhnya**.
   - Jika `allow_redeem_with_promo == 0`, maka baris dengan `diskon_source = 'promo'` **dikecualikan** dari `eligible_redeem_subtotal` (item non-promo di keranjang yang sama tetap eligible!). Jika semua item di keranjang promo, maka `eligible_redeem_subtotal = 0` dan redeem diblokir.
2. **Batas Maksimal Poin Redeem**:
   - `maxPointsBySubtotal = floor(eligible_redeem_subtotal / redeem_value_per_point)`
   - `max_redeem_points = min(member_active_points, maxPointsBySubtotal)`
   - Nominal diskon redeem = `redeem_points * redeem_value_per_point` (selalu `<= eligible_redeem_subtotal`).
3. **Basis Perolehan Poin (Earn)**:
   - Basis earn adalah **uang bersih yang dibayar untuk barang setelah diskon item dan setelah potongan redeem poin, TIDAK termasuk ongkir**:
     `eligible_earn_nominal = max(0, paid_subtotal - redeem_discount)`
   - `points_earned = floor(eligible_earn_nominal / earn_nominal_per_point)` (saat `can_earn = true`, non-retur, member terpilih).
4. **DPP & Pajak (`PPN`)**:
   - Di Web POS (`proses/getDataSales.php` `summary` dan `prosesPenjualan`), DPP & Pajak dihitung dari nilai barang **setelah `redeem_discount`** dan **sebelum `ongkir`**:
     `nettoAfterRedeem = max(0, subtotalItem - redeem_discount)`
     `dpp = round(nettoAfterRedeem / taxRate)`, `tax = round(nettoAfterRedeem - (nettoAfterRedeem / taxRate))`.
   - Catatan `getSummary`: di `CartHandler.php` saat ini query SQL melakukan `ROUND(SUM(subtotal / ?))`. Agar konsisten ketika ada `redeem_discount`, hitung `dpp` dan `tax` di PHP dari `$nettoAfterRedeem = ($subtotalVal >= 0) ? max(0.0, $subtotalVal - $redeemDiscount) : $subtotalVal` (sama persis dengan `proses/getDataSales.php` baris 268–272).
5. **Mode Retur**:
   - Retur **tidak** boleh memakai voucher, ongkir, ataupun redeem poin (`redeem_points = 0`, `ongkir = 0`).
   - Saat memuat item retur (`loadRetur`), `subtotal` baris retur harus mengambil porsi neto setelah `point_discount` invoice asal, dan **tidak** dikalikan `qty` lagi (`tr_invoicedetil.netto` sudah nilai total baris).
   - Saat checkout retur disimpan, `reverseLoyaltyOnReturInTx()` otomatis mengembalikan poin redeem secara prorata dan menarik kembali poin earn invoice asal.

---

## 5. Rencana Aksi Perubahan Backend `/api/` (`d:\laragon\www\pos\api\`)

> Semua file berikut **tidak diubah sekarang**, dan dikerjakan nanti saat implementasi proyek `mobile_pos` + `/api/`.

### A. [`api/functions_sales.php`](./api/functions_sales.php)
- [ ] **Perbarui `applyDiskon($number, $divisiID, $bpID, $kodeVoucher, $organisasiID, $deviceToken = '')`** agar identik dengan implementasi Web POS di [`proses/getDataSales.php`](./proses/getDataSales.php#L2945-L3219):
  - Ambil `COALESCE(is_free, 0) AS is_free` di `SELECT temp_invoice`.
  - Pisahkan item `is_free == 1` -> paksa `UPDATE temp_invoice SET diskon_source = 'is_free' WHERE id = ?`.
  - Abaikan baris retur (`(int)$row['qty'] <= 0`) agar subtotal retur tidak tertimpa.
  - Gunakan `validateVoucherForCart($kodeVoucher, $organisasiID, $divisiID, (float)$grossTotal, true)` dari [`config/function.php`](./config/function.php) untuk mendapatkan `voucher_valid` & `voucher_reason`.
  - Simpan kolom **`diskon_source`** (`'normal'`, `'promo'`, `'member'`, `'voucher'`) pada query `UPDATE temp_invoice SET diskon_persen = ?, diskon_nominal = ?, subtotal = ?, diskon_source = ? WHERE id = ?`.
  - Di akhir `applyDiskon`, panggil `evaluateCartLoyaltyEligibility($number, $deviceToken, $organisasiID, $divisiID, $bpID, $kodeVoucher)` dan kembalikan `['voucher_valid' => !$voucherDilepas, 'voucher_reason' => $voucherReason, 'loyalty' => $loyaltyEligibility]`.

### B. [`api/penjualan.php`](./api/penjualan.php)
- [ ] Tambahkan routing action baru pada `$handlerMap`:
  - `'getMemberLoyaltyStatus' => 'penjualan/CartHandler.php'`
  - (Opsional jika dibutuhkan layar pelanggan/laporan mobile) `'getMemberLoyaltyHistory' => 'penjualan/MemberHandler.php'` dan `'getLoyaltyReport' => 'penjualan/LaporanHandler.php'`.

### C. [`api/penjualan/MasterHandler.php`](./api/penjualan/MasterHandler.php)
- [ ] **`case 'searchMember'`**:
  - Terima opsional `store_id` (`$_POST['store_id'] ?? 0`).
  - Samakan query dengan Web POS [`searchMember`](./proses/getDataSales.php#L105-L151): join `dim_grupbp g` (`(g.kategori_bp_id = 1 OR LOWER(TRIM(g.nama)) IN ('customer', 'member'))`) agar tidak terikat hardcode `dim_grupbp_id = 2`, serta cari juga berdasarkan `b.kode`.
  - Hitung `active_point` dari lot `tr_loyalty` non-expired (`CASE WHEN l.tipe='EARN' AND l.point_sisa > 0 AND (l.expired_at IS NULL OR l.expired_at >= NOW()) THEN l.point_sisa ELSE 0 END`).
  - Kembalikan field tambahan per item member: `point` (int), `loyalty_active` (bool) — sambil **tetap mempertahankan** key lama (`dim_bp_id`, `nama`, `telp`, `email`) demi kompatibilitas APK lama.
- [ ] **`case 'getStoreData'`** (dan opsional `getOrganisasiID`):
  - Panggil `getLoyaltyConfig($organisasiID, $storeID)` dan tambahkan key:
    - `is_point` (int `0/1`)
    - `loyalty_config` (`is_active`, `can_earn`, `can_redeem`, `redeem_enabled_in_setting`, `earn_nominal_per_point`, `redeem_value_per_point`, `allow_redeem_with_promo`, `allow_redeem_with_voucher`, `allow_redeem_with_member_disc`, `expiry_mode`, `expiry_months`).
    - Pastikan query `dim_divisi` pada `getStoreData` sudah mengambil `d.dim_organisasi_id` & `d.is_point`.

### D. [`api/penjualan/MemberHandler.php`](./api/penjualan/MemberHandler.php)
- [ ] **`case 'cekHPMember'` & `case 'insertMember'`**:
  - Samakan pengecekan grup customer/member seperti Web POS (cek organisasi & grup kategori customer bila organisasi punya grup khusus, fallback ke grup default `dim_grupbp_id = 2` atau grup pertama kategori customer).
  - Pada `insertMember`, kembalikan `point: 0` (dan jika `store_id` dikirim, kembalikan `loyalty_active` agar client bisa langsung sinkron).
- [ ] *(Opsional Fase Laporan/Audit Member Mobile)* Tambahkan **`case 'getMemberLoyaltyHistory'`**:
  - Panggil `getMemberLoyaltyLedger($bpID, $organisasiID, $tipe, 100)` dan `getMemberActiveLoyaltyLotsDetail($bpID, $organisasiID)` dari [`config/function.php`](./config/function.php).

### E. [`api/penjualan/CartHandler.php`](./api/penjualan/CartHandler.php)
- [ ] **`case 'getMemberLoyaltyStatus'`** *(action baru)*:
  - Parameter `POST`: `number`, `store_id`, `organisasi_id`, `member_id`, `voucher`, `retur_source`, `redeem_points`, `device_token`.
  - Panggil `evaluateCartLoyaltyEligibility(...)` dan `resolveLoyaltyPointsForCart($eligibility, $requestedPts, false)`.
  - Response: `{ success: true, loyalty: array_merge($eligibility, $resolved) }`.
- [ ] **`case 'getSummary'`**:
  - Terima parameter tambahan (opsional dengan default aman untuk APK lama): `organisasi_id`, `member_id`, `voucher`, `retur_source`, `redeem_points`.
  - Resolve `organisasi_id` dari `dim_divisi` bila client lama tidak mengirimnya.
  - Hitung `$grossVal`, `$diskonItemVal`, `$subtotalVal` dari `temp_invoice`.
  - Jalankan `evaluateCartLoyaltyEligibility(...)` & `resolveLoyaltyPointsForCart($eligibility, $requestedPts, false)`.
  - Hitung `$nettoAfterRedeem = ($subtotalVal >= 0) ? max(0.0, $subtotalVal - $redeemDiscount) : $subtotalVal;`, lalu hitung `$dppVal` dan `$taxVal` dari `$nettoAfterRedeem` + `getTaxSetting($divisiID)`.
  - Kembalikan response JSON **tetap mempertahankan tipe numerik float** yang dipakai Flutter (`gross`, `diskon` [diskon item], `total` [`$nettoAfterRedeem`], `dpp`, `tax`), ditambah field baru:
    - `redeem_points` (int)
    - `redeem_discount` (float)
    - `loyalty` (object gabungan `$eligibility` + `$loyaltyResolved`)
- [ ] **`case 'setItemFree'` & `case 'insertItemNewRow'`**:
  - Pastikan item gratis (`is_free = 1`) mengeset `diskon_source = 'is_free'`, dan saat dibatalkan (`is_free = 0`) mengeset `diskon_source = 'normal'` lalu memanggil `applyDiskon(...)` agar diskon promo/member/voucher item kembali aktif.
  - Pada semua mutasi (`insertItem`, `insertPackage`, `editPackage`, `insertItemNewRow`, `deleteItem`, `updateQty`, `cekVoucher`, `recalculate`, `recalculateChannel`), teruskan field `voucher_reason` & `loyalty` dari hasil `applyDiskon()` dalam response JSON.
- [ ] **`case 'loadRetur'`** *(perbaikan bug + loyalty)*:
  - Ambil header invoice asal (`tr_invoice_id, dim_bp_id, status, retur_source, point_earned, point_redeemed, point_discount`). Tolak jika `VO`, `REQ VO`, atau `!empty(retur_source)`.
  - Hitung `$totalPaidNetto` dari detail non-free, alokasikan potongan `point_discount` asal secara prorata ke tiap baris berbayar (`$nettoSetelahPoint = max(0.0, $rowNetto - $ptShare)`), lalu set `$subtotalNegatif = ($isFree === 1) ? 0.0 : (-1 * $nettoSetelahPoint)` — **jangan** dikalikan `$row['qty']`.
  - Isi juga kolom `packages_notes`, `is_free`, `free_reason`, dan `diskon_source` ke `temp_invoice`.
  - Kembalikan juga data member invoice asal (`member: {id, nama, telp, label, email}`) & ringkasan `loyalty_orig: {point_earned, point_redeemed, point_discount}`.
- [ ] **`case 'getItems'` & `case 'getCartItemsAsIs'`**:
  - Sertakan `t.diskon_source` pada array item (berguna bila UI ingin menandai item promo/member/voucher/normal).

### F. [`api/penjualan/OrderHandler.php`](./api/penjualan/OrderHandler.php)
- [ ] **`case 'cekRetur'`**:
  - Validasi `dim_divisi_id` & `dim_organisasi_id` (jika dikirim; tetap jaga kompatibilitas bila APK lama hanya kirim `nomor_invoice`, minimal cek `status NOT IN ('VO','REQ VO')` dan `empty($row['retur_source'])`).
  - Ubah query cek sudah pernah diretur menjadi `WHERE retur_source = ? AND dim_organisasi_id = ? AND COALESCE(status, '') <> 'VO'`.
  - Kembalikan `bp_id`, `point_earned`, `point_redeemed`, `point_discount` pada response sukses.
- [ ] **`case 'retrievePending'`**:
  - Pastikan setelah menyalin `tr_sales_orderdetil` ke `temp_invoice`, memanggil `applyDiskon(...)` **atau** mengisi `diskon_source` default (`'normal'` / `'is_free'`) sesuai aturan harga channel agar `evaluateCartLoyaltyEligibility` tetap akurat saat order pending dilanjutkan lalu diredeem poinnya. *(Catatan: hati-hati jangan menimpa harga salestipe saat `applyDiskon` — `applyDiskon` hanya memakai `temp_invoice.hpj` dan tidak mengubah `hpj`, jadi aman untuk memberi label `diskon_source`, kecuali bila pending order sengaja mempertahankan diskon lama. Bila tidak ingin mengubah diskon pending yang di-retrieve, cukup set `diskon_source = IF(is_free = 1, 'is_free', 'normal')` saat insert dari `tr_sales_orderdetil`).*

### G. [`api/penjualan/CheckoutHandler.php`](./api/penjualan/CheckoutHandler.php)
- [ ] **`case 'prosesBayar'`**:
  - Baca `$requestedPts = max(0, (int)($_POST['redeem_points'] ?? ($_POST['redeemPoints'] ?? 0)));`.
  - Jika `$returSource !== ''`: paksa `$voucher = ''`, `$requestedPts = 0`, `$ongkir = 0`.
  - Dalam `$db->begin_transaction()`:
    1. Bila `$returSource !== ''`: lock & validasi invoice asal (`FOR UPDATE`), pastikan bukan `VO`/`REQ VO`/retur/sudah diretur; bila `$bpID` kosong tapi invoice asal punya `dim_bp_id`, set `$bpID = (int)$origInvoice['dim_bp_id']`.
    2. Bila `$isLoyaltyActive && $returSource === ''`:
       - Jika `!empty($bpID)`: lock `dim_bp FOR UPDATE`, panggil `expireMemberLoyaltyPointsInTx($bpID, $organisasiID, $userID)`, lalu ambil lot aktif via `getMemberActiveLoyaltyLots($bpID, $organisasiID, true)` dan jumlahkan `$lockedMemberPoints`.
       - Evaluasi & validasi keras: `evaluateCartLoyaltyEligibility(..., $lockedMemberPoints)` + `resolveLoyaltyPointsForCart($eligibility, $requestedPts, true)`. Jika `!$resolvedLoyalty['valid']`, set `$redeemValidationFailed = true` dan `throw new Exception($resolvedLoyalty['reason'])`.
    3. Gabungkan diskon: `$diskon = round($diskonItem + $pointDiscount, 2);`
       Hitung total: `$total = ($gross - $diskonItem >= 0 && $returSource === '') ? max(0.0, round($gross - $diskon + $ongkir, 2)) : round($gross - $diskon + $ongkir, 2);`
       Validasi nominal bayar cash (`>= $total`, `$kembalian = round($nominalBayar - $total, 2)`) serta paksa non-cash `$nominalBayar = $total; $kembalian = 0;`.
    4. Simpan ke `tr_invoice` menyertakan kolom `point_earned, point_redeemed, point_discount`.
    5. Simpan `tr_payment` (`sumber_id = $invoiceID` seperti Web POS, `totalbayar = $total`).
    6. Eksekusi mutasi `tr_loyalty` atomik (sama persis dengan Web POS [`prosesPenjualan`](./proses/getDataSales.php#L1030-L1150)):
       - Mode retur: `reverseLoyaltyOnReturInTx(...)`
       - Mode normal + `$pointRedeemed > 0`: potong lot FIFO (`UPDATE tr_loyalty SET point_sisa = point_sisa - ?` + `INSERT ... tipe='REDEEM'`)
       - Mode normal + `$pointEarned > 0`: `computeLoyaltyExpiredAt` + opsional `extendMemberActiveLotsExpiryInTx` + `INSERT ... tipe='EARN'`
       - Sinkronisasi `syncMemberLoyaltyBalanceInTx($bpID, $organisasiID)`
    7. Saat commit sukses, tambahkan payload `'loyalty'` (`is_active`, `is_retur`, `point_earned`, `point_redeemed`, `point_discount`, `active_points` — atau field hasil `reverseLoyaltyOnReturInTx` bila retur) ke response JSON.
    8. Pada blok `catch`, tambahkan `'redeem_invalid' => $redeemValidationFailed`.

### H. [`api/penjualan/NotificationHandler.php`](./api/penjualan/NotificationHandler.php)
- [ ] **`case 'kirimWA'`**:
  - Query header `tr_invoice` untuk `$number` (`SELECT * FROM tr_invoice WHERE kode = ? AND dim_divisi_id = ? AND dim_organisasi_id = ? LIMIT 1`) dan panggil `$loyaltySummary = getInvoiceLoyaltySummary($invRow)`.
  - Jika `!empty($loyaltySummary['show_loyalty'])`, tambahkan baris ringkasan loyalty ke `$pesan` WA (*Point Dipakai*, *Point Didapat*, *Sisa Saldo Point*, atau info *Retur*).
- [ ] **`case 'kirimEmail'`**:
  - Perbaiki bug subtotal baris item (line 144): ubah `number_format($item['netto'] * $item['qty'])` menjadi **`number_format($item['netto'])`** karena `tr_invoicedetil.netto` sudah total baris.
  - Panggil `$loyaltySummary = getInvoiceLoyaltySummary($invoice)`.
  - Gunakan `$loyaltySummary['diskon_item']` untuk baris `Diskon` dan tambahkan `$redeemRow` (`Redeem Point (-X Poin) : - Rp ...`) jika `point_discount > 0`.
  - Tambahkan `$loyaltyEmailBlock` dan `$loyaltyAltText` (identik dengan [`proses/getDataSales.php`](./proses/getDataSales.php#L1750-L1905)).

### I. [`api/penjualan/InvoiceHandler.php`](./api/penjualan/InvoiceHandler.php)
- [ ] **`case 'getInvoiceList'`**:
  - Perbaiki rumus total pada kedua cabang query (pencarian & rentang tanggal):
    `(i.gross - i.diskon + COALESCE(i.ongkir, 0) - COALESCE(i.fee, 0)) AS total`
  - Tambahkan kolom select: `COALESCE(i.ongkir, 0) AS ongkir`, `COALESCE(i.point_earned, 0) AS point_earned`, `COALESCE(i.point_redeemed, 0) AS point_redeemed`, `COALESCE(i.point_discount, 0) AS point_discount`, `COALESCE(i.retur_source, '') AS retur_source`, dan kirim ke output JSON setiap item invoice.
- [ ] **`case 'getInvoiceDetail'`**:
  - Ambil field lengkap header `SELECT tr_invoice_id, dim_organisasi_id, dim_divisi_id, dim_bp_id, keterangan, created_date, status, ongkir, gross, diskon, point_earned, point_redeemed, point_discount, retur_source FROM tr_invoice WHERE tr_invoice_id = ?`.
  - Panggil `$loyaltySummary = getInvoiceLoyaltySummary($headerRow)`.
  - Kembalikan `ongkir` & `loyalty_summary` di JSON response `getInvoiceDetail` supaya reprint di Flutter bisa menampilkan rincian `Diskon Item`, `Redeem Point`, `Point Didapat`, dan `Sisa Saldo`.

### J. [`api/penjualan/ShiftHandler.php`](./api/penjualan/ShiftHandler.php) & [`api/penjualan/LaporanHandler.php`](./api/penjualan/LaporanHandler.php)
- [ ] **`ShiftHandler.php::getRekapShift`**:
  - Ganti query manual `COALESCE(SUM(gross - diskon), 0)` dengan memanggil helper `getSalesShiftData($userID, $storeID, $organisasiID, $openShift)` (atau pastikan formula identik: `COALESCE(SUM(gross - diskon + COALESCE(ongkir, 0) - COALESCE(fee, 0)), 0)` untuk `dim_tipetrans_id = 23` dan `COALESCE(status, '') <> 'VO'`). Pastikan sesuai `tr_payment.totalbayar`.
- [ ] **`LaporanHandler.php::getChannelTerjual`**:
  - Ubah `SUM(i.gross - i.diskon)` menjadi `SUM(i.gross - i.diskon + COALESCE(i.ongkir, 0) - COALESCE(i.fee, 0)) AS total_nominal`.
  - Ubah filter tanggal `i.tanggal BETWEEN ? AND ?` menjadi `DATE(i.tanggal) BETWEEN ? AND ?` agar konsisten dengan `getItemTerjual` & `getLaporanPembayaran`.
- [ ] *(Opsional Fase Laporan Mobile)* Tambahkan **`case 'getLoyaltyReport'`** di [`LaporanHandler.php`](./api/penjualan/LaporanHandler.php) apabila menu **Laporan** di mobile app ingin menampilkan tab *Loyalty Point* (mutasi ledger & rekap member).

---

## 6. Rencana Aksi Perubahan Flutter (`D:\projects\mobile_pos`)

### A. Model & State Management
1. **`lib/providers/penjualan_provider.dart`**
   - Tambahkan field di `PenjualanState` & `copyWith()`:
     - Konfigurasi store loyalty: `bool loyaltyActive`, `bool loyaltyCanEarn`, `bool loyaltyCanRedeem`, `double loyaltyEarnNominal`, `double loyaltyRedeemValue`
     - Status & input loyalty berjalan: `int redeemPoints`, `double redeemDiscount`, `int memberPoints`, `int maxRedeemPoints`, `double maxRedeemNominal`, `int estimatedEarnPoints`, `bool canRedeemNow`, `String loyaltyBlockReason`, `String loyaltyPolicyNote`
   - Tambahkan method helper di `PenjualanNotifier`:
     - `setLoyaltyConfig(...)`
     - `setRedeemPoints(int points)`
     - `updateLoyaltyStatus(Map<String, dynamic> loyaltyJson)` (sekaligus sinkron `redeemPoints` & `redeemDiscount` dari response server)
     - Pastikan `setMember(...)` me-reset `redeemPoints: 0, redeemDiscount: 0` saat member berganti/dihapus, dan `reset()` mengosongkan state loyalty transaksi (kecuali `loyaltyConfig` store aktif, atau muat ulang pada `_resetTransaksi`).

2. **`lib/models/cart_item.dart`** *(opsional untuk badge UI item)*
   - Tambahkan `final String diskonSource;` (`json['diskon_source']?.toString() ?? 'normal'`) untuk penanda visual item `promo` / `member` / `voucher` / `is_free`.

### B. Layer Services
1. **`lib/services/store_service.dart` (`getStoreData`)**
   - Baca field `is_point` dan `loyalty_config` dari response `getStoreData`.
2. **`lib/services/pos_data_service.dart` (`searchMember`)**
   - Tambahkan parameter opsional `int storeId = 0` dan teruskan `'store_id': storeId` ke API `searchMember` agar daftar member menampilkan saldo aktif sesuai status `is_point` store.
3. **`lib/services/cart_service.dart`**
   - Tambahkan method **`getMemberLoyaltyStatus(...)`** yang memanggil `action: 'getMemberLoyaltyStatus'`.
   - Perbarui **`getCartSummary(...)`**: tambah parameter `int organisasiId = 0`, `int memberId = 0`, `String voucher = ''`, `String returSource = ''`, `int redeemPoints = 0` dan kirim ke `action: 'getSummary'`.
   - Perbarui **`checkReturn(...)`**: terima/teruskan `storeId` dan `organisasiId` jika diperlukan, lalu ekspos `bp_id` & `point_*` dari response.
4. **`lib/services/order_service.dart`**
   - Perbarui **`checkoutOrder(...)`**: tambah parameter `int redeemPoints = 0` dan kirim `'redeem_points': redeemPoints` di payload `action: 'prosesBayar'`.
   - Perbarui **`getInvoiceDetail(int invoiceId)`**: parse & kembalikan `'loyalty_summary'` dari response API untuk reprint thermal.

### C. Alur Layar Input Penjualan (`lib/screens/penjualan/`)
1. **`penjualan_screen.dart`**
   - Simpan state helper / controller terkait modal redeem jika perlu, dan pastikan `_runCartMutation` membungkus operasi redeem/member sama aman dengan operasi cart lainnya (menonaktifkan tombol Bayar/Pending sementara sinkronisasi berjalan).
2. **`data.dart` (`_loadPosData`)**
   - Setelah `StoreService.getStoreData(storeID)` selesai, panggil `ref.read(penjualanProvider.notifier).setLoyaltyConfig(...)` dari `storeData['loyalty_config']`.
   - Di `_resetTransaksi()` (`payment.dart`), reset input redeem poin ke `0` namun pertahankan konfigurasi loyalty store aktif.
3. **`products.dart` (`_refreshFromApi`)**
   - Teruskan `organisasiId: state.organisasiID`, `memberId: state.memberID ?? 0`, `voucher: _activeVoucher`, `returSource: state.returSource`, `redeemPoints: state.redeemPoints` ke `CartService.getCartSummary(...)`.
   - Simpan `hadRedeemBefore = state.redeemPoints`.
   - Update `summary` (`gross`, `diskon`, `total`, `dpp`, `pajak`) AND update `loyalty` via `notifier.updateLoyaltyStatus(summary['loyalty'])`.
   - Jika `hadRedeemBefore > 0` dan server me-reset (`!can_redeem`) atau menyesuaikan jumlah redeem (`loyalty['adjusted'] == true`), tampilkan `_showInfoToast(...)` dengan alasan dari `redeem_block_reason` / `reason` — sama seperti `renderLoyaltyUI()` di Web POS [`InputSales.js`](./dist/js/InputSales.js#L128-L178).
4. **`widgets_header.dart` (Full & Compact Header)**
   - Saat hasil `searchMember` ditampilkan di bottom sheet: jika `m['loyalty_active'] == true` / store loyalty aktif, tampilkan badge `X Poin` di `ListTile`.
   - **Perbaikan penting pada `onTap` pilih member DAN `prefixIcon` hapus member**:
     - Setelah memanggil `setMember(...)` (atau clear member), bila cart tidak kosong **atau** loyalty aktif, bungkus dalam `_runCartMutation`:
       1. Panggil `CartService.recalculate(...)` (agar diskon grup member pada item langsung dihitung dan `diskon_source` ter-update!).
       2. Panggil `_refreshFromApi()` (agar summary + saldo loyalty member + estimasi earn tampil seketika).
       3. Cek `_syncVoucherAfterMutation` bila pemakaian diskon member mengalahkan voucher.
   - Di bawah field Member (hanya tampil bila `state.loyaltyActive && state.memberID != null && state.returSource.isEmpty`):
     - Tampilkan **Loyalty Bar** kompak: badge `Saldo: X Poin`, badge `Estimasi: +Y Poin` (jika `canEarn && items.isNotEmpty`), chip status policy/block reason bila ada, serta tombol/chip `Redeem: -N Poin (Rp ...)` + aksi `Edit`/`Hapus` atau tombol `Redeem Poin`.
5. **`widgets_aksi.dart`**
   - Tambahkan tile **`Redeem Poin`** pada `_showAksiSheet` (aktif jika `state.loyaltyActive && state.loyaltyCanRedeem`), dengan sub-label `"-N Poin"` jika sedang aktif dan badge count pada tombol `Aksi`.
   - Tambahkan modal/bottom-sheet **Redeem Loyalty Point** (`_showRedeemPointDialog()`):
     - Sebelum membuka modal, panggil `CartService.getMemberLoyaltyStatus(...)` (validasi cart kosong/retur/member belum dipilih/blocked policy persis seperti `openRedeemPointModal()` di [`InputSales.js`](./dist/js/InputSales.js#L888-L952)).
     - Tampilkan: `Saldo Aktif`, `Nilai Tukar (1 Poin = Rp ...)`, `Maks. Transaksi Ini`, banner `redeem_policy_note` (jika ada), input angka poin + tombol **`Maks`**, preview real-time `Potongan Diskon: Rp ...`, serta tombol `Hapus Redeem` dan `Terapkan`.
     - Saat `Terapkan` ditekan: validasi `0 <= pts <= maxPoints` -> `notifier.setRedeemPoints(pts)` -> `_runCartMutation(() => _refreshFromApi())`.
6. **`widgets_summary.dart`**
   - Saat `!compact`:
     - Baris `Diskon` tetap menampilkan diskon item (`state.diskon`).
     - Bila `state.loyaltyActive && state.redeemPoints > 0`: tampilkan baris **`Redeem Point (-N Poin)`** = `- Rp ...` berwarna merah/ungu sebelum garis DPP/Pajak.
     - Bila `state.loyaltyActive && state.loyaltyCanEarn && state.memberID != null && state.returSource.isEmpty && state.items.isNotEmpty`: tampilkan badge/baris **`Estimasi Point Didapat`** = `+N Poin`.
   - Saat `compact` (landscape / HP kecil):
     - Tampilkan ringkasan singkat bila `state.redeemDiscount > 0` (`Redeem: -Rp ...`) agar kasir tetap sadar ada potongan poin selain total akhir.
   - Pastikan perhitungan `grandTotal = state.total + _ongkir` otomatis terhubung ke sinkronisasi nominal Non-Cash (karena `state.total` dari `getSummary` sudah dikurangi `redeemDiscount`).
7. **`cart.dart` (`_prosesRetur`)**
   - Dari response `loadReturn`: jika `loadRes['member']` ada dan memiliki `id > 0`, auto-isi `_memberController.text` dan `ref.read(penjualanProvider.notifier).setMember(...)`.
   - Reset `redeemPoints = 0` dan `_ongkir = 0`.
   - Baca `loyalty_orig = loadRes['loyalty_orig']`; jika `point_earned > 0 || point_redeemed > 0`, tampilkan keterangan pada info toast retur (tarik earn / kembalikan redeem akan otomatis diproses saat bayar).
8. **`pending.dart` (`_retrievePending` & `_doSimpanPending`)**
   - Saat hold pending atau retrieve pending: pastikan `redeemPoints` di-reset ke `0` agar tidak terbawa antar transaksi.
   - Setelah `_loadItemsFromTemp(restoredNumber)` pada retrieve pending bila order memiliki member dan loyalty store aktif, panggil `CartService.getMemberLoyaltyStatus(...)` lalu `notifier.updateLoyaltyStatus(...)` supaya badge saldo & estimasi earn langsung muncul di header.
9. **`payment.dart` (`_prosesBayar`, `_shareInvoice`, `_handlePrint`, `_showPrintSheet`)**
   - Di `_prosesBayar`:
     - Kirim `redeemPoints: state.redeemPoints` ke `OrderService.checkoutOrder(...)`.
     - Jika gagal dengan `res['redeem_invalid'] == true`: reset `redeemPoints = 0` + panggil `_refreshFromApi()` sebelum menampilkan alert error (sama dengan [`InputSales.js`](./dist/js/InputSales.js#L1448-L1455)).
     - Baca `final loyaltyInfo = res['loyalty'] as Map<String, dynamic>?;` dari response sukses!
     - Di **Dialog Konfirmasi Pembayaran** (sebelum eksekusi): tampilkan baris `Redeem Point (-N Poin)` bila `state.redeemPoints > 0`.
     - Di **Dialog Sukses Pembayaran**: tampilkan badge ringkas Loyalty Point (mode normal: `Redeem`, `Dapat`, `Saldo Akhir`; mode retur: `Tarik Earn`, `Kembali Redeem`, `Redeem Expired`, `Saldo Akhir`).
     - Tangkap data loyalty transaksi saat checkout (`Map<String, dynamic>? loyaltySnapshot`) **sebelum** `_resetTransaksi()` dijalankan agar tidak hilang saat user memilih `Print`, `Print (Customer + Kitchen)`, atau `Share` (mirip penanganan `keteranganTrx`!).
   - Di `_shareInvoice`:
     - Jika ada data loyalty aktif, tambahkan ringkasan singkat (Dipakai / Didapat / Sisa Saldo) di bawah total sebelum link `InvoiceLanding.php` (halaman `InvoiceLanding.php` di web juga sudah otomatis menampilkan loyalty box).

### D. Pencetakan Struk Thermal & Daftar Invoice (`printer_helper.dart` & `invoice_list_screen.dart`)
1. **`lib/utils/printer_helper.dart`**
   - Tambahkan parameter opsional di **`printInvoice(...)`** & **`printBoth(...)`** (teruskan ke `printInvoice`, **TIDAK** ke `printKitchen`):
     - `bool showLoyalty = false`
     - `int pointRedeemed = 0`
     - `double pointDiscount = 0`
     - `int pointEarned = 0`
     - `int activePoints = 0`
     - `String? loyaltyStatusNote`
   - Pada bagian **SUMMARY** di `printInvoice`:
     - Hitung `final double diskonItem = (diskon - pointDiscount) > 0 ? (diskon - pointDiscount) : 0;`
     - Cetak baris `Diskon` sebesar `diskonItem` (jika `diskonItem > 0`).
     - Cetak baris `Redeem Poin (-${pointRedeemed}pt)` sebesar `- pointDiscount` (jika `pointDiscount > 0`).
   - Setelah blok DPP/Pajak (atau sebelum `invoiceNote` footer) pada `printInvoice`, jika `showLoyalty == true`:
     - Cetak pembatas `hr()`, header `LOYALTY POINT` (bold), lalu baris key-value sesuai lebar kolom `paper`:
       - Jika `pointRedeemed > 0`: `Point Dipakai` -> `-${_formatNumber(pointRedeemed)} Poin` (dan/atau `Rp ${_formatNumber(pointDiscount)}`)
       - `Point Didapat` -> `+${_formatNumber(pointEarned)} Poin`
       - `Sisa Saldo` -> `${_formatNumber(activePoints)} Poin`
       - Jika `loyaltyStatusNote` tidak kosong -> cetak catatan status.
   - **Penting:** Biarkan `printKitchen()` **tidak disentuh**.
2. **`lib/screens/invoice_list_screen.dart`**
   - Pada `_doPrint`: ambil `loyaltySummary = fetchResult['loyalty_summary']` (dari `getInvoiceDetail`) dan teruskan ke `PrinterHelper.printInvoice(...)` (khusus `if (printCustomer)`), sehingga reprint struk mencetak `Diskon Item`, `Redeem Point`, serta seksi `LOYALTY POINT` identik dengan print langsung saat checkout.
   - Pada UI kartu/detail list invoice di `invoice_list_screen.dart`: bila `point_redeemed > 0` atau `point_earned > 0`, tampilkan badge kecil agar kasir bisa memverifikasi transaksi poin saat mencari histori atau sebelum mengajukan `REQ VO`.
   - Pada dialog konfirmasi `Void`: bila invoice memiliki `point_earned > 0` atau `point_redeemed > 0`, beri informasi kepada kasir bahwa poin member akan otomatis disesuaikan ketika permintaan void disetujui admin (`REQ VO -> VO`).

### E. Menu Laporan di Mobile App (`lib/screens/laporan_screen.dart` & sub-screen) *(Opsional / Pelengkap Laporan)*
- Karena `LaporanHandler::getChannelTerjual` & `ShiftHandler::getRekapShift` sudah diselaraskan formulanya di `/api/`, angka omzet di `channel_terjual_report.dart`, `invoice_list_screen.dart`, dan dialog Tutup Shift di `shift.dart` otomatis klop dengan Web POS & `tr_payment.totalbayar` tanpa perlu mengubah formula hitung di Dart.
- Bila ke depan ingin menambah menu **Laporan Loyalty Point** di `laporan_screen.dart` (mengikuti pola `_ReportType` di sidebar `LaporanScreen`), gunakan permission key yang sama dengan web (`LoyaltyPoint` / `report/LoyaltyPoint` / `PenjualanList` / `report/PenjualanDetil`) dan endpoint `getLoyaltyReport` di `LaporanHandler.php`.

---

## 7. Checklist Pengujian Regresi Lintas Web POS & Mobile (`D:\projects\mobile_pos` + `/api/`)

Setelah perubahan `/api/` dan Flutter selesai diimplementasikan di proyek `D:\projects\mobile_pos`, lakukan uji berikut dengan database yang sama dengan Web POS:

1. **Multi-store Active / Inactive**:
   - Store `is_point = 1`: member badge poin, UI Redeem, Summary & Earn muncul dan mutasi masuk ke `tr_loyalty` + `dim_bp.point`.
   - Store `is_point = 0`: UI loyalty tersembunyi; checkout mengabaikan redeem & tidak memberi earn.
2. **Double-Discount Policies (3 Checkbox `m_loyalty`)**:
   - Uji item normal + item promo + voucher + diskon grup member saat kebijakan `0/0/0` vs `1/1/1`, termasuk menambah/mengubah qty/menghapus item/menambah item gift (`is_free = 1`) sehingga redeem otomatis di-cap atau di-reset dengan notifikasi toast.
3. **Alur Checkout, FIFO & Race Condition**:
   - Checkout mobile dengan redeem poin + ongkir + pajak (`tax > 0`): pastikan `tr_payment.totalbayar == gross - (diskonItem + pointDiscount) + ongkir`, DPP/pajak dihitung sebelum ongkir & setelah redeem, `earn` tidak menghitung `ongkir` & `point_discount`, dan potongan lot `tr_loyalty` mengikuti FIFO expired terdekat.
   - Uji kirim `redeem_points` melebihi saldo aktif saat bersamaan -> backend rollback & kembalikan `redeem_invalid: true`, UI Flutter reset `redeemPoints = 0`.
4. **Struk Thermal, Reprint, WA, Email & Share**:
   - Bandingkan hasil cetak Customer Copy vs Kitchen Copy (FnB & Retail), print langsung vs reprint dari `InvoiceListScreen`, serta Email (pastikan subtotal per item tidak dikali `qty` dua kali) & WA + `InvoiceLanding.php`.
5. **Retur & Void Silang (Mobile -> Web Approve Void)**:
   - Checkout retur dari transaksi yang punya `earn` + `redeem` + `ongkir`: verifikasi `loadRetur` memotong prorata `point_discount` dengan tepat, `member` otomatis terisi, dan saldo `dim_bp.point` kembali akurat.
   - Request Void (`REQ VO`) dari `InvoiceListScreen` mobile lalu Approve Void dari Web POS -> verifikasi saldo poin kembali sempurna & `ShiftHandler::getRekapShift` serta `getChannelTerjual` & `getInvoiceList` cocok dengan Web POS dan `tr_payment.totalbayar`.
