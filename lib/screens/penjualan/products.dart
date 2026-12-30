// AUTO-SPLIT FROM penjualan_screen.dart — bagian: Search/insert produk, package, voucher check internal, refresh, image grid loader, product picker.
// Berisi method/widget yang dipindah ke extension agar file utama lebih ringkas.
// Behavior identik dengan versi monolitik sebelumnya.
//
// `productImageCacheManager` di-import lewat penjualan_screen.dart dari
// `lib/utils/product_image_cache.dart` agar dapat dipakai bersama MasterSyncService.
part of 'penjualan_screen.dart';

extension PenjualanProductsX on _PenjualanScreenState {
  Future<void> _searchProduk(String sku) async {
    if (_isCartLockedByUnverifiedCheckout) {
      _showUnverifiedLockReminder();
      return;
    }
    if (sku.isEmpty) return;
    final state = ref.read(penjualanProvider);

    final data = _isOfflineFirstMode
        ? await LocalCartRepository.searchProducts(
            storeId: state.storeID,
            salesTipeId: state.salesTipeID,
            term: sku,
          )
        : await ProductService.searchProducts(
            term: sku,
            organisasiId: state.organisasiID,
            salesTipeId: state.salesTipeID,
            storeId: state.storeID,
          );

    if (data.isEmpty) {
      await _showWarningAlert(
        'Produk "$sku" tidak ditemukan.',
        title: 'Produk Tidak Ditemukan',
      );
      return;
    }

    if (data.length == 1) {
      await _insertProduk(data.first['kode'] as String);
    } else {
      _showProductPicker(data);
    }
    _skuController.clear();
  }

  // ============================================================
  // INSERT PRODUK — wrap: cek package dulu
  // ============================================================
  Future<void> _insertProduk(String sku) async {
    if (_isCartLockedByUnverifiedCheckout) {
      _showUnverifiedLockReminder();
      return;
    }
    if (_isCartSyncing) {
      _showInfoToast(
        'Tunggu proses sebelumnya selesai...',
        backgroundColor: Colors.orange.shade800,
        icon: Icons.hourglass_top_rounded,
        duration: const Duration(seconds: 1),
      );
      return;
    }
    if (_processingKodes.contains(sku)) return;
    if (mounted) _setState(() => _processingKodes.add(sku));

    try {
      final state = ref.read(penjualanProvider);
      final cekData = _isOfflineFirstMode
          ? await LocalCartRepository.checkPackage(
              storeId: state.storeID,
              salesTipeId: state.salesTipeID,
              sku: sku,
            )
          : await ProductService.checkPackage(
              sku: sku,
              organisasiId: state.organisasiID,
              salesTipeId: state.salesTipeID,
              storeId: state.storeID,
            );

      final isPackage =
          cekData['is_package'] == true || cekData['is_package'] == 1;

      if (isPackage) {
        if (!mounted) return;
        // F3-2: Tahan guard _processingKodes selama PackageDialog terbuka dan
        // tunggu hasil insert selesai agar scan beruntun tidak membuka dialog dobel
        // atau menghilangkan insert package diam-diam.
        Map<String, dynamic>? confirmedPackage;
        final pkgResult = await showDialog<Map<String, dynamic>>(
          context: context,
          barrierDismissible: false,
          builder: (dlgCtx) => PackageDialog(
            sku: sku,
            packageData: cekData,
            onConfirm: (isianDipilih, addonDipilih, addonTotal, keterangan) {
              confirmedPackage = {
                'isian': isianDipilih,
                'addon': addonDipilih,
                'addonTotal': addonTotal,
                'keterangan': keterangan,
              };
            },
          ),
        );
        final confirmed = pkgResult ?? confirmedPackage;
        if (confirmed != null) {
          await _doInsertPackage(
            sku: sku,
            isianDipilih: List<Map<String, dynamic>>.from(
              confirmed['isian'] as List? ?? const [],
            ),
            addonDipilih: List<Map<String, dynamic>>.from(
              confirmed['addon'] as List? ?? const [],
            ),
            addonTotal: PaymentParsing.parseAmount(confirmed['addonTotal']),
            keterangan: (confirmed['keterangan'] ?? '').toString(),
          );
        }
      } else {
        await _doInsertProduk(sku);
      }
    } finally {
      if (mounted) _setState(() => _processingKodes.remove(sku));
    }
  }

