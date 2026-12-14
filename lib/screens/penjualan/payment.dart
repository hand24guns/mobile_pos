// AUTO-SPLIT FROM penjualan_screen.dart — bagian: Proses bayar, kirim WA/Email, reset transaksi, print invoice/kitchen.
// Berisi method/widget yang dipindah ke extension agar file utama lebih ringkas.
// Behavior identik dengan versi monolitik sebelumnya.
part of 'penjualan_screen.dart';

extension PenjualanPaymentX on _PenjualanScreenState {
  // Cek apakah cara bayar yang dipilih adalah tunai (nama mengandung
  // cash/tunai). Logikanya sama dengan deteksi di PrinterHelper.
  bool _isCashCaraBayarId(int id) {
    final row = _caraBayarList.firstWhere(
      (c) => int.tryParse(c['dim_carabayar_id'].toString()) == id,
      orElse: () => {'nama': ''},
    );
    final nama = (row['nama'] ?? '').toString().toLowerCase();
    return nama.contains('cash') || nama.contains('tunai');
  }

  Future<void> _prosesBayar() async {
    var state = ref.read(penjualanProvider);

    // Ongkir & loyalty ditangkap di awal: _resetTransaksi() akan mengosongkannya,
    // sedangkan dialog sukses / print / share masih butuh nilainya.
    // Retur tidak membawa ongkir atau redeem poin (server juga mengabaikan).
    final isRetur = state.returSource.isNotEmpty;
    final ongkir = isRetur ? 0.0 : _ongkir;
    final redeemPoints = isRetur ? 0 : state.redeemPoints;
    final redeemDiscount = isRetur ? 0.0 : state.redeemDiscount;
    final activeVoucherSnapshot = isRetur ? '' : _activeVoucher;
    final grandTotal = state.total + ongkir; // total barang (setelah redeem) + ongkir

    if (state.items.isEmpty) {
      await _showWarningAlert(
        'Tambahkan produk terlebih dahulu sebelum memproses pembayaran.',
        title: 'Belum Ada Produk',
      );
      return;
    }
    if (_activeVoucher.isNotEmpty && !state.items.any((it) => !it.isFree)) {
      _setState(() => _activeVoucher = '');
    }
    if (state.caraBayarID == 0) {
      await _showWarningAlert(
        'Silakan pilih cara bayar terlebih dahulu.',
        title: 'Cara Bayar Belum Dipilih',
      );
      return;
    }
    // Non-cash: nominal bayar SELALU = total (tidak ada kembalian),
    // supaya nilai payment tidak selisih dengan total.
    if (!_isCashCaraBayarId(state.caraBayarID) &&
        state.nominalBayar != grandTotal) {
      ref.read(penjualanProvider.notifier).setNominalBayar(grandTotal);
      _nominalController.text = CurrencyInputFormatter.thousands(
        grandTotal.toStringAsFixed(0),
      );
      state = ref.read(penjualanProvider); // baca ulang state terbaru
    }
    if (state.nominalBayar < grandTotal) {
      await _showWarningAlert(
        'Nominal bayar kurang dari total transaksi.',
        title: 'Nominal Bayar Kurang',
      );
      return;
    }

    final confirm = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Konfirmasi Pembayaran'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text('Total'),
                Text(
                  'Rp ${CurrencyFormat.format(grandTotal)}',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
              ],
            ),
            if (redeemPoints > 0 && redeemDiscount > 0)
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Flexible(
                    child: Text(
                      'Redeem Point (-${CurrencyFormat.format(redeemPoints)} Poin)',
                      style: const TextStyle(
                        fontSize: 12,
                        color: Colors.deepPurple,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '- Rp ${CurrencyFormat.format(redeemDiscount)}',
                    style: const TextStyle(
                      fontSize: 12,
                      color: Colors.red,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            if (ongkir > 0)
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    '  (termasuk ongkir)',
                    style: TextStyle(
                      fontSize: 12,
                      color: Colors.grey.shade600,
                    ),
                  ),
                  Text(
                    'Rp ${CurrencyFormat.format(ongkir)}',
                    style: TextStyle(
                      fontSize: 12,
                      color: Colors.grey.shade600,
                    ),
                  ),
                ],
              ),
            if (state.loyaltyActive &&
                state.loyaltyCanEarn &&
                state.memberID != null &&
                !isRetur &&
                state.estimatedEarnPoints > 0)
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'Estimasi Poin Didapat',
                    style: TextStyle(
                      fontSize: 12,
                      color: Colors.green.shade700,
                    ),
                  ),
                  Text(
                    '+${CurrencyFormat.format(state.estimatedEarnPoints)} Poin',
                    style: TextStyle(
                      fontSize: 12,
                      color: Colors.green.shade700,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text('Bayar'),
                Text('Rp ${CurrencyFormat.format(state.nominalBayar)}'),
              ],
            ),
            const Divider(),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text(
                  'Kembalian',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
                Text(
                  'Rp ${CurrencyFormat.format(state.nominalBayar - grandTotal)}',
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 18,
                    color: Color(0xFF1D273B),
                  ),
                ),
              ],
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Batal'),
          ),
          StatefulBuilder(
            builder: (ctx, setDialogState) {
              bool isSubmitting = false;
              return ElevatedButton(
                onPressed: isSubmitting
                    ? null
                    : () {
                        setDialogState(() => isSubmitting = true);
                        Navigator.pop(context, true);
                      },
                style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF1D273B)),
                child: isSubmitting
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.white),
                      )
                    : const Text('Proses',
                        style: TextStyle(color: Colors.white)),
              );
            },
          ),
        ],
      ),
    );

    if (confirm != true) return;

    final keteranganSnapshot = _keteranganController.text.trim();

    // ── Dual-Mode Checkout (Phase 4) ────────────────────────────
    // Saat _isOfflineFirstMode == false: jalankan 100% jalur online eksisting
    // (OrderService.checkoutOrder) tanpa perubahan kontrak.
    if (_isOfflineFirstMode) {
      if (activeVoucherSnapshot.isEmpty && redeemPoints == 0) {
        await _prosesBayarOfflineStandard(
          state: state,
          ongkir: ongkir,
          keterangan: keteranganSnapshot,
        );
      } else {
        await _prosesBayarStrictOnline(
          state: state,
          ongkir: ongkir,
          voucherKode: activeVoucherSnapshot,
          redeemPoints: redeemPoints,
          keterangan: keteranganSnapshot,
        );
      }
      return;
    }

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => const Center(child: CircularProgressIndicator()),
    );

    try {
      final session = await SessionService.getSession();

      final res = await OrderService.checkoutOrder(
        number: state.number,
        caraBayarId: state.caraBayarID,
        storeId: state.storeID,
        organisasiId: state.organisasiID,
        userId: session['user_id'],
        salesTipeId: state.salesTipeID,
        memberId: state.memberID ?? 0,
        voucher: activeVoucherSnapshot,
        returSource: ref.read(penjualanProvider).returSource,
        nominalBayar: state.nominalBayar,
        deviceToken: _deviceToken,
        keterangan: _keteranganController.text.trim(),
        pendingOrderId: _activePendingOrderID ?? 0,
        ongkir: ongkir,
        redeemPoints: redeemPoints,
      );

      if (mounted) Navigator.pop(context); // tutup loading

      if (res['success'] == true) {
        final kembalian = res['kembalian'];
        final rawInvNum =
            (res['number'] ?? res['nomor_invoice'] ?? '').toString().trim();
        final invoiceNumber = rawInvNum.isNotEmpty ? rawInvNum : state.number;
        final Map<String, dynamic>? loyaltySnapshot = (res['loyalty'] is Map)
            ? Map<String, dynamic>.from(res['loyalty'] as Map)
            : null;

        _kirimWADanEmail(
          invoiceNumber: invoiceNumber,
          storeID: state.storeID,
          organisasiID: state.organisasiID,
          memberID: state.memberID,
        );

        if (mounted) {
          String? sentEmail;
          await showDialog(
            context: context,
            builder: (dialogCtx) => StatefulBuilder(
              builder: (dialogCtx, setDialogState) => AlertDialog(
                title: const Text('Transaksi Berhasil!'),
                content: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.check_circle,
                      color: Colors.green,
                      size: 64,
                    ),
                    const SizedBox(height: 16),
                    Text(
                      'Kembalian: Rp ${CurrencyFormat.format(kembalian)}',
                      style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    _buildLoyaltySuccessChips(
                      loyaltySnapshot,
                      memberSelected: state.memberID != null,
                    ),
                    if (sentEmail != null) ...[
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.green.shade50,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: Colors.green.shade200),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.mark_email_read_outlined,
                              size: 16,
                              color: Colors.green.shade700,
                            ),
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                'Email terkirim ke $sentEmail',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: Colors.green.shade800,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
                actions: [
                  // -- Kirim Email Invoice --
                  TextButton.icon(
                    onPressed: () async {
                      final sentTo = await showSendInvoiceEmailDialog(
                        context: dialogCtx,
                        invoiceNumber: invoiceNumber,
                        storeId: state.storeID,
                        organisasiId: state.organisasiID,
                        memberId: state.memberID ?? 0,
                        memberNama: state.memberNama,
                        initialEmail: sentEmail ?? state.memberEmail,
                      );
                      if (sentTo != null) {
                        if (dialogCtx.mounted) {
                          setDialogState(() => sentEmail = sentTo);
                        }
                        _showSuccessToast(
                          'Invoice $invoiceNumber berhasil dikirim ke $sentTo',
                        );
                      }
                    },
                    icon: const Icon(Icons.email_outlined, size: 18),
                    label: const Text('Kirim Email'),
                  ),
                  // -- Share Invoice --
                  TextButton.icon(
                    onPressed: () => _shareInvoice(
                      invoiceNumber: invoiceNumber,
                      kembalian: (kembalian as num).toDouble(),
                      currentState: state,
                      ongkir: ongkir,
                      loyaltyInfo: loyaltySnapshot,
                    ),
                    icon: const Icon(Icons.share, size: 18),
                    label: const Text('Share ...'),
                  ),
                  // ── Tombol Print — adaptif FnB vs non-FnB ───────
                  if (_isFnb)
                    // FnB: satu tombol → buka bottom sheet pilih
                    // Customer / Kitchen / Keduanya
                    TextButton.icon(
                      onPressed: () async {
                        final caraBayar = _caraBayarList.firstWhere(
                              (c) =>
                                  int.parse(
                                    c['dim_carabayar_id'].toString(),
                                  ) ==
                                  state.caraBayarID,
                              orElse: () => {'nama': ''},
                            )['nama'] as String? ??
                            '';
                        Navigator.pop(dialogCtx); // tutup dialog sukses dulu
                        await _showPrintSheet(
                          invoiceNumber: invoiceNumber,
                          kembalian: (kembalian as num).toDouble(),
                          caraBayar: caraBayar,
                          currentState: state,
                          ongkir: ongkir,
                          loyaltyInfo: loyaltySnapshot,
                          voucherKode: activeVoucherSnapshot,
                        );
                        // Pending order (jika ada) sudah di-void atomic di
                        // server saat prosesBayar sukses — di sini cukup
                        // bersihkan state lokal.
                        if (mounted) {
                          _setState(() => _activePendingOrderID = null);
                          _resetTransaksi();
                        }
                      },
                      icon: const Icon(Icons.print, size: 18),
                      label: const Text('Print'),
                    )
                  else
                    // Non-FnB (retail): langsung print customer copy
                    TextButton.icon(
                      onPressed: () async {
                        final caraBayar = _caraBayarList.firstWhere(
                              (c) =>
                                  int.tryParse(
                                    c['dim_carabayar_id'].toString(),
                                  ) ==
                                  state.caraBayarID,
                              orElse: () => {'nama': ''},
                            )['nama'] as String? ??
                            '';
                        await _handlePrint(
                          invoiceNumber: invoiceNumber,
                          kembalian: (kembalian as num).toDouble(),
                          caraBayar: caraBayar,
                          currentState: state,
                          ongkir: ongkir,
                          printCustomer: true,
                          printKitchen: false,
                          loyaltyInfo: loyaltySnapshot,
                          voucherKode: activeVoucherSnapshot,
                        );
                        if (mounted) {
                          if (dialogCtx.mounted) Navigator.pop(dialogCtx);
                          // Pending order (jika ada) sudah di-void atomic di
                          // server saat prosesBayar sukses.
                          _setState(() => _activePendingOrderID = null);
                          _resetTransaksi();
                        }
                      },
                      icon: const Icon(Icons.receipt_long, size: 18),
                      label: const Text('Print'),
                    ),
                  ElevatedButton(
                    onPressed: () async {
                      Navigator.pop(dialogCtx);
                      // Pending order (jika ada) sudah di-void atomic di
                      // server saat prosesBayar sukses.
                      _setState(() => _activePendingOrderID = null);
                      _resetTransaksi();
                    },
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF1D273B),
                    ),
                    child: const Text(
                      'Selesai',
                      style: TextStyle(color: Colors.white),
                    ),
                  ),
                ],
              ),
            ),
          );
        }
      } else {
        // Jika gagal karena race condition / saldo poin berubah, reset redeem & refresh
        if (res['redeem_invalid'] == true) {
          ref.read(penjualanProvider.notifier).setRedeemPoints(0);
          await _refreshFromApi();
        }
        await _showErrorAlert(
          res['message']?.toString() ?? 'Transaksi gagal',
          title: 'Transaksi Gagal',
        );
      }
    } catch (e) {
      if (mounted) {
        Navigator.pop(context); // pastikan loading tertutup meski error
        await _showErrorAlert(
          'Gagal memproses transaksi: $e',
          title: 'Transaksi Gagal',
        );
      }
    }
  }

  // ── Helper nama cara bayar & channel aktif ───────────────────
  String _resolveCaraBayarNama(int caraBayarId) {
    final row = _caraBayarList.firstWhere(
      (c) => int.tryParse(c['dim_carabayar_id'].toString()) == caraBayarId,
      orElse: () => {'nama': ''},
    );
    return (row['nama'] ?? '').toString();
  }

  String _resolveSalesTipeNama(int salesTipeId) {
    final row = _channels.firstWhere(
      (c) => int.tryParse(c['dim_salestipe_id'].toString()) == salesTipeId,
      orElse: () => {'nama': ''},
    );
    return (row['nama'] ?? '').toString();
  }

  // ============================================================
  // JALUR A — Transaksi Standar Offline-First (< 100ms ACID SQLite)
  // ============================================================
  Future<void> _prosesBayarOfflineStandard({
    required PenjualanState state,
    required double ongkir,
    required String keterangan,
  }) async {
    final caraBayarNama = _resolveCaraBayarNama(state.caraBayarID);
    final salesTipeNama = _resolveSalesTipeNama(state.salesTipeID);
    final isCash = _isCashCaraBayarId(state.caraBayarID);

    final result = await LocalCheckoutRepository.commitStandardOfflineCheckout(
      storeId: state.storeID,
      organisasiId: state.organisasiID,
      userId: _userID,
      shiftId: _shiftID,
      salesTipeId: state.salesTipeID,
      salesTipeNama: salesTipeNama,
      caraBayarId: state.caraBayarID,
      caraBayarNama: caraBayarNama,
      isCash: isCash,
      nominalBayar: state.nominalBayar,
      ongkir: ongkir,
      keterangan: keterangan,
      deviceToken: _deviceToken,
      liveLoyaltyConfigOverride: _liveLoyaltyConfigOverride,
    );

    if (!mounted) return;

    if (!result.success) {
      await _showErrorAlert(
        result.message.isNotEmpty
            ? result.message
            : 'Gagal menyimpan transaksi lokal.',
        title: 'Transaksi Gagal',
      );
      return;
    }

    // Jika transaksi berasal dari pending order lokal (Phase 5b), hapus pending tsb
    if (_activeLocalPendingOrderID != null) {
      await LocalPendingOrderRepository.deletePendingOrder(
        _activeLocalPendingOrderID!,
      );
      if (mounted) _setState(() => _activeLocalPendingOrderID = null);
    }

    // Trigger SyncEngine di background secara fire-and-forget (tidak blokir kasir)
    SyncEngine.instance.triggerSync();

    await _showOfflineCheckoutSuccessDialog(
      result: result,
      stateSnapshot: state,
      caraBayarNama: caraBayarNama,
      ongkir: ongkir,
      voucherKode: '',
      keteranganSnapshot: keterangan,
    );
  }

  // ============================================================
  // JALUR B — Transaksi Strict Online (Voucher / Redeem Poin)
  // Mempertahankan `client_tx_uuid` & nomor invoice yang sama di
  // seluruh percobaan retry agar 100% idempotent di server.
  // ============================================================
  Future<void> _prosesBayarStrictOnline({
    required PenjualanState state,
    required double ongkir,
    required String voucherKode,
    required int redeemPoints,
    required String keterangan,
  }) async {
    final caraBayarNama = _resolveCaraBayarNama(state.caraBayarID);
    final salesTipeNama = _resolveSalesTipeNama(state.salesTipeID);
    final isCash = _isCashCaraBayarId(state.caraBayarID);

    final prepared = await LocalCheckoutRepository.prepareStrictOnlineCheckout(
      storeId: state.storeID,
      organisasiId: state.organisasiID,
      userId: _userID,
      shiftId: _shiftID,
      salesTipeId: state.salesTipeID,
      salesTipeNama: salesTipeNama,
      caraBayarId: state.caraBayarID,
      caraBayarNama: caraBayarNama,
      isCash: isCash,
      nominalBayar: state.nominalBayar,
      ongkir: ongkir,
      keterangan: keterangan,
      deviceToken: _deviceToken,
      voucherKode: voucherKode,
      redeemPoints: redeemPoints,
      liveLoyaltyConfigOverride: _liveLoyaltyConfigOverride,
    );

    if (!mounted) return;
    if (prepared == null) {
      await _showErrorAlert(
        'Gagal menyiapkan transaksi voucher/redeem. Pastikan keranjang tidak kosong.',
        title: 'Transaksi Gagal',
      );
      return;
    }

    while (mounted) {
      final onlineNow = await ConnectivityService.instance.checkOnlineNow();
      Map<String, dynamic> res;

      if (!onlineNow) {
        res = {
          'success': false,
          'network_error': true,
          'message':
              'Perangkat sedang offline. Transaksi dengan voucher atau redeem poin memerlukan koneksi internet.',
        };
      } else {
        if (!mounted) return;
        showDialog(
          context: context,
          barrierDismissible: false,
          builder: (_) => const Center(child: CircularProgressIndicator()),
        );
        try {
          res = await OrderService.syncOfflineInvoice(prepared.payload);
        } finally {
          if (mounted) Navigator.pop(context);
        }
      }

      if (!mounted) return;

      if (res['success'] == true) {
        await ClockService.instance.syncFromServer(
          serverTimeMs: (res['server_time_ms'] as num?)?.toInt(),
          serverTimeIso: res['server_time']?.toString(),
        );

        final committed = await LocalCheckoutRepository.commitStrictOnlineSuccess(
          prepared: prepared,
          serverResponse: res,
        );

        // Jika transaksi berasal dari pending order lokal (Phase 5b), hapus pending tsb
        if (_activeLocalPendingOrderID != null) {
          await LocalPendingOrderRepository.deletePendingOrder(
            _activeLocalPendingOrderID!,
          );
          if (mounted) _setState(() => _activeLocalPendingOrderID = null);
        }

        // Trigger SyncEngine segera untuk mengirim auto WA/Email yang diantrekan
        SyncEngine.instance.triggerSync();

        if (!mounted) return;
        await _showOfflineCheckoutSuccessDialog(
          result: committed,
          stateSnapshot: state,
          caraBayarNama: caraBayarNama,
          ongkir: ongkir,
          voucherKode: voucherKode,
          keteranganSnapshot: keterangan,
        );
        return;
      }

      // ── Validasi bisnis gagal (voucher_invalid / redeem_invalid) ──
      final voucherInvalid = res['voucher_invalid'] == true ||
          res['status'] == 'voucher_invalid';
      final redeemInvalid = res['redeem_invalid'] == true ||
          res['status'] == 'redeem_invalid';

      if (voucherInvalid || redeemInvalid) {
        if (voucherInvalid) {
          await LocalCartRepository.removeVoucher(
            storeId: state.storeID,
            organisasiId: state.organisasiID,
          );
          if (mounted) _setState(() => _activeVoucher = '');
        }
        if (redeemInvalid) {
          ref.read(penjualanProvider.notifier).setRedeemPoints(0);
          await LocalCartRepository.setRedeemPoints(
            storeId: state.storeID,
            organisasiId: state.organisasiID,
            salesTipeId: state.salesTipeID,
            redeemPoints: 0,
            liveLoyaltyConfigOverride: _liveLoyaltyConfigOverride,
          );
        }
        await _refreshLocalCart();
        await _showErrorAlert(
          res['message']?.toString() ??
              (voucherInvalid
                  ? 'Voucher tidak valid atau kuota sudah habis.'
                  : 'Redeem poin tidak valid atau saldo berubah.'),
          title: voucherInvalid ? 'Voucher Tidak Valid' : 'Redeem Poin Gagal',
        );
        return;
      }

      // ── Token expired ──
      if (res['auth_expired'] == true) {
        SyncEngine.instance.markAuthRequired(res['message']?.toString());
      }

      // ── Gagal jaringan / timeout / auth → tawarkan Coba Lagi vs Lepas & Bayar Offline ──
      if (res['network_error'] == true || res['auth_expired'] == true) {
        final choice = await _showStrictOnlineFallbackDialog(
          message: res['message']?.toString() ??
              'Koneksi ke server terputus saat memproses voucher/redeem poin.',
          hasVoucher: voucherKode.isNotEmpty,
          hasRedeem: redeemPoints > 0,
          isAuthExpired: res['auth_expired'] == true,
        );
        if (!mounted) return;

        if (choice == 'retry') {
          // Ulangi dengan `prepared` yang SAMA (client_tx_uuid & kode identik -> idempotent!)
          continue;
        }
        if (choice == 'strip_and_offline') {
          await _stripVoucherRedeemAndPayOffline(
            ongkir: ongkir,
            keterangan: keterangan,
          );
          return;
        }
        return; // 'cancel'
      }

      // ── Error struktural lainnya ──
      await _showErrorAlert(
        res['message']?.toString() ?? 'Transaksi gagal diproses server.',
        title: 'Transaksi Gagal',
      );
      return;
    }
  }

  Future<String?> _showStrictOnlineFallbackDialog({
    required String message,
    required bool hasVoucher,
    required bool hasRedeem,
    required bool isAuthExpired,
  }) {
    final featureLabel = (hasVoucher && hasRedeem)
        ? 'Voucher & Redeem Poin'
        : (hasVoucher ? 'Voucher' : 'Redeem Poin');
    return showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: Row(
          children: [
            Icon(
              isAuthExpired ? Icons.lock_clock_outlined : Icons.wifi_off_rounded,
              color: Colors.orange.shade800,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                isAuthExpired ? 'Sesi Login Berakhir' : 'Koneksi Bermasalah',
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(message, style: const TextStyle(fontSize: 13.5)),
            const SizedBox(height: 10),
            Text(
              'Anda dapat mencoba lagi (aman, tanpa duplikat) atau melepas $featureLabel untuk melanjutkan pembayaran secara offline.',
              style: TextStyle(fontSize: 12.5, color: Colors.grey.shade700),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'cancel'),
            child: const Text('Batal'),
          ),
          OutlinedButton(
            onPressed: () => Navigator.pop(ctx, 'strip_and_offline'),
            style: OutlinedButton.styleFrom(
              foregroundColor: Colors.orange.shade900,
              side: BorderSide(color: Colors.orange.shade400),
            ),
            child: Text('Lepas $featureLabel & Bayar Offline'),
          ),
          if (!isAuthExpired)
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, 'retry'),
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF1D273B),
                foregroundColor: Colors.white,
              ),
              child: const Text('Coba Lagi'),
            ),
        ],
      ),
    );
  }

  /// Lepas voucher & redeem poin di keranjang lokal, hitung ulang total,
  /// lalu lanjutkan pembayaran melalui Jalur A (offline standar).
  Future<void> _stripVoucherRedeemAndPayOffline({
    required double ongkir,
    required String keterangan,
  }) async {
    final beforeState = ref.read(penjualanProvider);
    if (_activeVoucher.isNotEmpty) {
      await LocalCartRepository.removeVoucher(
        storeId: beforeState.storeID,
        organisasiId: beforeState.organisasiID,
      );
      if (mounted) _setState(() => _activeVoucher = '');
    }
    if (beforeState.redeemPoints > 0) {
      ref.read(penjualanProvider.notifier).setRedeemPoints(0);
      await LocalCartRepository.setRedeemPoints(
        storeId: beforeState.storeID,
        organisasiId: beforeState.organisasiID,
        salesTipeId: beforeState.salesTipeID,
        redeemPoints: 0,
        liveLoyaltyConfigOverride: _liveLoyaltyConfigOverride,
      );
    }

    await _refreshLocalCart();
    if (!mounted) return;

    var updatedState = ref.read(penjualanProvider);
    final newGrandTotal = updatedState.total + ongkir;
    final isCash = _isCashCaraBayarId(updatedState.caraBayarID);

    if (!isCash) {
      ref.read(penjualanProvider.notifier).setNominalBayar(newGrandTotal);
      _nominalController.text = CurrencyInputFormatter.thousands(
        newGrandTotal.toStringAsFixed(0),
      );
      updatedState = ref.read(penjualanProvider);
    } else if (updatedState.nominalBayar < newGrandTotal) {
      await _showWarningAlert(
        'Voucher / Redeem Poin telah dilepas.\n'
        'Total baru menjadi Rp ${CurrencyFormat.format(newGrandTotal)}, sedangkan nominal bayar sebelumnya Rp ${CurrencyFormat.format(updatedState.nominalBayar)}.\n\n'
        'Silakan sesuaikan Nominal Bayar lalu tekan BAYAR kembali.',
        title: 'Sesuaikan Nominal Bayar',
      );
      return;
    }

    await _prosesBayarOfflineStandard(
      state: updatedState,
      ongkir: ongkir,
      keterangan: keterangan,
    );
  }

  // ============================================================
  // DIALOG SUKSES CHECKOUT OFFLINE-FIRST (Jalur A & Jalur B)
  // ============================================================
  Future<void> _showOfflineCheckoutSuccessDialog({
    required LocalCheckoutResult result,
    required PenjualanState stateSnapshot,
    required String caraBayarNama,
    required double ongkir,
    required String voucherKode,
    required String keteranganSnapshot,
  }) async {
    if (!mounted) return;

    final invoiceNumber = result.displayKode;
    final kembalian = result.kembalian;
    final loyaltySnapshot = result.loyaltySnapshot;
    bool didReset = false;

    Future<void> ensureReset() async {
      if (didReset || !mounted) return;
      didReset = true;
      _setState(() {
        _activePendingOrderID = null;
        _activeLocalPendingOrderID = null;
      });
      await _resetTransaksi();
    }

    String? emailTarget;
    bool emailQueued = false;

    final dialogAction = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (dialogCtx) => StatefulBuilder(
        builder: (dialogCtx, setDialogState) => AlertDialog(
          title: const Text('Transaksi Berhasil!'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.check_circle,
                color: Colors.green,
                size: 64,
              ),
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: const Color(0xFF1D273B).withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  invoiceNumber,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF1D273B),
                  ),
                ),
              ),
              if (!result.isSynced) ...[
                const SizedBox(height: 6),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.cloud_upload_outlined,
                      size: 14,
                      color: Colors.orange.shade800,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      'Tersimpan lokal · Menunggu sinkronisasi',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: Colors.orange.shade800,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 12),
              Text(
                'Kembalian: Rp ${CurrencyFormat.format(kembalian)}',
                style: const TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.bold,
                ),
              ),
              _buildLoyaltySuccessChips(
                loyaltySnapshot,
                memberSelected: stateSnapshot.memberID != null,
              ),
              if (emailTarget != null) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: emailQueued
                        ? Colors.orange.shade50
                        : Colors.green.shade50,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: emailQueued
                          ? Colors.orange.shade200
                          : Colors.green.shade200,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        emailQueued
                            ? Icons.schedule_send_outlined
                            : Icons.mark_email_read_outlined,
                        size: 16,
                        color: emailQueued
                            ? Colors.orange.shade800
                            : Colors.green.shade700,
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          emailQueued
                              ? 'Email masuk antrean ($emailTarget) — otomatis terkirim setelah sync'
                              : 'Email terkirim ke $emailTarget',
                          style: TextStyle(
                            fontSize: 12,
                            color: emailQueued
                                ? Colors.orange.shade900
                                : Colors.green.shade800,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
          actions: [
            // -- Kirim Email Invoice (Smart Queue) --
            TextButton.icon(
              onPressed: () async {
                final emailRes = await showSendInvoiceEmailResultDialog(
                  context: dialogCtx,
                  invoiceNumber: invoiceNumber,
                  storeId: stateSnapshot.storeID,
                  organisasiId: stateSnapshot.organisasiID,
                  memberId: stateSnapshot.memberID ?? 0,
                  memberNama: stateSnapshot.memberNama,
                  initialEmail: emailTarget ?? stateSnapshot.memberEmail,
                  localInvoiceId: result.localInvoiceId > 0
                      ? result.localInvoiceId
                      : null,
                  clientTxUuid: result.clientTxUuid,
                );
                if (emailRes != null) {
                  if (dialogCtx.mounted) {
                    setDialogState(() {
                      emailTarget = emailRes.email;
                      emailQueued = emailRes.queued;
                    });
                  }
                  if (emailRes.queued) {
                    _showInfoToast(
                      'Email masuk antrean — otomatis terkirim setelah sync',
                      backgroundColor: Colors.orange.shade800,
                      icon: Icons.schedule_send_outlined,
                      duration: const Duration(seconds: 3),
                    );
                  } else {
                    _showSuccessToast(
                      'Invoice ${emailRes.invoiceNumber} berhasil dikirim ke ${emailRes.email}',
                    );
                  }
                }
              },
              icon: const Icon(Icons.email_outlined, size: 18),
              label: const Text('Kirim Email'),
            ),
            // -- Share Invoice (Offline-Ready) --
            TextButton.icon(
              onPressed: () => _shareInvoice(
                invoiceNumber: invoiceNumber,
                kembalian: kembalian,
                currentState: stateSnapshot,
                ongkir: ongkir,
                loyaltyInfo: loyaltySnapshot,
                localInvoiceId: result.localInvoiceId > 0
                    ? result.localInvoiceId
                    : null,
                isSynced: result.isSynced,
                deviceCreatedAt: result.deviceCreatedAt,
              ),
              icon: const Icon(Icons.share, size: 18),
              label: const Text('Share ...'),
            ),
            // -- Print (Instant Offline dari local_store_config + local_print_queue) --
            if (_isFnb)
              TextButton.icon(
                onPressed: () => Navigator.pop(dialogCtx, 'print_fnb'),
                icon: const Icon(Icons.print, size: 18),
                label: const Text('Print'),
              )
            else
              TextButton.icon(
                onPressed: () async {
                  await _handlePrint(
                    invoiceNumber: invoiceNumber,
                    kembalian: kembalian,
                    caraBayar: caraBayarNama,
                    currentState: stateSnapshot,
                    ongkir: ongkir,
                    printCustomer: true,
                    printKitchen: false,
                    loyaltyInfo: loyaltySnapshot,
                    voucherKode: voucherKode,
                    useLocalStoreConfig: true,
                    localInvoiceId: result.localInvoiceId > 0
                        ? result.localInvoiceId
                        : null,
                    clientTxUuid: result.clientTxUuid,
                    keteranganOverride: keteranganSnapshot,
                    deviceCreatedAt: result.deviceCreatedAt,
                  );
                  if (dialogCtx.mounted) Navigator.pop(dialogCtx, 'done');
                },
                icon: const Icon(Icons.receipt_long, size: 18),
                label: const Text('Print'),
              ),
            ElevatedButton(
              onPressed: () => Navigator.pop(dialogCtx, 'done'),
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF1D273B),
              ),
              child: const Text(
                'Selesai',
                style: TextStyle(color: Colors.white),
              ),
            ),
          ],
        ),
      ),
    );

    if (dialogAction == 'print_fnb' && mounted) {
      await _showPrintSheet(
        invoiceNumber: invoiceNumber,
        kembalian: kembalian,
        caraBayar: caraBayarNama,
        currentState: stateSnapshot,
        ongkir: ongkir,
        loyaltyInfo: loyaltySnapshot,
        voucherKode: voucherKode,
        useLocalStoreConfig: true,
        localInvoiceId: result.localInvoiceId > 0
            ? result.localInvoiceId
            : null,
        clientTxUuid: result.clientTxUuid,
        keteranganOverride: keteranganSnapshot,
        deviceCreatedAt: result.deviceCreatedAt,
      );
    }

    await ensureReset();
  }

  // ── Chip ringkasan loyalty di dialog sukses pembayaran ────
  Widget _buildLoyaltySuccessChips(
    Map<String, dynamic>? loyaltyInfo, {
    required bool memberSelected,
  }) {
    if (loyaltyInfo == null) return const SizedBox.shrink();

    final isRetur = loyaltyInfo['is_retur'] == true ||
        loyaltyInfo['is_retur'] == 1;
    final reversed = loyaltyInfo['reversed'] == true ||
        loyaltyInfo['reversed'] == 1;
    final isActive = loyaltyInfo['is_active'] == true ||
        loyaltyInfo['is_active'] == 1;

    final chips = <Widget>[];

    Widget chip(String text, Color bg, Color fg, Color border) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: border),
        ),
        child: Text(
          text,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
            color: fg,
          ),
        ),
      );
    }

    if (isRetur && reversed) {
      final clawed = (loyaltyInfo['earned_clawed_back'] as num?)?.toInt() ?? 0;
      final refundedActive =
          (loyaltyInfo['redeemed_refunded_active'] as num?)?.toInt() ?? 0;
      final refundedExpired =
          (loyaltyInfo['redeemed_refunded_expired'] as num?)?.toInt() ?? 0;
      final activePts = (loyaltyInfo['active_points'] as num?)?.toInt() ?? 0;

      if (clawed > 0) {
        chips.add(chip(
          'Tarik Earn: -${CurrencyFormat.format(clawed)} Poin',
          Colors.red.shade50,
          Colors.red.shade700,
          Colors.red.shade200,
        ));
      }
      if (refundedActive > 0) {
        chips.add(chip(
          'Kembali Redeem: +${CurrencyFormat.format(refundedActive)} Poin',
          Colors.green.shade50,
          Colors.green.shade700,
          Colors.green.shade200,
        ));
      }
      if (refundedExpired > 0) {
        chips.add(chip(
          'Redeem Asal Expired: ${CurrencyFormat.format(refundedExpired)} Poin',
          Colors.amber.shade50,
          Colors.amber.shade900,
          Colors.amber.shade300,
        ));
      }
      chips.add(chip(
        'Saldo Akhir: ${CurrencyFormat.format(activePts)} Poin',
        Colors.deepPurple.shade50,
        Colors.deepPurple.shade700,
        Colors.deepPurple.shade200,
      ));
    } else if (!isRetur && isActive) {
      final ptRedeemed = (loyaltyInfo['point_redeemed'] as num?)?.toInt() ?? 0;
      final ptDiscount =
          (loyaltyInfo['point_discount'] as num?)?.toDouble() ?? 0;
      final ptEarned = (loyaltyInfo['point_earned'] as num?)?.toInt() ?? 0;
      final activePts = (loyaltyInfo['active_points'] as num?)?.toInt() ?? 0;
      final isEstimated = loyaltyInfo['is_estimated'] == true ||
          loyaltyInfo['is_estimated'] == 1;

      if (ptRedeemed > 0 || ptEarned > 0 || memberSelected) {
        if (ptRedeemed > 0) {
          chips.add(chip(
            'Redeem: -${CurrencyFormat.format(ptRedeemed)} Poin (Rp ${CurrencyFormat.format(ptDiscount)})',
            Colors.red.shade50,
            Colors.red.shade700,
            Colors.red.shade200,
          ));
        }
        if (ptEarned > 0) {
          chips.add(chip(
            isEstimated
                ? 'Estimasi Dapat: +${CurrencyFormat.format(ptEarned)} Poin'
                : 'Dapat: +${CurrencyFormat.format(ptEarned)} Poin',
            Colors.green.shade50,
            Colors.green.shade700,
            Colors.green.shade200,
          ));
        }
        chips.add(chip(
          isEstimated
              ? 'Estimasi Saldo: ${CurrencyFormat.format(activePts)} Poin'
              : 'Saldo Akhir: ${CurrencyFormat.format(activePts)} Poin',
          Colors.deepPurple.shade50,
          Colors.deepPurple.shade700,
          Colors.deepPurple.shade200,
        ));
      }

      if (isEstimated && ptEarned > 0) {
        return Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 6,
                runSpacing: 6,
                children: chips,
              ),
              const SizedBox(height: 6),
              Text(
                'Estimasi poin (diproses saat sync)',
                style: TextStyle(
                  fontSize: 11,
                  color: Colors.grey.shade600,
                  fontStyle: FontStyle.italic,
                ),
              ),
            ],
          ),
        );
      }
    }

    if (chips.isEmpty) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Wrap(
        alignment: WrapAlignment.center,
        spacing: 6,
        runSpacing: 6,
        children: chips,
      ),
    );
  }

  // ============================================================
  // SHARE INVOICE — rekap singkat + URL landing page
  // ============================================================
  //
  // Share teks ringkas (nomor, toko, tanggal, total, loyalty) + link landing
  // page webapp agar penerima bisa lihat invoice lengkap & export PDF.
  //
  Future<void> _shareInvoice({
    required String invoiceNumber,
    required double kembalian,
    required PenjualanState currentState,
    double ongkir = 0,
    Map<String, dynamic>? loyaltyInfo,
    int? localInvoiceId,
    bool isSynced = true,
    String? deviceCreatedAt,
  }) async {
    String effectiveKode = invoiceNumber;
    bool effectiveSynced = isSynced;

    // Jika invoice offline lokal, cek status terbaru di SQLite (bisa jadi
    // sudah di-ACK background atau di-rename -R1 sebelum tombol Share ditekan).
    if (localInvoiceId != null && localInvoiceId > 0) {
      final info =
          await LocalCheckoutRepository.getInvoiceSyncInfo(localInvoiceId);
      if (info != null) {
        effectiveKode = info.effectiveKode;
        effectiveSynced = info.isSynced;
      }
    }

    final shareText = buildShareInvoiceText(
      baseUrl: ApiService.baseUrl,
      invoiceNumber: effectiveKode,
      storeName: currentState.storeName,
      items: currentState.items,
      gross: currentState.gross,
      diskon: currentState.diskon,
      total: currentState.total,
      ongkir: ongkir,
      memberSelected: currentState.memberID != null,
      loyaltyInfo: loyaltyInfo,
      isSynced: effectiveSynced,
      deviceCreatedAt: deviceCreatedAt,
    );

    await Share.share(
      shareText,
      subject: 'Invoice $effectiveKode',
    );
  }
  Future<void> _kirimWADanEmail({
    required String invoiceNumber,
    required int storeID,
    required int organisasiID,
    required int? memberID,
  }) async {
    if (memberID == null || memberID == 0) return;

    OrderService.sendReceiptWhatsApp(
      invoiceNumber: invoiceNumber,
      storeId: storeID,
      organisasiId: organisasiID,
      memberId: memberID,
    );

    OrderService.sendReceiptEmail(
      invoiceNumber: invoiceNumber,
      storeId: storeID,
      organisasiId: organisasiID,
      memberId: memberID,
    );
  }

  Future<void> _resetTransaksi() async {
    final currentState = ref.read(penjualanProvider);
    final storeID = currentState.storeID;
    final storeName = currentState.storeName;
    final organisasiID = currentState.organisasiID;
    final previousSalesTipeID = currentState.salesTipeID;

    _onlineCartSessionLocked = false;
    _liveLoyaltyConfigOverride = null;
    if (LocalDatabase.instance.isAvailable) {
      await LocalCartRepository.clearCart(storeID);
    }

    ref.read(penjualanProvider.notifier).reset();
    _setState(() {
      _activeVoucher = '';
      _ongkir = 0;
      _activePendingOrderID = null;
      _activeLocalPendingOrderID = null;
      _activePendingLabel = '';
    });

    String newNumber = '';
    if (_isOfflineFirstMode) {
      newNumber = (await LocalInvoiceNumberGenerator.previewNextNumber(
            storeId: storeID,
          )) ??
          '';
    } else {
      newNumber = await PosDataService.getNextOrderNumber(
        storeId: storeID,
        deviceToken: _deviceToken,
      );
    }

    final defaultChannel = _channels.firstWhere(
      (c) => c['is_default'].toString() == '1',
      orElse: () =>
          _channels.isNotEmpty ? _channels.first : {'dim_salestipe_id': 0},
    );
    final targetSalesTipeID =
        int.tryParse(defaultChannel['dim_salestipe_id'].toString()) ?? 0;

    ref.read(penjualanProvider.notifier).setInitialData(
          number: newNumber,
          storeID: storeID,
          storeName: storeName,
          organisasiID: organisasiID,
          salesTipeID: targetSalesTipeID,
        );

    if (_isOfflineFirstMode) {
      await LocalCartRepository.ensureCartMeta(
        storeId: storeID,
        organisasiId: organisasiID,
        salesTipeId: targetSalesTipeID,
      );
    }

    _clearKemasanState();
    ref.read(penjualanProvider.notifier).setReturSource('');
    _memberController.clear();
    _nominalController.clear();
    _skuController.clear();
    _keteranganController.clear();
    // Reset item notes
    for (final c in _itemNotesControllers.values) {
      c.dispose();
    }
    _itemNotesControllers.clear();
    _expandedNotes.clear();
    if (_imageCategories.isEmpty || previousSalesTipeID != targetSalesTipeID) {
      _loadImageProducts();
    }
  }

  // ============================================================
  // PRINT
  // ============================================================
  //
  // _handlePrint — entry point tunggal untuk print setelah bayar.
  //
  // Kontrak eksplisit mengikuti invoice_list_screen._doPrint:
  //   • [printCustomer] = true,  [printKitchen] = false → Customer Copy saja
  //   • [printCustomer] = false, [printKitchen] = true  → Kitchen Copy saja
  //   • [printCustomer] = true,  [printKitchen] = true  → Customer + Kitchen
  //
  // PENTING: jangan re-override dengan `_isFnb` di sini, karena untuk FnB
  // kasir sudah memilih secara eksplisit di bottom sheet `_showPrintSheet`.
  Future<void> _handlePrint({
    required String invoiceNumber,
    required double kembalian,
    required String caraBayar,
    required PenjualanState currentState,
    bool printCustomer = true,
    bool printKitchen = false,
    double ongkir = 0, // nilai ongkir transaksi (0 = tidak dicetak)
    Map<String, dynamic>? loyaltyInfo,
    String? voucherKode,
    bool useLocalStoreConfig = false,
    int? localInvoiceId,
    String? clientTxUuid,
    String? keteranganOverride,
    String? deviceCreatedAt,
  }) async {
    if (!printCustomer && !printKitchen) return;

    // ── Tangkap keterangan & voucher SEBELUM await apa pun ───────
    final keteranganTrx =
        (keteranganOverride ?? _keteranganController.text).trim();
    final resolvedVoucher = voucherKode ?? _activeVoucher;

    // Ekstrak parameter loyalty untuk Customer Copy dari snapshot checkout
    bool showLoyalty = false;
    int pointRedeemed = 0;
    double pointDiscount = 0;
    int pointEarned = 0;
    int activePoints = 0;
    String? loyaltyStatusNote;

    if (loyaltyInfo != null) {
      final isRetur =
          loyaltyInfo['is_retur'] == true || loyaltyInfo['is_retur'] == 1;
      final isActive =
          loyaltyInfo['is_active'] == true || loyaltyInfo['is_active'] == 1;
      final isEstimated =
          loyaltyInfo['is_estimated'] == true || loyaltyInfo['is_estimated'] == 1;
      final rawStatusNote =
          (loyaltyInfo['status_note'] ?? '').toString().trim();
      activePoints = (loyaltyInfo['active_points'] as num?)?.toInt() ?? 0;

      if (isRetur && loyaltyInfo['reversed'] == true) {
        showLoyalty = true;
        final clawed =
            (loyaltyInfo['earned_clawed_back'] as num?)?.toInt() ?? 0;
        final refunded =
            (loyaltyInfo['redeemed_refunded_active'] as num?)?.toInt() ?? 0;
        final parts = <String>[];
        if (clawed > 0) {
          parts.add('Tarik earn -${CurrencyFormat.format(clawed)} Poin');
        }
        if (refunded > 0) {
          parts.add('Kembali redeem +${CurrencyFormat.format(refunded)} Poin');
        }
        if (parts.isNotEmpty) {
          loyaltyStatusNote =
              'Reversal Retur (${currentState.returSource}): ${parts.join(', ')}.';
        }
      } else if (!isRetur) {
        pointRedeemed = (loyaltyInfo['point_redeemed'] as num?)?.toInt() ?? 0;
        pointDiscount =
            (loyaltyInfo['point_discount'] as num?)?.toDouble() ?? 0;
        pointEarned = (loyaltyInfo['point_earned'] as num?)?.toInt() ?? 0;
        showLoyalty = pointRedeemed > 0 ||
            pointEarned > 0 ||
            (isActive &&
                currentState.memberID != null &&
                currentState.returSource.isEmpty);
        if (rawStatusNote.isNotEmpty) {
          loyaltyStatusNote = rawStatusNote;
        } else if (isEstimated && pointEarned > 0) {
          loyaltyStatusNote = 'Estimasi poin (diproses saat sync)';
        }
      }
    }

    // tr_invoice.diskon di server = diskonItem + pointDiscount.
    // currentState.diskon di Flutter = diskonItem saja, jadi kita jumlahkan
    // agar kontrak PrinterHelper identik antara print langsung & reprint.
    final double headerDiskon = currentState.diskon + pointDiscount;

    try {
      // ── Pastikan printer terhubung ───────────────────────────
      final connected = await PrinterHelper.isConnected();
      if (!connected) {
        final prefs = await SharedPreferences.getInstance();
        final savedMac = prefs.getString('printer_mac');
        if (savedMac == null || savedMac.isEmpty) {
          await _showWarningAlert(
            'Belum ada printer terhubung. Buka menu pengaturan printer terlebih dahulu.',
            title: 'Printer Belum Terhubung',
          );
          return;
        }
        final connectedNow = await PrinterHelper.connect(savedMac);
        if (!connectedNow) {
          await _showErrorAlert(
            'Gagal menghubungkan ke printer. Periksa koneksi Bluetooth printer.',
            title: 'Printer Gagal Terhubung',
          );
          return;
        }
      }

      // Di mode offline-first, baca profil toko langsung dari SQLite lokal
      // (`local_store_config`) agar cetak struk tetap instan (< 100ms) saat offline.
      // Di mode online eksisting, tetap memanggil `StoreService.getStoreData()`.
      Map<String, dynamic> storeData;
      if (useLocalStoreConfig) {
        final localCfg =
            await MasterSyncService.getLocalStoreConfig(currentState.storeID);
        if (localCfg != null) {
          storeData = localCfg;
        } else if (_isOnline) {
          storeData = await StoreService.getStoreData(currentState.storeID);
        } else {
          storeData = {'nama': currentState.storeName};
        }
      } else {
        storeData = await StoreService.getStoreData(currentState.storeID);
      }

      final storeName = (storeData['nama'] ?? currentState.storeName).toString();
      final storeAddress = (storeData['alamat'] ?? '').toString();
      final storeNpwp = (storeData['npwp'] ?? '').toString();
      final invoiceNote = (storeData['invoice_note'] ?? '').toString();
      final storeTax = (storeData['tax'] as num? ?? 0).toDouble();
      final logoFileName = (storeData['logo_file_name'] ?? '').toString();
      final logoUrl = (storeData['logo_url'] ?? '').toString();

      // (keteranganTrx sudah ditangkap di awal fungsi — lihat atas)

      // ── Siapkan items — include keterangan per item ──────────
      final items = currentState.items
          .map(
            (item) => {
              'nama': item.nama,
              'qty': item.qty,
              'hpj': item.hpj,
              'subtotal': item.subtotal,
              'diskon_persen': item.diskonPersen,
              'diskon_nominal': item.diskonNominal,
              'packages_notes': item.packagesNotes ?? '',
              'keterangan': item.keterangan ?? '',
            },
          )
          .toList();

      // ── Ambil nama channel ───────────────────────────────────
      final salesTipeNama = _channels
              .firstWhere(
                (c) =>
                    int.tryParse(c['dim_salestipe_id'].toString()) ==
                    currentState.salesTipeID,
                orElse: () => {'nama': ''},
              )['nama']
              ?.toString() ??
          '';

      final kasirNama =
          (await SessionService.getSession())['nama'] as String? ?? '';
      // Satu snapshot waktu agar tanggal & jamTransaksi selalu konsisten
      final String tanggal;
      final String jamTransaksi;
      if (deviceCreatedAt != null && deviceCreatedAt.trim().length >= 16) {
        final cleanDt = deviceCreatedAt.trim();
        tanggal = cleanDt.substring(0, 16);
        jamTransaksi = cleanDt.substring(11, 16);
      } else {
        final now = useLocalStoreConfig
            ? ClockService.instance.effectiveWibNow()
            : DateTime.now();
        final yyyy = now.year.toString().padLeft(4, '0');
        final mm = now.month.toString().padLeft(2, '0');
        final dd = now.day.toString().padLeft(2, '0');
        final hh = now.hour.toString().padLeft(2, '0');
        final mi = now.minute.toString().padLeft(2, '0');
        tanggal = '$yyyy-$mm-$dd $hh:$mi';
        jamTransaksi = '$hh:$mi';
      }

      // ── Print murni berdasarkan pilihan (tanpa override _isFnb) ─
      final result = await executePostPaymentPrint(
        printCustomer: printCustomer,
        printKitchen: printKitchen,
        storeName: storeName,
        storeAddress: storeAddress,
        invoiceNumber: invoiceNumber,
        tanggal: tanggal,
        kasir: kasirNama,
        memberNama: currentState.memberNama,
        items: items,
        gross: currentState.gross,
        diskon: headerDiskon,
        // total sudah termasuk ongkir; DPP & pajak tanpa ongkir
        total: currentState.total + ongkir,
        ongkir: ongkir,
        dpp: currentState.dpp,
        pajak: currentState.pajak,
        caraBayar: caraBayar,
        nominalBayar: currentState.nominalBayar,
        kembalian: kembalian,
        storeTax: storeTax,
        voucherKode: resolvedVoucher.isNotEmpty ? resolvedVoucher : null,
        npwp: storeNpwp,
        invoiceNote: invoiceNote,
        salesTipe: salesTipeNama.isNotEmpty ? salesTipeNama : null,
        keterangan: keteranganTrx.isNotEmpty ? keteranganTrx : null,
        logoFileName: logoFileName.isNotEmpty ? logoFileName : null,
        logoUrl: logoUrl.isNotEmpty ? logoUrl : null,
        jamTransaksi: jamTransaksi,
        showLoyalty: showLoyalty,
        pointRedeemed: pointRedeemed,
        pointDiscount: pointDiscount,
        pointEarned: pointEarned,
        activePoints: activePoints,
        loyaltyStatusNote: loyaltyStatusNote,
      );

      // Catat log print ke `local_print_queue` untuk di-sync ke `trackPrint`
      // setelah invoice ACK di server (termasuk propagasi rename `-R1`).
      if (localInvoiceId != null &&
          localInvoiceId > 0 &&
          (result.customer || result.kitchen)) {
        final printType = (result.customer && result.kitchen)
            ? 'both'
            : (result.customer ? 'customer' : 'kitchen');
        await LocalCheckoutRepository.enqueuePrintLog(
          localInvoiceId: localInvoiceId,
          clientTxUuid: clientTxUuid ?? '',
          storeId: currentState.storeID,
          organisasiId: currentState.organisasiID,
          userId: _userID,
          printType: printType,
          printedAt: ClockService.formatWibDateTimeSql(
            ClockService.instance.effectiveNow(),
          ),
        );
        SyncEngine.instance.triggerSync();
      }

      if (!mounted) return;
      if (printCustomer && printKitchen) {
        if (result.customer && result.kitchen) {
          _showSuccessToast('Print berhasil! (Customer + Kitchen)');
        } else if (result.customer && !result.kitchen) {
          await _showWarningAlert(
            'Struk customer berhasil dicetak, tetapi kitchen print gagal. Silakan ulangi.',
            title: 'Print Kitchen Gagal',
          );
        } else if (!result.customer && result.kitchen) {
          await _showWarningAlert(
            'Struk kitchen berhasil dicetak, tetapi struk customer gagal. Silakan ulangi.',
            title: 'Print Customer Gagal',
          );
        } else {
          await _showErrorAlert(
            'Gagal mencetak struk. Periksa koneksi printer.',
            title: 'Print Gagal',
          );
        }
      } else if (printCustomer) {
        if (result.customer) {
          _showSuccessToast(
            _isFnb ? 'Print Customer berhasil!' : 'Print berhasil!',
          );
        } else {
          await _showErrorAlert(
            'Gagal mencetak struk. Periksa koneksi printer.',
            title: 'Print Gagal',
          );
        }
      } else if (printKitchen) {
        if (result.kitchen) {
          _showSuccessToast('Print Kitchen berhasil!');
        } else {
          await _showErrorAlert(
            'Gagal mencetak struk kitchen. Periksa koneksi printer.',
            title: 'Print Kitchen Gagal',
          );
        }
      }
    } catch (e) {
      await _showErrorAlert(
        printKitchen && !printCustomer
            ? 'Gagal print kitchen: $e'
            : 'Gagal print: $e',
        title: printKitchen && !printCustomer
            ? 'Print Kitchen Gagal'
            : 'Print Gagal',
      );
    }
  }

  // ============================================================
  // PRINT SHEET (FnB) — bottom sheet pilih Customer/Kitchen/Keduanya
  // Dipanggil dari dialog sukses bayar ketika _isFnb == true.
  // Konsisten dengan _showReprintSheet di invoice_list_screen.
  // ============================================================
  Future<void> _showPrintSheet({
    required String invoiceNumber,
    required double kembalian,
    required String caraBayar,
    required PenjualanState currentState,
    double ongkir = 0,
    Map<String, dynamic>? loyaltyInfo,
    String? voucherKode,
    bool useLocalStoreConfig = false,
    int? localInvoiceId,
    String? clientTxUuid,
    String? keteranganOverride,
    String? deviceCreatedAt,
  }) async {
    // Bottom sheet hanya MENGEMBALIKAN pilihan kasir (customer/kitchen/both),
    // tidak langsung memanggil fungsi print di dalam onTap. Print yang
    // sebenarnya dijalankan (dan di-await) SETELAH showModalBottomSheet
    // selesai, di bawah. Ini penting supaya `await _showPrintSheet(...)`
    // di pemanggil baru benar-benar resolve setelah print selesai —
    // sebelumnya print jalan fire-and-forget dan bisa race dengan
    // _resetTransaksi() yang dipanggil tepat setelahnya (controller
    // keterangan bisa ke-clear sebelum sempat dibaca oleh print).
    final selected = await showPostPaymentPrintSheet(
      context,
      invoiceNumber: invoiceNumber,
    );

    // Sheet sudah tertutup di sini. Jalankan print sesuai pilihan dan
    // AWAIT sampai selesai sebelum _showPrintSheet() ini return.
    final targets = resolvePostPaymentPrintTargets(selected);
    if (targets == null) return;

    await _handlePrint(
      invoiceNumber: invoiceNumber,
      kembalian: kembalian,
      caraBayar: caraBayar,
      currentState: currentState,
      ongkir: ongkir,
      printCustomer: targets.printCustomer,
      printKitchen: targets.printKitchen,
      loyaltyInfo: loyaltyInfo,
      voucherKode: voucherKode,
      useLocalStoreConfig: useLocalStoreConfig,
      localInvoiceId: localInvoiceId,
      clientTxUuid: clientTxUuid,
      keteranganOverride: keteranganOverride,
      deviceCreatedAt: deviceCreatedAt,
    );
  }

  // ============================================================
  // PENDING PAYMENT
  // ============================================================
}

