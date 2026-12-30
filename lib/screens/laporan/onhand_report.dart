import 'package:flutter/material.dart';
import '../../services/store_service.dart';
import '../../services/report_service.dart';
import '../../services/session_service.dart';

// ─── Palette ────────────────────────────────────────────────
const Color _navy = Color(0xFF0D1B3E);
const Color _blue = Color(0xFF2563EB);
const Color _bgGray = Color(0xFFF0F4FA);
const Color _green = Color(0xFF16A34A);
const Color _purple = Color(0xFF7C3AED);

/// Report Onhand — versi Flutter dari report/Onhand.php.
/// - 1 store saja (session): langsung load onhand otomatis saat screen dibuka.
/// - >1 store: begitu user memilih store dari dropdown, onhand langsung
///   di-load otomatis (tanpa tombol "Proses").
class OnhandReportScreen extends StatefulWidget {
  final List<int> outlets;

  const OnhandReportScreen({super.key, required this.outlets});

  @override
  State<OnhandReportScreen> createState() => _OnhandReportScreenState();
}

class _OnhandReportScreenState extends State<OnhandReportScreen> {
  List<Map<String, dynamic>> _stores = []; // [{id, nama}]
  int? _selectedStore;
  bool _loadingData = false;
  bool _loadingMore = false;
  bool _hasLoadedOnce = false;
  List<dynamic> _rows = [];
  Map<String, dynamic> _summary = {};
  Map<String, dynamic>? _zonaInfo;
  String? _error;
  int _page = 1;
  bool _hasMore = false;
  static const int _pageSize = 100;

  final TextEditingController _searchCtrl = TextEditingController();
  String _searchQuery = '';

  bool get _singleStore => widget.outlets.length == 1;