  /// Insert produk biasa ke temp_invoice
  Future<void> _doInsertProduk(String sku) async {
    await _runCartMutation(() async {
      final state = ref.read(penjualanProvider);

      if (_isOfflineFirstMode) {
        final localRes = await LocalCartRepository.addItem(
          storeId: state.storeID,
          organisasiId: state.organisasiID,
          sku: sku,
          salesTipeId: state.salesTipeID,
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
          _focusSku();
        } else {
          await _showErrorAlert(
            localRes.message ?? 'Gagal menambahkan produk',
            title: 'Gagal Tambah Produk',
          );
        }
        _skuController.clear();
        return;
      }

      final res = await CartService.addItem(
        number: state.number,
        sku: sku,
        organisasiId: state.organisasiID,
        storeId: state.storeID,
        memberId: state.memberID ?? 0,
        voucher: _activeVoucher,
        deviceToken: _deviceToken,
        salesTipeId: state.salesTipeID,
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
        _focusSku();
      } else {
        await _showErrorAlert(
          res['message']?.toString() ?? 'Gagal menambahkan produk',
          title: 'Gagal Tambah Produk',
        );
      }
      _skuController.clear();
    });
  }

  /// Insert produk package ke temp_invoice
  Future<void> _doInsertPackage({
    required String sku,
    required List<Map<String, dynamic>> isianDipilih,
    required List<Map<String, dynamic>> addonDipilih,
    required double addonTotal,
    String keterangan = '',
  }) async {
    await _runCartMutation(() async {
      final state = ref.read(penjualanProvider);

      if (_isOfflineFirstMode) {
        final localRes = await LocalCartRepository.addPackage(
          storeId: state.storeID,
          organisasiId: state.organisasiID,
          sku: sku,
          salesTipeId: state.salesTipeID,
          isianDipilih: isianDipilih,
          addonDipilih: addonDipilih,
          keterangan: keterangan,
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
          _focusSku();
        } else {
          await _showErrorAlert(
            localRes.message ?? 'Gagal menambahkan produk package',
            title: 'Gagal Tambah Package',
          );
        }
        return;
      }

      final res = await CartService.addPackage(
        number: state.number,
        sku: sku,
        organisasiId: state.organisasiID,
        storeId: state.storeID,
        memberId: state.memberID ?? 0,
        voucher: _activeVoucher,
        deviceToken: _deviceToken,
        isianDipilih: isianDipilih,
        addonDipilih: addonDipilih,
        addonTotal: addonTotal,
        keterangan: keterangan,
        salesTipeId: state.salesTipeID,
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
        _focusSku();
      } else {
        await _showErrorAlert(
          res['message']?.toString() ?? 'Gagal menambahkan produk package',
          title: 'Gagal Tambah Package',
        );
      }
    });
  }

  // ============================================================
  // EDIT PILIHAN PACKAGE — item yang SUDAH ada di cart
  // ============================================================

