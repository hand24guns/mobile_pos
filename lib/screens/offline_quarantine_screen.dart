import 'package:flutter/material.dart';
import '../local/offline_quarantine_service.dart';
import '../services/session_service.dart';
import '../utils/access_control.dart';
import '../utils/currency_format.dart';

/// Layar Review Karantina Transaksi Offline (F2-2 — khusus supervisor/admin,
/// fail-closed berdasarkan izin edit `PenjualanList` atau `konfigurasi/MasterStore`).
class OfflineQuarantineScreen extends StatefulWidget {
  final int? storeId;

  const OfflineQuarantineScreen({super.key, this.storeId});

  @override
  State<OfflineQuarantineScreen> createState() =>
      _OfflineQuarantineScreenState();
}

class _OfflineQuarantineScreenState extends State<OfflineQuarantineScreen> {
  bool _loading = true;
  bool _accessDenied = false;
  String? _errorMsg;
  String _statusFilter = 'pending_review';
  List<Map<String, dynamic>> _items = [];
  Map<String, dynamic> _reportSummary = {};

  @override
  void initState() {
    super.initState();
    _initAndLoad();
  }

  Future<void> _initAndLoad() async {
    final session = await SessionService.getSession();
    final menus = List<String>.from(session['menus'] ?? const []);
    final editable = List<String>.from(session['editable'] ?? const []);
    final allowed = AccessControl.hasOfflineQuarantineReviewAccess(
      menus,
      editable,
      sessionLoaded: true,
    );
    if (!allowed) {
      if (mounted) {
        setState(() {
          _accessDenied = true;
          _loading = false;
        });
      }
      return;
    }
    await _loadData();
  }

  Future<void> _loadData() async {
    setState(() {
      _loading = true;
      _errorMsg = null;
    });

    final results = await Future.wait([
      OfflineQuarantineService.getQuarantineList(
        storeId: widget.storeId,
        status: _statusFilter,
      ),
      OfflineQuarantineService.getSyncReport(storeId: widget.storeId),
    ]);

    if (!mounted) return;
    final listRes = results[0];
    final repRes = results[1];

    if (listRes['success'] == true) {
      _items = (listRes['items'] is List)
          ? (listRes['items'] as List)
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList()
          : [];
    } else {
      _errorMsg =
          listRes['message']?.toString() ?? 'Gagal memuat daftar karantina.';
    }

    if (repRes['success'] == true && repRes['summary'] is Map) {
      _reportSummary = Map<String, dynamic>.from(repRes['summary'] as Map);
    }

    setState(() => _loading = false);
  }

  Future<void> _openDetailAndResolve(int quarantineId) async {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => const Center(child: CircularProgressIndicator()),
    );
    final detRes =
        await OfflineQuarantineService.getQuarantineDetail(quarantineId);
    if (mounted) Navigator.pop(context);
    if (!mounted) return;

