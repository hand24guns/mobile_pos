import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../screens/sync_queue_screen.dart';
import '../services/connectivity_service.dart';
import '../services/sync_engine.dart';

/// Chip indikator status konektivitas, kode device (`Dev A`), & badge antrean
/// sync di AppBar `PenjualanScreen` dan header `HomeScreen` (Phase 5).
///
/// - Dot hijau = online, dot oranye = offline, dot merah = `authRequired` / gagal manual.
/// - Badge angka menampilkan jumlah antrean (`pending` / `warning` / `!` saat `authRequired`).
/// - Tap membuka [SyncQueueScreen].
class SyncStatusChip extends ConsumerWidget {
  final String deviceCode;
  final int? storeId;
  final int? organisasiId;
  final bool compact;
  final VoidCallback? onReturned;

  const SyncStatusChip({
    super.key,
    this.deviceCode = '',
    this.storeId,
    this.organisasiId,
    this.compact = false,
    this.onReturned,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isOnline = ref.watch(connectivityStatusProvider).valueOrNull ??
        ConnectivityService.instance.isOnline;
    final syncState = ref.watch(syncEngineStateProvider).valueOrNull ??
        SyncEngine.instance.state;

    final cleanCode = deviceCode.trim().toUpperCase();
    final label = cleanCode.isNotEmpty
        ? 'Dev $cleanCode'
        : (isOnline ? 'Online' : 'Offline');

    final int pendingAndFailed =
        syncState.totalPendingOutbox + syncState.failedManualInvoices;
    final bool showAuthBadge = syncState.authRequired;
    final bool showErrorBadge =
        !showAuthBadge && syncState.failedManualInvoices > 0;
    final bool showPendingBadge =
        !showAuthBadge && !showErrorBadge && pendingAndFailed > 0;
    final bool showWarningBadge =
        !showAuthBadge &&
        !showErrorBadge &&
        !showPendingBadge &&
        syncState.warningInvoices > 0;

    final Color dotColor = showAuthBadge || showErrorBadge
        ? const Color(0xFFEF4444)
        : (isOnline ? const Color(0xFF22C55E) : const Color(0xFFF59E0B));

    String? badgeText;
    Color? badgeColor;
    if (showAuthBadge) {
      badgeText = '!';
      badgeColor = const Color(0xFFDC2626);
    } else if (showErrorBadge) {
      badgeText = '$pendingAndFailed';
      badgeColor = const Color(0xFFDC2626);
    } else if (showPendingBadge) {
      badgeText = '$pendingAndFailed';
      badgeColor = const Color(0xFFEA580C);
    } else if (showWarningBadge) {
      badgeText = '${syncState.warningInvoices}';
      badgeColor = const Color(0xFFD97706);
    }

    final tooltipParts = <String>[
      cleanCode.isNotEmpty ? 'Perangkat Dev $cleanCode' : 'Status Sync',
      isOnline ? 'Online' : 'Offline',
      if (showAuthBadge) 'Perlu login ulang untuk sync',
      if (pendingAndFailed > 0) '$pendingAndFailed antrean belum sync',
      if (syncState.warningInvoices > 0)
        '${syncState.warningInvoices} warning/rename',
      'Tap untuk buka Antrean Sync',
    ];

    return Tooltip(
      message: tooltipParts.join(' · '),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: () async {
            await Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => SyncQueueScreen(
                  storeId: storeId,
                  organisasiId: organisasiId,
                ),
              ),
            );
            onReturned?.call();
          },
          borderRadius: BorderRadius.circular(20),
          child: Container(
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 8 : 10,
              vertical: compact ? 4 : 6,
            ),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: showAuthBadge || showErrorBadge
                    ? Colors.redAccent.withValues(alpha: 0.8)
                    : (!isOnline
                        ? Colors.orangeAccent.withValues(alpha: 0.75)
                        : Colors.white.withValues(alpha: 0.25)),
                width: 1,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (syncState.isSyncing)
                  const SizedBox(
                    width: 10,
                    height: 10,
                    child: CircularProgressIndicator(
                      strokeWidth: 1.8,
                      color: Colors.white,
                    ),
                  )
                else
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: dotColor,
                      shape: BoxShape.circle,
                    ),
                  ),
                const SizedBox(width: 5),
                Text(
                  label,
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: compact ? 11 : 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (badgeText != null && badgeColor != null) ...[
                  const SizedBox(width: 5),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 5,
                      vertical: 1,
                    ),
                    decoration: BoxDecoration(
                      color: badgeColor,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      badgeText,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 10,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
