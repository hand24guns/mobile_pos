// BAGIAN BARU — Tombol "Aksi" tunggal di header (Voucher, Ongkir, Tambah Item,
// Box/Kemasan, Retur), bottom sheet grid, dialog ongkir, dan chip indikator.
part of 'penjualan_screen.dart';

extension PenjualanAksiX on _PenjualanScreenState {
  /// Jumlah aksi yang sedang aktif — ditampilkan sebagai badge di tombol Aksi.
  int get _aksiAktifCount =>
      (_activeVoucher.isNotEmpty ? 1 : 0) +
      (_kemasanOverrideActive ? 1 : 0) +
      (_ongkir > 0 ? 1 : 0);

  // ── Tombol tunggal di header ──────────────────────────────
  Widget _buildAksiButton({
    required double iconSize,
    required double hPad,
    required double vPad,
    double? fontSize,
  }) {
    final n = _aksiAktifCount;
    return Badge(
      isLabelVisible: n > 0,
      label: Text('$n'),
      child: ElevatedButton.icon(
        onPressed: _showAksiSheet,
        icon: Icon(Icons.apps_rounded, size: iconSize),
        label: Text('Aksi', style: TextStyle(fontSize: fontSize)),
        style: ElevatedButton.styleFrom(
          backgroundColor: const Color(0xFF1D273B),
          foregroundColor: Colors.white,
          padding: EdgeInsets.symmetric(horizontal: hPad, vertical: vPad),
          minimumSize: Size.zero,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
      ),
    );
  }

  // ── Bottom sheet grid aksi ────────────────────────────────
  Future<void> _showAksiSheet() async {
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      constraints: const BoxConstraints(maxWidth: 640),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) {
        void run(VoidCallback fn) {
          Navigator.pop(ctx);
          fn();
        }

        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Aksi Transaksi',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 12),
                GridView.count(
                  crossAxisCount: 3,
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  mainAxisSpacing: 10,
                  crossAxisSpacing: 10,
                  childAspectRatio: 1.3,
                  children: [
                    _AksiTile(
                      icon: Icons.confirmation_number_outlined,
                      label: 'Voucher',
                      sub: _activeVoucher.isNotEmpty ? _activeVoucher : null,
                      color: Colors.indigo,
                      active: _activeVoucher.isNotEmpty,
                      onTap: () => run(_showVoucherDialog),
                    ),
                    _AksiTile(
                      icon: Icons.local_shipping_outlined,
                      label: 'Ongkir',
                      sub: _ongkir > 0
                          ? 'Rp ${CurrencyFormat.format(_ongkir)}'
                          : null,
                      color: Colors.orange.shade800,
                      active: _ongkir > 0,
                      onTap: () => run(_showOngkirDialog),
                    ),
                    _AksiTile(
                      icon: Icons.add_circle_outline,
                      label: 'Tambah Item',
                      color: Colors.green.shade700,
                      onTap: () => run(_showAddItemSheet),
                    ),
                    _AksiTile(
                      icon: Icons.inventory_2_outlined,
                      label: 'Box / Kemasan',
                      sub: _kemasanOverrideActive ? _kemasanSummary : null,
                      color: const Color(0xFF1D273B),
                      active: _kemasanOverrideActive,
                      // TODO: samakan dengan method yang dipanggil oleh
                      // _buildKemasanButton di kemasan.dart
                      onTap: () => run(_showKemasanSheet),
                    ),
                    _AksiTile(
                      icon: Icons.assignment_return_outlined,
                      label: 'Retur',
                      color: Colors.red,
                      onTap: () => run(_showReturDialog),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  // ── Dialog input / edit ongkir ────────────────────────────
  Future<void> _showOngkirDialog() async {
    // Retur: ongkir tidak berlaku (server juga mengabaikannya)
    if (ref.read(penjualanProvider).returSource.isNotEmpty) {
      await _showWarningAlert(
        'Ongkir tidak berlaku untuk transaksi retur.',
        title: 'Tidak Berlaku untuk Retur',
      );
      return;
    }
    final result = await showDialog<double>(
      context: context,
      builder: (_) => _OngkirDialog(initial: _ongkir),
    );
    if (result != null) _setState(() => _ongkir = result < 0 ? 0 : result);
    _focusSku();
  }

  // ── Indikator di bawah baris tombol header ────────────────
  Widget _buildVoucherIndicator() {
    if (_activeVoucher.isEmpty) return const SizedBox.shrink();
    return _indicatorChip(
      icon: Icons.confirmation_number_outlined,
      text: 'Voucher: $_activeVoucher',
      color: Colors.indigo,
      onTap: _showVoucherDialog,
    );
  }

  Widget _buildOngkirIndicator() {
    if (_ongkir <= 0) return const SizedBox.shrink();
    return _indicatorChip(
      icon: Icons.local_shipping_outlined,
      text: 'Ongkir: Rp ${CurrencyFormat.format(_ongkir)}',
      color: Colors.orange.shade800,
      onTap: _showOngkirDialog, // tap = edit
      onRemove: () => _setState(() => _ongkir = 0), // ✕ = hapus
    );
  }

  Widget _indicatorChip({
    required IconData icon,
    required String text,
    required Color color,
    required VoidCallback onTap,
    VoidCallback? onRemove,
  }) {
    return Align(
      alignment: Alignment.centerLeft,
      child: Padding(
        padding: const EdgeInsets.only(top: 4),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(16),
          child: Container(
            padding: const EdgeInsets.fromLTRB(10, 4, 6, 4),
            decoration: BoxDecoration(
              color: color.withOpacity(0.08),
              border: Border.all(color: color),
              borderRadius: BorderRadius.circular(16),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 14, color: color),
                const SizedBox(width: 6),
                Text(
                  text,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: color,
                  ),
                ),
                const SizedBox(width: 4),
                Icon(Icons.edit_outlined, size: 13, color: color),
                if (onRemove != null)
                  InkWell(
                    onTap: onRemove,
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: Icon(Icons.close, size: 15, color: color),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ── Tile aksi ───────────────────────────────────────────────
class _AksiTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final String? sub;
  final Color color;
  final bool active;
  final VoidCallback onTap;

  const _AksiTile({
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
    this.sub,
    this.active = false,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.all(6),
        decoration: BoxDecoration(
          color: active ? color.withOpacity(0.10) : Colors.grey.shade50,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: active ? color : Colors.grey.shade300,
            width: active ? 2 : 1,
          ),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 30, color: color),
            const SizedBox(height: 4),
            Text(
              label,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: color,
              ),
            ),
            if (sub != null)
              Text(
                sub!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 10, color: color),
              ),
          ],
        ),
      ),
    );
  }
}

// ── Dialog ongkir (controller sendiri, aman dari dispose) ───
class _OngkirDialog extends StatefulWidget {
  final double initial;
  const _OngkirDialog({required this.initial});

  @override
  State<_OngkirDialog> createState() => _OngkirDialogState();
}

class _OngkirDialogState extends State<_OngkirDialog> {
  late final TextEditingController _ctrl;

  @override
  void initState() {
    super.initState();
    final txt = widget.initial > 0
        ? CurrencyInputFormatter.thousands(widget.initial.toStringAsFixed(0))
        : '';
    _ctrl = TextEditingController(text: txt);
    _ctrl.selection = TextSelection(baseOffset: 0, extentOffset: txt.length);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _save() {
    final v = _ctrl.text.trim().isEmpty
        ? 0.0
        : CurrencyInputFormatter.toNumber(_ctrl.text).toDouble();
    Navigator.pop(context, v); // 0 = tanpa ongkir
  }

  @override
  Widget build(BuildContext context) {
    final isEdit = widget.initial > 0;
    return AlertDialog(
      title: Text(isEdit ? 'Ubah Ongkir' : 'Input Ongkir'),
      content: TextField(
        controller: _ctrl,
        autofocus: true,
        keyboardType: TextInputType.number,
        inputFormatters: [
          FilteringTextInputFormatter.digitsOnly,
          CurrencyInputFormatter(), // separator ribuan live
        ],
        decoration: const InputDecoration(
          labelText: 'Nominal Ongkir',
          prefixText: 'Rp ',
          border: OutlineInputBorder(),
        ),
        onSubmitted: (_) => _save(),
      ),
      actions: [
        if (isEdit)
          TextButton(
            onPressed: () => Navigator.pop(context, 0.0),
            child: const Text('Hapus', style: TextStyle(color: Colors.red)),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Batal'),
        ),
        ElevatedButton(
          onPressed: _save,
          style: ElevatedButton.styleFrom(
            backgroundColor: const Color(0xFF1D273B),
          ),
          child: const Text('Simpan', style: TextStyle(color: Colors.white)),
        ),
      ],
    );
  }
}
