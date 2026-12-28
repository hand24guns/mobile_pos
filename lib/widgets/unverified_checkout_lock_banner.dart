import 'package:flutter/material.dart';
import '../services/pending_checkout_store.dart';

/// Banner non-dismissible yang tampil di bagian atas layar Penjualan ketika
/// transaksi sebelumnya berakhir dalam status belum terverifikasi (F2).
/// Keranjang, tombol Bayar, dan tombol Pending dikunci sampai status dicek.
class UnverifiedCheckoutLockBanner extends StatelessWidget {
  final PendingCheckoutRecord record;
  final VoidCallback onVerifyPressed;

  const UnverifiedCheckoutLockBanner({
    super.key,
    required this.record,
    required this.onVerifyPressed,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.deepOrange.shade50,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(color: Colors.deepOrange.shade300, width: 1.5),
          ),
        ),
        child: Row(
          children: [
            Icon(
              Icons.lock_clock_rounded,
              color: Colors.deepOrange.shade800,
              size: 24,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'Transaksi Belum Terverifikasi (ID: ${record.shortId})',
                    style: TextStyle(
                      color: Colors.deepOrange.shade900,
                      fontWeight: FontWeight.bold,
                      fontSize: 13,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'Keranjang dikunci (edit, Bayar, dan Pending dinonaktifkan) hingga status dicek di server.',
                    style: TextStyle(
                      color: Colors.deepOrange.shade900,
                      fontSize: 11.5,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            ElevatedButton.icon(
              onPressed: onVerifyPressed,
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.deepOrange.shade700,
                foregroundColor: Colors.white,
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              icon: const Icon(Icons.sync_rounded, size: 16),
              label: const Text(
                'Cek Status',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Dialog jalan keluar manual yang eksplisit dan teraudit (F2):
/// Hanya untuk kondisi operasional darurat setelah supervisor memastikan
/// transaksi tidak tercatat di server. Mengembalikan alasan/catatan non-kosong
/// jika dikonfirmasi, atau `null` jika dibatalkan.
Future<String?> showSupervisorCheckoutOverrideDialog(
  BuildContext context, {
  required PendingCheckoutRecord record,
}) {
  return showDialog<String>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _SupervisorCheckoutOverrideDialog(record: record),
  );
}

class _SupervisorCheckoutOverrideDialog extends StatefulWidget {
  final PendingCheckoutRecord record;

  const _SupervisorCheckoutOverrideDialog({required this.record});

  @override
  State<_SupervisorCheckoutOverrideDialog> createState() =>
      _SupervisorCheckoutOverrideDialogState();
}

class _SupervisorCheckoutOverrideDialogState
    extends State<_SupervisorCheckoutOverrideDialog> {
  final TextEditingController _reasonController = TextEditingController();
  bool _acknowledged = false;

  @override
  void dispose() {
    _reasonController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reason = _reasonController.text.trim();
    final canConfirm = _acknowledged && reason.length >= 5;
    return PopScope(
      canPop: false,
      child: AlertDialog(
        title: const Row(
          children: [
            Icon(
              Icons.admin_panel_settings_outlined,
              color: Colors.red,
              size: 24,
            ),
            SizedBox(width: 8),
            Expanded(
              child: Text(
                'Abaikan Setelah Konfirmasi Supervisor',
                style: TextStyle(fontSize: 16),
              ),
            ),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Gunakan opsi ini HANYA jika supervisor sudah memeriksa langsung di backoffice / Invoice List dan memastikan transaksi ID ${widget.record.shortId} TIDAK tercatat di server.',
                style: const TextStyle(fontSize: 13),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _reasonController,
                maxLines: 2,
                decoration: const InputDecoration(
                  labelText: 'Nama Supervisor & Alasan (wajib)',
                  hintText: 'Contoh: SPV Andi - sudah cek Invoice List kosong',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 10),
              CheckboxListTile(
                value: _acknowledged,
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                dense: true,
                title: const Text(
                  'Supervisor sudah memastikan transaksi ini belum tercatat di server. Kejadian ini akan dicatat ke log audit.',
                  style: TextStyle(fontSize: 12),
                ),
                onChanged: (v) => setState(() => _acknowledged = v == true),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, null),
            child: const Text('Batal'),
          ),
          ElevatedButton(
            onPressed:
                canConfirm ? () => Navigator.pop(context, reason) : null,
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red.shade700,
              foregroundColor: Colors.white,
            ),
            child: const Text('Konfirmasi & Buka Kunci'),
          ),
        ],
      ),
    );
  }
}
