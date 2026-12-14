import 'package:flutter/material.dart';

import '../local/local_sync_monitor_repository.dart';
import '../screens/sync_queue_screen.dart';
import '../utils/currency_format.dart';

/// Aksi kasir pada dialog pemblokiran Tutup Shift saat masih ada invoice lokal
/// yang belum tersinkronisasi. Sengaja **tidak** memiliki opsi force-close:
/// seluruh invoice wajib sync terlebih dahulu sebelum shift dapat ditutup.
enum CloseShiftSyncBlockAction {
  cancel,
  retrySync,
  openQueue,
  reLogin,
}

/// Dialog pemblokiran ketat Tutup Shift apabila masih ada invoice lokal yang
/// belum tersinkronisasi ke server.
Future<CloseShiftSyncBlockAction> showCloseShiftSyncRequiredDialog({
  required BuildContext context,
  required UnsyncedOutboxSummary summary,
  required bool isOnline,
  required bool authRequired,
}) async {
  if (!summary.hasUnsyncedInvoices) {
    return CloseShiftSyncBlockAction.cancel;
  }

  final choice = await showDialog<CloseShiftSyncBlockAction>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      title: Row(
        children: [
          Icon(
            Icons.block_rounded,
            color: Colors.red.shade700,
            size: 26,
          ),
          const SizedBox(width: 8),
          const Expanded(
            child: Text(
              'Wajib Sync Sebelum Tutup Shift',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.red.shade50,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.red.shade200),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${summary.unsyncedInvoices} invoice lokal belum tersinkronisasi ke server',
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.bold,
                      color: Colors.red.shade900,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Total belum tersinkron: Rp ${CurrencyFormat.format(summary.unsyncedTotal)}',
                    style: TextStyle(
                      fontSize: 12.5,
                      color: Colors.red.shade900,
                    ),
                  ),
                  if (summary.failedManualInvoices > 0) ...[
                    const SizedBox(height: 4),
                    Text(
                      '• ${summary.failedManualInvoices} transaksi gagal permanen (perlu dicek / retry di Antrean Sync)',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: Colors.red.shade800,
                      ),
                    ),
                  ],
                  if (!isOnline) ...[
                    const SizedBox(height: 6),
                    Text(
                      'Perangkat sedang offline. Sambungkan koneksi internet terlebih dahulu lalu tekan Sync Ulang.',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: Colors.red.shade800,
                      ),
                    ),
                  ],
                  if (authRequired) ...[
                    const SizedBox(height: 6),
                    Text(
                      'Sesi login berakhir — login ulang terlebih dahulu agar sinkronisasi dapat dilanjutkan.',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: Colors.red.shade800,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 12),
            const Text(
              'Shift belum dapat ditutup sebelum seluruh invoice lokal berhasil tersinkronisasi ke server agar semua transaksi masuk lengkap pada rekap shift.',
              style: TextStyle(fontSize: 13, height: 1.4),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () =>
              Navigator.pop(ctx, CloseShiftSyncBlockAction.cancel),
          child: const Text('Batal'),
        ),
        OutlinedButton.icon(
          onPressed: () =>
              Navigator.pop(ctx, CloseShiftSyncBlockAction.openQueue),
          icon: const Icon(Icons.list_alt_rounded, size: 16),
          label: const Text('Lihat Antrean'),
        ),
        if (authRequired)
          ElevatedButton.icon(
            onPressed: () =>
                Navigator.pop(ctx, CloseShiftSyncBlockAction.reLogin),
            icon: const Icon(Icons.login_rounded, size: 16),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red.shade700,
              foregroundColor: Colors.white,
            ),
            label: const Text('Login Ulang'),
          )
        else
          ElevatedButton.icon(
            onPressed: () =>
                Navigator.pop(ctx, CloseShiftSyncBlockAction.retrySync),
            icon: const Icon(Icons.sync_rounded, size: 16),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF1D273B),
              foregroundColor: Colors.white,
            ),
            label: const Text('Sync Ulang'),
          ),
      ],
    ),
  );

  return choice ?? CloseShiftSyncBlockAction.cancel;
}

/// Dialog peringatan sebelum **Logout** atau **Ganti URL Server** apabila masih
/// ada transaksi / notifikasi lokal di SQLite yang belum tersinkronisasi.
///
/// Menegaskan kepada kasir bahwa **outbox SQLite TIDAK dihapus** dan akan
/// otomatis dilanjutkan kembali setelah login ulang / kembali ke server asal.
Future<bool> showUnsyncedOutboxWarningDialog({
  required BuildContext context,
  required UnsyncedOutboxSummary summary,
  required String actionTitle,
  required String confirmLabel,
  required String explanation,
  bool showOpenQueueButton = true,
  int? storeId,
  int? organisasiId,
}) async {
  if (!summary.hasAnyUnsynced) return true;

  final choice = await showDialog<String>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      title: Row(
        children: [
          Icon(
            Icons.warning_amber_rounded,
            color: Colors.orange.shade800,
            size: 26,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              actionTitle,
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.orange.shade50,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.orange.shade200),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (summary.unsyncedInvoices > 0)
                    Text(
                      '• ${summary.unsyncedInvoices} transaksi lokal belum tersinkronisasi'
                      '${summary.unsyncedTotal > 0 ? ' (Rp ${CurrencyFormat.format(summary.unsyncedTotal)})' : ''}',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: Colors.orange.shade900,
                      ),
                    ),
                  if (summary.queuedNotifications > 0) ...[
                    if (summary.unsyncedInvoices > 0) const SizedBox(height: 4),
                    Text(
                      '• ${summary.queuedNotifications} antrean WA/Email menunggu terkirim',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: Colors.orange.shade900,
                      ),
                    ),
                  ],
                  if (summary.queuedPrints > 0) ...[
                    const SizedBox(height: 4),
                    Text(
                      '• ${summary.queuedPrints} log cetak menunggu sync',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: Colors.orange.shade900,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 12),
            Text(
              explanation,
              style: const TextStyle(fontSize: 13, height: 1.4),
            ),
            const SizedBox(height: 8),
            Text(
              'Data antrean lokal TIDAK dihapus dan akan otomatis dilanjutkan setelah login ulang.',
              style: TextStyle(
                fontSize: 12.5,
                color: Colors.grey.shade700,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, 'cancel'),
          child: const Text('Batal'),
        ),
        if (showOpenQueueButton)
          OutlinedButton.icon(
            onPressed: () => Navigator.pop(ctx, 'open_queue'),
            icon: const Icon(Icons.sync_rounded, size: 16),
            label: const Text('Lihat Antrean'),
          ),
        ElevatedButton(
          onPressed: () => Navigator.pop(ctx, 'confirm'),
          style: ElevatedButton.styleFrom(
            backgroundColor: Colors.orange.shade800,
            foregroundColor: Colors.white,
          ),
          child: Text(confirmLabel),
        ),
      ],
    ),
  );

  if (choice == 'open_queue' && context.mounted) {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => SyncQueueScreen(
          storeId: storeId,
          organisasiId: organisasiId,
        ),
      ),
    );
    return false;
  }

  return choice == 'confirm';
}
