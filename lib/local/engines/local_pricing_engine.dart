/// Pure-Dart pricing engine untuk mode Offline-First Mobile POS.
///
/// Seluruh harga 6-step zona x channel (produk) dan 3-step zona (add-on)
/// sudah di-pre-resolve oleh server dalam `getOfflineSnapshot` dan disimpan di
/// `local_product_prices` & `local_package_addons`. Engine ini melakukan lookup
/// lokal instan (~0ms), validasi & penjumlahan add-on, serta recalculation
/// harga saat kasir mengganti channel penjualan.
class LocalAddonOption {
  final int addonId;
  final String nama;
  final double hargaTambah;
  final String grup;
  final String grupLabel;
  final String tipePilihan;

  const LocalAddonOption({
    required this.addonId,
    required this.nama,
    required this.hargaTambah,
    this.grup = 'extra',
    this.grupLabel = 'Extra',
    this.tipePilihan = 'multiple',
  });

  factory LocalAddonOption.fromRow(Map<String, Object?> row) {
    final rawGrup = (row['grup'] ?? 'extra').toString().trim();
    final grup = rawGrup.isEmpty ? 'extra' : rawGrup;
    final rawLabel = (row['grup_label'] ?? '').toString().trim();
    final grupLabel = rawLabel.isNotEmpty
        ? rawLabel
        : (grup[0].toUpperCase() + grup.substring(1));
    final rawTipe =
        (row['tipe_pilihan'] ?? 'multiple').toString().trim().toLowerCase();

    return LocalAddonOption(
      addonId: (row['m_package_addon_id'] as num?)?.toInt() ?? 0,
      nama: (row['nama'] ?? '').toString(),
      hargaTambah: (row['harga_tambah'] as num?)?.toDouble() ?? 0.0,
      grup: grup,
      grupLabel: grupLabel,
      tipePilihan: rawTipe == 'single' ? 'single' : 'multiple',
    );
  }
}

class ResolvedAddonSelection {
  final double addonHarga;
  final List<Map<String, dynamic>> addonDetail;
  final List<String> addonNamaDisplay;

  const ResolvedAddonSelection({
    required this.addonHarga,
    required this.addonDetail,
    required this.addonNamaDisplay,
  });
}

class ChannelRecalcItemPrice {
  final double baseHpj;
  final double packageAddonHarga;
  final double hpj;
  final double subtotal;
  final double diskonPersen;
  final double diskonNominal;
  final String diskonSource;

  const ChannelRecalcItemPrice({
    required this.baseHpj,
    required this.packageAddonHarga,
    required this.hpj,
    required this.subtotal,
    required this.diskonPersen,
    required this.diskonNominal,
    required this.diskonSource,
  });
}

class LocalPricingEngine {
  LocalPricingEngine._();

  /// Lookup harga pre-resolved `(dim_produk_id, dim_salestipe_id)`.
  ///
  /// Prioritas lookup (parity `getOfflineSnapshot` yang menyimpan channel aktif
  /// plus fallback `dim_salestipe_id = 0`):
  /// 1. Harga exact `(productId, salesTipeId)` bila `salesTipeId > 0`.
  /// 2. Harga fallback `(productId, 0)` (tanpa channel / zona default store).
  /// 3. Harga dasar `fallbackHpj` (`dim_produk.hpj`).
  static double resolveProductPrice({
    required int productId,
    required int salesTipeId,
    required Map<int, Map<int, double>> priceTable,
    double fallbackHpj = 0.0,
  }) {
    final byChannel = priceTable[productId];
    if (byChannel != null) {
      if (salesTipeId > 0 && byChannel.containsKey(salesTipeId)) {
        return byChannel[salesTipeId]!;
      }
      if (byChannel.containsKey(0)) {
        return byChannel[0]!;
      }
    }
    return fallbackHpj;
  }

