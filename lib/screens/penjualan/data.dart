// AUTO-SPLIT FROM penjualan_screen.dart — bagian: Loading data awal, ensure shift, load POS data, logout.
// Berisi method/widget yang dipindah ke extension agar file utama lebih ringkas.
// Behavior identik dengan versi monolitik sebelumnya.
part of 'penjualan_screen.dart';

extension PenjualanDataX on _PenjualanScreenState {
  // ============================================================
  // RETRY HELPER — untuk request kritikal di chain load awal
  // (cekShiftUser, getStores, getOrganisasiID, getNumber, getChannels,
  // getCaraBayar). Kalau salah satu gagal (timeout/connection reset di
  // 4G/tethering yang naik-turun), seluruh chain dulu langsung batal
  // dan ditelan diam-diam oleh catch di _loadMinimalData — akibatnya
  // Scaffold tetap dirender "sukses" (isLoading=false) padahal Channel
  // dropdown kosong, grid produk kosong, dsb, tanpa pesan apa pun.
  //
  // Sekarang: retry otomatis dengan backoff naik (1s, 2s) dulu sebelum
  // benar-benar dianggap gagal, supaya blip koneksi sesaat tidak
  // langsung menjatuhkan seluruh layar ke error state.
  // ============================================================
  Future<T> _withRetry<T>(
    Future<T> Function() action, {
    int maxAttempts = 3,
  }) async {
    DioException? lastError;
    for (var attempt = 1; attempt <= maxAttempts; attempt++) {
      try {
        return await action();
      } on DioException catch (e) {
        lastError = e;
        debugPrint(
          '[_withRetry] percobaan $attempt/$maxAttempts gagal: ${e.message}',
        );
        if (attempt < maxAttempts) {
          await Future.delayed(Duration(seconds: attempt));
        }
      }
    }
    throw lastError!;
  }

  /// Dipanggil dari tombol "Coba Lagi" di layar error (lihat build()
  /// di penjualan_screen.dart). Reset state loading lalu ulangi chain
  /// dari awal.
  Future<void> _retryLoadMinimalData() async {
    if (mounted) {
      _setState(() {
        _isLoading = true;
        _loadError = false;
      });
    }
    await _loadMinimalData();
    _focusSku();
  }

