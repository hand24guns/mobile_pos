/// Pure-Dart 2-pass discount engine — parity penuh dengan `applyDiskon()` &
/// `validateVoucherForCart()` di `api/functions_sales.php`.
class LocalPromoRule {
  final int promoId;
  final String nama;
  final String tglAwal;
  final String tglAkhir;
  final double diskonPersen;
  final double diskonNominal;

  const LocalPromoRule({
    required this.promoId,
    this.nama = '',
    required this.tglAwal,
    required this.tglAkhir,
    this.diskonPersen = 0.0,
    this.diskonNominal = 0.0,
  });

  factory LocalPromoRule.fromRow(Map<String, Object?> row) {
    return LocalPromoRule(
      promoId: (row['tr_promo_id'] as num?)?.toInt() ?? 0,
      nama: (row['nmpromo'] ?? '').toString(),
      tglAwal: (row['tgl_awal'] ?? '').toString(),
      tglAkhir: (row['tgl_akhir'] ?? '').toString(),
      diskonPersen: (row['diskon_persen'] as num?)?.toDouble() ?? 0.0,
      diskonNominal: (row['diskon_nominal'] as num?)?.toDouble() ?? 0.0,
    );
  }

  bool isActiveOnDate(String todaySqlDate) {
    final start = _extractDatePrefix(tglAwal);
    final end = _extractDatePrefix(tglAkhir);
    final today = _extractDatePrefix(todaySqlDate);
    if (start.isEmpty || end.isEmpty || today.isEmpty) return false;
    return today.compareTo(start) >= 0 && today.compareTo(end) <= 0;
  }

  static String _extractDatePrefix(String raw) {
    final trimmed = raw.trim();
    return trimmed.length >= 10 ? trimmed.substring(0, 10) : trimmed;
  }
}

/// Metadata voucher hasil validasi online `validateVoucherOffline`.
class LocalVoucherMeta {
  final int voucherId;
  final String kode;
  final String type;
  final String discountType; // 'percentage' | 'nominal' / 'fixed'
  final double discountValue;
  final double minimalBelanja;
  final double maksimalDiscount;
  final String tglAwal;
  final String tglAkhir;
  final int usageLimit;
  final int usageCount;
  final String deskripsi;

  const LocalVoucherMeta({
    this.voucherId = 0,
    required this.kode,
    this.type = 'automatic',
    required this.discountType,
    required this.discountValue,
    this.minimalBelanja = 0.0,
    this.maksimalDiscount = 0.0,
    this.tglAwal = '',
    this.tglAkhir = '',
    this.usageLimit = 0,
    this.usageCount = 0,
    this.deskripsi = '',
  });

  bool get isPercentage => discountType.trim().toLowerCase() == 'percentage';

  factory LocalVoucherMeta.fromJson(Map<String, dynamic> json) {
    return LocalVoucherMeta(
      voucherId: _parseInt(json['tr_voucher_id']),
      kode: (json['kode'] ?? '').toString().trim(),
      type: (json['type'] ?? 'automatic').toString(),
      discountType: (json['discount_type'] ?? 'percentage').toString(),
      discountValue: _parseDouble(json['discount_value']),
      minimalBelanja: _parseDouble(json['minimal_belanja']),
      maksimalDiscount: _parseDouble(json['maksimal_discount']),
      tglAwal: (json['tgl_awal'] ?? '').toString(),
      tglAkhir: (json['tgl_akhir'] ?? '').toString(),
      usageLimit: _parseInt(json['usage_limit']),
      usageCount: _parseInt(json['usage_count']),
      deskripsi: (json['deskripsi'] ?? '').toString(),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'tr_voucher_id': voucherId,
      'kode': kode,
      'type': type,
      'discount_type': discountType,
      'discount_value': discountValue,
      'minimal_belanja': minimalBelanja,
      'maksimal_discount': maksimalDiscount,
      'tgl_awal': tglAwal,
      'tgl_akhir': tglAkhir,
      'usage_limit': usageLimit,
      'usage_count': usageCount,
      'deskripsi': deskripsi,
    };
  }

  static int _parseInt(dynamic v) =>
      v is num ? v.toInt() : (int.tryParse(v?.toString() ?? '') ?? 0);