/// Bottom sheet pilihan print pasca-bayar untuk outlet FnB.
/// Mengembalikan `'customer'`, `'kitchen'`, `'both'`, atau `null` jika ditutup.
@visibleForTesting
Future<String?> showPostPaymentPrintSheet(
  BuildContext context, {
  required String invoiceNumber,
}) {
  return showModalBottomSheet<String>(
    context: context,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
    ),
    builder: (ctx) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Handle bar
            Container(
              width: 40,
              height: 4,
              margin: const EdgeInsets.only(bottom: 12),
              decoration: BoxDecoration(
                color: Colors.grey.shade300,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: 16,
                vertical: 4,
              ),
              child: Text(
                'Pilih Print — $invoiceNumber',
                style: const TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 15,
                ),
              ),
            ),
            const Divider(),
            // Customer copy
            ListTile(
              leading: const Icon(
                Icons.receipt_long,
                color: Color(0xFF1D273B),
              ),
              title: const Text('Customer Copy'),
              subtitle: const Text('Struk untuk pelanggan'),
              onTap: () => Navigator.pop(ctx, 'customer'),
            ),
            // Kitchen copy
            ListTile(
              leading: const Icon(Icons.kitchen, color: Colors.orange),
              title: const Text('Kitchen Copy'),
              subtitle: const Text('Struk untuk dapur'),
              onTap: () => Navigator.pop(ctx, 'kitchen'),
            ),
            // Keduanya
            ListTile(
              leading: const Icon(Icons.print_rounded, color: Colors.green),
              title: const Text('Customer + Kitchen'),
              subtitle: const Text('Print dua-duanya'),
              onTap: () => Navigator.pop(ctx, 'both'),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    ),
  );
}

