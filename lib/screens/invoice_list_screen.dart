import 'dart:async';
import 'package:flutter/material.dart';
import '../local/local_database.dart';
import '../local/master_sync_service.dart';
import '../local/offline_checkout_service.dart';
import '../services/session_service.dart';
import '../services/order_service.dart';
import '../services/pos_data_service.dart';
import '../services/store_service.dart';
import '../services/shift_service.dart';
import '../utils/access_control.dart';
import '../utils/currency_format.dart';
import '../utils/printer_helper.dart';
import '../widgets/send_invoice_email_dialog.dart';

class InvoiceListScreen extends StatefulWidget {
  // Filter awal opsional — dipakai saat masuk dari laporan lain
  // (mis. tap baris "Transaksi" di laporan Channel Terjual), supaya
  // list langsung tampil ter-filter tanpa user perlu set ulang.
  final int? initialChannelId;
  final String? initialChannelName;
  final String? initialCaraBayarName;
  final int? initialStoreId;
  final String? initialStoreName;
  final DateTime? initialDateFrom;
  final DateTime? initialDateTo;

  const InvoiceListScreen({
    super.key,
    this.initialChannelId,
    this.initialChannelName,
    this.initialCaraBayarName,
    this.initialStoreId,
    this.initialStoreName,
    this.initialDateFrom,
    this.initialDateTo,
  });

  @override
  State<InvoiceListScreen> createState() => _InvoiceListScreenState();
}

class _InvoiceListScreenState extends State<InvoiceListScreen> {
  int _userID = 0;
  int _organisasiID = 0;

  // Store aktif shift — HANYA untuk filter invoice & isFnB.
  // TIDAK dipakai sebagai sumber data header struk cetak.
  int _activeStoreID = 0;
  bool _isFnB = false;
  bool _isLoading = true;
  bool _accessDenied = false;
  DateTime _dateFrom = DateTime.now();
  DateTime _dateTo = DateTime.now();
  List<Map<String, dynamic>> _invoices = [];

  // ── Filter cara bayar ────────────────────────────────────────
  String? _selectedCaraBayar; // null = semua
  List<String> _caraBayarOptions = [];

  // ── Filter channel ────────────────────────────────────────────
  int? _selectedChannelId; // null = semua
  String? _selectedChannelName;
  List<Map<String, dynamic>> _channelOptions = []; // [{id, nama}]

  // ── Filter outlet/store ─────────────────────────────────────────
  int? _selectedStoreId; // null = semua outlet
  String? _selectedStoreName;
  List<Map<String, dynamic>> _storeOptions = []; // [{id, nama}] — diambil dari getStores

  List<Map<String, dynamic>> _baseInvoices = [];
  List<Map<String, dynamic>> _cloudInvoicesCache = [];
  Timer? _searchDebounce;
  bool _isSearchingServer = false;
  String? _cloudError;
  int _serverPage = 1;
  bool _serverHasMore = false;
  bool _isLoadingMoreServer = false;
  static const int _serverPageSize = 100;
  static const int _maxDateRangeDays = 93;

  // ── Filter search (baru) — cari no invoice / customer / kasir ──
  final TextEditingController _searchCtrl = TextEditingController();
  String _searchQuery = '';

  // ── Pagination (baru) ────────────────────────────────────────
  int _currentPage = 0; // 0-based
  int _pageSize = 10;
  static const List<int> _pageSizeOptions = [10, 25, 50, 100];

  List<Map<String, dynamic>> get _filteredInvoices {
    final query = _searchQuery.trim().toLowerCase();
    return _invoices.where((inv) {
      final matchCaraBayar = _selectedCaraBayar == null ||
          inv['cara_bayar'] == _selectedCaraBayar;
      final matchChannel = _selectedChannelId == null ||
          inv['channel_id'] == _selectedChannelId;
      final matchStore = _selectedStoreId == null ||
          inv['store_id'] == _selectedStoreId;
      if (!matchCaraBayar || !matchChannel || !matchStore) return false;
      if (query.isEmpty) return true;
      final kode = (inv['kode'] ?? '').toString().toLowerCase();
      final member = (inv['member'] ?? '').toString().toLowerCase();
      final kasir = (inv['kasir'] ?? '').toString().toLowerCase();
      return kode.contains(query) ||
          member.contains(query) ||
          kasir.contains(query);
    }).toList();
  }

  // ── Slice halaman berjalan dari hasil filter ────────────────
  List<Map<String, dynamic>> get _pagedInvoices {
    final filtered = _filteredInvoices;
    final start = _currentPage * _pageSize;
    if (start >= filtered.length) return [];
    final end = (start + _pageSize) > filtered.length
        ? filtered.length
        : start + _pageSize;
    return filtered.sublist(start, end);
  }

  bool get _hasActiveFilter {
    final today = DateTime.now();
    final isDefaultDate = _dateFrom.year == today.year &&
        _dateFrom.month == today.month &&
        _dateFrom.day == today.day &&
        _dateTo.year == today.year &&
        _dateTo.month == today.month &&
        _dateTo.day == today.day;
    return !isDefaultDate ||
        _selectedCaraBayar != null ||
        _selectedChannelId != null ||
        _selectedStoreId != null ||
        _searchQuery.trim().isNotEmpty;
  }