  /// Buka ulang PackageDialog untuk item package yang sudah ada di cart,
  /// dengan isian/addon lama sudah tercentang (prefill) sesuai
  /// packages_notes item tersebut.
  Future<void> _editPackageItem(int index) async {
    if (_isCartSyncing) {
      _showInfoToast(
        'Tunggu proses sebelumnya selesai...',
        backgroundColor: Colors.orange.shade800,
        icon: Icons.hourglass_top_rounded,
        duration: const Duration(seconds: 1),
      );
      return;
    }

    final state = ref.read(penjualanProvider);
    final item = state.items[index];
    if (!item.isPackage) return; // guard tambahan, tombol harusnya tak muncul

    Map<String, dynamic> cekData = {};
    try {
      cekData = _isOfflineFirstMode
          ? await LocalCartRepository.checkPackage(
              storeId: state.storeID,
              salesTipeId: state.salesTipeID,
              sku: item.kode,
            )
          : await ProductService.checkPackage(
              sku: item.kode,
              organisasiId: state.organisasiID,
              salesTipeId: state.salesTipeID,
              storeId: state.storeID,
            );
      if (cekData.isEmpty) throw Exception('Response cekPackage tidak valid');
    } catch (e) {
      debugPrint('[_editPackageItem] gagal ambil data package: $e');
      await _showErrorAlert(
        'Gagal memuat data package. Silakan coba lagi.',
        title: 'Gagal Memuat Package',
      );
      return;
    }

    if (cekData['is_package'] != true) {
      // Produk sudah tidak lagi berstatus package di master data
      await _showWarningAlert(
        'Produk ini sudah bukan package lagi.',
        title: 'Perhatian',
      );
      return;
    }

    // Parse pilihan sebelumnya dari packages_notes tersimpan.
    // Format: {"isian":[{"id":..,"nama":..}], "addon":[{"id":..,"nama":..,"harga":..}]}
    Set<int> selectedIsianIds = {};
    Set<int> selectedAddonIds = {};
    final prevKeterangan = item.keterangan ?? '';
    if (item.packagesNotes != null && item.packagesNotes!.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(item.packagesNotes!);
        if (decoded is Map<String, dynamic>) {
          selectedIsianIds = ((decoded['isian'] as List?) ?? [])
              .map((e) => (e is Map ? (e['id'] as num?)?.toInt() ?? 0 : 0))
              .where((id) => id != 0)
              .toSet();
          selectedAddonIds = ((decoded['addon'] as List?) ?? [])
              .map((e) => (e is Map ? (e['id'] as num?)?.toInt() ?? 0 : 0))
              .where((id) => id != 0)
              .toSet();
        }
      } catch (e) {
        debugPrint('[_editPackageItem] gagal parse packages_notes: $e');
      }
    }

