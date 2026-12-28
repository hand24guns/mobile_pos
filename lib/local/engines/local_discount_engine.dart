import 'dart:math' as math;

class LocalPromoRule {
  final int promoId;
  final String nama;
  final String tipePromo; // 'percentage' | 'nominal' | 'fixed_price'
  final String tglAwal;
  final String tglAkhir;
  final double diskonPersen;
  final double diskonNominal;
  final double? hargaFix;

  const LocalPromoRule({
    required this.promoId,
    required this.nama,
    required this.tipePromo,
    required this.tglAwal,
    required this.tglAkhir,
    this.diskonPersen = 0,
    this.diskonNominal = 0,
    this.hargaFix,
  });

  /// Cek apakah promo aktif pada waktu efektif WIB [nowWib].
  bool isActiveAt(DateTime nowWib) {
    final start = _parseWibBoundary(tglAwal, isEnd: false);
    final end = _parseWibBoundary(tglAkhir, isEnd: true);
    if (start != null && nowWib.isBefore(start)) return false;
    if (end != null && nowWib.isAfter(end)) return false;
    return true;
  }

  static DateTime? _parseWibBoundary(String raw, {required bool isEnd}) {
    final s = raw.trim();
    if (s.isEmpty) return null;
    if (RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(s)) {
      final parts = s.split('-').map(int.parse).toList();
      return isEnd
          ? DateTime.utc(parts[0], parts[1], parts[2], 23, 59, 59)
          : DateTime.utc(parts[0], parts[1], parts[2], 0, 0, 0);
    }
    final normalized = s.replaceFirst(' ', 'T');
    final dt = DateTime.tryParse(normalized);
    if (dt == null) return null;
    return DateTime.utc(
      dt.year,
      dt.month,
      dt.day,
      dt.hour,
      dt.minute,
      dt.second,
    );
  }
}

class LocalVoucherRule {
  final String kode;
  final String discountType; // 'percentage' | 'nominal' | 'fixed_price'
  final double discountValue;
  final double minimalBelanja;
  final double maksimalDiscount;
  final Map<int, double> fixedPriceByProduct; // dim_produk_id -> harga_fix

  const LocalVoucherRule({
    required this.kode,
    required this.discountType,
    required this.discountValue,
    this.minimalBelanja = 0,
    this.maksimalDiscount = 0,
    this.fixedPriceByProduct = const {},
  });

  factory LocalVoucherRule.fromServerMap(Map<String, dynamic> map) {
    double asDouble(dynamic v) =>
        v is num ? v.toDouble() : (double.tryParse(v?.toString() ?? '') ?? 0);
    int asInt(dynamic v) =>
        v is num ? v.toInt() : (int.tryParse(v?.toString() ?? '') ?? 0);

    final fixedMap = <int, double>{};
    final rawProds = map['products'];
    if (rawProds is List) {
      for (final p in rawProds) {
        if (p is Map) {
          final pid = asInt(p['dim_produk_id'] ?? p['id']);
          final hFix = asDouble(p['harga_fix']);
          if (pid > 0 && hFix >= 0) {
            fixedMap[pid] = hFix;
          }
        }
      }
    }

    return LocalVoucherRule(
      kode: (map['kode'] ?? '').toString().trim(),
      discountType: (map['discount_type'] ?? 'percentage').toString().trim(),
      discountValue: asDouble(map['discount_value']),
      minimalBelanja: asDouble(map['minimal_belanja']),
      maksimalDiscount: asDouble(map['maksimal_discount']),
      fixedPriceByProduct: fixedMap,
    );
  }
}

class LocalDiscountItemInput {
  final int rowId;
  final int produkId;
  final int qty;
  final double hpj;
  final double packageAddonHarga;
  final bool isFree;

  const LocalDiscountItemInput({
    required this.rowId,
    required this.produkId,
    required this.qty,
    required this.hpj,
    this.packageAddonHarga = 0,
    this.isFree = false,
  });

  double get gross => _round2(qty * hpj);
}

class LocalDiscountItemOutput {
  final int rowId;
  final double diskonPersen;
  final double diskonNominal;
  final double subtotal;
  final String diskonSource; // 'normal' | 'promo' | 'member' | 'voucher' | 'is_free'

  const LocalDiscountItemOutput({
    required this.rowId,
    required this.diskonPersen,
    required this.diskonNominal,
    required this.subtotal,
    required this.diskonSource,
  });
}

class LocalDiscountResult {
  final Map<int, LocalDiscountItemOutput> byRowId;
  final bool voucherValid;
  final String voucherReason;