  @override
  void initState() {
    super.initState();
    // Terapkan filter awal (dari laporan Channel Terjual) sebelum load.
    if (widget.initialDateFrom != null) _dateFrom = widget.initialDateFrom!;
    if (widget.initialDateTo != null) _dateTo = widget.initialDateTo!;
    if (widget.initialChannelId != null) {
      _selectedChannelId = widget.initialChannelId;
      _selectedChannelName = widget.initialChannelName;
    }
    if (widget.initialCaraBayarName != null) {
      _selectedCaraBayar = widget.initialCaraBayarName;
    }
    if (widget.initialStoreId != null) {
      _selectedStoreId = widget.initialStoreId;
      _selectedStoreName = widget.initialStoreName;
    }
    _searchCtrl.addListener(() {
      _onSearchChanged(_searchCtrl.text);
    });
    _loadData();
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadData() async {
    try {
      final session = await SessionService.getSession();
      final menus = List<String>.from(session['menus'] ?? []);
      if (!AccessControl.hasInvoiceAccess(menus, sessionLoaded: true)) {
        if (mounted) {
          setState(() {
            _accessDenied = true;
            _isLoading = false;
          });
        }
        return;
      }
      _userID = session['user_id'] ?? 0;

      // 1. Ambil daftar store yang accessible (fallback cache lokal saat offline)
      List<Map<String, dynamic>> stores = [];
      try {
        stores = await StoreService.getStores(userId: _userID);
      } catch (_) {}

      if (stores.isEmpty) {
        final db = await LocalDatabase.instance.ensureInitialized();
        if (db != null) {
          final localStoreRows = await db.query('local_stores', orderBy: 'nama ASC');
          stores = localStoreRows
              .map((r) => {
                    'id': r['store_id'],
                    'nama': r['nama'] ?? '',
                    'kode': r['kode'] ?? '',
                  })
              .toList();
        }
      }
      _storeOptions = stores;

      if (stores.isNotEmpty) {
        _activeStoreID =
            int.tryParse(stores.first['id']?.toString() ?? '') ?? 0;

        try {
          final orgData = await StoreService.getOrganisasiId(_activeStoreID);
          _organisasiID = orgData['organisasi_id'] ?? 0;
          _isFnB = orgData['is_fnb'] == true;
        } catch (_) {
          final localCfg =
              await MasterSyncService.getLocalStoreConfig(_activeStoreID);
          if (localCfg != null) {
            _organisasiID = (localCfg['organisasi_id'] as num?)?.toInt() ?? 0;
            _isFnB = ((localCfg['is_fnb'] as num?)?.toInt() ?? 0) == 1;
          }
        }
      }

      // 2. Cek shift aktif user — override activeStoreID & organisasiID
      //    untuk keperluan FILTER INVOICE saja.
      try {
        final shiftData = await ShiftService.cekShiftUser(userId: _userID);
        if (!ShiftService.isShiftUserCheckFailed(shiftData) &&
            shiftData['has_shift'] == true) {
          _activeStoreID = shiftData['store_id'] ?? _activeStoreID;
          _organisasiID = shiftData['organisasi_id'] ?? _organisasiID;
          _isFnB = shiftData['is_fnb'] == true;
        }
      } catch (_) {}

      await _loadInvoices();
      if (mounted) setState(() => _isLoading = false);
    } catch (e, stack) {
      debugPrint('ERROR _loadData: $e');
      debugPrint('STACK: $stack');
      if (mounted) setState(() => _isLoading = false);
    }
  }

  /// F2-1 Hybrid Loader: gabungkan `local_invoices` SQLite + API `getInvoiceList`
  /// dengan deduplikasi by `server_kode` / `printed_kode`, sehingga tetap bisa
  /// dibuka & reprint saat offline.
  Future<List<Map<String, dynamic>>> _loadLocalInvoicesForRange(
    String dateFrom,
    String dateTo,
  ) async {
    try {
      final db = await LocalDatabase.instance.ensureInitialized();
      if (db == null) return const [];
      final session = await SessionService.getSession();
      final kasirNama = (session['nama'] ?? '').toString();

      final storeNameById = <int, String>{
        for (final s in _storeOptions)
          (int.tryParse(s['id']?.toString() ?? '') ?? 0):
              (s['nama'] ?? '').toString(),
      };

      final rows = await db.rawQuery('''
        SELECT * FROM local_invoices
        WHERE substr(device_created_at, 1, 10) >= ?
          AND substr(device_created_at, 1, 10) <= ?
        ORDER BY device_created_at_ms DESC
        LIMIT 200
      ''', [dateFrom, dateTo]);

      return rows.map((r) {
        final localId = (r['local_id'] as num?)?.toInt() ?? 0;
        final srvId = (r['server_invoice_id'] as num?)?.toInt() ?? 0;
        final printed = (r['printed_kode'] ?? '').toString();
        final serverKode = (r['server_kode'] ?? '').toString().trim();
        final displayKode = serverKode.isNotEmpty ? serverKode : printed;
        final stId = (r['store_id'] as num?)?.toInt() ?? 0;
        final syncStatus = (r['sync_status'] ?? 'pending').toString();
        final createdStr = (r['device_created_at'] ?? '').toString();
        final tgl = createdStr.length >= 10 ? createdStr.substring(0, 10) : dateFrom;

        return <String, dynamic>{
          'id': srvId,
          'local_id': localId,
          'client_tx_uuid': (r['client_tx_uuid'] ?? '').toString(),
          'is_local_only': srvId <= 0,
          'sync_status': syncStatus,
          'printed_kode': printed,
          'server_kode': serverKode,
          'kode': displayKode,
          'tanggal': tgl,
          'created_date': createdStr,
          'store_id': stId,
          'store': storeNameById[stId] ?? 'Outlet #$stId',
          'channel_id': (r['sales_tipe_id'] as num?)?.toInt() ?? 0,
          'sales_tipe': (r['sales_tipe_nama'] ?? '').toString(),
          'cara_bayar': (r['cara_bayar_nama'] ?? '').toString(),
          'dim_bp_id': (r['member_id'] as num?)?.toInt() ?? 0,
          'member': (r['member_nama'] ?? '').toString(),
          'member_email': (r['member_email'] ?? '').toString(),
          'kasir': kasirNama,
          'gross': (r['gross'] as num?)?.toDouble() ?? 0.0,
          'diskon': (r['diskon'] as num?)?.toDouble() ?? 0.0,
          'ongkir': (r['ongkir'] as num?)?.toDouble() ?? 0.0,
          'total': (r['total'] as num?)?.toDouble() ?? 0.0,
          'bayar': (r['nominal_bayar'] as num?)?.toDouble() ?? 0.0,
          'kembalian': (r['kembalian'] as num?)?.toDouble() ?? 0.0,
          'voucher_kode': (r['voucher_kode'] ?? '').toString(),
          'keterangan': (r['keterangan'] ?? '').toString(),
          'point_earned': (r['server_earn_points'] as num?)?.toInt() ??
              (r['estimated_earn_points'] as num?)?.toInt() ??
              0,
          'point_redeemed': (r['redeem_points'] as num?)?.toInt() ?? 0,
          'status': '',
        };
      }).toList();
    } catch (_) {
      return const [];
    }
  }

  Future<void> _loadInvoices({bool append = false}) async {
    final dateFrom = _dateFrom.toIso8601String().substring(0, 10);
    final dateTo = _dateTo.toIso8601String().substring(0, 10);

    if (append) {
      if (_isLoadingMoreServer || !_serverHasMore) return;
      if (mounted) setState(() => _isLoadingMoreServer = true);
    }

    final targetPage = append ? (_serverPage + 1) : 1;
    final cloudRes = await OrderService.getInvoicesResult(
      userId: _userID,
      organisasiId: _organisasiID,
      storeId: _selectedStoreId,
      dateFrom: dateFrom,
      dateTo: dateTo,
      page: targetPage,
      perPage: _serverPageSize,
    );

    if (append) {
      if (!mounted) return;
      if (cloudRes.success) {
        final existingIds = <String>{
          for (final c in _cloudInvoicesCache)
            (c['kode'] ?? c['id'] ?? '').toString(),
        };
        final added = cloudRes.data
            .where((c) => !existingIds.contains((c['kode'] ?? c['id'] ?? '').toString()))
            .toList();
        _cloudInvoicesCache = [..._cloudInvoicesCache, ...added];
        _serverPage = targetPage;
        _serverHasMore = cloudRes.pagination?.hasMore ?? false;
      } else {
        setState(() {
          _isLoadingMoreServer = false;
          _cloudError = cloudRes.message ?? 'Gagal memuat halaman berikutnya.';
        });
        return;
      }
    } else {
      if (cloudRes.success) {
        _cloudInvoicesCache = List<Map<String, dynamic>>.from(cloudRes.data);
        _serverPage = targetPage;
        _serverHasMore = cloudRes.pagination?.hasMore ?? false;
      } else {
        _cloudInvoicesCache = [];
        _serverPage = 1;
        _serverHasMore = false;
      }
    }

    final cloudInvoices = _cloudInvoicesCache;
    final localInvoices = await _loadLocalInvoicesForRange(dateFrom, dateTo);

    // Dedup: bila kode invoice lokal sudah ada di cloudInvoices, pertahankan
    // baris cloud (lengkap dengan status void/dll) sambil menempelkan sync_status
    // bila ada warning/rename. Baris lokal yang belum ada di cloud ditaruh di atas.
    final cloudByKode = <String, Map<String, dynamic>>{};
    for (final c in cloudInvoices) {
      final k = (c['kode'] ?? '').toString().trim();
      if (k.isNotEmpty) cloudByKode[k] = c;
    }

    final merged = <Map<String, dynamic>>[];
    for (final loc in localInvoices) {
      final srvKode = (loc['server_kode'] ?? '').toString().trim();
      final prtKode = (loc['printed_kode'] ?? '').toString().trim();
      final match = cloudByKode[srvKode] ?? cloudByKode[prtKode];
      if (match != null) {
        if ((loc['sync_status'] ?? '') == 'synced_with_warning') {
          match['sync_status'] = 'synced_with_warning';
        }
        match['local_id'] = loc['local_id'];
        match['client_tx_uuid'] = loc['client_tx_uuid'];
      } else {
        merged.add(loc);
      }
    }
    merged.addAll(cloudInvoices);
    final invoices = merged;

    if (!mounted) return;

    setState(() {
      _isLoadingMoreServer = false;
      _cloudError = cloudRes.success
          ? null
          : (cloudRes.message ?? 'Gagal memuat data invoice dari server.');
      _baseInvoices = invoices;
      _invoices = invoices;
      if (!append) _currentPage = 0;
      // Rebuild unique cara_bayar list dari data baru
      final options = _invoices
          .map((inv) => (inv['cara_bayar'] ?? '').toString().trim())
          .where((v) => v.isNotEmpty)
          .toSet()
          .toList()
        ..sort();
      _caraBayarOptions = options;
      // Reset pilihan kalau sudah tidak ada di list baru
      if (_selectedCaraBayar != null &&
          !_caraBayarOptions.contains(_selectedCaraBayar)) {
        _selectedCaraBayar = null;
      }

      // Rebuild unique channel list dari data baru (unik per channel_id)
      final channelMap = <int, String>{};
      for (final inv in _invoices) {
        final id = inv['channel_id'] as int? ?? 0;
        final nama = (inv['sales_tipe'] ?? '').toString().trim();
        if (id > 0 && nama.isNotEmpty) channelMap[id] = nama;
      }
      _channelOptions = channelMap.entries
          .map((e) => {'id': e.key, 'nama': e.value})
          .toList()
        ..sort((a, b) =>
            (a['nama'] as String).compareTo(b['nama'] as String));
      // Reset pilihan kalau sudah tidak ada di list baru
      if (_selectedChannelId != null &&
          !channelMap.containsKey(_selectedChannelId)) {
        _selectedChannelId = null;
        _selectedChannelName = null;
      } else if (_selectedChannelId != null) {
        _selectedChannelName = channelMap[_selectedChannelId];
      }
    });
  }

  // ── Smart Search: Cari lokal dulu, jika tidak ada langsung cari ke server (global) ──
  void _onSearchChanged(String value) {
    final query = value.trim();
    if (query == _searchQuery && query.isNotEmpty) return;

    setState(() {
      _searchQuery = query;
      _currentPage = 0;
    });

    _searchDebounce?.cancel();

    if (query.isEmpty) {
      if (_invoices != _baseInvoices) {
        setState(() {
          _invoices = List.from(_baseInvoices);
        });
      }
      return;
    }

    // 1. Cek apakah invoice cocok di data lokal yang sudah dimuat (_baseInvoices)
    final lower = query.toLowerCase();
    final localMatches = _baseInvoices.where((inv) {
      final kode = (inv['kode'] ?? '').toString().toLowerCase();
      final member = (inv['member'] ?? '').toString().toLowerCase();
      final kasir = (inv['kasir'] ?? '').toString().toLowerCase();
      return kode.contains(lower) ||
          member.contains(lower) ||
          kasir.contains(lower);
    }).toList();

    if (localMatches.isNotEmpty) {
      // Ada di data lokal, tampilkan
      if (_invoices != _baseInvoices) {
        setState(() {
          _invoices = List.from(_baseInvoices);
        });
      }
    } else {
      // Tidak ditemukan di data lokal, jadwalkan pencarian global ke server (debounce 500ms)
      _searchDebounce = Timer(const Duration(milliseconds: 500), () {
        _searchServer(query);
      });
    }
  }

  Future<void> _searchServer(String query) async {
    _searchDebounce?.cancel();
    final q = query.trim();
    if (q.isEmpty) {
      setState(() {
        _invoices = List.from(_baseInvoices);
      });
      return;
    }

    setState(() => _isSearchingServer = true);

    final dateFrom = _dateFrom.toIso8601String().substring(0, 10);
    final dateTo = _dateTo.toIso8601String().substring(0, 10);

    try {
      final res = await OrderService.getInvoicesResult(
        userId: _userID,
        organisasiId: _organisasiID,
        storeId: _selectedStoreId,
        dateFrom: dateFrom,
        dateTo: dateTo,
        search: q,
        page: 1,
        perPage: _serverPageSize,
      );

      if (!mounted) return;

      if (!res.success) {
        setState(() {
          _isSearchingServer = false;
          _cloudError = res.message ?? 'Gagal mencari invoice di server.';
        });
        return;
      }

      setState(() {
        _isSearchingServer = false;
        _cloudError = null;
        _invoices = res.data;
        _currentPage = 0;
      });
    } catch (e) {
      debugPrint('ERROR _searchServer: $e');
      if (!mounted) return;
      setState(() {
        _isSearchingServer = false;
        _cloudError = 'Gagal mencari invoice di server.';
      });
    }
  }

  Future<void> _pickDateRange() async {
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2024),
      lastDate: DateTime.now(),
      initialDateRange: DateTimeRange(
        start: _dateFrom,
        end: _dateTo,
      ),
      builder: (context, child) => Theme(
        data: ThemeData(
          colorScheme: const ColorScheme.light(
            primary: Color(0xFF1D273B),
          ),
        ),
        child: child!,
      ),
    );
    if (picked != null) {
      if (picked.end.difference(picked.start).inDays > _maxDateRangeDays) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'Rentang tanggal invoice maksimal 93 hari (3 bulan). Gunakan kolom pencarian untuk invoice lebih lama.',
              ),
              backgroundColor: Colors.orange,
            ),
          );
        }
        return;
      }
      setState(() {
        _dateFrom = picked.start;
        _dateTo = picked.end;
      });
      await _loadInvoices();
    }
  }

  // ── Pastikan printer terkoneksi ke printer terpilih (F3-5) ───
  Future<bool> _ensurePrinterConnected() async {
    final res = await PrinterHelper.ensureSavedPrinterConnected();
    if (res.connected) return true;
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            res.errorMessage ?? 'Belum ada printer. Buka Pengaturan Printer.',
          ),
          backgroundColor: Colors.orange,
        ),
      );
    }
    return false;
  }

  // ── Hit API trackPrintResult (F3-6: jujur saat gagal, tanpa sukses palsu 1) ──
  Future<TrackPrintResult> _trackPrint(String kode) async {
    return await OrderService.trackPrintResult(kode);
  }

  // ── Ambil items + keterangan transaksi dari API ─────────────
  Future<Map<String, dynamic>> _fetchItems(int invoiceId) async {
    return await OrderService.getInvoiceDetail(invoiceId);
  }

  // ── Fetch store data berdasarkan store_id invoice ────────────
  //
  // PENTING: method ini sengaja menerima store_id dari invoice,
  // bukan dari _activeStoreID. Ini memastikan header struk selalu
  // menampilkan nama/alamat/logo store tempat transaksi terjadi,
  // tidak peduli user sedang open shift di store mana.
  Future<Map<String, dynamic>> _fetchStoreData(int storeId) async {
    try {
      return await StoreService.getStoreData(storeId);
    } catch (_) {
      return {};
    }
  }

  // ── ENTRY POINT print dari list ──────────────────────────────
  //
  // Untuk FnB → tampilkan bottom sheet pilih Customer/Kitchen/Keduanya
  // Untuk non-FnB → langsung print customer
  Future<void> _handlePrint(Map<String, dynamic> invoice) async {
    if (_isFnB) {
      await _showReprintSheet(invoice);
    } else {
      await _doPrint(invoice, printCustomer: true, printKitchen: false);
    }
  }

  // ── Bottom sheet pilihan reprint untuk FnB ───────────────────
  Future<void> _showReprintSheet(Map<String, dynamic> invoice) async {
    await showModalBottomSheet(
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
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                child: Text(
                  'Print Ulang — ${invoice['kode']}',
                  style: const TextStyle(
                      fontWeight: FontWeight.bold, fontSize: 15),
                ),
              ),
              const Divider(),
              // Pilihan
              ListTile(
                leading:
                    const Icon(Icons.receipt_long, color: Color(0xFF1D273B)),
                title: const Text('Customer Copy'),
                subtitle: const Text('Struk untuk pelanggan'),
                onTap: () {
                  Navigator.pop(ctx);
                  _doPrint(invoice, printCustomer: true, printKitchen: false);
                },
              ),
              ListTile(
                leading: const Icon(Icons.kitchen, color: Colors.orange),
                title: const Text('Kitchen Copy'),
                subtitle: const Text('Struk untuk dapur'),
                onTap: () {
                  Navigator.pop(ctx);
                  _doPrint(invoice, printCustomer: false, printKitchen: true);
                },
              ),
              ListTile(
                leading: const Icon(Icons.print_rounded, color: Colors.green),
                title: const Text('Customer + Kitchen'),
                subtitle: const Text('Print dua-duanya'),
                onTap: () {
                  Navigator.pop(ctx);
                  _doPrint(invoice, printCustomer: true, printKitchen: true);
                },
              ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }

  // ── Eksekusi print sesungguhnya ──────────────────────────────
  //
  // [printCustomer] — cetak customer copy
  // [printKitchen]  — cetak kitchen copy
  //
  // FIX BUG: store data (nama, alamat, logo, npwp, dll) di-fetch
  // berdasarkan store_id yang ada di dalam data invoice itu sendiri,
  // bukan dari _activeStoreID (yang bisa ter-override oleh shift user
  // di store berbeda). Dengan begitu struk selalu menampilkan outlet
  // yang benar meskipun user sedang open shift di outlet lain.
  Future<void> _doPrint(
    Map<String, dynamic> invoice, {
    required bool printCustomer,
    required bool printKitchen,
  }) async {
    try {
      // 1. Pastikan printer terkoneksi
      final connected = await _ensurePrinterConnected();
      if (!connected) return;

      // 2. Ambil store_id dari invoice — ini yang BENAR untuk header struk
      final invoiceStoreId = invoice['store_id'] as int? ?? _activeStoreID;
      final isLocalOnly =
          invoice['is_local_only'] == true || ((invoice['id'] as int?) ?? 0) <= 0;
      final localId = (invoice['local_id'] as num?)?.toInt() ?? 0;

      late List<Map<String, dynamic>> items;
      late String keteranganTrx;
      late double detailOngkir;
      Map<String, dynamic>? loyaltySummary;
      late int copyCount;
      late Map<String, dynamic> storeData;

      if (isLocalOnly && localId > 0) {
        // Reprint 100% offline dari SQLite lokal
        items = await OfflineCheckoutService.getLocalInvoiceItems(localId);
        keteranganTrx = (invoice['keterangan'] ?? '').toString();
        detailOngkir = (invoice['ongkir'] as num?)?.toDouble() ?? 0;
        copyCount = 2;
        storeData =
            (await MasterSyncService.getLocalStoreConfig(invoiceStoreId)) ??
                await _fetchStoreData(invoiceStoreId);
        unawaited(OfflineCheckoutService.enqueuePrintLog(
          localInvoiceId: localId,
          clientTxUuid: (invoice['client_tx_uuid'] ?? '').toString(),
          storeId: invoiceStoreId,
          organisasiId: _organisasiID,
          userId: _userID,
          printType: (printCustomer && printKitchen)
              ? 'both'
              : (printKitchen ? 'kitchen' : 'customer'),
        ));
      } else {
        // 3. Fetch items, trackPrintResult, dan store data secara paralel (jalur cloud)
        final results = await Future.wait([
          _fetchItems(invoice['id'] as int),
          _trackPrint(invoice['kode']),
          _fetchStoreData(invoiceStoreId),
        ]);

        final fetchResult = results[0] as Map<String, dynamic>;
        items = fetchResult['items'] as List<Map<String, dynamic>>;
        keteranganTrx = fetchResult['keterangan'] as String;
        detailOngkir = (fetchResult['ongkir'] as num?)?.toDouble() ??
            (invoice['ongkir'] as num?)?.toDouble() ??
            0;
        loyaltySummary =
            fetchResult['loyalty_summary'] as Map<String, dynamic>?;
        final trackRes = results[1] as TrackPrintResult;
        if (!trackRes.success && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                trackRes.message ??
                    'Catatan: log jumlah cetak gagal tercatat di server.',
              ),
              backgroundColor: Colors.orange.shade800,
              duration: const Duration(seconds: 3),
            ),
          );
        }
        final rawCount = trackRes.count ?? 2;
        copyCount = rawCount < 2 ? 2 : rawCount;
        storeData = results[2] as Map<String, dynamic>;
      }

      final showLoyalty = loyaltySummary != null &&
          (loyaltySummary['show_loyalty'] == true ||
              loyaltySummary['show_loyalty'] == 1);
      final pointRedeemed =
          (loyaltySummary?['point_redeemed'] as num?)?.toInt() ?? 0;
      final pointDiscount =
          (loyaltySummary?['point_discount'] as num?)?.toDouble() ?? 0;
      final pointEarned =
          (loyaltySummary?['point_earned'] as num?)?.toInt() ?? 0;
      final activePoints =
          (loyaltySummary?['active_points'] as num?)?.toInt() ?? 0;
      final loyaltyStatusNote =
          (loyaltySummary?['status_note'] ?? '').toString().trim();

      // 4. Store data dari invoice — BUKAN dari shift user
      final storeName = invoice['store']?.toString() ?? '';
      final storeAddress = storeData['alamat']?.toString() ?? '';
      final storeNpwp = storeData['npwp']?.toString() ?? '';
      final invoiceNote = storeData['invoice_note']?.toString() ?? '';
      final logoFileName = storeData['logo_file_name']?.toString() ?? '';
      final logoUrl = storeData['logo_url']?.toString() ?? '';

      // 5. Waktu transaksi
      final tanggal = invoice['tanggal'].toString().length >= 16
          ? invoice['tanggal'].toString().substring(0, 16)
          : invoice['tanggal'].toString();

      final createdDateRaw = invoice['created_date']?.toString() ?? '';
      final jamTransaksi = createdDateRaw.length >= 16
          ? createdDateRaw.substring(11, 16)
          : (createdDateRaw.length >= 13 ? createdDateRaw.substring(11) : '');

      // 6. Print customer copy
      if (printCustomer) {
        await PrinterHelper.printInvoice(
          storeName: storeName,
          storeAddress: storeAddress,
          npwp: storeNpwp,
          invoiceNote: invoiceNote,
          invoiceNumber: invoice['kode'],
          tanggal: tanggal,
          kasir: invoice['kasir'] ?? '',
          memberNama: invoice['member'] ?? '',
          items: items,
          gross: (invoice['gross'] as num).toDouble(),
          diskon: (invoice['diskon'] as num).toDouble(),
          // total dari server sudah termasuk ongkir; baris Ongkir di struk
          // hanya tampil bila > 0
          total: (invoice['total'] as num).toDouble(),
          ongkir: detailOngkir,
          dpp: 0,
          pajak: 0,
          caraBayar: invoice['cara_bayar'] ?? '',
          nominalBayar: (invoice['bayar'] as num).toDouble(),
          kembalian: (invoice['kembalian'] as num).toDouble(),
          voucherKode: invoice['voucher_kode'],
          keterangan: keteranganTrx,
          logoFileName: logoFileName.isNotEmpty ? logoFileName : null,
          logoUrl: logoUrl.isNotEmpty ? logoUrl : null,
          copyCount: copyCount,
          salesTipe: invoice['sales_tipe'] ?? '',
          jamTransaksi: jamTransaksi.isNotEmpty ? jamTransaksi : null,
          showLoyalty: showLoyalty,
          pointRedeemed: pointRedeemed,
          pointDiscount: pointDiscount,
          pointEarned: pointEarned,
          activePoints: activePoints,
          loyaltyStatusNote:
              loyaltyStatusNote.isNotEmpty ? loyaltyStatusNote : null,
        );
      }

      // 7. Jeda singkat sebelum kitchen agar buffer tidak penuh
      if (printCustomer && printKitchen) {
        await Future.delayed(const Duration(milliseconds: 500));
      }

      // 8. Print kitchen copy
      if (printKitchen) {
        await PrinterHelper.printKitchen(
          storeName: storeName,
          invoiceNumber: invoice['kode'],
          tanggal: tanggal,
          kasir: invoice['kasir'] ?? '',
          items: items,
          memberNama: invoice['member'] ?? '',
          total: (invoice['total'] as num).toDouble(),
          keterangan: keteranganTrx,
          copyCount: copyCount,
          salesTipe: invoice['sales_tipe'] ?? '',
          jamTransaksi: jamTransaksi.isNotEmpty ? jamTransaksi : null,
        );
      }

      if (mounted) {
        final label = printCustomer && printKitchen
            ? 'Customer + Kitchen'
            : printCustomer
                ? 'Customer'
                : 'Kitchen';
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Print $label berhasil!'),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Gagal print: $e')),
        );
      }
    }
  }

  // ── Kirim ulang invoice via email + PDF ──────────────────────
  Future<void> _handleSendEmail(Map<String, dynamic> invoice) async {
    final kode = (invoice['kode'] ?? '').toString().trim();
    if (kode.isEmpty) return;

    final invoiceStoreId =
        int.tryParse(invoice['store_id']?.toString() ?? '') ?? _activeStoreID;
    final memberId = int.tryParse(invoice['dim_bp_id']?.toString() ?? '') ?? 0;
    final memberNama = (invoice['member'] ?? '').toString().trim();
    final rawMemberEmail = (invoice['member_email'] ?? '').toString().trim();
    final maskedFromApi =
        (invoice['member_email_masked'] ?? '').toString().trim();
    final memberEmailMasked = maskedFromApi.isNotEmpty
        ? maskedFromApi
        : PosDataService.maskEmail(rawMemberEmail);
    final hasMemberEmail = invoice['has_member_email'] == true ||
        invoice['has_member_email'] == 1 ||
        memberEmailMasked.isNotEmpty;

    final localId = (invoice['local_id'] as num?)?.toInt() ?? 0;
    final txUuid = (invoice['client_tx_uuid'] ?? '').toString();
    final isUnsyncedLocal = invoice['is_local_only'] == true ||
        ((invoice['id'] as int?) ?? 0) <= 0;

    final sentTo = await showSendInvoiceEmailDialog(
      context: context,
      invoiceNumber: kode,
      storeId: invoiceStoreId,
      organisasiId: _organisasiID,
      memberId: memberId,
      memberNama: memberNama,
      initialEmail: memberId > 0 ? '' : rawMemberEmail,
      memberEmailMasked: memberEmailMasked,
      hasMemberEmail: hasMemberEmail,
      localInvoiceId: localId,
      clientTxUuid: txUuid,
      isPendingOffline: isUnsyncedLocal,
    );

    if (sentTo != null && mounted) {
      final msg = sentTo.startsWith('queued:')
          ? 'Email invoice $kode masuk antrean (${sentTo.substring(7)}) — otomatis terkirim setelah sync'
          : 'Invoice $kode berhasil dikirim ke $sentTo';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(msg),
          backgroundColor: Colors.green,
        ),
      );
    }
  }

  Future<void> _requestVoid(Map<String, dynamic> invoice) async {
    final TextEditingController otherCtrl = TextEditingController();
    String? selectedReason;
    bool boxTerpakai = false;
    String? errorMessage;

    const voidReasons = [
      'Salah Cara Bayar',
      'Cancel Order',
      'Salah Item',
      'Lainnya',
    ];

    // Alasan yang memunculkan checkbox "Box terpakai"
    const boxReasons = ['Cancel Order', 'Lainnya'];

    final int invPointEarned = (invoice['point_earned'] as num?)?.toInt() ?? 0;
    final int invPointRedeemed =
        (invoice['point_redeemed'] as num?)?.toInt() ?? 0;
    final bool hasLoyaltyMutation = invPointEarned > 0 || invPointRedeemed > 0;

    final Map<String, dynamic>? result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          title: const Row(
            children: [
              Icon(Icons.warning_amber_rounded, color: Colors.red),
              SizedBox(width: 8),
              Text('Request Void',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            ],
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Invoice: ${invoice['kode']}',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                if (hasLoyaltyMutation) ...[
                  const SizedBox(height: 8),
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: Colors.deepPurple.shade50,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: Colors.deepPurple.shade200),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          Icons.stars_rounded,
                          size: 16,
                          color: Colors.deepPurple.shade700,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            'Transaksi ini memiliki mutasi Loyalty Point '
                            '(${[
                              if (invPointEarned > 0) '+${CurrencyFormat.format(invPointEarned)} pt',
                              if (invPointRedeemed > 0) '-${CurrencyFormat.format(invPointRedeemed)} pt',
                            ].join(', ')}). Poin member akan otomatis disesuaikan saat permintaan void disetujui admin.',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: Colors.deepPurple.shade900,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                const Text(
                  'Pilih alasan void:',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 4),
                RadioGroup<String>(
                  groupValue: selectedReason,
                  onChanged: (val) {
                    setDialogState(() {
                      selectedReason = val;
                      if (!boxReasons.contains(selectedReason)) {
                        boxTerpakai = false;
                      }
                      errorMessage = null;
                    });
                  },
                  child: Column(
                    children: voidReasons.map((reason) {
                      return InkWell(
                        onTap: () {
                          setDialogState(() {
                            selectedReason = reason;
                            if (!boxReasons.contains(selectedReason)) {
                              boxTerpakai = false;
                            }
                            errorMessage = null;
                          });
                        },
                        borderRadius: BorderRadius.circular(8),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 2),
                          child: Row(
                            children: [
                              Radio<String>(
                                value: reason,
                                activeColor: Colors.red,
                                materialTapTargetSize:
                                    MaterialTapTargetSize.shrinkWrap,
                                visualDensity: VisualDensity.compact,
                              ),
                              const SizedBox(width: 4),
                              Expanded(
                                child: Text(
                                  reason,
                                  style: const TextStyle(fontSize: 14),
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                ),
                if (boxReasons.contains(selectedReason)) ...[
                  const SizedBox(height: 4),
                  CheckboxListTile(
                    value: boxTerpakai,
                    onChanged: (v) =>
                        setDialogState(() => boxTerpakai = v ?? false),
                    controlAffinity: ListTileControlAffinity.leading,
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    activeColor: Colors.red,
                    title: const Text('Box terpakai',
                        style: TextStyle(
                            fontSize: 14, fontWeight: FontWeight.w600)),
                    subtitle: const Text(
                        'Stok box tidak dikembalikan saat void disetujui',
                        style: TextStyle(fontSize: 12)),
                  ),
                ],
                if (selectedReason == 'Lainnya') ...[
                  const SizedBox(height: 8),
                  TextField(
                    controller: otherCtrl,
                    maxLines: 3,
                    autofocus: true,
                    decoration: const InputDecoration(
                      labelText: 'Keterangan Lainnya',
                      hintText: 'Masukkan keterangan alasan void...',
                      border: OutlineInputBorder(),
                      contentPadding:
                          EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    ),
                    onChanged: (_) {
                      if (errorMessage != null) {
                        setDialogState(() {
                          errorMessage = null;
                        });
                      }
                    },
                  ),
                ],
                if (errorMessage != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    errorMessage!,
                    style: const TextStyle(
                      color: Colors.red,
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, null),
              child: const Text('Batal'),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
              onPressed: () {
                if (selectedReason == null) {
                  setDialogState(() {
                    errorMessage = 'Pilih salah satu alasan void';
                  });
                  return;
                }
                if (selectedReason == 'Lainnya') {
                  final text = otherCtrl.text.trim();
                  if (text.isEmpty) {
                    setDialogState(() {
                      errorMessage = 'Keterangan alasan tidak boleh kosong';
                    });
                    return;
                  }
                  Navigator.pop(ctx, {
                    'reason': 'Lainnya - $text',
                    'box': boxTerpakai,
                  });
                } else {
                  Navigator.pop(ctx, {
                    'reason': selectedReason,
                    'box': boxTerpakai,
                  });
                }
              },
              child: const Text('Kirim Request',
                  style: TextStyle(color: Colors.white)),
            ),
          ],
        ),
      ),
    );

    otherCtrl.dispose();

    if (result == null) return;
    final notes = (result['reason'] ?? '').toString().trim();
    if (notes.isEmpty) return;
    final bool isBoxTerpakai = result['box'] == true;

    if (!mounted) return;
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => const Center(child: CircularProgressIndicator()),
    );

    try {
      final invoiceId = int.tryParse(invoice['id']?.toString() ?? '') ?? 0;
      final res = await OrderService.voidInvoice(
        invoiceId: invoiceId,
        notes: notes,
        userId: _userID,
        boxTerpakai: isBoxTerpakai,
      );

      if (mounted) Navigator.pop(context);

      if (res['success'] == true) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(res['message'] ?? 'Request void berhasil dikirim!'),
              backgroundColor: Colors.red,
            ),
          );
        }
        await _loadInvoices(); // refresh list — invoice tetap muncul dgn badge "Request Void"
      } else if (res['ambiguous_network_error'] == true) {
        // F3-6: Timeout/gangguan jaringan pasca-kirim void -> tampilkan dialog verifikasi
        await _showVoidVerificationDialog(
          invoiceId: invoiceId,
          invoiceKode: (invoice['kode'] ?? '').toString(),
          initialMessage: res['message']?.toString() ??
              'Status request void belum dapat dipastikan karena gangguan jaringan.',
        );
      } else {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
                content: Text(res['message'] ?? 'Gagal kirim request void')),
          );
        }
      }
    } catch (e) {
      debugPrint('[InvoiceListScreen._requestVoid] error: $e');
      if (mounted) Navigator.pop(context);
      final invoiceId = int.tryParse(invoice['id']?.toString() ?? '') ?? 0;
      if (mounted && invoiceId > 0) {
        await _showVoidVerificationDialog(
          invoiceId: invoiceId,
          invoiceKode: (invoice['kode'] ?? '').toString(),
          initialMessage:
              'Terjadi gangguan setelah mengirim request void. Periksa status invoice di server.',
        );
      }
    }
  }

  /// F3-6: Dialog verifikasi status void saat timeout/gangguan jaringan pasca-kirim,
  /// serupa prinsip F1-2 agar kasir dapat memastikan apakah void sudah tercatat.
  Future<void> _showVoidVerificationDialog({
    required int invoiceId,
    required String invoiceKode,
    required String initialMessage,
  }) async {
    if (!mounted) return;
    bool recorded = false;
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dlgCtx) {
        bool checking = false;
        String statusText = initialMessage;
        bool confirmedNotRecorded = false;
        return PopScope(
          canPop: false,
          child: StatefulBuilder(
            builder: (dlgCtx, setDlgState) => AlertDialog(
              title: const Row(
                children: [
                  Icon(Icons.wifi_off_rounded, color: Colors.orange),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Status Void Belum Diketahui',
                      style: TextStyle(fontSize: 16),
                    ),
                  ),
                ],
              ),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Invoice: $invoiceKode',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 8),
                  Text(statusText, style: const TextStyle(fontSize: 13.5)),
                  if (confirmedNotRecorded) ...[
                    const SizedBox(height: 8),
                    Text(
                      'Anda dapat menutup dialog ini lalu mengajukan request void kembali bila diperlukan.',
                      style: TextStyle(
                        fontSize: 12,
                        color: Colors.green.shade800,
                      ),
                    ),
                  ],
                ],
              ),
              actions: [
                TextButton(
                  onPressed: checking ? null : () => Navigator.pop(dlgCtx),
                  child: const Text('Tutup'),
                ),
                ElevatedButton.icon(
                  onPressed: checking
                      ? null
                      : () async {
                          setDlgState(() {
                            checking = true;
                            statusText = 'Memeriksa status void di server...';
                          });
                          final st = await OrderService.checkInvoiceVoidStatus(
                            invoiceId: invoiceId,
                          );
                          if (!dlgCtx.mounted) return;
                          if (st['checked'] == true &&
                              st['void_recorded'] == true) {
                            recorded = true;
                            Navigator.pop(dlgCtx);
                            return;
                          }
                          setDlgState(() {
                            checking = false;
                            confirmedNotRecorded = st['checked'] == true &&
                                st['void_recorded'] == false;
                            statusText = st['message']?.toString() ??
                                'Belum dapat memastikan status void.';
                          });
                        },
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF1D273B),
                  ),
                  icon: checking
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(
                          Icons.sync_rounded,
                          size: 16,
                          color: Colors.white,
                        ),
                  label: Text(
                    checking ? 'Memeriksa...' : 'Cek Status',
                    style: const TextStyle(color: Colors.white),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );

    if (mounted) {
      await _loadInvoices();
      if (recorded && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Terverifikasi: request void untuk $invoiceKode sudah tercatat di server.',
            ),
            backgroundColor: Colors.green,
          ),
        );
      }
    }
  }

  // ── Popup pilih cara bayar ───────────────────────────────────
  Future<void> _pickCaraBayar() async {
    final picked = await showDialog<String?>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Filter Cara Bayar',
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx, ''),
            child: Row(
              children: [
                Icon(Icons.all_inclusive,
                    size: 18,
                    color: _selectedCaraBayar == null
                        ? const Color(0xFF1D273B)
                        : Colors.grey),
                const SizedBox(width: 10),
                Text('Semua',
                    style: TextStyle(
                        fontWeight: _selectedCaraBayar == null
                            ? FontWeight.bold
                            : FontWeight.normal,
                        color: _selectedCaraBayar == null
                            ? const Color(0xFF1D273B)
                            : null)),
              ],
            ),
          ),
          const Divider(height: 1),
          ..._caraBayarOptions.map((cb) => SimpleDialogOption(
                onPressed: () => Navigator.pop(ctx, cb),
                child: Row(
                  children: [
                    Icon(Icons.payment,
                        size: 18,
                        color: _selectedCaraBayar == cb
                            ? const Color(0xFF1D273B)
                            : Colors.grey),
                    const SizedBox(width: 10),
                    Text(cb,
                        style: TextStyle(
                            fontWeight: _selectedCaraBayar == cb
                                ? FontWeight.bold
                                : FontWeight.normal,
                            color: _selectedCaraBayar == cb
                                ? const Color(0xFF1D273B)
                                : null)),
                    if (_selectedCaraBayar == cb) ...[
                      const Spacer(),
                      const Icon(Icons.check,
                          size: 16, color: Color(0xFF1D273B)),
                    ],
                  ],
                ),
              )),
        ],
      ),
    );

    if (picked == null) return;
    setState(() {
      _selectedCaraBayar = picked.isEmpty ? null : picked;
      _currentPage = 0;
    });
  }

  // ── Popup pilih channel ──────────────────────────────────────
  Future<void> _pickChannel() async {
    final picked = await showDialog<int?>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Filter Channel',
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx, -1), // -1 = "Semua"
            child: Row(
              children: [
                Icon(Icons.all_inclusive,
                    size: 18,
                    color: _selectedChannelId == null
                        ? const Color(0xFF1D273B)
                        : Colors.grey),
                const SizedBox(width: 10),
                Text('Semua',
                    style: TextStyle(
                        fontWeight: _selectedChannelId == null
                            ? FontWeight.bold
                            : FontWeight.normal,
                        color: _selectedChannelId == null
                            ? const Color(0xFF1D273B)
                            : null)),
              ],
            ),
          ),
          const Divider(height: 1),
          ..._channelOptions.map((ch) {
            final id = ch['id'] as int;
            final nama = ch['nama'] as String;
            final selected = _selectedChannelId == id;
            return SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, id),
              child: Row(
                children: [
                  Icon(Icons.storefront_outlined,
                      size: 18,
                      color: selected ? const Color(0xFF1D273B) : Colors.grey),
                  const SizedBox(width: 10),
                  Text(nama,
                      style: TextStyle(
                          fontWeight:
                              selected ? FontWeight.bold : FontWeight.normal,
                          color: selected ? const Color(0xFF1D273B) : null)),
                  if (selected) ...[
                    const Spacer(),
                    const Icon(Icons.check, size: 16, color: Color(0xFF1D273B)),
                  ],
                ],
              ),
            );
          }),
        ],
      ),
    );

    if (picked == null) return;
    setState(() {
      if (picked == -1) {
        _selectedChannelId = null;
        _selectedChannelName = null;
      } else {
        _selectedChannelId = picked;
        _selectedChannelName = _channelOptions
            .firstWhere((c) => c['id'] == picked)['nama'] as String;
      }
      _currentPage = 0;
    });
  }

  // ── Popup pilih outlet/store ──────────────────────────────────
  Future<void> _pickStore() async {
    final picked = await showDialog<int?>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Filter Outlet',
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx, -1), // -1 = "Semua"
            child: Row(
              children: [
                Icon(Icons.all_inclusive,
                    size: 18,
                    color: _selectedStoreId == null
                        ? const Color(0xFF1D273B)
                        : Colors.grey),
                const SizedBox(width: 10),
                Text('Semua Outlet',
                    style: TextStyle(
                        fontWeight: _selectedStoreId == null
                            ? FontWeight.bold
                            : FontWeight.normal,
                        color: _selectedStoreId == null
                            ? const Color(0xFF1D273B)
                            : null)),
              ],
            ),
          ),
          const Divider(height: 1),
          ..._storeOptions.map((s) {
            final id = int.parse(s['id'].toString());
            final nama = (s['nama'] ?? s['name'] ?? '').toString();
            final selected = _selectedStoreId == id;
            return SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, id),
              child: Row(
                children: [
                  Icon(Icons.storefront,
                      size: 18,
                      color: selected ? const Color(0xFF1D273B) : Colors.grey),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(nama,
                        style: TextStyle(
                            fontWeight:
                                selected ? FontWeight.bold : FontWeight.normal,
                            color: selected ? const Color(0xFF1D273B) : null)),
                  ),
                  if (selected) ...[
                    const SizedBox(width: 8),
                    const Icon(Icons.check, size: 16, color: Color(0xFF1D273B)),
                  ],
                ],
              ),
            );
          }),
        ],
      ),
    );

    if (picked == null) return;
    setState(() {
      if (picked == -1) {
        _selectedStoreId = null;
        _selectedStoreName = null;
      } else {
        _selectedStoreId = picked;
        String storeName = '';
        for (final s in _storeOptions) {
          if (int.tryParse(s['id']?.toString() ?? '') == picked) {
            storeName = (s['nama'] ?? s['name'] ?? '').toString();
            break;
          }
        }
        _selectedStoreName = storeName;
      }
      _currentPage = 0;
    });
  }

  // ── Label gabungan "Channel - Cara Bayar" (mis. "TAKEAWAY - EDC") ─
  String _channelCaraBayarLabel(Map<String, dynamic> inv) {
    final channel = (inv['sales_tipe'] ?? '').toString().trim();
    final caraBayar = (inv['cara_bayar'] ?? '').toString().trim();
    if (channel.isEmpty && caraBayar.isEmpty) return '-';
    if (channel.isEmpty) return caraBayar;
    if (caraBayar.isEmpty) return channel;
    return '$channel - $caraBayar';
  }

  String _fmtDate(DateTime d) =>
      '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year}';

  // ── Reset semua filter ke default ───────────────────────────
  void _resetFilter() {
    final today = DateTime.now();
    setState(() {
      _dateFrom = today;
      _dateTo = today;
      _selectedCaraBayar = null;
      _selectedChannelId = null;
      _selectedChannelName = null;
      _selectedStoreId = null;
      _selectedStoreName = null;
      _searchCtrl.clear();
      _searchQuery = '';
      _currentPage = 0;
    });
    _loadInvoices();
  }

  @override
  Widget build(BuildContext context) {
    final filtered = _filteredInvoices;
    final paged = _pagedInvoices;
    final totalSum =
        filtered.fold(0.0, (sum, i) => sum + (i['total'] as num).toDouble());
    final avgTransaksi = filtered.isEmpty ? 0.0 : totalSum / filtered.length;
    final totalPages =
        filtered.isEmpty ? 1 : ((filtered.length - 1) ~/ _pageSize) + 1;
    final showingFrom = filtered.isEmpty ? 0 : _currentPage * _pageSize + 1;
    final showingTo = filtered.isEmpty
        ? 0
        : (_currentPage * _pageSize + paged.length);

    return Scaffold(
      backgroundColor: const Color(0xFFF4F6F9),
      body: SafeArea(
        child: _isLoading
            ? const Center(child: CircularProgressIndicator())
            : _accessDenied
                ? const AccessDeniedView(featureName: 'Daftar Invoice')
                : Column(
                children: [
                  // ── Header navy ───────────────────────────────
                  Container(
                    color: const Color(0xFF1D273B),
                    padding: const EdgeInsets.fromLTRB(12, 8, 16, 12),
                    child: Row(
                      children: [
                        IconButton(
                          icon: const Icon(Icons.arrow_back,
                              color: Colors.white),
                          onPressed: () => Navigator.pop(context),
                        ),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('Invoice List',
                                  style: TextStyle(
                                      color: Colors.white,
                                      fontSize: 20,
                                      fontWeight: FontWeight.bold)),
                              Text('Daftar transaksi penjualan',
                                  style: TextStyle(
                                      color:
                                          Colors.white.withValues(alpha: 0.6),
                                      fontSize: 12)),
                            ],
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.refresh, color: Colors.white),
                          tooltip: 'Refresh',
                          onPressed: _loadInvoices,
                        ),
                      ],
                    ),
                  ),

                  // ── Konten putih ───────────────────────────────
                  Expanded(
                    child: ListView(
                      padding: const EdgeInsets.all(16),
                      children: [
                              // Stat cards
                              LayoutBuilder(builder: (ctx, constraints) {
                                final isNarrow = constraints.maxWidth < 640;
                                final cards = [
                                  _statCard(
                                    icon: Icons.shopping_cart_outlined,
                                    iconBg: const Color(0xFF1D273B),
                                    label: 'Total Penjualan',
                                    value: 'Rp ${CurrencyFormat.format(totalSum)}',
                                  ),
                                  _statCard(
                                    icon: Icons.assignment_outlined,
                                    iconBg: const Color(0xFF1D273B),
                                    label: 'Total Invoice',
                                    value: '${filtered.length}',
                                    sub: 'Transaksi',
                                  ),
                                  _statCard(
                                    icon: Icons.show_chart,
                                    iconBg: const Color(0xFF1D273B),
                                    label: 'Rata-rata Transaksi',
                                    value: 'Rp ${CurrencyFormat.format(avgTransaksi)}',
                                  ),
                                  _statCard(
                                    icon: Icons.replay_circle_filled_outlined,
                                    iconBg: Colors.red.shade400,
                                    label: 'Refund / Pembatalan',
                                    value: 'Rp 0',
                                    sub: '0 Transaksi',
                                  ),
                                ];
                                if (isNarrow) {
                                  return Column(
                                    children: cards
                                        .map((c) => Padding(
                                              padding: const EdgeInsets.only(
                                                  bottom: 10),
                                              child: c,
                                            ))
                                        .toList(),
                                  );
                                }
                                return Row(
                                  children: cards
                                      .map((c) => Expanded(
                                            child: Padding(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                      horizontal: 5),
                                              child: c,
                                            ),
                                          ))
                                      .toList(),
                                );
                              }),
                              const SizedBox(height: 16),

                              // Search & filter row
                              LayoutBuilder(builder: (ctx, constraints) {
                                final isNarrow = constraints.maxWidth < 780;
                                final searchField = _searchField();
                                final dateBtn = _dropdownLikeButton(
                                  icon: Icons.calendar_today,
                                  label:
                                      '${_fmtDate(_dateFrom)} - ${_fmtDate(_dateTo)}',
                                  onTap: _pickDateRange,
                                );
                                final caraBayarBtn = _dropdownLikeButton(
                                  icon: Icons.credit_card,
                                  label: _selectedCaraBayar ?? 'Semua Cara Bayar',
                                  onTap: _caraBayarOptions.isEmpty
                                      ? null
                                      : _pickCaraBayar,
                                );
                                final channelBtn = _dropdownLikeButton(
                                  icon: Icons.storefront_outlined,
                                  label: _selectedChannelName ?? 'Semua Channel',
                                  onTap:
                                      _channelOptions.isEmpty ? null : _pickChannel,
                                );
                                final storeBtn = _dropdownLikeButton(
                                  icon: Icons.store_outlined,
                                  label: _selectedStoreName ?? 'Semua Outlet',
                                  onTap: _storeOptions.length <= 1
                                      ? null
                                      : _pickStore,
                                );
                                final filterBtn = ElevatedButton.icon(
                                  onPressed: () {
                                    if (_searchQuery.trim().isNotEmpty) {
                                      _searchServer(_searchQuery.trim());
                                    } else {
                                      _loadInvoices();
                                    }
                                  },
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: const Color(0xFF1D273B),
                                    foregroundColor: Colors.white,
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 16, vertical: 14),
                                    shape: RoundedRectangleBorder(
                                        borderRadius:
                                            BorderRadius.circular(8)),
                                  ),
                                  icon: const Icon(Icons.filter_alt_outlined,
                                      size: 16),
                                  label: const Text('Filter'),
                                );
                                final resetBtn = OutlinedButton(
                                  onPressed: _hasActiveFilter ? _resetFilter : null,
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: const Color(0xFF1D273B),
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 16, vertical: 14),
                                    shape: RoundedRectangleBorder(
                                        borderRadius:
                                            BorderRadius.circular(8)),
                                  ),
                                  child: const Text('Reset'),
                                );

                                if (isNarrow) {
                                  return Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      searchField,
                                      const SizedBox(height: 8),
                                      dateBtn,
                                      const SizedBox(height: 8),
                                      caraBayarBtn,
                                      const SizedBox(height: 8),
                                      channelBtn,
                                      const SizedBox(height: 8),
                                      storeBtn,
                                      const SizedBox(height: 8),
                                      Row(
                                        children: [
                                          Expanded(child: filterBtn),
                                          const SizedBox(width: 8),
                                          Expanded(child: resetBtn),
                                        ],
                                      ),
                                    ],
                                  );
                                }

                                return Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Expanded(flex: 3, child: searchField),
                                    const SizedBox(width: 10),
                                    Expanded(flex: 2, child: dateBtn),
                                    const SizedBox(width: 10),
                                    Expanded(flex: 2, child: caraBayarBtn),
                                    const SizedBox(width: 10),
                                    Expanded(flex: 2, child: channelBtn),
                                    const SizedBox(width: 10),
                                    Expanded(flex: 2, child: storeBtn),
                                    const SizedBox(width: 10),
                                    filterBtn,
                                    const SizedBox(width: 8),
                                    resetBtn,
                                  ],
                                );
                              }),

                              // Active filter chips
                              if (_hasActiveFilter) ...[
                                const SizedBox(height: 12),
                                Wrap(
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  spacing: 8,
                                  runSpacing: 8,
                                  children: [
                                    const Text('Filter aktif:',
                                        style: TextStyle(
                                            color: Colors.grey, fontSize: 13)),
                                    _filterChip(
                                      'Tanggal: ${_fmtDate(_dateFrom)}'
                                      '${_dateFrom != _dateTo ? ' - ${_fmtDate(_dateTo)}' : ''}',
                                      onRemove: () {
                                        setState(() {
                                          _dateFrom = DateTime.now();
                                          _dateTo = DateTime.now();
                                          _currentPage = 0;
                                        });
                                        _loadInvoices();
                                      },
                                    ),
                                    _filterChip(
                                      'Cara Bayar: ${_selectedCaraBayar ?? 'Semua'}',
                                      onRemove: _selectedCaraBayar == null
                                          ? null
                                          : () => setState(() {
                                                _selectedCaraBayar = null;
                                                _currentPage = 0;
                                              }),
                                    ),
                                    _filterChip(
                                      'Channel: ${_selectedChannelName ?? 'Semua'}',
                                      onRemove: _selectedChannelId == null
                                          ? null
                                          : () => setState(() {
                                                _selectedChannelId = null;
                                                _selectedChannelName = null;
                                                _currentPage = 0;
                                              }),
                                    ),
                                    _filterChip(
                                      'Outlet: ${_selectedStoreName ?? 'Semua'}',
                                      onRemove: _selectedStoreId == null
                                          ? null
                                          : () => setState(() {
                                                _selectedStoreId = null;
                                                _selectedStoreName = null;
                                                _currentPage = 0;
                                              }),
                                    ),
                                    if (_searchQuery.trim().isNotEmpty)
                                      _filterChip(
                                        'Cari: "${_searchQuery.trim()}"',
                                        onRemove: () {
                                          _searchCtrl.clear();
                                        },
                                      ),
                                  ],
                                ),
                              ],

                              if (_isSearchingServer) ...[
                                const SizedBox(height: 10),
                                const LinearProgressIndicator(
                                  backgroundColor: Colors.transparent,
                                  valueColor: AlwaysStoppedAnimation<Color>(
                                      Color(0xFF1D273B)),
                                ),
                              ],

                              if (_cloudError != null) ...[
                                const SizedBox(height: 10),
                                Container(
                                  width: double.infinity,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 10,
                                  ),
                                  decoration: BoxDecoration(
                                    color: Colors.red.shade50,
                                    borderRadius: BorderRadius.circular(8),
                                    border:
                                        Border.all(color: Colors.red.shade200),
                                  ),
                                  child: Row(
                                    children: [
                                      Icon(
                                        Icons.cloud_off_rounded,
                                        color: Colors.red.shade700,
                                        size: 20,
                                      ),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: Text(
                                          _cloudError!,
                                          style: TextStyle(
                                            color: Colors.red.shade900,
                                            fontSize: 12.5,
                                          ),
                                        ),
                                      ),
                                      TextButton(
                                        onPressed: () => _loadInvoices(),
                                        child: const Text('Coba Lagi'),
                                      ),
                                    ],
                                  ),
                                ),
                              ],

                              const SizedBox(height: 16),

                              // List
                              if (filtered.isEmpty)
                                Padding(
                                  padding:
                                      const EdgeInsets.symmetric(vertical: 40),
                                  child: Center(
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          Icons.receipt_long_outlined,
                                          size: 48,
                                          color: Colors.grey.shade400,
                                        ),
                                        const SizedBox(height: 12),
                                        Text(
                                          _searchQuery.isNotEmpty
                                              ? 'Invoice atau transaksi tidak ditemukan'
                                              : _hasActiveFilter
                                                  ? 'Tidak ada transaksi yang cocok'
                                                  : 'Belum ada transaksi hari ini',
                                          style: TextStyle(
                                            color: Colors.grey.shade600,
                                            fontSize: 14,
                                          ),
                                        ),
                                        if (_searchQuery.isNotEmpty) ...[
                                          const SizedBox(height: 6),
                                          Text(
                                            'Tidak ditemukan transaksi dengan kata kunci "$_searchQuery"',
                                            style: TextStyle(
                                              color: Colors.grey.shade400,
                                              fontSize: 12,
                                            ),
                                          ),
                                        ] else if (!_hasActiveFilter) ...[
                                          const SizedBox(height: 6),
                                          Text(
                                            'Pilih filter tanggal di atas untuk melihat periode lain',
                                            style: TextStyle(
                                              color: Colors.grey.shade400,
                                              fontSize: 12,
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                )
                              else
                                ...paged.map((inv) => _invoiceRow(inv)),

                              if (_serverHasMore &&
                                  _searchQuery.trim().isEmpty) ...[
                                const SizedBox(height: 10),
                                Center(
                                  child: OutlinedButton.icon(
                                    onPressed: _isLoadingMoreServer
                                        ? null
                                        : () => _loadInvoices(append: true),
                                    icon: _isLoadingMoreServer
                                        ? const SizedBox(
                                            width: 15,
                                            height: 15,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2,
                                            ),
                                          )
                                        : const Icon(
                                            Icons.cloud_download_outlined,
                                            size: 18,
                                          ),
                                    label: Text(
                                      _isLoadingMoreServer
                                          ? 'Memuat dari server...'
                                          : 'Muat Halaman Berikutnya dari Server',
                                    ),
                                  ),
                                ),
                              ],

                              const SizedBox(height: 12),

                              // Pagination
                              if (filtered.isNotEmpty)
                                LayoutBuilder(builder: (ctx, constraints) {
                                  final isNarrow = constraints.maxWidth < 640;
                                  final showingText = Text(
                                    'Menampilkan $showingFrom - $showingTo dari ${filtered.length} transaksi',
                                    style: const TextStyle(
                                        color: Colors.grey, fontSize: 13),
                                  );
                                  final controls = Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      _pageSizeDropdown(),
                                      const SizedBox(width: 8),
                                      IconButton(
                                        icon: const Icon(Icons.chevron_left),
                                        onPressed: _currentPage > 0
                                            ? () => setState(
                                                () => _currentPage--)
                                            : null,
                                      ),
                                      Container(
                                        width: 32,
                                        height: 32,
                                        alignment: Alignment.center,
                                        decoration: BoxDecoration(
                                          color: const Color(0xFF1D273B),
                                          borderRadius:
                                              BorderRadius.circular(6),
                                        ),
                                        child: Text('${_currentPage + 1}',
                                            style: const TextStyle(
                                                color: Colors.white,
                                                fontWeight: FontWeight.bold)),
                                      ),
                                      IconButton(
                                        icon: const Icon(Icons.chevron_right),
                                        onPressed:
                                            _currentPage + 1 < totalPages
                                                ? () => setState(
                                                    () => _currentPage++)
                                                : null,
                                      ),
                                    ],
                                  );
                                  if (isNarrow) {
                                    return Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.center,
                                      children: [
                                        showingText,
                                        const SizedBox(height: 8),
                                        controls,
                                      ],
                                    );
                                  }
                                  return Row(
                                    mainAxisAlignment:
                                        MainAxisAlignment.spaceBetween,
                                    children: [showingText, controls],
                                  );
                                }),
                            ],
                          ),
                  ),
                ],
              ),
      ),
    );
  }

  // ── Widget: stat card ─────────────────────────────────────────
  Widget _statCard({
    required IconData icon,
    required Color iconBg,
    required String label,
    required String value,
    String? sub,
  }) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.grey.shade200),
      ),
      child: Row(
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: iconBg,
              shape: BoxShape.circle,
            ),
            child: Icon(icon, color: Colors.white, size: 20),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label,
                    style: TextStyle(
                        color: Colors.grey.shade600, fontSize: 12)),
                const SizedBox(height: 2),
                Text(value,
                    style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.bold,
                        color: Color(0xFF1D273B)),
                    overflow: TextOverflow.ellipsis),
                if (sub != null)
                  Text(sub,
                      style: TextStyle(
                          color: Colors.grey.shade500, fontSize: 11)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ── Widget: search field ────────────────────────────────────
  Widget _searchField() {
    return TextField(
      controller: _searchCtrl,
      textInputAction: TextInputAction.search,
      onSubmitted: (val) => _searchServer(val),
      decoration: InputDecoration(
        hintText: 'Cari no invoice / customer / kasir',
        hintStyle: TextStyle(color: Colors.grey.shade400, fontSize: 13),
        prefixIcon: Icon(Icons.search, color: Colors.grey.shade400, size: 20),
        suffixIcon: _isSearchingServer
            ? const Padding(
                padding: EdgeInsets.all(12),
                child: SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              )
            : _searchQuery.isEmpty
                ? null
                : IconButton(
                    icon: Icon(Icons.close,
                        color: Colors.grey.shade400, size: 18),
                    onPressed: () => _searchCtrl.clear(),
                  ),
        filled: true,
        fillColor: Colors.white,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: BorderSide(color: Colors.grey.shade300),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: BorderSide(color: Colors.grey.shade300),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: const BorderSide(color: Color(0xFF1D273B)),
        ),
      ),
    );
  }

  // ── Widget: tombol bergaya dropdown (buka dialog picker existing) ──
  Widget _dropdownLikeButton({
    required IconData icon,
    required String label,
    required VoidCallback? onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
        decoration: BoxDecoration(
          color: onTap == null ? Colors.grey.shade100 : Colors.white,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: Colors.grey.shade300),
        ),
        child: Row(
          children: [
            Icon(icon, size: 16, color: Colors.grey.shade600),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                label,
                style: TextStyle(fontSize: 13, color: Colors.grey.shade800),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            Icon(Icons.keyboard_arrow_down,
                size: 18, color: Colors.grey.shade500),
          ],
        ),
      ),
    );
  }

  // ── Widget: chip filter aktif ───────────────────────────────
  Widget _filterChip(String label, {VoidCallback? onRemove}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.grey.shade100,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(label,
              style: TextStyle(color: Colors.grey.shade700, fontSize: 12)),
          if (onRemove != null) ...[
            const SizedBox(width: 6),
            InkWell(
              onTap: onRemove,
              child: Icon(Icons.close, size: 14, color: Colors.grey.shade500),
            ),
          ],
        ],
      ),
    );
  }

  // ── Widget: dropdown jumlah per halaman ─────────────────────
  Widget _pageSizeDropdown() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        border: Border.all(color: Colors.grey.shade300),
        borderRadius: BorderRadius.circular(8),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<int>(
          value: _pageSize,
          isDense: true,
          items: _pageSizeOptions
              .map((n) => DropdownMenuItem(
                    value: n,
                    child: Text('$n / halaman',
                        style: const TextStyle(fontSize: 13)),
                  ))
              .toList(),
          onChanged: (v) {
            if (v == null) return;
            setState(() {
              _pageSize = v;
              _currentPage = 0;
            });
          },
        ),
      ),
    );
  }

  // ── Widget: satu baris invoice (full width) ─────────────────
  Widget _invoiceRow(Map<String, dynamic> inv) {
    final jam = inv['created_date'] != null &&
            inv['created_date'].toString().length >= 19
        ? inv['created_date'].toString().substring(11, 19)
        : (inv['created_date']?.toString().isNotEmpty == true
            ? inv['created_date'].toString()
            : '-');
    final tanggalRaw = inv['tanggal']?.toString() ?? '';
    String tanggalLabel = '';
    if (tanggalRaw.length >= 10) {
      final parts = tanggalRaw.substring(0, 10).split('-');
      if (parts.length == 3) tanggalLabel = '${parts[2]}/${parts[1]}/${parts[0]}';
    }

    // Invoice yang sedang menunggu approval void — tetap dihitung sebagai
    // transaksi valid, hanya tombol void diganti badge keterangan.
    final isPendingVoid = (inv['status'] ?? '').toString() == 'REQ VO';
    final syncStatus = (inv['sync_status'] ?? '').toString();
    final isUnsyncedLocal =
        inv['is_local_only'] == true || ((inv['id'] as int?) ?? 0) <= 0;
    final pointEarned = (inv['point_earned'] as num?)?.toInt() ?? 0;
    final pointRedeemed = (inv['point_redeemed'] as num?)?.toInt() ?? 0;

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: isPendingVoid ? Colors.orange.withValues(alpha: 0.04) : Colors.white,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: isPendingVoid ? Colors.orange.shade200 : Colors.grey.shade200,
        ),
      ),
      child: Row(
        children: [
          // Icon
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: const Color(0xFF1D273B),
              borderRadius: BorderRadius.circular(8),
            ),
            child: const Icon(Icons.description_outlined,
                color: Colors.white, size: 18),
          ),
          const SizedBox(width: 14),
          // Kode + store
          Expanded(
            flex: 3,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(inv['kode'] ?? '',
                    style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 13,
                        color: Color(0xFF1D273B))),
                if (syncStatus.isNotEmpty && syncStatus != 'synced') ...[
                  const SizedBox(height: 3),
                  _buildSyncStatusPill(syncStatus),
                ],
                const SizedBox(height: 2),
                Text(inv['store'] ?? '',
                    style: TextStyle(
                        color: Colors.grey.shade600, fontSize: 12)),
              ],
            ),
          ),
          // Jam / tanggal
          Expanded(
            flex: 2,
            child: Row(
              children: [
                Icon(Icons.access_time,
                    size: 13, color: Colors.grey.shade400),
                const SizedBox(width: 4),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(jam,
                        style: const TextStyle(
                            fontSize: 12, fontWeight: FontWeight.w600)),
                    if (tanggalLabel.isNotEmpty)
                      Text(tanggalLabel,
                          style: TextStyle(
                              fontSize: 11, color: Colors.grey.shade500)),
                  ],
                ),
              ],
            ),
          ),
          // Channel - cara bayar sebagai badge tunggal + kasir
          Expanded(
            flex: 3,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: Colors.deepPurple.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(_channelCaraBayarLabel(inv),
                      style: const TextStyle(
                          fontSize: 11,
                          color: Colors.deepPurple,
                          fontWeight: FontWeight.w600)),
                ),
                if ((inv['kasir'] ?? '').toString().isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text('Kasir: ${inv['kasir']}',
                        style: TextStyle(
                            fontSize: 11, color: Colors.grey.shade500)),
                  ),
                if (pointEarned > 0 || pointRedeemed > 0)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Wrap(
                      spacing: 4,
                      runSpacing: 4,
                      children: [
                        if (pointRedeemed > 0)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.red.shade50,
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: Colors.red.shade200),
                            ),
                            child: Text(
                              '-${CurrencyFormat.format(pointRedeemed)} pt',
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w600,
                                color: Colors.red.shade700,
                              ),
                            ),
                          ),
                        if (pointEarned > 0)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.green.shade50,
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: Colors.green.shade200),
                            ),
                            child: Text(
                              '+${CurrencyFormat.format(pointEarned)} pt',
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w600,
                                color: Colors.green.shade700,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          // Total
          Expanded(
            flex: 2,
            child: Text(
              'Rp ${CurrencyFormat.format(inv['total'])}',
              textAlign: TextAlign.right,
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
            ),
          ),
          const SizedBox(width: 10),
          // Print button — dimatikan kalau invoice sedang REQ VO
          _squareIconButton(
            icon: Icons.print_outlined,
            tooltip: isPendingVoid
                ? 'Tidak bisa print — menunggu approval void'
                : (_isFnB ? 'Print Ulang' : 'Print'),
            enabled: !isPendingVoid,
            onPressed: () => _handlePrint(inv),
          ),
          const SizedBox(width: 8),
          // Kirim Email button — dimatikan kalau invoice sedang REQ VO
          _squareIconButton(
            icon: Icons.email_outlined,
            tooltip: isPendingVoid
                ? 'Tidak bisa kirim email — menunggu approval void'
                : 'Kirim Email Invoice',
            iconColor: const Color(0xFF206BC4),
            enabled: !isPendingVoid,
            onPressed: () => _handleSendEmail(inv),
          ),
          const SizedBox(width: 8),
          // Request Void — disembunyikan & diganti badge kalau sudah REQ VO
          if (isPendingVoid)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: Colors.orange.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: Colors.orange.shade300),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.hourglass_top_rounded,
                      size: 14, color: Colors.orange.shade800),
                  const SizedBox(width: 5),
                  Text(
                    'Request Void',
                    style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: Colors.orange.shade800),
                  ),
                ],
              ),
            )
          else
            _squareIconButton(
              icon: Icons.cancel_outlined,
              tooltip: isUnsyncedLocal
                  ? 'Menunggu sync ke server sebelum bisa di-void'
                  : 'Request Void',
              iconColor: Colors.red,
              enabled: !isUnsyncedLocal,
              onPressed: () => _requestVoid(inv),
            ),
        ],
      ),
    );
  }

  Widget _buildSyncStatusPill(String syncStatus) {
    String label;
    Color bg;
    Color fg;
    switch (syncStatus) {
      case 'synced_with_warning':
        label = 'Warning / Renamed';
        bg = Colors.amber.shade50;
        fg = Colors.amber.shade900;
        break;
      case 'quarantined':
        label = 'Karantina (Menunggu SPV)';
        bg = Colors.deepPurple.shade50;
        fg = Colors.deepPurple.shade800;
        break;
      case 'quarantined_rejected':
        label = 'Ditolak Karantina';
        bg = Colors.red.shade50;
        fg = Colors.red.shade800;
        break;
      case 'failed_manual':
        label = 'Gagal Sync';
        bg = Colors.red.shade50;
        fg = Colors.red.shade800;
        break;
      default:
        label = 'Menunggu Sync';
        bg = Colors.orange.shade50;
        fg = Colors.orange.shade900;
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        label,
        style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: fg),
      ),
    );
  }

  Widget _squareIconButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback onPressed,
    Color iconColor = const Color(0xFF1D273B),
    bool enabled = true,
  }) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: enabled ? onPressed : null,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          width: 36,
          height: 36,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            border: Border.all(
                color: enabled ? Colors.grey.shade300 : Colors.grey.shade200),
            borderRadius: BorderRadius.circular(8),
            color: enabled ? null : Colors.grey.shade50,
          ),
          child: Icon(icon, size: 18, color: enabled ? iconColor : Colors.grey.shade400),
        ),
      ),
    );
  }

}
