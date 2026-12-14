import 'dart:math' as math;
import 'local_discount_engine.dart';

/// Konfigurasi Loyalty Point outlet (dibaca dari `local_store_config.loyalty_config_json`
/// atau respons live server `getMemberLoyaltyStatus`).
class LocalLoyaltyConfig {
  final bool isActive;
  final bool canEarn;
  final bool canRedeem;
  final double earnNominalPerPoint;
  final double redeemValuePerPoint;
  final bool allowRedeemWithPromo;
  final bool allowRedeemWithVoucher;
  final bool allowRedeemWithMemberDisc;
  final String expiryMode;
  final int expiryMonths;

  const LocalLoyaltyConfig({
    this.isActive = false,
    this.canEarn = false,
    this.canRedeem = false,
    this.earnNominalPerPoint = 0.0,
    this.redeemValuePerPoint = 0.0,
    this.allowRedeemWithPromo = false,
    this.allowRedeemWithVoucher = false,
    this.allowRedeemWithMemberDisc = false,
    this.expiryMode = 'never',
    this.expiryMonths = 0,
  });

  factory LocalLoyaltyConfig.fromMap(Map<String, dynamic>? map) {
    if (map == null || map.isEmpty) {
      return const LocalLoyaltyConfig();
    }
    final isActive = _parseBool(map['is_active']);
    final canRedeem = _parseBool(map['redeem_enabled_in_setting']) ||
        _parseBool(map['can_redeem']);
    return LocalLoyaltyConfig(
      isActive: isActive,
      canEarn: _parseBool(map['can_earn']),
      canRedeem: canRedeem,
      earnNominalPerPoint: _parseDouble(map['earn_nominal_per_point']),
      redeemValuePerPoint: _parseDouble(map['redeem_value_per_point']),
      allowRedeemWithPromo: _parseBool(map['allow_redeem_with_promo']),
      allowRedeemWithVoucher: _parseBool(map['allow_redeem_with_voucher']),
      allowRedeemWithMemberDisc:
          _parseBool(map['allow_redeem_with_member_disc']),
      expiryMode: (map['expiry_mode'] ?? 'never').toString(),
      expiryMonths: _parseInt(map['expiry_months']),
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'is_active': isActive,
      'can_earn': canEarn,
      'can_redeem': canRedeem,
      'redeem_enabled_in_setting': canRedeem,
      'earn_nominal_per_point': earnNominalPerPoint,
      'redeem_value_per_point': redeemValuePerPoint,
      'allow_redeem_with_promo': allowRedeemWithPromo ? 1 : 0,
      'allow_redeem_with_voucher': allowRedeemWithVoucher ? 1 : 0,
      'allow_redeem_with_member_disc': allowRedeemWithMemberDisc ? 1 : 0,
      'expiry_mode': expiryMode,
      'expiry_months': expiryMonths,
    };
  }

  static bool _parseBool(dynamic v) =>
      v == true || v == 1 || v == '1' || v == 'true';

  static int _parseInt(dynamic v) =>
      v is num ? v.toInt() : (int.tryParse(v?.toString() ?? '') ?? 0);

  static double _parseDouble(dynamic v) =>
      v is num ? v.toDouble() : (double.tryParse(v?.toString() ?? '') ?? 0.0);
}

class LocalLoyaltyCartLine {
  final int qty;
  final double hpj;
  final double subtotal;
  final bool isFree;
  final String diskonSource;

  const LocalLoyaltyCartLine({
    required this.qty,
    required this.hpj,
    required this.subtotal,
    this.isFree = false,
    this.diskonSource = 'normal',
  });
}

class LocalEarnPointsResult {
  final double eligibleEarnNominal;
  final int pointsEarned;

  const LocalEarnPointsResult({
    required this.eligibleEarnNominal,
    required this.pointsEarned,
  });
}

class LocalLoyaltyEvaluation {
  final bool isActive;
  final bool canEarn;
  final bool canRedeem;
  final bool redeemEnabledInSetting;
  final double earnNominalPerPoint;
  final double redeemValuePerPoint;
  final bool allowRedeemWithPromo;
  final bool allowRedeemWithVoucher;
  final bool allowRedeemWithMemberDisc;
  final String expiryMode;
  final int expiryMonths;
  final int bpId;
  final int memberPoints;
  final bool hasItems;
  final bool isRetur;
  final bool hasVoucher;
  final double gross;
  final double diskonItem;
  final double paidSubtotal;
  final double eligibleRedeemSubtotal;
  final int maxRedeemPoints;
  final double maxRedeemNominal;
  final String redeemBlockReason;
  final String redeemPolicyNote;

