import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../local/sync_engine.dart';
import '../services/connectivity_service.dart';
import '../screens/sync_queue_screen.dart';

/// Chip status kompak di AppBar (`Dev A` + dot online/offline + badge antrean).
/// Tap -> membuka [SyncQueueScreen].
class SyncStatusChip extends ConsumerWidget {
  final String deviceCode;
  final int? storeId;
  final int? organisasiId;

  const SyncStatusChip({
    super.key,
    this.deviceCode = '',
    this.storeId,
    this.organisasiId,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final onlineAsync = ref.watch(connectivityStatusProvider);
    final isOnline =
        onlineAsync.valueOrNull ?? ConnectivityService.instance.isOnline;
    final syncAsync = ref.watch(syncQueueSummaryProvider);
    final summary = syncAsync.valueOrNull ?? SyncEngine.instance.latestSummary;

    final badgeCount = summary.attentionCount;
    final hasAuthErr = summary.authRequired;
    final hasLabel = deviceCode.trim().isNotEmpty;

    if (!hasLabel && badgeCount == 0 && !hasAuthErr && isOnline) {
      return const SizedBox.shrink();
    }

    final dotColor = hasAuthErr
        ? Colors.redAccent
        : (isOnline ? Colors.greenAccent.shade400 : Colors.orangeAccent);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
      child: InkWell(
        onTap: () {
          Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => SyncQueueScreen(
                storeId: storeId,
                organisasiId: organisasiId,
              ),
            ),
          );
        },
        borderRadius: BorderRadius.circular(18),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(
            color: hasAuthErr
                ? Colors.red.shade900.withValues(alpha: 0.75)
                : Colors.white.withValues(alpha: 0.14),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: hasAuthErr
                  ? Colors.redAccent
                  : (isOnline
                      ? Colors.white.withValues(alpha: 0.25)
                      : Colors.orangeAccent.withValues(alpha: 0.8)),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: dotColor,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 6),
              Text(
                hasLabel
                    ? 'Dev ${deviceCode.toUpperCase()}'
                    : (isOnline ? 'Sync' : 'Offline'),
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (summary.isSyncing) ...[
                const SizedBox(width: 6),
                const SizedBox(
                  width: 11,
                  height: 11,
                  child: CircularProgressIndicator(
                    strokeWidth: 1.6,
                    color: Colors.white,
                  ),
                ),
              ] else if (hasAuthErr) ...[
                const SizedBox(width: 5),
                const Icon(
                  Icons.lock_outline,
                  size: 13,
                  color: Colors.amberAccent,
                ),
              ] else if (badgeCount > 0) ...[
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    color: summary.quarantinedCount > 0 || summary.failedCount > 0
                        ? Colors.redAccent
                        : Colors.orange.shade700,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    '$badgeCount',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 10.5,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