/// Konversi pilihan bottom sheet FnB menjadi flag target print eksplisit.
@visibleForTesting
({bool printCustomer, bool printKitchen})? resolvePostPaymentPrintTargets(
  String? selected,
) {
  switch (selected) {
    case 'customer':
      return (printCustomer: true, printKitchen: false);
    case 'kitchen':
      return (printCustomer: false, printKitchen: true);
    case 'both':
      return (printCustomer: true, printKitchen: true);
    default:
      return null;
  }
}

/// Dispatcher cetak pasca-bayar: menjalankan murni sesuai flag
/// [printCustomer] dan [printKitchen] tanpa override flag outlet FnB.
@visibleForTesting
Future<({bool customer, bool kitchen})> executePostPaymentPrint({
  required bool printCustomer,
  required bool printKitchen,
  required String storeName,
  required String storeAddress,
  required String invoiceNumber,
  required String tanggal,
  required String kasir,
  required String memberNama,
  required List<Map<String, dynamic>> items,
  required double gross,
  required double diskon,
  required double total,
  required double dpp,
  required double pajak,
  required String caraBayar,
  required double nominalBayar,
  required double kembalian,
  double storeTax = 0,
  double ongkir = 0,
  String? voucherKode,
  String? npwp,
  String? invoiceNote,
  String? salesTipe,
  String? keterangan,
  String? logoFileName,
  String? logoUrl,
  String? jamTransaksi,
  bool showLoyalty = false,
  int pointRedeemed = 0,
  double pointDiscount = 0,
  int pointEarned = 0,
  int activePoints = 0,
  String? loyaltyStatusNote,
}) async {
  if (printCustomer && printKitchen) {
    return PrinterHelper.printBoth(
      storeName: storeName,
      storeAddress: storeAddress,
      invoiceNumber: invoiceNumber,
      tanggal: tanggal,
      kasir: kasir,
      memberNama: memberNama,
      items: items,
      gross: gross,
      diskon: diskon,
      total: total,
      ongkir: ongkir,
      dpp: dpp,
      pajak: pajak,
      caraBayar: caraBayar,
      nominalBayar: nominalBayar,
      kembalian: kembalian,
      storeTax: storeTax,
      voucherKode: voucherKode,
      npwp: npwp,
      invoiceNote: invoiceNote,
      salesTipe: salesTipe,
      keterangan: keterangan,
      logoFileName: logoFileName,
      logoUrl: logoUrl,
      jamTransaksi: jamTransaksi,
      showLoyalty: showLoyalty,
      pointRedeemed: pointRedeemed,
      pointDiscount: pointDiscount,
      pointEarned: pointEarned,
      activePoints: activePoints,
      loyaltyStatusNote: loyaltyStatusNote,
    );
  }

  if (printCustomer) {
    final customerOk = await PrinterHelper.printInvoice(
      storeName: storeName,
      storeAddress: storeAddress,
      npwp: npwp,
      invoiceNote: invoiceNote,
      invoiceNumber: invoiceNumber,
      tanggal: tanggal,
      kasir: kasir,
      memberNama: memberNama,
      items: items,
      gross: gross,
      diskon: diskon,
      total: total,
      ongkir: ongkir,
      dpp: dpp,
      pajak: pajak,
      caraBayar: caraBayar,
      nominalBayar: nominalBayar,
      kembalian: kembalian,
      voucherKode: voucherKode,
      storeTax: storeTax,
      salesTipe: salesTipe,
      keterangan: keterangan,
      logoFileName: logoFileName,
      logoUrl: logoUrl,
      jamTransaksi: jamTransaksi,
      showLoyalty: showLoyalty,
      pointRedeemed: pointRedeemed,
      pointDiscount: pointDiscount,
      pointEarned: pointEarned,
      activePoints: activePoints,
      loyaltyStatusNote: loyaltyStatusNote,
    );
    return (customer: customerOk, kitchen: false);
  }

  if (printKitchen) {
    final kitchenOk = await PrinterHelper.printKitchen(
      storeName: storeName,
      invoiceNumber: invoiceNumber,
      tanggal: tanggal,
      kasir: kasir,
      memberNama: memberNama,
      items: items,
      total: total,
      salesTipe: salesTipe,
      keterangan: keterangan,
      jamTransaksi: jamTransaksi,
    );
    return (customer: false, kitchen: kitchenOk);
  }

  return (customer: false, kitchen: false);
}

