// AUTO-SPLIT FROM penjualan_screen.dart — bagian: Proses bayar, kirim WA/Email, reset transaksi, print invoice/kitchen.
// Berisi method/widget yang dipindah ke extension agar file utama lebih ringkas.
// Behavior identik dengan versi monolitik sebelumnya.
part of 'penjualan_screen.dart';

// Helper murni (unit-testable) untuk F1-6: memastikan voucher dibersihkan
// saat semua item gratis SEBELUM snapshot diambil untuk checkout.
@visibleForTesting
String resolveCheckoutVoucherSnapshot({
  required bool isRetur,
  required String activeVoucher,
  required bool hasPaidItem,
}) {
  if (isRetur) return '';
  if (activeVoucher.isEmpty || !hasPaidItem) return '';
  return activeVoucher;
}

/// Hasil klasifikasi exception pada alur checkout (F3).
/// "Transaksi Gagal" HANYA boleh ditampilkan bila request terbukti belum
/// terkirim atau ditolak server secara definitif.
@visibleForTesting
enum CheckoutCatchAction {
  showDefinitiveFailure,
  showUnknownStatusVerification,
}

@visibleForTesting
CheckoutCatchAction resolveCheckoutCatchAction({
  required bool requestDispatched,
  required bool definitiveServerRejection,
}) {
  if (!requestDispatched || definitiveServerRejection) {
    return CheckoutCatchAction.showDefinitiveFailure;
  }
  return CheckoutCatchAction.showUnknownStatusVerification;
}

/// F3-6: Data struk & share final yang mengutamakan angka dan timestamp
/// otoritatif dari respons server (fallback ke state lokal bila offline /
/// server lama belum menyertakan field lengkap).
@visibleForTesting
class ReceiptFinalData {
  final String invoiceNumber;
  final double gross;
  final double diskon; // header diskon (diskon item + redeem discount)
  final double ongkir;
  final double total; // grand total termasuk ongkir
  final double dpp;
  final double pajak;
  final double nominalBayar;
  final double kembalian;
  final String caraBayar;
  final String tanggalPrint; // yyyy-MM-dd HH:mm
  final String jamTransaksi; // HH:mm
  final String tanggalShare; // dd/MM/yyyy HH:mm
  final List<Map<String, dynamic>> items;
  final bool fromServer;

  const ReceiptFinalData({
    required this.invoiceNumber,
    required this.gross,
    required this.diskon,
    required this.ongkir,
    required this.total,
    required this.dpp,
    required this.pajak,
    required this.nominalBayar,
    required this.kembalian,
    required this.caraBayar,
    required this.tanggalPrint,
    required this.jamTransaksi,
    required this.tanggalShare,
    required this.items,
    required this.fromServer,
  });

