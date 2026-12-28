/// Engine pure-Dart untuk lookup harga produk pre-resolved (6-step zona x channel
/// yang sudah dihitung server dalam `getOfflineSnapshot`) dan harga package+addon.
class LocalPricingEngine {
  LocalPricingEngine._();

  /// Lookup harga dasar produk untuk [salesTipeId] dari peta pre-resolved:
  /// 1) Harga spesifik `(produkId, salesTipeId)`
  /// 2) Fallback channel `0` (default zona store)
  /// 3) Fallback `fallbackHpj` (`dim_produk.hpj`)
  static double resolveBasePrice({
    required int produkId,
    required int salesTipeId,
    required Map<int, Map<int, double>> pricesByProduct,
    required double fallbackHpj,
  }) {
    final channelMap = pricesByProduct[produkId];
    if (channelMap != null) {
      if (salesTipeId > 0 && channelMap.containsKey(salesTipeId)) {
        final v = channelMap[salesTipeId]!;
        if (v.isFinite && v >= 0) return _round2(v);
      }
      if (channelMap.containsKey(0)) {
        final v = channelMap[0]!;
        if (v.isFinite && v >= 0) return _round2(v);
      }
    }
    return fallbackHpj.isFinite && fallbackHpj >= 0 ? _round2(fallbackHpj) : 0;
  }

  /// Hitung harga satuan final item (`basePrice + addonHarga`).
  static double computeUnitPrice({
    required double basePrice,
    double addonHarga = 0,
  }) {
    final safeBase = basePrice.isFinite && basePrice > 0 ? basePrice : 0.0;
    final safeAddon = addonHarga.isFinite && addonHarga > 0 ? addonHarga : 0.0;
    return _round2(safeBase + safeAddon);
  }

  static double _round2(double v) => double.parse(v.toStringAsFixed(2));
}