    if (detRes['success'] != true || detRes['data'] is! Map) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            detRes['message']?.toString() ?? 'Gagal memuat detail karantina.',
          ),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }

    final data = Map<String, dynamic>.from(detRes['data'] as Map);
    final resolved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (_) => _QuarantineDetailSheet(data: data),
    );
    if (resolved == true) {
      await _loadData();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_accessDenied) {
      return Scaffold(
        appBar: AppBar(
          backgroundColor: const Color(0xFF1D273B),
          foregroundColor: Colors.white,
          title: const Text('Review Karantina Offline'),
        ),
        body: const Center(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.lock_outline, size: 56, color: Colors.red),
                SizedBox(height: 12),
                Text(
                  'Akses Ditolak',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                ),
                SizedBox(height: 8),
                Text(
                  'Halaman Review Karantina hanya dapat diakses oleh Supervisor / Admin yang memiliki izin edit PenjualanList atau Pengaturan Outlet.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.grey),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: const Color(0xFFF5F6FA),
      appBar: AppBar(
        backgroundColor: const Color(0xFF1D273B),
        foregroundColor: Colors.white,
        title: const Text(
          'Review Karantina Offline',
          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 17),
        ),
      ),
      body: RefreshIndicator(
        onRefresh: _loadData,
        child: ListView(
          padding: const EdgeInsets.all(14),
          children: [
            // Ringkasan Rekonsiliasi Hari Ini
            if (_reportSummary.isNotEmpty)
              Card(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Rekonsiliasi Sync Hari Ini',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 13.5,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        children: [
                          _MiniMetric(
                            label: 'Pending Karantina',
                            value: '${_reportSummary['pending_quarantine'] ?? 0}',
                            color: Colors.deepPurple,
                          ),
                          _MiniMetric(
                            label: 'Perlu Rekonsiliasi',
                            value:
                                '${_reportSummary['rejected_pending_reconcile'] ?? 0}',
                            color: Colors.red.shade700,
                          ),
                          _MiniMetric(
                            label: 'Price Drift',
                            value: '${_reportSummary['price_drift_count'] ?? 0}',
                            color: Colors.orange.shade800,
                          ),
                          _MiniMetric(
                            label: 'Discount Drift',
                            value:
                                '${_reportSummary['discount_drift_count'] ?? 0}',
                            color: Colors.amber.shade900,
                          ),
                          _MiniMetric(
                            label: 'Renamed (-R)',
                            value: '${_reportSummary['renamed_count'] ?? 0}',
                            color: Colors.blue.shade700,
                          ),
                          _MiniMetric(
                            label: 'Box Invalid',
                            value:
                                '${_reportSummary['kemasan_invalid_count'] ?? 0}',
                            color: Colors.brown,
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),

            const SizedBox(height: 10),

            // Filter Status
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  _FilterPill(
                    label: 'Menunggu Review',
                    active: _statusFilter == 'pending_review',
                    onTap: () {
                      setState(() => _statusFilter = 'pending_review');
                      _loadData();
                    },
                  ),
                  const SizedBox(width: 8),
                  _FilterPill(
                    label: 'Disetujui (Koreksi)',
                    active: _statusFilter == 'approved_adjusted',
                    onTap: () {
                      setState(() => _statusFilter = 'approved_adjusted');
                      _loadData();
                    },
                  ),
                  const SizedBox(width: 8),
                  _FilterPill(
                    label: 'Disetujui (Struk)',
                    active: _statusFilter == 'approved_as_printed',
                    onTap: () {
                      setState(() => _statusFilter = 'approved_as_printed');
                      _loadData();
                    },
                  ),
                  const SizedBox(width: 8),
                  _FilterPill(
                    label: 'Perlu Rekonsiliasi',
                    active: _statusFilter == 'rejected_pending_reconcile',
                    onTap: () {
                      setState(
                        () => _statusFilter = 'rejected_pending_reconcile',
                      );
                      _loadData();
                    },
                  ),
                  const SizedBox(width: 8),
                  _FilterPill(
                    label: 'Ditolak',
                    active: _statusFilter == 'rejected',
                    onTap: () {
                      setState(() => _statusFilter = 'rejected');
                      _loadData();
                    },
                  ),
                  const SizedBox(width: 8),
                  _FilterPill(
                    label: 'Semua',
                    active: _statusFilter == 'all',
                    onTap: () {
                      setState(() => _statusFilter = 'all');
                      _loadData();
                    },
                  ),
                ],
              ),
            ),

            const SizedBox(height: 12),

            if (_loading)
              const Padding(
                padding: EdgeInsets.all(32),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_errorMsg != null)
              Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  children: [
                    Text(
                      _errorMsg!,
                      style: const TextStyle(color: Colors.red),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 8),
                    ElevatedButton(
                      onPressed: _loadData,
                      child: const Text('Coba Lagi'),
                    ),
                  ],
                ),
              )
            else if (_items.isEmpty)
              Padding(
                padding: const EdgeInsets.all(32),
                child: Center(
                  child: Text(
                    'Tidak ada transaksi karantina pada filter ini.',
                    style: TextStyle(color: Colors.grey.shade600),
                  ),
                ),
              )
            else
              ..._items.map((item) {
                final qId = (item['quarantine_id'] as num?)?.toInt() ?? 0;
                final codes = (item['reason_codes'] is List)
                    ? (item['reason_codes'] as List).join(', ')
                    : '';
                final cliTotal =
                    (item['client_total'] as num?)?.toDouble() ?? 0;
                final srvTotal =
                    (item['server_expected_total'] as num?)?.toDouble() ?? 0;
                final status = (item['status'] ?? '').toString();
                final recStatus = (item['reconcile_status'] ?? '').toString();
                final statusLabel = status == 'pending_review'
                    ? 'Pending'
                    : (status == 'rejected'
                        ? (recStatus == 'reconciled'
                            ? 'Ditolak (Terekonsiliasi)'
                            : 'Ditolak (Perlu Rekonsiliasi)')
                        : status);

                return Card(
                  margin: const EdgeInsets.only(bottom: 8),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: ListTile(
                    onTap: () => _openDetailAndResolve(qId),
                    title: Row(
                      children: [
                        Expanded(
                          child: Text(
                            '${item['printed_kode'] ?? '-'} (#$qId)',
                            style: const TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 14,
                            ),
                          ),
                        ),
                        Text(
                          statusLabel,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: status == 'pending_review'
                                ? Colors.deepPurple
                                : (status == 'rejected'
                                    ? Colors.red
                                    : Colors.green.shade700),
                          ),
                        ),
                      ],
                    ),
                    subtitle: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const SizedBox(height: 4),
                        Text(
                          '${item['store_nama'] ?? ''} • Kasir: ${item['kasir_nama'] ?? '-'}',
                          style: const TextStyle(fontSize: 12),
                        ),
                        Text(
                          'Alasan: $codes',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: Colors.red.shade700,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Struk: Rp ${CurrencyFormat.format(cliTotal)}  |  Master: Rp ${CurrencyFormat.format(srvTotal)}',
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                    trailing: const Icon(Icons.chevron_right),
                  ),
                );
              }),
          ],
        ),
      ),
    );
  }
}

