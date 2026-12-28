// AUTO-SPLIT FROM penjualan_screen.dart — bagian: Shift polling, dialog buka/tutup shift, navigasi home, rekap row helper.
// Berisi method/widget yang dipindah ke extension agar file utama lebih ringkas.
// Behavior identik dengan versi monolitik sebelumnya.
part of 'penjualan_screen.dart';

// ============================================================
// FORMATTER — thousand separator ("." ala format Rupiah) untuk
// input modal kasir. Contoh: 100000 -> 100.000
// ============================================================
class _RibuanInputFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final digitsOnly = newValue.text.replaceAll(RegExp(r'[^0-9]'), '');

    if (digitsOnly.isEmpty) {
      return newValue.copyWith(text: '');
    }

    final formatted = _formatRibuan(digitsOnly);

    return TextEditingValue(
      text: formatted,
      selection: TextSelection.collapsed(offset: formatted.length),
    );
  }

  static String _formatRibuan(String digits) {
    final reversed = digits.split('').reversed.toList();
    final buffer = StringBuffer();
    for (int i = 0; i < reversed.length; i++) {
      if (i != 0 && i % 3 == 0) buffer.write('.');
      buffer.write(reversed[i]);
    }
    return buffer.toString().split('').reversed.join();
  }
}

/// Helper untuk parse balik teks yang sudah diberi separator ribuan
/// menjadi angka (double), dipakai sebelum kirim ke service.
double _parseModalKasir(String text) {
  final cleaned = text.replaceAll('.', '').replaceAll(',', '').trim();
  return double.tryParse(cleaned) ?? 0;
}

extension PenjualanShiftX on _PenjualanScreenState {
  void _startShiftPolling() {
    _shiftPollingTimer?.cancel();
    // Background polling tiap 5 menit (santai, tidak membebani jaringan/baterai)
    // Di luar timer ini, cek shift juga otomatis dipanggil saat pull-to-refresh
    // dan saat aplikasi di-resume dari background.
    _shiftPollingTimer = Timer.periodic(const Duration(minutes: 5), (_) {
      _checkShiftStillActive();
    });
  }

  Future<void> _checkShiftStillActive() async {
    if (_shiftID == 0 || _activeStoreID == 0 || _activeOrgID == 0) return;
    if (_isCheckingShift) return;
    _isCheckingShift = true;

    try {
      final result = await ShiftService.cekShift(
        token: _token,
        storeID: _activeStoreID,
        organisasiID: _activeOrgID,
        userID: _userID,
      );

      // 1. Jika terjadi error koneksi / timeout / server blip -> abaikan (diam saja)
      if (result.status == ShiftStatus.error) {
        debugPrint('[_checkShiftStillActive] Gagal cek shift karena kendala koneksi -> abaikan.');
        return;
      }

      // 2. Jika shift masih aktif dan milik user ini -> aman
      final stillActive =
          result.status == ShiftStatus.milikSaya && result.shiftID == _shiftID;
      if (stillActive) return;

      // 3. Jika server mengindikasikan shift tidak aktif, JANGAN langsung force-close!
      // Lakukan double-check (verifikasi ulang 2 kali dengan jeda 2 detik) untuk mencegah
      // false alarm akibat fluktuasi sinyal atau request flapping.
      bool confirmedClosed = true;
      for (int i = 0; i < 2; i++) {
        await Future.delayed(const Duration(seconds: 2));
        if (!mounted) return;

        final retryResult = await ShiftService.cekShift(
          token: _token,
          storeID: _activeStoreID,
          organisasiID: _activeOrgID,
          userID: _userID,
        );

        // Jika salah satu pengecekan ulang mengalami error koneksi, jangan force-close
        if (retryResult.status == ShiftStatus.error) {
          debugPrint('[_checkShiftStillActive] Retry verifikasi ke-${i + 1} mengalami kendala jaringan -> batalkan force-close.');
          confirmedClosed = false;
          break;
        }

        // Jika shift terdeteksi masih aktif milik user ini, batalkan force-close
        if (retryResult.status == ShiftStatus.milikSaya && retryResult.shiftID == _shiftID) {
          debugPrint('[_checkShiftStillActive] Retry verifikasi ke-${i + 1}: shift masih aktif -> batalkan force-close.');
          confirmedClosed = false;
          break;
        }
      }

      if (confirmedClosed && mounted) {
        _onShiftForceClosed();
      }
    } catch (_) {
      // Offline/timeout → diam saja
    } finally {
      _isCheckingShift = false;
    }
  }

