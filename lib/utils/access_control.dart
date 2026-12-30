import 'package:flutter/material.dart';

/// Helper otorisasi UI terpusat (F1-4 — fail-closed).
///
/// Prinsip:
/// - Selama [sessionLoaded] == false -> SELURUH fitur sensitif nonaktif (false).
/// - Setelah [sessionLoaded] == true dan [menus] kosong -> TIDAK ADA AKSES (false),
///   tidak ada lagi bypass `menus.isEmpty == true`.
class AccessControl {
  static const String pathPenjualan = 'Penjualan';
  static const String pathAdjustment = 'penyesuaian/Adjustment';
  static const String pathKasKecil = 'petikes/Kas';
  static const String pathTransferOrder = 'rolling/TransferOrder';
  static const String pathInvoiceList = 'PenjualanList';
  static const String pathRekapBayar = 'Pembayaran';
  static const String pathReportPembayaran = 'report/Pembayaran';
  static const String pathReportOnhand = 'report/Onhand';
  static const String pathReportPenjualan = 'report/PenjualanDetil';
  static const String pathMasterStore = 'konfigurasi/MasterStore';

  static bool hasView(
    List<String> menus,
    String menuPath, {
    required bool sessionLoaded,
  }) {
    if (!sessionLoaded || menus.isEmpty) return false;
    return menus.contains(menuPath);
  }

  static bool hasStoreBoundMenu(
    List<String> menus,
    List<int> outlets,
    String menuPath, {
    required bool sessionLoaded,
  }) {
    if (!sessionLoaded || outlets.isEmpty || menus.isEmpty) return false;
    return menus.contains(menuPath);
  }

  static bool hasPenjualanAccess(
    List<String> menus,
    List<int> outlets, {
    required bool sessionLoaded,
  }) =>
      hasStoreBoundMenu(menus, outlets, pathPenjualan,
          sessionLoaded: sessionLoaded);

  static bool hasAdjustmentAccess(
    List<String> menus,
    List<int> outlets, {
    required bool sessionLoaded,
  }) =>
      hasStoreBoundMenu(menus, outlets, pathAdjustment,
          sessionLoaded: sessionLoaded);

  static bool hasKasKecilAccess(
    List<String> menus,
    List<int> outlets, {
    required bool sessionLoaded,
  }) =>
      hasStoreBoundMenu(menus, outlets, pathKasKecil,
          sessionLoaded: sessionLoaded);

  static bool hasTransferAccess(
    List<String> menus,
    List<int> outlets, {
    required bool sessionLoaded,
  }) =>
      hasStoreBoundMenu(menus, outlets, pathTransferOrder,
          sessionLoaded: sessionLoaded);

  static bool hasInvoiceAccess(
    List<String> menus, {
    required bool sessionLoaded,
  }) =>
      hasView(menus, pathInvoiceList, sessionLoaded: sessionLoaded);

  static bool hasRekapBayarAccess(
    List<String> menus, {
    required bool sessionLoaded,
  }) {
    if (!sessionLoaded || menus.isEmpty) return false;
    return menus.contains(pathRekapBayar) ||
        menus.contains(pathReportPembayaran);
  }

  static bool hasOnhandAccess(
    List<String> menus, {
    required bool sessionLoaded,
  }) {
    if (!sessionLoaded || menus.isEmpty) return false;
    return menus.contains(pathReportOnhand) ||
        menus.contains('Onhand') ||
        menus.contains('onhand');
  }

  static bool hasItemTerjualAccess(
    List<String> menus, {
    required bool sessionLoaded,
  }) {
    if (!sessionLoaded || menus.isEmpty) return false;
    final hasPenjualanReport = menus.contains(pathReportPenjualan) ||
        menus.contains('penjualan') ||
        menus.contains('Penjualan');
    final hasProdukTab = menus.contains('PenjualanProduk') ||
        menus.contains('produk') ||
        menus.contains('Produk');
    return hasPenjualanReport && hasProdukTab;
  }