  /// Validasi & hitung total harga add-on package dari opsi master lokal yang
  /// sudah pre-resolved per zona.
  ///
  /// Parity penuh dengan `_resolveSelectedAddonsForMobile()` di
  /// `api/penjualan/CartHandler.php`:
  /// - Deduplikasi `addonId`
  /// - Enforce maksimal 1 pilihan per grup bertipe `'single'`
  /// - Hanya masukkan nama add-on berbayar (`harga > 0`) ke `addonNamaDisplay`
  static ResolvedAddonSelection resolveSelectedAddons({
    required List<Map<String, dynamic>> requestedAddons,
    required Map<int, LocalAddonOption> validAddonsById,
  }) {
    if (requestedAddons.isEmpty) {
      return const ResolvedAddonSelection(
        addonHarga: 0.0,
        addonDetail: [],
        addonNamaDisplay: [],
      );
    }

    double addonHargaTotal = 0.0;
    final addonDetail = <Map<String, dynamic>>[];
    final addonNamaDisplay = <String>[];
    final seenAddonIds = <int>{};
    final singleGroupPicked = <String>{};

    for (final raw in requestedAddons) {
      final aid = _parseInt(raw['id'] ?? raw['m_package_addon_id']);

      String namaAddon;
      double hargaAddon;

      if (aid > 0) {
        final master = validAddonsById[aid];
        if (master == null) continue;
        if (seenAddonIds.contains(aid)) continue;

        final grup = master.grup.trim();
        final tipe = master.tipePilihan.trim().toLowerCase();
        if (tipe == 'single' && grup.isNotEmpty) {
          if (singleGroupPicked.contains(grup)) continue;
          singleGroupPicked.add(grup);
        }
        seenAddonIds.add(aid);

        namaAddon = master.nama.isNotEmpty
            ? master.nama
            : _flattenNama(raw['nama']);
        hargaAddon = master.hargaTambah;
      } else {
        namaAddon = _flattenNama(raw['nama']);
        final parsed = _parseDouble(raw['harga'] ?? raw['harga_tambah']);
        hargaAddon = parsed < 0 ? 0.0 : parsed;
      }

      addonHargaTotal += hargaAddon;
      addonDetail.add({
        'id': aid,
        'nama': namaAddon,
        'harga': hargaAddon,
      });
      if (hargaAddon > 0 && namaAddon.isNotEmpty) {
        addonNamaDisplay.add(namaAddon);
      }
    }

    return ResolvedAddonSelection(
      addonHarga: addonHargaTotal,
      addonDetail: addonDetail,
      addonNamaDisplay: addonNamaDisplay,
    );
  }

  /// Recalculate harga satu baris cart saat kasir mengganti channel penjualan.
  ///
  /// Parity dengan `recalculateChannel` di `api/penjualan/CartHandler.php`:
  /// - Baris retur (`qty <= 0`) mempertahankan harga & subtotal historis.
  /// - Baris gratis (`isFree == true`) memperbarui referensi `hpj` sesuai
  ///   channel baru tanpa mengubah `subtotal = 0` / `diskon_persen = 100`.
  /// - Baris berbayar memperbarui `hpj = newBaseHpj + packageAddonHarga` dan
  ///   `subtotal = hpj * qty` sebelum dijalankan pass diskon oleh
  ///   `LocalDiscountEngine`.
  static ChannelRecalcItemPrice recalculateItemForChannel({
    required int qty,
    required double newBaseHpj,
    required double packageAddonHarga,
    required bool isFree,
    required double currentBaseHpj,
    required double currentHpj,
    required double currentSubtotal,
    required double currentDiskonPersen,
    required double currentDiskonNominal,
    required String currentDiskonSource,
  }) {
    if (qty <= 0) {
      return ChannelRecalcItemPrice(
        baseHpj: currentBaseHpj,
        packageAddonHarga: packageAddonHarga,
        hpj: currentHpj,
        subtotal: currentSubtotal,
        diskonPersen: currentDiskonPersen,
        diskonNominal: currentDiskonNominal,
        diskonSource: currentDiskonSource,
      );
    }

    final hargaFinal = newBaseHpj + packageAddonHarga;
    if (isFree) {
      return ChannelRecalcItemPrice(
        baseHpj: newBaseHpj,
        packageAddonHarga: packageAddonHarga,
        hpj: hargaFinal,
        subtotal: 0.0,
        diskonPersen: 100.0,
        diskonNominal: 0.0,
        diskonSource: 'is_free',
      );
    }

    return ChannelRecalcItemPrice(
      baseHpj: newBaseHpj,
      packageAddonHarga: packageAddonHarga,
      hpj: hargaFinal,
      subtotal: hargaFinal * qty,
      diskonPersen: 0.0,
      diskonNominal: 0.0,
      diskonSource: 'normal',
    );
  }

  static String _flattenNama(dynamic val) {
    if (val is List) {
      return val
          .map((e) => (e ?? '').toString())
          .where((s) => s.isNotEmpty)
          .join(', ');
    }
    return (val ?? '').toString();
  }

  static int _parseInt(dynamic val) {
    if (val is num) return val.toInt();
    return int.tryParse(val?.toString() ?? '') ?? 0;
  }

  static double _parseDouble(dynamic val) {
    if (val is num) return val.toDouble();
    return double.tryParse((val?.toString() ?? '').replaceAll(',', '')) ?? 0.0;
  }
}