  Future<void> _loadMinimalData() async {
    try {
      final session = await SessionService.getSession();
      _token = session['token'];
      _userID = session['user_id'];
      _deviceToken = await SessionService.getDeviceToken();

      // Cek apakah user sudah punya shift aktif (F2-8: retry & bedakan error jaringan vs "tidak ada shift")
      Map<String, dynamic> shiftUserData = const {'success': false, 'network_error': true};
      for (var attempt = 1; attempt <= 3; attempt++) {
        shiftUserData = await ShiftService.cekShiftUser(userId: _userID);
        if (!ShiftService.isShiftUserCheckFailed(shiftUserData)) {
          break;
        }
        if (attempt < 3) {
          await Future.delayed(Duration(seconds: attempt));
        }
      }
      if (ShiftService.isShiftUserCheckFailed(shiftUserData)) {
        throw Exception(
          shiftUserData['message']?.toString() ??
              'Gagal memeriksa status shift dari server',
        );
      }

      int storeID = 0;
      int organisasiID = 0;
      String storeName = '';
      int? dimZonaId;
      String zonaKode = '';
      String zonaNama = '';

      if (shiftUserData['has_shift'] == true) {
        // User sudah punya shift → ambil data store dari shift
        storeID = int.tryParse(shiftUserData['store_id']?.toString() ?? '') ?? 0;
        organisasiID =
            int.tryParse(shiftUserData['organisasi_id']?.toString() ?? '') ?? 0;
        storeName = shiftUserData['store_nama']?.toString() ?? '';
        dimZonaId = shiftUserData['dim_zona_id'] as int?;
        zonaKode = (shiftUserData['zona_kode'] ?? '').toString().trim();
        zonaNama = (shiftUserData['zona_nama'] ?? '').toString().trim();
        _shiftID = int.tryParse(shiftUserData['shift_id']?.toString() ?? '') ?? 0;
        _isFnb = shiftUserData['is_fnb'] == true;

        _activeStoreID = storeID;
        _activeOrgID = organisasiID;
        _activeStoreName = storeName;

        // Langsung load data POS — tidak perlu cek shift lagi
        await _loadPosData(
          storeID: storeID,
          organisasiID: organisasiID,
          storeName: storeName,
          dimZonaId: dimZonaId,
          zonaKode: zonaKode,
          zonaNama: zonaNama,
        );
      } else {
        // Belum punya shift → pilih store dulu, lalu shift check
        final stores = await _withRetry(
          () => StoreService.getStores(userId: _userID),
        );

        Map<String, dynamic>? pickedStore;
        if (stores.length == 1) {
          pickedStore = stores.first;
        } else {
          if (!mounted) return;
          pickedStore = await _showStorePicker(stores);
          if (pickedStore == null) {
            // User cancel store picker → kembali ke HomeScreen
            _goToHome();
            return;
          }
        }

        storeID = int.parse(pickedStore['id'].toString());
        storeName = pickedStore['nama'].toString();

        final orgRes = await _withRetry(
          () => StoreService.getOrganisasiId(storeID),
        );
        organisasiID = int.tryParse(orgRes['organisasi_id']?.toString() ?? '') ?? 0;
        _isFnb = orgRes['is_fnb'] == true;
        final rawStoreZonaId =
            int.tryParse(pickedStore['dim_zona_id']?.toString() ?? '');
        dimZonaId = (orgRes['dim_zona_id'] as int?) ??
            ((rawStoreZonaId != null && rawStoreZonaId > 0)
                ? rawStoreZonaId
                : null);
        zonaKode = (orgRes['zona_kode'] ?? pickedStore['zona_kode'] ?? '')
            .toString()
            .trim();
        zonaNama = (orgRes['zona_nama'] ?? pickedStore['zona_nama'] ?? '')
            .toString()
            .trim();

        // Guard perpindahan store lintas zona bila ada keranjang sisa dari sesi sebelumnya
        final prevState = ref.read(penjualanProvider);
        final switchingStore =
            prevState.storeID != 0 && prevState.storeID != storeID;
        if (switchingStore &&
            prevState.items.isNotEmpty &&
            prevState.dimZonaId != dimZonaId) {
          if (!mounted) return;
          final lanjutGanti = await showDialog<bool>(
            context: context,
            barrierDismissible: false,
            builder: (_) => AlertDialog(
              title: const Text('Ganti Store Berbeda Zona'),
              content: Text(
                'Keranjang sebelumnya masih memiliki item dari ${prevState.storeName}'
                '${prevState.zonaNama.isNotEmpty ? ' (${prevState.zonaNama})' : ''}.\n\n'
                'Pindah ke $storeName'
                '${zonaNama.isNotEmpty ? ' ($zonaNama)' : ''} akan mengosongkan keranjang sebelumnya agar harga antar zona tidak tercampur. Lanjutkan?',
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
                    'Lanjutkan',
                    style: TextStyle(color: Colors.white),
                  ),
                ),
              ],
            ),
          );
          if (lanjutGanti != true) {
            _goToHome();
            return;
          }
        }

        _activeStoreID = storeID;
        _activeOrgID = organisasiID;
        _activeStoreName = storeName;

        // Phase 2 — shift check + buka shift jika perlu
        if (!mounted) return;
        await _checkAndEnsureShift(
          storeID: storeID,
          organisasiID: organisasiID,
          storeName: storeName,
          dimZonaId: dimZonaId,
          zonaKode: zonaKode,
          zonaNama: zonaNama,
        );
      }
    } catch (e) {
      // Dulu: hanya _isLoading = false, error ditelan diam-diam.
      // Akibatnya Scaffold transaksi tetap dirender "sukses" walau
      // sebagian/seluruh data (channel, cara bayar, nomor invoice,
      // grid produk) gagal ke-load — persis gejala di laporan bug:
      // semua field kelihatan ada tapi kosong, tanpa pesan error.
      //
      // Sekarang: tandai _loadError = true supaya build() menampilkan
      // layar retry yang jelas, bukan Scaffold dengan data setengah.
      debugPrint('[_loadMinimalData] gagal: $e');
      if (mounted) {
        _setState(() {
          _isLoading = false;
          _loadError = true;
        });
      }
    }
  }

  // ============================================================
  // PHASE 2 — Cek shift, buka jika belum ada
  // ============================================================
  Future<void> _checkAndEnsureShift({
    required int storeID,
    required int organisasiID,
    required String storeName,
    int? dimZonaId,
    String zonaKode = '',
    String zonaNama = '',
  }) async {
    final shiftRes = await ShiftService.cekShift(
      token: _token,
      storeID: storeID,
      organisasiID: organisasiID,
      userID: _userID,
    );

    if (shiftRes.status == ShiftStatus.error) {
      if (!mounted) return;
      await showDialog(
        context: context,
        builder: (_) => AlertDialog(
          title: const Text('Gagal Memeriksa Shift'),
          content: const Text(
            'Koneksi internet bermasalah saat memeriksa status shift.\n'
            'Silakan periksa koneksi Anda dan coba lagi.',
          ),
          actions: [
            ElevatedButton(
              onPressed: () => Navigator.pop(context),
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF1D273B),
              ),
              child: const Text('OK', style: TextStyle(color: Colors.white)),
            ),
          ],
        ),
      );
      _goToHome();
      return;
    }

    if (shiftRes.status == ShiftStatus.milikSaya) {
      _shiftID = shiftRes.shiftID;
    }

    if (shiftRes.status == ShiftStatus.milikOrangLain) {
      // Store sedang dipakai orang lain → notif → kembali ke HomeScreen
      if (!mounted) return;
      await showDialog(
        context: context,
        barrierDismissible: false,
        builder: (_) => AlertDialog(
          title: const Text('Store Sedang Digunakan'),
          content: Text(
            'Store $storeName sedang digunakan oleh ${shiftRes.kasirNama}.\n\n'
            'Silakan pilih store lain atau minta kasir tersebut menutup shiftnya.',
          ),
          actions: [
            ElevatedButton(
              onPressed: () => Navigator.pop(context),
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF1D273B),
              ),
              child: const Text('OK', style: TextStyle(color: Colors.white)),
            ),
          ],
        ),
      );
      _goToHome();
      return;
    }

    if (shiftRes.status == ShiftStatus.tidakAda) {
      // Belum ada shift → tampilkan bottom sheet buka shift (non-dismissible)
      if (!mounted) return;
      final shiftID = await _showBukaShiftSheet(
        storeID: storeID,
        organisasiID: organisasiID,
        storeName: storeName,
      );
      if (shiftID == 0) {
        // User tidak bisa dismiss sheet — ini seharusnya tidak terjadi,
        // tapi sebagai safety net kembalikan ke HomeScreen
        _goToHome();
        return;
      }
      _shiftID = shiftID;
    }

    // Shift OK (tidakAda → sudah dibuka, atau milikSaya dari cekShift)
    if (!mounted) return;
    await _loadPosData(
      storeID: storeID,
      organisasiID: organisasiID,
      storeName: storeName,
      dimZonaId: dimZonaId,
      zonaKode: zonaKode,
      zonaNama: zonaNama,
    );
  }

  // ============================================================
  // PHASE 3 — Load data POS (number, channels, cara bayar)
  // Dipanggil setelah shift dipastikan ada.
  // ============================================================
  Future<void> _loadPosData({
    required int storeID,
    required int organisasiID,
    required String storeName,
    int? dimZonaId,
    String zonaKode = '',
    String zonaNama = '',
  }) async {
    // F2-5: Bersihkan sisa state cart lama baik saat berpindah store MAUPUN
    // saat masuk kembali ke store yang sama, agar item/voucher/ongkir/member
    // dari transaksi sebelumnya tidak terbawa diam-diam ke nomor baru.
    // (Bila ada checkout belum terverifikasi, _recoverUnverifiedCheckoutOnStartup
    // di akhir _loadPosData akan memulihkan nomor & item-nya secara eksplisit.)
    final prevState = ref.read(penjualanProvider);
    final isStoreChanged = prevState.storeID != 0 && prevState.storeID != storeID;
    final hasResidualCartState = prevState.items.isNotEmpty ||
        prevState.memberID != null ||
        prevState.redeemPoints > 0 ||
        prevState.returSource.isNotEmpty ||
        _activeVoucher.isNotEmpty ||
        _ongkir > 0 ||
        _activePendingOrderID != null;

    if (isStoreChanged || (prevState.storeID == storeID && hasResidualCartState)) {
      ref.read(penjualanProvider.notifier).reset(
            preserveLoyaltyConfig: !isStoreChanged,
          );
      _memberController.clear();
      _keteranganController.clear();
      if (mounted) {
        _setState(() {
          if (isStoreChanged) {
            _imageCategories = [];
          }
          _activeVoucher = '';
          _ongkir = 0;
          _activePendingOrderID = null;
          _activePendingLabel = '';
        });
      }
      _clearKemasanState();
    }

    final newNumber = await _withRetry(
      () => PosDataService.getNextOrderNumber(
        storeId: storeID,
        deviceToken: _deviceToken,
      ),
    );

    _channels = await _withRetry(
      () => PosDataService.getChannels(
        organisasiId: organisasiID,
      ),
    );

    _caraBayarList = await _withRetry(
      () => PosDataService.getCaraBayar(
        organisasiId: organisasiID,
      ),
    );

    // Channel awal = yang is_default = 1. Backend (getChannels) memang
    // sudah ORDER BY is_default DESC jadi selama ini _channels.first
    // "kebetulan" selalu default — di sini dibuat eksplisit supaya tidak
    // diam-diam salah kalau urutan query backend berubah suatu saat,
    // dengan fallback ke channel pertama kalau tidak ada is_default = 1.
    final Map<String, dynamic>? defaultChannel = _channels.isNotEmpty
        ? _channels.firstWhere(
            (c) => c['is_default'].toString() == '1',
            orElse: () => _channels.first,
          )
        : null;
    final targetSalesTipeID =
        int.tryParse(defaultChannel?['dim_salestipe_id']?.toString() ?? '') ??
            0;

    ref.read(penjualanProvider.notifier).setInitialData(
          number: newNumber,
          storeID: storeID,
          storeName: storeName,
          organisasiID: organisasiID,
          salesTipeID: targetSalesTipeID,
          dimZonaId: dimZonaId,
          zonaKode: zonaKode,
          zonaNama: zonaNama,
          updateZona: true,
        );

    // WA banner, zona store aktif & konfigurasi loyalty store aktif
    try {
      final storeData = await StoreService.getStoreData(storeID);
      _waDisconnected =
          (storeData['wa_disconnected'] as num? ?? 0).toInt();

      if (storeData.containsKey('dim_zona_id') ||
          storeData.containsKey('zona_nama')) {
        ref.read(penjualanProvider.notifier).setStoreZona(
              dimZonaId: storeData['dim_zona_id'] as int?,
              zonaKode: (storeData['zona_kode'] ?? '').toString(),
              zonaNama: (storeData['zona_nama'] ?? '').toString(),
            );
      }

      final rawLoyaltyCfg = storeData['loyalty_config'];
      if (rawLoyaltyCfg is Map) {
        ref
            .read(penjualanProvider.notifier)
            .setLoyaltyConfig(Map<String, dynamic>.from(rawLoyaltyCfg));
      } else {
        ref.read(penjualanProvider.notifier).setLoyaltyConfig(null);
      }
    } catch (_) {}

    if (mounted) _setState(() => _isLoading = false);
    _loadImageProducts(clearExisting: true);
    unawaited(
      _initOfflineFoundation(
        storeID: storeID,
        organisasiID: organisasiID,
      ),
    );
    // F1: Cek apakah ada UUID checkout belum terverifikasi dari sesi sebelum
    // app di-kill / crash, lalu wajibkan verifikasi sebelum transaksi baru.
    await _recoverUnverifiedCheckoutOnStartup(
      storeID: storeID,
      organisasiID: organisasiID,
    );
  }

  Future<void> _recoverUnverifiedCheckoutOnStartup({
    required int storeID,
    required int organisasiID,
  }) async {
    PendingCheckoutRecord? saved = await PendingCheckoutStore.loadUnverified(
      storeId: storeID,
      organisasiId: organisasiID,
    );
    // C4: Cek juga SQLite `local_strict_pending` untuk transaksi strict offline
    // (voucher/redeem) yang terputus akibat app kill / crash sebelum terkonfirmasi.
    final strictPending =
        await OfflineCheckoutService.loadUnverifiedStrictPending(
      storeId: storeID,
      organisasiId: organisasiID,
    );
    if (saved == null && strictPending != null) {
      saved = PendingCheckoutRecord(
        clientTxUuid: strictPending.clientTxUuid,
        number: strictPending.printedKode,
        storeId: strictPending.storeId,
        organisasiId: strictPending.organisasiId,
        status: strictPending.status == 'ambiguous'
            ? PendingCheckoutStatus.ambiguous
            : PendingCheckoutStatus.sending,
        total: strictPending.total,
        ongkir: strictPending.ongkir,
        caraBayarId: strictPending.caraBayarId,
        voucher: strictPending.voucherKode,
        redeemPoints: strictPending.redeemPoints,
        isStrictOffline: true,
        updatedAt: DateTime.fromMillisecondsSinceEpoch(strictPending.updatedAt)
            .toIso8601String(),
      );
      await PendingCheckoutStore.save(saved);
    } else if (saved != null &&
        strictPending != null &&
        !saved.isStrictOffline &&
        saved.clientTxUuid == strictPending.clientTxUuid) {
      saved = saved.copyWith(
        isStrictOffline: true,
        redeemPoints: strictPending.redeemPoints,
        number: strictPending.printedKode.isNotEmpty
            ? strictPending.printedKode
            : saved.number,
      );
    }

    if (saved == null || !mounted) return;

    _clientTxUuid = saved.clientTxUuid;
    if (saved.isStrictOffline && saved.number.isNotEmpty) {
      _strictPendingPrintedKode = saved.number;
    }
    _setState(() {
      _pendingCheckoutRecord = saved;
      _unverifiedCheckoutOngkir = saved!.ongkir;
      _unverifiedCheckoutVoucher = saved.voucher;
      _unverifiedIsStartupRecovery = true;
    });

    // Muat ulang sisa item keranjang bila masih ada (kasus belum commit)
    if (saved.isStrictOffline) {
      try {
        final localSnap = await LocalCartRepository.recalculateAndGetSnapshot(
          storeId: storeID,
        );
        if (localSnap.items.isNotEmpty) {
          _applyLocalSnapshot(localSnap);
        }
      } catch (_) {}
    } else if (saved.number.isNotEmpty) {
      try {
        final cur = ref.read(penjualanProvider);
        ref.read(penjualanProvider.notifier).setInitialData(
              number: saved.number,
              storeID: cur.storeID > 0 ? cur.storeID : storeID,
              storeName: cur.storeName,
              organisasiID:
                  cur.organisasiID > 0 ? cur.organisasiID : organisasiID,
              salesTipeID: cur.salesTipeID,
            );
        await _loadItemsFromTemp(saved.number);
      } catch (_) {}
    }

    if (!mounted) return;
    final restoredState = ref.read(penjualanProvider);
    final verificationState = restoredState.copyWith(
      number: saved.number.isNotEmpty ? saved.number : restoredState.number,
      storeID: saved.storeId > 0 ? saved.storeId : storeID,
      organisasiID: saved.organisasiId > 0 ? saved.organisasiId : organisasiID,
      caraBayarID: saved.caraBayarId > 0
          ? saved.caraBayarId
          : restoredState.caraBayarID,
    );
    _unverifiedCheckoutState = verificationState;
    await _showCheckoutVerificationDialog(
      txUuid: saved.clientTxUuid,
      state: verificationState,
      ongkir: saved.ongkir,
      activeVoucherSnapshot: saved.voucher,
      isStrictOffline: saved.isStrictOffline,
      strictRedeemPoints: saved.redeemPoints,
      strictPrintedKode: saved.isStrictOffline ? saved.number : '',
      initialMessage:
          'Ditemukan transaksi sebelumnya (ID: ${saved.shortId}) yang terputus sebelum statusnya terkonfirmasi di server. Periksa status terlebih dahulu sebelum memulai transaksi baru.',
      isStartupRecovery: true,
    );
  }

  /// F1 + C8: Perbarui indikator umur snapshot master & sisa blok lease seri lokal.
  Future<void> _refreshOfflineOperationalStatus(int storeID) async {
    if (storeID <= 0) return;
    try {
      final results = await Future.wait([
        MasterSyncService.getSnapshotAgeStatus(storeID),
        LocalInvoiceNumberGenerator.getLeaseStatus(storeId: storeID),
      ]);
      if (!mounted || _activeStoreID != storeID) return;
      _setState(() {
        _snapshotAgeStatus = results[0] as SnapshotAgeStatus?;
        _leaseStatus = results[1] as SeriesLeaseStatus?;
      });
    } catch (_) {}
  }

  /// F1: Refresh master data manual dari banner TTL snapshot.
  Future<void> _handleManualMasterRefresh() async {
    if (_activeStoreID <= 0) return;
    final res = await MasterSyncService.syncSnapshot(
      storeId: _activeStoreID,
      organisasiId: _activeOrgID,
    );
    await _refreshOfflineOperationalStatus(_activeStoreID);
    if (!mounted) return;
    if (res.success) {
      _setState(() => _snapshotBannerDismissed = false);
      _loadImageProducts(clearExisting: true);
      _showSuccessToast(
        'Master data diperbarui (${res.productCount} produk).',
      );
    } else {
      await _showWarningAlert(
        res.message ?? 'Gagal memperbarui master data dari server.',
        title: 'Refresh Master Gagal',
      );
    }
  }

  /// C8: Top-up manual blok nomor seri offline ketika sisa menipis atau habis.
  Future<void> _handleManualLeaseTopUp() async {
    if (_activeStoreID <= 0) return;
    final currentLast = _leaseStatus?.lastSeries ?? 0;
    final dateYmd = _leaseStatus?.dateYmd;
    final renewed = await DeviceConfigService.reserveSeriesBlockIfNeeded(
      storeId: _activeStoreID,
      currentSeries: currentLast,
      dateYmd: dateYmd,
      forceNew: true,
    );
    await _refreshOfflineOperationalStatus(_activeStoreID);
    if (!mounted) return;
    if (renewed != null && renewed.seriesEnd > 0) {
      _showSuccessToast(
        'Blok nomor seri baru diterima (${renewed.seriesStart}–${renewed.seriesEnd}).',
      );
    } else {
      await _showWarningAlert(
        'Gagal meminta blok nomor seri baru. Pastikan koneksi internet aktif lalu coba lagi.',
        title: 'Top-Up Blok Nomor Gagal',
      );
    }
  }

  /// F3: Dialog persetujuan supervisor/admin untuk mendaftarkan perangkat baru
  /// ketika user saat ini adalah kasir biasa tanpa izin edit/admin outlet.
  Future<void> _showDeviceRegistrationApprovalDialog() async {
    if (_activeStoreID <= 0 || !mounted) return;
    final userCtrl = TextEditingController();
    final passCtrl = TextEditingController();
    final reasonCtrl = TextEditingController(text: 'Aktivasi perangkat POS outlet');
    String? errMsg;
    bool submitting = false;

    try {
      final ok = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setDlg) => AlertDialog(
            title: const Row(
              children: [
                Icon(Icons.verified_user_rounded, color: Color(0xFF1D273B)),
                SizedBox(width: 8),
                Expanded(child: Text('Persetujuan Admin Perangkat')),
              ],
            ),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Pendaftaran perangkat kasir baru memerlukan kredensial admin/supervisor outlet agar slot perangkat tidak disalahgunakan.',
                    style: TextStyle(fontSize: 13),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: userCtrl,
                    enabled: !submitting,
                    decoration: const InputDecoration(
                      labelText: 'Username Admin / Supervisor',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: passCtrl,
                    enabled: !submitting,
                    obscureText: true,
                    decoration: const InputDecoration(
                      labelText: 'Password Admin / Supervisor',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: reasonCtrl,
                    enabled: !submitting,
                    decoration: const InputDecoration(
                      labelText: 'Alasan / Label Perangkat',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                  if (errMsg != null && errMsg!.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text(
                      errMsg!,
                      style: const TextStyle(color: Colors.red, fontSize: 12),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: submitting ? null : () => Navigator.pop(ctx, false),
                child: const Text('Batal'),
              ),
              ElevatedButton(
                onPressed: submitting
                    ? null
                    : () async {
                        final u = userCtrl.text.trim();
                        final p = passCtrl.text;
                        if (u.isEmpty || p.isEmpty) {
                          setDlg(() {
                            errMsg = 'Username dan password atasan wajib diisi.';
                          });
                          return;
                        }
                        setDlg(() {
                          submitting = true;
                          errMsg = null;
                        });
                        final reg = await DeviceConfigService.registerDevice(
                          storeId: _activeStoreID,
                          organisasiId: _activeOrgID,
                          approverUsername: u,
                          approverPassword: p,
                          approvalReason: reasonCtrl.text.trim(),
                        );
                        if (!ctx.mounted) return;
                        if (reg.registered) {
                          if (ctx.mounted) Navigator.pop(ctx, true);
                        } else {
                          setDlg(() {
                            submitting = false;
                            errMsg = reg.message ??
                                'Persetujuan ditolak. Periksa akun/izin atasan.';
                          });
                        }
                      },
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF1D273B),
                ),
                child: submitting
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Text(
                        'Setujui & Daftarkan',
                        style: TextStyle(color: Colors.white),
                      ),
              ),
            ],
          ),
        ),
      );
      if (ok == true && mounted) {
        _setState(() {
          _deviceApprovalRequiredMsg = null;
          _deviceApprovalBannerDismissed = false;
        });
        await _initOfflineFoundation(
          storeID: _activeStoreID,
          organisasiID: _activeOrgID,
        );
        _showSuccessToast('Perangkat berhasil didaftarkan oleh admin.');
      }
    } finally {
      userCtrl.dispose();
      passCtrl.dispose();
      reasonCtrl.dispose();
    }
  }

  /// Phase 2 Foundation (non-blocking, zero impact ke flow online eksisting):
  /// - Registrasi / auto-reclaim kode device (`A`–`Z`) agar badge `Dev A` tampil.
  /// - Bila outlet diaktifkan `offline_first_enabled = 1` di server, hangat-kan
  ///   snapshot master SQLite + logo + gambar di background.
  Future<void> _initOfflineFoundation({
    required int storeID,
    required int organisasiID,
  }) async {
    try {
      // 1. Tampilkan segera dari cache lokal jika perangkat sudah pernah terdaftar
      final cached = await DeviceConfigService.getCachedConfig(storeID);
      final cachedHasSnap = await MasterSyncService.hasLocalSnapshot(storeID);
      if (mounted &&
          _activeStoreID == storeID &&
          cached != null &&
          cached.isActive &&
          cached.deviceCode.isNotEmpty) {
        ref.read(penjualanProvider.notifier).setDeviceConfig(
              deviceCode: cached.deviceCode,
              offlineFirstEnabled: cached.offlineFirstEnabled,
            );
        if (cached.offlineFirstEnabled && cachedHasSnap) {
          _setState(() => _hasLocalSnapshotReady = true);
        }
      }

      // 2. Registrasi / sinkronisasi status terbaru dari server
      final reg = await DeviceConfigService.registerDevice(
        storeId: storeID,
        organisasiId: organisasiID,
      );
      if (!mounted || _activeStoreID != storeID) return;

      if (reg.registered && reg.deviceCode.isNotEmpty) {
        if (_deviceApprovalRequiredMsg != null && mounted) {
          _setState(() => _deviceApprovalRequiredMsg = null);
        }
        ref.read(penjualanProvider.notifier).setDeviceConfig(
              deviceCode: reg.deviceCode,
              offlineFirstEnabled: reg.offlineFirstEnabled,
            );

        // 3. Hangatkan snapshot master di background khusus bila outlet diaktifkan
        if (reg.offlineFirstEnabled && !reg.unsupportedByServer) {
          final syncRes = await MasterSyncService.syncSnapshot(
            storeId: storeID,
            organisasiId: organisasiID,
            minInterval: const Duration(minutes: 5),
          );
          final hasSnapNow =
              syncRes.success || await MasterSyncService.hasLocalSnapshot(storeID);
          if (!mounted || _activeStoreID != storeID) return;

          if (hasSnapNow) {
            // Jangan hapus keranjang lokal bila sedang ada strict checkout yang belum terverifikasi
            if (!_isCartLockedByUnverifiedCheckout) {
              await LocalCartRepository.clearCart(storeID);
            }
            final previewNo =
                await LocalInvoiceNumberGenerator.previewNextNumber(
              storeId: storeID,
            );
            if (!mounted || _activeStoreID != storeID) return;

            _setState(() => _hasLocalSnapshotReady = true);
            await _refreshOfflineOperationalStatus(storeID);
            final st = ref.read(penjualanProvider);
            if (previewNo != null &&
                previewNo.isNotEmpty &&
                st.items.isEmpty &&
                st.returSource.isEmpty &&
                _activePendingOrderID == null &&
                !_isCartLockedByUnverifiedCheckout) {
              ref.read(penjualanProvider.notifier).setInitialData(
                    number: previewNo,
                    storeID: st.storeID,
                    storeName: st.storeName,
                    organisasiID: st.organisasiID,
                    salesTipeID: st.salesTipeID,
                  );
            }
            // Pastikan outbox lokal selalu ikut tersapu bila ada antrean tertunda
            unawaited(SyncEngine.instance.triggerSync());
          }
        } else {
          if (mounted) _setState(() => _hasLocalSnapshotReady = false);
          // Remote kill-switch: walau offline_first_enabled=0, tetap habiskan
          // antrean lokal yang mungkin masih tersisa!
          unawaited(SyncEngine.instance.triggerSync());
        }
      } else if (reg.requiresApproval ||
          reg.errorCode == 'DEVICE_REGISTRATION_APPROVAL_REQUIRED') {
        if (mounted) {
          _setState(() {
            _hasLocalSnapshotReady = false;
            _deviceApprovalRequiredMsg = reg.message ??
                'Pendaftaran perangkat baru memerlukan persetujuan admin/supervisor outlet.';
            _deviceApprovalBannerDismissed = false;
          });
        }
      } else if (reg.unsupportedByServer || reg.errorCode == 'DEVICE_INACTIVE') {
        if (mounted) _setState(() => _hasLocalSnapshotReady = false);
        ref.read(penjualanProvider.notifier).setDeviceConfig(
              deviceCode: '',
              offlineFirstEnabled: false,
            );
      }
    } catch (e) {
      debugPrint('[_initOfflineFoundation] dilewati secara aman: $e');
    }
  }

  Future<void> _logout() async {
    // F2-1 Guard Logout: beri peringatan bila masih ada transaksi offline belum sync.
    // Outbox SQLite TIDAK dihapus agar sinkronisasi otomatis dilanjutkan setelah login ulang.
    final unsynced = await SyncEngine.instance.getUnsyncedCount();
    if (unsynced > 0 && mounted) {
      final confirm = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Ada Transaksi Belum Tersinkronisasi'),
          content: Text(
            'Masih terdapat $unsynced transaksi offline di antrean lokal yang belum terkirim ke server.\n\n'
            'Data transaksi lokal TIDAK akan dihapus jika Anda logout dan akan otomatis dilanjutkan setelah login kembali. Yakin ingin logout?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Batal'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
              child: const Text(
                'Tetap Logout',
                style: TextStyle(color: Colors.white),
              ),
            ),
          ],
        ),
      );
      if (confirm != true || !mounted) return;
    }

    ref.read(penjualanProvider.notifier).reset(preserveLoyaltyConfig: false);
    // F2: Bersihkan cache member lokal saat logout (antrean transaksi lokal TETAP aman)
    await MasterSyncService.clearLocalMemberCache();
    await SessionService.clearSession();
    if (mounted) {
      Navigator.pushReplacement(
        context,
        MaterialPageRoute(builder: (_) => const LoginScreen()),
      );
    }
  }

  // ============================================================
  // STORE PICKER — Modal Bottom Sheet
  // ============================================================
  Future<Map<String, dynamic>?> _showStorePicker(
    List<Map<String, dynamic>> stores,
  ) async {
    Map<String, dynamic>? selected;
    return showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      isDismissible: false,
      enableDrag: false,
      backgroundColor: Colors.transparent,
      builder: (_) => StatefulBuilder(
        builder: (ctx, setState) => Container(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(context).size.height * 0.75,
          ),
          decoration: const BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                margin: const EdgeInsets.only(top: 12),
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: Colors.grey.shade300,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
                child: Row(
                  children: [
                    const Icon(Icons.store, color: Color(0xFF1D273B), size: 22),
                    const SizedBox(width: 10),
                    const Expanded(
                      child: Text(
                        'Pilih Store',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                          color: Color(0xFF1D273B),
                        ),
                      ),
                    ),
                    Text(
                      '${stores.length} store',
                      style: TextStyle(
                        fontSize: 12,
                        color: Colors.grey.shade500,
                      ),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Flexible(
                child: ListView.separated(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 8,
                  ),
                  shrinkWrap: true,
                  itemCount: stores.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 6),
                  itemBuilder: (_, i) {
                    final s = stores[i];
                    final isSelected =
                        selected?['id'].toString() == s['id'].toString();
                    return InkWell(
                      onTap: () => setState(() => selected = s),
                      borderRadius: BorderRadius.circular(10),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 150),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 14,
                        ),
                        decoration: BoxDecoration(
                          color: isSelected
                              ? const Color(0xFF1D273B)
                              : Colors.grey.shade50,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: isSelected
                                ? const Color(0xFF1D273B)
                                : Colors.grey.shade200,
                            width: isSelected ? 2 : 1,
                          ),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              isSelected ? Icons.store : Icons.store_outlined,
                              color: isSelected
                                  ? Colors.white
                                  : Colors.grey.shade500,
                              size: 20,
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    s['nama'].toString(),
                                    style: TextStyle(
                                      color: isSelected
                                          ? Colors.white
                                          : Colors.black87,
                                      fontWeight: isSelected
                                          ? FontWeight.bold
                                          : FontWeight.normal,
                                      fontSize: 15,
                                    ),
                                  ),
                                  if ((s['zona_nama'] ?? '')
                                      .toString()
                                      .trim()
                                      .isNotEmpty) ...[
                                    const SizedBox(height: 3),
                                    Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          Icons.location_on_outlined,
                                          size: 12,
                                          color: isSelected
                                              ? Colors.white70
                                              : Colors.blue.shade700,
                                        ),
                                        const SizedBox(width: 3),
                                        Flexible(
                                          child: Text(
                                            s['zona_nama'].toString().trim(),
                                            style: TextStyle(
                                              fontSize: 12,
                                              fontWeight: FontWeight.w500,
                                              color: isSelected
                                                  ? Colors.white70
                                                  : Colors.blue.shade700,
                                            ),
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ],
                                ],
                              ),
                            ),
                            if (isSelected)
                              const Icon(
                                Icons.check_circle,
                                color: Colors.white,
                                size: 18,
                              ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
              const Divider(height: 1),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                child: Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => Navigator.pop(ctx, null),
                        child: const Text('Cancel'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      flex: 2,
                      child: ElevatedButton(
                        onPressed: selected == null
                            ? null
                            : () => Navigator.pop(ctx, selected),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFF1D273B),
                        ),
                        child: Text(
                          selected == null
                              ? 'Pilih Store'
                              : 'Masuk ke ${selected!['nama']}',
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ============================================================
  // BUKA SHIFT
  // ============================================================
}
