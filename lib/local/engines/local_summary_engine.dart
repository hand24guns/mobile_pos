import 'dart:math' as math;
import '../../models/cart_item.dart';

class LocalSummaryResult {
  final double gross;
  final double diskonItem;
  final double redeemDiscount;
  final double totalDiskon;
  final double total; // total barang setelah diskon & redeem (belum termasuk ongkir)
  final double dpp;
  final double pajak;

  const LocalSummaryResult({
    required this.gross,
    required this.diskonItem,
    required this.redeemDiscount,
    required this.totalDiskon,
    required this.total,
    required this.dpp,
    required this.pajak,
  });
}

/// Pure-Dart summary engine dengan parity penuh terhadap `CartHandler::getSummary`
/// dan `getTaxSetting()` (`taxRate = taxPercent / 100 + 1`).
///
/// Catatan: Ongkir bukan objek pajak — `dpp` & `pajak` dihitung hanya dari `total` barang.
class LocalSummaryEngine {
  LocalSummaryEngine._();

  static LocalSummaryResult compute({
    required List<CartItem> items,
    required double taxPercent,
    double redeemDiscount = 0,
  }) {
    double gross = 0;
    double diskonItem = 0;
    double subtotal = 0;

    for (final it in items) {
      final lineGross = it.qty * it.hpj;
      gross += lineGross;
      diskonItem += (lineGross - it.subtotal);
      subtotal += it.subtotal;
    }

    gross = _round2(gross);
    diskonItem = _round2(diskonItem);
    subtotal = _round2(subtotal);

    final safeRedeem = redeemDiscount > 0 ? _round2(redeemDiscount) : 0.0;
    final total = subtotal >= 0
        ? math.max(0.0, _round2(subtotal - safeRedeem))
        : subtotal;

    final taxRate = taxPercent > 0 ? (taxPercent / 100.0) + 1.0 : 1.0;
    final dpp = (total / taxRate).roundToDouble();
    final pajak = (total - (total / taxRate)).roundToDouble();

    return LocalSummaryResult(
      gross: gross,
      diskonItem: diskonItem,
      redeemDiscount: safeRedeem,
      totalDiskon: _round2(diskonItem + safeRedeem),
      total: total,
      dpp: dpp,
      pajak: pajak,
    );
  }

  static double _round2(double v) => double.parse(v.toStringAsFixed(2));
}