class _QuarantineDetailSheet extends StatefulWidget {
  final Map<String, dynamic> data;
  const _QuarantineDetailSheet({required this.data});

  @override
  State<_QuarantineDetailSheet> createState() => _QuarantineDetailSheetState();
}

class _QuarantineDetailSheetState extends State<_QuarantineDetailSheet> {
  final TextEditingController _noteCtrl = TextEditingController();
  final TextEditingController _reconcileNoteCtrl = TextEditingController();
  // C5: Pemetaan item_index (0-based) -> master product terpilih untuk item tak dikenal
  final Map<int, Map<String, dynamic>> _selectedProductMappings = {};
  bool _submitting = false;
  String? _error;
  String? _reconcileError;

  @override
  void dispose() {
    _noteCtrl.dispose();
    _reconcileNoteCtrl.dispose();
    super.dispose();
  }

  List<Map<String, dynamic>> get _unresolvedItems {
    final raw = widget.data['unresolved_items'];
    if (raw is! List) return const [];
    return raw
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }

  Future<void> _pickMasterProductForIndex(int itemIndex) async {
    final searchCtrl = TextEditingController();
    List<Map<String, dynamic>> results =
        await OfflineQuarantineService.searchMasterProducts();
    if (!mounted) {
      searchCtrl.dispose();
      return;
    }

    try {
      final picked = await showDialog<Map<String, dynamic>>(
        context: context,
        builder: (ctx) {
          bool loading = false;
          return StatefulBuilder(
            builder: (ctx, setDlg) => AlertDialog(
              title: const Text('Pilih Produk Master'),
              content: SizedBox(
                width: 360,
                height: 360,
                child: Column(
                  children: [
                    TextField(
                      controller: searchCtrl,
                      decoration: InputDecoration(
                        hintText: 'Cari kode atau nama produk...',
                        isDense: true,
                        border: const OutlineInputBorder(),
                        suffixIcon: IconButton(
                          icon: const Icon(Icons.search),
                          onPressed: () async {
                            setDlg(() => loading = true);
                            final list = await OfflineQuarantineService
                                .searchMasterProducts(keyword: searchCtrl.text);
                            if (ctx.mounted) {
                              setDlg(() {
                                results = list;
                                loading = false;
                              });
                            }
                          },
                        ),
                      ),
                      onSubmitted: (v) async {
                        setDlg(() => loading = true);
                        final list = await OfflineQuarantineService
                            .searchMasterProducts(keyword: v);
                        if (ctx.mounted) {
                          setDlg(() {
                            results = list;
                            loading = false;
                          });
                        }
                      },
                    ),
                    const SizedBox(height: 8),
                    Expanded(
                      child: loading
                          ? const Center(child: CircularProgressIndicator())
                          : results.isEmpty
                              ? const Center(
                                  child: Text('Produk tidak ditemukan.'),
                                )
                              : ListView.separated(
                                  itemCount: results.length,
                                  separatorBuilder: (_, __) =>
                                      const Divider(height: 1),
                                  itemBuilder: (_, i) {
                                    final p = results[i];
                                    return ListTile(
                                      dense: true,
                                      title: Text(
                                        '${p['nama'] ?? '-'}',
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w600,
                                          fontSize: 13,
                                        ),
                                      ),
                                      subtitle: Text(
                                        '${p['kode'] ?? ''} • Rp ${CurrencyFormat.format((p['hpj'] as num?)?.toDouble() ?? 0)}',
                                        style: const TextStyle(fontSize: 11.5),
                                      ),
                                      onTap: () => Navigator.pop(ctx, p),
                                    );
                                  },
                                ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Batal'),
                ),
              ],
            ),
          );
        },
      );

      if (picked != null && mounted) {
        setState(() {
          _selectedProductMappings[itemIndex] = picked;
          _error = null;
        });
      }
    } finally {
      searchCtrl.dispose();
    }
  }

  Future<void> _submit(String action) async {
    final note = _noteCtrl.text.trim();
    if (note.length < 3) {
      setState(() => _error = 'Catatan audit wajib diisi (minimal 3 karakter).');
      return;
    }

    final requiresMapping = widget.data['requires_product_mapping'] == true;
    List<Map<String, dynamic>>? mappings;
    if (action == 'approve_adjusted' && requiresMapping) {
      final missing = <int>[];
      mappings = [];
      for (final u in _unresolvedItems) {
        final idx = (u['item_index'] as num?)?.toInt() ?? -1;
        if (idx < 0) continue;
        final mapped = _selectedProductMappings[idx];
        if (mapped == null) {
          missing.add(idx + 1);
        } else {
          mappings.add({
            'item_index': idx,
            'target_produk_id': (mapped['dim_produk_id'] as num).toInt(),
          });
        }
      }
      if (missing.isNotEmpty) {
        setState(() {
          _error =
              'Petakan semua produk tak dikenal ke produk master terlebih dahulu (item ke-${missing.join(', ')}).';
        });
        return;
      }
    }

    setState(() {
      _submitting = true;
      _error = null;
    });

    final qId = (widget.data['quarantine_id'] as num).toInt();
    final res = await OfflineQuarantineService.resolveQuarantine(
      quarantineId: qId,
      action: action,
      note: note,
      productMappings: mappings,
    );
    if (!mounted) return;

    if (res['success'] == true) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(res['message']?.toString() ?? 'Karantina ditindaklanjuti.'),
          backgroundColor: Colors.green.shade700,
        ),
      );
      Navigator.pop(context, true);
    } else {
      setState(() {
        _submitting = false;
        _error = res['message']?.toString() ?? 'Gagal memproses resolusi.';
      });
    }
  }

  Future<void> _submitMarkReconciled() async {
    final note = _reconcileNoteCtrl.text.trim();
    if (note.length < 3) {
      setState(() => _reconcileError =
          'Catatan tindak lanjut rekonsiliasi wajib diisi (min 3 karakter).');
      return;
    }
    setState(() {
      _submitting = true;
      _reconcileError = null;
    });
    final qId = (widget.data['quarantine_id'] as num).toInt();
    final res = await OfflineQuarantineService.markRejectReconciled(
      quarantineId: qId,
      note: note,
    );
    if (!mounted) return;
    if (res['success'] == true) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            res['message']?.toString() ?? 'Rekonsiliasi manual ditandai selesai.',
          ),
          backgroundColor: Colors.green.shade700,
        ),
      );
      Navigator.pop(context, true);
    } else {
      setState(() {
        _submitting = false;
        _reconcileError =
            res['message']?.toString() ?? 'Gagal menyimpan rekonsiliasi.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = widget.data;
    final reasons = (d['reasons'] is List) ? (d['reasons'] as List) : const [];
    final payload = d['payload'] is Map
        ? Map<String, dynamic>.from(d['payload'] as Map)
        : <String, dynamic>{};
    final items = (payload['items'] is List) ? (payload['items'] as List) : const [];
    final isPending = d['status'] == 'pending_review';
    final canApprovePrinted = d['can_approve_as_printed'] == true;
    final canApproveAdjusted = d['can_approve_adjusted'] == true;
    final requiresMapping = d['requires_product_mapping'] == true;
    final canMarkReconciled = d['can_mark_reconciled'] == true;
    final unresolved = _unresolvedItems;

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          16,
          16,
          16,
          16 + MediaQuery.of(context).viewInsets.bottom,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Detail Karantina #${d['quarantine_id']} — ${d['printed_kode']}',
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'Outlet: ${d['store_nama']} • Kasir: ${d['kasir_nama']} • Waktu: ${d['raw_device_created_at'] ?? d['device_created_at'] ?? '-'}',
                style: TextStyle(fontSize: 12, color: Colors.grey.shade700),
              ),
              const Divider(height: 20),

              // Alasan karantina
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.red.shade50,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.red.shade200),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Alasan Karantina:',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 12.5,
                        color: Colors.red.shade900,
                      ),
                    ),
                    const SizedBox(height: 4),
                    ...reasons.map((r) {
                      final msg = r is Map
                          ? (r['message'] ?? r['code'] ?? '').toString()
                          : r.toString();
                      return Text(
                        '• $msg',
                        style: TextStyle(
                          fontSize: 12,
                          color: Colors.red.shade900,
                        ),
                      );
                    }),
                  ],
                ),
              ),

              const SizedBox(height: 12),

              // Perbandingan Struk vs Master
              Row(
                children: [
                  Expanded(
                    child: _CompareBox(
                      title: 'Nominal Struk',
                      total: (d['client_total'] as num?)?.toDouble() ?? 0,
                      color: Colors.orange.shade800,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _CompareBox(
                      title: 'Hitungan Master',
                      total:
                          (d['server_expected_total'] as num?)?.toDouble() ?? 0,
                      color: const Color(0xFF1D273B),
                    ),
                  ),
                ],
              ),

              const SizedBox(height: 12),

              // Daftar Item
              const Text(
                'Item Transaksi:',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
              ),
              const SizedBox(height: 4),
              ...items.whereType<Map>().map((it) {
                final nama = (it['nama'] ?? it['kode'] ?? '-').toString();
                final qty = it['qty'] ?? 0;
                final hpj = (it['hpj'] as num?)?.toDouble() ?? 0;
                final sub = (it['subtotal'] as num?)?.toDouble() ?? 0;
                final isFree =
                    it['is_free'] == 1 || it['is_free'] == true;
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          '$nama (x$qty @ ${CurrencyFormat.format(hpj)})${isFree ? " [FREE]" : ""}',
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                      Text(
                        'Rp ${CurrencyFormat.format(sub)}',
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                );
              }),

              const Divider(height: 20),

              if (isPending) ...[
                // C5: Pemetaan produk tak dikenal ke produk master sebelum approve_adjusted
                if (requiresMapping && unresolved.isNotEmpty) ...[
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: Colors.amber.shade50,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: Colors.amber.shade300),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Pemetaan Produk Tak Dikenal ke Master (Wajib untuk Setujui & Koreksi):',
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 12.5,
                            color: Colors.amber.shade900,
                          ),
                        ),
                        const SizedBox(height: 8),
                        ...unresolved.map((u) {
                          final idx = (u['item_index'] as num?)?.toInt() ?? 0;
                          final mapped = _selectedProductMappings[idx];
                          final uLabel =
                              'Item #${idx + 1}: ${u['kode'] ?? ''} ${u['nama'] ?? ''} (ID #${u['dim_produk_id'] ?? 0})';
                          return Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        uLabel,
                                        style: const TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                      Text(
                                        mapped != null
                                            ? 'Dipetakan ke: ${mapped['kode']} - ${mapped['nama']} (Rp ${CurrencyFormat.format((mapped['hpj'] as num?)?.toDouble() ?? 0)})'
                                            : 'Belum dipetakan ke produk master',
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          color: mapped != null
                                              ? Colors.green.shade800
                                              : Colors.red.shade700,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                OutlinedButton(
                                  onPressed: _submitting
                                      ? null
                                      : () => _pickMasterProductForIndex(idx),
                                  child: Text(
                                    mapped != null ? 'Ubah' : 'Pilih Master',
                                    style: const TextStyle(fontSize: 12),
                                  ),
                                ),
                              ],
                            ),
                          );
                        }),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                TextField(
                  controller: _noteCtrl,
                  maxLines: 2,
                  decoration: InputDecoration(
                    labelText: 'Catatan Review Supervisor (wajib)',
                    hintText:
                        'Mis. salah tandai gratis, sudah dikonfirmasi ke kasir...',
                    border: const OutlineInputBorder(),
                    errorText: _error,
                  ),
                ),
                const SizedBox(height: 12),
                if (canApproveAdjusted)
                  ElevatedButton.icon(
                    onPressed:
                        _submitting ? null : () => _submit('approve_adjusted'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.green.shade700,
                      foregroundColor: Colors.white,
                    ),
                    icon: const Icon(Icons.price_check_rounded),
                    label: Text(
                      requiresMapping
                          ? 'Petakan Produk & Setujui (Harga Master)'
                          : 'Setujui & Koreksi ke Harga Master',
                    ),
                  ),
                if (canApprovePrinted) ...[
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: _submitting
                        ? null
                        : () => _submit('approve_as_printed'),
                    icon: const Icon(Icons.check_circle_outline),
                    label: const Text('Setujui Sesuai Nominal Struk'),
                  ),
                ],
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: _submitting ? null : () => _submit('reject'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.red.shade700,
                    side: BorderSide(color: Colors.red.shade300),
                  ),
                  icon: const Icon(Icons.cancel_outlined),
                  label: const Text('Tolak / Batalkan Transaksi'),
                ),
              ] else ...[
                Text(
                  'Status: ${d['status']} oleh ${d['resolver_nama'] ?? '-'} pada ${d['resolved_at'] ?? '-'}\n'
                  'Catatan: ${d['resolution_note'] ?? '-'}'
                  '${d['final_kode'] != null ? '\nNomor Invoice: ${d['final_kode']}' : ''}',
                  style: TextStyle(fontSize: 12.5, color: Colors.grey.shade800),
                ),
                if (d['status'] == 'rejected') ...[
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: canMarkReconciled
                          ? Colors.red.shade50
                          : Colors.green.shade50,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: canMarkReconciled
                            ? Colors.red.shade200
                            : Colors.green.shade300,
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          canMarkReconciled
                              ? 'Rekonsiliasi Manual Diperlukan (C5)'
                              : 'Rekonsiliasi Manual Selesai',
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 13,
                            color: canMarkReconciled
                                ? Colors.red.shade900
                                : Colors.green.shade900,
                          ),
                        ),
                        const SizedBox(height: 4),
                        if (canMarkReconciled) ...[
                          Text(
                            'Transaksi yang ditolak tidak masuk omzet/stok sistem. Pastikan sudah ditindaklanjuti secara manual:\n'
                            '• Verifikasi uang kas / refund\n'
                            '• Verifikasi stok fisik / adjustment\n'
                            '• Arsipkan struk fisik',
                            style: TextStyle(
                              fontSize: 12,
                              color: Colors.red.shade900,
                            ),
                          ),
                          const SizedBox(height: 10),
                          TextField(
                            controller: _reconcileNoteCtrl,
                            maxLines: 2,
                            decoration: InputDecoration(
                              labelText: 'Catatan Tindak Lanjut Rekonsiliasi (wajib)',
                              hintText:
                                  'Mis. uang dikembalikan & adjustment stok #ADJ-001 dibuat',
                              border: const OutlineInputBorder(),
                              filled: true,
                              fillColor: Colors.white,
                              errorText: _reconcileError,
                            ),
                          ),
                          const SizedBox(height: 10),
                          ElevatedButton.icon(
                            onPressed:
                                _submitting ? null : _submitMarkReconciled,
                            style: ElevatedButton.styleFrom(
                              backgroundColor: const Color(0xFF1D273B),
                              foregroundColor: Colors.white,
                            ),
                            icon: const Icon(Icons.task_alt_rounded),
                            label: const Text('Tandai Rekonsiliasi Selesai'),
                          ),
                        ] else ...[
                          Text(
                            'Diselesaikan oleh ${d['reconciler_nama'] ?? '-'} pada ${d['reconciled_at'] ?? '-'}\n'
                            'Catatan: ${d['reconcile_note'] ?? '-'}',
                            style: TextStyle(
                              fontSize: 12,
                              color: Colors.green.shade900,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _MiniMetric extends StatelessWidget {
  final String label;
  final String value;
  final Color color;
  const _MiniMetric({
    required this.label,
    required this.value,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        '$label: $value',
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }
}

class _FilterPill extends StatelessWidget {
  final String label;
  final bool active;
  final VoidCallback onTap;
  const _FilterPill({
    required this.label,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return ChoiceChip(
      label: Text(label, style: const TextStyle(fontSize: 12)),
      selected: active,
      onSelected: (_) => onTap(),
    );
  }
}

class _CompareBox extends StatelessWidget {
  final String title;
  final double total;
  final Color color;
  const _CompareBox({
    required this.title,
    required this.total,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: TextStyle(fontSize: 11.5, color: color)),
          const SizedBox(height: 4),
          Text(
            'Rp ${CurrencyFormat.format(total)}',
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.bold,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}
