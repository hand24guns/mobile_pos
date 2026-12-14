/// Pure-Dart kemasan/box engine — parity penuh dengan `api/functions_kemasan.php`
/// dan `api/penjualan/KemasanHandler.php`.
class LocalKemasanCartLine {
  final int dimProdukId;
  final int qty;

  const LocalKemasanCartLine({
    required this.dimProdukId,
    required this.qty,
  });
}

class LocalKemasanMappingRule {
  final int dimProdukId;
  final int kemasanProdukId;
  final double qty;

  const LocalKemasanMappingRule({
    required this.dimProdukId,
    required this.kemasanProdukId,
    required this.qty,
  });

  factory LocalKemasanMappingRule.fromRow(Map<String, Object?> row) {
    return LocalKemasanMappingRule(
      dimProdukId: (row['dim_produk_id'] as num?)?.toInt() ?? 0,
      kemasanProdukId: (row['kemasan_produk_id'] as num?)?.toInt() ?? 0,
      qty: (row['qty'] as num?)?.toDouble() ?? 0.0,
    );
  }
}

class LocalKemasanOption {
  final int kemasanProdukId;
  final String kode;
  final String nama;
  final bool isActive;
  final int stok;

  const LocalKemasanOption({
    required this.kemasanProdukId,
    this.kode = '',
    required this.nama,
    this.isActive = true,
    this.stok = 0,
  });

  factory LocalKemasanOption.fromRow(Map<String, Object?> row) {
    return LocalKemasanOption(
      kemasanProdukId: (row['kemasan_produk_id'] as num?)?.toInt() ??
          (row['id'] as num?)?.toInt() ??
          0,
      kode: (row['kode'] ?? '').toString(),
      nama: (row['nama'] ?? '').toString(),
      isActive: ((row['isactive'] as num?)?.toInt() ?? 1) == 1,
      stok: (row['stok'] as num?)?.toInt() ?? 0,
    );
  }

  /// Format identik dengan `getKemasanOpsi()` di `functions_kemasan.php`.
  Map<String, dynamic> toApiMap() {
    return {
      'id': kemasanProdukId,
      'kode': kode,
      'nama': nama,
      'isactive': isActive ? 1 : 0,
      'stok': stok,
    };
  }
}

class LocalKemasanOverrideRow {
  /// `0` menandakan override eksplisit "tanpa box" (parity `temp_kemasan`).
  final int kemasanProdukId;
  final int qty;

  const LocalKemasanOverrideRow({
    required this.kemasanProdukId,
    required this.qty,
  });

  factory LocalKemasanOverrideRow.fromRow(Map<String, Object?> row) {
    return LocalKemasanOverrideRow(
      kemasanProdukId: (row['kemasan_produk_id'] as num?)?.toInt() ?? 0,
      qty: (row['qty'] as num?)?.toInt() ?? 0,
    );
  }
}

class LocalKemasanResult {
  /// `'manual'` bila ada baris override di `local_cart_kemasan`, selain itu `'auto'`.
  final String sumber;
  final Map<int, int> items;
  final String summary;

  const LocalKemasanResult({
    required this.sumber,
    required this.items,
    required this.summary,
  });

  bool get isManual => sumber == 'manual';

  List<Map<String, dynamic>> toItemsList() {
    return items.entries
        .map<Map<String, dynamic>>(
          (e) => {
            'kemasan_produk_id': e.key,
            'qty': e.value,
          },
        )
        .toList();
  }
}

class LocalKemasanEngine {
  LocalKemasanEngine._();

  /// Toleransi epsilon floating-point agar `10 * 0.1` atau `0.6 + 0.4` yang
  /// menjadi `1.0000000000000002` di IEEE-754 tetap dibulatkan sebagai `1`
  /// (parity dengan MySQL `DECIMAL` + PHP `ceil()`).
  static const double _floatCeilEpsilon = 1e-9;

