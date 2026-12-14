import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_pos/local/engines/local_loyalty_estimator.dart';
import 'package:mobile_pos/local/engines/local_summary_engine.dart';

void main() {
  group('LocalSummaryEngine — parity CartHandler::getSummary', () {
    test('computes gross, diskon, total, DPP and tax (11% inclusive) with non-taxable ongkir',
        () {
      // Item 1: 2 x 50.000 = 100.000, diskon 10% -> subtotal 90.000
      // Item 2: 1 x 21.000 = 21.000, normal -> subtotal 21.000
      // Total items = 111.000; tax 11% -> taxRate = 1.11
      // DPP = round(111000 / 1.11) = 100.000; Pajak = round(111000 - 100000) = 11.000
      // Ongkir = 15.000 -> TIDAK kena pajak; grandTotal = 126.000
      final res = LocalSummaryEngine.compute(
        items: const [
          LocalSummaryLineInput(qty: 2, hpj: 50000, subtotal: 90000),
          LocalSummaryLineInput(qty: 1, hpj: 21000, subtotal: 21000),
        ],
        taxPercent: 11,
        ongkir: 15000,
      );

      expect(res.gross, 121000.0);
      expect(res.diskon, 10000.0);
      expect(res.total, 111000.0);
      expect(res.dpp, 100000.0);
      expect(res.pajak, 11000.0);
      expect(res.ongkir, 15000.0);
      expect(res.grandTotal, 126000.0);
    });

    test('deducts redeemDiscount from total before DPP/tax while keeping diskon item-only',
        () {
      // Gross = 100.000, item subtotal = 90.000 (diskon item = 10.000)
      // Redeem 50 pt = Rp 5.000 -> nettoAfterRedeem = 85.000
      // Tax 10% -> taxRate = 1.10 -> DPP = round(85000 / 1.10) = 77.273, Pajak = 7.727
      final res = LocalSummaryEngine.compute(
        items: const [
          LocalSummaryLineInput(qty: 1, hpj: 100000, subtotal: 90000),
        ],
        taxPercent: 10,
        redeemPoints: 50,
        redeemDiscount: 5000,
        ongkir: 10000,
      );

      expect(res.gross, 100000.0);
      expect(res.diskon, 10000.0);
      expect(res.redeemPoints, 50);
      expect(res.redeemDiscount, 5000.0);
      expect(res.total, 85000.0);
      expect(res.dpp, 77273.0);
      expect(res.pajak, 7727.0);
      expect(res.grandTotal, 95000.0);
    });

    test('handles 0% tax and free items cleanly', () {
      final res = LocalSummaryEngine.compute(
        items: const [
          LocalSummaryLineInput(qty: 1, hpj: 50000, subtotal: 50000),
          LocalSummaryLineInput(qty: 1, hpj: 20000, subtotal: 0), // is_free
        ],
        taxPercent: 0,
      );

      expect(res.gross, 70000.0);
      expect(res.diskon, 20000.0);
      expect(res.total, 50000.0);
      expect(res.dpp, 50000.0);
      expect(res.pajak, 0.0);
      expect(res.grandTotal, 50000.0);
    });

    test('clamps nettoAfterRedeem to 0 if redeem exceeds positive subtotal', () {
      final res = LocalSummaryEngine.compute(
        items: const [
          LocalSummaryLineInput(qty: 1, hpj: 10000, subtotal: 10000),
        ],
        taxPercent: 11,
        redeemPoints: 200,
        redeemDiscount: 20000,
      );

      expect(res.total, 0.0);
      expect(res.dpp, 0.0);
      expect(res.pajak, 0.0);
    });
  });

  group('LocalLoyaltyEstimator — parity config/function.php', () {
    const baseCfg = LocalLoyaltyConfig(
      isActive: true,
      canEarn: true,
      canRedeem: true,
      earnNominalPerPoint: 10000,
      redeemValuePerPoint: 100,
      allowRedeemWithPromo: false,
      allowRedeemWithVoucher: false,
      allowRedeemWithMemberDisc: false,
    );

    test('estimates earn points from paidSubtotal - redeemDiscount (excluding is_free)',
        () {
      final eval = LocalLoyaltyEstimator.evaluate(
        items: const [
          LocalLoyaltyCartLine(
            qty: 2,
            hpj: 25000,
            subtotal: 50000,
            diskonSource: 'normal',
          ),
          LocalLoyaltyCartLine(
            qty: 1,
            hpj: 30000,
            subtotal: 0,
            isFree: true,
            diskonSource: 'is_free',
          ),
        ],
        config: baseCfg,
        memberId: 42,
        memberPoints: 100,
        requestedRedeemPoints: 50, // Rp 5.000
      );

      expect(eval.canRedeem, isTrue);
      expect(eval.maxRedeemPoints, 100); // min(100, floor(50000/100)=500)
      expect(eval.redeemPoints, 50);
      expect(eval.redeemDiscount, 5000.0);
      // eligibleEarn = 50.000 - 5.000 = 45.000 -> floor(45000 / 10000) = 4 poin
      expect(eval.eligibleEarnNominal, 45000.0);
      expect(eval.pointsEarned, 4);
    });

    test('respects 3 double-discount flags (voucher blocks all, promo/member exclude rows)',
        () {
      // 1. Voucher with allowRedeemWithVoucher = false -> blocks redeem entirely, earn still works
      final voucherEval = LocalLoyaltyEstimator.evaluate(
        items: const [
          LocalLoyaltyCartLine(
            qty: 1,
            hpj: 50000,
            subtotal: 45000,
            diskonSource: 'voucher',
          ),
        ],
        config: baseCfg,
        memberId: 42,
        memberPoints: 200,
        voucherKode: 'DISC10',
        requestedRedeemPoints: 50,
      );
      expect(voucherEval.canRedeem, isFalse);
      expect(voucherEval.redeemPoints, 0);
      expect(voucherEval.adjusted, isTrue);
      expect(voucherEval.redeemBlockReason, contains('voucher'));
      expect(voucherEval.pointsEarned, 4); // 45.000 / 10.000 = 4 poin tetap earn

      // 2. Mixed cart: 1 normal item (20.000) + 1 promo item (80.000) with allowRedeemWithPromo = false
      // -> eligibleRedeemSubtotal = 20.000 only -> maxRedeemPoints = 200 (20.000 / 100)
      final mixedEval = LocalLoyaltyEstimator.evaluate(
        items: const [
          LocalLoyaltyCartLine(
            qty: 1,
            hpj: 20000,
            subtotal: 20000,
            diskonSource: 'normal',
          ),
          LocalLoyaltyCartLine(
            qty: 1,
            hpj: 100000,
            subtotal: 80000,
            diskonSource: 'promo',
          ),
        ],
        config: baseCfg,
        memberId: 42,
        memberPoints: 500,
        requestedRedeemPoints: 300, // exceeds 200 -> auto-capped to 200
      );
      expect(mixedEval.canRedeem, isTrue);
      expect(mixedEval.eligibleRedeemSubtotal, 20000.0);
      expect(mixedEval.maxRedeemPoints, 200);
      expect(mixedEval.redeemPoints, 200);
      expect(mixedEval.redeemDiscount, 20000.0);
      expect(mixedEval.adjusted, isTrue);
      expect(mixedEval.redeemPolicyNote, contains('item promo'));
      // Earn: (20.000 + 80.000) - 20.000 = 80.000 -> 8 poin
      expect(mixedEval.pointsEarned, 8);

      // 3. When all 3 double-discount flags enabled -> full subtotal eligible
      const allowAllCfg = LocalLoyaltyConfig(
        isActive: true,
        canEarn: true,
        canRedeem: true,
        earnNominalPerPoint: 10000,
        redeemValuePerPoint: 100,
        allowRedeemWithPromo: true,
        allowRedeemWithVoucher: true,
        allowRedeemWithMemberDisc: true,
      );
      final allowAllEval = LocalLoyaltyEstimator.evaluate(
        items: const [
          LocalLoyaltyCartLine(
            qty: 1,
            hpj: 50000,
            subtotal: 40000,
            diskonSource: 'promo',
          ),
          LocalLoyaltyCartLine(
            qty: 1,
            hpj: 50000,
            subtotal: 45000,
            diskonSource: 'member',
          ),
          LocalLoyaltyCartLine(
            qty: 1,
            hpj: 50000,
            subtotal: 40000,
            diskonSource: 'voucher',
          ),
        ],
        config: allowAllCfg,
        memberId: 42,
        memberPoints: 2000,
        voucherKode: 'V10',
      );
      expect(allowAllEval.canRedeem, isTrue);
      expect(allowAllEval.eligibleRedeemSubtotal, 125000.0);
      expect(allowAllEval.maxRedeemPoints, 1250);
      expect(allowAllEval.redeemPolicyNote, isEmpty);
    });
  });
}
