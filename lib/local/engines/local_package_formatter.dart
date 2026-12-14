import 'dart:convert';
import 'local_pricing_engine.dart';

/// Hasil pemformatan pilihan package (JSON `packages_notes`, `namaDisplay`,
/// total add-on, dan harga final) yang identik 100% dengan `CartHandler.php`.
class FormattedPackageSelection {
  final String packagesNotes;
  final String namaDisplay;
  final double addonHarga;
  final double hpjFinal;
  final List<Map<String, dynamic>> isianDetail;
  final List<Map<String, dynamic>> addonDetail;

  const FormattedPackageSelection({
    required this.packagesNotes,
    required this.namaDisplay,
    required this.addonHarga,
    required this.hpjFinal,
    required this.isianDetail,
    required this.addonDetail,
  });
}

class ParsedPackageNotes {
  final Set<int> isianIds;
  final Set<int> addonIds;

  const ParsedPackageNotes({
    required this.isianIds,
    required this.addonIds,
  });
}

/// Formatter & helper package untuk mode Offline-First.
///
/// Parity penuh dengan `insertPackage`, `editPackage`, dan `cekPackage` di
/// `api/penjualan/CartHandler.php`.
class LocalPackageFormatter {
  LocalPackageFormatter._();

  /// Pengaman parity `_flattenPackageNama()` agar nilai nested list tidak
  /// pernah tampil sebagai teks mentah `[...]`.
  static String flattenNama(dynamic val) {
    if (val is List) {
      return val
          .map((e) => (e ?? '').toString())
          .where((s) => s.isNotEmpty)
          .join(', ');
    }
    return (val ?? '').toString();
  }

  /// Bangun JSON `packages_notes`, `namaDisplay`, dan harga final (`baseHpj + addonHarga`).
  ///
  /// Format `packages_notes`:
  /// `{"isian":[{"id":1,"nama":"Coklat"}],"addon":[{"id":11,"nama":"Keju","harga":5000}]}`
  ///
  /// Format `namaDisplay`:
  /// `Nama Produk [Isian 1, Isian 2] + AddonBerbayar 1 + AddonBerbayar 2`
  static FormattedPackageSelection formatPackageSelection({
    required String productNama,
    required double baseHpj,
    required List<Map<String, dynamic>> isianDipilih,
    required List<Map<String, dynamic>> addonDipilih,
    required Map<int, LocalAddonOption> validAddonsById,
  }) {
    final isianNama = <String>[];
    final isianDetail = <Map<String, dynamic>>[];

    for (final isi in isianDipilih) {
      final namaIsi = flattenNama(isi['nama']);
      if (namaIsi.isNotEmpty) {
        isianNama.add(namaIsi);
      }
      final id = _parseInt(isi['id'] ?? isi['m_package_isian_id']);
      isianDetail.add({
        'id': id,
        'nama': namaIsi,
      });
    }

    final resolvedAddons = LocalPricingEngine.resolveSelectedAddons(
      requestedAddons: addonDipilih,
      validAddonsById: validAddonsById,
    );

    final notesMap = <String, dynamic>{
      'isian': isianDetail,
      'addon': resolvedAddons.addonDetail,
    };
    final notesJson = jsonEncode(notesMap);

    final sb = StringBuffer(productNama);
    if (isianNama.isNotEmpty) {
      sb.write(' [${isianNama.join(', ')}]');
    }
    if (resolvedAddons.addonNamaDisplay.isNotEmpty) {
      sb.write(' + ${resolvedAddons.addonNamaDisplay.join(' + ')}');
    }

    return FormattedPackageSelection(
      packagesNotes: notesJson,
      namaDisplay: sb.toString(),
      addonHarga: resolvedAddons.addonHarga,
      hpjFinal: baseHpj + resolvedAddons.addonHarga,
      isianDetail: isianDetail,
      addonDetail: resolvedAddons.addonDetail,
    );
  }

  /// Parse `packages_notes` tersimpan menjadi himpunan ID isian & add-on untuk
  /// prefill `PackageDialog` saat mode edit.
  static ParsedPackageNotes parseSelectedIds(String? packagesNotes) {
    final isianIds = <int>{};
    final addonIds = <int>{};
    final raw = packagesNotes?.trim() ?? '';
    if (raw.isEmpty) {
      return ParsedPackageNotes(isianIds: isianIds, addonIds: addonIds);
    }

    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        final rawIsian = decoded['isian'];
        if (rawIsian is List) {
          for (final item in rawIsian) {
            if (item is Map) {
              final id = _parseInt(item['id'] ?? item['m_package_isian_id']);
              if (id > 0) isianIds.add(id);
            }
          }
        }
        final rawAddon = decoded['addon'];
        if (rawAddon is List) {
          for (final item in rawAddon) {
            if (item is Map) {
              final id = _parseInt(item['id'] ?? item['m_package_addon_id']);
              if (id > 0) addonIds.add(id);
            }
          }
        }
      }
    } catch (_) {
      // Abaikan JSON rusak secara defensif
    }

    return ParsedPackageNotes(isianIds: isianIds, addonIds: addonIds);
  }

  /// Cek apakah dua baris package dapat di-merge qty-nya (produk sama,
  /// kombinasi `packages_notes` identik, dan keduanya bukan item gratis).
  static bool canMergePackageRows({
    required int productIdA,
    required String? notesA,
    required bool isFreeA,
    required int productIdB,
    required String? notesB,
    required bool isFreeB,
  }) {
    if (isFreeA || isFreeB) return false;
    if (productIdA != productIdB) return false;
    return (notesA ?? '') == (notesB ?? '');
  }

  /// Bangun struktur map identik dengan respons `cekPackage` agar `PackageDialog`
  /// dapat dipakai ulang 100% tanpa perubahan di mode Offline-First.
  static Map<String, dynamic> buildPackageDialogData({
    required int productId,
    required String productNama,
    required double baseHpj,
    required List<Map<String, dynamic>> isianRows,
    required List<LocalAddonOption> addonOptions,
  }) {
    final isian = isianRows
        .map<Map<String, dynamic>>(
          (r) => {
            'm_package_isian_id': _parseInt(r['m_package_isian_id']),
            'nama': (r['nama'] ?? '').toString(),
          },
        )
        .toList();

    final addonGroups = <String, Map<String, dynamic>>{};
    for (final opt in addonOptions) {
      final g = opt.grup.isNotEmpty ? opt.grup : 'extra';
      final group = addonGroups.putIfAbsent(
        g,
        () => {
          'tipe_pilihan': opt.tipePilihan,
          'grup_label': opt.grupLabel,
          'items': <Map<String, dynamic>>[],
        },
      );
      (group['items'] as List<Map<String, dynamic>>).add({
        'm_package_addon_id': opt.addonId,
        'nama': opt.nama,
        'harga_tambah': opt.hargaTambah,
        'grup': g,
        'tipe_pilihan': opt.tipePilihan,
        'grup_label': opt.grupLabel,
      });
    }

    return {
      'is_package': true,
      'dim_produk_id': productId,
      'nama': productNama,
      'hpj': baseHpj,
      'isian': isian,
      'addon_groups': addonGroups,
    };
  }

  static int _parseInt(dynamic val) {
    if (val is num) return val.toInt();
    return int.tryParse(val?.toString() ?? '') ?? 0;
  }
}
