import 'package:flutter/material.dart';
import '../services/order_service.dart';

/// Menampilkan popup input alamat email untuk mengirim invoice beserta lampiran PDF.
/// Mengembalikan alamat email tujuan jika berhasil terkirim, atau `null` jika dibatalkan.
Future<String?> showSendInvoiceEmailDialog({
  required BuildContext context,
  required String invoiceNumber,
  required int storeId,
  required int organisasiId,
  int memberId = 0,
  String memberNama = '',
  String initialEmail = '',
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

  const _SendInvoiceEmailDialog({
    required this.invoiceNumber,
    required this.storeId,
    required this.organisasiId,
    required this.memberId,
    required this.memberNama,
    required this.initialEmail,
  });

  @override
  State<_SendInvoiceEmailDialog> createState() =>
      _SendInvoiceEmailDialogState();
}

class _SendInvoiceEmailDialogState extends State<_SendInvoiceEmailDialog> {
  static final RegExp _emailRegex = RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$');

  late final TextEditingController _emailCtrl;
  bool _isSending = false;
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
      _errorMessage = null;
    });

    final res = await OrderService.sendInvoiceEmail(
      invoiceNumber: widget.invoiceNumber,
      storeId: widget.storeId,
      organisasiId: widget.organisasiId,
      memberId: widget.memberId,
      email: targetEmail,
      nama: widget.memberNama,
    );

    if (!mounted) return;

    if (res['success'] == true) {
      Navigator.pop(context, targetEmail);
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
