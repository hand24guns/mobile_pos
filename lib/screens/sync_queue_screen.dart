import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import '../local/clock_service.dart';
import '../local/device_config_service.dart';
import '../local/local_database.dart';
import '../local/master_sync_service.dart';
import '../local/sync_engine.dart';
import '../services/connectivity_service.dart';
import '../services/session_service.dart';
import '../utils/access_control.dart';
import '../utils/currency_format.dart';
import 'offline_quarantine_screen.dart';

/// Halaman monitor antrean sinkronisasi offline (Phase 5 / F2-1):
/// - Ringkasan status (`Pending`, `Tersinkron`, `Warning/Rename`, `Karantina`, `Gagal`, `WA/Email`)
/// - Info `device_code`, mode aktif (`Offline-First` / `Online`), timestamp snapshot master & jam
/// - Aksi: `Sync Sekarang`, `Refresh Master Data`, `Retry` per item, `Export Backup JSON`
/// - Pintasan ke `OfflineQuarantineScreen` (khusus supervisor/admin dengan izin edit)
class SyncQueueScreen extends StatefulWidget {
  final int? storeId;
  final int? organisasiId;

  const SyncQueueScreen({
    super.key,
    this.storeId,
    this.organisasiId,
  });

  @override
  State<SyncQueueScreen> createState() => _SyncQueueScreenState();
}

class _SyncQueueScreenState extends State<SyncQueueScreen> {
  bool _loading = true;
  bool _syncingNow = false;
  bool _refreshingMaster = false;
  bool _canReviewQuarantine = false;

  SyncQueueSummary _summary = const SyncQueueSummary();
  LocalDeviceConfig? _deviceConfig;
  int? _lastSnapshotAtMs;
  List<Map<String, dynamic>> _localInvoices = [];
  String _statusFilter = 'all'; // all | pending | warning | quarantined | failed | synced

  @override
  void initState() {
    super.initState();
    _loadAll();
  }