  const LocalDiscountResult({
    required this.byRowId,
    this.voucherValid = true,
    this.voucherReason = '',
  });
}

class _DiscCandidate {
  final String source;
  final String type; // 'persen' | 'nominal' | 'fixed_price'
  final double diskonPersen;
  final double diskonNominal;
  final double nilai;

  const _DiscCandidate({
    required this.source,
    required this.type,
    required this.diskonPersen,
    required this.diskonNominal,
    required this.nilai,
  });
}

/// Pure-Dart 2-pass discount engine dengan parity penuh terhadap `applyDiskon()`
/// (`api/functions_sales.php`) & `buildPromoDiscountCandidates()` (`config/function.php`).
class LocalDiscountEngine {
  LocalDiscountEngine._();

  static LocalDiscountResult compute({
    required List<LocalDiscountItemInput> items,
    required Map<int, List<LocalPromoRule>> promosByProduct,
    required DateTime nowWib,
    double memberDiskonPersen = 0,
    LocalVoucherRule? voucher,
  }) {
    final outputs = <int, LocalDiscountItemOutput>{};
    final paidItems = <LocalDiscountItemInput>[];
    double grossTotal = 0;

    for (final it in items) {
      if (it.isFree) {
        outputs[it.rowId] = LocalDiscountItemOutput(
          rowId: it.rowId,
          diskonPersen: 100,
          diskonNominal: 0,
          subtotal: 0,
          diskonSource: 'is_free',
        );
        continue;
      }
      if (it.qty <= 0) {
        outputs[it.rowId] = LocalDiscountItemOutput(
          rowId: it.rowId,
          diskonPersen: 0,
          diskonNominal: 0,
          subtotal: _round2(it.qty * it.hpj),
          diskonSource: 'normal',
        );
        continue;
      }
      paidItems.add(it);
      grossTotal += it.gross;
    }
    grossTotal = _round2(grossTotal);

    if (paidItems.isEmpty) {
      final hasVoucher = voucher != null && voucher.kode.isNotEmpty;
      return LocalDiscountResult(
        byRowId: outputs,
        voucherValid: !hasVoucher,
        voucherReason: hasVoucher
            ? (items.isEmpty
                ? 'Keranjang belanja kosong'
                : 'Tidak ada item berbayar di keranjang')
            : '',
      );
    }

    // Validasi aturan voucher terhadap keranjang saat ini (minimal_belanja, fixed_price)
    LocalVoucherRule? activeVoucher = voucher;
    bool voucherReleased = false;
    String voucherReason = '';
    if (activeVoucher != null && activeVoucher.kode.isNotEmpty) {
      if (activeVoucher.minimalBelanja > 0 &&
          grossTotal < activeVoucher.minimalBelanja) {
        voucherReleased = true;
        voucherReason =
            'Minimal belanja Rp ${activeVoucher.minimalBelanja.toStringAsFixed(0)} untuk menggunakan voucher ini';
        activeVoucher = null;
      } else if (activeVoucher.discountType == 'fixed_price') {
        int matched = 0;
        bool hasBenefit = false;
        for (final it in paidItems) {
          final hFix = activeVoucher.fixedPriceByProduct[it.produkId];
          if (hFix == null) continue;
          matched++;
          final hpjDasar = math.max(0.0, it.hpj - math.max(0.0, it.packageAddonHarga));
          if (hpjDasar > hFix) hasBenefit = true;
        }
        if (matched < 1) {
          voucherReleased = true;
          voucherReason = 'Voucher tidak berlaku untuk produk di keranjang';
          activeVoucher = null;
        } else if (!hasBenefit) {
          voucherReleased = true;
          voucherReason =
              'Harga produk di keranjang sudah sama atau lebih murah dari harga fix voucher';
          activeVoucher = null;
        }
      }
    }

    final clampedMemberPct = memberDiskonPersen.clamp(0.0, 100.0);

    final voucherType = activeVoucher?.discountType ?? '';
    final voucherMaksimal = math.max(0.0, activeVoucher?.maksimalDiscount ?? 0);
    double voucherPersen = 0;
    double voucherNominalFixed = 0;
    double totalDiskonVoucher = 0;

    if (activeVoucher != null) {
      if (voucherType == 'percentage') {
        voucherPersen = activeVoucher.discountValue.clamp(0.0, 100.0);
        totalDiskonVoucher = grossTotal * (voucherPersen / 100.0);
      } else if (voucherType == 'fixed_price') {
        totalDiskonVoucher = 0;
      } else {
        voucherNominalFixed = math.max(0.0, activeVoucher.discountValue);
        totalDiskonVoucher = voucherNominalFixed;
      }
    }

    // ── Pass 1: pilih pemenang diskon per baris ──
    final bestByRow = <int, _DiscCandidate?>{};
    final voucherRows = <LocalDiscountItemInput>[];

    for (final it in paidItems) {
      final lineGross = it.gross;
      final candidates = <_DiscCandidate>[];

      // 1. Kandidat Promo aktif
      final rawPromos = promosByProduct[it.produkId] ?? const [];
      final activePromos = rawPromos.where((p) => p.isActiveAt(nowWib));
      final addonHarga = math.max(0.0, it.packageAddonHarga);
      final hpjDasar = math.max(0.0, it.hpj - addonHarga);

      for (final promo in activePromos) {
        final tipe = _normalizePromoType(
          promo.tipePromo,
          promo.diskonPersen,
          promo.diskonNominal,
          promo.hargaFix,
        );
        if (tipe == 'fixed_price') {
          final hFix = promo.hargaFix ?? 0;
          if (hFix > 0 && hpjDasar > hFix) {
            final nilai = math.min(lineGross, _round2((hpjDasar - hFix) * it.qty));
            if (nilai > 0) {
              candidates.add(_DiscCandidate(
                source: 'promo',
                type: 'fixed_price',
                diskonPersen: 0,
                diskonNominal: nilai,
                nilai: nilai,
              ));
            }
          }
        } else if (tipe == 'nominal') {
          final nom = math.max(0.0, promo.diskonNominal);
          if (nom > 0) {
            final nilai = math.min(lineGross, _round2(nom * it.qty));
            if (nilai > 0) {
              candidates.add(_DiscCandidate(
                source: 'promo',
                type: 'nominal',
                diskonPersen: 0,
                diskonNominal: nilai,
                nilai: nilai,
              ));
            }
          }
        } else {
          final pct = promo.diskonPersen.clamp(0.0, 100.0);
          if (pct > 0) {
            final nilai = math.min(lineGross, _round2(lineGross * (pct / 100.0)));
            if (nilai > 0) {
              candidates.add(_DiscCandidate(
                source: 'promo',
                type: 'persen',
                diskonPersen: pct,
                diskonNominal: 0,
                nilai: nilai,
              ));
            }
          }
        }
      }

      // 2. Kandidat Diskon Grup Member
      if (clampedMemberPct > 0) {
        candidates.add(_DiscCandidate(
          source: 'member',
          type: 'persen',
          diskonPersen: clampedMemberPct,
          diskonNominal: 0,
          nilai: lineGross * (clampedMemberPct / 100.0),
        ));
      }

      // 3. Kandidat Voucher
      if (activeVoucher != null) {
        if (voucherType == 'fixed_price') {
          final hFix = activeVoucher.fixedPriceByProduct[it.produkId];
          if (hFix != null) {
            final selisih = math.max(0.0, hpjDasar - math.max(0.0, hFix));
            final nilai = math.min(lineGross, _round2(selisih * it.qty));
            if (nilai > 0) {
              candidates.add(_DiscCandidate(
                source: 'voucher',
                type: 'fixed_price',
                diskonPersen: 0,
                diskonNominal: nilai,
                nilai: nilai,
              ));
            }
          }
        } else if (totalDiskonVoucher > 0 && grossTotal > 0) {
          if (voucherType == 'percentage') {
            candidates.add(_DiscCandidate(
              source: 'voucher',
              type: 'persen',
              diskonPersen: voucherPersen,
              diskonNominal: 0,
              nilai: lineGross * (voucherPersen / 100.0),
            ));
          } else {
            final nilai = totalDiskonVoucher * (lineGross / grossTotal);
            candidates.add(_DiscCandidate(
              source: 'voucher',
              type: 'nominal',
              diskonPersen: 0,
              diskonNominal: nilai,
              nilai: nilai,
            ));
          }
        }
      }

      _DiscCandidate? best;
      if (candidates.isNotEmpty) {
        candidates.sort((a, b) => b.nilai.compareTo(a.nilai));
        best = candidates.first;
      }

      bestByRow[it.rowId] = best;
      if (best != null && best.source == 'voucher') {
        voucherRows.add(it);
      }
    }

    // ── Pass 2: terapkan cap maksimal_discount voucher ──
    double grossVoucher = 0;
    double totalVoucherFinal = 0;
    double totalFixedPriceDiskon = 0;
    String voucherTypeFinal = voucherType;

    if (voucherRows.isNotEmpty) {
      for (final it in voucherRows) {
        grossVoucher += it.gross;
        if (voucherType == 'fixed_price') {
          totalFixedPriceDiskon += bestByRow[it.rowId]?.nilai ?? 0;
        }
      }

      if (voucherType == 'percentage') {
        totalVoucherFinal = grossVoucher * (voucherPersen / 100.0);
        if (voucherMaksimal > 0 && totalVoucherFinal > voucherMaksimal) {
          totalVoucherFinal = voucherMaksimal;
          voucherTypeFinal = 'capped';
        }
      } else if (voucherType == 'fixed_price') {
        if (voucherMaksimal > 0 && totalFixedPriceDiskon > voucherMaksimal) {
          totalVoucherFinal = voucherMaksimal;
          voucherTypeFinal = 'fixed_price_capped';
        } else {
          totalVoucherFinal = totalFixedPriceDiskon;
          voucherTypeFinal = 'fixed_price';
        }
      } else {
        totalVoucherFinal = voucherNominalFixed;
      }
    }

    final voucherRowIds = voucherRows.map((e) => e.rowId).toSet();

    for (final it in paidItems) {
      final lineGross = it.gross;
      final best = bestByRow[it.rowId];

      double finalPct = 0;
      double finalNom = 0;
      double subtotal = lineGross;
      String source = 'normal';

      if (best != null &&
          best.source == 'voucher' &&
          voucherRowIds.contains(it.rowId)) {
        source = 'voucher';
        if (voucherTypeFinal == 'percentage') {
          finalPct = voucherPersen.clamp(0.0, 100.0);
          finalNom = 0;
          subtotal = math.max(0.0, _round2(lineGross - (lineGross * (finalPct / 100.0))));
        } else if (voucherTypeFinal == 'fixed_price') {
          final d = math.min(lineGross, math.max(0.0, _round2(best.nilai)));
          finalPct = 0;
          finalNom = d;
          subtotal = math.max(0.0, _round2(lineGross - d));
        } else if (voucherTypeFinal == 'fixed_price_capped') {
          final porsi =
              totalFixedPriceDiskon > 0 ? (best.nilai / totalFixedPriceDiskon) : 0.0;
          final d = math.min(
            lineGross,
            math.max(0.0, (totalVoucherFinal * porsi).roundToDouble()),
          );
          finalPct = 0;
          finalNom = d;
          subtotal = math.max(0.0, _round2(lineGross - d));
        } else {
          final porsi = grossVoucher > 0 ? (lineGross / grossVoucher) : 0.0;
          final d = math.min(
            lineGross,
            math.max(0.0, _round2(totalVoucherFinal * porsi)),
          );
          finalPct = 0;
          finalNom = d;
          subtotal = math.max(0.0, _round2(lineGross - d));
        }
      } else if (best != null) {
        source = best.source;
        finalPct = best.type == 'persen' ? best.diskonPersen.clamp(0.0, 100.0) : 0;
        finalNom = (best.type == 'nominal' || best.type == 'fixed_price')
            ? math.min(lineGross, math.max(0.0, _round2(best.diskonNominal)))
            : 0;
        final effectiveNilai = best.type == 'persen'
            ? _round2(lineGross * (finalPct / 100.0))
            : math.min(lineGross, math.max(0.0, best.nilai));
        subtotal = math.max(0.0, _round2(lineGross - effectiveNilai));
      }

      outputs[it.rowId] = LocalDiscountItemOutput(
        rowId: it.rowId,
        diskonPersen: finalPct.clamp(0.0, 100.0),
        diskonNominal: finalNom.clamp(0.0, lineGross),
        subtotal: math.max(0.0, _round2(subtotal)),
        diskonSource: source,
      );
    }

    return LocalDiscountResult(
      byRowId: outputs,
      voucherValid: !voucherReleased,
      voucherReason: voucherReason,
    );
  }

  static String _normalizePromoType(
    String rawTipe,
    double pct,
    double nom,
    double? hargaFix,
  ) {
    final t = rawTipe.trim().toLowerCase();
    if (t == 'fixed_price' || t == 'harga_fix') return 'fixed_price';
    if (t == 'nominal') return 'nominal';
    if (t == 'percentage' || t == 'persen') {
      if (pct <= 0 && nom <= 0 && hargaFix != null && hargaFix > 0) {
        return 'fixed_price';
      }
      return 'percentage';
    }
    if (hargaFix != null && hargaFix > 0 && pct <= 0 && nom <= 0) {
      return 'fixed_price';
    }
    if (nom > 0 && pct <= 0) return 'nominal';
    return 'percentage';
  }
}

double _round2(double v) => double.parse(v.toStringAsFixed(2));
