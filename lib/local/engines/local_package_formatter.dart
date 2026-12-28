import 'dart:convert';

/// Formatter & canonicalizer untuk item package (`packages_notes` JSON),
/// menjaga parity dengan format `CartHandler.php` & `package_dialog.dart`.
class LocalPackageFormatter {
  LocalPackageFormatter._();

  /// Bangun JSON `packages_notes` standar:
  /// `{"isian":[{"id":1,"nama":"..."}],"addon":[{"id":2,"nama":"...","harga":5000}]}`
  static String buildPackagesNotesJson({
    required List<Map<String, dynamic>> isian,
    required List<Map<String, dynamic>> addon,
  }) {
    final cleanIsian = isian
        .map((e) => {
              'id': _asInt(e['id'] ?? e['m_package_isian_id']),
              'nama': (e['nama'] ?? '').toString().trim(),
            })
        .where((e) => (e['id'] as int) > 0 || (e['nama'] as String).isNotEmpty)
        .toList();

    final cleanAddon = addon
        .map((e) => {
              'id': _asInt(e['id'] ?? e['m_package_addon_id']),
              'nama': (e['nama'] ?? '').toString().trim(),
              'harga': _asDouble(e['harga'] ?? e['harga_tambah']),
            })
        .where((e) => (e['id'] as int) > 0 || (e['nama'] as String).isNotEmpty)
        .toList();

    return jsonEncode({
      'isian': cleanIsian,
      'addon': cleanAddon,
    });
  }

  /// Hitung total harga tambah seluruh addon dari list atau `packages_notes` JSON.
  static double sumAddonHarga(List<Map<String, dynamic>> addon) {
    double total = 0;
    for (final a in addon) {
      final h = _asDouble(a['harga'] ?? a['harga_tambah']);
      if (h > 0) total += h;
    }
    return double.parse(total.toStringAsFixed(2));
  }

  static double extractAddonHargaFromNotes(String? packagesNotes) {
    if (packagesNotes == null || packagesNotes.trim().isEmpty) return 0;
    try {
      final decoded = jsonDecode(packagesNotes);
      if (decoded is! Map) return 0;
      if (decoded['addon_harga'] != null) {
        return _asDouble(decoded['addon_harga']);
      }
      final addons = decoded['addon'] ?? decoded['addons'];
      if (addons is List) {
        double sum = 0;
        for (final item in addons) {
          if (item is Map) {
            sum += _asDouble(item['harga'] ?? item['harga_tambah']);
          }
        }
        return double.parse(sum.toStringAsFixed(2));
      }
    } catch (_) {}
    return 0;
  }

  /// Kunci kanonik untuk menggabungkan qty bila kombinasi isian+addon identik.
  static String canonicalKey(String? packagesNotes) {
    if (packagesNotes == null || packagesNotes.trim().isEmpty) return '';
    try {
      final decoded = jsonDecode(packagesNotes);
      if (decoded is! Map) return packagesNotes.trim();

      final isianIds = <String>[];
      final rawIsian = decoded['isian'];
      if (rawIsian is List) {
        for (final it in rawIsian) {
          if (it is Map) {
            final id = _asInt(it['id']);
            isianIds.add(id > 0 ? '$id' : (it['nama'] ?? '').toString().trim());
          }
        }
      }
      isianIds.sort();

      final addonIds = <String>[];
      final rawAddon = decoded['addon'] ?? decoded['addons'];
      if (rawAddon is List) {
        for (final it in rawAddon) {
          if (it is Map) {
            final id = _asInt(it['id']);
            addonIds.add(id > 0 ? '$id' : (it['nama'] ?? '').toString().trim());
          }
        }
      }
      addonIds.sort();

      return 'I:${isianIds.join(",")}|A:${addonIds.join(",")}';
    } catch (_) {
      return packagesNotes.trim();
    }
  }

  /// Format nama tampil di keranjang/struk (parity `CartHandler::insertPackage`).
  static String buildDisplayName(String baseName, String? packagesNotes) {
    final cleanBase = baseName.trim();
    if (packagesNotes == null || packagesNotes.trim().isEmpty) {
      return cleanBase;
    }
    try {
      final decoded = jsonDecode(packagesNotes);
      if (decoded is! Map) return cleanBase;

      final isianNames = <String>[];
      final rawIsian = decoded['isian'];
      if (rawIsian is List) {
        for (final it in rawIsian) {
          if (it is Map) {
            final n = (it['nama'] ?? '').toString().trim();
            if (n.isNotEmpty) isianNames.add(n);
          }
        }
      }

      final addonNames = <String>[];
      final rawAddon = decoded['addon'] ?? decoded['addons'];
      if (rawAddon is List) {
        for (final it in rawAddon) {
          if (it is Map) {
            final n = (it['nama'] ?? '').toString().trim();
            if (n.isNotEmpty) addonNames.add(n);
          }
        }
      }

      final parts = <String>[];
      if (isianNames.isNotEmpty) parts.add(isianNames.join(', '));
      if (addonNames.isNotEmpty) parts.add('+ ${addonNames.join(", ")}');
      if (parts.isEmpty) return cleanBase;
      return '$cleanBase (${parts.join(" ")})';
    } catch (_) {
      return cleanBase;
    }
  }

  static int _asInt(dynamic v) =>
      v is num ? v.toInt() : (int.tryParse(v?.toString() ?? '') ?? 0);

  static double _asDouble(dynamic v) =>
      v is num ? v.toDouble() : (double.tryParse(v?.toString() ?? '') ?? 0.0);
}