  @override
  void initState() {
    super.initState();
    _init();
    _searchCtrl.addListener(() {
      setState(() => _searchQuery = _searchCtrl.text.trim().toLowerCase());
    });
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _init() async {
    // F3-3: User tanpa akses outlet tidak boleh mengirim store_id=0 ke backend
    if (widget.outlets.isEmpty) {
      if (mounted) {
        setState(() {
          _error = 'Akun belum memiliki akses outlet.';
          _hasLoadedOnce = true;
        });
      }
      return;
    }
    if (_singleStore) {
      _selectedStore = widget.outlets.first;
    }
    // Multi-store: _selectedStore tetap null -> ditafsirkan backend sebagai
    // "semua store", jadi onhand total langsung tampil tanpa user harus
    // pilih store dulu. Kalau nanti user pilih 1 store spesifik di
    // dropdown, _loadOnhand() dipanggil ulang dengan store itu.
    await _loadStores();
    _loadOnhand();
  }

  // ============================================================
  // API CALLS
  // ============================================================
  Future<void> _loadStores() async {
    if (!mounted) return;
    try {
      final session = await SessionService.getSession();
      final userId = int.tryParse(session['user_id']?.toString() ?? '');
      final stores = await StoreService.getStores(userId: userId);

      if (!mounted) return;
      setState(() {
        _stores = stores
            .map((m) => {
                  'id': m['id'] ?? m['dim_divisi_id'] ?? m['store_id'],
                  'nama': m['nama'] ?? m['store_name'] ?? m['name'],
                })
            .toList();
      });
    } catch (_) {
      // Gagal ambil nama store — dropdown fallback tampilkan ID saja.
    }
  }

  Future<void> _loadOnhand({bool append = false}) async {
    if (widget.outlets.isEmpty) {
      if (mounted) {
        setState(() {
          _error = 'Akun belum memiliki akses outlet.';
          _loadingData = false;
        });
      }
      return;
    }
    if (!mounted) return;
    if (append) {
      if (_loadingMore || !_hasMore) return;
      setState(() => _loadingMore = true);
    } else {
      setState(() {
        _loadingData = true;
        _error = null;
        _page = 1;
        _hasMore = false;
      });
    }

    final targetPage = append ? (_page + 1) : 1;

    try {
      final res = await ReportService.getOnhandReport(
        storeId: _selectedStore,
        page: targetPage,
        perPage: _pageSize,
      );

      if (!mounted) return;
      if (res.success) {
        setState(() {
          if (append) {
            _rows = [..._rows, ...res.items];
          } else {
            _rows = res.items;
          }
          _summary = res.summary;
          _zonaInfo = res.zona;
          _page = targetPage;
          _hasMore = res.pagination?.hasMore ?? false;
          _hasLoadedOnce = true;
        });
      } else if (!append) {
        setState(() {
          _error = res.message ?? 'Gagal memuat data onhand';
        });
      }
    } catch (_) {
      if (mounted && !append) {
        setState(() => _error = 'Gagal terhubung ke server');
      }
    } finally {
      if (mounted) {
        setState(() {
          _loadingData = false;
          _loadingMore = false;
        });
      }
    }
  }

  String _storeName(int id) {
    final match = _stores.firstWhere(
      (s) => s['id'].toString() == id.toString(),
      orElse: () => {},
    );
    return (match['nama'] as String?) ?? 'Store $id';
  }

  String _formatNumber(num val) {
    return val.toStringAsFixed(0).replaceAllMapped(
          RegExp(r'(\d{1,3})(?=(\d{3})+(?!\d))'),
          (m) => '${m[1]}.',
        );
  }

  String _formatCurrency(num val) => 'Rp ${_formatNumber(val)}';

  List<dynamic> get _filteredRows {
    if (_searchQuery.isEmpty) return _rows;
    return _rows.where((r) {
      final item = r as Map<String, dynamic>;
      final kode = (item['kode'] ?? '').toString().toLowerCase();
      final nama = (item['nama'] ?? '').toString().toLowerCase();
      return kode.contains(_searchQuery) || nama.contains(_searchQuery);
    }).toList();
  }

  // ============================================================
  // BUILD
  // ============================================================
  // Ambang batas "compact": tablet 7" landscape yang kepotong navigation
  // bar 3-tombol biasanya menyisakan tinggi < 600px untuk body konten.
  // Di bawah itu, filter bar + 2 card + search bar (masing-masing block
  // penuh) kebanyakan makan tempat, jadi digabung jadi 1 toolbar ringkas.
  static const double _compactHeightBreakpoint = 600;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      final compact = constraints.maxHeight < _compactHeightBreakpoint;
      return Container(
        color: _bgGray,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (compact) _buildCompactToolbar() else _buildPortraitHeader(),
            Expanded(child: _buildBody(compact: compact)),
          ],
        ),
      );
    });
  }

  // ── Compact toolbar (height-constrained layout) ─────────────
  Widget _buildCompactToolbar() {
    final showStats = _hasLoadedOnce && _error == null;
    final totalItem = (_summary['total_item'] as num?)?.toInt() ?? _rows.length;
    final totalOnhand = (_summary['total_onhand'] as num?) ?? 0;
    final totalNominal = (_summary['total_nominal'] as num?) ?? 0;

    return Container(
      color: Colors.white,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Row(
        children: [
          _buildCompactStoreField(),
          if (_loadingData) ...[
            const SizedBox(width: 10),
            const SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2, color: _blue),
            ),
          ],
          if (showStats) ...[
            const SizedBox(width: 12),
            _MiniStat(
              icon: Icons.inventory_2_outlined,
              color: _blue,
              label: 'Item',
              value: _formatNumber(totalItem),
            ),
            const SizedBox(width: 8),
            _MiniStat(
              icon: Icons.widgets_outlined,
              color: _green,
              label: 'Onhand',
              value: _formatNumber(totalOnhand),
            ),
            const SizedBox(width: 8),
            _MiniStat(
              icon: Icons.payments_outlined,
              color: _purple,
              label: 'Nominal',
              value: _formatCurrency(totalNominal),
            ),
          ],
          const SizedBox(width: 12),
          Expanded(child: _buildCompactSearchField()),
        ],
      ),
    );
  }

  Widget _buildCompactStoreField() {
    return Container(
      height: 40,
      constraints: const BoxConstraints(minWidth: 150, maxWidth: 230),
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: _singleStore ? _bgGray : Colors.white,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.grey.shade300),
      ),
      child: Row(
        children: [
          Icon(Icons.storefront_outlined, size: 16, color: Colors.grey[600]),
          const SizedBox(width: 6),
          Expanded(
            child: _singleStore
                ? Text(
                    widget.outlets.isNotEmpty
                        ? _storeName(widget.outlets.first)
                        : '-',
                    style: const TextStyle(
                        fontSize: 13, fontWeight: FontWeight.w600),
                    overflow: TextOverflow.ellipsis,
                  )
                : DropdownButtonHideUnderline(
                    child: DropdownButton<int?>(
                      isExpanded: true,
                      isDense: true,
                      value: _selectedStore,
                      style: const TextStyle(
                          fontSize: 13,
                          color: Colors.black87,
                          fontWeight: FontWeight.w600),
                      items: [
                        const DropdownMenuItem<int?>(
                          value: null,
                          child: Text('Semua Store (Total)',
                              overflow: TextOverflow.ellipsis),
                        ),
                        ...widget.outlets.map((id) => DropdownMenuItem<int?>(
                              value: id,
                              child: Text(_storeName(id),
                                  overflow: TextOverflow.ellipsis),
                            )),
                      ],
                      onChanged: (val) {
                        setState(() => _selectedStore = val);
                        _loadOnhand();
                      },
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildCompactSearchField() {
    return Container(
      height: 40,
      decoration: BoxDecoration(
        color: _bgGray,
        borderRadius: BorderRadius.circular(8),
      ),
      child: TextField(
        controller: _searchCtrl,
        style: const TextStyle(fontSize: 13),
        decoration: InputDecoration(
          hintText: 'Cari produk / kode...',
          hintStyle: TextStyle(color: Colors.grey[400], fontSize: 13),
          prefixIcon: Icon(Icons.search, size: 18, color: Colors.grey[400]),
          border: InputBorder.none,
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(vertical: 10),
        ),
      ),
    );
  }

  Widget _buildZonaReferenceBadge({bool compact = false}) {
    final z = _zonaInfo;
    if (z == null) return const SizedBox.shrink();
    final nama = (z['zona_nama'] ?? '').toString().trim();
    if (nama.isEmpty) return const SizedBox.shrink();
    final kode = (z['zona_kode'] ?? '').toString().trim();
    final isSingle = z['is_single_store'] == true || z['is_single_store'] == 1;
    final isFallback = z['is_fallback'] == true || z['is_fallback'] == 1;
    final labelZona = kode.isNotEmpty ? '[$kode] $nama' : nama;
    final text = isSingle
        ? 'Harga Jual: $labelZona${isFallback ? ' (Default)' : ''}'
        : 'Harga Jual: Zona Default $labelZona';

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 8 : 10,
        vertical: compact ? 4 : 5,
      ),
      decoration: BoxDecoration(
        color: isSingle ? Colors.blue.shade50 : Colors.grey.shade100,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: isSingle ? Colors.blue.shade200 : Colors.grey.shade300,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.location_on_outlined,
            size: compact ? 13 : 14,
            color: isSingle ? Colors.blue.shade700 : Colors.grey.shade700,
          ),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: compact ? 11 : 11.5,
                fontWeight: FontWeight.w600,
                color: isSingle ? Colors.blue.shade800 : Colors.grey.shade700,
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ── Portrait header: 4 baris ─────────────────────────────────
  // Row 1: Store (dropdown bila akses banyak store)
  // Row 2: Total Item (SKU) + Total Qty berdampingan
  // Row 3: Total Value (Qty x HPJ)
  // Row 4: Search box
  Widget _buildPortraitHeader() {
    final showStats = _hasLoadedOnce && _error == null;
    final totalItem = (_summary['total_item'] as num?)?.toInt() ?? _rows.length;
    final totalOnhand = (_summary['total_onhand'] as num?) ?? 0;
    final totalNominal = (_summary['total_nominal'] as num?) ?? 0;

    return Container(
      color: Colors.white,
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Row 1: Store
          Row(
            children: [
              Expanded(child: _buildStoreField()),
              if (_loadingData) ...[
                const SizedBox(width: 10),
                const SizedBox(
                  width: 18,
                  height: 18,
                  child:
                      CircularProgressIndicator(strokeWidth: 2, color: _blue),
                ),
              ],
            ],
          ),
          if (showStats) ...[
            const SizedBox(height: 10),
            // Row 2: Total Item (SKU) & Total Qty
            Row(
              children: [
                Expanded(
                  child: _HeaderStat(
                    icon: Icons.inventory_2_outlined,
                    color: _blue,
                    label: 'Total Item (SKU)',
                    value: _formatNumber(totalItem),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _HeaderStat(
                    icon: Icons.widgets_outlined,
                    color: _green,
                    label: 'Total Qty',
                    value: _formatNumber(totalOnhand),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            // Row 3: Total Value (Qty x HPJ)
            _HeaderStat(
              icon: Icons.payments_outlined,
              color: _purple,
              label: 'Total Value (Qty × HPJ)',
              value: _formatCurrency(totalNominal),
              fullWidth: true,
            ),
            if (_zonaInfo != null &&
                (_zonaInfo!['zona_nama'] ?? '').toString().trim().isNotEmpty) ...[
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: _buildZonaReferenceBadge(),
              ),
            ],
            const SizedBox(height: 10),
            // Row 4: Search box
            _buildSearchField(),
          ],
        ],
      ),
    );
  }

  Widget _buildStoreField() {
    return Container(
      height: 44,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: _singleStore ? _bgGray : Colors.white,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.grey.shade300),
      ),
      child: Row(
        children: [
          Icon(Icons.storefront_outlined, size: 18, color: Colors.grey[600]),
          const SizedBox(width: 8),
          Expanded(
            child: _singleStore
                ? Text(
                    widget.outlets.isNotEmpty
                        ? _storeName(widget.outlets.first)
                        : '-',
                    style: const TextStyle(
                        fontSize: 14, fontWeight: FontWeight.w600),
                    overflow: TextOverflow.ellipsis,
                  )
                : DropdownButtonHideUnderline(
                    child: DropdownButton<int?>(
                      isExpanded: true,
                      isDense: true,
                      value: _selectedStore,
                      style: const TextStyle(
                          fontSize: 14,
                          color: Colors.black87,
                          fontWeight: FontWeight.w600),
                      items: [
                        const DropdownMenuItem<int?>(
                          value: null,
                          child: Text('Semua Store (Total)',
                              overflow: TextOverflow.ellipsis),
                        ),
                        ...widget.outlets.map((id) => DropdownMenuItem<int?>(
                              value: id,
                              child: Text(_storeName(id),
                                  overflow: TextOverflow.ellipsis),
                            )),
                      ],
                      onChanged: (val) {
                        setState(() => _selectedStore = val);
                        _loadOnhand();
                      },
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildSearchField() {
    return Container(
      height: 44,
      decoration: BoxDecoration(
        color: _bgGray,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.grey.shade300),
      ),
      child: TextField(
        controller: _searchCtrl,
        style: const TextStyle(fontSize: 14),
        decoration: InputDecoration(
          hintText: 'Cari produk / kode...',
          hintStyle: TextStyle(color: Colors.grey[400], fontSize: 14),
          prefixIcon: Icon(Icons.search, size: 20, color: Colors.grey[400]),
          border: InputBorder.none,
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(vertical: 12),
        ),
      ),
    );
  }

  Widget _buildBody({bool compact = false}) {
    if (_loadingData && !_hasLoadedOnce) {
      return const Center(child: CircularProgressIndicator(color: _blue));
    }
    if (_error != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.error_outline_rounded, size: 40, color: Colors.red[300]),
            const SizedBox(height: 8),
            Text(_error!, style: TextStyle(color: Colors.grey[600])),
            const SizedBox(height: 12),
            TextButton(onPressed: _loadOnhand, child: const Text('Coba Lagi')),
          ],
        ),
      );
    }
    if (!_hasLoadedOnce) {
      return Center(
        child: Text(
          'Memuat data...',
          style: TextStyle(color: Colors.grey[500]),
        ),
      );
    }

    final filtered = _filteredRows;

    if (filtered.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.inventory_2_outlined, size: 40, color: Colors.grey[350]),
            const SizedBox(height: 8),
            Text(
              _rows.isEmpty
                  ? 'Tidak ada data onhand'
                  : 'Tidak ada produk yang cocok',
              style: TextStyle(color: Colors.grey[500]),
            ),
          ],
        ),
      );
    }

    final showLoadMore = _hasMore && _searchQuery.isEmpty;
    return RefreshIndicator(
      color: _blue,
      onRefresh: () => _loadOnhand(append: false),
      child: ListView.separated(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.all(compact ? 8 : 16),
        itemCount: filtered.length + (showLoadMore ? 1 : 0),
        separatorBuilder: (_, __) => SizedBox(height: compact ? 6 : 10),
        itemBuilder: (context, i) {
          if (showLoadMore && i == filtered.length) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: OutlinedButton.icon(
                  onPressed:
                      _loadingMore ? null : () => _loadOnhand(append: true),
                  icon: _loadingMore
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.expand_more_rounded),
                  label: Text(
                    _loadingMore
                        ? 'Memuat...'
                        : 'Muat Lebih Banyak (${_rows.length} dimuat)',
                  ),
                ),
              ),
            );
          }
          return _buildRowCard(
            filtered[i] as Map<String, dynamic>,
            i,
            compact,
          );
        },
      ),
    );
  }

  // ── Warna aksen per baris (rotasi), sama seperti pola di
  // LaporanPembayaranScreen / ChannelTerjualReportScreen / ItemTerjualReportScreen
  // — biar tampilan tabel konsisten di semua laporan.
  Color _rowAccent(int index) {
    const colors = [
      Color(0xFF2563EB),
      Color(0xFF22C55E),
      Color(0xFFF59E0B),
      Color(0xFFEC4899),
      Color(0xFF7C3AED),
      Color(0xFF06B6D4),
      Color(0xFFEF4444),
    ];
    return colors[index % colors.length];
  }

  Widget _buildRowCard(Map<String, dynamic> item, int i, bool compact) {
    final warna = (item['warna'] ?? '').toString().trim();
    final warnaTampil = warna.toUpperCase() == 'NONE' ? '' : warna;

    final namaGabungan = [
      item['nama'],
      warnaTampil,
      item['size'],
    ].where((e) => (e ?? '').toString().isNotEmpty).join(' - ');
    final kode = '${item['kode'] ?? ''}';
    final qty = (item['qty'] as num?) ?? 0;
    final accent = _rowAccent(i);

    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.05),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      padding:
          EdgeInsets.symmetric(horizontal: 16, vertical: compact ? 10 : 12),
      child: Row(
        children: [
          // Nomor
          Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.12),
              shape: BoxShape.circle,
            ),
            child: Center(
              child: Text(
                '${i + 1}',
                style: TextStyle(
                    color: accent, fontWeight: FontWeight.bold, fontSize: 12),
              ),
            ),
          ),
          const SizedBox(width: 10),
          // Nama + warna/size + kode produk
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  namaGabungan,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontWeight: FontWeight.bold, fontSize: 15, color: _navy),
                ),
                if (kode.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    kode,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11.5, color: Colors.grey[500]),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 10),
          // Badge qty
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(20),
            ),
            child: Text(
              '${_formatNumber(qty)} qty',
              style: TextStyle(
                  color: accent, fontWeight: FontWeight.w600, fontSize: 11),
            ),
          ),
        ],
      ),
    );
  }
}

// ─── Mini stat chip (dipakai di compact toolbar) ────────────
class _MiniStat extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String label;
  final String value;

  const _MiniStat({
    required this.icon,
    required this.color,
    required this.label,
    required this.value,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 40,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 15, color: color),
          const SizedBox(width: 6),
          Text(value,
              style: const TextStyle(
                  fontWeight: FontWeight.w700, fontSize: 13, color: _navy)),
          const SizedBox(width: 4),
          Text(label, style: TextStyle(fontSize: 11, color: Colors.grey[600])),
        ],
      ),
    );
  }
}

// ─── Header stat chip (dipakai di portrait header: row 2 & row 3) ──
class _HeaderStat extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String label;
  final String value;
  final bool fullWidth;

  const _HeaderStat({
    required this.icon,
    required this.color,
    required this.label,
    required this.value,
    this.fullWidth = false,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: fullWidth ? double.infinity : null,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 16, color: color),
          const SizedBox(width: 8),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 10.5, color: Colors.grey[600]),
                ),
                const SizedBox(height: 2),
                Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 14, fontWeight: FontWeight.w700, color: _navy),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
