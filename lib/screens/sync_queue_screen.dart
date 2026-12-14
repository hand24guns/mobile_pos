import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../local/clock_service.dart';
import '../local/device_config_service.dart';
import '../local/local_sync_monitor_repository.dart';
import '../local/master_sync_service.dart';
import '../services/api_service.dart';
import '../services/connectivity_service.dart';
import '../services/sync_engine.dart';
import '../utils/currency_format.dart';
import 'login_screen.dart';

const Color _navy = Color(0xFF1D273B);
const Color _bgGray = Color(0xFFF4F6F9);

enum _QueueFilter { all, pending, warning, failed, synced, notifications }

/// Halaman Monitor Antrean Sync & Data Offline (Phase 5).
///
/// Dapat dibuka dari:
/// - Chip status sync di AppBar `PenjualanScreen` & `HomeScreen`
/// - Layar gagal verifikasi shift offline saat masuk POS
/// - Sidebar `PengaturanScreen` (`embedded: true`)
class SyncQueueScreen extends ConsumerStatefulWidget {
  final int? storeId;
  final int? organisasiId;
  final bool embedded;

  /// Override opsional untuk unit/widget test agar share tidak memanggil platform channel.
  final Future<void> Function(String jsonContent, String fileName)?
      onExportOverride;

  const SyncQueueScreen({
    super.key,
    this.storeId,
    this.organisasiId,
    this.embedded = false,
    this.onExportOverride,
  });

  @override
  ConsumerState<SyncQueueScreen> createState() => _SyncQueueScreenState();
}

class _SyncQueueScreenState extends ConsumerState<SyncQueueScreen> {
  SyncQueueOverview _overview = const SyncQueueOverview();
  bool _isLoading = true;
  bool _isRefreshingMaster = false;
  bool _isExporting = false;
  _QueueFilter _filter = _QueueFilter.all;
  StreamSubscription<SyncEngineState>? _syncSub;

  @override
  void initState() {
    super.initState();
    _loadOverview();
    _syncSub = SyncEngine.instance.stateStream.listen((_) {
      if (mounted) {
        _loadOverview(silent: true);
      }
    });
  }

  @override
  void dispose() {
    _syncSub?.cancel();
    super.dispose();
  }

  Future<void> _loadOverview({bool silent = false}) async {
    if (!silent && mounted) {
      setState(() => _isLoading = true);
    }
    final data = await LocalSyncMonitorRepository.loadOverview(
      storeId: widget.storeId,
    );
    if (!mounted) return;
    setState(() {
      _overview = data;
      _isLoading = false;
    });
  }

  LocalDeviceConfig? get _primaryDeviceConfig {
    if (_overview.deviceConfigs.isEmpty) return null;
    if (widget.storeId != null && widget.storeId! > 0) {
      for (final c in _overview.deviceConfigs) {
        if (c.storeId == widget.storeId) return c;
      }
    }
    return _overview.deviceConfigs.first;
  }

  Future<void> _handleSyncNow() async {
    final isOnline = await ConnectivityService.instance.checkOnlineNow();
    if (!isOnline) {
      _showSnack(
        'Perangkat sedang offline. Sync otomatis berjalan saat sinyal kembali.',
        backgroundColor: Colors.orange.shade800,
      );
      return;
    }

    final summary = await SyncEngine.instance.syncNow(force: true);
    await _loadOverview(silent: true);
    if (!mounted) return;

    if (summary.pausedForAuth) {
      _showSnack(
        'Sesi login berakhir. Silakan login ulang untuk melanjutkan sync.',
        backgroundColor: Colors.red.shade700,
      );
      return;
    }
    if (summary.skippedNoToken) {
      _showSnack(
        'Belum ada sesi login aktif. Login terlebih dahulu untuk sinkronisasi.',
        backgroundColor: Colors.orange.shade800,
      );
      return;
    }

    final parts = <String>[];
    if (summary.invoicesSynced > 0) {
      parts.add('${summary.invoicesSynced} invoice tersinkron');
    }
    if (summary.invoicesWithWarning > 0) {
      parts.add('${summary.invoicesWithWarning} invoice dgn warning/rename');
    }
    if (summary.notificationsSent > 0) {
      parts.add('${summary.notificationsSent} WA/Email terkirim');
    }
    if (summary.printsSent > 0) {
      parts.add('${summary.printsSent} log cetak');
    }
    if (summary.invoicesFailedManual > 0) {
      parts.add('${summary.invoicesFailedManual} gagal permanen');
    }
    if (summary.invoicesFailedRetryable > 0) {
      parts.add('${summary.invoicesFailedRetryable} akan dicoba ulang');
    }

    if (parts.isEmpty) {
      _showSnack(
        'Semua antrean sinkronisasi sudah bersih.',
        backgroundColor: Colors.green.shade700,
      );
    } else {
      final hasFailure =
          summary.invoicesFailedManual > 0 || summary.invoicesFailedRetryable > 0;
      _showSnack(
        'Sync selesai: ${parts.join(', ')}.',
        backgroundColor:
            hasFailure ? Colors.orange.shade800 : Colors.green.shade700,
      );
    }
  }

