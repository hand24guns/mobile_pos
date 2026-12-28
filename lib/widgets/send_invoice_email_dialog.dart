import 'package:flutter/material.dart';
import '../local/offline_checkout_service.dart';
import '../local/sync_engine.dart';
import '../services/connectivity_service.dart';
import '../services/order_service.dart';
import '../services/pos_data_service.dart';

/// Menampilkan popup input alamat email untuk mengirim invoice beserta lampiran PDF.
/// Mengembalikan alamat email tujuan (termasking bila menggunakan email terdaftar member)
/// jika berhasil terkirim, `'queued:<target>'` bila masuk antrean offline, atau `null` jika dibatalkan.
Future<String?> showSendInvoiceEmailDialog({
  required BuildContext context,
  required String invoiceNumber,
  required int storeId,
  required int organisasiId,
  int memberId = 0,
  String memberNama = '',
  String initialEmail = '',
  String memberEmailMasked = '',
  bool hasMemberEmail = false,
  int localInvoiceId = 0,
  String clientTxUuid = '',
  bool isPendingOffline = false,
}) {
  return showDialog<String>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _SendInvoiceEmailDialog(
      invoiceNumber: invoiceNumber,
      storeId: storeId,
      organisasiId: organisasiId,
      memberId: memberId,
      memberNama: memberNama,
      initialEmail: initialEmail,
      memberEmailMasked: memberEmailMasked,
      hasMemberEmail: hasMemberEmail,
      localInvoiceId: localInvoiceId,
      clientTxUuid: clientTxUuid,
      isPendingOffline: isPendingOffline,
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
  final String memberEmailMasked;
  final bool hasMemberEmail;
  final int localInvoiceId;
  final String clientTxUuid;
  final bool isPendingOffline;

  const _SendInvoiceEmailDialog({
    required this.invoiceNumber,
    required this.storeId,
    required this.organisasiId,
    required this.memberId,
    required this.memberNama,
    required this.initialEmail,
    required this.memberEmailMasked,
    required this.hasMemberEmail,
    this.localInvoiceId = 0,
    this.clientTxUuid = '',
    this.isPendingOffline = false,
  });

  @override
  State<_SendInvoiceEmailDialog> createState() =>
      _SendInvoiceEmailDialogState();
}

class _SendInvoiceEmailDialogState extends State<_SendInvoiceEmailDialog> {
  static final RegExp _emailRegex = RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$');

  late final TextEditingController _emailCtrl;
  late final String _effectiveMaskedMemberEmail;
  late final bool _canUseRegisteredMemberEmail;
  bool _useRegisteredMemberEmail = false;
  bool _isSending = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    final rawInit = widget.initialEmail.trim();
    final initIsMasked = rawInit.contains('*');
    final maskedProp = widget.memberEmailMasked.trim();

    if (maskedProp.isNotEmpty) {
      _effectiveMaskedMemberEmail = maskedProp;
    } else if (initIsMasked) {
      _effectiveMaskedMemberEmail = rawInit;
    } else if (widget.memberId > 0 && rawInit.isNotEmpty) {
      _effectiveMaskedMemberEmail = PosDataService.maskEmail(rawInit);
    } else {
      _effectiveMaskedMemberEmail = '';
    }

    _canUseRegisteredMemberEmail = widget.memberId > 0 &&
        (widget.hasMemberEmail || _effectiveMaskedMemberEmail.isNotEmpty);

    // F2-3: Jika member punya email terdaftar, default kirim via server-side resolve
    // tanpa mengisi/mengekspos alamat email mentah di TextField.
    _useRegisteredMemberEmail = _canUseRegisteredMemberEmail;
    _emailCtrl = TextEditingController(
      text: (_useRegisteredMemberEmail || initIsMasked) ? '' : rawInit,
    );
  }

  @override
  void dispose() {
    _emailCtrl.dispose();
    super.dispose();
  }

  Future<void> _handleSend() async {
    if (_isSending) return;

    final targetEmail = _emailCtrl.text.trim();
    if (!_useRegisteredMemberEmail) {
      if (targetEmail.isEmpty) {
        setState(() {
          _errorMessage = 'Alamat email tujuan tidak boleh kosong!';
        });
        return;
      }
      if (!_emailRegex.hasMatch(targetEmail) || targetEmail.contains('*')) {
        setState(() {
          _errorMessage = 'Format email tidak valid!';
        });
        return;
      }
    }

    setState(() {
      _isSending = true;
      _errorMessage = null;
    });

    // F2-1 Smart Email Queue: bila invoice merupakan transaksi offline-first yang
    // belum selesai sync, tunggu singkat 3 detik bila online; bila belum ACK atau
    // sedang offline, antrekan otomatis ke `local_notification_queue`.
    String effectiveInvoiceNumber = widget.invoiceNumber;
    if (widget.isPendingOffline || widget.localInvoiceId > 0) {
      Map<String, dynamic>? localRow = await OfflineCheckoutService.findLocalInvoice(
        widget.clientTxUuid.isNotEmpty
            ? widget.clientTxUuid
            : widget.invoiceNumber,
      );
      String localStatus = (localRow?['sync_status'] ?? '').toString();
      bool isSynced =
          localStatus == 'synced' || localStatus == 'synced_with_warning';

      if (!isSynced &&
          ConnectivityService.instance.isOnline &&
          widget.clientTxUuid.isNotEmpty) {
        final waited = await SyncEngine.instance.waitForInvoiceSync(
          widget.clientTxUuid,
          timeout: const Duration(seconds: 3),
        );
        if (waited != null) {
          localRow = waited;
          localStatus = (waited['sync_status'] ?? '').toString();
          isSynced =
              localStatus == 'synced' || localStatus == 'synced_with_warning';
        }
      }

      if (!isSynced) {
        final localId = widget.localInvoiceId > 0
            ? widget.localInvoiceId
            : ((localRow?['local_id'] as num?)?.toInt() ?? 0);
        final uuid = widget.clientTxUuid.isNotEmpty
            ? widget.clientTxUuid
            : (localRow?['client_tx_uuid'] ?? '').toString();
        final queued = await OfflineCheckoutService.enqueueManualEmail(
          localInvoiceId: localId,
          clientTxUuid: uuid,
          storeId: widget.storeId,
          organisasiId: widget.organisasiId,
          recipientEmail: _useRegisteredMemberEmail ? '' : targetEmail,
          memberId: widget.memberId,
        );
        if (!mounted) return;
        if (queued) {
          final maskedTarget = _useRegisteredMemberEmail
              ? (_effectiveMaskedMemberEmail.isNotEmpty
                  ? _effectiveMaskedMemberEmail
                  : 'email terdaftar member')
              : PosDataService.maskEmail(targetEmail);
          Navigator.pop(context, 'queued:$maskedTarget');
          return;
        }
      } else {
        final srvKode = (localRow?['server_kode'] ?? '').toString().trim();
        if (srvKode.isNotEmpty) effectiveInvoiceNumber = srvKode;
      }
    }

    final res = await OrderService.sendInvoiceEmail(
      invoiceNumber: effectiveInvoiceNumber,
      storeId: widget.storeId,
      organisasiId: widget.organisasiId,
      memberId: widget.memberId,
      email: _useRegisteredMemberEmail ? '' : targetEmail,
      nama: widget.memberNama,
      useMemberEmail: _useRegisteredMemberEmail,
    );

    if (!mounted) return;

    if (res['success'] == true) {
      final serverMasked = (res['sent_to_masked'] ?? '').toString().trim();
      final displayTarget = serverMasked.isNotEmpty
          ? serverMasked
          : (_useRegisteredMemberEmail
              ? (_effectiveMaskedMemberEmail.isNotEmpty
                  ? _effectiveMaskedMemberEmail
                  : 'email terdaftar member')
              : PosDataService.maskEmail(targetEmail));
      Navigator.pop(context, displayTarget);
    } else {
      setState(() {
        _isSending = false;
        _errorMessage = res['message']?.toString().isNotEmpty == true
            ? res['message'].toString()
            : 'Gagal mengirim email invoice';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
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
                const SizedBox(height: 14),
                if (_canUseRegisteredMemberEmail) ...[
                  InkWell(
                    onTap: _isSending
                        ? null
                        : () => setState(() {
                              _useRegisteredMemberEmail = true;
                              _errorMessage = null;
                            }),
                    borderRadius: BorderRadius.circular(8),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: _useRegisteredMemberEmail
                            ? const Color(0xFF1D273B).withValues(alpha: 0.06)
                            : Colors.grey.shade50,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: _useRegisteredMemberEmail
                              ? const Color(0xFF1D273B)
                              : Colors.grey.shade300,
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            _useRegisteredMemberEmail
                                ? Icons.radio_button_checked
                                : Icons.radio_button_unchecked,
                            size: 18,
                            color: const Color(0xFF1D273B),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text(
                                  'Email terdaftar member',
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                    color: Color(0xFF1D273B),
                                  ),
                                ),
                                if (_effectiveMaskedMemberEmail.isNotEmpty)
                                  Text(
                                    _effectiveMaskedMemberEmail,
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: Colors.grey.shade700,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  InkWell(
                    onTap: _isSending
                        ? null
                        : () => setState(() {
                              _useRegisteredMemberEmail = false;
                              _errorMessage = null;
                            }),
                    borderRadius: BorderRadius.circular(8),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      child: Row(
                        children: [
                          Icon(
                            !_useRegisteredMemberEmail
                                ? Icons.radio_button_checked
                                : Icons.radio_button_unchecked,
                            size: 18,
                            color: const Color(0xFF1D273B),
                          ),
                          const SizedBox(width: 8),
                          const Expanded(
                            child: Text(
                              'Kirim ke alamat email lain',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
                if (!_useRegisteredMemberEmail)
                  TextField(
                    controller: _emailCtrl,
                    enabled: !_isSending,
                    autofocus: !_canUseRegisteredMemberEmail,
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
                ? const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      ),
                      SizedBox(width: 8),
                      Text('Mengirim...'),
                    ],
                  )
                : const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.send_rounded, size: 16),
                      SizedBox(width: 6),
                      Text('Kirim Email'),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}