  static bool hasChannelAccess(
    List<String> menus, {
    required bool sessionLoaded,
  }) {
    if (!sessionLoaded || menus.isEmpty) return false;
    final hasPenjualanReport = menus.contains(pathReportPenjualan) ||
        menus.contains('penjualan') ||
        menus.contains('Penjualan');
    final hasChannelTab = menus.contains('PenjualanChannel') ||
        menus.contains('channel') ||
        menus.contains('Channel');
    return hasPenjualanReport && hasChannelTab;
  }

  static bool hasAnyLaporanAccess(
    List<String> menus, {
    required bool sessionLoaded,
  }) {
    if (!sessionLoaded || menus.isEmpty) return false;
    return hasOnhandAccess(menus, sessionLoaded: sessionLoaded) ||
        hasItemTerjualAccess(menus, sessionLoaded: sessionLoaded) ||
        hasChannelAccess(menus, sessionLoaded: sessionLoaded);
  }

  /// F3-3: Selaraskan visibilitas ringkasan omset & transaksi hari ini di
  /// dashboard HomeScreen dengan peta izin F1-1/backend `getDashboard`.
  static bool hasDashboardOmsetAccess(
    List<String> menus,
    List<int> outlets, {
    required bool sessionLoaded,
  }) {
    if (!sessionLoaded || menus.isEmpty || outlets.isEmpty) return false;
    return menus.contains(pathPenjualan) ||
        menus.contains(pathInvoiceList) ||
        menus.contains(pathRekapBayar) ||
        menus.contains(pathReportPembayaran) ||
        menus.contains(pathReportPenjualan) ||
        menus.contains('PenjualanProduk') ||
        menus.contains('PenjualanChannel');
  }

  static bool hasOutletSettingAccess(
    List<String> menus,
    List<String> editable, {
    required bool sessionLoaded,
  }) {
    if (!sessionLoaded || menus.isEmpty || editable.isEmpty) return false;
    return menus.contains(pathMasterStore) &&
        editable.contains(pathMasterStore);
  }

  static bool hasAnyPengaturanAccess(
    List<String> menus,
    List<String> editable, {
    required bool sessionLoaded,
  }) =>
      hasOutletSettingAccess(menus, editable, sessionLoaded: sessionLoaded);

  /// F2-2: Akses layar Review Karantina Offline (fail-closed) — selaras dengan
  /// policy backend `resolveOfflineQuarantine` (`require_any_edit`: PenjualanList / MasterStore).
  static bool hasOfflineQuarantineReviewAccess(
    List<String> menus,
    List<String> editable, {
    required bool sessionLoaded,
  }) {
    if (!sessionLoaded || editable.isEmpty) return false;
    return editable.contains(pathInvoiceList) ||
        editable.contains(pathMasterStore);
  }
}

/// Tampilan standar saat akses layar sensitif ditolak (fail-closed F1-4).
class AccessDeniedView extends StatelessWidget {
  final String featureName;
  final String? message;
  final bool showBackButton;

  const AccessDeniedView({
    super.key,
    required this.featureName,
    this.message,
    this.showBackButton = true,
  });

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.lock_outline_rounded,
              size: 56,
              color: Colors.grey.shade400,
            ),
            const SizedBox(height: 14),
            const Text(
              'Tidak Ada Akses',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: Color(0xFF0D1B3E),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              message ??
                  'Akun Anda tidak memiliki izin untuk membuka $featureName. Silakan hubungi admin.',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13.5,
                color: Colors.grey.shade600,
              ),
            ),
            if (showBackButton && Navigator.canPop(context)) ...[
              const SizedBox(height: 20),
              ElevatedButton.icon(
                onPressed: () => Navigator.pop(context),
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF0D1B3E),
                  foregroundColor: Colors.white,
                ),
                icon: const Icon(Icons.arrow_back_rounded, size: 18),
                label: const Text('Kembali'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