  Future<void> _loadAll() async {
    setState(() => _loading = true);
    try {
      final session = await SessionService.getSession();
      final menus = List<String>.from(session['menus'] ?? const []);
      final editable = List<String>.from(session['editable'] ?? const []);
      _canReviewQuarantine = AccessControl.hasOfflineQuarantineReviewAccess(
        menus,
        editable,
        sessionLoaded: true,
      );

      _summary = await SyncEngine.instance.refreshSummary(
        storeId: widget.storeId,
      );

      if (widget.storeId != null && widget.storeId! > 0) {
        _deviceConfig =
            await DeviceConfigService.getCachedConfig(widget.storeId!);
        _lastSnapshotAtMs =
            await MasterSyncService.getLastSnapshotAt(widget.storeId!);
      }

      final db = await LocalDatabase.instance.ensureInitialized();
      if (db != null) {
        final whereParts = <String>[];
        final whereArgs = <Object?>[];
        if (widget.storeId != null && widget.storeId! > 0) {
          whereParts.add('store_id = ?');
          whereArgs.add(widget.storeId);
        }
        if (_statusFilter == 'pending') {
          whereParts.add("sync_status IN ('pending', 'syncing', 'failed_retryable')");
        } else if (_statusFilter == 'warning') {
          whereParts.add("sync_status = 'synced_with_warning'");
        } else if (_statusFilter == 'quarantined') {
          whereParts.add("sync_status IN ('quarantined', 'quarantined_rejected')");
        } else if (_statusFilter == 'failed') {
          whereParts.add("sync_status = 'failed_manual'");
        } else if (_statusFilter == 'synced') {
          whereParts.add("sync_status = 'synced'");
        }

        final rows = await db.query(
          'local_invoices',
          where: whereParts.isEmpty ? null : whereParts.join(' AND '),
          whereArgs: whereArgs.isEmpty ? null : whereArgs,
          orderBy: 'local_id DESC',
          limit: 150,
        );
        _localInvoices =
            rows.map((r) => Map<String, dynamic>.from(r)).toList();
      }
    } catch (e) {
      debugPrint('[SyncQueueScreen] load error: $e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _handleSyncNow() async {
    if (_syncingNow) return;
    setState(() => _syncingNow = true);
    try {
      await SyncEngine.instance.syncNow();
      await _loadAll();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Proses sinkronisasi selesai diperiksa.'),
            backgroundColor: Color(0xFF1D273B),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _syncingNow = false);
    }
  }

  Future<void> _handleRefreshMaster() async {
    final sid = widget.storeId ?? _deviceConfig?.storeId ?? 0;
    final oid = widget.organisasiId ?? _deviceConfig?.organisasiId ?? 0;
    if (sid <= 0 || _refreshingMaster) return;

    setState(() => _refreshingMaster = true);
    try {
      final res = await MasterSyncService.syncSnapshot(
        storeId: sid,
        organisasiId: oid,
      );
      await _loadAll();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              res.success
                  ? 'Master data diperbarui (${res.productCount} produk, ${res.memberCount} member).'
                  : (res.message ?? 'Gagal refresh master data.'),
            ),
            backgroundColor: res.success ? Colors.green.shade700 : Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _refreshingMaster = false);
    }
  }

  Future<void> _handleExportBackup() async {
    final jsonStr = await SyncEngine.instance.exportQueueBackupJson(
      storeId: widget.storeId,
    );
    await Share.share(
      jsonStr,
      subject: 'Backup Antrean Offline POS (${DateTime.now().toIso8601String()})',
    );
  }

  String _formatTs(int? ms) {
    if (ms == null || ms <= 0) return '-';
    final dt = DateTime.fromMillisecondsSinceEpoch(ms);
    return '${dt.day.toString().padLeft(2, '0')}/${dt.month.toString().padLeft(2, '0')}/${dt.year} '
        '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final isOnline = ConnectivityService.instance.isOnline;
    final clockStatus = ClockService.instance.evaluateStatus();

    return Scaffold(
      backgroundColor: const Color(0xFFF5F6FA),
      appBar: AppBar(
        backgroundColor: const Color(0xFF1D273B),
        foregroundColor: Colors.white,
        title: const Text(
          'Antrean Sync Offline',
          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 17),
        ),
        actions: [
          if (_canReviewQuarantine)
            TextButton.icon(
              onPressed: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => OfflineQuarantineScreen(
                      storeId: widget.storeId,
                    ),
                  ),
                ).then((_) => _loadAll());
              },
              icon: const Icon(
                Icons.gpp_maybe_outlined,
                color: Colors.amberAccent,
                size: 18,
              ),
              label: const Text(
                'Karantina',
                style: TextStyle(color: Colors.amberAccent, fontSize: 12),
              ),
            ),
          IconButton(
            tooltip: 'Export Backup JSON',
            icon: const Icon(Icons.ios_share_rounded),
            onPressed: _handleExportBackup,
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _loadAll,
        child: ListView(
          padding: const EdgeInsets.all(14),
          children: [
            // Banner token expired
            if (_summary.authRequired)
              Container(
                margin: const EdgeInsets.only(bottom: 12),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.red.shade50,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: Colors.red.shade300),
                ),
                child: Row(
                  children: [
                    Icon(Icons.lock_clock, color: Colors.red.shade700),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Sesi login berakhir sehingga sync dijeda otomatis. Data transaksi lokal aman di perangkat — silakan login ulang untuk melanjutkan sync.',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: Colors.red.shade900,
                        ),
                      ),
                    ),
                  ],
                ),
              ),

            // Info perangkat & mode
            Card(
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          isOnline ? Icons.wifi : Icons.wifi_off_rounded,
                          color: isOnline ? Colors.green : Colors.orange,
                          size: 20,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Status: ${isOnline ? "Online" : "Offline"}  •  '
                            'Perangkat: ${_deviceConfig != null ? "Dev ${_deviceConfig!.deviceCode}" : "-"}',
                            style: const TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 14,
                            ),
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: (_deviceConfig?.offlineFirstEnabled ?? false)
                                ? Colors.green.shade50
                                : Colors.blueGrey.shade50,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            (_deviceConfig?.offlineFirstEnabled ?? false)
                                ? 'Mode Offline-First'
                                : 'Mode Online',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color:
                                  (_deviceConfig?.offlineFirstEnabled ?? false)
                                      ? Colors.green.shade800
                                      : Colors.blueGrey.shade700,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Snapshot master terakhir: ${_formatTs(_lastSnapshotAtMs)}  •  '
                      'Jam efektif: ${ClockService.formatWibDateTimeSql(clockStatus.effectiveNow)} WIB',
                      style: TextStyle(
                        fontSize: 12,
                        color: Colors.grey.shade700,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        ElevatedButton.icon(
                          onPressed: _syncingNow ? null : _handleSyncNow,
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFF1D273B),
                            foregroundColor: Colors.white,
                          ),
                          icon: _syncingNow
                              ? const SizedBox(
                                  width: 14,
                                  height: 14,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : const Icon(Icons.sync_rounded, size: 18),
                          label: const Text('Sync Sekarang'),
                        ),
                        if ((widget.storeId ?? _deviceConfig?.storeId ?? 0) > 0)
                          OutlinedButton.icon(
                            onPressed:
                                _refreshingMaster ? null : _handleRefreshMaster,
                            icon: _refreshingMaster
                                ? const SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(Icons.cloud_download_outlined,
                                    size: 18),
                            label: const Text('Refresh Master'),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),

            const SizedBox(height: 10),

            // Ringkasan count
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _StatChip(
                  label: 'Pending',
                  count: _summary.pendingCount + _summary.syncingCount,
                  color: Colors.orange.shade800,
                  selected: _statusFilter == 'pending',
                  onTap: () {
                    setState(() => _statusFilter =
                        _statusFilter == 'pending' ? 'all' : 'pending');
                    _loadAll();
                  },
                ),
                _StatChip(
                  label: 'Tersinkron',
                  count: _summary.syncedCount,
                  color: Colors.green.shade700,
                  selected: _statusFilter == 'synced',
                  onTap: () {
                    setState(() => _statusFilter =
                        _statusFilter == 'synced' ? 'all' : 'synced');
                    _loadAll();
                  },
                ),
                _StatChip(
                  label: 'Warning',
                  count: _summary.warningCount,
                  color: Colors.amber.shade900,
                  selected: _statusFilter == 'warning',
                  onTap: () {
                    setState(() => _statusFilter =
                        _statusFilter == 'warning' ? 'all' : 'warning');
                    _loadAll();
                  },
                ),
                _StatChip(
                  label: 'Karantina',
                  count: _summary.quarantinedCount,
                  color: Colors.deepPurple,
                  selected: _statusFilter == 'quarantined',
                  onTap: () {
                    setState(() => _statusFilter =
                        _statusFilter == 'quarantined' ? 'all' : 'quarantined');
                    _loadAll();
                  },
                ),
                _StatChip(
                  label: 'Gagal',
                  count: _summary.failedCount,
                  color: Colors.red.shade700,
                  selected: _statusFilter == 'failed',
                  onTap: () {
                    setState(() => _statusFilter =
                        _statusFilter == 'failed' ? 'all' : 'failed');
                    _loadAll();
                  },
                ),
                _StatChip(
                  label: 'WA/Email',
                  count: _summary.queuedNotifCount,
                  color: Colors.blue.shade700,
                  selected: false,
                  onTap: () {},
                ),
              ],
            ),

            const SizedBox(height: 12),

            if (_loading)
              const Padding(
                padding: EdgeInsets.all(32),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_localInvoices.isEmpty)
              Padding(
                padding: const EdgeInsets.all(32),
                child: Center(
                  child: Text(
                    'Tidak ada transaksi lokal pada filter ini.',
                    style: TextStyle(color: Colors.grey.shade600),
                  ),
                ),
              )
            else
              ..._localInvoices.map(_buildInvoiceCard),
          ],
        ),
      ),
    );
  }

  Widget _buildInvoiceCard(Map<String, dynamic> row) {
    final localId = (row['local_id'] as num?)?.toInt() ?? 0;
    final printed = (row['printed_kode'] ?? '').toString();
    final serverKode = (row['server_kode'] ?? '').toString().trim();
    final renamed = serverKode.isNotEmpty && serverKode != printed;
    final status = (row['sync_status'] ?? 'pending').toString();
    final total = (row['total'] as num?)?.toDouble() ?? 0;
    final createdAt = (row['device_created_at'] ?? '').toString();
    final lastErr = (row['last_error'] ?? '').toString().trim();
    final rawWarnings = (row['sync_warnings'] ?? '').toString().trim();

    List<dynamic> parsedWarnings = const [];
    if (rawWarnings.isNotEmpty) {
      try {
        final dec = jsonDecode(rawWarnings);
        if (dec is List) parsedWarnings = dec;
      } catch (_) {}
    }

    final badge = _statusBadge(status);

    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        renamed ? '$printed -> $serverKode' : printed,
                        style: const TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 14,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '$createdAt  •  ${row['cara_bayar_nama'] ?? '-'}',
                        style: TextStyle(
                          fontSize: 12,
                          color: Colors.grey.shade600,
                        ),
                      ),
                    ],
                  ),
                ),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      'Rp ${CurrencyFormat.format(total)}',
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 14,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: badge.bg,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        badge.label,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: badge.fg,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
            if (lastErr.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                lastErr,
                style: TextStyle(
                  fontSize: 12,
                  color: status.startsWith('quarantined')
                      ? Colors.deepPurple.shade700
                      : Colors.red.shade700,
                ),
              ),
            ],
            if (parsedWarnings.isNotEmpty) ...[
              const SizedBox(height: 6),
              ...parsedWarnings.take(4).map((w) {
                final msg = w is Map
                    ? (w['message'] ?? w['code'] ?? '').toString()
                    : w.toString();
                return Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(
                    '• $msg',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: Colors.amber.shade900,
                    ),
                  ),
                );
              }),
            ],
            if (status == 'failed_manual' || status == 'failed_retryable') ...[
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerRight,
                child: OutlinedButton.icon(
                  onPressed: () async {
                    await SyncEngine.instance.retryInvoice(localId);
                    await _loadAll();
                  },
                  icon: const Icon(Icons.refresh, size: 16),
                  label: const Text('Coba Sync Ulang'),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  ({String label, Color bg, Color fg}) _statusBadge(String status) {
    switch (status) {
      case 'synced':
        return (
          label: 'Tersinkron',
          bg: Colors.green.shade50,
          fg: Colors.green.shade800,
        );
      case 'synced_with_warning':
        return (
          label: 'Warning / Renamed',
          bg: Colors.amber.shade50,
          fg: Colors.amber.shade900,
        );
      case 'quarantined':
        return (
          label: 'Karantina (Menunggu SPV)',
          bg: Colors.deepPurple.shade50,
          fg: Colors.deepPurple.shade800,
        );
      case 'quarantined_rejected':
        return (
          label: 'Ditolak Karantina',
          bg: Colors.red.shade50,
          fg: Colors.red.shade800,
        );
      case 'failed_manual':
        return (
          label: 'Gagal Sync',
          bg: Colors.red.shade50,
          fg: Colors.red.shade800,
        );
      case 'syncing':
        return (
          label: 'Sedang Sync...',
          bg: Colors.blue.shade50,
          fg: Colors.blue.shade800,
        );
      default:
        return (
          label: 'Menunggu Sync',
          bg: Colors.orange.shade50,
          fg: Colors.orange.shade900,
        );
    }
  }
}

class _StatChip extends StatelessWidget {
  final String label;
  final int count;
  final Color color;
  final bool selected;
  final VoidCallback onTap;

  const _StatChip({
    required this.label,
    required this.count,
    required this.color,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(18),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? color : Colors.white,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: color.withValues(alpha: 0.6)),
        ),
        child: Text(
          '$label: $count',
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: selected ? Colors.white : color,
          ),
        ),
      ),
    );
  }
}
