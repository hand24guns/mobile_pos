// AUTO-SPLIT FROM penjualan_screen.dart — bagian: Operasi cart (remove/qty/keterangan), tambah member, voucher dialog & apply, retur.
// Berisi method/widget yang dipindah ke extension agar file utama lebih ringkas.
// Behavior identik dengan versi monolitik sebelumnya.
part of 'penjualan_screen.dart';

extension PenjualanCartX on _PenjualanScreenState {
  Future<void> _removeItem(int index) async {
    await _runCartMutation(() async {
      final state = ref.read(penjualanProvider);
      final item = state.items[index];

      if (_isOfflineFirstMode) {
        final localRes = await LocalCartRepository.removeItem(
          storeId: state.storeID,
          rowId: item.id,
        );
        if (localRes.success && localRes.snapshot != null) {
          _applyLocalSnapshot(localRes.snapshot!);
          if (!localRes.voucherValid && localRes.voucherReason.isNotEmpty) {
            await _showWarningAlert(
              localRes.voucherReason,
              title: 'Voucher Dilepas',
            );
          }
          if (localRes.kemasanReset) {
            await _showKemasanResetWarning();
          }
        }
        return;
      }

      final delRes = await CartService.deleteItem(
        itemId: item.id,
        number: state.number,
        deviceToken: _deviceToken,
        voucher: _activeVoucher,
        memberId: state.memberID ?? 0,
        organisasiId: state.organisasiID,
        storeId: state.storeID,
        salesTipeId: state.salesTipeID,
      );

      // F3-2: Jangan telan gagal hapus item; tampilkan error yang jelas
      if (!PaymentParsing.isSuccessFlag(delRes['success'])) {
        await _showErrorAlert(
          delRes['message']?.toString().isNotEmpty == true
              ? delRes['message'].toString()
              : 'Gagal menghapus item dari keranjang. Periksa koneksi lalu coba lagi.',
          title: 'Gagal Hapus Item',
        );
        return;
      }

      final kemasanWasReset = _consumeKemasanReset(delRes);
      final voucherWarning = await _syncVoucherAfterMutation(delRes, state);
      await _refreshFromApi();
      final finalWarning = voucherWarning ?? _clearVoucherIfNoPaidItems();
      if (finalWarning != null) {
        await _showWarningAlert(finalWarning, title: 'Voucher Dilepas');
      }
      if (kemasanWasReset) {
        await _showKemasanResetWarning();
      }
    });
  }

  Future<void> _updateQty(int index, int qty) async {
    final currentState = ref.read(penjualanProvider);
    final currentItem =
        (index >= 0 && index < currentState.items.length)
            ? currentState.items[index]
            : null;
    final isReturRow = currentItem != null && currentItem.qty < 0;

    if (isReturRow) {
      if (qty >= 0) {
        await _removeItem(index);
        return;
      }
    } else if (qty <= 0) {
      await _removeItem(index);
      return;
    }

    await _runCartMutation(() async {
      final state = ref.read(penjualanProvider);
      if (index < 0 || index >= state.items.length) return;
      final item = state.items[index];

      if (_isOfflineFirstMode) {
        final localRes = await LocalCartRepository.updateQty(
          storeId: state.storeID,
          rowId: item.id,
          qty: qty,
        );
        if (!localRes.success) {
          await _showErrorAlert(
            localRes.message ?? 'Gagal mengubah qty',
            title: 'Gagal Ubah Qty',
          );
          return;
        }
        if (localRes.snapshot != null) {
          _applyLocalSnapshot(localRes.snapshot!);
          if (!localRes.voucherValid && localRes.voucherReason.isNotEmpty) {
            await _showWarningAlert(
              localRes.voucherReason,
              title: 'Voucher Dilepas',
            );
          }
          if (localRes.kemasanReset) {
            await _showKemasanResetWarning();
          }
        }
        return;
      }

      final resMap = await CartService.updateQty(
        itemId: item.id,
        qty: qty.toDouble(),
        number: state.number,
        deviceToken: _deviceToken,
        voucher: _activeVoucher,
        memberId: state.memberID ?? 0,
        organisasiId: state.organisasiID,
        storeId: state.storeID,
        salesTipeId: state.salesTipeID,
        returSource: state.returSource,
      );

      if (resMap['success'] != true) {
        await _showErrorAlert(
          resMap['message']?.toString() ?? 'Gagal mengubah qty',
          title: 'Gagal Ubah Qty',
        );
        return;
      }

      final kemasanWasReset = _consumeKemasanReset(resMap);
      final voucherWarning = await _syncVoucherAfterMutation(resMap, state);
      await _refreshFromApi();
      final finalWarning = voucherWarning ?? _clearVoucherIfNoPaidItems();
      if (finalWarning != null) {
        await _showWarningAlert(finalWarning, title: 'Voucher Dilepas');
      }
      if (kemasanWasReset) {
        await _showKemasanResetWarning();
      }
    });
  }

  Future<void> _updateItemKeterangan(int index, String keterangan) async {
    if (_isCartLockedByUnverifiedCheckout) {
      _showUnverifiedLockReminder();
      return;
    }
    final state = ref.read(penjualanProvider);
    final item = state.items[index];

    if (_isOfflineFirstMode) {
      final localRes = await LocalCartRepository.updateItemNotes(
        storeId: state.storeID,
        rowId: item.id,
        keterangan: keterangan,
      );
      _itemNotesControllers[index]?.dispose();
      _itemNotesControllers.remove(index);
      if (localRes.snapshot != null) {
        _applyLocalSnapshot(localRes.snapshot!);
      }
      return;
    }

    await CartService.updateItemNotes(
      itemId: item.id,
      number: state.number,
      deviceToken: _deviceToken,
      keterangan: keterangan,
    );

    // Dispose controller lama agar re-init dengan teks terbaru setelah refresh
    _itemNotesControllers[index]?.dispose();
    _itemNotesControllers.remove(index);

    // Refresh state agar keterangan tampil di bawah item
    await _refreshFromApi();
  }

