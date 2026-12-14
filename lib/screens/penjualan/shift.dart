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
  // TUTUP SHIFT — Wajib Sync Penuh Sebelum Close Shift:
  // 1. Paksa sinkronisasi semua transaksi lokal outlet sampai habis.
  // 2. Jika masih ada invoice lokal yang belum tersinkronisasi, BLOKIR
  //    Tutup Shift (tidak ada opsi "Tetap Tutup"): kasir wajib Sync Ulang,
  //    cek Antrean Sync, atau Login Ulang hingga 0 invoice pending/gagal.
  // 3. Re-verifikasi terakhir tepat sebelum memanggil ShiftService.tutupShift.
  // 4. Tampilkan daftar `other_devices` + `last_seen_at` dari `getRekapShift`.
  // ============================================================
  Future<void> _tutupShift() async {
    final state = ref.read(penjualanProvider);
    final activeStoreId = state.storeID > 0 ? state.storeID : _activeStoreID;
    final activeOrgId =
        state.organisasiID > 0 ? state.organisasiID : _activeOrgID;

    // 1. Wajib sync & verifikasi seluruh invoice lokal outlet sudah tersinkron
    while (true) {
      if (mounted) {
        showDialog(
          context: context,
          barrierDismissible: false,
          builder: (_) => const AlertDialog(
            content: Row(
              children: [
                SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(strokeWidth: 2.4),
                ),
                SizedBox(width: 14),
                Expanded(
                  child: Text(
                    'Menyinkronkan semua invoice lokal sebelum tutup shift...',
                    style: TextStyle(fontSize: 13.5),
                  ),
                ),
              ],
            ),
          ),
        );
      }

      final gate = await LocalSyncMonitorRepository.syncAndVerifyBeforeCloseShift(
        storeId: activeStoreId,
      );

      if (mounted) {
        Navigator.pop(context); // tutup progress dialog
      }
      if (!mounted) return;

      if (gate.canCloseShift) {
        break;
      }

      // 2. Masih ada invoice lokal belum sync -> BLOKIR tutup shift (tanpa bypass)
      final action = await showCloseShiftSyncRequiredDialog(
        context: context,
        summary: gate.unsynced,
        isOnline: gate.isOnline,
        authRequired: gate.authRequired,
      );

      if (!mounted) return;
      if (action == CloseShiftSyncBlockAction.retrySync) {
        continue;
      }
      if (action == CloseShiftSyncBlockAction.openQueue) {
        await Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => SyncQueueScreen(
              storeId: activeStoreId > 0 ? activeStoreId : null,
              organisasiId: activeOrgId > 0 ? activeOrgId : null,
            ),
          ),
        );
        return;
      }
      if (action == CloseShiftSyncBlockAction.reLogin) {
        await Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const LoginScreen()),
        );
        return;
      }
      return;
    }

    // 3. Ambil rekap shift dari server (tutup shift wajib online)
    final rekap = await ShiftService.getRekapShift(
      token: _token,
      shiftID: _shiftID,
      storeID: activeStoreId,
      organisasiID: activeOrgId,
      deviceToken: _deviceToken,
    );

    if (!mounted) return;
    if (rekap.isEmpty) {
      await _showErrorAlert(
        'Gagal mengambil rekap shift dari server.\nTutup shift membutuhkan koneksi internet yang stabil.',
        title: 'Gagal Memuat Rekap Shift',
      );
      return;
    }

    final openShiftRaw = (rekap['open_shift'] ?? '').toString();
    final openShiftDisplay =
        openShiftRaw.length >= 16 ? openShiftRaw.substring(0, 16) : openShiftRaw;
    final modalKasir = (rekap['modal_kasir'] as num?)?.toDouble() ?? 0.0;
    final totalSales = (rekap['total_sales'] as num?)?.toDouble() ?? 0.0;
    final jumlahInv = (rekap['jumlah_invoice'] as num?)?.toInt() ?? 0;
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
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _rekapRow('Buka Shift', openShiftDisplay),
              const Divider(),
              _rekapRow(
                  'Modal Kasir', 'Rp ${CurrencyFormat.format(modalKasir)}'),
              _rekapRow('Jumlah Invoice', '$jumlahInv transaksi'),
              _rekapRow(
                  'Total Sales', 'Rp ${CurrencyFormat.format(totalSales)}'),
              if (otherDevices.isNotEmpty) ...[
                const SizedBox(height: 10),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.blue.shade50,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: Colors.blue.shade200),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            Icons.devices_other_rounded,
                            size: 16,
                            color: Colors.blue.shade800,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              'Perangkat Lain di Outlet Ini (${otherDevices.length})',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.bold,
                                color: Colors.blue.shade900,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      for (final d in otherDevices)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 4),
                          child: Text(
                            '• Dev ${(d['device_code'] ?? '?').toString().toUpperCase()}'
                            '${(d['device_name'] ?? '').toString().trim().isNotEmpty ? ' (${d['device_name']})' : ''}'
                            ' — terakhir aktif: ${_formatLastSeen(d['last_seen_at'])}',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: Colors.blue.shade900,
                            ),
                          ),
                        ),
                      const SizedBox(height: 2),
                      Text(
                        'Pastikan perangkat lain sudah selesai sinkronisasi sebelum menutup shift.',
                        style: TextStyle(
                          fontSize: 11,
                          color: Colors.blue.shade800,
                          fontStyle: FontStyle.italic,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const Divider(),
              const SizedBox(height: 8),
              const Center(
                child: Text(
                  'Yakin ingin menutup shift?',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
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

    if (confirm != true) return;

    // 4. Re-verifikasi terakhir tepat sebelum submit tutupShift
    final finalUnsynced = await LocalSyncMonitorRepository.getUnsyncedSummary(
      storeId: activeStoreId,
    );
    if (!mounted) return;
    if (finalUnsynced.hasUnsyncedInvoices) {
      await showCloseShiftSyncRequiredDialog(
        context: context,
        summary: finalUnsynced,
        isOnline: ConnectivityService.instance.isOnline,
        authRequired: SyncEngine.instance.state.authRequired,
      );
      return;
    }

    final berhasil = await ShiftService.tutupShift(
      token: _token,
      shiftID: _shiftID,
      storeID: activeStoreId,
      organisasiID: activeOrgId,
      totalSales: totalSales,
      jumlahInvoice: jumlahInv,
    );

    if (!mounted) return;

    if (berhasil) {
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
                'Total Sales: Rp ${CurrencyFormat.format(totalSales)}',
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
              Text(
                '$jumlahInv transaksi',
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
        'Gagal menutup shift. Silakan coba lagi.',
        title: 'Gagal Tutup Shift',
      );
    }
  }

  String _formatLastSeen(dynamic raw) {
    final s = (raw ?? '').toString().trim();
    if (s.isEmpty || s.toLowerCase() == 'null') return 'belum tercatat';
    return s.length >= 16 ? s.substring(0, 16) : s;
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