  Future<void> _handleRefreshMaster() async {
    if (_isRefreshingMaster) return;
    final isOnline = await ConnectivityService.instance.checkOnlineNow();
    if (!isOnline) {
      _showSnack(
        'Refresh Master Data membutuhkan koneksi internet.',
        backgroundColor: Colors.orange.shade800,
      );
      return;
    }

    final cfg = _primaryDeviceConfig;
    final targetStoreId = widget.storeId ?? cfg?.storeId ?? 0;
    final targetOrgId = widget.organisasiId ?? cfg?.organisasiId ?? 0;

    if (targetStoreId <= 0) {
      _showSnack(
        'Outlet belum terdaftar di perangkat ini. Masuk ke menu Penjualan terlebih dahulu.',
        backgroundColor: Colors.orange.shade800,
      );
      return;
    }

    setState(() => _isRefreshingMaster = true);
    try {
      await DeviceConfigService.registerDevice(
        storeId: targetStoreId,
        organisasiId: targetOrgId,
      );
      final res = await MasterSyncService.syncSnapshot(
        storeId: targetStoreId,
        organisasiId: targetOrgId,
        minInterval: null, // force refresh
      );
      await _loadOverview(silent: true);
      if (!mounted) return;
      if (res.success) {
        _showSnack(
          'Master data diperbarui (${res.productCount} produk, ${res.memberCount} member).',
          backgroundColor: Colors.green.shade700,
        );
      } else {
        _showSnack(
          res.message ?? 'Gagal memperbarui master data.',
          backgroundColor: Colors.red.shade700,
        );
      }
    } finally {
      if (mounted) setState(() => _isRefreshingMaster = false);
    }
  }

  Future<void> _handleExportBackup() async {
    if (_isExporting) return;
    setState(() => _isExporting = true);
    try {
      final jsonStr = await LocalSyncMonitorRepository.buildQueueBackupJson(
        storeId: widget.storeId,
      );
      final wibNow = ClockService.toWibDateTime(ClockService.instance.effectiveNow());
      final stamp =
          '${wibNow.year}${wibNow.month.toString().padLeft(2, '0')}${wibNow.day.toString().padLeft(2, '0')}_'
          '${wibNow.hour.toString().padLeft(2, '0')}${wibNow.minute.toString().padLeft(2, '0')}${wibNow.second.toString().padLeft(2, '0')}';
      final fileName = 'pos_sync_backup_$stamp.json';

      if (widget.onExportOverride != null) {
        await widget.onExportOverride!(jsonStr, fileName);
      } else {
        try {
          final tmpDir = await getTemporaryDirectory();
          final file = File('${tmpDir.path}/$fileName');
          await file.writeAsString(jsonStr, flush: true);
          await Share.shareXFiles(
            [XFile(file.path, mimeType: 'application/json')],
            subject: 'Backup Antrean Sync POS ($stamp)',
            text:
                'Backup antrean sinkronisasi Mobile POS (${_overview.pendingCount} pending, ${_overview.failedCount} gagal).',
          );
        } catch (_) {
          await Share.share(
            jsonStr,
            subject: 'Backup Antrean Sync POS ($stamp)',
          );
        }
      }
    } catch (e) {
      if (mounted) {
        _showSnack('Gagal export backup JSON: $e', backgroundColor: Colors.red);
      }
    } finally {
      if (mounted) setState(() => _isExporting = false);
    }
  }