  // Hasil resolve redeem + estimasi earn
  final bool valid;
  final int redeemPoints;
  final double redeemDiscount;
  final bool adjusted;
  final String reason;
  final double eligibleEarnNominal;
  final int pointsEarned;

  const LocalLoyaltyEvaluation({
    required this.isActive,
    required this.canEarn,
    required this.canRedeem,
    required this.redeemEnabledInSetting,
    required this.earnNominalPerPoint,
    required this.redeemValuePerPoint,
    required this.allowRedeemWithPromo,
    required this.allowRedeemWithVoucher,
    required this.allowRedeemWithMemberDisc,
    required this.expiryMode,
    required this.expiryMonths,
    required this.bpId,
    required this.memberPoints,
    required this.hasItems,
    required this.isRetur,
    required this.hasVoucher,
    required this.gross,
    required this.diskonItem,
    required this.paidSubtotal,
    required this.eligibleRedeemSubtotal,
    required this.maxRedeemPoints,
    required this.maxRedeemNominal,
    required this.redeemBlockReason,
    required this.redeemPolicyNote,
    required this.valid,
    required this.redeemPoints,
    required this.redeemDiscount,
    required this.adjusted,
    required this.reason,
    required this.eligibleEarnNominal,
    required this.pointsEarned,
  });

  /// Format identik dengan objek `loyalty` pada respons `getSummary` /
  /// `getMemberLoyaltyStatus` agar langsung kompatibel dengan
  /// `PenjualanNotifier.updateLoyaltyStatus()`.
  Map<String, dynamic> toLoyaltyMap() {
    return {
      'is_active': isActive,
      'can_earn': canEarn,
      'can_redeem': canRedeem,
      'redeem_enabled_in_setting': redeemEnabledInSetting,
      'earn_nominal_per_point': earnNominalPerPoint,
      'redeem_value_per_point': redeemValuePerPoint,
      'allow_redeem_with_promo': allowRedeemWithPromo ? 1 : 0,
      'allow_redeem_with_voucher': allowRedeemWithVoucher ? 1 : 0,
      'allow_redeem_with_member_disc': allowRedeemWithMemberDisc ? 1 : 0,
      'expiry_mode': expiryMode,
      'expiry_months': expiryMonths,
      'bp_id': bpId,
      'member_points': memberPoints,
      'has_items': hasItems,
      'is_retur': isRetur,
      'has_voucher': hasVoucher,
      'gross': gross,
      'diskon_item': diskonItem,
      'paid_subtotal': paidSubtotal,
      'eligible_redeem_subtotal': eligibleRedeemSubtotal,
      'max_redeem_points': maxRedeemPoints,
      'max_redeem_nominal': maxRedeemNominal,
      'redeem_block_reason': redeemBlockReason,
      'redeem_policy_note': redeemPolicyNote,
      'valid': valid,
      'redeem_points': redeemPoints,
      'redeem_discount': redeemDiscount,
      'adjusted': adjusted,
      'reason': reason,
      'eligible_earn_nominal': eligibleEarnNominal,
      'points_earned': pointsEarned,
    };
  }
}

/// Pure-Dart estimator loyalty point lokal.
///
/// Parity penuh dengan:
/// - `evaluateCartLoyaltyEligibility()` (`config/function.php`)
/// - `offlineEvaluateItemsLoyaltyEligibility()` (`api/penjualan/OfflineSyncHandler.php`)
/// - `calculateEarnLoyaltyPoints()` (`config/function.php`)
/// - `resolveLoyaltyPointsForCart()` (`config/function.php`)
class LocalLoyaltyEstimator {
  LocalLoyaltyEstimator._();

  /// Hitung estimasi `points_earned` lokal dari `paidSubtotal - redeemDiscount`.
  /// Ongkir, item gratis (`is_free`), dan retur dikecualikan.
  static LocalEarnPointsResult calculateEarnPoints({
    required LocalLoyaltyConfig config,
    required double paidSubtotal,
    required double redeemDiscountNominal,
    required int memberId,
    bool isRetur = false,
  }) {
    if (!config.isActive ||
        !config.canEarn ||
        memberId <= 0 ||
        isRetur ||
        paidSubtotal <= 0) {
      return const LocalEarnPointsResult(
        eligibleEarnNominal: 0.0,
        pointsEarned: 0,
      );
    }

    final eligible =
        math.max(0.0, _round2(paidSubtotal - redeemDiscountNominal));
    final earnNominal = config.earnNominalPerPoint;
    final points = (earnNominal > 0 && eligible > 0)
        ? ((eligible + 0.00001) / earnNominal).floor()
        : 0;

    return LocalEarnPointsResult(
      eligibleEarnNominal: eligible,
      pointsEarned: points < 0 ? 0 : points,
    );
  }