  static double _parseDouble(dynamic v) =>
      v is num ? v.toDouble() : (double.tryParse(v?.toString() ?? '') ?? 0.0);
}

class LocalVoucherValidationResult {
  final bool valid;
  final String error;

  const LocalVoucherValidationResult({
    required this.valid,
    this.error = '',
  });
}

class LocalDiscountLineInput {
  final int id;
  final int dimProdukId;
  final int qty;
  final double hpj;
  final double subtotal;
  final bool isFree;
  final double diskonPersen;
  final double diskonNominal;
  final String diskonSource;

  const LocalDiscountLineInput({
    required this.id,
    required this.dimProdukId,
    required this.qty,
    required this.hpj,
    double? subtotal,
    this.isFree = false,
    this.diskonPersen = 0.0,
    this.diskonNominal = 0.0,
    this.diskonSource = 'normal',
  }) : subtotal = subtotal ?? (isFree ? 0.0 : qty * hpj);
}

class LocalDiscountLineResult {
  final int id;
  final int dimProdukId;
  final int qty;
  final double hpj;
  final double gross;
  final double diskonPersen;
  final double diskonNominal;
  final double subtotal;
  final bool isFree;
  final String diskonSource;

  const LocalDiscountLineResult({
    required this.id,
    required this.dimProdukId,
    required this.qty,
    required this.hpj,
    required this.gross,
    required this.diskonPersen,
    required this.diskonNominal,
    required this.subtotal,
    required this.isFree,
    required this.diskonSource,
  });
}

class LocalDiscountResult {
  final List<LocalDiscountLineResult> lines;
  final bool voucherValid;
  final bool voucherRemoved;
  final String voucherReason;
  final String activeVoucherKode;
  final double paidGross;

  const LocalDiscountResult({
    required this.lines,
    required this.voucherValid,
    required this.voucherRemoved,
    required this.voucherReason,
    required this.activeVoucherKode,
    required this.paidGross,
  });
}

class _DiscountCandidate {
  final String source; // 'promo' | 'member' | 'voucher'
  final String type; // 'persen' | 'nominal'
  final double diskonPersen;
  final double diskonNominal;
  final double nilai;

  const _DiscountCandidate({
    required this.source,
    required this.type,
    required this.diskonPersen,
    required this.diskonNominal,
    required this.nilai,
  });
}

class LocalDiscountEngine {
  LocalDiscountEngine._();

  /// Re-validasi syarat lokal voucher (periode tanggal, batas penggunaan,
  /// keberadaan item berbayar, dan `minimal_belanja`).
  ///
  /// Parity dengan `validateVoucherForCart()` di `api/functions_sales.php`.
  static LocalVoucherValidationResult validateVoucherLocally({
    required LocalVoucherMeta voucher,
    required double paidGross,
    required bool hasPaidItems,
    required String todaySqlDate,
  }) {
    if (voucher.kode.trim().isEmpty) {
      return const LocalVoucherValidationResult(
        valid: false,
        error: 'Kode voucher kosong',
      );
    }

    final today = _extractDatePrefix(todaySqlDate);
    final start = _extractDatePrefix(voucher.tglAwal);
    final end = _extractDatePrefix(voucher.tglAkhir);
    if (start.isNotEmpty && end.isNotEmpty && today.isNotEmpty) {
      if (today.compareTo(start) < 0 || today.compareTo(end) > 0) {
        return const LocalVoucherValidationResult(
          valid: false,
          error: 'Voucher sudah tidak berlaku',
        );
      }
    }

    if (voucher.usageLimit > 0 && voucher.usageCount >= voucher.usageLimit) {
      return const LocalVoucherValidationResult(
        valid: false,
        error: 'Voucher melebihi batas penggunaan',
      );
    }

    if (!hasPaidItems) {
      return const LocalVoucherValidationResult(
        valid: false,
        error: 'Belum ada produk',
      );
    }

    if (paidGross <= 0) {
      return const LocalVoucherValidationResult(
        valid: false,
        error: 'Voucher tidak dapat digunakan untuk transaksi ini',
      );
    }

    if (voucher.minimalBelanja > 0 && paidGross < voucher.minimalBelanja) {
      final minBelanja = formatIdrInteger(voucher.minimalBelanja);
      return LocalVoucherValidationResult(
        valid: false,
        error:
            'Minimal belanja Rp $minBelanja untuk menggunakan voucher ini',
      );
    }

    return const LocalVoucherValidationResult(valid: true);
  }

