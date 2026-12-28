import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_pos/services/pending_order_service.dart';

void main() {
  group('F2-4 PendingOrderService.computePendingTotalDiscrepancy', () {
    test('returns null when snapshot_total is absent (legacy backend)', () {
      final diff = PendingOrderService.computePendingTotalDiscrepancy(
        retrieveResponse: {'success': true, 'number': 'INV-1'},
        currentComputedTotal: 50000,
      );
      expect(diff, isNull);
    });

    test('returns null when difference is within Rp 1 rounding tolerance', () {
      final diff = PendingOrderService.computePendingTotalDiscrepancy(
        retrieveResponse: {'success': true, 'snapshot_total': 50000.0},
        currentComputedTotal: 50000.5,
      );
      expect(diff, isNull);
    });

    test('detects positive discrepancy when recalculated total increases', () {
      final diff = PendingOrderService.computePendingTotalDiscrepancy(
        retrieveResponse: {'success': true, 'snapshot_total': 50000},
        currentComputedTotal: 55000,
      );
      expect(diff, isNotNull);
      expect(diff!.snapshotTotal, 50000);
      expect(diff.currentTotal, 55000);
      expect(diff.diff, 5000);
    });

    test('detects negative discrepancy when recalculated total decreases', () {
      final diff = PendingOrderService.computePendingTotalDiscrepancy(
        retrieveResponse: {'success': true, 'snapshot_total': '62000.00'},
        currentComputedTotal: 50000,
      );
      expect(diff, isNotNull);
      expect(diff!.snapshotTotal, 62000);
      expect(diff.currentTotal, 50000);
      expect(diff.diff, -12000);
    });
  });
}
