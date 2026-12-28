import 'dart:math' as math;
import '../../models/cart_item.dart';

/// Pure-Dart Loyalty Point estimator dengan parity penuh terhadap
/// `offlineEvaluateItemsLoyaltyEligibility()` di `OfflineSyncHandler.php`.
///
/// Menghormati 3 flag double-discount:
/// - `allow_redeem_with_promo`
/// - `allow_redeem_with_voucher`
/// - `allow_redeem_with_member_disc`
class LocalLoyaltyEstimator {
  LocalLoyaltyEstimator._();

  static Map<String, dynamic> evaluate({
    required List<CartItem> items,
    required Map<String, dynamic>? loyaltyConfig,
    required int? memberId,
    required int memberActivePoints,
    required String activeVoucher,
    required int requestedRedeemPoints,
    bool isRetur = false,
  }) {
    final cfg = loyaltyConfig ?? const <String, dynamic>{};
    final isActive = _asBool(cfg['is_active']);
    final canEarn = _asBool(cfg['can_earn']);
    final canRedeemSetting = _asBool(cfg['can_redeem']);
    final earnNominalPerPoint = _asDouble(cfg['earn_nominal_per_point']);
    final redeemValuePerPoint = _asDouble(cfg['redeem_value_per_point']);
    final allowWithPromo = _asInt(cfg['allow_redeem_with_promo']) == 1;
    final allowWithVoucher = _asInt(cfg['allow_redeem_with_voucher']) == 1;
    final allowWithMember = _asInt(cfg['allow_redeem_with_member_disc']) == 1;

    double paidSubtotal = 0;
    double eligibleRedeemSub = 0;
    bool hasVoucherRow = false;
    bool hasBlockedPromo = false;
    bool hasBlockedMember = false;
    bool hasNegativeQty = false;

    for (final it in items) {
      if (it.qty < 0) hasNegativeQty = true;
      final source = it.diskonSource.trim().toLowerCase();
      if (it.isFree || source == 'is_free') continue;
      if (it.subtotal > 0) paidSubtotal += it.subtotal;
      if (source == 'voucher') hasVoucherRow = true;

      if (it.qty > 0 && it.subtotal > 0) {
        if (source == 'promo') {
          if (allowWithPromo) {
            eligibleRedeemSub += it.subtotal;
          } else {
            hasBlockedPromo = true;
          }
        } else if (source == 'member') {
          if (allowWithMember) {
            eligibleRedeemSub += it.subtotal;
          } else {
            hasBlockedMember = true;
          }
        } else if (source == 'voucher') {
          if (allowWithVoucher) {
            eligibleRedeemSub += it.subtotal;
          }
        } else {
          eligibleRedeemSub += it.subtotal;
        }
      }
    }

    final effectiveRetur = isRetur || hasNegativeQty;
    final hasVoucher = activeVoucher.trim().isNotEmpty || hasVoucherRow;
    final bpId = memberId ?? 0;
    final ptsBalance = (isActive && bpId > 0) ? math.max(0, memberActivePoints) : 0;

    bool canRedeem = false;
    String blockReason = '';
    String policyNote = '';

    if (!isActive) {
      eligibleRedeemSub = 0;
      blockReason = 'Loyalty point tidak aktif untuk store ini.';
    } else if (effectiveRetur) {
      eligibleRedeemSub = 0;
      blockReason = 'Redeem & earn point tidak berlaku pada transaksi retur.';
    } else if (bpId <= 0) {
      eligibleRedeemSub = 0;
      blockReason = 'Pilih member terlebih dahulu untuk menggunakan point.';
    } else if (items.isEmpty || paidSubtotal <= 0) {
      eligibleRedeemSub = 0;
      blockReason = 'Keranjang belum memiliki item berbayar.';
    } else if (!canRedeemSetting) {
      eligibleRedeemSub = 0;
      blockReason = 'Fitur redeem point belum diaktifkan pada pengaturan loyalty.';
    } else if (hasVoucher && !allowWithVoucher) {
      eligibleRedeemSub = 0;
      blockReason =
          'Redeem point tidak dapat digabung dengan voucher sesuai kebijakan organisasi.';
    } else if (eligibleRedeemSub <= 0) {
      final reasons = <String>[];
      if (hasBlockedPromo) reasons.add('item promo');
      if (hasBlockedMember) reasons.add('diskon grup member');
      blockReason = reasons.isNotEmpty
          ? 'Redeem point tidak dapat digabung dengan ${reasons.join(" dan ")}.'
          : 'Tidak ada item yang memenuhi syarat redeem point.';
    } else {
      canRedeem = true;
      final notes = <String>[];
      if (hasBlockedPromo) notes.add('item promo');
      if (hasBlockedMember) notes.add('diskon grup member');
      if (notes.isNotEmpty) {
        policyNote =
            'Sebagian item (${notes.join(" & ")}) dikecualikan dari batas maksimal redeem.';
      }
    }

    int maxRedeemPoints = 0;
    double maxRedeemNominal = 0;
    if (canRedeem &&
        redeemValuePerPoint > 0 &&
        ptsBalance > 0 &&
        eligibleRedeemSub > 0) {
      final maxByCart = ((eligibleRedeemSub + 0.00001) / redeemValuePerPoint).floor();
      maxRedeemPoints = math.max(0, math.min(ptsBalance, maxByCart));
      maxRedeemNominal = _round2(maxRedeemPoints * redeemValuePerPoint);
    }

    if (canRedeem && ptsBalance <= 0) {
      blockReason = 'Saldo point aktif member 0.';
    } else if (canRedeem && maxRedeemPoints <= 0) {
      blockReason =
          'Subtotal item eligible lebih kecil dari nilai tukar 1 point.';
    }

    final effectiveRedeemPts = (canRedeem && maxRedeemPoints > 0)
        ? requestedRedeemPoints.clamp(0, maxRedeemPoints)
        : 0;
    final redeemDiscount = _round2(effectiveRedeemPts * redeemValuePerPoint);

    // Estimasi Earn Point (dari paidSubtotal - redeemDiscount, tidak termasuk ongkir)
    int estimatedEarnPoints = 0;
    double eligibleEarnNominal = 0;
    if (isActive &&
        canEarn &&
        !effectiveRetur &&
        bpId > 0 &&
        earnNominalPerPoint > 0) {
      eligibleEarnNominal = math.max(0.0, _round2(paidSubtotal - redeemDiscount));
      estimatedEarnPoints =
          ((eligibleEarnNominal + 0.00001) / earnNominalPerPoint).floor();
    }

    return {
      'is_active': isActive,
      'can_earn': canEarn,
      'can_redeem': canRedeem && maxRedeemPoints > 0,
      'redeem_enabled_in_setting': canRedeemSetting,
      'earn_nominal_per_point': earnNominalPerPoint,
      'redeem_value_per_point': redeemValuePerPoint,
      'member_points': ptsBalance,
      'max_redeem_points': maxRedeemPoints,
      'max_redeem_nominal': maxRedeemNominal,
      'redeem_points': effectiveRedeemPts,
      'redeem_discount': redeemDiscount,
      'points_earned': estimatedEarnPoints,
      'eligible_earn_nominal': eligibleEarnNominal,
      'redeem_block_reason': blockReason,
      'redeem_policy_note': policyNote,
    };
  }

  static bool _asBool(dynamic v) =>
      v == true || v == 1 || v == '1' || v == 'true';

  static int _asInt(dynamic v) =>
      v is num ? v.toInt() : (int.tryParse(v?.toString() ?? '') ?? 0);

  static double _asDouble(dynamic v) =>
      v is num ? v.toDouble() : (double.tryParse(v?.toString() ?? '') ?? 0.0);

  static double _round2(double v) => double.parse(v.toStringAsFixed(2));
}
