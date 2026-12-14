import 'package:dio/dio.dart';
import 'package:flutter/material.dart';

import '../local/local_checkout_repository.dart';
import '../services/connectivity_service.dart';
import '../services/order_service.dart';
import '../services/sync_engine.dart';

/// Hasil pengiriman email invoice dari [showSendInvoiceEmailResultDialog].
class SendInvoiceEmailResult {
  final String email;
  final bool queued;
  final String invoiceNumber;

  const SendInvoiceEmailResult({
    required this.email,
    required this.queued,
    required this.invoiceNumber,
  });
}

/// Menampilkan popup input alamat email untuk mengirim invoice beserta lampiran PDF.
/// Mengembalikan alamat email tujuan jika berhasil terkirim/diantrekan, atau `null` jika dibatalkan.
///
/// Dipertahankan 100% backward compatible untuk seluruh pemanggil eksisting
/// (termasuk `InvoiceListScreen`).
Future<String?> showSendInvoiceEmailDialog({
  required BuildContext context,
  required String invoiceNumber,
  required int storeId,
  required int organisasiId,
  int memberId = 0,
  String memberNama = '',
  String initialEmail = '',
  int? localInvoiceId,
  String? clientTxUuid,
}) async {
  final result = await showSendInvoiceEmailResultDialog(
    context: context,
    invoiceNumber: invoiceNumber,
    storeId: storeId,
    organisasiId: organisasiId,
    memberId: memberId,
    memberNama: memberNama,
    initialEmail: initialEmail,
    localInvoiceId: localInvoiceId,
    clientTxUuid: clientTxUuid,
  );
  return result?.email;
}

/// Versi lengkap dialog Kirim Email yang juga mengembalikan status [SendInvoiceEmailResult.queued]
/// (apakah email langsung terkirim atau masuk antrean `local_notification_queue`).
Future<SendInvoiceEmailResult?> showSendInvoiceEmailResultDialog({
  required BuildContext context,
  required String invoiceNumber,
  required int storeId,
  required int organisasiId,
  int memberId = 0,
  String memberNama = '',
  String initialEmail = '',
  int? localInvoiceId,
  String? clientTxUuid,
  Duration syncWaitTimeout = const Duration(seconds: 3),
  Dio? dioOverride,
}) {
  return showDialog<SendInvoiceEmailResult>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _SendInvoiceEmailDialog(
      invoiceNumber: invoiceNumber,
      storeId: storeId,
      organisasiId: organisasiId,
      memberId: memberId,
      memberNama: memberNama,
      initialEmail: initialEmail,
      localInvoiceId: localInvoiceId,
      clientTxUuid: clientTxUuid,
      syncWaitTimeout: syncWaitTimeout,
      dioOverride: dioOverride,
    ),
  );
}

class _SendInvoiceEmailDialog extends StatefulWidget {
  final String invoiceNumber;
  final int storeId;
  final int organisasiId;
  final int memberId;
  final String memberNama;
  final String initialEmail;
  final int? localInvoiceId;
  final String? clientTxUuid;
  final Duration syncWaitTimeout;
  final Dio? dioOverride;

  const _SendInvoiceEmailDialog({
    required this.invoiceNumber,
    required this.storeId,
    required this.organisasiId,
    required this.memberId,
    required this.memberNama,
    required this.initialEmail,
    this.localInvoiceId,
    this.clientTxUuid,
    this.syncWaitTimeout = const Duration(seconds: 3),
    this.dioOverride,
  });

  @override
  State<_SendInvoiceEmailDialog> createState() =>
      _SendInvoiceEmailDialogState();
}

class _SendInvoiceEmailDialogState extends State<_SendInvoiceEmailDialog> {
  static final RegExp _emailRegex = RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$');

