import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_pos/local/engines/local_discount_engine.dart';

void main() {
  const today = '2026-12-14';

  group('LocalDiscountEngine — parity applyDiskon()', () {
    test('picks promo percentage vs promo nominal (per-unit nominal * qty)', () {
      final result = LocalDiscountEngine.applyDiscounts(
        items: [
          const LocalDiscountLineInput(
            id: 1,
            dimProdukId: 101,
            qty: 2,
            hpj: 50000,
          ),
          const LocalDiscountLineInput(
            id: 2,
            dimProdukId: 102,
            qty: 3,
            hpj: 20000,
          ),
        ],
        promosByProductId: {
          101: [
            const LocalPromoRule(
              promoId: 1,
              nama: 'Diskon 15%',
              tglAwal: '2026-12-01',
              tglAkhir: '2026-12-31',
              diskonPersen: 15,
            ),
          ],
          102: [
            const LocalPromoRule(
              promoId: 2,
              nama: 'Potongan 2500/pcs',
              tglAwal: '2026-12-01 00:00:00',
              tglAkhir: '2026-12-31 23:59:59',
              diskonNominal: 2500,
            ),
          ],
        },
        memberDiskonPersen: 0,
        todaySqlDate: today,
      );

      expect(result.voucherValid, isTrue);
      expect(result.lines, hasLength(2));

      // Item 1: gross 100.000, promo 15% = 15.000 -> subtotal 85.000
      final l1 = result.lines[0];
      expect(l1.diskonSource, 'promo');
      expect(l1.diskonPersen, 15.0);
      expect(l1.diskonNominal, 0.0);
      expect(l1.subtotal, 85000.0);

      // Item 2: gross 60.000, promo nominal 2.500/pcs * 3 = 7.500 -> subtotal 52.500
      // Parity PHP functions_sales.php: diskon_nominal menyimpan per-unit (2500),
      // sedangkan subtotal mengurangi (diskon_nominal * qty).
      final l2 = result.lines[1];
      expect(l2.diskonSource, 'promo');
      expect(l2.diskonPersen, 0.0);
      expect(l2.diskonNominal, 2500.0);
      expect(l2.subtotal, 52500.0);
    });

    test('ignores expired and future promos, picks lowest promoId when active', () {
      final result = LocalDiscountEngine.applyDiscounts(
        items: [
          const LocalDiscountLineInput(
            id: 1,
            dimProdukId: 101,
            qty: 1,
            hpj: 40000,
          ),
        ],
        promosByProductId: {
          101: [
            const LocalPromoRule(
              promoId: 1,
              tglAwal: '2026-11-01',
              tglAkhir: '2026-11-30',
              diskonPersen: 50, // expired
            ),
            const LocalPromoRule(
              promoId: 5,
              tglAwal: '2026-12-10',
              tglAkhir: '2026-12-20',
              diskonPersen: 20,
            ),
            const LocalPromoRule(
              promoId: 3,
              tglAwal: '2026-12-14',
              tglAkhir: '2026-12-14',
              diskonPersen: 10, // active & promoId lebih kecil (LIMIT 1 parity)
            ),
            const LocalPromoRule(
              promoId: 2,
              tglAwal: '2026-12-15',
              tglAkhir: '2026-12-25',
              diskonPersen: 30, // future
            ),
          ],
        },
        memberDiskonPersen: 0,
        todaySqlDate: today,
      );

      expect(result.lines.single.diskonSource, 'promo');
      expect(result.lines.single.diskonPersen, 10.0);
      expect(result.lines.single.subtotal, 36000.0);
    });

    test('picks highest discount among promo, member, voucher with stable tie-break',
        () {
      const voucher = LocalVoucherMeta(
        kode: 'HEMAT10',
        discountType: 'percentage',
        discountValue: 10,
        tglAwal: '2026-12-01',
        tglAkhir: '2026-12-31',
      );

      final result = LocalDiscountEngine.applyDiscounts(
        items: [
          // Item 1: promo 10% vs member 10% vs voucher 10% -> tie-break promo menang
          const LocalDiscountLineInput(
            id: 1,
            dimProdukId: 101,
            qty: 1,
            hpj: 50000,
          ),
          // Item 2: no promo, member 10% vs voucher 10% -> tie-break member menang
          const LocalDiscountLineInput(
            id: 2,
            dimProdukId: 102,
            qty: 1,
            hpj: 50000,
          ),
        ],
        promosByProductId: {
          101: [
            const LocalPromoRule(
              promoId: 1,
              tglAwal: '2026-12-01',
              tglAkhir: '2026-12-31',
              diskonPersen: 10,
            ),
          ],
        },
        memberDiskonPersen: 10,
        voucher: voucher,
        todaySqlDate: today,
      );

      expect(result.lines[0].diskonSource, 'promo');
      expect(result.lines[1].diskonSource, 'member');
    });

    test('2-pass percentage voucher applies maksimal_discount cap proportionally only on voucher items',
        () {
      // Item 1 (100.000): promo 30% (30.000) > voucher 20% (20.000) -> pakai promo
      // Item 2 (100.000): no promo -> pakai voucher 20% (20.000)
      // Item 3 (200.000): member 5% (10.000) < voucher 20% (40.000) -> pakai voucher
      // Pass 2: grossVoucher = 300.000; 20% = 60.000 > cap 30.000 -> capped 30.000!
      // Item 2 gets 30.000 * (100/300) = 10.000 -> subtotal 90.000
      // Item 3 gets 30.000 * (200/300) = 20.000 -> subtotal 180.000
      const voucher = LocalVoucherMeta(
        kode: 'CAP30K',
        discountType: 'percentage',
        discountValue: 20,
        maksimalDiscount: 30000,
        minimalBelanja: 100000,
        tglAwal: '2026-12-01',
        tglAkhir: '2026-12-31',
      );

      final result = LocalDiscountEngine.applyDiscounts(
        items: [
          const LocalDiscountLineInput(
            id: 1,
            dimProdukId: 101,
            qty: 1,
            hpj: 100000,
          ),
          const LocalDiscountLineInput(
            id: 2,
            dimProdukId: 102,
            qty: 1,
            hpj: 100000,
          ),
          const LocalDiscountLineInput(
            id: 3,
            dimProdukId: 103,
            qty: 2,
            hpj: 100000,
          ),
        ],
        promosByProductId: {
          101: [
            const LocalPromoRule(
              promoId: 1,
              tglAwal: '2026-12-01',
              tglAkhir: '2026-12-31',
              diskonPersen: 30,
            ),
          ],
        },
        memberDiskonPersen: 5,
        voucher: voucher,
        todaySqlDate: today,
      );

      expect(result.voucherValid, isTrue);
      expect(result.voucherRemoved, isFalse);

      expect(result.lines[0].diskonSource, 'promo');
      expect(result.lines[0].diskonPersen, 30.0);
      expect(result.lines[0].subtotal, 70000.0);

      expect(result.lines[1].diskonSource, 'voucher');
      expect(result.lines[1].diskonPersen, 0.0);
      expect(result.lines[1].diskonNominal, closeTo(10000.0, 0.01));
      expect(result.lines[1].subtotal, closeTo(90000.0, 0.01));

      expect(result.lines[2].diskonSource, 'voucher');
      expect(result.lines[2].diskonPersen, 0.0);
      expect(result.lines[2].diskonNominal, closeTo(20000.0, 0.01));
      expect(result.lines[2].subtotal, closeTo(180000.0, 0.01));
    });

    test('2-pass fixed nominal voucher redistributes full nominal to voucher-winning items',
        () {
      // Gross total = 200.000; Voucher fixed 20.000
      // Pass 1:
      //   Item 1 (100.000): promo 25% (25.000) vs voucher share 10.000 -> promo wins
      //   Item 2 (100.000): no promo vs voucher share 10.000 -> voucher wins
      // Pass 2:
      //   grossVoucher = 100.000 (Item 2 only) -> Item 2 gets full 20.000 (porsi = 1.0)
      const voucher = LocalVoucherMeta(
        kode: 'POT20K',
        discountType: 'nominal',
        discountValue: 20000,
        tglAwal: '2026-12-01',
        tglAkhir: '2026-12-31',
      );

      final result = LocalDiscountEngine.applyDiscounts(
        items: [
          const LocalDiscountLineInput(
            id: 1,
            dimProdukId: 101,
            qty: 1,
            hpj: 100000,
          ),
          const LocalDiscountLineInput(
            id: 2,
            dimProdukId: 102,
            qty: 1,
            hpj: 100000,
          ),
        ],
        promosByProductId: {
          101: [
            const LocalPromoRule(
              promoId: 1,
              tglAwal: '2026-12-01',
              tglAkhir: '2026-12-31',
              diskonPersen: 25,
            ),
          ],
        },
        memberDiskonPersen: 0,
        voucher: voucher,
        todaySqlDate: today,
      );

      expect(result.lines[0].diskonSource, 'promo');
      expect(result.lines[0].subtotal, 75000.0);

      expect(result.lines[1].diskonSource, 'voucher');
      expect(result.lines[1].diskonNominal, closeTo(20000.0, 0.01));
      expect(result.lines[1].subtotal, closeTo(80000.0, 0.01));
    });

    test('excludes is_free items from minimal_belanja and auto-releases voucher', () {
      const voucher = LocalVoucherMeta(
        kode: 'MIN100K',
        discountType: 'percentage',
        discountValue: 20,
        minimalBelanja: 100000,
        tglAwal: '2026-12-01',
        tglAkhir: '2026-12-31',
      );

      // Total raw = 120.000, tapi item 2 (60.000) adalah is_free -> paidGross = 60.000 < 100.000!
      // Voucher wajib dilepas dan jatuh ke diskon member 5%.
      final result = LocalDiscountEngine.applyDiscounts(
        items: [
          const LocalDiscountLineInput(
            id: 1,
            dimProdukId: 101,
            qty: 1,
            hpj: 60000,
          ),
          const LocalDiscountLineInput(
            id: 2,
            dimProdukId: 102,
            qty: 1,
            hpj: 60000,
            isFree: true,
          ),
        ],
        promosByProductId: const {},
        memberDiskonPersen: 5,
        voucher: voucher,
        todaySqlDate: today,
      );

      expect(result.paidGross, 60000.0);
      expect(result.voucherValid, isFalse);
      expect(result.voucherRemoved, isTrue);
      expect(result.activeVoucherKode, '');
      expect(result.voucherReason, contains('100.000'));

      // Item 1 memakai fallback diskon member 5%
      expect(result.lines[0].diskonSource, 'member');
      expect(result.lines[0].diskonPersen, 5.0);
      expect(result.lines[0].subtotal, 57000.0);

      // Item 2 tetap is_free
      expect(result.lines[1].isFree, isTrue);
      expect(result.lines[1].diskonSource, 'is_free');
      expect(result.lines[1].diskonPersen, 100.0);
      expect(result.lines[1].subtotal, 0.0);
    });

    test('auto-releases voucher when only free items remain in cart', () {
      const voucher = LocalVoucherMeta(
        kode: 'PROMO5',
        discountType: 'percentage',
        discountValue: 5,
        tglAwal: '2026-12-01',
        tglAkhir: '2026-12-31',
      );

      final result = LocalDiscountEngine.applyDiscounts(
        items: [
          const LocalDiscountLineInput(
            id: 1,
            dimProdukId: 101,
            qty: 1,
            hpj: 50000,
            isFree: true,
          ),
        ],
        promosByProductId: const {},
        memberDiskonPersen: 0,
        voucher: voucher,
        todaySqlDate: today,
      );

      expect(result.voucherValid, isFalse);
      expect(result.voucherRemoved, isTrue);
      expect(result.voucherReason, 'Tidak ada item berbayar di keranjang');
      expect(result.lines.single.diskonSource, 'is_free');
      expect(result.lines.single.subtotal, 0.0);
    });

    test('preserves negative qty retur rows untouched', () {
      final result = LocalDiscountEngine.applyDiscounts(
        items: [
          const LocalDiscountLineInput(
            id: 10,
            dimProdukId: 101,
            qty: -2,
            hpj: 25000,
            subtotal: -45000,
            diskonPersen: 10,
            diskonSource: 'normal',
          ),
        ],
        promosByProductId: const {},
        memberDiskonPersen: 20,
        todaySqlDate: today,
      );

      expect(result.lines.single.subtotal, -45000.0);
      expect(result.lines.single.diskonPersen, 10.0);
    });
  });
}