    if (!mounted) return;
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => PackageDialog(
        sku: item.kode,
        packageData: cekData,
        initialSelectedIsianIds: selectedIsianIds,
        initialSelectedAddonIds: selectedAddonIds,
        initialKeterangan: prevKeterangan,
        isEditMode: true,
        onConfirm: (isianDipilih, addonDipilih, addonTotal, keterangan) {
          _doEditPackage(
            rowId: item.id,
            sku: item.kode,
            oldPackagesNotes: item.packagesNotes!,
            isianDipilih: isianDipilih,
            addonDipilih: addonDipilih,
            addonTotal: addonTotal,
            keterangan: keterangan,
          );
        },
      ),
    );
  }

  Future<void> _doEditPackage({
    required int rowId,
    required String sku,
    required String oldPackagesNotes,
    required List<Map<String, dynamic>> isianDipilih,
    required List<Map<String, dynamic>> addonDipilih,
    required double addonTotal,
    String keterangan = '',
  }) async {
    await _runCartMutation(() async {
      final state = ref.read(penjualanProvider);

      if (_isOfflineFirstMode) {
        final localRes = await LocalCartRepository.editPackage(
          storeId: state.storeID,
          rowId: rowId,
          salesTipeId: state.salesTipeID,
          isianDipilih: isianDipilih,
          addonDipilih: addonDipilih,
          keterangan: keterangan,
        );
        if (localRes.success && localRes.snapshot != null) {
          _applyLocalSnapshot(localRes.snapshot!);
          if (!localRes.voucherValid && localRes.voucherReason.isNotEmpty) {
            await _showWarningAlert(
              localRes.voucherReason,
              title: 'Voucher Dilepas',
            );
          }
          _showSuccessToast('Pilihan package berhasil diubah');
        } else {
          await _showErrorAlert(
            localRes.message ?? 'Gagal mengubah package',
            title: 'Gagal Ubah Package',
          );
        }
        return;
      }

      final res = await CartService.editPackage(
        itemId: rowId,
        number: state.number,
        sku: sku,
        oldPackagesNotes: oldPackagesNotes,
        organisasiId: state.organisasiID,
        storeId: state.storeID,
        memberId: state.memberID ?? 0,
        voucher: _activeVoucher,
        deviceToken: _deviceToken,
        isianDipilih: isianDipilih,
        addonDipilih: addonDipilih,
        addonTotal: addonTotal,
        keterangan: keterangan,
        salesTipeId: state.salesTipeID,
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
        _showSuccessToast('Pilihan package berhasil diubah');
      } else {
        await _showErrorAlert(
          res['message']?.toString() ?? 'Gagal mengubah package',
          title: 'Gagal Ubah Package',
        );
      }
    });
  }

  // ============================================================
  // CEK & SINKRONISASI VOUCHER AKTIF — auto-lepas jika tidak memenuhi syarat
  // ============================================================

  /// Cek langsung field `voucher_valid` pada response API.
  /// Mengembalikan pesan peringatan jika voucher dilepas, atau null.
  String? _consumeVoucherValidResult(Map<String, dynamic> responseData) {
    if (_activeVoucher.isNotEmpty && responseData['voucher_valid'] == false) {
      final removedKode = _activeVoucher;
      if (mounted) _setState(() => _activeVoucher = '');
      final serverReason =
          (responseData['voucher_reason'] ?? '').toString().trim();
      if (serverReason.isNotEmpty) {
        return 'Voucher $removedKode otomatis dilepas: $serverReason';
      }
      return 'Voucher $removedKode otomatis dilepas karena total belanja tidak memenuhi syarat minimal belanja.';
    }
    return null;
  }

  /// Sinkronisasi voucher setelah mutasi cart (hapus item, ubah qty,
  /// set item gratis, ganti channel, tambah item, edit package).
  ///
  /// - Jika response mutasi sudah mengembalikan `voucher_valid` dan
  ///   [forceRecalculate] == false, langsung baca dari response tersebut.
  /// - Jika belum mengembalikan `voucher_valid` (endpoint backend lama)
  ///   atau [forceRecalculate] == true (mis. setelah setItemFree / ganti
  ///   channel), panggil `recalculate` agar server menghitung ulang diskon
  ///   dan mengembalikan status `voucher_valid` yang akurat.
  Future<String?> _syncVoucherAfterMutation(
    Map<String, dynamic> responseData,
    PenjualanState state, {
    bool forceRecalculate = false,
  }) async {
    final hasVoucher = _activeVoucher.isNotEmpty;
    if (!hasVoucher && !forceRecalculate) return null;

    Map<String, dynamic> checkSource = responseData;
    if (forceRecalculate || !responseData.containsKey('voucher_valid')) {
      checkSource = await CartService.recalculate(
        number: state.number,
        storeId: state.storeID,
        organisasiId: state.organisasiID,
        memberId: state.memberID ?? 0,
        voucher: _activeVoucher,
        deviceToken: _deviceToken,
        salesTipeId: state.salesTipeID,
      );
    }

    return _consumeVoucherValidResult(checkSource);
  }

  /// Safety net setelah `_refreshFromApi()`: `applyDiskon` di server
  /// mengembalikan `voucher_valid: true` saat tidak ada item berbayar
  /// (`is_free = 0`), sehingga jika semua item dihapus atau tersisa hanya
  /// item gratis, voucher aktif tetap dilepas di sisi klien.
  String? _clearVoucherIfNoPaidItems() {
    if (_activeVoucher.isEmpty) return null;
    final items = ref.read(penjualanProvider).items;
    if (items.any((it) => !it.isFree)) return null;

    final removedKode = _activeVoucher;
    if (mounted) _setState(() => _activeVoucher = '');
    return items.isEmpty
        ? 'Voucher $removedKode otomatis dilepas karena keranjang belanja kosong.'
        : 'Voucher $removedKode otomatis dilepas karena tidak ada item berbayar di keranjang.';
  }

  // ============================================================
  // REFRESH CART & SUMMARY (termasuk evaluasi & auto-cap loyalty)
  // F2-5: Bedakan error jaringan vs keranjang kosong — jangan timpa
  //       cart menjadi kosong / total 0 saat refresh API gagal.
  // F3-2: Pakai sequence number `_cartRefreshSeq` agar respons konkuren
  //       yang datang terlambat tidak menimpa state yang lebih baru.
  // ============================================================
  Future<bool> _refreshFromApi() async {
    final seq = ++_cartRefreshSeq;
    final state = ref.read(penjualanProvider);
    if (_isOfflineFirstMode) {
      final snap = await LocalCartRepository.recalculateAndGetSnapshot(
        storeId: state.storeID,
      );
      if (seq != _cartRefreshSeq || !mounted) return false;
      _applyLocalSnapshot(snap);
      return true;
    }
    final hadRedeemBefore = state.redeemPoints;

    final itemsRes = await CartService.getCartItems(
      number: state.number,
      deviceToken: _deviceToken,
    );

    if (seq != _cartRefreshSeq || !mounted) return false;

    if (!CartService.isCartItemsSuccess(itemsRes)) {
      if (mounted) {
        _showInfoToast(
          itemsRes['message']?.toString().isNotEmpty == true
              ? itemsRes['message'].toString()
              : 'Gagal menyegarkan keranjang — data terakhir dipertahankan',
          backgroundColor: Colors.orange.shade800,
          duration: const Duration(seconds: 3),
        );
      }
      return false;
    }

    final itemsData = List<Map<String, dynamic>>.from(itemsRes['data'] ?? []);
    final items = itemsData.map((e) => CartItem.fromJson(e)).toList();

    final summary = await CartService.getCartSummary(
      number: state.number,
      storeId: state.storeID,
      deviceToken: _deviceToken,
      organisasiId: state.organisasiID,
      memberId: state.memberID ?? 0,
      voucher: _activeVoucher,
      returSource: state.returSource,
      redeemPoints: hadRedeemBefore,
    );

    if (seq != _cartRefreshSeq || !mounted) return false;

    final notifier = ref.read(penjualanProvider.notifier);
    notifier.updateItems(items);
    // Cart kosong → override box tidak relevan lagi
    if (items.isEmpty) _clearKemasanState();

    // Jika getSummary gagal (network/invalid), jangan timpa gross/diskon/total jadi 0!
    // updateItems() sudah mempertahankan total dasar dari item tervalidasi.
    if (!CartService.isCartSummarySuccess(summary)) {
      if (mounted) {
        _showInfoToast(
          summary['message']?.toString().isNotEmpty == true
              ? summary['message'].toString()
              : 'Gagal menyegarkan ringkasan transaksi dari server',
          backgroundColor: Colors.orange.shade800,
          duration: const Duration(seconds: 3),
        );
      }
      return false;
    }

    notifier.updateSummary(
      gross: PaymentParsing.parseAmount(summary['gross']),
      diskon: PaymentParsing.parseAmount(summary['diskon']),
      total: PaymentParsing.parseAmount(summary['total']),
      dpp: PaymentParsing.parseAmount(summary['dpp']),
      pajak: PaymentParsing.parseAmount(summary['tax']),
    );

    final rawLoyalty = summary['loyalty'];
    if (rawLoyalty is Map) {
      final loyaltyMap = Map<String, dynamic>.from(rawLoyalty);
      notifier.updateLoyaltyStatus(loyaltyMap);

      if (hadRedeemBefore > 0) {
        final isActive = PaymentParsing.isSuccessFlag(loyaltyMap['is_active']);
        final bpId = PaymentParsing.parseIntSafe(loyaltyMap['bp_id']);
        final isRetur = PaymentParsing.isSuccessFlag(loyaltyMap['is_retur']);
        final adjusted = PaymentParsing.isSuccessFlag(loyaltyMap['adjusted']);
        final newRedeem = PaymentParsing.parseIntSafe(loyaltyMap['redeem_points']);

        if (!isActive || bpId <= 0 || isRetur) {
          final blockReason =
              (loyaltyMap['redeem_block_reason'] ?? '').toString().trim();
          _showInfoToast(
            blockReason.isNotEmpty ? blockReason : 'Redeem point direset',
            backgroundColor: Colors.orange.shade800,
            duration: const Duration(seconds: 3),
          );
        } else if (adjusted || newRedeem != hadRedeemBefore) {
          final adjReason = (loyaltyMap['reason'] ?? '').toString().trim();
          final blockReason =
              (loyaltyMap['redeem_block_reason'] ?? '').toString().trim();
          final msg = adjReason.isNotEmpty
              ? adjReason
              : (blockReason.isNotEmpty
                  ? blockReason
                  : 'Redeem point disesuaikan karena perubahan transaksi');
          _showInfoToast(
            msg,
            backgroundColor: Colors.orange.shade800,
            duration: const Duration(seconds: 3),
          );
        }
      }
    }
    return true;
  }

  // ============================================================
  // LOAD PRODUK DENGAN IMAGE untuk grid kiri — per kategori
  // Pakai sequence id (_imageLoadRequestId) agar reload akibat
  // ganti store / ganti channel tidak pernah di-drop atau tertimpa
  // oleh response request sebelumnya yang datang terlambat.
  // ============================================================
  Future<void> _loadImageProducts({bool clearExisting = false}) async {
    final reqId = ++_imageLoadRequestId;
    if (mounted) {
      _setState(() {
        _isLoadingImages = true;
        _imageLoadError = false;
        if (clearExisting) _imageCategories = [];
      });
    }
    try {
      final state = ref.read(penjualanProvider);

      if (_isOfflineFirstMode) {
        final localCats = await LocalCartRepository.getImageCategories(
          storeId: state.storeID,
          salesTipeId: state.salesTipeID,
        );
        if (!mounted || reqId != _imageLoadRequestId) return;
        final withImages = localCats
            .map<Map<String, dynamic>>(
              (cat) => {
                'id': cat['id'] ?? 0,
                'nama': cat['nama']?.toString() ?? '',
                'produk': (cat['produk'] as List? ?? [])
                    .whereType<Map>()
                    .map<Map<String, dynamic>>((p) => Map<String, dynamic>.from(p))
                    .where((p) => (p['image']?.toString() ?? '').isNotEmpty)
                    .toList(),
              },
            )
            .where((cat) => (cat['produk'] as List).isNotEmpty)
            .toList();
        _setState(() => _imageCategories = withImages);
        return;
      }

      final parsed = await _withRetry(
        () => ProductService.getImageProducts(
          organisasiId: state.organisasiID,
          salesTipeId: state.salesTipeID,
          storeId: state.storeID,
        ),
        maxAttempts: 2,
      );

      if (!mounted || reqId != _imageLoadRequestId) return;

      final rawData = (parsed is Map) ? parsed['data'] : parsed;
      if (rawData is List) {
        final categories = rawData
            .map<Map<String, dynamic>>(
              (cat) => {
                'id': cat['id'] ?? 0,
                'nama': cat['nama']?.toString() ?? '',
                'produk': (cat['produk'] as List? ?? [])
                    .map<Map<String, dynamic>>(
                      (p) => {
                        'kode': p['kode']?.toString() ?? '',
                        'nama': p['nama']?.toString() ?? '',
                        'hpj': (p['hpj'] as num? ?? 0).toDouble(),
                        'image': p['image']?.toString() ?? '',
                        'is_package':
                            p['is_package'] == true || p['is_package'] == 1,
                      },
                    )
                    .where((p) => p['image']!.isNotEmpty)
                    .toList(),
              },
            )
            .where((cat) => (cat['produk'] as List).isNotEmpty)
            .toList();
        if (mounted && reqId == _imageLoadRequestId) {
          _setState(() => _imageCategories = categories);
          _prewarmImageCache();
        }
      } else {
        debugPrint('[_loadImageProducts] field data bukan List: $parsed');
        if (mounted && reqId == _imageLoadRequestId) {
          _setState(() => _imageLoadError = true);
        }
      }
    } catch (e) {
      debugPrint('[_loadImageProducts] gagal: $e');
      if (mounted && reqId == _imageLoadRequestId) {
        _setState(() => _imageLoadError = true);
      }
    } finally {
      if (mounted && reqId == _imageLoadRequestId) {
        _setState(() => _isLoadingImages = false);
      }
    }
  }

  /// Pre-warm: decode gambar ke memory di background setelah grid dimuat,
  /// agar saat pertama kali tab dibuka sudah siap render.
  ///
  /// PENTING (kondisi sinyal 4G/tethering naik-turun):
  /// - Request gambar ditembak dalam BATCH kecil (bukan semua sekaligus),
  ///   supaya tidak membanjiri koneksi yang sedang lemah dengan puluhan/
  ///   ratusan request paralel yang ujung-ujungnya sama-sama timeout.
  /// - Setiap gambar punya timeout sendiri dan error-nya diisolasi per-item
  ///   — satu gambar gagal tidak boleh menghentikan gambar lain di batch
  ///   yang sama maupun batch berikutnya.
  /// - Pakai productImageCacheManager (bukan default global cache manager)
  ///   supaya kebijakan cache gambar produk (stalePeriod, max object)
  ///   konsisten dan tidak tercampur cache lain di app.
  Future<void> _prewarmImageCache() async {
    final urls = <String>[];
    for (final cat in _imageCategories) {
      for (final p in (cat['produk'] as List<Map<String, dynamic>>)) {
        final safeUrl = UrlSecurity.sanitizeMediaUrl(p['image']?.toString());
        if (safeUrl != null) urls.add(safeUrl);
      }
    }
    if (urls.isEmpty) return;

    // Batch kecil (4 paralel) — cukup untuk memanfaatkan koneksi tanpa
    // membanjiri saat sinyal sedang lemah. Kalau nanti dirasa masih berat
    // di tethering, turunkan ke 2-3.
    const batchSize = 4;
    const perImageTimeout = Duration(seconds: 8);

    for (var i = 0; i < urls.length; i += batchSize) {
      if (!mounted) return; // user sudah pindah screen, hentikan prewarm

      final batch = urls.skip(i).take(batchSize);
      await Future.wait(
        batch.map((url) async {
          try {
            final ImageProvider provider;
            if (kIsWeb) {
              provider = NetworkImage(url);
            } else {
              provider = CachedNetworkImageProvider(
                url,
                cacheManager: productImageCacheManager,
              );
            }
            await precacheImage(provider, context).timeout(perImageTimeout);
          } catch (e) {
            // Sengaja diam — gambar ini akan dicoba ulang otomatis oleh
            // CachedNetworkImage widget di grid saat benar-benar dirender
            // (lihat errorWidget dengan tombol retry di widgets_grid.dart).
            debugPrint('[prewarmImageCache] gagal muat: $url ($e)');
          }
        }),
      );
    }
  }

  void _showProductPicker(List<Map<String, dynamic>> products) {
    showModalBottomSheet(
      context: context,
      builder: (_) => ListView.builder(
        itemCount: products.length,
        itemBuilder: (_, i) {
          final p = products[i];
          return ListTile(
            title: Text(p['nama']),
            subtitle: Text(p['kode']),
            trailing: Text('Rp ${CurrencyFormat.format(p['hpj'])}'),
            onTap: () {
              Navigator.pop(context);
              _insertProduk(p['kode'] as String);
            },
          );
        },
      ),
    );
  }

  // ============================================================
  // REMOVE & UPDATE QTY
  // ============================================================
}