  /// Hitung kebutuhan box otomatis: `ceil(SUM(item.qty * k.qty))` per jenis box.
  ///
  /// Parity penuh dengan `hitungKemasanOtomatis()` di `api/functions_kemasan.php`
  /// dan `offlineComputeAutoKemasan()` di `api/penjualan/OfflineSyncHandler.php`.
  static Map<int, int> computeAutoKemasan({
    required List<LocalKemasanCartLine> items,
    required List<LocalKemasanMappingRule> mappings,
  }) {
    final qtyByProduct = <int, double>{};
    for (final item in items) {
      if (item.dimProdukId > 0 && item.qty > 0) {
        qtyByProduct[item.dimProdukId] =
            (qtyByProduct[item.dimProdukId] ?? 0.0) + item.qty;
      }
    }
    if (qtyByProduct.isEmpty || mappings.isEmpty) {
      return {};
    }

    final rawTotals = <int, double>{};
    for (final rule in mappings) {
      if (rule.kemasanProdukId <= 0 || rule.qty <= 0) continue;
      final prodQty = qtyByProduct[rule.dimProdukId];
      if (prodQty == null || prodQty <= 0) continue;
      rawTotals[rule.kemasanProdukId] =
          (rawTotals[rule.kemasanProdukId] ?? 0.0) + (prodQty * rule.qty);
    }

    final out = <int, int>{};
    for (final entry in rawTotals.entries) {
      final tot = entry.value;
      if (tot <= _floatCeilEpsilon) continue;
      final qBox = (tot - _floatCeilEpsilon).ceil();
      if (qBox > 0) {
        out[entry.key] = qBox;
      }
    }
    return out;
  }

  /// Gabungkan override manual (`local_cart_kemasan`) dengan hitungan otomatis.
  ///
  /// - Bila `overrideRows` tidak kosong → `sumber = 'manual'`.
  ///   Baris sentinel `(kemasan_produk_id = 0, qty = 0)` menghasilkan
  ///   `sumber = 'manual'` dengan `items = {}` ("tanpa box").
  /// - Bila `overrideRows` kosong → `sumber = 'auto'` dengan `autoItems`.
  static LocalKemasanResult resolveFinalKemasan({
    required List<LocalKemasanOverrideRow> overrideRows,
    required Map<int, int> autoItems,
    List<LocalKemasanOption> options = const [],
  }) {
    if (overrideRows.isNotEmpty) {
      final manualItems = <int, int>{};
      for (final row in overrideRows) {
        if (row.kemasanProdukId > 0 && row.qty > 0) {
          manualItems[row.kemasanProdukId] =
              (manualItems[row.kemasanProdukId] ?? 0) + row.qty;
        }
      }
      return LocalKemasanResult(
        sumber: 'manual',
        items: manualItems,
        summary: formatSummary(manualItems, options),
      );
    }

    final cleanAuto = Map<int, int>.from(autoItems);
    return LocalKemasanResult(
      sumber: 'auto',
      items: cleanAuto,
      summary: formatSummary(cleanAuto, options),
    );
  }

  /// Gabungkan duplikat ID box & buang baris tidak valid (`id <= 0` atau `qty <= 0`).
  static Map<int, int> normalizeManualSelection(
    List<Map<String, dynamic>> rawItems,
  ) {
    final merged = <int, int>{};
    for (final it in rawItems) {
      final boxId = _parseInt(it['id'] ?? it['kemasan_produk_id']);
      final qtyBox = _parseInt(it['qty']);
      if (boxId > 0 && qtyBox > 0) {
        merged[boxId] = (merged[boxId] ?? 0) + qtyBox;
      }
    }
    return merged;
  }

  /// Validasi semua box pilihan manual harus ada di master opsi & aktif.
  static bool validateManualSelection({
    required Map<int, int> normalized,
    required List<LocalKemasanOption> options,
  }) {
    if (normalized.isEmpty) return true; // "tanpa box" valid
    final activeIds = {
      for (final o in options)
        if (o.isActive) o.kemasanProdukId,
    };
    for (final boxId in normalized.keys) {
      if (!activeIds.contains(boxId)) return false;
    }
    return true;
  }

  /// Ringkasan tampilan indikator header (contoh: `"1x Box 12 pcs"` atau `"tanpa box"`).
  static String formatSummary(
    Map<int, int> items,
    List<LocalKemasanOption> options,
  ) {
    if (items.isEmpty) return 'tanpa box';
    final nameById = <int, String>{
      for (final o in options) o.kemasanProdukId: o.nama,
    };
    return items.entries
        .map((e) => '${e.value}x ${nameById[e.key] ?? 'Box ${e.key}'}')
        .join(', ');
  }

  static int _parseInt(dynamic v) =>
      v is num ? v.toInt() : (int.tryParse(v?.toString() ?? '') ?? 0);
}