  void _onShiftForceClosed() {
    _shiftPollingTimer?.cancel();
    if (!mounted) return;
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => AlertDialog(
        title: const Text('Shift Ditutup'),
        content: const Text(
          'Shift kamu telah ditutup dari perangkat lain.\n'
          'Silakan buka shift baru untuk melanjutkan.',
        ),
        actions: [
          ElevatedButton(
            onPressed: () {
              Navigator.pop(context);
              _goToHome();
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF1D273B),
            ),
            child: const Text('OK', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
  }

  void _goToHome() {
    if (!mounted) return;
    Navigator.pushAndRemoveUntil(
      context,
      MaterialPageRoute(builder: (_) => const HomeScreen()),
      (route) => false,
    );
  }

  // ============================================================
  // PHASE 1 — Load session + store (tanpa shift check)
  // ============================================================
  Future<int> _showBukaShiftDialog({
    required int storeID,
    required int organisasiID,
  }) async {
    final modalController = TextEditingController(text: '0');

    final confirm = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => AlertDialog(
        title: const Text('Buka Shift'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Input modal kasir awal:',
              style: TextStyle(color: Colors.grey),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: modalController,
              keyboardType: TextInputType.number,
              autofocus: true,
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                _RibuanInputFormatter(),
              ],
              decoration: const InputDecoration(
                labelText: 'Modal Kasir',
                border: OutlineInputBorder(),
                prefixText: 'Rp ',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Batal'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF1D273B),
            ),
            child: const Text(
              'Buka Shift',
              style: TextStyle(color: Colors.white),
            ),
          ),
        ],
      ),
    );

    if (confirm != true) return 0;

    final modal = _parseModalKasir(modalController.text);

    final shiftID = await ShiftService.bukaShift(
      token: _token,
      storeID: storeID,
      organisasiID: organisasiID,
      userID: _userID,
      modalKasir: modal,
    );

    if (shiftID == 0 && mounted) {
      await _showErrorAlert(
        'Gagal membuka shift. Silakan coba lagi.',
        title: 'Gagal Buka Shift',
      );
    }
    return shiftID;
  }

