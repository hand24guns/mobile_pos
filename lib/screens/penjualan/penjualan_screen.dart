import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:dio/dio.dart';
import '../../providers/penjualan_provider.dart';
import '../../services/session_service.dart';
import '../../services/shift_service.dart';
import '../../services/store_service.dart';
import '../../services/order_service.dart';
import '../../services/pos_data_service.dart';
import '../../services/product_service.dart';
import '../../services/cart_service.dart';
import '../../services/pending_order_service.dart';
import '../../models/cart_item.dart';
import '../../utils/currency_format.dart';
import '../../utils/currency_input_formatter.dart';
import '../login_screen.dart';
import '../home_screen.dart';
import '../printer_screen.dart';
import '../sync_queue_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../utils/printer_helper.dart';
import '../invoice_list_screen.dart';
// ── Widget baru ───────────────────────────────────────────────
import '../../widgets/package_dialog.dart';
import '../../widgets/add_member_sheet.dart';
import '../../widgets/send_invoice_email_dialog.dart';
import '../../widgets/pos_alert_dialog.dart';
import '../../widgets/sync_status_chip.dart';
import '../../widgets/unsynced_guard_dialog.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:share_plus/share_plus.dart';
import '../../services/api_service.dart';
import '../../services/connectivity_service.dart';
import '../../services/sync_engine.dart';
import '../../local/clock_service.dart';
import '../../local/device_config_service.dart';
import '../../local/engines/local_discount_engine.dart';
import '../../local/local_cart_repository.dart';
import '../../local/local_checkout_repository.dart';
import '../../local/local_database.dart';
import '../../local/local_invoice_history_repository.dart';
import '../../local/local_invoice_number_generator.dart';
import '../../local/local_pending_order_repository.dart';
import '../../local/local_sync_monitor_repository.dart';
import '../../local/master_sync_service.dart';
import '../../utils/product_image_cache.dart';

// ── File ini dipecah ke beberapa part untuk maintenance ──
part 'shift.dart';
part 'data.dart';
part 'products.dart';
part 'cart.dart';
part 'payment.dart';
part 'pending.dart';
part 'widgets_header.dart';
part 'widgets_grid.dart';
part 'widgets_cart.dart';
part 'widgets_summary.dart';
part 'widgets_aksi.dart';
part 'kemasan.dart';

class PenjualanScreen extends ConsumerStatefulWidget {
  const PenjualanScreen({super.key});

  @override
  ConsumerState<PenjualanScreen> createState() => _PenjualanScreenState();
}