  late final TextEditingController _emailCtrl;
  bool _isSending = false;
  String _statusLabel = 'Mengirim...';
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _emailCtrl = TextEditingController(text: widget.initialEmail.trim());
  }

  @override
  void dispose() {
    _emailCtrl.dispose();
    super.dispose();
  }

  Future<void> _handleSend() async {
    if (_isSending) return;

    final targetEmail = _emailCtrl.text.trim();
    if (targetEmail.isEmpty) {
      setState(() {
        _errorMessage = 'Alamat email tujuan tidak boleh kosong!';
      });
      return;
    }
    if (!_emailRegex.hasMatch(targetEmail)) {
      setState(() {
        _errorMessage = 'Format email tidak valid!';
      });
      return;
    }

    setState(() {
      _isSending = true;
      _statusLabel = 'Mengirim...';
      _errorMessage = null;
    });

    // Jalur Online Eksisting (bukan invoice lokal offline-first)
    if (widget.localInvoiceId == null || widget.localInvoiceId! <= 0) {
      final res = await OrderService.sendInvoiceEmail(
        invoiceNumber: widget.invoiceNumber,
        storeId: widget.storeId,
        organisasiId: widget.organisasiId,
        memberId: widget.memberId,
        email: targetEmail,
        nama: widget.memberNama,
        dioOverride: widget.dioOverride,
      );

      if (!mounted) return;

      if (res['success'] == true) {
        Navigator.pop(
          context,
          SendInvoiceEmailResult(
            email: targetEmail,
            queued: false,
            invoiceNumber: widget.invoiceNumber,
          ),
        );
      } else {
        setState(() {
          _isSending = false;
          _errorMessage = res['message']?.toString().isNotEmpty == true
              ? res['message'].toString()
              : 'Gagal mengirim email invoice';
        });
      }
      return;
    }

    // ── Jalur Smart Queue Offline-First (Phase 4) ──────────────────────
    final localId = widget.localInvoiceId!;
    var syncInfo = await LocalCheckoutRepository.getInvoiceSyncInfo(localId);
    final isOnline = ConnectivityService.instance.isOnline;

    // Jika invoice offline belum synced & sedang online → trigger sync & tunggu
    // singkat 2–3 detik agar jika ACK cepat, email bisa langsung dikirim.
    if (syncInfo != null &&
        !syncInfo.isSynced &&
        isOnline &&
        !SyncEngine.instance.state.authRequired) {
      if (mounted) {
        setState(() => _statusLabel = 'Menunggu sync...');
      }
      syncInfo = await SyncEngine.instance.waitForInvoiceSync(
        localId,
        timeout: widget.syncWaitTimeout,
        dioOverride: widget.dioOverride,
      );
    }

    if (!mounted) return;

    final effectiveKode = syncInfo?.effectiveKode ?? widget.invoiceNumber;
    final effectiveUuid =
        (widget.clientTxUuid?.trim().isNotEmpty == true)
            ? widget.clientTxUuid!.trim()
            : (syncInfo?.clientTxUuid ?? '');

    // Bila sudah ACK & sedang online → coba kirim langsung memakai `final_kode`
    if (syncInfo != null &&
        syncInfo.isSynced &&
        ConnectivityService.instance.isOnline &&
        !SyncEngine.instance.state.authRequired) {
      if (mounted) {
        setState(() => _statusLabel = 'Mengirim...');
      }
      final res = await OrderService.sendInvoiceEmail(
        invoiceNumber: effectiveKode,
        storeId: widget.storeId,
        organisasiId: widget.organisasiId,
        memberId: widget.memberId,
        email: targetEmail,
        nama: widget.memberNama,
        dioOverride: widget.dioOverride,
      );

      if (!mounted) return;

      if (res['success'] == true) {
        Navigator.pop(
          context,
          SendInvoiceEmailResult(
            email: targetEmail,
            queued: false,
            invoiceNumber: effectiveKode,
          ),
        );
        return;
      }

      // Error validasi/bisnis dari server (bukan masalah jaringan) → tampilkan pesan
      if (res['network_error'] != true) {
        setState(() {
          _isSending = false;
          _errorMessage = res['message']?.toString().isNotEmpty == true
              ? res['message'].toString()
              : 'Gagal mengirim email invoice';
        });
        return;
      }
    }

    // Masih offline / belum ACK dalam 3 detik / jaringan terputus →
    // antrekan ke local_notification_queue agar otomatis terkirim setelah sync.
    final enqueued = await LocalCheckoutRepository.enqueueManualEmail(
      localInvoiceId: localId,
      clientTxUuid: effectiveUuid,
      storeId: widget.storeId,
      organisasiId: widget.organisasiId,
      memberId: widget.memberId,
      email: targetEmail,
      memberNama: widget.memberNama,
    );

    if (!mounted) return;

    if (enqueued) {
      SyncEngine.instance.triggerSync();
      Navigator.pop(
        context,
        SendInvoiceEmailResult(
          email: targetEmail,
          queued: true,
          invoiceNumber: effectiveKode,
        ),
      );
    } else {
      setState(() {
        _isSending = false;
        _errorMessage = 'Gagal menyimpan antrean email lokal.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final isOfflineLocal = widget.localInvoiceId != null &&
        widget.localInvoiceId! > 0 &&
        !ConnectivityService.instance.isOnline;

    return PopScope(
      canPop: !_isSending,
      child: AlertDialog(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
        ),
        title: const Row(
          children: [
            Icon(Icons.email_outlined, color: Color(0xFF1D273B)),
            SizedBox(width: 8),
            Expanded(
              child: Text(
                'Kirim Email Invoice',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
        content: SingleChildScrollView(
          child: SizedBox(
            width: 360,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text.rich(
                  TextSpan(
                    style: TextStyle(
                      fontSize: 13,
                      color: Colors.grey.shade700,
                      height: 1.4,
                    ),
                    children: [
                      const TextSpan(text: 'Kirim invoice '),
                      TextSpan(
                        text: widget.invoiceNumber,
                        style: const TextStyle(
                          fontWeight: FontWeight.bold,
                          color: Color(0xFF1D273B),
                        ),
                      ),
                      const TextSpan(text: ' via email beserta lampiran PDF:'),
                    ],
                  ),
                ),
                if (isOfflineLocal) ...[
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.orange.shade50,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: Colors.orange.shade200),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          Icons.schedule_send_outlined,
                          size: 16,
                          color: Colors.orange.shade800,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Perangkat sedang offline. Email akan masuk antrean dan otomatis terkirim setelah sinkronisasi.',
                            style: TextStyle(
                              fontSize: 12,
                              color: Colors.orange.shade900,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 14),
                TextField(
                  controller: _emailCtrl,
                  enabled: !_isSending,
                  autofocus: true,
                  keyboardType: TextInputType.emailAddress,
                  textInputAction: TextInputAction.send,
                  onSubmitted: (_) => _handleSend(),
                  onChanged: (_) {
                    if (_errorMessage != null) {
                      setState(() => _errorMessage = null);
                    } else {
                      setState(() {});
                    }
                  },
                  decoration: InputDecoration(
                    labelText: 'Alamat Email Tujuan',
                    hintText: 'nama@domain.com',
                    prefixIcon: const Icon(Icons.mail_outline),
                    suffixIcon: !_isSending && _emailCtrl.text.isNotEmpty
                        ? IconButton(
                            icon: const Icon(Icons.close, size: 18),
                            tooltip: 'Hapus',
                            onPressed: () {
                              _emailCtrl.clear();
                              setState(() => _errorMessage = null);
                            },
                          )
                        : null,
                    border: const OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                if (_errorMessage != null) ...[
                  const SizedBox(height: 8),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(
                        Icons.error_outline,
                        color: Colors.red,
                        size: 16,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          _errorMessage!,
                          style: const TextStyle(
                            color: Colors.red,
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: _isSending ? null : () => Navigator.pop(context, null),
            child: const Text('Batal'),
          ),
          ElevatedButton(
            onPressed: _isSending ? null : _handleSend,
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF1D273B),
              foregroundColor: Colors.white,
            ),
            child: _isSending
                ? Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(_statusLabel),
                    ],
                  )
                : Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        isOfflineLocal
                            ? Icons.schedule_send_rounded
                            : Icons.send_rounded,
                        size: 16,
                      ),
                      const SizedBox(width: 6),
                      Text(isOfflineLocal ? 'Antrekan Email' : 'Kirim Email'),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}
