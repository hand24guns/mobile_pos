// BAGIAN BARU — Tombol "Aksi" tunggal di header (Voucher, Ongkir, Tambah Item,
// Box/Kemasan, Retur), bottom sheet grid, dialog ongkir, dan chip indikator.
part of 'penjualan_screen.dart';

extension PenjualanAksiX on _PenjualanScreenState {
  /// Jumlah aksi yang sedang aktif — ditampilkan sebagai badge di tombol Aksi.
  int get _aksiAktifCount {
    final redeemActive = ref.read(penjualanProvider).redeemPoints > 0 ? 1 : 0;
    return (_activeVoucher.isNotEmpty ? 1 : 0) +
        (_kemasanOverrideActive ? 1 : 0) +
        (_ongkir > 0 ? 1 : 0) +
        redeemActive;
  }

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
        final state = ref.read(penjualanProvider);
        final offlineRestricted = _isOfflineFirstMode && !_isOnline;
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
                      enabled: !offlineRestricted,
                      disabledHint: 'Butuh koneksi internet',
                      onTap: () => run(_showVoucherDialog),
                    ),
                    if (state.loyaltyActive && state.loyaltyCanRedeem)
                      _AksiTile(
                        icon: Icons.stars_rounded,
                        label: 'Redeem Poin',
                        sub: state.redeemPoints > 0
                            ? '-${CurrencyFormat.format(state.redeemPoints)} Poin'
                            : null,
                        color: Colors.deepPurple,
                        active: state.redeemPoints > 0,
                        enabled: !offlineRestricted,
                        disabledHint: 'Butuh koneksi internet',
                        onTap: () => run(_showRedeemPointDialog),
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
                      onTap: () => run(_showKemasanSheet),
                    ),
                    _AksiTile(
                      icon: Icons.assignment_return_outlined,
                      label: 'Retur',
                      color: Colors.red,
                      enabled: !offlineRestricted,
                      disabledHint: 'Butuh koneksi internet',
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

  // ── Hapus Redeem Point aktif ──────────────────────────────
  Future<void> _clearRedeemPoints() async {
    final state = ref.read(penjualanProvider);
    ref.read(penjualanProvider.notifier).setRedeemPoints(0);
    await _runCartMutation(() async {
      if (_isOfflineFirstMode) {
        final snap = await LocalCartRepository.setRedeemPoints(
          storeId: state.storeID,
          organisasiId: state.organisasiID,
          salesTipeId: state.salesTipeID,
          redeemPoints: 0,
          liveLoyaltyConfigOverride: _liveLoyaltyConfigOverride,
        );
        await _refreshLocalCart(snapshotOverride: snap);
      } else {
        await _refreshFromApi();
      }
    });
    _showInfoToast('Redeem poin dihapus');
    _focusSku();
  }

  // ── Modal Redeem Loyalty Point (sinkron real-time ke server) ──
  Future<void> _showRedeemPointDialog() async {
    final state = ref.read(penjualanProvider);
    if (!state.loyaltyActive) return;

    if (_isOfflineFirstMode && !_isOnline) {
      await _showWarningAlert(
        'Redeem point membutuhkan koneksi internet.',
        title: 'Butuh Koneksi Internet',
      );
      return;
    }

    if (state.returSource.isNotEmpty) {
      await _showWarningAlert(
        'Redeem point tidak berlaku pada transaksi retur.',
        title: 'Mode Retur',
      );
      return;
    }

    if (state.memberID == null) {
      await _showWarningAlert(
        'Pilih member terlebih dahulu untuk menggunakan redeem point.',
        title: 'Member Belum Dipilih',
      );
      return;
    }

    if (!mounted) return;
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => const Center(child: CircularProgressIndicator()),
    );

    Map<String, dynamic> statusRes;
    try {
      statusRes = await CartService.getMemberLoyaltyStatus(
        number: state.number,
        storeId: state.storeID,
        organisasiId: state.organisasiID,
        memberId: state.memberID!,
        voucher: _activeVoucher,
        returSource: state.returSource,
        redeemPoints: state.redeemPoints,
        deviceToken: _deviceToken,
      );
    } finally {
      if (mounted) Navigator.pop(context);
    }

    if (!mounted) return;

    if (statusRes['success'] != true || statusRes['loyalty'] is! Map) {
      await _showErrorAlert(
        statusRes['message']?.toString() ??
            'Gagal mengambil status loyalty member.',
        title: 'Gagal Memuat Loyalty',
      );
      return;
    }

    final serverLoyalty = Map<String, dynamic>.from(statusRes['loyalty'] as Map);

    Map<String, dynamic> loyalty;
    if (_isOfflineFirstMode) {
      // Pada mode Offline-First, keranjang berada di SQLite (`local_cart_items`),
      // bukan di `temp_invoice` server. Ambil saldo poin live & config dari
      // respons `getMemberLoyaltyStatus`, lalu evaluasi batas redeem terhadap
      // item keranjang lokal via `LocalLoyaltyEstimator`.
      final livePoints = (serverLoyalty['member_points'] as num?)?.toInt() ?? 0;
      _liveLoyaltyConfigOverride = serverLoyalty;
      await LocalCartRepository.updateMemberActivePoints(
        organisasiId: state.organisasiID,
        storeId: state.storeID,
        memberId: state.memberID!,
        activePoint: livePoints,
      );
      final localSnap = await LocalCartRepository.getCartSnapshot(
        storeId: state.storeID,
        organisasiId: state.organisasiID,
        liveLoyaltyConfigOverride: serverLoyalty,
        liveMemberPointsOverride: livePoints,
      );
      loyalty = localSnap.loyalty.toLoyaltyMap();
    } else {
      loyalty = serverLoyalty;
    }

    if (!mounted) return;
    ref.read(penjualanProvider.notifier).updateLoyaltyStatus(loyalty);

    final canRedeem =
        loyalty['can_redeem'] == true || loyalty['can_redeem'] == 1;
    final maxPoints = (loyalty['max_redeem_points'] as num?)?.toInt() ?? 0;
    if (!canRedeem || maxPoints <= 0) {
      final blockReason =
          (loyalty['redeem_block_reason'] ?? '').toString().trim();
      await _showWarningAlert(
        blockReason.isNotEmpty
            ? blockReason
            : 'Tidak ada item yang memenuhi syarat redeem point.',
        title: 'Redeem Point Tidak Tersedia',
      );
      return;
    }

    final memberPoints = (loyalty['member_points'] as num?)?.toInt() ?? 0;
    final ratePerPoint =
        (loyalty['redeem_value_per_point'] as num?)?.toDouble() ?? 0;
    final maxNominal =
        (loyalty['max_redeem_nominal'] as num?)?.toDouble() ?? 0;
    final policyNote =
        (loyalty['redeem_policy_note'] ?? '').toString().trim();
    final currentPts = ref.read(penjualanProvider).redeemPoints;
    final initialPts = currentPts > 0
        ? (currentPts > maxPoints ? maxPoints : currentPts)
        : 0;

    final result = await showDialog<int>(
      context: context,
      builder: (_) => _RedeemPointDialog(
        memberPoints: memberPoints,
        ratePerPoint: ratePerPoint,
        maxPoints: maxPoints,
        maxNominal: maxNominal,
        policyNote: policyNote,
        initialPoints: initialPts,
      ),
    );

    if (result != null) {
      final prevPts = ref.read(penjualanProvider).redeemPoints;
      ref.read(penjualanProvider.notifier).setRedeemPoints(result);
      await _runCartMutation(() async {
        if (_isOfflineFirstMode) {
          final latestState = ref.read(penjualanProvider);
          final snap = await LocalCartRepository.setRedeemPoints(
            storeId: latestState.storeID,
            organisasiId: latestState.organisasiID,
            salesTipeId: latestState.salesTipeID,
            redeemPoints: result,
            freshMemberPoints: memberPoints,
            liveLoyaltyConfigOverride: _liveLoyaltyConfigOverride,
          );
          await _refreshLocalCart(snapshotOverride: snap);
        } else {
          await _refreshFromApi();
        }
      });
      if (result > 0) {
        _showSuccessToast(
          'Redeem ${CurrencyFormat.format(result)} poin diterapkan',
        );
      } else if (prevPts > 0) {
        _showInfoToast('Redeem poin dihapus');
      }
    }
    _focusSku();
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
    if (result != null) {
      final safeVal = result < 0 ? 0.0 : result;
      _setState(() => _ongkir = safeVal);
      if (_isOfflineFirstMode) {
        final state = ref.read(penjualanProvider);
        await LocalCartRepository.setOngkir(
          storeId: state.storeID,
          organisasiId: state.organisasiID,
          salesTipeId: state.salesTipeID,
          ongkir: safeVal,
        );
      }
    }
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
      onRemove: _isCartSyncing ? null : () => _removeVoucher(),
    );
  }

  Widget _buildOngkirIndicator() {
    if (_ongkir <= 0) return const SizedBox.shrink();
    return _indicatorChip(
      icon: Icons.local_shipping_outlined,
      text: 'Ongkir: Rp ${CurrencyFormat.format(_ongkir)}',
      color: Colors.orange.shade800,
      onTap: _showOngkirDialog, // tap = edit
      onRemove: () async {
        _setState(() => _ongkir = 0); // ✕ = hapus
        if (_isOfflineFirstMode) {
          final state = ref.read(penjualanProvider);
          await LocalCartRepository.setOngkir(
            storeId: state.storeID,
            organisasiId: state.organisasiID,
            salesTipeId: state.salesTipeID,
            ongkir: 0,
          );
        }
      },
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
  final bool enabled;
  final String? disabledHint;
  final VoidCallback onTap;

  const _AksiTile({
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
    this.sub,
    this.active = false,
    this.enabled = true,
    this.disabledHint,
  });

  @override
  Widget build(BuildContext context) {
    final effectiveColor = enabled ? color : Colors.grey.shade500;
    final displaySub = !enabled && disabledHint != null ? disabledHint : sub;

    return InkWell(
      onTap: enabled ? onTap : null,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.all(6),
        decoration: BoxDecoration(
          color: !enabled
              ? Colors.grey.shade100
              : (active ? color.withValues(alpha: 0.10) : Colors.grey.shade50),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: !enabled
                ? Colors.grey.shade300
                : (active ? color : Colors.grey.shade300),
            width: enabled && active ? 2 : 1,
          ),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 30, color: effectiveColor),
            const SizedBox(height: 4),
            Text(
              label,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: effectiveColor,
              ),
            ),
            if (displaySub != null)
              Text(
                displaySub,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: !enabled ? 9 : 10,
                  color: effectiveColor,
                ),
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

// ── Dialog Redeem Loyalty Point ─────────────────────────────
class _RedeemPointDialog extends StatefulWidget {
  final int memberPoints;
  final double ratePerPoint;
  final int maxPoints;
  final double maxNominal;
  final String policyNote;
  final int initialPoints;

  const _RedeemPointDialog({
    required this.memberPoints,
    required this.ratePerPoint,
    required this.maxPoints,
    required this.maxNominal,
    required this.policyNote,
    required this.initialPoints,
  });

  @override
  State<_RedeemPointDialog> createState() => _RedeemPointDialogState();
}

class _RedeemPointDialogState extends State<_RedeemPointDialog> {
  late final TextEditingController _ctrl;
  String? _errorText;
  int _previewPoints = 0;

  @override
  void initState() {
    super.initState();
    _previewPoints = widget.initialPoints;
    final txt = widget.initialPoints > 0 ? widget.initialPoints.toString() : '';
    _ctrl = TextEditingController(text: txt);
    _ctrl.selection = TextSelection(baseOffset: 0, extentOffset: txt.length);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _onChanged(String val) {
    final parsed = int.tryParse(val.trim()) ?? 0;
    setState(() {
      _previewPoints = parsed < 0 ? 0 : parsed;
      if (_previewPoints > widget.maxPoints) {
        _errorText =
            'Maksimal ${CurrencyFormat.format(widget.maxPoints)} poin';
      } else {
        _errorText = null;
      }
    });
  }

  void _setMax() {
    final txt = widget.maxPoints.toString();
    _ctrl.text = txt;
    _ctrl.selection = TextSelection.collapsed(offset: txt.length);
    setState(() {
      _previewPoints = widget.maxPoints;
      _errorText = null;
    });
  }

  void _apply() {
    final raw = _ctrl.text.trim();
    final pts = raw.isEmpty ? 0 : (int.tryParse(raw) ?? -1);
    if (pts < 0) {
      setState(() => _errorText = 'Jumlah poin tidak valid');
      return;
    }
    if (pts > widget.maxPoints) {
      setState(() {
        _errorText =
            'Maksimal poin yang bisa diredeem adalah ${CurrencyFormat.format(widget.maxPoints)} poin.';
      });
      _setMax();
      return;
    }
    Navigator.pop(context, pts);
  }

  @override
  Widget build(BuildContext context) {
    final previewNominal = _previewPoints * widget.ratePerPoint;

    return AlertDialog(
      title: const Row(
        children: [
          Icon(Icons.stars_rounded, color: Colors.deepPurple),
          SizedBox(width: 8),
          Expanded(
            child: Text(
              'Redeem Loyalty Point',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Colors.grey.shade50,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: Colors.grey.shade200),
              ),
              child: Column(
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text(
                        'Saldo Aktif:',
                        style: TextStyle(fontSize: 12, color: Colors.grey),
                      ),
                      Text(
                        '${CurrencyFormat.format(widget.memberPoints)} Poin',
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text(
                        'Nilai Tukar:',
                        style: TextStyle(fontSize: 12, color: Colors.grey),
                      ),
                      Text(
                        '1 Poin = Rp ${CurrencyFormat.format(widget.ratePerPoint)}',
                        style: const TextStyle(fontSize: 12),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text(
                        'Maks. Transaksi Ini:',
                        style: TextStyle(fontSize: 12, color: Colors.grey),
                      ),
                      Flexible(
                        child: Text(
                          '${CurrencyFormat.format(widget.maxPoints)} Poin (Rp ${CurrencyFormat.format(widget.maxNominal)})',
                          textAlign: TextAlign.right,
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: Colors.deepPurple,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            if (widget.policyNote.isNotEmpty) ...[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Colors.amber.shade50,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: Colors.amber.shade300),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.info_outline,
                      size: 16,
                      color: Colors.amber.shade900,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        widget.policyNote,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: Colors.amber.shade900,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 12),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: TextField(
                    controller: _ctrl,
                    autofocus: true,
                    keyboardType: TextInputType.number,
                    textAlign: TextAlign.right,
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                    ),
                    inputFormatters: [
                      FilteringTextInputFormatter.digitsOnly,
                    ],
                    decoration: InputDecoration(
                      labelText: 'Jumlah Poin Diredeem',
                      hintText: '0',
                      errorText: _errorText,
                      border: const OutlineInputBorder(),
                      isDense: true,
                    ),
                    onChanged: _onChanged,
                    onSubmitted: (_) => _apply(),
                  ),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  height: 48,
                  child: OutlinedButton(
                    onPressed: _setMax,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.deepPurple,
                      side: const BorderSide(color: Colors.deepPurple),
                    ),
                    child: const Text(
                      'Maks',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text(
                  'Potongan diskon:',
                  style: TextStyle(fontSize: 13, color: Colors.grey),
                ),
                Text(
                  'Rp ${CurrencyFormat.format(previewNominal)}',
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.bold,
                    color: Colors.red,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, 0),
          child: const Text(
            'Hapus Redeem',
            style: TextStyle(color: Colors.red),
          ),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Batal'),
        ),
        ElevatedButton(
          onPressed: _apply,
          style: ElevatedButton.styleFrom(
            backgroundColor: Colors.deepPurple,
          ),
          child: const Text(
            'Terapkan',
            style: TextStyle(color: Colors.white),
          ),
        ),
      ],
    );
  }
}