class _PenjualanScreenState extends ConsumerState<PenjualanScreen>
    with WidgetsBindingObserver {
  final _skuController = TextEditingController();
  final _memberController = TextEditingController();
  final _nominalController = TextEditingController();
  final _keteranganController = TextEditingController(); // keterangan transaksi
  // FocusNode untuk field SKU — dipakai oleh barcode scanner auto-focus
  final _skuFocusNode = FocusNode();

  // Keyboard virtual hanya muncul saat user tap manual ke field SKU.
  // Scanner fisik inject karakter langsung ke focused field tanpa butuh keyboard.
  // Default false → _focusSku() memberi fokus tanpa membuka keyboard.
  bool _skuKeyboardVisible = false;
  String _activeVoucher = '';

  // ── Ongkir transaksi berjalan (0 = tanpa ongkir) ───────────────
  // Disimpan di state layar & dikirim ke server saat bayar (prosesBayar).
  // Bukan data per item, jadi tidak lewat temp_invoice / _runCartMutation.
  // Bukan objek pajak: DPP & pajak dihitung dari item saja.
  // CATATAN: belum ikut tersimpan di pending order (ditunda) —
  // ongkir hilang saat Pending lalu Retrieve.
  double _ongkir = 0;

  // ── Kemasan / Box (override kasir) ─────────────────────────────
  // State minimal: apakah ada override aktif + ringkasan untuk indikator.
  // Sumber kebenaran tetap di server (temp_kemasan); ini hanya cerminan UI.
  bool _kemasanOverrideActive = false;
  String _kemasanSummary = ''; // mis. "1x Box 12 pcs" / "tanpa box"
  bool _kemasanLoading = false;

  // Track pending order yang sedang di-retrieve (null = transaksi baru)
  // _activePendingOrderID = pending order cloud (tr_sales_order)
  // _activeLocalPendingOrderID = pending order lokal (Phase 5b SQLite)
  int? _activePendingOrderID;
  int? _activeLocalPendingOrderID;
  String _activePendingLabel = '';

  // Untuk inline notes per item: key = item index, value = controller
  final Map<int, TextEditingController> _itemNotesControllers = {};
  // Set of item indices yang sedang expanded (menampilkan input notes)
  final Set<int> _expandedNotes = {};
  // Set of item indices yang nama produknya sedang expanded (tap-to-expand
  // untuk baca nama panjang dengan banyak addon secara penuh)
  final Set<int> _expandedNames = {};

  String _token = '';
  int _userID = 0;
  String _deviceToken = '';
  int _shiftID = 0;
  bool _isLoading = true;

  // ── Error state untuk load awal (_loadMinimalData) ─────────────
  // Dulu error di chain load awal (cekShiftUser/getStores/getNumber/
  // getChannels/dst) ditelan diam-diam oleh try/catch terluar — hasilnya
  // Scaffold tetap dirender "seolah sukses" (isLoading=false) padahal
  // sebagian data gagal ke-load (channel kosong, grid produk kosong,
  // dsb) tanpa ada tanda apa pun ke kasir. Sekarang dibedakan tegas:
  // gagal → tampilkan layar retry, BUKAN Scaffold kosong yang menipu.
  bool _loadError = false;
  bool _loadErrorIsShiftOffline = false;

  // ── Guard: cegah simpan Pending / Bayar saat ada operasi yang
  // sedang mengubah harga/temp_invoice (insert produk, update qty,
  // hapus item, voucher, ganti channel). Mencegah race condition
  // simpan pending dengan harga yang belum sempat ter-update di server
  // (mis. ganti channel lalu langsung pencet Pending sebelum
  // recalculateChannel selesai → harga lama yang ke-save).
  bool _isCartSyncing = false;

  // ── Shift polling ─────────────────────────────────────────────
  Timer? _shiftPollingTimer;
  bool _isCheckingShift = false;
  int _activeStoreID = 0;
  int _activeOrgID = 0;
  String _activeStoreName = '';
  bool _isFnb = false; // true jika jasa_perusahaan == 3 (FnB/resto)

  List<Map<String, dynamic>> _channels = [];
  List<Map<String, dynamic>> _caraBayarList = [];

  // ── WA disconnect banner ──────────────────────────────────────
  // 1 = WA diaktifkan tapi server WA tidak terdaftar/kosong
  int _waDisconnected = 0;
  bool _waBannerDismissed = false;
  bool _authBannerDismissed = false;

  // ── Clock skew & snapshot fallback banners (Phase 5) ──────────
  ClockStatus? _clockStatus;
  bool _clockBannerDismissed = false;
  String? _snapshotFallbackBannerMessage;
  bool _snapshotBannerDismissed = false;
  bool _isRefreshingSnapshotBanner = false;

  // ── Product image grid — dikelompokkan per kategori (jenis produk) ──
  // Struktur: [ { 'id': int, 'nama': String, 'produk': [ {kode,nama,hpj,image} ] } ]
  List<Map<String, dynamic>> _imageCategories = [];
  bool _isLoadingImages = false;
  int _imageLoadRequestId = 0;
  // true jika load terakhir GAGAL (network/timeout/parse), dibedakan
  // dari _imageCategories.isEmpty yang berarti "memang tidak ada produk
  // bergambar" — supaya UI bisa tampilkan tombol retry, bukan pesan
  // "tidak ada produk" yang menyesatkan saat penyebabnya koneksi putus.
  bool _imageLoadError = false;

  // ── Anti-double-tap guard untuk image grid ────────────────────
  // Kode yang sedang diproses tidak bisa di-tap lagi sampai selesai.
  final Set<String> _processingKodes = {};

  // ── Offline-First Phase 3 dual-mode state ─────────────────────
  bool _hasLocalSnapshot = false;
  bool _onlineCartSessionLocked = false;
  bool _isOnline = true;
  StreamSubscription<bool>? _connectivitySub;
  Map<String, dynamic>? _liveLoyaltyConfigOverride;

  /// Mode Offline-First aktif hanya apabila:
  /// 1. Server mengaktifkan `offline_first_enabled = 1` pada `m_pos_device`
  /// 2. `device_code` permanen (`A`–`Z`) sudah terdaftar
  /// 3. SQLite lokal siap dan snapshot master outlet sudah tersimpan
  /// 4. Transaksi aktif bukan mode Retur / Pending Order cloud dan tidak
  ///    sedang terkunci di sesi keranjang `temp_invoice` online.
  bool get _isOfflineFirstMode {
    final state = ref.read(penjualanProvider);
    return state.offlineFirstEnabled &&
        state.deviceCode.trim().isNotEmpty &&
        _hasLocalSnapshot &&
        LocalDatabase.instance.isAvailable &&
        !_onlineCartSessionLocked &&
        state.returSource.isEmpty &&
        _activePendingOrderID == null;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _isOnline = ConnectivityService.instance.isOnline;
    _connectivitySub = ConnectivityService.instance.onStatusChanged.listen(
      (online) {
        if (mounted && _isOnline != online) {
          _setState(() => _isOnline = online);
        }
      },
    );
    _loadMinimalData().then((_) => _focusSku());
    _startShiftPolling();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _connectivitySub?.cancel();
    _shiftPollingTimer?.cancel();
    _skuController.dispose();
    _skuFocusNode.dispose();
    _memberController.dispose();
    _nominalController.dispose();
    _keteranganController.dispose();
    for (final c in _itemNotesControllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _checkShiftStillActive();
      _refreshClockStatus(resetDismissIfSevere: true);
      SyncEngine.instance.triggerSync();
    }
  }

  // Wrapper agar extension di file part lain bisa panggil setState
  // tanpa kena warning invalid_use_of_protected_member.
  void _setState(VoidCallback fn) => setState(fn);

  // ============================================================
  // NOTIFIKASI KASIR — dialog tegas untuk warning/error agar mudah
  // di-notice, toast ringan hanya untuk sukses / info singkat.
  // ============================================================
  Future<void> _showWarningAlert(
    String message, {
    String title = 'Perhatian',
  }) async {
    if (!mounted) return;
    await showPosAlert(
      context,
      title: title,
      message: message,
      type: PosAlertType.warning,
    );
  }

  Future<void> _showErrorAlert(
    String message, {
    String title = 'Gagal',
  }) async {
    if (!mounted) return;
    await showPosAlert(
      context,
      title: title,
      message: message,
      type: PosAlertType.error,
    );
  }

  void _showSuccessToast(String message) {
    if (!mounted) return;
    showPosNotice(
      context,
      message: message,
      backgroundColor: Colors.green.shade700,
      icon: Icons.check_circle_outline_rounded,
    );
  }

  void _showInfoToast(
    String message, {
    Color? backgroundColor,
    IconData icon = Icons.info_outline_rounded,
    Duration duration = const Duration(seconds: 2),
  }) {
    if (!mounted) return;
    showPosNotice(
      context,
      message: message,
      backgroundColor: backgroundColor ?? const Color(0xFF1D273B),
      icon: icon,
      duration: duration,
    );
  }

  // ============================================================
  // GUARD CART MUTATION
  // Bungkus semua operasi yang mengubah harga/temp_invoice (insert
  // produk/package, update qty, hapus item, apply/remove voucher,
  // ganti channel, recalc member) dengan flag _isCartSyncing.
  // Selama flag ini true, tombol Pending & Bayar otomatis ter-disable
  // (lihat widgets_summary.dart) — mencegah kasir menyimpan pending
  // atau bayar dengan harga yang belum sempat ter-update di server.
  //
  // Dio sudah punya connectTimeout & receiveTimeout 10 detik
  // (api_service.dart) jadi flag ini tidak akan gantung selamanya
  // walau network mati total — worst case ±10 detik lalu ter-unlock
  // otomatis via finally, walau request-nya gagal.
  // ============================================================
  Future<void> _runCartMutation(Future<void> Function() action) async {
    if (_isCartSyncing) return; // sudah ada operasi lain berjalan, abaikan
    if (mounted) _setState(() => _isCartSyncing = true);
    try {
      await action();
    } finally {
      if (mounted) _setState(() => _isCartSyncing = false);
    }
  }

  // Fokus ke field SKU TANPA membuka virtual keyboard.
  // Dipakai setelah insert produk, retrieve pending, reset transaksi, dsb.
  // Scanner fisik tidak butuh keyboard — inject langsung ke focused field.
  void _focusSku() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // Sembunyikan keyboard dulu kalau sedang terbuka
      _setState(() => _skuKeyboardVisible = false);
      _skuFocusNode.requestFocus();
      // Pastikan keyboard benar-benar tersembunyi
      SystemChannels.textInput.invokeMethod('TextInput.hide');
    });
  }

  // Fokus ke field SKU DAN buka keyboard — dipanggil saat user tap manual.
  void _focusSkuWithKeyboard() {
    _setState(() => _skuKeyboardVisible = true);
    _skuFocusNode.requestFocus();
  }

  // RESPONSIVE HELPERS
  // ============================================================
  // Breakpoint berdasarkan lebar layar (dp):
  //   ≥ 800  → tablet 8"+ landscape   → layout normal
  //   720–799 → tablet 8" portrait / 7.5"
  //   600–719 → tablet 7" landscape
  //   < 600  → tablet 7" portrait     → stacked layout
  double get _screenWidth => MediaQuery.of(context).size.width;
  bool get _isLandscape =>
      MediaQuery.of(context).orientation == Orientation.landscape;

  // _bodyHeight diisi oleh LayoutBuilder (constraints.maxHeight) pada
  // _buildSideBySideLayout / _buildStackedLayout.
  // Nilainya = tinggi setelah SafeArea + AppBar sudah dikurangi —
  // termasuk 3-button navbar (48dp) yang juga sudah dipotong SafeArea.
  // Default 480 agar helpers tidak crash sebelum LayoutBuilder pertama kali build.
  double _bodyHeight = 480;

  // Tiny: body < 500dp landscape (7" dengan 3-btn nav body ~390-530dp)
  bool get _isTinyTablet =>
      _isLandscape ? _bodyHeight < 500 : _screenWidth < 600;

  // Small: body < 620dp landscape (7–8" semua nav type)
  bool get _isSmallTablet =>
      _isLandscape ? _bodyHeight < 620 : _screenWidth < 900;

  // Compact header: aktif di semua tablet 7" landscape (body ≤ 620dp),
  // termasuk gesture nav (~560-600dp) DAN 3-button nav (~390-530dp).
  // Threshold 620 aman untuk 8"+ (body ≥ 650dp) yang tidak perlu compact.
  bool get _isCompactHeader => _isLandscape && _bodyHeight < 620;

  // Tiny header (1 baris): aktif di 7" landscape semua nav type.
  // Hanya store+channel+sku dalam 1 Row sehingga grid dapat ≥300dp
  // ruang dan muat minimal 2 baris produk.
  // Threshold 520 menangkap DPR=1 (body~472dp) dan DPR=1.5 (body~272dp).
  bool get _isHeaderTiny => _isLandscape && _bodyHeight < 520;

  /// Lebar kolom kanan (cart + summary)
  double get _rightPanelWidth {
    if (_isTinyTablet) return _screenWidth * 0.42;
    if (_isSmallTablet) return _screenWidth * 0.40;
    return _screenWidth * 0.36;
  }

  /// Padding umum untuk container (header, summary)
  EdgeInsets get _panelPadding => EdgeInsets.all(
        _isTinyTablet
            ? 6
            : _isSmallTablet
                ? 8
                : 12,
      );

  /// Padding ringkas untuk mode compact
  EdgeInsets get _compactPadding =>
      const EdgeInsets.symmetric(horizontal: 8, vertical: 4);

  /// Font size label utama (Total, store name, dsb.)
  double get _labelFontSize => _isTinyTablet
      ? 12
      : _isSmallTablet
          ? 13
          : 15;

  /// Font size sekunder (kode, harga, grey text)
  double get _smallFontSize => _isTinyTablet ? 10 : 11;

  /// Tinggi tombol aksi (BAYAR, PENDING)
  double get _buttonHeight => _isTinyTablet
      ? 34
      : _isSmallTablet
          ? 38
          : 44;

  /// Jumlah kolom pada grid gambar produk — selalu 4 kolom
  int get _gridColumns => 4;

  // ============================================================
  // BUILD
  // ============================================================
  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    // Load awal gagal total (mis. koneksi putus di tengah chain
    // cekShiftUser/getStores/getNumber/getChannels/dst) — jangan
    // render Scaffold transaksi dengan data yang setengah-setengah,
    // tampilkan layar retry yang jelas.
    if (_loadError) {
      final isShiftOffline = _loadErrorIsShiftOffline;
      return Scaffold(
        backgroundColor: const Color(0xFFF5F5F5),
        appBar: AppBar(
          backgroundColor: const Color(0xFF1D273B),
          foregroundColor: Colors.white,
          title: const Text(
            'POS Aibipi',
            style: TextStyle(fontWeight: FontWeight.bold),
          ),
          leading: IconButton(
            icon: const Icon(Icons.arrow_back),
            onPressed: _goToHome,
          ),
        ),
        body: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: isShiftOffline
                          ? Colors.orange.shade50
                          : Colors.grey.shade200,
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      isShiftOffline
                          ? Icons.wifi_off_rounded
                          : Icons.cloud_off_rounded,
                      size: 48,
                      color: isShiftOffline
                          ? Colors.orange.shade800
                          : Colors.grey.shade600,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    isShiftOffline
                        ? 'Verifikasi shift membutuhkan koneksi internet'
                        : 'Gagal memuat data transaksi',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.bold,
                      color: Color(0xFF1D273B),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    isShiftOffline
                        ? 'Untuk menjaga aturan shift aktif 1 kasir per outlet, verifikasi awal saat masuk POS wajib terhubung ke internet.\n\n'
                            'Transaksi lokal yang sudah tersimpan tetap aman dan dapat dipantau melalui Antrean Sync atau Invoice Lokal.'
                        : 'Periksa koneksi internet Anda lalu coba lagi. Anda tetap dapat membuka Antrean Sync atau Invoice Lokal di perangkat ini.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 13.5,
                      color: Colors.grey.shade700,
                      height: 1.45,
                    ),
                  ),
                  const SizedBox(height: 22),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      onPressed: _retryLoadMinimalData,
                      icon: const Icon(Icons.refresh),
                      label: const Text('Coba Lagi'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF1D273B),
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 24,
                          vertical: 12,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () {
                            Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (_) => const SyncQueueScreen(),
                              ),
                            );
                          },
                          icon: const Icon(Icons.sync_rounded, size: 18),
                          label: const Text('Antrean Sync'),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: const Color(0xFF1D273B),
                            padding: const EdgeInsets.symmetric(vertical: 11),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () {
                            Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (_) => const InvoiceListScreen(),
                              ),
                            );
                          },
                          icon: const Icon(Icons.receipt_long_outlined, size: 18),
                          label: const Text('Invoice Lokal'),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: const Color(0xFF1D273B),
                            padding: const EdgeInsets.symmetric(vertical: 11),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  TextButton(
                    onPressed: _goToHome,
                    child: const Text('Kembali ke Home'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    final state = ref.watch(penjualanProvider);
    final syncState =
        ref.watch(syncEngineStateProvider).valueOrNull ?? SyncEngine.instance.state;
    if (!syncState.authRequired && _authBannerDismissed) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _setState(() => _authBannerDismissed = false);
      });
    }

    final isNarrowAppBar = _screenWidth < 600;
    final syncChip = SyncStatusChip(
      deviceCode: state.deviceCode,
      storeId: state.storeID > 0 ? state.storeID : null,
      organisasiId: state.organisasiID > 0 ? state.organisasiID : null,
      compact: isNarrowAppBar,
      onReturned: _onReturnedFromSyncQueue,
    );

    return Scaffold(
      resizeToAvoidBottomInset: true,
      backgroundColor: const Color(0xFFF5F5F5),
      appBar: AppBar(
        backgroundColor: const Color(0xFF1D273B),
        title: isNarrowAppBar
            ? Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Flexible(
                    child: Text(
                      'POS Aibipi',
                      style: TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                        fontSize: 16,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: 6),
                  syncChip,
                ],
              )
            : const Text(
                'POS Aibipi',
                style:
                    TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
              ),
        centerTitle: !isNarrowAppBar,
        actions: [
          if (!isNarrowAppBar) ...[
            Center(child: syncChip),
            const SizedBox(width: 4),
          ],
          IconButton(
            icon: const Icon(Icons.home_outlined, color: Colors.white),
            tooltip: 'Home',
            visualDensity:
                isNarrowAppBar ? VisualDensity.compact : VisualDensity.standard,
            onPressed: () => Navigator.pushReplacement(
              context,
              MaterialPageRoute(builder: (_) => const HomeScreen()),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.receipt, color: Colors.white),
            tooltip: 'Invoice List',
            visualDensity:
                isNarrowAppBar ? VisualDensity.compact : VisualDensity.standard,
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const InvoiceListScreen()),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.folder_open, color: Colors.white),
            tooltip: 'Retrieve Order',
            visualDensity:
                isNarrowAppBar ? VisualDensity.compact : VisualDensity.standard,
            onPressed: _showRetrieveDialog,
          ),
          IconButton(
            icon: const Icon(Icons.print, color: Colors.white),
            visualDensity:
                isNarrowAppBar ? VisualDensity.compact : VisualDensity.standard,
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const PrinterScreen()),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.lock_clock, color: Colors.orange),
            tooltip: 'Tutup Shift',
            visualDensity:
                isNarrowAppBar ? VisualDensity.compact : VisualDensity.standard,
            onPressed: _tutupShift,
          ),
          IconButton(
            icon: const Icon(Icons.logout, color: Colors.white),
            visualDensity:
                isNarrowAppBar ? VisualDensity.compact : VisualDensity.standard,
            onPressed: _logout,
          ),
        ],
      ),
      body: SafeArea(
        // SafeArea memastikan konten tidak tertutup navbar/status bar
        // di semua orientasi dan semua jenis navigation (3-button maupun gesture)
        child: Column(
          children: [
            // ── Banner re-login halus saat token SyncEngine expired ──
            // Tidak memaksa logout / menghapus SQLite — kasir bisa lanjut
            // transaksi lokal dan login ulang kapan siap agar sync berlanjut.
            if (syncState.authRequired && !_authBannerDismissed)
              MaterialBanner(
                backgroundColor: const Color(0xFFFDECEA),
                leading: Icon(
                  Icons.lock_clock_outlined,
                  color: Colors.red.shade800,
                ),
                content: Text(
                  'Sesi login berakhir — transaksi lokal tetap tersimpan aman'
                  '${syncState.totalPendingOutbox > 0 ? ' (${syncState.totalPendingOutbox} antrean)' : ''}. '
                  'Login ulang untuk melanjutkan sinkronisasi.',
                  style: TextStyle(color: Colors.red.shade900, fontSize: 13),
                ),
                actions: [
                  TextButton(
                    onPressed: () =>
                        setState(() => _authBannerDismissed = true),
                    child: Text(
                      'Nanti',
                      style: TextStyle(color: Colors.red.shade800),
                    ),
                  ),
                  TextButton(
                    onPressed: () {
                      Navigator.push(
                        context,
                        MaterialPageRoute(builder: (_) => const LoginScreen()),
                      );
                    },
                    child: Text(
                      'Login Ulang',
                      style: TextStyle(
                        color: Colors.red.shade900,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ],
              ),
            // ── Banner Clock Skew (Phase 5) ──
            if (_clockStatus != null &&
                _clockStatus!.hasWarning &&
                !_clockBannerDismissed)
              MaterialBanner(
                backgroundColor: _clockStatus!.isSevere
                    ? const Color(0xFFFDECEA)
                    : const Color(0xFFFFF8E1),
                leading: Icon(
                  Icons.schedule_rounded,
                  color: _clockStatus!.isSevere
                      ? Colors.red.shade800
                      : Colors.amber.shade900,
                ),
                content: Text(
                  _clockStatus!.message,
                  style: TextStyle(
                    color: _clockStatus!.isSevere
                        ? Colors.red.shade900
                        : Colors.amber.shade900,
                    fontSize: 12.5,
                    fontWeight: _clockStatus!.isSevere
                        ? FontWeight.w600
                        : FontWeight.normal,
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: () =>
                        setState(() => _clockBannerDismissed = true),
                    child: Text(
                      'Tutup',
                      style: TextStyle(
                        color: _clockStatus!.isSevere
                            ? Colors.red.shade800
                            : Colors.amber.shade900,
                      ),
                    ),
                  ),
                ],
              ),
            // ── Banner Snapshot Lokal Fallback saat sinyal lemah (Phase 5) ──
            if (_snapshotFallbackBannerMessage != null &&
                !_snapshotBannerDismissed)
              MaterialBanner(
                backgroundColor: const Color(0xFFE8F4FD),
                leading: Icon(
                  Icons.cloud_off_outlined,
                  color: Colors.blue.shade800,
                ),
                content: Text(
                  _snapshotFallbackBannerMessage!,
                  style: TextStyle(color: Colors.blue.shade900, fontSize: 12.5),
                ),
                actions: [
                  TextButton(
                    onPressed: _isRefreshingSnapshotBanner
                        ? null
                        : _retryRefreshMasterBanner,
                    child: Text(
                      _isRefreshingSnapshotBanner ? 'Menyegarkan...' : 'Refresh',
                      style: TextStyle(
                        color: Colors.blue.shade900,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: () =>
                        setState(() => _snapshotBannerDismissed = true),
                    child: Text(
                      'Tutup',
                      style: TextStyle(color: Colors.blue.shade800),
                    ),
                  ),
                ],
              ),
            // ── Banner WA disconnect — hanya muncul kalau WA aktif
            // tapi server WA belum dikonfigurasi, dan belum di-dismiss
            if (_waDisconnected == 1 && !_waBannerDismissed)
              MaterialBanner(
                backgroundColor: const Color(0xFFFFF3CD),
                leading: const Icon(
                  Icons.warning_amber_rounded,
                  color: Color(0xFF856404),
                ),
                content: const Text(
                  'Server WA tidak tersambung. Atur di menu Pengaturan.',
                  style: TextStyle(color: Color(0xFF856404), fontSize: 13),
                ),
                actions: [
                  TextButton(
                    onPressed: () => setState(() => _waBannerDismissed = true),
                    child: const Text(
                      'Tutup',
                      style: TextStyle(color: Color(0xFF856404)),
                    ),
                  ),
                ],
              ),
            // ── Layout utama ─────────────────────────────────────
            Expanded(
              child: _isLandscape
                  // ── LAYOUT SIDE-BY-SIDE (landscape) ─────────────────
                  ? _buildSideBySideLayout(state)
                  // ── LAYOUT STACKED (portrait) ────────────────────────
                  : _buildStackedLayout(state),
            ),
          ],
        ),
      ),
    );
  }

  // ============================================================
  // HEADER (store info, channel, member, sku search)
  // Mode compact: aktif di landscape kecil/sedang — field di susun
  // horizontal 2-kolom agar tinggi header ≤ ~140dp
  // ============================================================
}

// ============================================================
// _BukaShiftButton — tombol dengan loading state sendiri
// Dipakai di dalam _showBukaShiftSheet (bottom sheet).
// ============================================================
class _BukaShiftButton extends StatefulWidget {
  final String token;
  final int storeID;
  final int organisasiID;
  final int userID;
  final TextEditingController modalController;
  final void Function(int shiftID) onSuccess;

  const _BukaShiftButton({
    required this.token,
    required this.storeID,
    required this.organisasiID,
    required this.userID,
    required this.modalController,
    required this.onSuccess,
  });

  @override
  State<_BukaShiftButton> createState() => _BukaShiftButtonState();
}

class _BukaShiftButtonState extends State<_BukaShiftButton> {
  bool _isLoading = false;

  @override
  Widget build(BuildContext context) {
    return ElevatedButton(
      onPressed: _isLoading ? null : _handleTap,
      style: ElevatedButton.styleFrom(
        backgroundColor: const Color(0xFF1D273B),
        minimumSize: const Size.fromHeight(48),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      ),
      child: _isLoading
          ? const SizedBox(
              height: 20,
              width: 20,
              child: CircularProgressIndicator(
                color: Colors.white,
                strokeWidth: 2,
              ),
            )
          : const Text(
              'Buka Shift',
              style: TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.bold,
                fontSize: 15,
              ),
            ),
    );
  }

  Future<void> _handleTap() async {
    setState(() => _isLoading = true);

    final modal = _parseModalKasir(widget.modalController.text);

    final shiftID = await ShiftService.bukaShift(
      token: widget.token,
      storeID: widget.storeID,
      organisasiID: widget.organisasiID,
      userID: widget.userID,
      modalKasir: modal,
    );

    if (!mounted) return;

    if (shiftID == 0) {
      setState(() => _isLoading = false);
      await showPosAlert(
        context,
        title: 'Gagal Buka Shift',
        message: 'Gagal membuka shift. Silakan coba lagi.',
        type: PosAlertType.error,
      );
    } else {
      widget.onSuccess(shiftID);
    }
  }
}