  /// Jalankan algoritma diskon 2-pass yang identik dengan `applyDiskon()` di
  /// `api/functions_sales.php`:
  /// - Item gratis (`isFree`) selalu berlabel `diskon_source = 'is_free'`,
  ///   `diskon_persen = 100`, `diskon_nominal = 0`, `subtotal = 0`, dan tidak
  ///   dihitung dalam `grossTotal` voucher.
  /// - Baris retur (`qty <= 0`) mempertahankan nilai historisnya.
  /// - Pass 1 memilih diskon terbesar per item antara `promo`, `member`, dan
  ///   `voucher` (urutan tie-break stabil: `promo > member > voucher`).
  /// - Pass 2 menerapkan cap `maksimal_discount` untuk voucher persentase atau
  ///   alokasi proporsional untuk voucher nominal pada kelompok item yang
  ///   memakai voucher (`itemPakaiVoucher`).
  static LocalDiscountResult applyDiscounts({
    required List<LocalDiscountLineInput> items,
    required Map<int, List<LocalPromoRule>> promosByProductId,
    required double memberDiskonPersen,
    LocalVoucherMeta? voucher,
    required String todaySqlDate,
  }) {
    final paidItems = <LocalDiscountLineInput>[];
    final freeItems = <LocalDiscountLineInput>[];
    double grossTotal = 0.0;

    for (final item in items) {
      if (item.isFree) {
        freeItems.add(item);
        continue;
      }
      if (item.qty <= 0) {
        continue;
      }
      grossTotal += item.qty * item.hpj;
      paidItems.add(item);
    }

    final hasRequestedVoucher =
        voucher != null && voucher.kode.trim().isNotEmpty;

    if (paidItems.isEmpty) {
      final results = items.map((item) {
        final lineGross = item.qty * item.hpj;
        if (item.isFree) {
          return LocalDiscountLineResult(
            id: item.id,
            dimProdukId: item.dimProdukId,
            qty: item.qty,
            hpj: item.hpj,
            gross: lineGross,
            diskonPersen: 100.0,
            diskonNominal: 0.0,
            subtotal: 0.0,
            isFree: true,
            diskonSource: 'is_free',
          );
        }
        return LocalDiscountLineResult(
          id: item.id,
          dimProdukId: item.dimProdukId,
          qty: item.qty,
          hpj: item.hpj,
          gross: lineGross,
          diskonPersen: item.diskonPersen,
          diskonNominal: item.diskonNominal,
          subtotal: item.subtotal,
          isFree: false,
          diskonSource: item.diskonSource,
        );
      }).toList();

      return LocalDiscountResult(
        lines: results,
        voucherValid: !hasRequestedVoucher,
        voucherRemoved: hasRequestedVoucher,
        voucherReason: !hasRequestedVoucher
            ? ''
            : (freeItems.isEmpty
                ? 'Keranjang belanja kosong'
                : 'Tidak ada item berbayar di keranjang'),
        activeVoucherKode: '',
        paidGross: 0.0,
      );
    }

    // Validasi voucher (periode, limit, minimal belanja)
    bool voucherDilepas = false;
    String voucherReason = '';
    LocalVoucherMeta? activeVoucher = hasRequestedVoucher ? voucher : null;

    if (activeVoucher != null) {
      final check = validateVoucherLocally(
        voucher: activeVoucher,
        paidGross: grossTotal,
        hasPaidItems: true,
        todaySqlDate: todaySqlDate,
      );
      if (!check.valid) {
        activeVoucher = null;
        voucherDilepas = true;
        voucherReason = check.error;
      }
    }

    final diskonMember = memberDiskonPersen > 0 ? memberDiskonPersen : 0.0;

    // Parameter voucher aktif
    String voucherType = '';
    double voucherPersen = 0.0;
    double voucherNominalFixed = 0.0;
    double voucherMaksimal = 0.0;
    double totalDiskonVoucher = 0.0;

    if (activeVoucher != null) {
      voucherType = activeVoucher.isPercentage ? 'percentage' : 'nominal';
      voucherMaksimal = activeVoucher.maksimalDiscount;
      if (voucherType == 'percentage') {
        voucherPersen = activeVoucher.discountValue;
        totalDiskonVoucher = grossTotal * (voucherPersen / 100.0);
      } else {
        voucherNominalFixed = activeVoucher.discountValue;
        totalDiskonVoucher = voucherNominalFixed;
      }
    }

    // ── Pass 1: tentukan pemenang diskon terbaik per item berbayar ──
    final bestById = <int, _DiscountCandidate?>{};
    final itemPakaiVoucherIds = <int>{};
    double grossVoucher = 0.0;

    for (final item in paidItems) {
      final gross = item.qty * item.hpj;
      final candidates = <_DiscountCandidate>[];

      // 1. Promo produk aktif (LIMIT 1 ordered by tr_promo_id ASC)
      final promo = _findFirstActivePromo(
        promosByProductId[item.dimProdukId],
        todaySqlDate,
      );
      if (promo != null) {
        if (promo.diskonPersen > 0) {
          candidates.add(
            _DiscountCandidate(
              source: 'promo',
              type: 'persen',
              diskonPersen: promo.diskonPersen,
              diskonNominal: 0.0,
              nilai: gross * (promo.diskonPersen / 100.0),
            ),
          );
        } else if (promo.diskonNominal > 0) {
          candidates.add(
            _DiscountCandidate(
              source: 'promo',
              type: 'nominal',
              diskonPersen: 0.0,
              diskonNominal: promo.diskonNominal,
              nilai: promo.diskonNominal * item.qty,
            ),
          );
        }
      }

      // 2. Diskon grup member
      if (diskonMember > 0) {
        candidates.add(
          _DiscountCandidate(
            source: 'member',
            type: 'persen',
            diskonPersen: diskonMember,
            diskonNominal: 0.0,
            nilai: gross * (diskonMember / 100.0),
          ),
        );
      }

      // 3. Diskon voucher
      if (totalDiskonVoucher > 0 && grossTotal > 0) {
        if (voucherType == 'percentage') {
          candidates.add(
            _DiscountCandidate(
              source: 'voucher',
              type: 'persen',
              diskonPersen: voucherPersen,
              diskonNominal: 0.0,
              nilai: gross * (voucherPersen / 100.0),
            ),
          );
        } else {
          final nilaiVoucherItem = totalDiskonVoucher * (gross / grossTotal);
          candidates.add(
            _DiscountCandidate(
              source: 'voucher',
              type: 'nominal',
              diskonPersen: 0.0,
              diskonNominal: nilaiVoucherItem,
              nilai: nilaiVoucherItem,
            ),
          );
        }
      }

      // Pilih pemenang dengan strict '>' agar tie-break stabil mengikuti urutan
      // promo > member > voucher (parity PHP 8 stable usort descending).
      _DiscountCandidate? best;
      for (final cand in candidates) {
        if (best == null || cand.nilai > best.nilai) {
          best = cand;
        }
      }

      bestById[item.id] = best;
      if (best != null && best.source == 'voucher') {
        itemPakaiVoucherIds.add(item.id);
        grossVoucher += gross;
      }
    }

    // ── Pass 2: terapkan cap maksimal_discount voucher ──
    double totalVoucherFinal = 0.0;
    String voucherTypeFinal = voucherType;

    if (itemPakaiVoucherIds.isNotEmpty) {
      if (voucherType == 'percentage') {
        totalVoucherFinal = grossVoucher * (voucherPersen / 100.0);
        if (voucherMaksimal > 0 && totalVoucherFinal > voucherMaksimal) {
          totalVoucherFinal = voucherMaksimal;
          voucherTypeFinal = 'capped';
        }
      } else {
        totalVoucherFinal = voucherNominalFixed;
      }
    }

    // Susun hasil final sesuai urutan baris asli
    final finalLines = <LocalDiscountLineResult>[];
    for (final item in items) {
      final gross = item.qty * item.hpj;

      if (item.isFree) {
        finalLines.add(
          LocalDiscountLineResult(
            id: item.id,
            dimProdukId: item.dimProdukId,
            qty: item.qty,
            hpj: item.hpj,
            gross: gross,
            diskonPersen: 100.0,
            diskonNominal: 0.0,
            subtotal: 0.0,
            isFree: true,
            diskonSource: 'is_free',
          ),
        );
        continue;
      }

      if (item.qty <= 0) {
        finalLines.add(
          LocalDiscountLineResult(
            id: item.id,
            dimProdukId: item.dimProdukId,
            qty: item.qty,
            hpj: item.hpj,
            gross: gross,
            diskonPersen: item.diskonPersen,
            diskonNominal: item.diskonNominal,
            subtotal: item.subtotal,
            isFree: false,
            diskonSource: item.diskonSource,
          ),
        );
        continue;
      }

      final best = bestById[item.id];
      String diskonSource;
      double finalDiskonPersen;
      double finalDiskonNominal;
      double subtotal;

      if (best != null &&
          best.source == 'voucher' &&
          itemPakaiVoucherIds.contains(item.id)) {
        diskonSource = 'voucher';
        if (voucherTypeFinal == 'percentage') {
          finalDiskonPersen = voucherPersen;
          finalDiskonNominal = 0.0;
          subtotal = gross - (gross * (voucherPersen / 100.0));
        } else {
          final porsi = grossVoucher > 0 ? (gross / grossVoucher) : 0.0;
          final diskonItem = totalVoucherFinal * porsi;
          finalDiskonPersen = 0.0;
          finalDiskonNominal = diskonItem;
          subtotal = gross - diskonItem;
        }
      } else if (best != null) {
        diskonSource = best.source;
        finalDiskonPersen = best.type == 'persen' ? best.diskonPersen : 0.0;
        finalDiskonNominal = best.type == 'nominal' ? best.diskonNominal : 0.0;
        subtotal = gross - best.nilai;
      } else {
        diskonSource = 'normal';
        finalDiskonPersen = 0.0;
        finalDiskonNominal = 0.0;
        subtotal = gross;
      }

      finalLines.add(
        LocalDiscountLineResult(
          id: item.id,
          dimProdukId: item.dimProdukId,
          qty: item.qty,
          hpj: item.hpj,
          gross: gross,
          diskonPersen: finalDiskonPersen,
          diskonNominal: finalDiskonNominal,
          subtotal: subtotal,
          isFree: false,
          diskonSource: diskonSource,
        ),
      );
    }

    return LocalDiscountResult(
      lines: finalLines,
      voucherValid: !voucherDilepas,
      voucherRemoved: voucherDilepas,
      voucherReason: voucherReason,
      activeVoucherKode: activeVoucher?.kode ?? '',
      paidGross: grossTotal,
    );
  }

  static LocalPromoRule? _findFirstActivePromo(
    List<LocalPromoRule>? rules,
    String todaySqlDate,
  ) {
    if (rules == null || rules.isEmpty) return null;
    LocalPromoRule? winner;
    for (final rule in rules) {
      if (!rule.isActiveOnDate(todaySqlDate)) continue;
      if (winner == null || rule.promoId < winner.promoId) {
        winner = rule;
      }
    }
    return winner;
  }

  static String _extractDatePrefix(String raw) {
    final trimmed = raw.trim();
    return trimmed.length >= 10 ? trimmed.substring(0, 10) : trimmed;
  }

  /// Format angka bulat dengan pemisah ribuan `.` (parity PHP `number_format($v, 0, ',', '.')`).
  static String formatIdrInteger(double value) {
    final negative = value < 0;
    final digits = value.abs().round().toString();
    final sb = StringBuffer();
    for (int i = 0; i < digits.length; i++) {
      final posFromEnd = digits.length - i;
      if (i > 0 && posFromEnd % 3 == 0) {
        sb.write('.');
      }
      sb.write(digits[i]);
    }
    return negative ? '-${sb.toString()}' : sb.toString();
  }
}