  static ReceiptFinalData resolve({
    required Map<String, dynamic> res,
    required PenjualanState fallbackState,
    required double fallbackOngkir,
    required String fallbackCaraBayar,
    required DateTime fallbackNow,
    bool isPendingOffline = false,
  }) {
    final rawInvNum =
        (res['number'] ?? res['nomor_invoice'] ?? '').toString().trim();
    final invoiceNumber =
        rawInvNum.isNotEmpty ? rawInvNum : fallbackState.number;

    final Map<String, dynamic>? loyaltyMap = (res['loyalty'] is Map)
        ? Map<String, dynamic>.from(res['loyalty'] as Map)
        : null;
    final pointDiscount = loyaltyMap != null
        ? PaymentParsing.parseAmount(loyaltyMap['point_discount'])
        : fallbackState.redeemDiscount;

    final hasServerTotal = !isPendingOffline && res['total'] != null;
    final ongkir = (!isPendingOffline && res['ongkir'] != null)
        ? PaymentParsing.parseAmount(res['ongkir'], fallback: fallbackOngkir)
        : fallbackOngkir;
    final gross = (!isPendingOffline && res['gross'] != null)
        ? PaymentParsing.parseAmount(res['gross'], fallback: fallbackState.gross)
        : fallbackState.gross;
    final diskon = (!isPendingOffline && res['diskon'] != null)
        ? PaymentParsing.parseAmount(
            res['diskon'],
            fallback: fallbackState.diskon + pointDiscount,
          )
        : (fallbackState.diskon + pointDiscount);
    final total = hasServerTotal
        ? PaymentParsing.parseAmount(
            res['total'],
            fallback: fallbackState.total + ongkir,
          )
        : (fallbackState.total + ongkir);
    final dpp = (!isPendingOffline && res['dpp'] != null)
        ? PaymentParsing.parseAmount(res['dpp'], fallback: fallbackState.dpp)
        : fallbackState.dpp;
    final pajak = (!isPendingOffline && res['pajak'] != null)
        ? PaymentParsing.parseAmount(
            res['pajak'],
            fallback: fallbackState.pajak,
          )
        : fallbackState.pajak;
    final nominalBayar = (!isPendingOffline && res['bayar'] != null)
        ? PaymentParsing.parseAmount(
            res['bayar'],
            fallback: fallbackState.nominalBayar,
          )
        : fallbackState.nominalBayar;
    final kembalian = PaymentParsing.parseAmount(res['kembalian']);

    final serverCaraBayar = (res['cara_bayar'] ?? '').toString().trim();
    final caraBayar = (!isPendingOffline && serverCaraBayar.isNotEmpty)
        ? serverCaraBayar
        : fallbackCaraBayar;

    // Timestamp otoritatif dari server (created_date / tanggal) bila tersedia
    final rawServerTs =
        (res['created_date'] ?? res['tanggal'] ?? '').toString().trim();
    DateTime? parsedServerDt;
    if (!isPendingOffline && rawServerTs.isNotEmpty) {
      parsedServerDt = DateTime.tryParse(rawServerTs.replaceFirst(' ', 'T'));
    }
    final effectiveDt = parsedServerDt ?? fallbackNow;
    final tanggalPrint =
        '${effectiveDt.year.toString().padLeft(4, '0')}-'
        '${effectiveDt.month.toString().padLeft(2, '0')}-'
        '${effectiveDt.day.toString().padLeft(2, '0')} '
        '${effectiveDt.hour.toString().padLeft(2, '0')}:'
        '${effectiveDt.minute.toString().padLeft(2, '0')}';
    final jamTransaksi =
        '${effectiveDt.hour.toString().padLeft(2, '0')}:'
        '${effectiveDt.minute.toString().padLeft(2, '0')}';
    final tanggalShare =
        '${effectiveDt.day.toString().padLeft(2, '0')}/'
        '${effectiveDt.month.toString().padLeft(2, '0')}/'
        '${effectiveDt.year} $jamTransaksi';

    List<Map<String, dynamic>> resolvedItems;
    final rawItems = res['items'];
    if (!isPendingOffline && rawItems is List && rawItems.isNotEmpty) {
      resolvedItems = rawItems.whereType<Map>().map((e) {
        final m = Map<String, dynamic>.from(e);
        return <String, dynamic>{
          'nama': (m['nama'] ?? '').toString(),
          'qty': PaymentParsing.parseIntSafe(m['qty']),
          'hpj': PaymentParsing.parseAmount(m['hpj'] ?? m['harga']),
          'subtotal': PaymentParsing.parseAmount(m['subtotal'] ?? m['netto']),
          'diskon_persen': PaymentParsing.parseAmount(m['diskon_persen']),
          'diskon_nominal': PaymentParsing.parseAmount(m['diskon_nominal']),
          'packages_notes': (m['packages_notes'] ?? '').toString(),
          'keterangan': (m['keterangan'] ?? '').toString(),
        };
      }).toList();
    } else {
      resolvedItems = fallbackState.items
          .map(
            (item) => <String, dynamic>{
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
    }

    return ReceiptFinalData(
      invoiceNumber: invoiceNumber,
      gross: gross,
      diskon: diskon,
      ongkir: ongkir,
      total: total,
      dpp: dpp,
      pajak: pajak,
      nominalBayar: nominalBayar,
      kembalian: kembalian,
      caraBayar: caraBayar,
      tanggalPrint: tanggalPrint,
      jamTransaksi: jamTransaksi,
      tanggalShare: tanggalShare,
      items: resolvedItems,
      fromServer: hasServerTotal || parsedServerDt != null,
    );
  }
}

extension PenjualanPaymentX on _PenjualanScreenState {
  // F3-2: Cek apakah cara bayar yang dipilih adalah tunai.
  // Mengutamakan flag eksplisit `is_cash` dari server; fallback aman yang
  // menolak "Non Tunai", "Cashless", "e-Cash", dll.
  bool _isCashCaraBayarId(int id) {
    final row = _caraBayarList.firstWhere(
      (c) => PaymentParsing.parseIntSafe(c['dim_carabayar_id']) == id,
      orElse: () => {'nama': ''},
    );
    return PaymentParsing.isCashPaymentMethod(row);
  }

  String _resolveCaraBayarName(int id) {
    return _caraBayarList.firstWhere(
          (c) => PaymentParsing.parseIntSafe(c['dim_carabayar_id']) == id,
          orElse: () => {'nama': ''},
        )['nama'] as String? ??
        '';
  }

  double _parseDoubleSafe(dynamic val) => PaymentParsing.parseAmount(val);

  Future<void> _prosesBayar() async {
    // F2: Jika ada transaksi sebelumnya yang belum terverifikasi, buka dialog verifikasi
    if (_isCartLockedByUnverifiedCheckout) {
      await _reopenUnverifiedCheckoutDialog();
      return;
    }
    // F1-2: Lock bersama mencegah double-submit Bayar atau race dengan Pending/CartSync
    if (_isCheckoutBusy) return;

    var state = ref.read(penjualanProvider);

    if (state.items.isEmpty) {
      await _showWarningAlert(
        'Tambahkan produk terlebih dahulu sebelum memproses pembayaran.',
        title: 'Belum Ada Produk',
      );
      return;
    }

    // F1-6: Bersihkan _activeVoucher ketika semua item gratis SEBELUM mengambil
    // activeVoucherSnapshot, supaya kode voucher basi tidak ikut terkirim/dicetak.
    final hasPaidItem = state.items.any((it) => !it.isFree);
    if (_activeVoucher.isNotEmpty && !hasPaidItem) {
      _setState(() => _activeVoucher = '');
    }

    // Ongkir & loyalty ditangkap di awal: _resetTransaksi() akan mengosongkannya,
    // sedangkan dialog sukses / print / share masih butuh nilainya.
    // Retur tidak membawa ongkir atau redeem poin (server juga mengabaikan).
    final isRetur = state.returSource.isNotEmpty;
    final ongkir = isRetur ? 0.0 : _ongkir;
    final redeemPoints = isRetur ? 0 : state.redeemPoints;
    final redeemDiscount = isRetur ? 0.0 : state.redeemDiscount;
    final activeVoucherSnapshot = resolveCheckoutVoucherSnapshot(
      isRetur: isRetur,
      activeVoucher: _activeVoucher,
      hasPaidItem: hasPaidItem,
    );
    final grandTotal = state.total + ongkir; // total barang (setelah redeem) + ongkir

    // F3-2: Tolak total negatif pada transaksi penjualan normal (non-retur)
    if (!isRetur && (grandTotal.isNaN || grandTotal.isInfinite || grandTotal < 0)) {
      await _showErrorAlert(
        'Total transaksi tidak valid (negatif). Segarkan keranjang terlebih dahulu sebelum membayar.',
        title: 'Total Tidak Valid',
      );
      return;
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

    if (mounted) _setState(() => _isPaying = true);

    bool requestDispatched = false;
    bool definitiveServerRejection = false;
    String? activeTxUuid;
    PendingCheckoutRecord? activeSendingRecord;

    try {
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
            Builder(
              builder: (_) {
                bool isSubmitting = false;
                return StatefulBuilder(
                  builder: (ctx, setDialogState) {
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
                );
              },
            ),
          ],
        ),
      );

      if (confirm != true || !mounted) return;

      // ── F2-1 DUAL-MODE CHECKOUT: Jalur Offline-First ─────────────────────
      // Hanya berjalan bila `_isOfflineFirstMode == true`.
      // Jalur online eksisting di bawahnya 100% utuh untuk outlet non-pilot & kill-switch.
      if (_isOfflineFirstMode) {
        await _executeOfflineFirstCheckout(
          state: state,
          ongkir: ongkir,
          redeemPoints: redeemPoints,
          activeVoucherSnapshot: activeVoucherSnapshot,
        );
        return;
      }

      // Pastikan client_tx_uuid tersedia untuk transaksi ini (tidak diganti saat retry)
      if (_clientTxUuid.trim().isEmpty) {
        _clientTxUuid = _PenjualanScreenState._txUuidGenerator.v4();
      }
      final txUuid = _clientTxUuid;
      activeTxUuid = txUuid;

      // F1: Persist UUID transaksi SEBELUM request checkout dikirim ke server
      // dengan status `sending`, agar tetap bertahan jika app di-kill / crash.
      final sendingRecord = PendingCheckoutRecord(
        clientTxUuid: txUuid,
        number: state.number,
        storeId: state.storeID,
        organisasiId: state.organisasiID,
        status: PendingCheckoutStatus.sending,
        total: grandTotal,
        ongkir: ongkir,
        caraBayarId: state.caraBayarID,
        voucher: activeVoucherSnapshot,
        updatedAt: DateTime.now().toIso8601String(),
      );
      activeSendingRecord = sendingRecord;
      await PendingCheckoutStore.save(sendingRecord);
      _unverifiedCheckoutState = state.copyWith(
        items: List<CartItem>.unmodifiable(state.items),
      );
      _unverifiedCheckoutOngkir = ongkir;
      _unverifiedCheckoutVoucher = activeVoucherSnapshot;
      _unverifiedIsStartupRecovery = false;
      if (mounted) _setState(() => _pendingCheckoutRecord = sendingRecord);
      if (!mounted) return;

      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (_) => const PopScope(
          canPop: false,
          child: Center(child: CircularProgressIndicator()),
        ),
      );

      Map<String, dynamic> res;
      try {
        final session = await SessionService.getSession();

        // F3: Tandai bahwa request checkout segera dikirim ke server.
        // Segala exception yang muncul setelah titik ini (termasuk pasca-commit)
        // TIDAK boleh jatuh ke pesan "Transaksi Gagal".
        requestDispatched = true;
        res = await OrderService.checkoutOrder(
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
          clientTxUuid: txUuid,
          returApproveOver48h: _returApproveOver48h,
          returApproverUsername: _returApproverUsername,
          returApproverPassword: _returApproverPassword,
          returApprovalReason: _returApprovalReason,
        );
      } finally {
        if (mounted) Navigator.pop(context); // pastikan loading selalu tertutup
      }

      if (PaymentParsing.isSuccessFlag(res['success'])) {
        await _handleCommittedCheckoutSuccess(
          res: res,
          state: state,
          ongkir: ongkir,
          activeVoucherSnapshot: activeVoucherSnapshot,
        );
      } else if (res['ambiguous_network_error'] == true ||
          !res.containsKey('success')) {
        // F1/F2/F3: Tandai record persisten sebagai `ambiguous` & kunci keranjang.
        final ambiguousRecord = sendingRecord.copyWith(
          status: PendingCheckoutStatus.ambiguous,
          updatedAt: DateTime.now().toIso8601String(),
        );
        await PendingCheckoutStore.save(ambiguousRecord);
        if (mounted) _setState(() => _pendingCheckoutRecord = ambiguousRecord);

        // Timeout/error jaringan/respons tak pasti pasca-kirim — JANGAN tampilkan "Transaksi Gagal"!
        await _showCheckoutVerificationDialog(
          txUuid: txUuid,
          state: state,
          ongkir: ongkir,
          activeVoucherSnapshot: activeVoucherSnapshot,
          initialMessage: res['message']?.toString() ??
              'Status transaksi belum dapat dipastikan karena gangguan jaringan.',
        );
      } else {
        // Penolakan definitif dari server -> transaksi tidak tercatat, bersihkan UUID tersimpan.
        definitiveServerRejection = true;
        await _clearUnverifiedCheckoutLock();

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
      // F3: Bedakan kegagalan sebelum kirim vs exception setelah request dikirim
      // (termasuk exception yang terjadi setelah server commit).
      final catchAction = resolveCheckoutCatchAction(
        requestDispatched: requestDispatched,
        definitiveServerRejection: definitiveServerRejection,
      );
      if (catchAction == CheckoutCatchAction.showUnknownStatusVerification &&
          activeTxUuid != null &&
          activeSendingRecord != null) {
        debugPrint('[Payment._prosesBayar] post-send exception: $e');
        final ambiguousRecord = activeSendingRecord.copyWith(
          status: PendingCheckoutStatus.ambiguous,
          updatedAt: DateTime.now().toIso8601String(),
        );
        await PendingCheckoutStore.save(ambiguousRecord);
        if (mounted) {
          _setState(() => _pendingCheckoutRecord = ambiguousRecord);
          await _showCheckoutVerificationDialog(
            txUuid: activeTxUuid,
            state: _unverifiedCheckoutState ?? state,
            ongkir: ongkir,
            activeVoucherSnapshot: activeVoucherSnapshot,
            initialMessage:
                'Terjadi gangguan setelah pembayaran dikirim. Periksa status di server sebelum mencoba ulang.',
          );
        }
      } else {
        debugPrint('[Payment._prosesBayar] pre-send exception: $e');
        // Kegagalan terjadi sebelum request dikirim ke server -> aman bersihkan & tampilkan Gagal
        if (!requestDispatched) {
          await _clearUnverifiedCheckoutLock();
        }
        if (mounted) {
          await _showErrorAlert(
            'Gagal memproses transaksi. Periksa koneksi atau coba lagi.',
            title: 'Transaksi Gagal',
          );
        }
      }
    } finally {
      if (mounted) _setState(() => _isPaying = false);
    }
  }

  /// C4: Dialog khusus untuk transaksi yang masuk karantina review supervisor
  /// (BUKAN dialog sukses maupun dialog "Transaksi Gagal" generik).
  Future<void> _showQuarantinedTransactionDialog({
    required String printedKode,
    int? quarantineId,
    required List<String> reasons,
    String? message,
  }) async {
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dCtx) => PopScope(
        canPop: false,
        child: AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.gpp_maybe_rounded, color: Colors.deepPurple, size: 26),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Transaksi Masuk Karantina',
                  style: TextStyle(fontSize: 17),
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
                  'Nomor: $printedKode${quarantineId != null && quarantineId > 0 ? ' (Karantina #$quarantineId)' : ''}',
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 14,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  message?.isNotEmpty == true
                      ? message!
                      : 'Transaksi ditahan di antrean karantina server karena perlu verifikasi supervisor.',
                  style: const TextStyle(fontSize: 13),
                ),
                if (reasons.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: Colors.deepPurple.shade50,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: Colors.deepPurple.shade200),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: reasons
                          .map((r) => Text(
                                '• $r',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: Colors.deepPurple.shade900,
                                ),
                              ))
                          .toList(),
                    ),
                  ),
                ],
                const SizedBox(height: 10),
                Text(
                  'Langkah berikutnya: jangan ulangi pembayaran di keranjang baru. Minta Supervisor/Admin menindaklanjuti transaksi ini melalui menu Pengaturan → Karantina.',
                  style: TextStyle(
                    fontSize: 12,
                    color: Colors.grey.shade700,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
          actions: [
            ElevatedButton(
              onPressed: () => Navigator.pop(dCtx),
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF1D273B),
              ),
              child: const Text(
                'Mengerti',
                style: TextStyle(color: Colors.white),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// C8: Dialog khusus ketika blok lease nomor seri offline habis.
  Future<void> _showLeaseExhaustedDialog(String message) async {
    if (!mounted) return;
    final retryTopUp = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.confirmation_number_outlined, color: Colors.red),
            SizedBox(width: 8),
            Expanded(child: Text('Blok Nomor Offline Habis')),
          ],
        ),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Tutup'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF1D273B),
            ),
            child: const Text(
              'Minta Blok Nomor (Online)',
              style: TextStyle(color: Colors.white),
            ),
          ),
        ],
      ),
    );
    if (retryTopUp == true) {
      await _handleManualLeaseTopUp();
    }
  }

  /// C3: Jalur lepas voucher/redeem & bayar offline yang AMAN — HANYA dipanggil
  /// bila request strict pertama terbukti belum menyentuh/commit di server
  /// (provably pre-send offline ATAU `cekStatusCheckout` mengonfirmasi `found:false`).
  /// Menggunakan `clientTxUuid` & `printedKode` yang SAMA dan mencatat alasan pelepasan.
  Future<void> _commitStrippedStrictOffline({
    required PenjualanState state,
    required double ongkir,
    required String previousVoucher,
    required int previousRedeemPoints,
    required String txUuid,
    required String existingPrintedKode,
    required String stripReasonCode,
    required String stripReasonNote,
  }) async {
    final session = await SessionService.getSession();
    final userId = (session['user_id'] as num?)?.toInt() ?? _userID;
    final caraBayarNama = _resolveCaraBayarName(state.caraBayarID);
    final isCash = _isCashCaraBayarId(state.caraBayarID);
    final salesTipeNama = _channels
            .firstWhere(
              (c) =>
                  int.tryParse(c['dim_salestipe_id'].toString()) ==
                  state.salesTipeID,
              orElse: () => {'nama': ''},
            )['nama']
            ?.toString() ??
        '';

    await LocalCartRepository.setVoucher(
      storeId: state.storeID,
      organisasiId: state.organisasiID,
      salesTipeId: state.salesTipeID,
      voucherKode: '',
    );
    ref.read(penjualanProvider.notifier).setRedeemPoints(0);
    await LocalCartRepository.setRedeemPoints(
      storeId: state.storeID,
      organisasiId: state.organisasiID,
      salesTipeId: state.salesTipeID,
      redeemPoints: 0,
    );
    final updatedSnap = await LocalCartRepository.recalculateAndGetSnapshot(
      storeId: state.storeID,
    );
    if (updatedSnap.items.isEmpty) {
      await _showWarningAlert(
        'Keranjang lokal kosong.',
        title: 'Tidak Dapat Melanjutkan',
      );
      return;
    }

    _applyLocalSnapshot(updatedSnap);
    final refreshedState = ref.read(penjualanProvider);
    final newGrandTotal = refreshedState.total + ongkir;
    final effectiveBayar = isCash
        ? (refreshedState.nominalBayar >= newGrandTotal
            ? refreshedState.nominalBayar
            : newGrandTotal)
        : newGrandTotal;

    final baseKet = _keteranganController.text.trim();
    final stripTag =
        '[Stripped strict: ${previousVoucher.isNotEmpty ? "voucher=$previousVoucher " : ""}${previousRedeemPoints > 0 ? "redeem=$previousRedeemPoints " : ""}($stripReasonNote)]';
    final combinedKet = baseKet.isEmpty ? stripTag : '$baseKet $stripTag';

    final offRes = await OfflineCheckoutService.commitStandardOfflineCheckout(
      cart: updatedSnap,
      storeId: state.storeID,
      organisasiId: state.organisasiID,
      userId: userId,
      shiftId: _shiftID,
      deviceToken: _deviceToken,
      caraBayarId: state.caraBayarID,
      caraBayarNama: caraBayarNama,
      salesTipeNama: salesTipeNama,
      ongkir: ongkir,
      nominalBayar: effectiveBayar,
      keterangan: combinedKet,
      isCash: isCash,
      clientTxUuidOverride: txUuid,
      existingPrintedKode:
          existingPrintedKode.isNotEmpty ? existingPrintedKode : null,
      strippedStrictMeta: {
        'previous_voucher': previousVoucher,
        'previous_redeem_points': previousRedeemPoints,
        'reason_code': stripReasonCode,
        'reason_note': stripReasonNote,
        'stripped_at': DateTime.now().toIso8601String(),
      },
    );

    if (!offRes.success) {
      if (offRes.blockedByLease) {
        await _showLeaseExhaustedDialog(
          offRes.message ?? 'Blok nomor invoice offline sudah habis.',
        );
      } else {
        await _showErrorAlert(
          offRes.message ?? 'Gagal bayar offline.',
          title: 'Gagal Bayar Offline',
        );
      }
      return;
    }

    _strictPendingPrintedKode = '';
    await _refreshOfflineOperationalStatus(state.storeID);
    await _handleCommittedCheckoutSuccess(
      res: {
        'success': true,
        'number': offRes.printedKode,
        'nomor_invoice': offRes.printedKode,
        'kembalian': offRes.kembalian,
      },
      state: refreshedState.copyWith(
        number: offRes.printedKode,
        nominalBayar: effectiveBayar,
      ),
      ongkir: ongkir,
      activeVoucherSnapshot: '',
      localInvoiceId: offRes.localInvoiceId,
      clientTxUuid: offRes.clientTxUuid,
      isPendingOffline: true,
    );
  }

  /// F2-1 + C3 + C4 + C8 Dual-Mode Checkout:
  /// - Jalur A (Standar — tanpa voucher & redeem): 1 ACID SQLite tx (< 100ms),
  ///   patuh batas keras lease nomor seri (C8), langsung dialog sukses + print.
  /// - Jalur B (Strict Online — pakai voucher atau redeem poin):
  ///   - Persist UUID & payload strict ke `local_strict_pending` & `PendingCheckoutStore`
  ///     SEBELUM kirim (C4).
  ///   - Tangani respons karantina eksplisit dengan dialog Karantina (C4).
  ///   - Kegagalan pasca-kirim tanpa kepastian -> kunci cart & tampilkan
  ///     "Status Transaksi Belum Diketahui" (C3 + C4); dilarang strip-offline
  ///     sebelum `cekStatusCheckout` memastikan `found: false`!
  Future<void> _executeOfflineFirstCheckout({
    required PenjualanState state,
    required double ongkir,
    required int redeemPoints,
    required String activeVoucherSnapshot,
  }) async {
    final session = await SessionService.getSession();
    final userId = (session['user_id'] as num?)?.toInt() ?? _userID;
    final caraBayarNama = _resolveCaraBayarName(state.caraBayarID);
    final isCash = _isCashCaraBayarId(state.caraBayarID);
    final salesTipeNama = _channels
            .firstWhere(
              (c) =>
                  int.tryParse(c['dim_salestipe_id'].toString()) ==
                  state.salesTipeID,
              orElse: () => {'nama': ''},
            )['nama']
            ?.toString() ??
        '';
    final keterangan = _keteranganController.text.trim();
    final cartSnap = await LocalCartRepository.recalculateAndGetSnapshot(
      storeId: state.storeID,
    );
    if (cartSnap.items.isEmpty) {
      await _showWarningAlert(
        'Keranjang lokal kosong.',
        title: 'Belum Ada Produk',
      );
      return;
    }

    final isStrict = activeVoucherSnapshot.isNotEmpty || redeemPoints > 0;
    if (!isStrict) {
      // ── Jalur A: Pure Offline-First (< 100ms) ──
      final res = await OfflineCheckoutService.commitStandardOfflineCheckout(
        cart: cartSnap,
        storeId: state.storeID,
        organisasiId: state.organisasiID,
        userId: userId,
        shiftId: _shiftID,
        deviceToken: _deviceToken,
        caraBayarId: state.caraBayarID,
        caraBayarNama: caraBayarNama,
        salesTipeNama: salesTipeNama,
        ongkir: ongkir,
        nominalBayar: state.nominalBayar,
        keterangan: keterangan,
        isCash: isCash,
        clientTxUuidOverride: _clientTxUuid,
      );

      if (!res.success) {
        if (res.blockedByLease) {
          await _refreshOfflineOperationalStatus(state.storeID);
          await _showLeaseExhaustedDialog(
            res.message ?? 'Blok nomor invoice offline sudah habis.',
          );
          return;
        }
        await _showErrorAlert(
          res.message ?? 'Gagal menyimpan transaksi lokal.',
          title: res.blockedByClock ? 'Jam Perangkat Tidak Valid' : 'Gagal Bayar',
        );
        return;
      }

      await _refreshOfflineOperationalStatus(state.storeID);

      final estLoyalty = state.loyaltyActive &&
              state.memberID != null &&
              res.estimatedEarnPoints > 0
          ? {
              'is_active': true,
              'is_retur': false,
              'is_offline_estimate': true,
              'point_earned': res.estimatedEarnPoints,
              'point_redeemed': 0,
              'point_discount': 0.0,
              'active_points': state.memberPoints + res.estimatedEarnPoints,
            }
          : null;

      await _handleCommittedCheckoutSuccess(
        res: {
          'success': true,
          'number': res.printedKode,
          'nomor_invoice': res.printedKode,
          'kembalian': res.kembalian,
          'loyalty': estLoyalty,
        },
        state: state.copyWith(number: res.printedKode),
        ongkir: ongkir,
        activeVoucherSnapshot: '',
        localInvoiceId: res.localInvoiceId,
        clientTxUuid: res.clientTxUuid,
        isPendingOffline: true,
      );
      return;
    }

    // ── Jalur B: Strict Online (Voucher / Redeem Poin) — C3 & C4 Safe ──
    if (_clientTxUuid.trim().isEmpty) {
      _clientTxUuid = _PenjualanScreenState._txUuidGenerator.v4();
    }
    final txUuid = _clientTxUuid;

    // C3: Cek pre-send offline — jika perangkat jelas offline sebelum kirim,
    // request belum pernah menyentuh server sehingga boleh pilih batal atau
    // lepas voucher/redeem & bayar offline (memakai UUID yang sama).
    if (!ConnectivityService.instance.isOnline) {
      if (!mounted) return;
      final preChoice = await showDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.wifi_off_rounded, color: Colors.orange),
              SizedBox(width: 8),
              Expanded(child: Text('Sedang Offline')),
            ],
          ),
          content: const Text(
            'Transaksi ini memakai voucher/redeem poin yang wajib diverifikasi online. '
            'Karena perangkat sedang offline dan permintaan belum dikirim ke server, Anda dapat membatalkan atau melepas voucher/redeem untuk bayar offline.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'cancel'),
              child: const Text('Batal'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, 'strip_offline'),
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF1D273B),
              ),
              child: const Text(
                'Lepas Voucher/Redeem & Bayar Offline',
                style: TextStyle(color: Colors.white),
              ),
            ),
          ],
        ),
      );
      if (preChoice == 'strip_offline' && mounted) {
        await _commitStrippedStrictOffline(
          state: state,
          ongkir: ongkir,
          previousVoucher: activeVoucherSnapshot,
          previousRedeemPoints: redeemPoints,
          txUuid: txUuid,
          existingPrintedKode: _strictPendingPrintedKode,
          stripReasonCode: 'PRE_SEND_OFFLINE',
          stripReasonNote: 'offline sebelum kirim',
        );
      }
      return;
    }

    // C4: Persist PendingCheckoutRecord status `sending` SEBELUM kirim
    final sendingRecord = PendingCheckoutRecord(
      clientTxUuid: txUuid,
      number: _strictPendingPrintedKode.isNotEmpty
          ? _strictPendingPrintedKode
          : state.number,
      storeId: state.storeID,
      organisasiId: state.organisasiID,
      status: PendingCheckoutStatus.sending,
      total: cartSnap.summary.total + ongkir,
      ongkir: ongkir,
      caraBayarId: state.caraBayarID,
      voucher: activeVoucherSnapshot,
      redeemPoints: redeemPoints,
      isStrictOffline: true,
      updatedAt: DateTime.now().toIso8601String(),
    );
    await PendingCheckoutStore.save(sendingRecord);
    _unverifiedCheckoutState = state.copyWith(
      items: List<CartItem>.unmodifiable(state.items),
    );
    _unverifiedCheckoutOngkir = ongkir;
    _unverifiedCheckoutVoucher = activeVoucherSnapshot;
    _unverifiedIsStartupRecovery = false;
    if (mounted) _setState(() => _pendingCheckoutRecord = sendingRecord);

    if (!mounted) return;
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => const PopScope(
        canPop: false,
        child: Center(child: CircularProgressIndicator()),
      ),
    );

    OfflineCheckoutResult? strictRes;
    Object? unexpectedErr;
    try {
      strictRes = await OfflineCheckoutService.executeStrictOnlineCheckout(
        cart: cartSnap,
        storeId: state.storeID,
        organisasiId: state.organisasiID,
        userId: userId,
        shiftId: _shiftID,
        deviceToken: _deviceToken,
        caraBayarId: state.caraBayarID,
        caraBayarNama: caraBayarNama,
        salesTipeNama: salesTipeNama,
        ongkir: ongkir,
        nominalBayar: state.nominalBayar,
        keterangan: keterangan,
        isCash: isCash,
        voucherKode: activeVoucherSnapshot,
        redeemPoints: redeemPoints,
        existingClientTxUuid: txUuid,
        existingPrintedKode: _strictPendingPrintedKode,
      );
    } catch (e) {
      unexpectedErr = e;
    } finally {
      if (mounted) Navigator.pop(context);
    }

    // C4: Exception pasca-kirim TIDAK boleh tampil sebagai "Transaksi Gagal"!
    if (unexpectedErr != null || strictRes == null) {
      final ambRecord = sendingRecord.copyWith(
        status: PendingCheckoutStatus.ambiguous,
        updatedAt: DateTime.now().toIso8601String(),
      );
      await PendingCheckoutStore.save(ambRecord);
      await OfflineCheckoutService.markStrictPendingAmbiguous(txUuid);
      if (mounted) {
        _setState(() => _pendingCheckoutRecord = ambRecord);
        await _showCheckoutVerificationDialog(
          txUuid: txUuid,
          state: state,
          ongkir: ongkir,
          activeVoucherSnapshot: activeVoucherSnapshot,
          isStrictOffline: true,
          strictRedeemPoints: redeemPoints,
          strictPrintedKode: _strictPendingPrintedKode,
          initialMessage:
              'Terjadi gangguan setelah pembayaran dikirim ($unexpectedErr). Periksa status di server sebelum mencoba ulang.',
        );
      }
      return;
    }

    if (strictRes.printedKode.isNotEmpty) {
      _strictPendingPrintedKode = strictRes.printedKode;
    }

    if (strictRes.blockedByLease) {
      await _clearUnverifiedCheckoutLock();
      await _refreshOfflineOperationalStatus(state.storeID);
      await _showLeaseExhaustedDialog(
        strictRes.message ?? 'Blok nomor invoice offline sudah habis.',
      );
      return;
    }

    if (strictRes.success) {
      _strictPendingPrintedKode = '';
      await _refreshOfflineOperationalStatus(state.storeID);
      await _handleCommittedCheckoutSuccess(
        res: {
          'success': true,
          'number': strictRes.finalKode,
          'nomor_invoice': strictRes.finalKode,
          'kembalian': strictRes.kembalian,
          'loyalty': strictRes.serverLoyalty,
        },
        state: state.copyWith(number: strictRes.finalKode),
        ongkir: ongkir,
        activeVoucherSnapshot: activeVoucherSnapshot,
        localInvoiceId: strictRes.localInvoiceId,
        clientTxUuid: strictRes.clientTxUuid,
        isPendingOffline: false,
      );
      return;
    }

    // C4: Tangani respons karantina secara eksplisit!
    if (strictRes.isQuarantined) {
      final qKode = strictRes.printedKode;
      _strictPendingPrintedKode = '';
      await _clearUnverifiedCheckoutLock();
      await _resetTransaksi();
      await _refreshOfflineOperationalStatus(state.storeID);
      await _showQuarantinedTransactionDialog(
        printedKode: qKode,
        quarantineId: strictRes.quarantineId,
        reasons: strictRes.quarantineReasons,
        message: strictRes.message,
      );
      return;
    }

    if (strictRes.voucherInvalid || strictRes.redeemInvalid) {
      _strictPendingPrintedKode = '';
      await _clearUnverifiedCheckoutLock();
      if (strictRes.voucherInvalid) {
        await LocalCartRepository.setVoucher(
          storeId: state.storeID,
          organisasiId: state.organisasiID,
          salesTipeId: state.salesTipeID,
          voucherKode: '',
        );
      }
      if (strictRes.redeemInvalid) {
        ref.read(penjualanProvider.notifier).setRedeemPoints(0);
        await LocalCartRepository.setRedeemPoints(
          storeId: state.storeID,
          organisasiId: state.organisasiID,
          salesTipeId: state.salesTipeID,
          redeemPoints: 0,
        );
      }
      await _refreshFromApi();
      await _showErrorAlert(
        strictRes.message ?? 'Voucher atau redeem poin tidak valid.',
        title: 'Validasi Gagal',
      );
      return;
    }

    // C3 + C4: Kegagalan pasca-kirim tanpa kepastian server -> KUNCI cart & tampilkan
    // "Status Transaksi Belum Diketahui" (NO strip-offline sebelum status dipastikan!)
    if (strictRes.isAmbiguous || strictRes.isNetworkError) {
      final ambRecord = sendingRecord.copyWith(
        number: strictRes.printedKode.isNotEmpty
            ? strictRes.printedKode
            : sendingRecord.number,
        status: PendingCheckoutStatus.ambiguous,
        updatedAt: DateTime.now().toIso8601String(),
      );
      await PendingCheckoutStore.save(ambRecord);
      if (mounted) {
        _setState(() => _pendingCheckoutRecord = ambRecord);
        await _showCheckoutVerificationDialog(
          txUuid: txUuid,
          state: state.copyWith(
            number: ambRecord.number,
          ),
          ongkir: ongkir,
          activeVoucherSnapshot: activeVoucherSnapshot,
          isStrictOffline: true,
          strictRedeemPoints: redeemPoints,
          strictPrintedKode: ambRecord.number,
          initialMessage: strictRes.message ??
              'Status transaksi strict belum dapat dipastikan karena gangguan jaringan.',
        );
      }
      return;
    }

    // Penolakan definitif server sebelum commit
    _strictPendingPrintedKode = '';
    await _clearUnverifiedCheckoutLock();
    await _showErrorAlert(
      strictRes.message ?? 'Transaksi gagal diproses.',
      title: 'Transaksi Gagal',
    );
  }

  /// F1-2: Tangani transaksi yang sudah terkonfirmasi commit di server
  /// (baik dari respons checkout langsung maupun hasil cekStatusCheckout).
  ///
  /// 1. Buat snapshot immutable untuk Print / Share / Email.
  /// 2. Segera reset cart & buat client_tx_uuid baru SEBELUM dialog/print,
  ///    agar meski print gagal atau app tertutup, cart lunas tidak bisa dibayar ulang.
  /// 3. Tampilkan dialog sukses dengan barrierDismissible: false & PopScope(canPop: false).
  Future<void> _handleCommittedCheckoutSuccess({
    required Map<String, dynamic> res,
    required PenjualanState state,
    required double ongkir,
    required String activeVoucherSnapshot,
    int localInvoiceId = 0,
    String clientTxUuid = '',
    bool isPendingOffline = false,
  }) async {
    final committedState = state.copyWith(
      items: List<CartItem>.unmodifiable(state.items),
    );
    // F3-6: Tangkap keterangan transaksi sebelum _resetTransaksi() mengosongkan controller,
    // dan bangun ReceiptFinalData dari angka/timestamp otoritatif respons server.
    final keteranganSnapshot = _keteranganController.text.trim();
    final fallbackCaraBayar = _resolveCaraBayarName(committedState.caraBayarID);
    final receiptFinal = ReceiptFinalData.resolve(
      res: res,
      fallbackState: committedState,
      fallbackOngkir: ongkir,
      fallbackCaraBayar: fallbackCaraBayar,
      fallbackNow: ClockService.instance.effectiveNow(),
      isPendingOffline: isPendingOffline,
    );
    final kembalian = receiptFinal.kembalian;
    final invoiceNumber = receiptFinal.invoiceNumber;
    final caraBayarNama = receiptFinal.caraBayar;
    final Map<String, dynamic>? loyaltySnapshot = (res['loyalty'] is Map)
        ? Map<String, dynamic>.from(res['loyalty'] as Map)
        : null;

    // Untuk mode offline-first, auto WA/Email sudah masuk local_notification_queue;
    // untuk mode online eksisting, tetap tembak _kirimWADanEmail langsung.
    if (localInvoiceId <= 0) {
      _kirimWADanEmail(
        invoiceNumber: invoiceNumber,
        storeID: committedState.storeID,
        organisasiID: committedState.organisasiID,
        memberID: committedState.memberID,
      );
    }

    // Segera bersihkan UUID tersimpan, tandai cart committed & reset transaksi
    // (sebelum dialog & print) agar checkout normal tidak meninggalkan UUID
    // tersimpan dan gagal print tidak pernah menyisakan cart lunas di layar.
    await _clearUnverifiedCheckoutLock();
    if (mounted) {
      _setState(() => _activePendingOrderID = null);
    } else {
      _activePendingOrderID = null;
    }
    await _resetTransaksi();

    if (!mounted) return;

    String? sentEmail;
    await showDialog(
      context: context,
      barrierDismissible: false,
      builder: (dialogCtx) => PopScope(
        canPop: false,
        child: StatefulBuilder(
          builder: (dialogCtx, setDialogState) => AlertDialog(
            title: Row(
              children: [
                const Expanded(child: Text('Transaksi Berhasil!')),
                if (isPendingOffline)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.orange.shade50,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: Colors.orange.shade300),
                    ),
                    child: Text(
                      'Antrean Sync',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: Colors.orange.shade900,
                      ),
                    ),
                  ),
              ],
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.check_circle,
                  color: Colors.green,
                  size: 64,
                ),
                const SizedBox(height: 8),
                Text(
                  invoiceNumber,
                  style: TextStyle(
                    fontSize: 13,
                    color: Colors.grey.shade700,
                    fontWeight: FontWeight.w600,
                  ),
                ),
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
                  memberSelected: committedState.memberID != null,
                ),
                if (isPendingOffline &&
                    loyaltySnapshot?['is_offline_estimate'] == true) ...[
                  const SizedBox(height: 6),
                  Text(
                    'Estimasi poin (diproses resmi saat sync ke server)',
                    style: TextStyle(
                      fontSize: 11,
                      color: Colors.grey.shade600,
                      fontStyle: FontStyle.italic,
                    ),
                  ),
                ],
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
                            sentEmail!.startsWith('queued:')
                                ? 'Email masuk antrean (${sentEmail!.substring(7)}) — otomatis terkirim setelah sync'
                                : 'Email terkirim ke $sentEmail',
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
              // -- Kirim Email Invoice (Smart Queue untuk offline-first) --
              TextButton.icon(
                onPressed: () async {
                  final sentTo = await showSendInvoiceEmailDialog(
                    context: dialogCtx,
                    invoiceNumber: invoiceNumber,
                    storeId: committedState.storeID,
                    organisasiId: committedState.organisasiID,
                    memberId: committedState.memberID ?? 0,
                    memberNama: committedState.memberNama,
                    initialEmail: (sentEmail != null &&
                            !sentEmail!.startsWith('queued:'))
                        ? sentEmail!
                        : committedState.memberEmail,
                    localInvoiceId: localInvoiceId,
                    clientTxUuid: clientTxUuid,
                    isPendingOffline: isPendingOffline,
                  );
                  if (sentTo != null) {
                    if (dialogCtx.mounted) {
                      setDialogState(() => sentEmail = sentTo);
                    }
                    if (sentTo.startsWith('queued:')) {
                      _showSuccessToast(
                        'Email masuk antrean — otomatis terkirim setelah sync',
                      );
                    } else {
                      _showSuccessToast(
                        'Invoice $invoiceNumber berhasil dikirim ke $sentTo',
                      );
                    }
                  }
                },
                icon: const Icon(Icons.email_outlined, size: 18),
                label: const Text('Kirim Email'),
              ),
              // -- Share Invoice (offline-ready + data final server F3-6) --
              TextButton.icon(
                onPressed: () => _shareInvoice(
                  invoiceNumber: invoiceNumber,
                  kembalian: kembalian,
                  currentState: committedState,
                  ongkir: receiptFinal.ongkir,
                  loyaltyInfo: loyaltySnapshot,
                  isPendingOffline: isPendingOffline,
                  receiptFinal: receiptFinal,
                ),
                icon: const Icon(Icons.share, size: 18),
                label: const Text('Share ...'),
              ),
              // ── Tombol Print — adaptif FnB vs non-FnB (cart sudah ter-reset aman) ──
              if (_isFnb)
                TextButton.icon(
                  onPressed: () async {
                    Navigator.pop(dialogCtx);
                    try {
                      await _showPrintSheet(
                        invoiceNumber: invoiceNumber,
                        kembalian: kembalian,
                        caraBayar: caraBayarNama,
                        currentState: committedState,
                        ongkir: receiptFinal.ongkir,
                        loyaltyInfo: loyaltySnapshot,
                        voucherKode: activeVoucherSnapshot,
                        localInvoiceId: localInvoiceId,
                        clientTxUuid: clientTxUuid,
                        receiptFinal: receiptFinal,
                        keteranganOverride: keteranganSnapshot,
                      );
                    } catch (e) {
                      debugPrint('[Payment._showPrintSheet] error: $e');
                      await _showErrorAlert(
                        'Transaksi sudah tersimpan ($invoiceNumber), namun gagal mencetak struk. Cetak ulang dari menu Invoice.',
                        title: 'Gagal Cetak Struk',
                      );
                    }
                  },
                  icon: const Icon(Icons.print, size: 18),
                  label: const Text('Print'),
                )
              else
                TextButton.icon(
                  onPressed: () async {
                    try {
                      await _handlePrint(
                        invoiceNumber: invoiceNumber,
                        kembalian: kembalian,
                        caraBayar: caraBayarNama,
                        currentState: committedState,
                        ongkir: receiptFinal.ongkir,
                        printCustomer: true,
                        printKitchen: false,
                        loyaltyInfo: loyaltySnapshot,
                        voucherKode: activeVoucherSnapshot,
                        localInvoiceId: localInvoiceId,
                        clientTxUuid: clientTxUuid,
                        receiptFinal: receiptFinal,
                        keteranganOverride: keteranganSnapshot,
                      );
                    } catch (e) {
                      debugPrint('[Payment._handlePrint] error: $e');
                      await _showErrorAlert(
                        'Transaksi sudah tersimpan ($invoiceNumber), namun gagal mencetak struk. Cetak ulang dari menu Invoice.',
                        title: 'Gagal Cetak Struk',
                      );
                    } finally {
                      if (dialogCtx.mounted) Navigator.pop(dialogCtx);
                    }
                  },
                  icon: const Icon(Icons.receipt_long, size: 18),
                  label: const Text('Print'),
                ),
              ElevatedButton(
                onPressed: () => Navigator.pop(dialogCtx),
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
      ),
    );
  }

  Future<void> _clearUnverifiedCheckoutLock() async {
    final prevUuid = _pendingCheckoutRecord?.clientTxUuid ?? '';
    await PendingCheckoutStore.clear();
    if (prevUuid.isNotEmpty) {
      await OfflineCheckoutService.clearStrictPending(prevUuid);
    }
    _unverifiedCheckoutState = null;
    _unverifiedCheckoutOngkir = 0;
    _unverifiedCheckoutVoucher = '';
    _unverifiedIsStartupRecovery = false;
    if (mounted) {
      _setState(() => _pendingCheckoutRecord = null);
    } else {
      _pendingCheckoutRecord = null;
    }
  }

  /// F2: Buka ulang dialog verifikasi dari banner kunci keranjang pasca-ambigu.
  Future<void> _reopenUnverifiedCheckoutDialog() async {
    final rec = _pendingCheckoutRecord;
    if (rec == null || !mounted) return;
    final snapState = _unverifiedCheckoutState ??
        ref.read(penjualanProvider).copyWith(
              number: rec.number.isNotEmpty
                  ? rec.number
                  : ref.read(penjualanProvider).number,
              storeID: rec.storeId > 0
                  ? rec.storeId
                  : ref.read(penjualanProvider).storeID,
              organisasiID: rec.organisasiId > 0
                  ? rec.organisasiId
                  : ref.read(penjualanProvider).organisasiID,
              caraBayarID: rec.caraBayarId > 0
                  ? rec.caraBayarId
                  : ref.read(penjualanProvider).caraBayarID,
            );
    await _showCheckoutVerificationDialog(
      txUuid: rec.clientTxUuid,
      state: snapState,
      ongkir: _unverifiedCheckoutOngkir != 0
          ? _unverifiedCheckoutOngkir
          : rec.ongkir,
      activeVoucherSnapshot: _unverifiedCheckoutVoucher.isNotEmpty
          ? _unverifiedCheckoutVoucher
          : rec.voucher,
      isStrictOffline: rec.isStrictOffline,
      strictRedeemPoints: rec.redeemPoints,
      strictPrintedKode: rec.isStrictOffline ? rec.number : '',
      initialMessage:
          'Keranjang masih dikunci karena transaksi ID ${rec.shortId} belum terverifikasi di server. Tekan Cek Status untuk memastikan status transaksi.',
      isStartupRecovery: _unverifiedIsStartupRecovery,
    );
  }

  /// F1-2 / F1 / F2 / C3 / C4: Dialog verifikasi saat timeout/gangguan jaringan
  /// pasca-kirim checkout (baik online maupun strict offline) atau saat pemulihan
  /// startup setelah app di-kill.
  Future<void> _showCheckoutVerificationDialog({
    required String txUuid,
    required PenjualanState state,
    required double ongkir,
    required String activeVoucherSnapshot,
    required String initialMessage,
    bool isStartupRecovery = false,
    bool isStrictOffline = false,
    int strictRedeemPoints = 0,
    String strictPrintedKode = '',
  }) async {
    if (!mounted) return;

    Map<String, dynamic>? committedResult;
    bool confirmedNotFoundFinal = false;
    bool supervisorOverridden = false;

    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogCtx) {
        bool isChecking = false;
        bool confirmedNotFound = false;
        String statusText = initialMessage;

        return PopScope(
          canPop: false,
          child: StatefulBuilder(
            builder: (dialogCtx, setDialogState) => AlertDialog(
              title: const Row(
                children: [
                  Icon(Icons.wifi_off_rounded, color: Colors.orange, size: 24),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Status Transaksi Belum Diketahui',
                      style: TextStyle(fontSize: 17),
                    ),
                  ),
                ],
              ),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(statusText, style: const TextStyle(fontSize: 13.5)),
                  const SizedBox(height: 10),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: confirmedNotFound
                          ? Colors.green.shade50
                          : Colors.orange.shade50,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: confirmedNotFound
                            ? Colors.green.shade300
                            : Colors.orange.shade200,
                      ),
                    ),
                    child: Text(
                      confirmedNotFound
                          ? 'Server mengonfirmasi transaksi ini belum tersimpan. Kunci keranjang dibuka dan aman untuk mencoba Bayar ulang.'
                          : 'Keranjang dikunci (edit, Bayar, dan Pending dinonaktifkan) sampai status dipastikan di server. ID Transaksi: ${txUuid.length >= 8 ? txUuid.substring(0, 8).toUpperCase() : txUuid}',
                      style: TextStyle(
                        fontSize: 12,
                        color: confirmedNotFound
                            ? Colors.green.shade900
                            : Colors.orange.shade900,
                      ),
                    ),
                  ),
                ],
              ),
              actions: [
                if (!confirmedNotFound)
                  TextButton(
                    onPressed: isChecking
                        ? null
                        : () async {
                            final rec = _pendingCheckoutRecord ??
                                PendingCheckoutRecord(
                                  clientTxUuid: txUuid,
                                  number: state.number,
                                  storeId: state.storeID,
                                  organisasiId: state.organisasiID,
                                  status: PendingCheckoutStatus.ambiguous,
                                  total: state.total + ongkir,
                                  ongkir: ongkir,
                                  caraBayarId: state.caraBayarID,
                                  voucher: activeVoucherSnapshot,
                                  updatedAt: DateTime.now().toIso8601String(),
                                );
                            final reason =
                                await showSupervisorCheckoutOverrideDialog(
                              dialogCtx,
                              record: rec,
                            );
                            if (reason == null || reason.trim().isEmpty) {
                              return;
                            }
                            await PendingCheckoutStore.recordSupervisorOverride(
                              record: rec,
                              userId: _userID,
                              reason: reason,
                            );
                            await _clearUnverifiedCheckoutLock();
                            supervisorOverridden = true;
                            if (dialogCtx.mounted) {
                              Navigator.pop(dialogCtx);
                            }
                          },
                    child: Text(
                      'Opsi Supervisor',
                      style: TextStyle(
                        color: Colors.red.shade700,
                        fontSize: 12.5,
                      ),
                    ),
                  ),
                TextButton(
                  onPressed: isChecking ? null : () => Navigator.pop(dialogCtx),
                  child: Text(
                    confirmedNotFound
                        ? 'Buka Kunci & Lanjutkan'
                        : 'Tutup (Tetap Dikunci)',
                  ),
                ),
                ElevatedButton.icon(
                  onPressed: isChecking
                      ? null
                      : () async {
                          setDialogState(() {
                            isChecking = true;
                            statusText = 'Memeriksa status transaksi di server...';
                          });
                          final statusRes =
                              await OrderService.checkCheckoutStatus(
                            clientTxUuid: txUuid,
                            organisasiId: state.organisasiID,
                            storeId: state.storeID,
                          );
                          if (!dialogCtx.mounted) return;
                          if (statusRes['success'] == true &&
                              statusRes['found'] == true) {
                            committedResult = statusRes;
                            Navigator.pop(dialogCtx);
                            return;
                          }
                          if (statusRes['success'] == true &&
                              statusRes['found'] == false) {
                            confirmedNotFoundFinal = true;
                            // F1/F2: Terkonfirmasi belum ada di server -> bersihkan UUID & buka kunci
                            await _clearUnverifiedCheckoutLock();
                            if (!dialogCtx.mounted) return;
                            setDialogState(() {
                              isChecking = false;
                              confirmedNotFound = true;
                              statusText =
                                  'Transaksi belum tercatat di server.';
                            });
                            return;
                          }
                          setDialogState(() {
                            isChecking = false;
                            statusText = statusRes['message']?.toString() ??
                                'Masih belum dapat terhubung ke server. Periksa koneksi lalu coba Cek Status lagi.';
                          });
                        },
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF1D273B),
                  ),
                  icon: isChecking
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(
                          Icons.sync_rounded,
                          size: 18,
                          color: Colors.white,
                        ),
                  label: Text(
                    isChecking ? 'Memeriksa...' : 'Cek Status',
                    style: const TextStyle(color: Colors.white),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );

    if (committedResult != null && mounted) {
      // C4: Jika server mengonfirmasi transaksi berada di karantina supervisor
      final isQuarFound = committedResult!['quarantined'] == true ||
          committedResult!['status'] == 'quarantined' ||
          committedResult!['status'] == 'quarantined_rejected';
      if (isQuarFound) {
        if (isStrictOffline) {
          await OfflineCheckoutService.recordStrictOutcomeFromVerification(
            clientTxUuid: txUuid,
            storeId: state.storeID,
            organisasiId: state.organisasiID,
            statusRes: committedResult!,
          );
        }
        _strictPendingPrintedKode = '';
        await _clearUnverifiedCheckoutLock();
        await _resetTransaksi();
        final qReasons = <String>[];
        if (committedResult!['reasons'] is List) {
          for (final r in committedResult!['reasons'] as List) {
            if (r is Map && r['message'] != null) {
              qReasons.add(r['message'].toString());
            } else if (r != null) {
              qReasons.add(r.toString());
            }
          }
        }
        await _showQuarantinedTransactionDialog(
          printedKode: (committedResult!['printed_kode'] ??
                  committedResult!['nomor_invoice'] ??
                  state.number)
              .toString(),
          quarantineId: (committedResult!['quarantine_id'] as num?)?.toInt(),
          reasons: qReasons,
          message: committedResult!['message']?.toString(),
        );
        return;
      }

      if (isStrictOffline) {
        await OfflineCheckoutService.recordStrictOutcomeFromVerification(
          clientTxUuid: txUuid,
          storeId: state.storeID,
          organisasiId: state.organisasiID,
          statusRes: committedResult!,
        );
        _strictPendingPrintedKode = '';
      }

      if (isStartupRecovery && state.items.isEmpty) {
        // Pemulihan cold-restart: snapshot item memori sudah tidak ada;
        // pastikan UUID dibersihkan, cart di-reset, dan tampilkan info invoice.
        await _clearUnverifiedCheckoutLock();
        if (mounted) {
          _setState(() => _activePendingOrderID = null);
        }
        await _resetTransaksi();
        if (!mounted) return;
        final invNum = (committedResult!['nomor_invoice'] ??
                committedResult!['number'] ??
                '')
            .toString()
            .trim();
        final kembalian = _parseDoubleSafe(committedResult!['kembalian']);
        await showDialog<void>(
          context: context,
          barrierDismissible: false,
          builder: (dCtx) => PopScope(
            canPop: false,
            child: AlertDialog(
              title: const Text('Transaksi Sudah Tercatat!'),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.check_circle, color: Colors.green, size: 56),
                  const SizedBox(height: 8),
                  Text(
                    invNum.isNotEmpty ? invNum : txUuid,
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 15,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Kembalian: Rp ${CurrencyFormat.format(kembalian)}',
                    style: const TextStyle(fontSize: 16),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Transaksi sebelumnya sudah tersimpan di server. Gunakan menu Invoice List jika perlu cetak ulang struk.',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 12, color: Colors.grey.shade700),
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () {
                    Navigator.pop(dCtx);
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => const InvoiceListScreen(),
                      ),
                    );
                  },
                  child: const Text('Buka Invoice List'),
                ),
                ElevatedButton(
                  onPressed: () => Navigator.pop(dCtx),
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
      } else {
        await _handleCommittedCheckoutSuccess(
          res: committedResult!,
          state: state,
          ongkir: ongkir,
          activeVoucherSnapshot: activeVoucherSnapshot,
          clientTxUuid: txUuid,
        );
      }
    } else if (confirmedNotFoundFinal && mounted) {
      if (isStrictOffline && _isOfflineFirstMode) {
        // C3: HANYA setelah server mengonfirmasi `found: false`, kasir boleh
        // memilih lepas voucher/redeem & bayar offline memakai UUID yang SAMA.
        final postVerifyChoice = await showDialog<String>(
          context: context,
          barrierDismissible: false,
          builder: (cCtx) => AlertDialog(
            title: const Row(
              children: [
                Icon(Icons.check_circle_outline, color: Colors.green),
                SizedBox(width: 8),
                Expanded(child: Text('Belum Tercatat di Server')),
              ],
            ),
            content: const Text(
              'Server mengonfirmasi transaksi strict sebelumnya belum tercatat.\n\n'
              'Anda dapat kembali ke keranjang untuk mencoba bayar ulang dengan voucher/redeem, atau melepas voucher/redeem dan membayar offline dengan ID transaksi yang sama.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(cCtx, 'cart'),
                child: const Text('Kembali ke Keranjang'),
              ),
              ElevatedButton(
                onPressed: () => Navigator.pop(cCtx, 'strip_offline'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF1D273B),
                ),
                child: const Text(
                  'Lepas Voucher/Redeem & Bayar Offline',
                  style: TextStyle(color: Colors.white),
                ),
              ),
            ],
          ),
        );
        if (postVerifyChoice == 'strip_offline' && mounted) {
          await _commitStrippedStrictOffline(
            state: state,
            ongkir: ongkir,
            previousVoucher: activeVoucherSnapshot,
            previousRedeemPoints: strictRedeemPoints,
            txUuid: txUuid,
            existingPrintedKode: strictPrintedKode.isNotEmpty
                ? strictPrintedKode
                : _strictPendingPrintedKode,
            stripReasonCode: 'CONFIRMED_NOT_FOUND_FALLBACK_OFFLINE',
            stripReasonNote: 'terkonfirmasi belum commit di server',
          );
          return;
        }
        // Kembali ke keranjang: pertahankan txUuid & printedKode untuk retry aman
        _clientTxUuid = txUuid;
        if (strictPrintedKode.isNotEmpty) {
          _strictPendingPrintedKode = strictPrintedKode;
        }
      } else {
        // Server memastikan transaksi belum ada -> rotasi UUID baru agar aman dipakai ulang
        _clientTxUuid = _PenjualanScreenState._txUuidGenerator.v4();
      }
    } else if (supervisorOverridden && mounted) {
      // Override supervisor sudah diaudit -> rotasi UUID baru & beri notifikasi jelas
      _strictPendingPrintedKode = '';
      _clientTxUuid = _PenjualanScreenState._txUuidGenerator.v4();
      _showInfoToast(
        'Kunci keranjang dibuka atas konfirmasi supervisor (tercatat di audit log).',
        backgroundColor: Colors.red.shade800,
        icon: Icons.admin_panel_settings_outlined,
        duration: const Duration(seconds: 4),
      );
    }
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
            'Dapat: +${CurrencyFormat.format(ptEarned)} Poin',
            Colors.green.shade50,
            Colors.green.shade700,
            Colors.green.shade200,
          ));
        }
        chips.add(chip(
          'Saldo Akhir: ${CurrencyFormat.format(activePts)} Poin',
          Colors.deepPurple.shade50,
          Colors.deepPurple.shade700,
          Colors.deepPurple.shade200,
        ));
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
    bool isPendingOffline = false,
    ReceiptFinalData? receiptFinal,
  }) async {
    // ── URL landing page di webapp ───────────────────────────
    final baseUrl = ApiService.baseUrl;
    final webBase = baseUrl.endsWith('/api')
        ? '${baseUrl.substring(0, baseUrl.length - 4)}/'
        : (baseUrl.endsWith('/api/')
            ? '${baseUrl.substring(0, baseUrl.length - 5)}/'
            : (baseUrl.endsWith('/') ? baseUrl : '$baseUrl/'));
    final landingUrl =
        '${webBase}InvoiceLanding.php?number=${Uri.encodeComponent(invoiceNumber)}';

    // ── F3-6: Pakai timestamp & angka final server bila tersedia ──
    final now = ClockService.instance.effectiveNow();
    final tanggalStr = receiptFinal?.tanggalShare ??
        ('${now.day.toString().padLeft(2, '0')}/${now.month.toString().padLeft(2, '0')}/${now.year} '
            '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}');
    final finalOngkir = receiptFinal?.ongkir ?? ongkir;
    final finalTotal = receiptFinal?.total ?? (currentState.total + ongkir);

    // ── Teks ringkas: Nomor, Toko, Tanggal, (Item jika offline), Total, Loyalty + URL ─────
    final sb = StringBuffer();
    sb.writeln('*INVOICE:* $invoiceNumber');
    sb.writeln('Toko: *${currentState.storeName}*');
    sb.writeln('Tanggal: $tanggalStr');
    if (isPendingOffline && currentState.items.isNotEmpty) {
      sb.writeln('');
      sb.writeln('*Daftar Item:*');
      for (final it in currentState.items) {
        sb.writeln(
          '• ${it.nama} x${it.qty} = Rp ${CurrencyFormat.format(it.subtotal)}',
        );
      }
      sb.writeln('');
    }
    if (finalOngkir > 0) {
      sb.writeln('Ongkir: Rp ${CurrencyFormat.format(finalOngkir)}');
    }
    sb.writeln(
      'Total: *Rp ${CurrencyFormat.format(finalTotal)}*',
    );

    if (loyaltyInfo != null &&
        (loyaltyInfo['is_active'] == true || loyaltyInfo['is_active'] == 1)) {
      final isRetur =
          loyaltyInfo['is_retur'] == true || loyaltyInfo['is_retur'] == 1;
      if (isRetur && loyaltyInfo['reversed'] == true) {
        final clawed =
            (loyaltyInfo['earned_clawed_back'] as num?)?.toInt() ?? 0;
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
        final ptRedeemed =
            (loyaltyInfo['point_redeemed'] as num?)?.toInt() ?? 0;
        final ptDiscount =
            (loyaltyInfo['point_discount'] as num?)?.toDouble() ?? 0;
        final ptEarned = (loyaltyInfo['point_earned'] as num?)?.toInt() ?? 0;
        final activePts = (loyaltyInfo['active_points'] as num?)?.toInt() ?? 0;
        if (ptRedeemed > 0 || ptEarned > 0 || currentState.memberID != null) {
          sb.writeln('');
          sb.writeln('*Info Loyalty Point:*');
          if (ptRedeemed > 0) {
            sb.writeln(
              '• Point Dipakai: -${CurrencyFormat.format(ptRedeemed)} Poin (Rp ${CurrencyFormat.format(ptDiscount)})',
            );
          }
          sb.writeln(
            '• Point Didapat: +${CurrencyFormat.format(ptEarned)} Poin',
          );
          sb.writeln('• Sisa Saldo: ${CurrencyFormat.format(activePts)} Poin');
        }
      }
    }

    sb.writeln('');
    sb.writeln('Lihat invoice:');
    sb.write(landingUrl);
    if (isPendingOffline) {
      sb.writeln('');
      sb.write(
        '_(Catatan: Link invoice online aktif otomatis setelah data tersinkronisasi ke server)_',
      );
    }

    await Share.share(
      sb.toString(),
      subject: 'Invoice $invoiceNumber',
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

    final defaultChannel = _channels.firstWhere(
      (c) => c['is_default'].toString() == '1',
      orElse: () =>
          _channels.isNotEmpty ? _channels.first : {'dim_salestipe_id': 0},
    );
    final targetSalesTipeID =
        int.tryParse(defaultChannel['dim_salestipe_id'].toString()) ?? 0;

    // F1-2: Bersihkan cart lokal & buat client_tx_uuid baru SEGERA sebelum
    // network call getNextOrderNumber, sehingga transaksi yang sudah lunas
    // tidak pernah tersisa atau bisa dibayar ulang walau jaringan terganggu.
    ref.read(penjualanProvider.notifier).reset();
    _clientTxUuid = _PenjualanScreenState._txUuidGenerator.v4();
    if (mounted) {
      _setState(() {
        _activeVoucher = '';
        _ongkir = 0;
        _activePendingOrderID = null;
        _activePendingLabel = '';
      });
    } else {
      _activeVoucher = '';
      _ongkir = 0;
      _activePendingOrderID = null;
      _activePendingLabel = '';
    }
    _clearKemasanState();
    _clearReturApprovalState();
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

    String newNumber = '';
    if (currentState.offlineFirstEnabled &&
        _hasLocalSnapshotReady &&
        LocalDatabase.instance.isAvailable) {
      await LocalCartRepository.clearCart(storeID);
      newNumber = (await LocalInvoiceNumberGenerator.previewNextNumber(
            storeId: storeID,
          )) ??
          '';
    } else {
      try {
        newNumber = await PosDataService.getNextOrderNumber(
          storeId: storeID,
          deviceToken: _deviceToken,
        );
      } catch (_) {
        newNumber = '';
      }
    }

    if (!mounted) return;
    ref.read(penjualanProvider.notifier).setInitialData(
          number: newNumber,
          storeID: storeID,
          storeName: storeName,
          organisasiID: organisasiID,
          salesTipeID: targetSalesTipeID,
        );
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
    int localInvoiceId = 0,
    String clientTxUuid = '',
    ReceiptFinalData? receiptFinal,
    String? keteranganOverride,
  }) async {
    if (!printCustomer && !printKitchen) return;

    // ── Tangkap keterangan & voucher SEBELUM await apa pun ───────
    final keteranganTrx =
        keteranganOverride ?? _keteranganController.text.trim();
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
        if (loyaltyInfo['is_offline_estimate'] == true && pointEarned > 0) {
          loyaltyStatusNote = 'Estimasi poin (diproses saat sync)';
        }
      }
    }

    // tr_invoice.diskon di server = diskonItem + pointDiscount.
    // currentState.diskon di Flutter = diskonItem saja, jadi kita jumlahkan
    // agar kontrak PrinterHelper identik antara print langsung & reprint.
    final double headerDiskon = currentState.diskon + pointDiscount;

    try {
      // ── Pastikan printer terhubung ke printer terpilih (F3-5) ──
      final printerConn = await PrinterHelper.ensureSavedPrinterConnected();
      if (!printerConn.connected) {
        await _showWarningAlert(
          printerConn.errorMessage ??
              'Belum ada printer terhubung. Buka menu pengaturan printer terlebih dahulu.',
          title: 'Printer Belum Terhubung',
        );
        return;
      }

      // F2-1 Instant Offline Print: di mode offline-first (atau saat sinyal putus),
      // baca profil toko dari `local_store_config` SQLite & logo cache `<appDocs>/logos/`.
      Map<String, dynamic> storeData;
      if (currentState.offlineFirstEnabled ||
          localInvoiceId > 0 ||
          !ConnectivityService.instance.isOnline) {
        final localCfg =
            await MasterSyncService.getLocalStoreConfig(currentState.storeID);
        if (localCfg != null) {
          storeData = localCfg;
        } else {
          storeData = await StoreService.getStoreData(currentState.storeID);
        }
      } else {
        storeData = await StoreService.getStoreData(currentState.storeID);
      }

      final storeName = storeData['nama'] ?? '';
      final storeAddress = storeData['alamat'] ?? '';
      final storeNpwp = storeData['npwp'] ?? '';
      final invoiceNote = storeData['invoice_note'] ?? '';
      final storeTax = (storeData['tax'] as num? ?? 0).toDouble();
      final logoFileName = storeData['logo_file_name'] ?? '';
      final logoUrl = storeData['logo_url'] ?? '';

      // (keteranganTrx sudah ditangkap di awal fungsi — lihat atas)

      // ── F3-6: Utamakan item & angka final dari server (fallback ke state lokal) ──
      final items = (receiptFinal != null && receiptFinal.items.isNotEmpty)
          ? receiptFinal.items
          : currentState.items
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

      final sessionMap = await SessionService.getSession();
      final kasirNama = sessionMap['nama'] as String? ?? '';
      final printUserId = (sessionMap['user_id'] as num?)?.toInt() ?? _userID;
      // F3-6: Gunakan timestamp final server jika tersedia, fallback ke ClockService
      final now = ClockService.instance.effectiveNow();
      final tanggal = receiptFinal?.tanggalPrint ?? now.toString().substring(0, 16);
      final jamTransaksi = receiptFinal?.jamTransaksi ??
          '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';

      final finalGross = receiptFinal?.gross ?? currentState.gross;
      final finalDiskon = receiptFinal?.diskon ?? headerDiskon;
      final finalOngkir = receiptFinal?.ongkir ?? ongkir;
      final finalTotal = receiptFinal?.total ?? (currentState.total + ongkir);
      final finalDpp = receiptFinal?.dpp ?? currentState.dpp;
      final finalPajak = receiptFinal?.pajak ?? currentState.pajak;
      final finalNominalBayar =
          receiptFinal?.nominalBayar ?? currentState.nominalBayar;
      final finalKembalian = receiptFinal?.kembalian ?? kembalian;
      final finalCaraBayar = receiptFinal?.caraBayar ?? caraBayar;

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
        gross: finalGross,
        diskon: finalDiskon,
        // total sudah termasuk ongkir; DPP & pajak tanpa ongkir
        total: finalTotal,
        ongkir: finalOngkir,
        dpp: finalDpp,
        pajak: finalPajak,
        caraBayar: finalCaraBayar,
        nominalBayar: finalNominalBayar,
        kembalian: finalKembalian,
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

      if (!mounted) return;
      if (localInvoiceId > 0 && (result.customer || result.kitchen)) {
        unawaited(OfflineCheckoutService.enqueuePrintLog(
          localInvoiceId: localInvoiceId,
          clientTxUuid: clientTxUuid,
          storeId: currentState.storeID,
          organisasiId: currentState.organisasiID,
          userId: printUserId,
          printType: (result.customer && result.kitchen)
              ? 'both'
              : (result.kitchen ? 'kitchen' : 'customer'),
        ));
      }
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
      debugPrint('[Payment._handlePrint] print error: $e');
      await _showErrorAlert(
        printKitchen && !printCustomer
            ? 'Gagal mencetak struk kitchen. Periksa koneksi printer.'
            : 'Gagal mencetak struk. Periksa koneksi printer.',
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
    int localInvoiceId = 0,
    String clientTxUuid = '',
    ReceiptFinalData? receiptFinal,
    String? keteranganOverride,
  }) async {
    final selected = await showPostPaymentPrintSheet(
      context,
      invoiceNumber: invoiceNumber,
    );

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
      localInvoiceId: localInvoiceId,
      clientTxUuid: clientTxUuid,
      receiptFinal: receiptFinal,
      keteranganOverride: keteranganOverride,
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
