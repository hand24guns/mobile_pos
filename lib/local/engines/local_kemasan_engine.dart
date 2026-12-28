class LocalKemasanMappingRow {
  final int produkId;
  final int kemasanProdukId;
  final double qtyRatio;

  const LocalKemasanMappingRow({
    required this.produkId,
    required this.kemasanProdukId,
    required this.qtyRatio,
  });
}

/// Pure-Dart kemasan/box engine dengan parity penuh terhadap
/// `hitungKemasanOtomatis()` di `api/functions_kemasan.php` (`ceil(SUM(qty * k.qty))`).
class LocalKemasanEngine {
  LocalKemasanEngine._();

  /// Hitung pemakaian box otomatis dari `qtyByProduct` (`dim_produk_id -> total qty`)
  /// dan daftar mapping `local_kemasan_mapping`.
  /// Mengembalikan map `kemasan_produk_id -> qtyBox (int > 0)`.
  static Map<int, int> computeAutoKemasan({
    required Map<int, int> qtyByProduct,
    required List<LocalKemasanMappingRow> mappings,
  }) {
    if (qtyByProduct.isEmpty || mappings.isEmpty) {
      return const {};
    }

    final rawTotals = <int, double>{};
    for (final m in mappings) {
      final prodQty = qtyByProduct[m.produkId] ?? 0;
      if (prodQty > 0 && m.kemasanProdukId > 0 && m.qtyRatio > 0) {
        rawTotals[m.kemasanProdukId] =
            (rawTotals[m.kemasanProdukId] ?? 0.0) + (prodQty * m.qtyRatio);
      }
    }

    final result = <int, int>{};
    rawTotals.forEach((boxId, rawQty) {
      final ceilQty = rawQty.ceil();
      if (ceilQty > 0) {
        result[boxId] = ceilQty;
      }
    });
    return result;
  }

  /// Format ringkasan box untuk indikator header (`"1x Box 12 pcs"` / `"tanpa box"`).
  static String formatSummary({
    required Map<int, int> items,
    required Map<int, String> boxNamesById,
  }) {
    if (items.isEmpty) return 'tanpa box';
    final parts = <String>[];
    items.forEach((id, qty) {
      if (qty > 0) {
        final name = boxNamesById[id] ?? 'Box #$id';
        parts.add('${qty}x $name');
      }
    });
    return parts.isEmpty ? 'tanpa box' : parts.join(', ');
  }
}