  Future<void> _retryInvoice(LocalSyncInvoiceEntry entry) async {
    final ok = await SyncEngine.instance.retryInvoice(
      entry.localId,
      triggerImmediateSync: false,
    );
    if (!ok) {
      _showSnack('Invoice tidak dapat di-retry.', backgroundColor: Colors.orange);
      return;
    }
    if (ConnectivityService.instance.isOnline &&
        !SyncEngine.instance.state.authRequired) {
      await SyncEngine.instance.syncNow(force: true);
    }
    await _loadOverview(silent: true);
    _showSnack(
      'Retry dijadwalkan untuk ${entry.displayKode}.',
      backgroundColor: _navy,
    );
  }

  Future<void> _retryNotification(LocalSyncNotificationEntry entry) async {
    final ok = await SyncEngine.instance.retryNotification(
      entry.id,
      triggerImmediateSync: false,
    );
    if (!ok) return;
    if (ConnectivityService.instance.isOnline &&
        !SyncEngine.instance.state.authRequired) {
      await SyncEngine.instance.syncNow(force: true);
    }
    await _loadOverview(silent: true);
    _showSnack(
      'Antrean ${entry.channel.toUpperCase()} dijadwalkan ulang.',
      backgroundColor: _navy,
    );
  }

  void _showWarningsDetail(LocalSyncInvoiceEntry entry) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        title: Row(
          children: [
            Icon(
              entry.syncStatus == 'failed_manual'
                  ? Icons.error_outline
                  : Icons.warning_amber_rounded,
              color: entry.syncStatus == 'failed_manual'
                  ? Colors.red.shade700
                  : Colors.amber.shade800,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Detail Sync — ${entry.displayKode}',
                style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _metaLine('Nomor Cetak (Struk)', entry.printedKode),
              if (entry.isRenamed)
                _metaLine('Nomor Final Server', entry.serverKode ?? '-'),
              _metaLine('Client TX UUID', entry.clientTxUuid),
              _metaLine('Waktu Transaksi', entry.deviceCreatedAt),
              _metaLine('Status Sync', _statusLabel(entry.syncStatus)),
              if (entry.lastError != null && entry.lastError!.trim().isNotEmpty) ...[
                const SizedBox(height: 10),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.red.shade50,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: Colors.red.shade200),
                  ),
                  child: Text(
                    entry.lastError!,
                    style: TextStyle(fontSize: 12.5, color: Colors.red.shade900),
                  ),
                ),
              ],
              if (entry.syncWarnings.isNotEmpty) ...[
                const SizedBox(height: 12),
                const Text(
                  'Catatan Warning Server:',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                ),
                const SizedBox(height: 6),
                for (final w in entry.syncWarnings)
                  Container(
                    width: double.infinity,
                    margin: const EdgeInsets.only(bottom: 6),
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: Colors.amber.shade50,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: Colors.amber.shade300),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if ((w['code'] ?? '').toString().isNotEmpty)
                          Text(
                            w['code'].toString(),
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.bold,
                              color: Colors.amber.shade900,
                            ),
                          ),
                        Text(
                          (w['message'] ?? w.toString()).toString(),
                          style: TextStyle(
                            fontSize: 12.5,
                            color: Colors.amber.shade900,
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ],
          ),
        ),
        actions: [
          if (entry.canRetry)
            OutlinedButton.icon(
              onPressed: () {
                Navigator.pop(ctx);
                _retryInvoice(entry);
              },
              icon: const Icon(Icons.refresh, size: 16),
              label: const Text('Retry'),
            ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx),
            style: ElevatedButton.styleFrom(
              backgroundColor: _navy,
              foregroundColor: Colors.white,
            ),
            child: const Text('Tutup'),
          ),
        ],
      ),
    );
  }

  Widget _metaLine(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 126,
            child: Text(
              label,
              style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }

  void _showSnack(String message, {Color backgroundColor = _navy}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: backgroundColor,
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  List<LocalSyncInvoiceEntry> get _filteredInvoices {
    return _overview.invoices.where((e) {
      switch (_filter) {
        case _QueueFilter.all:
          return true;
        case _QueueFilter.pending:
          return e.syncStatus == 'pending' ||
              e.syncStatus == 'syncing' ||
              e.syncStatus == 'failed_retryable';
        case _QueueFilter.warning:
          return e.syncStatus == 'synced_with_warning';
        case _QueueFilter.failed:
          return e.syncStatus == 'failed_manual';
        case _QueueFilter.synced:
          return e.syncStatus == 'synced';
        case _QueueFilter.notifications:
          return false;
      }
    }).toList();
  }

  String _formatEpochWib(int? epochMs) {
    if (epochMs == null || epochMs <= 0) return 'Belum pernah';
    final dt = DateTime.fromMillisecondsSinceEpoch(epochMs);
    return '${ClockService.formatWibDateTimeSql(dt)} WIB';
  }

  String _statusLabel(String status) {
    switch (status) {
      case 'pending':
        return 'Menunggu Sync';
      case 'syncing':
        return 'Sedang Sync';
      case 'failed_retryable':
        return 'Retry Otomatis';
      case 'failed_manual':
        return 'Gagal Sync';
      case 'synced_with_warning':
        return 'Warning / Renamed';
      case 'synced':
        return 'Tersinkron';
      default:
        return status;
    }
  }

  Color _statusColor(String status) {
    switch (status) {
      case 'synced':
        return Colors.green.shade700;
      case 'synced_with_warning':
        return Colors.amber.shade800;
      case 'failed_manual':
      case 'failed_permanent':
        return Colors.red.shade700;
      case 'sent':
        return Colors.green.shade700;
      default:
        return Colors.orange.shade800;
    }
  }

  @override
  Widget build(BuildContext context) {
    final isOnline = ref.watch(connectivityStatusProvider).valueOrNull ??
        ConnectivityService.instance.isOnline;
    final syncState = ref.watch(syncEngineStateProvider).valueOrNull ??
        SyncEngine.instance.state;
    final clockStatus = ClockService.instance.evaluateStatus();
    final cfg = _primaryDeviceConfig;

    final body = _isLoading
        ? const Center(child: CircularProgressIndicator())
        : RefreshIndicator(
            onRefresh: () => _loadOverview(silent: false),
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (widget.embedded) ...[
                  Row(
                    children: [
                      const Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Antrean Sync & Mode Offline',
                              style: TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.bold,
                                color: _navy,
                              ),
                            ),
                            Text(
                              'Pantau transaksi lokal, WA/Email, & master snapshot',
                              style: TextStyle(fontSize: 12, color: Colors.grey),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        onPressed: () => _loadOverview(silent: false),
                        icon: const Icon(Icons.refresh, color: _navy),
                        tooltip: 'Muat ulang',
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                ],

                // ── Banner Auth Expired ──
                if (syncState.authRequired) ...[
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFDECEA),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: Colors.red.shade300),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.lock_clock_outlined, color: Colors.red.shade800),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            syncState.authErrorMessage ??
                                'Sesi login berakhir. Login ulang untuk melanjutkan sinkronisasi.',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: Colors.red.shade900,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        ElevatedButton(
                          onPressed: () {
                            Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (_) => const LoginScreen(),
                              ),
                            );
                          },
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.red.shade700,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 8,
                            ),
                          ),
                          child: const Text('Login Ulang'),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                ],

                // ── Banner Clock Skew ──
                if (clockStatus.hasWarning) ...[
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: clockStatus.isSevere
                          ? Colors.red.shade50
                          : Colors.amber.shade50,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: clockStatus.isSevere
                            ? Colors.red.shade300
                            : Colors.amber.shade400,
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          Icons.schedule_rounded,
                          color: clockStatus.isSevere
                              ? Colors.red.shade800
                              : Colors.amber.shade900,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            clockStatus.message,
                            style: TextStyle(
                              fontSize: 12.5,
                              color: clockStatus.isSevere
                                  ? Colors.red.shade900
                                  : Colors.amber.shade900,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                ],

                // ── Info Device & Mode Aktif ──
                _buildDeviceInfoCard(cfg, isOnline, syncState),
                const SizedBox(height: 12),

                // ── Tombol Aksi Utama ──
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    ElevatedButton.icon(
                      onPressed: syncState.isSyncing ? null : _handleSyncNow,
                      icon: syncState.isSyncing
                          ? const SizedBox(
                              width: 15,
                              height: 15,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(Icons.sync_rounded, size: 18),
                      label: Text(
                        syncState.isSyncing
                            ? 'Menyinkronkan...'
                            : 'Sync Sekarang',
                      ),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: _navy,
                        foregroundColor: Colors.white,
                      ),
                    ),
                    OutlinedButton.icon(
                      onPressed:
                          _isRefreshingMaster ? null : _handleRefreshMaster,
                      icon: _isRefreshingMaster
                          ? const SizedBox(
                              width: 15,
                              height: 15,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.cloud_download_outlined, size: 18),
                      label: const Text('Refresh Master Data'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _isExporting ? null : _handleExportBackup,
                      icon: _isExporting
                          ? const SizedBox(
                              width: 15,
                              height: 15,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.ios_share_rounded, size: 18),
                      label: const Text('Export Backup JSON'),
                    ),
                  ],
                ),
                const SizedBox(height: 14),

                // ── Kartu Ringkasan ──
                _buildSummaryGrid(),
                const SizedBox(height: 14),

                // ── Tab Filter ──
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      _filterPill(
                        'Semua (${_overview.invoices.length})',
                        _QueueFilter.all,
                      ),
                      _filterPill(
                        'Pending (${_overview.pendingCount})',
                        _QueueFilter.pending,
                      ),
                      _filterPill(
                        'Warning/Rename (${_overview.warningCount})',
                        _QueueFilter.warning,
                      ),
                      _filterPill(
                        'Gagal (${_overview.failedCount})',
                        _QueueFilter.failed,
                      ),
                      _filterPill(
                        'Tersinkron (${_overview.syncedCount})',
                        _QueueFilter.synced,
                      ),
                      _filterPill(
                        'Antrean WA/Email (${_overview.notifications.length})',
                        _QueueFilter.notifications,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),

                // ── Daftar Item ──
                if (_filter == _QueueFilter.notifications)
                  _buildNotificationList()
                else
                  _buildInvoiceList(),
              ],
            ),
          );

    if (widget.embedded) {
      return Container(color: _bgGray, child: body);
    }

    return Scaffold(
      backgroundColor: _bgGray,
      appBar: AppBar(
        backgroundColor: _navy,
        foregroundColor: Colors.white,
        title: const Text(
          'Antrean Sync',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        actions: [
          IconButton(
            onPressed: () => _loadOverview(silent: false),
            icon: const Icon(Icons.refresh),
            tooltip: 'Muat ulang',
          ),
        ],
      ),
      body: SafeArea(child: body),
    );
  }

  Widget _buildDeviceInfoCard(
    LocalDeviceConfig? cfg,
    bool isOnline,
    SyncEngineState syncState,
  ) {
    final modeLabel = (cfg != null && cfg.offlineFirstEnabled && cfg.isActive)
        ? 'Offline-First Aktif'
        : 'Online Eksisting';
    final modeColor = (cfg != null && cfg.offlineFirstEnabled && cfg.isActive)
        ? Colors.green.shade700
        : Colors.blueGrey.shade700;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.grey.shade200),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: _navy.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: isOnline ? Colors.green : Colors.orange,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      cfg != null && cfg.deviceCode.isNotEmpty
                          ? 'Dev ${cfg.deviceCode}'
                          : 'Belum Terdaftar',
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 13,
                        color: _navy,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      isOnline ? '· Online' : '· Offline',
                      style: TextStyle(
                        fontSize: 12,
                        color: isOnline
                            ? Colors.green.shade700
                            : Colors.orange.shade800,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: modeColor.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  modeLabel,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: modeColor,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 16,
            runSpacing: 6,
            children: [
              _infoText(
                'Refresh Master Terakhir',
                _formatEpochWib(cfg?.lastSnapshotAt),
              ),
              _infoText(
                'Sync Terakhir',
                _formatEpochWib(syncState.lastSyncAtMs),
              ),
              _infoText('Server', ApiService.baseUrl),
            ],
          ),
        ],
      ),
    );
  }

  Widget _infoText(String label, String value) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          style: TextStyle(fontSize: 11, color: Colors.grey.shade600),
        ),
        Text(
          value,
          style: const TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
            color: _navy,
          ),
        ),
      ],
    );
  }

  Widget _buildSummaryGrid() {
    final cards = [
      (
        'Pending',
        _overview.pendingCount,
        Colors.orange.shade800,
        Icons.cloud_upload_outlined,
        _QueueFilter.pending,
      ),
      (
        'Tersinkron',
        _overview.syncedCount,
        Colors.green.shade700,
        Icons.cloud_done_outlined,
        _QueueFilter.synced,
      ),
      (
        'Warning/Rename',
        _overview.warningCount,
        Colors.amber.shade800,
        Icons.warning_amber_rounded,
        _QueueFilter.warning,
      ),
      (
        'Gagal',
        _overview.failedCount,
        Colors.red.shade700,
        Icons.error_outline_rounded,
        _QueueFilter.failed,
      ),
      (
        'Antrean WA/Email',
        _overview.queuedNotifCount + _overview.failedNotifCount,
        Colors.indigo.shade700,
        Icons.mark_email_unread_outlined,
        _QueueFilter.notifications,
      ),
    ];

    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: cards.map((c) {
        final selected = _filter == c.$5;
        return InkWell(
          onTap: () => setState(() => _filter = c.$5),
          borderRadius: BorderRadius.circular(10),
          child: Container(
            width: 148,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: selected ? c.$3.withValues(alpha: 0.08) : Colors.white,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: selected ? c.$3 : Colors.grey.shade200,
                width: selected ? 1.6 : 1,
              ),
            ),
            child: Row(
              children: [
                Icon(c.$4, color: c.$3, size: 22),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${c.$2}',
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.bold,
                          color: c.$3,
                        ),
                      ),
                      Text(
                        c.$1,
                        style: TextStyle(
                          fontSize: 11,
                          color: Colors.grey.shade700,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      }).toList(),
    );
  }

  Widget _filterPill(String label, _QueueFilter value) {
    final active = _filter == value;
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: ChoiceChip(
        label: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: active ? FontWeight.bold : FontWeight.w500,
            color: active ? Colors.white : _navy,
          ),
        ),
        selected: active,
        selectedColor: _navy,
        backgroundColor: Colors.white,
        onSelected: (_) => setState(() => _filter = value),
      ),
    );
  }

  Widget _buildInvoiceList() {
    final list = _filteredInvoices;
    if (list.isEmpty) {
      return Container(
        padding: const EdgeInsets.symmetric(vertical: 40),
        alignment: Alignment.center,
        child: Column(
          children: [
            Icon(Icons.cloud_done_outlined, size: 44, color: Colors.grey.shade400),
            const SizedBox(height: 8),
            Text(
              'Tidak ada data pada filter ini.',
              style: TextStyle(color: Colors.grey.shade600, fontSize: 13.5),
            ),
          ],
        ),
      );
    }

    return Column(
      children: list.map(_buildInvoiceCard).toList(),
    );
  }

  Widget _buildInvoiceCard(LocalSyncInvoiceEntry entry) {
    final color = _statusColor(entry.syncStatus);
    final label = _statusLabel(entry.syncStatus);

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: entry.syncStatus == 'failed_manual'
              ? Colors.red.shade200
              : (entry.syncStatus == 'synced_with_warning'
                  ? Colors.amber.shade300
                  : Colors.grey.shade200),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      entry.displayKode,
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 14,
                        color: _navy,
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: color.withValues(alpha: 0.10),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: color.withValues(alpha: 0.35)),
                      ),
                      child: Text(
                        entry.retryCount > 0 && !entry.isSynced
                            ? '$label (#${entry.retryCount})'
                            : label,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: color,
                        ),
                      ),
                    ),
                    if (entry.isRenamed)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.amber.shade50,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: Colors.amber.shade400),
                        ),
                        child: Text(
                          'Struk: ${entry.printedKode}',
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w600,
                            color: Colors.amber.shade900,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              Text(
                'Rp ${CurrencyFormat.format(entry.total)}',
                style: const TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 14,
                  color: _navy,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            [
              if (entry.storeName.isNotEmpty) entry.storeName,
              entry.deviceCreatedAt,
              if (entry.caraBayarNama.isNotEmpty) entry.caraBayarNama,
              if (entry.memberNama.isNotEmpty) 'Member: ${entry.memberNama}',
            ].join(' • '),
            style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
          ),
          if (entry.lastError != null && entry.lastError!.trim().isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              'Error: ${entry.lastError}',
              style: TextStyle(
                fontSize: 12,
                color: Colors.red.shade700,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
          if (entry.syncWarnings.isNotEmpty) ...[
            const SizedBox(height: 6),
            InkWell(
              onTap: () => _showWarningsDetail(entry),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                decoration: BoxDecoration(
                  color: Colors.amber.shade50,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: Colors.amber.shade300),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.info_outline,
                      size: 14,
                      color: Colors.amber.shade900,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        '${entry.syncWarnings.length} warning — tap untuk lihat detail'
                        '${entry.isRenamed ? ' (Rename -R1)' : ''}',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: Colors.amber.shade900,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton.icon(
                onPressed: () => _showWarningsDetail(entry),
                icon: const Icon(Icons.visibility_outlined, size: 16),
                label: const Text('Detail'),
              ),
              if (entry.canRetry) ...[
                const SizedBox(width: 6),
                ElevatedButton.icon(
                  onPressed: () => _retryInvoice(entry),
                  icon: const Icon(Icons.refresh, size: 16),
                  label: const Text('Retry'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _navy,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    minimumSize: Size.zero,
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildNotificationList() {
    final list = _overview.notifications;
    if (list.isEmpty) {
      return Container(
        padding: const EdgeInsets.symmetric(vertical: 40),
        alignment: Alignment.center,
        child: Text(
          'Belum ada antrean WA / Email.',
          style: TextStyle(color: Colors.grey.shade600, fontSize: 13.5),
        ),
      );
    }

    return Column(
      children: list.map((n) {
        final color = _statusColor(n.status);
        final isWa = n.channel == 'wa';
        return Container(
          margin: const EdgeInsets.only(bottom: 8),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: Colors.grey.shade200),
          ),
          child: Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: (isWa ? Colors.green : Colors.blue).withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(
                  isWa ? Icons.chat_outlined : Icons.email_outlined,
                  color: isWa ? Colors.green.shade700 : Colors.blue.shade700,
                  size: 18,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(
                          '${isWa ? 'WhatsApp' : 'Email'} • ${n.invoiceKode}',
                          style: const TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 13,
                            color: _navy,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: color.withValues(alpha: 0.10),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            n.status,
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                              color: color,
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (n.recipient.isNotEmpty)
                      Text(
                        'Tujuan: ${n.recipient}',
                        style: TextStyle(
                          fontSize: 12,
                          color: Colors.grey.shade700,
                        ),
                      ),
                    if (n.lastError != null && n.lastError!.trim().isNotEmpty)
                      Text(
                        n.lastError!,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: Colors.red.shade700,
                        ),
                      ),
                  ],
                ),
              ),
              if (n.canRetry)
                TextButton.icon(
                  onPressed: () => _retryNotification(n),
                  icon: const Icon(Icons.refresh, size: 15),
                  label: const Text('Retry'),
                ),
            ],
          ),
        );
      }).toList(),
    );
  }
}
