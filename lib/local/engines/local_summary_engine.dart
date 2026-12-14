import 'dart:math' as math;

class LocalSummaryLineInput {
  final int qty;
  final double hpj;
  final double subtotal;

  const LocalSummaryLineInput({
    required this.qty,
    required this.hpj,
    required this.subtotal,
  });
}

class LocalSummaryResult {
  /// Total gross sebelum diskon: `SUM(qty * hpj)`.
  final double gross;

  /// Total diskon item (tidak termasuk redeem point): `SUM((qty * hpj) - subtotal)`.
  final double diskon;

  final int redeemPoints;
  final double redeemDiscount;

  /// Total barang setelah diskon item & diskon redeem point (BELUM termasuk ongkir).
  /// Dipakai untuk `PenjualanState.total` dan basis perhitungan DPP & Pajak.
  final double total;

  /// Dasar Pengenaan Pajak dari barang saja (`round(total / taxRate)`).
  final double dpp;

  /// Pajak dari barang saja (`round(total - total / taxRate)`).
  final double pajak;

  /// Ongkir transaksi (bukan objek pajak).
  final double ongkir;

  /// Total tagihan akhir termasuk ongkir (`total + ongkir`).
  final double grandTotal;

  const LocalSummaryResult({
    required this.gross,
    required this.diskon,
    required this.redeemPoints,
    required this.redeemDiscount,
    required this.total,
    required this.dpp,
    required this.pajak,
    required this.ongkir,
    required this.grandTotal,
  });
}

/// Pure-Dart summary engine — parity penuh dengan `getSummary` di
/// `api/penjualan/CartHandler.php` & `getTaxSetting()` di `config/function.php`.
class LocalSummaryEngine {
  LocalSummaryEngine._();

  /// Hitung `gross`, `diskon`, `redeem_discount`, `total`, `dpp`, `pajak`,
  /// serta `grandTotal` dengan ongkir non-pajak.
  ///
  /// [taxPercent] adalah persentase pajak store (`dim_divisi.tax`, mis. `11`
  /// untuk 11%, atau `0` jika tanpa pajak).
  /// - `taxRate = taxPercent > 0 ? (taxPercent / 100 + 1) : 1.0`
  /// - `dpp = round(nettoAfterRedeem / taxRate)`
  /// - `pajak = round(nettoAfterRedeem - (nettoAfterRedeem / taxRate))`
  /// - Ongkir ditambahkan di luar DPP & pajak (`grandTotal = total + ongkir`).
  static LocalSummaryResult compute({
    required List<LocalSummaryLineInput> items,
    required double taxPercent,
    int redeemPoints = 0,
    double redeemDiscount = 0.0,
    double ongkir = 0.0,
  }) {
    double grossVal = 0.0;
    double diskonItemVal = 0.0;
    double subtotalVal = 0.0;

    for (final item in items) {
      final lineGross = item.qty * item.hpj;
      grossVal += lineGross;
      diskonItemVal += (lineGross - item.subtotal);
      subtotalVal += item.subtotal;
    }

    final safeRedeemPoints = redeemPoints < 0 ? 0 : redeemPoints;
    final safeRedeemDiscount = redeemDiscount < 0 ? 0.0 : redeemDiscount;
    final safeOngkir = ongkir < 0 ? 0.0 : ongkir;

    final nettoAfterRedeem = subtotalVal >= 0
        ? math.max(0.0, subtotalVal - safeRedeemDiscount)
        : subtotalVal;

    final taxRate = taxPercent > 0 ? (taxPercent / 100.0 + 1.0) : 1.0;
    final rawBase = nettoAfterRedeem / taxRate;
    final dppVal = rawBase.roundToDouble();
    final taxVal = (nettoAfterRedeem - rawBase).roundToDouble();

    return LocalSummaryResult(
      gross: grossVal,
      diskon: diskonItemVal,
      redeemPoints: safeRedeemPoints,
      redeemDiscount: safeRedeemDiscount,
      total: nettoAfterRedeem,
      dpp: dppVal == 0 ? 0.0 : dppVal,
      pajak: taxVal == 0 ? 0.0 : taxVal,
      ongkir: safeOngkir,
      grandTotal: nettoAfterRedeem + safeOngkir,
    );
  }
}