  /// Evaluasi kelayakan redeem (menghormati 3 flag double-discount:
  /// `allow_redeem_with_promo`, `allow_redeem_with_voucher`,
  /// `allow_redeem_with_member_disc`), sesuaikan `requestedRedeemPoints`,
  /// dan hitung estimasi `points_earned`.
  static LocalLoyaltyEvaluation evaluate({
    required List<LocalLoyaltyCartLine> items,
    required LocalLoyaltyConfig config,
    required int memberId,
    required int memberPoints,
    String voucherKode = '',
    String returSource = '',
    int requestedRedeemPoints = 0,
    bool strict = false,
  }) {
    final cleanVoucher = voucherKode.trim();
    final cleanRetur = returSource.trim();

    double grossTotal = 0.0;
    double diskonItemTotal = 0.0;
    double paidSubtotal = 0.0;
    double eligibleRedeemSub = 0.0;
    bool hasItems = false;
    bool hasNegativeQty = false;
    bool hasVoucherSourceRow = false;
    bool hasBlockedPromoRow = false;
    bool hasBlockedMemberRow = false;

    for (final row in items) {
      hasItems = true;
      final qty = row.qty;
      final hpj = row.hpj;
      final subtotal = row.subtotal;
      final isFree = row.isFree;
      final source = row.diskonSource.trim().toLowerCase();

      if (qty < 0) {
        hasNegativeQty = true;
      }

      final lineGross = qty * hpj;
      grossTotal += lineGross;
      diskonItemTotal += (lineGross - subtotal);

      if (isFree || source == 'is_free') {
        continue;
      }

      if (subtotal > 0) {
        paidSubtotal += subtotal;
      }

      if (source == 'voucher') {
        hasVoucherSourceRow = true;
      }

      if (qty > 0 && subtotal > 0) {
        if (source == 'promo') {
          if (config.allowRedeemWithPromo) {
            eligibleRedeemSub += subtotal;
          } else {
            hasBlockedPromoRow = true;
          }
        } else if (source == 'member') {
          if (config.allowRedeemWithMemberDisc) {
            eligibleRedeemSub += subtotal;
          } else {
            hasBlockedMemberRow = true;
          }
        } else if (source == 'voucher') {
          if (config.allowRedeemWithVoucher) {
            eligibleRedeemSub += subtotal;
          }
        } else {
          eligibleRedeemSub += subtotal;
        }
      }
    }

    final isRetur = cleanRetur.isNotEmpty || hasNegativeQty;
    final hasVoucherApplied = cleanVoucher.isNotEmpty || hasVoucherSourceRow;
    final safeMemberPoints =
        (config.isActive && memberId > 0) ? math.max(0, memberPoints) : 0;

    bool canRedeem = false;
    String redeemBlockReason = '';
    String redeemPolicyNote = '';

    if (!config.isActive) {
      eligibleRedeemSub = 0.0;
      redeemBlockReason = 'Loyalty point tidak aktif untuk store ini.';
    } else if (isRetur) {
      eligibleRedeemSub = 0.0;
      redeemBlockReason =
          'Redeem & earn point tidak berlaku pada transaksi retur.';
    } else if (memberId <= 0) {
      eligibleRedeemSub = 0.0;
      redeemBlockReason =
          'Pilih member terlebih dahulu untuk menggunakan point.';
    } else if (!hasItems || paidSubtotal <= 0) {
      eligibleRedeemSub = 0.0;
      redeemBlockReason = 'Keranjang belum memiliki item berbayar.';
    } else if (!config.canRedeem) {
      eligibleRedeemSub = 0.0;
      redeemBlockReason =
          'Fitur redeem point belum diaktifkan pada pengaturan loyalty.';
    } else if (hasVoucherApplied && !config.allowRedeemWithVoucher) {
      eligibleRedeemSub = 0.0;
      redeemBlockReason =
          'Redeem point tidak dapat digabung dengan voucher sesuai kebijakan organisasi.';
    } else if (eligibleRedeemSub <= 0) {
      final reasons = <String>[];
      if (hasBlockedPromoRow) reasons.add('item promo');
      if (hasBlockedMemberRow) reasons.add('diskon grup member');
      redeemBlockReason = reasons.isNotEmpty
          ? 'Redeem point tidak dapat digabung dengan ${reasons.join(' dan ')}.'
          : 'Tidak ada item yang memenuhi syarat redeem point.';
    } else {
      canRedeem = true;
      final notes = <String>[];
      if (hasBlockedPromoRow) notes.add('item promo');
      if (hasBlockedMemberRow) notes.add('item diskon grup member');
      if (notes.isNotEmpty) {
        redeemPolicyNote =
            'Sebagian item (${notes.join(' & ')}) dikecualikan dari batas maksimal redeem.';
      }
    }

    final redeemValPerPt = config.redeemValuePerPoint;
    int maxRedeemPoints = 0;
    double maxRedeemNominal = 0.0;

    if (canRedeem &&
        redeemValPerPt > 0 &&
        safeMemberPoints > 0 &&
        eligibleRedeemSub > 0) {
      final maxByCart = ((eligibleRedeemSub + 0.00001) / redeemValPerPt).floor();
      maxRedeemPoints = math.max(0, math.min(safeMemberPoints, maxByCart));
      maxRedeemNominal = _round2(maxRedeemPoints * redeemValPerPt);
    }

    if (canRedeem && safeMemberPoints <= 0) {
      redeemBlockReason = 'Saldo point aktif member 0.';
    } else if (canRedeem && maxRedeemPoints <= 0) {
      final rateLabel = LocalDiscountEngine.formatIdrInteger(redeemValPerPt);
      redeemBlockReason =
          'Subtotal item eligible lebih kecil dari nilai tukar 1 point (Rp $rateLabel).';
    }

    final effectiveCanRedeem = canRedeem && maxRedeemPoints > 0;

    // ── Resolve requested redeem points (parity resolveLoyaltyPointsForCart) ──
    final requested = requestedRedeemPoints < 0 ? 0 : requestedRedeemPoints;
    int redeemPoints = 0;
    double redeemDiscount = 0.0;
    bool adjusted = false;
    String reason = '';
    bool valid = true;

    if (requested > 0) {
      if (!config.isActive || !effectiveCanRedeem || maxRedeemPoints <= 0) {
        reason = redeemBlockReason.isNotEmpty
            ? redeemBlockReason
            : 'Redeem point tidak dapat digunakan untuk transaksi ini.';
        if (strict) {
          valid = false;
        } else {
          adjusted = true;
        }
      } else if (requested > maxRedeemPoints) {
        if (strict) {
          valid = false;
          reason =
              'Jumlah redeem ($requested poin) melebihi batas maksimal ($maxRedeemPoints poin).';
        } else {
          redeemPoints = maxRedeemPoints;
          redeemDiscount = _round2(redeemPoints * redeemValPerPt);
          adjusted = true;
          reason =
              'Redeem point disesuaikan menjadi $redeemPoints poin karena perubahan keranjang.';
        }
      } else {
        redeemPoints = requested;
        redeemDiscount = _round2(redeemPoints * redeemValPerPt);
      }
    }

    final earnInfo = calculateEarnPoints(
      config: config,
      paidSubtotal: _round2(paidSubtotal),
      redeemDiscountNominal: redeemDiscount,
      memberId: memberId,
      isRetur: isRetur,
    );

    return LocalLoyaltyEvaluation(
      isActive: config.isActive,
      canEarn: config.canEarn,
      canRedeem: effectiveCanRedeem,
      redeemEnabledInSetting: config.canRedeem,
      earnNominalPerPoint: config.earnNominalPerPoint,
      redeemValuePerPoint: redeemValPerPt,
      allowRedeemWithPromo: config.allowRedeemWithPromo,
      allowRedeemWithVoucher: config.allowRedeemWithVoucher,
      allowRedeemWithMemberDisc: config.allowRedeemWithMemberDisc,
      expiryMode: config.expiryMode,
      expiryMonths: config.expiryMonths,
      bpId: memberId,
      memberPoints: safeMemberPoints,
      hasItems: hasItems,
      isRetur: isRetur,
      hasVoucher: hasVoucherApplied,
      gross: _round2(grossTotal),
      diskonItem: _round2(diskonItemTotal),
      paidSubtotal: _round2(paidSubtotal),
      eligibleRedeemSubtotal: _round2(eligibleRedeemSub),
      maxRedeemPoints: maxRedeemPoints,
      maxRedeemNominal: maxRedeemNominal,
      redeemBlockReason: redeemBlockReason,
      redeemPolicyNote: redeemPolicyNote,
      valid: valid,
      redeemPoints: redeemPoints,
      redeemDiscount: redeemDiscount,
      adjusted: adjusted,
      reason: reason,
      eligibleEarnNominal: earnInfo.eligibleEarnNominal,
      pointsEarned: earnInfo.pointsEarned,
    );
  }

  static double _round2(double value) => (value * 100.0).roundToDouble() / 100.0;
}