  // ============================================================
  // MEMBER — Add Member Baru (bottom sheet)
  // ============================================================
  void _showAddMemberSheet() {
    if (_isOfflineFirstMode && !ConnectivityService.instance.isOnline) {
      _showWarningAlert(
        'Tambah member baru membutuhkan koneksi internet. Anda tetap bisa mencari member yang sudah tersimpan di cache lokal.',
        title: 'Butuh Koneksi Internet',
      );
      return;
    }
    final state = ref.read(penjualanProvider);
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => AddMemberSheet(
        token: _token,
        organisasiID: state.organisasiID,
        storeID: state.storeID,
        onSuccess: (memberID, display, nama, email) async {
          // Upsert ke SQLite lokal agar langsung muncul di pencarian offline
          final telpPart = display.contains(' - ')
              ? display.split(' - ').last.trim()
              : '';
          unawaited(MasterSyncService.upsertLocalMember(
            organisasiId: state.organisasiID,
            dimBpId: memberID,
            nama: nama,
            telp: telpPart,
            email: email,
          ));

          // Set member ke state + field
          _memberController.text = display;
          ref
              .read(penjualanProvider.notifier)
              .setMember(memberID, nama, memberEmail: email);

          if (_isOfflineFirstMode) {
            await _runCartMutation(() async {
              final localRes = await LocalCartRepository.setMember(
                storeId: state.storeID,
                organisasiId: state.organisasiID,
                salesTipeId: state.salesTipeID,
                memberId: memberID,
                nama: nama,
                telp: telpPart,
                email: email,
              );
              if (localRes.snapshot != null) {
                _applyLocalSnapshot(localRes.snapshot!);
                if (!localRes.voucherValid &&
                    localRes.voucherReason.isNotEmpty) {
                  await _showWarningAlert(
                    localRes.voucherReason,
                    title: 'Voucher Dilepas',
                  );
                }
              }
            });
            _showSuccessToast('Member "$nama" berhasil ditambahkan');
            return;
          }

          // Recalculate diskon dengan member baru (mode online)
          await _runCartMutation(() async {
            final recalcRes = await CartService.recalculate(
              number: state.number,
              storeId: state.storeID,
              organisasiId: state.organisasiID,
              memberId: memberID,
              voucher: _activeVoucher,
              deviceToken: _deviceToken,
              salesTipeId: state.salesTipeID,
            );

            final voucherWarning = _consumeVoucherValidResult(recalcRes);
            await _refreshFromApi();
            if (voucherWarning != null) {
              await _showWarningAlert(voucherWarning, title: 'Voucher Dilepas');
            }
          });

          _showSuccessToast('Member "$nama" berhasil ditambahkan');
        },
      ),
    );
  }

  // ============================================================
  // VOUCHER
  // ============================================================
  void _showVoucherDialog() {
    if (_isCartLockedByUnverifiedCheckout) {
      _showUnverifiedLockReminder();
      return;
    }
    if (_isOfflineFirstMode && !ConnectivityService.instance.isOnline) {
      _showWarningAlert(
        'Penggunaan voucher membutuhkan koneksi internet. Promo otomatis dan diskon grup member tetap aktif secara offline.',
        title: 'Butuh Koneksi Internet',
      );
      return;
    }
    final voucherController = TextEditingController();
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Input Voucher'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_activeVoucher.isNotEmpty)
              Container(
                padding: const EdgeInsets.all(8),
                margin: const EdgeInsets.only(bottom: 12),
                decoration: BoxDecoration(
                  color: Colors.indigo.shade50,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      'Aktif: $_activeVoucher',
                      style: const TextStyle(color: Colors.indigo),
                    ),
                    GestureDetector(
                      onTap: () async {
                        Navigator.pop(context);
                        await _removeVoucher();
                      },
                      child: const Icon(
                        Icons.close,
                        size: 18,
                        color: Colors.red,
                      ),
                    ),
                  ],
                ),
              ),
            TextField(
              controller: voucherController,
              decoration: const InputDecoration(
                labelText: 'Kode Voucher',
                border: OutlineInputBorder(),
              ),
              autofocus: true,
              textInputAction: TextInputAction.done,
              onSubmitted: (val) async {
                final kode = val.trim();
                if (kode.isEmpty) return;
                Navigator.pop(context);
                await _applyVoucher(kode);
              },
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Batal'),
          ),
          ElevatedButton(
            onPressed: () async {
              final kode = voucherController.text.trim();
              if (kode.isEmpty) return;
              Navigator.pop(context);
              await _applyVoucher(kode);
            },
            child: const Text('Apply'),
          ),
        ],
      ),
    );
  }

  Future<void> _applyVoucher(String kode) async {
    await _runCartMutation(() async {
      final state = ref.read(penjualanProvider);

      if (state.items.isEmpty) {
        await _showWarningAlert(
          'Tambahkan produk terlebih dahulu sebelum menggunakan voucher.',
          title: 'Keranjang Kosong',
        );
        return;
      }

      final hasPaidItem = state.items.any((it) => !it.isFree);
      if (!hasPaidItem) {
        await _showWarningAlert(
          'Voucher tidak dapat digunakan karena semua item di keranjang adalah item gratis.',
          title: 'Voucher Tidak Berlaku',
        );
        return;
      }

      if (_isOfflineFirstMode) {
        if (!ConnectivityService.instance.isOnline) {
          await _showWarningAlert(
            'Validasi voucher membutuhkan koneksi internet.',
            title: 'Butuh Koneksi Internet',
          );
          return;
        }
        final snapNow = await LocalCartRepository.recalculateAndGetSnapshot(
          storeId: state.storeID,
        );
        final vRes = await OfflineCheckoutService.validateVoucherForLocalCart(
          code: kode,
          storeId: state.storeID,
          organisasiId: state.organisasiID,
          items: snapNow.items,
          produkIdByRowId: snapNow.produkIdByRowId,
        );
        if (vRes['success'] == true && vRes['valid'] == true && vRes['voucher'] is Map) {
          final vMap = Map<String, dynamic>.from(vRes['voucher'] as Map);
          final appliedKode =
              (vMap['kode'] ?? kode).toString().trim();
          final localRes = await LocalCartRepository.setVoucher(
            storeId: state.storeID,
            organisasiId: state.organisasiID,
            salesTipeId: state.salesTipeID,
            voucherKode: appliedKode,
            voucherMetadata: vMap,
          );
          if (localRes.snapshot != null) {
            _applyLocalSnapshot(localRes.snapshot!);
            if (!localRes.voucherValid) {
              await _showWarningAlert(
                localRes.voucherReason.isNotEmpty
                    ? localRes.voucherReason
                    : 'Voucher tidak dapat diterapkan pada keranjang saat ini.',
                title: 'Voucher Tidak Berlaku',
              );
              return;
            }
          }
          _showSuccessToast('Voucher $appliedKode berhasil diterapkan');
        } else {
          await _showWarningAlert(
            vRes['message']?.toString() ?? 'Voucher tidak valid',
            title: 'Voucher Tidak Berlaku',
          );
        }
        return;
      }

      final res = await CartService.checkVoucher(
        code: kode,
        number: state.number,
        storeId: state.storeID,
        organisasiId: state.organisasiID,
        deviceToken: _deviceToken,
        memberId: state.memberID ?? 0,
      );

      if (res['success'] == true && res['voucher_valid'] != false) {
        // Proteksi celah item gratis pada endpoint cekVoucher lama yang belum
        // mengecualikan is_free = 1 dari perhitungan minimal_belanja.
        if (state.items.any((it) => it.isFree)) {
          final recalcRes = await CartService.recalculate(
            number: state.number,
            storeId: state.storeID,
            organisasiId: state.organisasiID,
            memberId: state.memberID ?? 0,
            voucher: kode,
            deviceToken: _deviceToken,
            salesTipeId: state.salesTipeID,
          );
          if (recalcRes['voucher_valid'] == false) {
            if (_activeVoucher.isNotEmpty) {
              await CartService.recalculate(
                number: state.number,
                storeId: state.storeID,
                organisasiId: state.organisasiID,
                memberId: state.memberID ?? 0,
                voucher: _activeVoucher,
                deviceToken: _deviceToken,
                salesTipeId: state.salesTipeID,
              );
            }
            await _refreshFromApi();
            await _showWarningAlert(
              'Voucher $kode tidak dapat digunakan karena total belanja (tidak termasuk item gratis) belum memenuhi syarat minimal belanja.',
              title: 'Voucher Tidak Berlaku',
            );
            return;
          }
        }

        final appliedKode = (res['kode']?.toString().trim().isNotEmpty == true)
            ? res['kode'].toString().trim()
            : kode;
        _setState(() => _activeVoucher = appliedKode);
        await _refreshFromApi();
        _showSuccessToast('Voucher $appliedKode berhasil diterapkan');
      } else {
        await _showWarningAlert(
          res['message']?.toString() ?? 'Voucher tidak valid',
          title: 'Voucher Tidak Berlaku',
        );
      }
    });
  }

  Future<void> _removeVoucher() async {
    await _runCartMutation(() async {
      final state = ref.read(penjualanProvider);

      if (_isOfflineFirstMode) {
        final localRes = await LocalCartRepository.setVoucher(
          storeId: state.storeID,
          organisasiId: state.organisasiID,
          salesTipeId: state.salesTipeID,
          voucherKode: '',
        );
        if (localRes.snapshot != null) {
          _applyLocalSnapshot(localRes.snapshot!);
        } else {
          _setState(() => _activeVoucher = '');
        }
        _showInfoToast('Voucher dilepas');
        return;
      }

      // F3-2: Jangan telan gagal lepas voucher; pastikan server berhasil
      // reset & recalculate sebelum mengosongkan _activeVoucher di UI.
      final resetOk = await CartService.resetDiscount(
        number: state.number,
        deviceToken: _deviceToken,
      );
      if (!resetOk) {
        await _showErrorAlert(
          'Gagal melepas voucher di server. Periksa koneksi lalu coba lagi.',
          title: 'Gagal Lepas Voucher',
        );
        return;
      }

      final recalcRes = await CartService.recalculate(
        number: state.number,
        storeId: state.storeID,
        organisasiId: state.organisasiID,
        memberId: state.memberID ?? 0,
        voucher: '',
        deviceToken: _deviceToken,
        salesTipeId: state.salesTipeID,
      );
      if (!PaymentParsing.isSuccessFlag(recalcRes['success'])) {
        await _showErrorAlert(
          recalcRes['message']?.toString().isNotEmpty == true
              ? recalcRes['message'].toString()
              : 'Gagal menghitung ulang diskon setelah melepas voucher.',
          title: 'Gagal Lepas Voucher',
        );
        return;
      }

      _setState(() => _activeVoucher = '');
      await _refreshFromApi();
      _showInfoToast('Voucher dilepas');
    });
  }

  // ============================================================
  // RETUR
  // ============================================================
  void _showReturDialog() {
    if (_isOfflineFirstMode && !ConnectivityService.instance.isOnline) {
      _showWarningAlert(
        'Transaksi retur membutuhkan koneksi internet untuk validasi batas 48 jam dan invoice asal.',
        title: 'Butuh Koneksi Internet',
      );
      return;
    }
    final returController = TextEditingController();
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Retur Penjualan'),
        content: TextField(
          controller: returController,
          decoration: const InputDecoration(
            labelText: 'No. Transaksi Asal',
            border: OutlineInputBorder(),
          ),
          autofocus: true,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Batal'),
          ),
          ElevatedButton(
            onPressed: () async {
              final nomor = returController.text.trim();
              if (nomor.isEmpty) return;
              Navigator.pop(context);
              await _prosesRetur(nomor);
            },
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
            child: const Text('RETUR', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
  }

  /// D2: Dialog persetujuan atasan untuk retur > 48 jam.
  /// Mengembalikan map `{approve_over_48h, approver_username, approver_password, approval_reason}`
  /// bila user mengonfirmasi, atau `null` bila dibatalkan.
  Future<Map<String, dynamic>?> _showReturOver48hApprovalDialog({
    required String returNumber,
    required double hoursElapsed,
    required bool canSelfApprove,
    String? initialError,
  }) async {
    final userCtrl = TextEditingController();
    final passCtrl = TextEditingController();
    final reasonCtrl = TextEditingController();
    String? errText = initialError;

    try {
      return await showDialog<Map<String, dynamic>>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setDlgState) => AlertDialog(
            title: const Row(
              children: [
                Icon(Icons.verified_user_outlined, color: Colors.orange),
                SizedBox(width: 8),
                Expanded(child: Text('Persetujuan Retur > 48 Jam')),
              ],
            ),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Invoice $returNumber sudah melewati batas 48 jam '
                    '(${hoursElapsed.toStringAsFixed(1)} jam).\n'
                    '${canSelfApprove ? "Akun Anda memiliki izin approval. Isi alasan wajib untuk melanjutkan." : "Diperlukan kredensial atasan/supervisor berizin approval beserta alasan wajib."}',
                    style: const TextStyle(fontSize: 13),
                  ),
                  const SizedBox(height: 12),
                  if (!canSelfApprove) ...[
                    TextField(
                      controller: userCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Username Atasan / Supervisor',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: passCtrl,
                      obscureText: true,
                      decoration: const InputDecoration(
                        labelText: 'Password Atasan / Supervisor',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                    const SizedBox(height: 10),
                  ],
                  TextField(
                    controller: reasonCtrl,
                    maxLines: 2,
                    decoration: const InputDecoration(
                      labelText: 'Alasan Pengecualian (wajib, min 5 karakter)',
                      hintText: 'Contoh: Produk cacat / transaksi offline terlambat sync',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                  if (errText != null && errText!.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text(
                      errText!,
                      style: const TextStyle(color: Colors.red, fontSize: 12),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Batal'),
              ),
              ElevatedButton(
                onPressed: () {
                  final reason = reasonCtrl.text.trim();
                  if (reason.length < 5) {
                    setDlgState(() {
                      errText = 'Alasan pengecualian minimal 5 karakter.';
                    });
                    return;
                  }
                  if (!canSelfApprove &&
                      (userCtrl.text.trim().isEmpty || passCtrl.text.isEmpty)) {
                    setDlgState(() {
                      errText = 'Username dan password atasan wajib diisi.';
                    });
                    return;
                  }
                  Navigator.pop(ctx, {
                    'approve_over_48h': canSelfApprove,
                    'approver_username': userCtrl.text.trim(),
                    'approver_password': passCtrl.text,
                    'approval_reason': reason,
                  });
                },
                style: ElevatedButton.styleFrom(backgroundColor: Colors.orange.shade800),
                child: const Text(
                  'Setujui & Lanjutkan',
                  style: TextStyle(color: Colors.white),
                ),
              ),
            ],
          ),
        ),
      );
    } finally {
      userCtrl.dispose();
      passCtrl.dispose();
      reasonCtrl.dispose();
    }
  }

  /// D3: Minta keputusan kasir bila keranjang aktif tidak kosong sebelum memuat retur.
  /// Return: `'replace'` | `'save_pending'` | `'cancel'`.
  Future<String> _confirmOverwriteCartForRetur(String returNumber) async {
    final choice = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: Colors.orange),
            SizedBox(width: 8),
            Expanded(child: Text('Keranjang Aktif Masih Terisi')),
          ],
        ),
        content: Text(
          'Memuat retur invoice $returNumber akan mengganti seluruh item yang ada di keranjang aktif saat ini.\n\n'
          'Apakah Anda ingin menyimpan keranjang ke Pending terlebih dahulu, atau membuangnya dan lanjut retur?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'cancel'),
            child: const Text('Batal'),
          ),
          OutlinedButton(
            onPressed: () => Navigator.pop(ctx, 'save_pending'),
            child: const Text('Simpan Pending Dulu'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, 'replace'),
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
            child: const Text(
              'Buang & Lanjut Retur',
              style: TextStyle(color: Colors.white),
            ),
          ),
        ],
      ),
    );
    return choice ?? 'cancel';
  }

  /// D1: Sheet pemilihan item & qty retur parsial (0..qty_remaining) beserta
  /// estimasi refund real-time sebelum kasir memuat retur ke keranjang.
  Future<List<Map<String, dynamic>>?> _showReturItemSelectionSheet({
    required String returNumber,
    required List<Map<String, dynamic>> availableItems,
  }) async {
    // Default pilih seluruh sisa qty agar retur penuh cukup 1 tap;
    // tersedia tombol Kosongkan & stepper per item untuk retur parsial.
    final selectedQty = <String, int>{};
    for (final it in availableItems) {
      final key = (it['row_key'] ?? '').toString();
      final rem = (it['qty_remaining'] as num?)?.toInt() ?? 0;
      if (key.isNotEmpty && rem > 0) {
        selectedQty[key] = rem;
      }
    }

    return showModalBottomSheet<List<Map<String, dynamic>>>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          double totalRefund = 0;
          int totalChosenQty = 0;
          for (final it in availableItems) {
            final key = (it['row_key'] ?? '').toString();
            final qty = selectedQty[key] ?? 0;
            final unitRefund = (it['unit_refund'] as num?)?.toDouble() ?? 0.0;
            final isFree = ((it['is_free'] as num?)?.toInt() ?? 0) == 1;
            totalChosenQty += qty;
            if (!isFree) {
              totalRefund += unitRefund * qty;
            }
          }

          return SafeArea(
            child: SizedBox(
              height: MediaQuery.of(ctx).size.height * 0.72,
              child: Column(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 14,
                    ),
                    decoration: const BoxDecoration(
                      color: Color(0xFF1D273B),
                      borderRadius: BorderRadius.vertical(
                        top: Radius.circular(16),
                      ),
                    ),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.assignment_return_outlined,
                          color: Colors.white,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                'Pilih Item & Qty Retur',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 15,
                                ),
                              ),
                              Text(
                                'Invoice asal: $returNumber',
                                style: const TextStyle(
                                  color: Colors.white70,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ),
                        TextButton(
                          onPressed: () {
                            setSheetState(() {
                              for (final it in availableItems) {
                                final key = (it['row_key'] ?? '').toString();
                                final rem =
                                    (it['qty_remaining'] as num?)?.toInt() ?? 0;
                                selectedQty[key] = rem;
                              }
                            });
                          },
                          child: const Text(
                            'Pilih Semua',
                            style: TextStyle(color: Colors.amberAccent),
                          ),
                        ),
                        TextButton(
                          onPressed: () {
                            setSheetState(() {
                              for (final key in selectedQty.keys) {
                                selectedQty[key] = 0;
                              }
                            });
                          },
                          child: const Text(
                            'Reset',
                            style: TextStyle(color: Colors.white70),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: ListView.separated(
                      padding: const EdgeInsets.all(12),
                      itemCount: availableItems.length,
                      separatorBuilder: (_, __) => const Divider(height: 1),
                      itemBuilder: (_, idx) {
                        final it = availableItems[idx];
                        final key = (it['row_key'] ?? '').toString();
                        final nama = (it['nama'] ?? '').toString();
                        final kode = (it['kode'] ?? '').toString();
                        final qtyAsal = (it['qty_asal'] as num?)?.toInt() ?? 0;
                        final qtyRet =
                            (it['qty_returned'] as num?)?.toInt() ?? 0;
                        final qtyRem =
                            (it['qty_remaining'] as num?)?.toInt() ?? 0;
                        final unitRefund =
                            (it['unit_refund'] as num?)?.toDouble() ?? 0.0;
                        final isFree =
                            ((it['is_free'] as num?)?.toInt() ?? 0) == 1;
                        final chosen = selectedQty[key] ?? 0;

                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      nama,
                                      style: const TextStyle(
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      '$kode · ${isFree ? "GRATIS" : "Refund/unit: Rp ${CurrencyFormat.format(unitRefund)}"}',
                                      style: const TextStyle(
                                        fontSize: 12,
                                        color: Colors.grey,
                                      ),
                                    ),
                                    Text(
                                      qtyRet > 0
                                          ? 'Asal: $qtyAsal · Sudah diretur: $qtyRet · Sisa: $qtyRem'
                                          : 'Qty asal: $qtyAsal · Sisa dapat diretur: $qtyRem',
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        color: qtyRem > 0
                                            ? Colors.blueGrey
                                            : Colors.red,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  IconButton(
                                    icon: const Icon(
                                      Icons.remove_circle_outline,
                                    ),
                                    onPressed: chosen > 0
                                        ? () => setSheetState(
                                            () => selectedQty[key] = chosen - 1,
                                          )
                                        : null,
                                  ),
                                  SizedBox(
                                    width: 32,
                                    child: Text(
                                      '$chosen',
                                      textAlign: TextAlign.center,
                                      style: TextStyle(
                                        fontWeight: FontWeight.bold,
                                        fontSize: 15,
                                        color: chosen > 0
                                            ? Colors.red.shade700
                                            : Colors.grey,
                                      ),
                                    ),
                                  ),
                                  IconButton(
                                    icon: const Icon(Icons.add_circle_outline),
                                    onPressed: chosen < qtyRem
                                        ? () => setSheetState(
                                            () => selectedQty[key] = chosen + 1,
                                          )
                                        : null,
                                  ),
                                ],
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: Colors.grey.shade100,
                      border: Border(
                        top: BorderSide(color: Colors.grey.shade300),
                      ),
                    ),
                    child: Column(
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              'Total Qty Diretur: $totalChosenQty',
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            Text(
                              'Estimasi Refund: Rp ${CurrencyFormat.format(totalRefund)}',
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 15,
                                color: Colors.red.shade700,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(
                              child: OutlinedButton(
                                onPressed: () => Navigator.pop(ctx),
                                child: const Text('Batal'),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              flex: 2,
                              child: ElevatedButton(
                                onPressed: totalChosenQty > 0
                                    ? () {
                                        final chosenList =
                                            <Map<String, dynamic>>[];
                                        for (final it in availableItems) {
                                          final key =
                                              (it['row_key'] ?? '').toString();
                                          final qty = selectedQty[key] ?? 0;
                                          if (qty > 0) {
                                            chosenList.add({
                                              'row_key': key,
                                              'dim_produk_id':
                                                  it['dim_produk_id'],
                                              'qty': qty,
                                              'packages_notes':
                                                  it['packages_notes'] ?? '',
                                              'is_free': it['is_free'] ?? 0,
                                            });
                                          }
                                        }
                                        Navigator.pop(ctx, chosenList);
                                      }
                                    : null,
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: Colors.red.shade700,
                                ),
                                child: const Text(
                                  'Muat ke Keranjang Retur',
                                  style: TextStyle(color: Colors.white),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  // NOTE: cekRetur sengaja di luar _runCartMutation — itu cuma validasi
  // read-only, belum menyentuh temp_invoice, jadi kasir masih bebas
  // ngetik ulang nomor retur tanpa kena lock. Lock baru mulai begitu
  // loadRetur beneran menulis item retur ke temp_invoice — sama seperti
  // insert produk/ganti channel/voucher — supaya Pending/Bayar tidak
  // bisa dipencet sebelum item retur selesai masuk ke cart.
  Future<void> _prosesRetur(String returNumber) async {
    final state = ref.read(penjualanProvider);

    bool approveOver48h = false;
    String approverUsername = '';
    String approverPassword = '';
    String approvalReason = '';

    var cekRes = await CartService.checkReturn(
      nomorInvoice: returNumber,
      storeId: state.storeID,
      organisasiId: state.organisasiID,
    );

    // D2: Jika melewati 48 jam dan server meminta approval atasan, buka jalur approval
    while (cekRes['success'] != true &&
        cekRes['requires_approval'] == true &&
        mounted) {
      final hours = (cekRes['hours_elapsed'] as num?)?.toDouble() ?? 48.0;
      final canSelf = cekRes['can_self_approve'] == true;
      final appr = await _showReturOver48hApprovalDialog(
        returNumber: returNumber,
        hoursElapsed: hours,
        canSelfApprove: canSelf,
        initialError: (approverUsername.isNotEmpty || approvalReason.isNotEmpty)
            ? cekRes['message']?.toString()
            : null,
      );
      if (appr == null) return; // kasir membatalkan approval

      approveOver48h = appr['approve_over_48h'] == true;
      approverUsername = (appr['approver_username'] ?? '').toString();
      approverPassword = (appr['approver_password'] ?? '').toString();
      approvalReason = (appr['approval_reason'] ?? '').toString();

      cekRes = await CartService.checkReturn(
        nomorInvoice: returNumber,
        storeId: state.storeID,
        organisasiId: state.organisasiID,
        approveOver48h: approveOver48h,
        approverUsername: approverUsername,
        approverPassword: approverPassword,
        approvalReason: approvalReason,
      );
    }

    if (cekRes['success'] != true) {
      await _showErrorAlert(
        cekRes['message']?.toString() ?? 'Gagal cek retur',
        title: 'Retur Tidak Valid',
      );
      return;
    }

    if (!mounted) return;

    // D3: Bila keranjang aktif tidak kosong, minta konfirmasi kasir sebelum menimpa cart
    final latestBeforeLoad = ref.read(penjualanProvider);
    if (latestBeforeLoad.items.isNotEmpty) {
      final decision = await _confirmOverwriteCartForRetur(returNumber);
      if (decision == 'cancel') return;
      if (decision == 'save_pending') {
        _showPendingDialog();
        return;
      }
    }

    // D1: Pilih item & qty retur parsial bila server mengembalikan daftar item
    List<Map<String, dynamic>>? selectedReturItems;
    final rawItems = cekRes['items'];
    if (rawItems is List && rawItems.isNotEmpty) {
      final parsedItems = rawItems
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .where((it) => ((it['qty_remaining'] as num?)?.toInt() ?? 0) > 0)
          .toList();
      if (parsedItems.isNotEmpty && mounted) {
        selectedReturItems = await _showReturItemSelectionSheet(
          returNumber: returNumber,
          availableItems: parsedItems,
        );
        if (selectedReturItems == null || selectedReturItems.isEmpty) {
          return; // dibatalkan kasir; keranjang aktif tidak disentuh
        }
      }
    }

    await _runCartMutation(() async {
      final loadRes = await CartService.loadReturn(
        nomorInvoice: returNumber,
        number: state.number,
        storeId: state.storeID,
        organisasiId: state.organisasiID,
        deviceToken: _deviceToken,
        salesTipeId: state.salesTipeID,
        returItems: selectedReturItems,
        approveOver48h: approveOver48h,
        approverUsername: approverUsername,
        approverPassword: approverPassword,
        approvalReason: approvalReason,
      );

      if (loadRes['success'] == true) {
        final notifier = ref.read(penjualanProvider.notifier);
        notifier.setReturSource(returNumber);
        notifier.setRedeemPoints(0);

        // Simpan informasi approval > 48 jam agar ikut dikirim saat prosesBayar
        _returApproveOver48h = approveOver48h;
        _returApproverUsername = approverUsername;
        _returApproverPassword = approverPassword;
        _returApprovalReason = approvalReason;

        // Auto-set member invoice asal bila ada agar reversal loyalty konsisten;
        // jika invoice asal tidak punya member, bersihkan member sebelumnya.
        final rawMember = loadRes['member'];
        if (rawMember is Map) {
          final mId = int.tryParse(rawMember['id']?.toString() ?? '') ?? 0;
          if (mId > 0) {
            final mNama = (rawMember['nama'] ?? '').toString().trim();
            final mLabel = (rawMember['label'] ?? '').toString().trim();
            final mEmail = (rawMember['email'] ?? '').toString().trim();
            _memberController.text = mLabel.isNotEmpty ? mLabel : mNama;
            notifier.setMember(
              mId,
              mNama.isNotEmpty ? mNama : mLabel,
              memberEmail: mEmail,
            );
          } else {
            _memberController.clear();
            notifier.setMember(null, '');
          }
        } else {
          _memberController.clear();
          notifier.setMember(null, '');
        }

        if (_activeVoucher.isNotEmpty || _ongkir > 0) {
          _setState(() {
            _activeVoucher = '';
            _ongkir = 0;
          });
        }
        _clearKemasanState(); // mode retur: tidak ada override box
        await _refreshFromApi();

        // Beri info bila transaksi asal punya mutasi poin
        final estRefund = (loadRes['estimated_refund'] as num?)?.toDouble();
        String returMsg = 'Mode retur aktif — $returNumber';
        if (estRefund != null && estRefund > 0) {
          returMsg += ' · Refund Rp ${CurrencyFormat.format(estRefund)}';
        }
        final rawLoyaltyOrig = loadRes['loyalty_orig'];
        if (rawLoyaltyOrig is Map) {
          final origEarn =
              (rawLoyaltyOrig['point_earned'] as num?)?.toInt() ?? 0;
          final origRedeem =
              (rawLoyaltyOrig['point_redeemed'] as num?)?.toInt() ?? 0;
          if (origEarn > 0 || origRedeem > 0) {
            final parts = <String>[];
            if (origEarn > 0) {
              parts.add('tarik earn proporsional');
            }
            if (origRedeem > 0) {
              parts.add('kembalikan redeem proporsional');
            }
            returMsg += ' (${parts.join(', ')} saat bayar)';
          }
        }

        _showInfoToast(
          returMsg,
          backgroundColor: Colors.orange.shade800,
          icon: Icons.assignment_return_outlined,
          duration: const Duration(seconds: 4),
        );
      } else {
        await _showErrorAlert(
          loadRes['message']?.toString() ?? 'Gagal load item retur',
          title: 'Gagal Memuat Retur',
        );
      }
    });
  }

  // ============================================================
  // FREE / GIFT ITEM — mis. barang mendekati ED dikasih gratis ke
  // customer. Dikunci qty 1, dan hanya boleh 1 item gratis per cart.
  // ============================================================
  static const List<String> _freeReasonOptions = [
    'Mendekati ED',
    'Rusak/Cacat Kemasan',
    'Komplain / Ganti Rugi',
    'Sample / Promosi',
    'Lainnya',
  ];

  void _showFreeItemSheet(int index) {
    final state = ref.read(penjualanProvider);
    final item = state.items[index];

    if (item.isFree) {
      showDialog(
        context: context,
        builder: (_) => AlertDialog(
          title: const Text('Batalkan Status Gratis?'),
          content: Text('${item.nama} akan dikembalikan ke harga normal.'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Batal'),
            ),
            ElevatedButton(
              onPressed: () async {
                Navigator.pop(context);
                await _setItemFree(index, isFree: false, reason: '');
              },
              style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
              child: const Text(
                'Ya, Batalkan',
                style: TextStyle(color: Colors.white),
              ),
            ),
          ],
        ),
      );
      return;
    }

    // Guard lokal — jangan buka sheet kalau cart sudah punya gift lain
    if (state.items.any((it) => it.isFree)) {
      _showWarningAlert(
        'Sudah ada item gratis di keranjang ini. Batalkan dulu item gratis sebelumnya jika ingin mengganti.',
        title: 'Item Gratis Sudah Ada',
      );
      return;
    }

    if (item.qty != 1) {
      _showWarningAlert(
        'Item gratis harus qty 1. Kurangi qty menjadi 1 dulu, atau gunakan tombol + Tambah Item.',
        title: 'Qty Harus 1',
      );
      return;
    }

    String? selectedReason;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (_) => StatefulBuilder(
        builder: (ctx, setSheetState) => Padding(
          padding: EdgeInsets.only(
            left: 16,
            right: 16,
            top: 16,
            bottom: MediaQuery.of(ctx).viewInsets.bottom + 16,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.card_giftcard, color: Colors.green),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Jadikan Gratis — ${item.nama}',
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              const Text('Alasan (wajib diisi)'),
              ..._freeReasonOptions.map(
                (r) => RadioListTile<String>(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(r),
                  value: r,
                  groupValue: selectedReason,
                  onChanged: (val) => setSheetState(() => selectedReason = val),
                ),
              ),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: selectedReason == null
                      ? null
                      : () async {
                          Navigator.pop(ctx);
                          await _setItemFree(
                            index,
                            isFree: true,
                            reason: selectedReason!,
                          );
                        },
                  style:
                      ElevatedButton.styleFrom(backgroundColor: Colors.green),
                  child: const Text(
                    'Jadikan Gratis',
                    style: TextStyle(color: Colors.white),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _setItemFree(
    int index, {
    required bool isFree,
    required String reason,
  }) async {
    await _runCartMutation(() async {
      final state = ref.read(penjualanProvider);
      final item = state.items[index];

      if (_isOfflineFirstMode) {
        final localRes = await LocalCartRepository.setItemFree(
          storeId: state.storeID,
          rowId: item.id,
          isFree: isFree,
          freeReason: reason,
        );
        if (localRes.success && localRes.snapshot != null) {
          _applyLocalSnapshot(localRes.snapshot!);
          if (!localRes.voucherValid && localRes.voucherReason.isNotEmpty) {
            await _showWarningAlert(
              localRes.voucherReason,
              title: 'Voucher Dilepas',
            );
          }
        } else {
          await _showErrorAlert(
            localRes.message ?? 'Gagal mengubah status gratis',
            title: 'Gagal Ubah Status Gratis',
          );
        }
        return;
      }

      final resMap = await CartService.setItemFree(
        itemId: item.id,
        number: state.number,
        deviceToken: _deviceToken,
        isFree: isFree,
        reason: reason,
        storeId: state.storeID,
        organisasiId: state.organisasiID,
        memberId: state.memberID ?? 0,
        voucher: _activeVoucher,
      );

      if (resMap['success'] == true) {
        // Endpoint setItemFree di backend tidak memanggil applyDiskon — paksa
        // recalculate agar diskon voucher/promo/member ikut dievaluasi ulang
        // berdasarkan item berbayar (is_free = 0) yang tersisa.
        final voucherWarning = await _syncVoucherAfterMutation(
          resMap,
          state,
          forceRecalculate: !resMap.containsKey('voucher_valid'),
        );
        await _refreshFromApi();
        final finalWarning = voucherWarning ?? _clearVoucherIfNoPaidItems();
        if (finalWarning != null) {
          await _showWarningAlert(finalWarning, title: 'Voucher Dilepas');
        }
      } else {
        await _showErrorAlert(
          resMap['message']?.toString() ?? 'Gagal mengubah status gratis',
          title: 'Gagal Ubah Status Gratis',
        );
      }
    });
  }

  // ============================================================
  // "+ TAMBAH ITEM" — popup insert baris baru, TIDAK PERNAH MERGE
  // dengan baris produk yang sudah ada (dipakai a.l. untuk menambah
  // produk yang sama sebagai baris gift terpisah dari baris normal).
  //
  // Search produk di sheet ini sekarang sama seperti field SKU di
  // header: ketik kode ATAU nama (backend action `searchProduk` sudah
  // pakai `kode LIKE ? OR nama LIKE ?`), lalu:
  //   - 1 hasil  -> langsung terpilih otomatis
  //   - >1 hasil -> muncul suggestion list di dalam sheet, tap salah
  //     satu untuk memilih
  // Kalau kasir langsung scan barcode + submit tanpa pernah lihat
  // suggestion (kode persis 1 match), tetap jalan seperti biasa —
  // tidak ada langkah tambahan yang mengganggu alur scanner.
  // ============================================================
  void _showAddItemSheet() {
    final searchController = TextEditingController();
    final qtyController = TextEditingController(text: '1');
    bool isGift = false;
    String? giftReason;

    // Produk yang sudah pasti terpilih (siap di-submit).
    String? selectedKode;
    String? selectedNama;
    // Eligibility gift produk yang dipilih (dim_produk.is_gift) — menentukan
    // apakah switch "Jadikan Gratis/Gift" ditampilkan sama sekali.
    bool selectedIsGiftEligible = false;

    // Hasil pencarian yang belum dipilih (ditampilkan sebagai suggestion).
    List<Map<String, dynamic>> searchResults = [];
    bool isSearching = false;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (_) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          Future<void> runSearch(String term) async {
            if (term.isEmpty) return;
            setSheetState(() {
              isSearching = true;
              searchResults = [];
            });

            try {
              final state = ref.read(penjualanProvider);
              final data = _isOfflineFirstMode
                  ? await LocalCartRepository.searchProducts(
                      storeId: state.storeID,
                      salesTipeId: state.salesTipeID,
                      term: term,
                    )
                  : await ProductService.searchProducts(
                      term: term,
                      organisasiId: state.organisasiID,
                      salesTipeId: state.salesTipeID,
                      storeId: state.storeID,
                    );

              if (data.isEmpty) {
                setSheetState(() => isSearching = false);
                if (ctx.mounted) {
                  await showPosAlert(
                    ctx,
                    title: 'Produk Tidak Ditemukan',
                    message: 'Produk "$term" tidak ditemukan.',
                    type: PosAlertType.warning,
                  );
                }
                return;
              }

              if (data.length == 1) {
                // Match tunggal — langsung terpilih, tidak perlu tap lagi.
                final p = data.first;
                final isGiftEligible =
                    p['is_gift'] == true || p['is_gift'] == 1;
                setSheetState(() {
                  selectedKode = p['kode']?.toString();
                  selectedNama = p['nama']?.toString();
                  selectedIsGiftEligible = isGiftEligible;
                  searchController.text = '${p['nama']} (${p['kode']})';
                  searchResults = [];
                  isSearching = false;
                  // Reset pilihan gift kalau produk yang baru terpilih
                  // ternyata tidak eligible.
                  if (!isGiftEligible) {
                    isGift = false;
                    giftReason = null;
                  }
                });
              } else {
                setSheetState(() {
                  searchResults = data;
                  isSearching = false;
                });
              }
            } catch (_) {
              setSheetState(() => isSearching = false);
              if (ctx.mounted) {
                await showPosAlert(
                  ctx,
                  title: 'Gagal Mencari Produk',
                  message: 'Gagal mencari produk, silakan coba lagi.',
                  type: PosAlertType.error,
                );
              }
            }
          }

          void selectProduk(Map<String, dynamic> p) {
            final isGiftEligible = p['is_gift'] == true || p['is_gift'] == 1;
            setSheetState(() {
              selectedKode = p['kode']?.toString();
              selectedNama = p['nama']?.toString();
              selectedIsGiftEligible = isGiftEligible;
              searchController.text = '${p['nama']} (${p['kode']})';
              searchResults = [];
              // Reset pilihan gift kalau produk yang baru terpilih
              // ternyata tidak eligible.
              if (!isGiftEligible) {
                isGift = false;
                giftReason = null;
              }
            });
          }

          return Padding(
            padding: EdgeInsets.only(
              left: 16,
              right: 16,
              top: 16,
              bottom: MediaQuery.of(ctx).viewInsets.bottom + 16,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Tambah Item',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: searchController,
                  decoration: InputDecoration(
                    labelText: 'Kode / Nama Produk',
                    border: const OutlineInputBorder(),
                    suffixIcon: isSearching
                        ? const Padding(
                            padding: EdgeInsets.all(12),
                            child: SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                          )
                        : IconButton(
                            icon: const Icon(Icons.search),
                            onPressed: () =>
                                runSearch(searchController.text.trim()),
                          ),
                  ),
                  autofocus: true,
                  onChanged: (_) {
                    // Teks diubah manual lagi setelah sempat terpilih —
                    // batalkan pilihan lama supaya tidak submit produk
                    // yang salah kalau kasir lupa search ulang.
                    if (selectedKode != null) {
                      setSheetState(() {
                        selectedKode = null;
                        selectedNama = null;
                        selectedIsGiftEligible = false;
                        isGift = false;
                        giftReason = null;
                      });
                    }
                  },
                  onSubmitted: runSearch,
                ),
                if (searchResults.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 220),
                    child: Card(
                      margin: EdgeInsets.zero,
                      child: ListView.separated(
                        shrinkWrap: true,
                        itemCount: searchResults.length,
                        separatorBuilder: (_, __) => const Divider(height: 1),
                        itemBuilder: (_, i) {
                          final p = searchResults[i];
                          return ListTile(
                            dense: true,
                            title: Text(p['nama']?.toString() ?? ''),
                            subtitle: Text(p['kode']?.toString() ?? ''),
                            trailing: Text(
                              'Rp ${CurrencyFormat.format(p['hpj'])}',
                            ),
                            onTap: () => selectProduk(p),
                          );
                        },
                      ),
                    ),
                  ),
                ],
                if (selectedKode != null) ...[
                  const SizedBox(height: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.green.shade50,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: Colors.green.shade200),
                    ),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.check_circle,
                          size: 16,
                          color: Colors.green,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            'Terpilih: $selectedNama',
                            style: const TextStyle(fontSize: 13),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                Row(
                  children: [
                    const Text('Qty'),
                    const SizedBox(width: 12),
                    SizedBox(
                      width: 80,
                      child: TextField(
                        controller: qtyController,
                        enabled: !isGift, // qty dikunci 1 kalau gift
                        keyboardType: TextInputType.number,
                        textAlign: TextAlign.center,
                        decoration: const InputDecoration(
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ),
                  ],
                ),
                // Switch gift hanya muncul untuk produk yang ditandai
                // eligible (is_gift = 1 di dim_produk) — bukan tiap produk.
                if (selectedIsGiftEligible) ...[
                  const SizedBox(height: 8),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Jadikan Gratis / Gift'),
                    value: isGift,
                    onChanged: (val) {
                      setSheetState(() {
                        isGift = val;
                        if (val) qtyController.text = '1';
                      });
                    },
                  ),
                ],
                if (isGift) ...[
                  const SizedBox(height: 4),
                  const Text('Alasan (wajib diisi)'),
                  ..._freeReasonOptions.map(
                    (r) => RadioListTile<String>(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text(r),
                      value: r,
                      groupValue: giftReason,
                      onChanged: (val) => setSheetState(() => giftReason = val),
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(
                    onPressed: (isGift && giftReason == null)
                        ? null
                        : () async {
                            // Kalau sudah ada hasil terpilih dari suggestion,
                            // pakai kode itu. Kalau belum (mis. kasir scan
                            // barcode lalu langsung tekan "Tambah" tanpa
                            // pernah lihat suggestion), kirim teks apa
                            // adanya — backend tetap exact-match by kode,
                            // jadi alur scanner lama tidak berubah.
                            final sku =
                                selectedKode ?? searchController.text.trim();
                            final qty =
                                int.tryParse(qtyController.text.trim()) ?? 1;
                            if (sku.isEmpty) return;
                            Navigator.pop(ctx);
                            await _insertItemNewRow(
                              sku,
                              qty,
                              isFree: isGift,
                              reason: giftReason ?? '',
                            );
                          },
                    child: const Text('Tambah'),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Future<void> _insertItemNewRow(
    String sku,
    int qty, {
    required bool isFree,
    required String reason,
  }) async {
    await _runCartMutation(() async {
      final state = ref.read(penjualanProvider);

      if (_isOfflineFirstMode) {
        final localRes = await LocalCartRepository.addItemNewRow(
          storeId: state.storeID,
          organisasiId: state.organisasiID,
          sku: sku,
          salesTipeId: state.salesTipeID,
          qty: qty,
          isFree: isFree,
          freeReason: reason,
        );
        if (localRes.success && localRes.snapshot != null) {
          _applyLocalSnapshot(localRes.snapshot!);
          if (!localRes.voucherValid && localRes.voucherReason.isNotEmpty) {
            await _showWarningAlert(
              localRes.voucherReason,
              title: 'Voucher Dilepas',
            );
          }
          if (localRes.kemasanReset) {
            await _showKemasanResetWarning();
          }
        } else {
          await _showErrorAlert(
            localRes.message ?? 'Gagal menambah item',
            title: 'Gagal Tambah Item',
          );
        }
        return;
      }

      final res = await CartService.insertItemNewRow(
        number: state.number,
        sku: sku,
        organisasiId: state.organisasiID,
        storeId: state.storeID,
        deviceToken: _deviceToken,
        salesTipeId: state.salesTipeID,
        qty: qty,
        isFree: isFree,
        reason: reason,
        memberId: state.memberID ?? 0,
        voucher: _activeVoucher,
      );

      if (res['success'] == true) {
        final kemasanWasReset = _consumeKemasanReset(res);
        final voucherWarning = await _syncVoucherAfterMutation(res, state);
        await _refreshFromApi();
        final finalWarning = voucherWarning ?? _clearVoucherIfNoPaidItems();
        if (finalWarning != null) {
          await _showWarningAlert(finalWarning, title: 'Voucher Dilepas');
        }
        if (kemasanWasReset) {
          await _showKemasanResetWarning();
        }
      } else {
        await _showErrorAlert(
          res['message']?.toString() ?? 'Gagal menambah item',
          title: 'Gagal Tambah Item',
        );
      }
    });
  }

  // ============================================================
  // PROSES BAYAR
  // ============================================================
}