  // ============================================================
  // BUKA SHIFT — Bottom Sheet blocker (dari flow V2.1)
  // Non-dismissible: user HARUS buka shift untuk lanjut ke POS.
  // Dipanggil dari _checkAndEnsureShift ketika shift belum ada.
  // ============================================================
  Future<int> _showBukaShiftSheet({
    required int storeID,
    required int organisasiID,
    required String storeName,
  }) async {
    final modalController = TextEditingController(text: '0');
    final completer = Completer<int>();

    if (!mounted) return 0;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      isDismissible: false,
      enableDrag: false,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
        child: Container(
          decoration: const BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
          ),
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Handle bar
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 16),
                  decoration: BoxDecoration(
                    color: Colors.grey.shade300,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              // Icon + judul
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: const Color(0xFF1D273B).withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: const Icon(
                      Icons.lock_clock,
                      color: Color(0xFF1D273B),
                      size: 22,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Shift Belum Dibuka',
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.bold,
                            color: Color(0xFF1D273B),
                          ),
                        ),
                        Text(
                          storeName,
                          style: TextStyle(
                            fontSize: 13,
                            color: Colors.grey.shade600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 20),
              const Text(
                'Modal kasir awal:',
                style: TextStyle(fontSize: 13, color: Colors.grey),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: modalController,
                keyboardType: TextInputType.number,
                autofocus: false,
                inputFormatters: [
                  FilteringTextInputFormatter.digitsOnly,
                  _RibuanInputFormatter(),
                ],
                decoration: const InputDecoration(
                  labelText: 'Modal Kasir',
                  border: OutlineInputBorder(),
                  prefixText: 'Rp ',
                ),
              ),
              const SizedBox(height: 20),
              _BukaShiftButton(
                token: _token,
                storeID: storeID,
                organisasiID: organisasiID,
                userID: _userID,
                modalController: modalController,
                onSuccess: (shiftID) {
                  completer.complete(shiftID);
                  Navigator.pop(ctx);
                },
              ),
            ],
          ),
        ),
      ),
    );

    // Jika sheet ditutup tanpa complete (seharusnya tidak terjadi karena
    // isDismissible:false), kembalikan 0 sebagai safety net.
    return completer.isCompleted ? completer.future : Future.value(0);
  }

  // ============================================================
  // TUTUP SHIFT — F2-8: Cegah tutup shift saat checkout/sync berlangsung
  //               atau saat ada checkout belum terverifikasi, dan gunakan
  //               total otoritatif yang dihitung server saat tutup shift.
  // ============================================================
  Future<void> _tutupShift() async {
    if (_isCartLockedByUnverifiedCheckout) {
      _showUnverifiedLockReminder();
      return;
    }
    if (_isCheckoutBusy || _isPaying || _isCartSyncing) {
      await _showWarningAlert(
        'Tidak dapat menutup shift saat transaksi pembayaran atau sinkronisasi keranjang sedang berlangsung. Selesaikan proses terlebih dahulu.',
        title: 'Transaksi Sedang Berlangsung',
      );
      return;
    }

    final state = ref.read(penjualanProvider);

    // F2-1 Guard Tutup Shift: coba Sync Sekarang otomatis sebelum tutup shift.
    // Bila masih ada transaksi lokal belum sync, tampilkan warning tegas dengan
    // opsi "Batal / Tunggu Sinyal" vs "Tetap Tutup".
    int unsyncedBefore =
        await SyncEngine.instance.getUnsyncedCount(storeId: state.storeID);
    if (unsyncedBefore > 0 && mounted) {
      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (_) => const PopScope(
          canPop: false,
          child: AlertDialog(
            content: Row(
              children: [
                CircularProgressIndicator(),
                SizedBox(width: 16),
                Expanded(
                  child: Text('Menyinkronkan transaksi offline sebelum tutup shift...'),
                ),
              ],
            ),
          ),
        ),
      );
      try {
        await SyncEngine.instance.syncNow();
      } finally {
        if (mounted) Navigator.pop(context);
      }
      if (!mounted) return;
      unsyncedBefore =
          await SyncEngine.instance.getUnsyncedCount(storeId: state.storeID);
      if (unsyncedBefore > 0) {
        if (!mounted) return;
        final proceedWithPending = await showDialog<bool>(
          context: context,
          barrierDismissible: false,
          builder: (ctx) => AlertDialog(
            title: const Row(
              children: [
                Icon(Icons.warning_amber_rounded, color: Colors.orange),
                SizedBox(width: 8),
                Expanded(child: Text('Transaksi Offline Belum Tersinkronisasi')),
              ],
            ),
            content: Text(
              'Masih ada $unsyncedBefore transaksi offline yang belum terkirim ke server.\n\n'
              'Jika Anda tetap menutup shift sekarang, angka total tutup shift di server belum mencakup transaksi yang masih di antrean lokal. '
              'Disarankan tunggu sinyal dan sinkronkan dulu.',
            ),
            actions: [
              ElevatedButton(
                onPressed: () => Navigator.pop(ctx, false),
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF1D273B),
                ),
                child: const Text(
                  'Batal / Tunggu Sinyal',
                  style: TextStyle(color: Colors.white),
                ),
              ),
              TextButton(
                onPressed: () => Navigator.pop(ctx, true),
                style: TextButton.styleFrom(foregroundColor: Colors.red),
                child: const Text('Tetap Tutup'),
              ),
            ],
          ),
        );
        if (proceedWithPending != true || !mounted) return;
      }
    }

    final rekap = await ShiftService.getRekapShift(
      token: _token,
      shiftID: _shiftID,
      storeID: state.storeID,
      organisasiID: state.organisasiID,
    );

    if (rekap.isEmpty || !mounted) return;

    final openShift = rekap['open_shift'] ?? '';
    final modalKasir = (rekap['modal_kasir'] as num).toDouble();
    final totalSales = (rekap['total_sales'] as num).toDouble();
    final jumlahInv = rekap['jumlah_invoice'] as int;
    final otherDevices = (rekap['other_devices'] is List)
        ? (rekap['other_devices'] as List)
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList()
        : <Map<String, dynamic>>[];

    final confirm = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Tutup Shift'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _rekapRow('Buka Shift', openShift.toString().substring(0, 16)),
              const Divider(),
              _rekapRow('Modal Kasir', 'Rp ${CurrencyFormat.format(modalKasir)}'),
              _rekapRow('Jumlah Invoice', '$jumlahInv transaksi'),
              _rekapRow('Total Sales', 'Rp ${CurrencyFormat.format(totalSales)}'),
              if (otherDevices.isNotEmpty) ...[
                const Divider(),
                Text(
                  'Perangkat lain di outlet ini (pastikan sudah sync):',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: Colors.orange.shade900,
                  ),
                ),
                const SizedBox(height: 4),
                ...otherDevices.map((d) => Text(
                      '• Dev ${d['device_code'] ?? '-'} (${d['device_name'] ?? 'Tablet'}) — aktif: ${d['last_seen_at'] ?? '-'}',
                      style: TextStyle(
                        fontSize: 11,
                        color: Colors.grey.shade700,
                      ),
                    )),
              ],
              const Divider(),
              const SizedBox(height: 8),
              const Text(
                'Yakin ingin menutup shift?',
                textAlign: TextAlign.center,
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Batal'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
            child: const Text(
              'Tutup Shift',
              style: TextStyle(color: Colors.white),
            ),
          ),
        ],
      ),
    );

    if (confirm != true || !mounted) return;

    // Re-check sesaat sebelum kirim tutupShift agar tidak balapan dengan checkout
    if (_isCartLockedByUnverifiedCheckout) {
      _showUnverifiedLockReminder();
      return;
    }
    if (_isCheckoutBusy || _isPaying || _isCartSyncing) {
      await _showWarningAlert(
        'Proses pembayaran baru saja dimulai. Tunggu transaksi selesai sebelum menutup shift.',
        title: 'Transaksi Sedang Berlangsung',
      );
      return;
    }

    _setState(() => _isPaying = true);
    late final ({
      bool success,
      double? totalSales,
      int? jumlahInvoice,
      String? message,
    }) closeRes;
    try {
      closeRes = await ShiftService.tutupShiftDetailed(
        token: _token,
        shiftID: _shiftID,
        storeID: state.storeID,
        organisasiID: state.organisasiID,
        totalSales: totalSales,
        jumlahInvoice: jumlahInv,
      );
    } finally {
      if (mounted) _setState(() => _isPaying = false);
    }

    if (!mounted) return;

    if (closeRes.success) {
      final finalSales = closeRes.totalSales ?? totalSales;
      final finalInvCount = closeRes.jumlahInvoice ?? jumlahInv;
      ref.read(penjualanProvider.notifier).reset(preserveLoyaltyConfig: false);
      await showDialog(
        context: context,
        barrierDismissible: false,
        builder: (_) => AlertDialog(
          title: const Text('Shift Ditutup'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.check_circle, color: Colors.green, size: 56),
              const SizedBox(height: 16),
              Text(
                'Total Sales: Rp ${CurrencyFormat.format(finalSales)}',
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
              Text(
                '$finalInvCount transaksi',
                style: const TextStyle(color: Colors.grey),
              ),
            ],
          ),
          actions: [
            ElevatedButton(
              onPressed: () {
                Navigator.pop(context);
                _goToHome();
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
      );
    } else {
      await _showErrorAlert(
        closeRes.message?.isNotEmpty == true
            ? closeRes.message!
            : 'Gagal menutup shift. Silakan coba lagi.',
        title: 'Gagal Tutup Shift',
      );
    }
  }

  Widget _rekapRow(String label, String value) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(label, style: const TextStyle(color: Colors.grey)),
            Text(value, style: const TextStyle(fontWeight: FontWeight.bold)),
          ],
        ),
      );

  // ============================================================
  // SEARCH PRODUK — cek package dulu sebelum insert
  // ============================================================

}