/// Bangun teks Share Invoice — mendukung mode tersinkronisasi (ringkas + link)
/// maupun offline belum tersinkronisasi (lengkap dengan daftar item, subtotal,
/// & catatan link `InvoiceLanding.php` aktif setelah sync).
@visibleForTesting
String buildShareInvoiceText({
  required String baseUrl,
  required String invoiceNumber,
  required String storeName,
  required List<CartItem> items,
  required double gross,
  required double diskon,
  required double total,
  double ongkir = 0,
  bool memberSelected = false,
  Map<String, dynamic>? loyaltyInfo,
  bool isSynced = true,
  String? deviceCreatedAt,
  DateTime? nowOverride,
}) {
  final webBase = baseUrl.endsWith('/api')
      ? '${baseUrl.substring(0, baseUrl.length - 4)}/'
      : (baseUrl.endsWith('/api/')
          ? '${baseUrl.substring(0, baseUrl.length - 5)}/'
          : (baseUrl.endsWith('/') ? baseUrl : '$baseUrl/'));
  final landingUrl =
      '${webBase}InvoiceLanding.php?number=${Uri.encodeComponent(invoiceNumber)}';

  final String tanggalStr;
  if (deviceCreatedAt != null && deviceCreatedAt.trim().length >= 16) {
    final dt = deviceCreatedAt.trim();
    // YYYY-MM-DD HH:mm -> dd/MM/yyyy HH:mm
    final parts = dt.substring(0, 10).split('-');
    if (parts.length == 3) {
      tanggalStr =
          '${parts[2]}/${parts[1]}/${parts[0]} ${dt.substring(11, 16)}';
    } else {
      tanggalStr = dt.substring(0, 16);
    }
  } else {
    final now = nowOverride ?? DateTime.now();
    tanggalStr =
        '${now.day.toString().padLeft(2, '0')}/${now.month.toString().padLeft(2, '0')}/${now.year} '
        '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
  }

  final sb = StringBuffer();
  sb.writeln('*INVOICE:* $invoiceNumber');
  sb.writeln('Toko: *$storeName*');
  sb.writeln('Tanggal: $tanggalStr');

  if (!isSynced && items.isNotEmpty) {
    sb.writeln('');
    sb.writeln('*Detail Item:*');
    for (final item in items) {
      final qtyStr = '${item.qty}';
      final hpjStr = CurrencyFormat.format(item.hpj);
      final subStr = CurrencyFormat.format(item.subtotal);
      sb.writeln('• ${item.nama} ($qtyStr x Rp $hpjStr) = Rp $subStr');
      if (item.isFree) {
        sb.writeln('  (GRATIS)');
      } else if (item.diskonPersen > 0) {
        sb.writeln('  Diskon: ${item.diskonPersen.toStringAsFixed(0)}%');
      } else if (item.diskonNominal > 0) {
        sb.writeln('  Diskon: -Rp ${CurrencyFormat.format(item.diskonNominal)}');
      }
    }
    sb.writeln('');
    sb.writeln('Subtotal: Rp ${CurrencyFormat.format(gross)}');
    if (diskon > 0) {
      sb.writeln('Diskon: -Rp ${CurrencyFormat.format(diskon)}');
    }
  }

  if (ongkir > 0) {
    sb.writeln('Ongkir: Rp ${CurrencyFormat.format(ongkir)}');
  }
  sb.writeln('Total: *Rp ${CurrencyFormat.format(total + ongkir)}*');

  if (loyaltyInfo != null &&
      (loyaltyInfo['is_active'] == true || loyaltyInfo['is_active'] == 1)) {
    final isRetur =
        loyaltyInfo['is_retur'] == true || loyaltyInfo['is_retur'] == 1;
    final isEstimated =
        loyaltyInfo['is_estimated'] == true || loyaltyInfo['is_estimated'] == 1;
    if (isRetur && loyaltyInfo['reversed'] == true) {
      final clawed = (loyaltyInfo['earned_clawed_back'] as num?)?.toInt() ?? 0;
      final refunded =
          (loyaltyInfo['redeemed_refunded_active'] as num?)?.toInt() ?? 0;
      final activePts = (loyaltyInfo['active_points'] as num?)?.toInt() ?? 0;
      sb.writeln('');
      sb.writeln('*Info Loyalty Point (Retur):*');
      if (clawed > 0) {
        sb.writeln('• Tarik Earn: -${CurrencyFormat.format(clawed)} Poin');
      }
      if (refunded > 0) {
        sb.writeln(
          '• Kembali Redeem: +${CurrencyFormat.format(refunded)} Poin',
        );
      }
      sb.writeln('• Sisa Saldo: ${CurrencyFormat.format(activePts)} Poin');
    } else if (!isRetur) {
      final ptRedeemed = (loyaltyInfo['point_redeemed'] as num?)?.toInt() ?? 0;
      final ptDiscount =
          (loyaltyInfo['point_discount'] as num?)?.toDouble() ?? 0;
      final ptEarned = (loyaltyInfo['point_earned'] as num?)?.toInt() ?? 0;
      final activePts = (loyaltyInfo['active_points'] as num?)?.toInt() ?? 0;
      if (ptRedeemed > 0 || ptEarned > 0 || memberSelected) {
        sb.writeln('');
        sb.writeln('*Info Loyalty Point:*');
        if (ptRedeemed > 0) {
          sb.writeln(
            '• Point Dipakai: -${CurrencyFormat.format(ptRedeemed)} Poin (Rp ${CurrencyFormat.format(ptDiscount)})',
          );
        }
        sb.writeln(
          '• Point Didapat: +${CurrencyFormat.format(ptEarned)} Poin${isEstimated && ptEarned > 0 ? ' (estimasi)' : ''}',
        );
        sb.writeln('• Sisa Saldo: ${CurrencyFormat.format(activePts)} Poin');
        if (isEstimated && ptEarned > 0) {
          sb.writeln('_Estimasi poin (diproses saat sync)_');
        }
      }
    }
  }

  sb.writeln('');
  if (!isSynced) {
    sb.writeln(
      'Link invoice online (aktif setelah tersinkronisasi):',
    );
  } else {
    sb.writeln('Lihat invoice:');
  }
  sb.write(landingUrl);

  return sb.toString();
}
