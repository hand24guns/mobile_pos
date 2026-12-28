import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:mobile_pos/services/pending_checkout_store.dart';

void main() {
  group('F1 PendingCheckoutStore persistence & crash/kill recovery', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('persists checkout UUID before send and recovers across app restart',
        () async {
      final prefs = await SharedPreferences.getInstance();
      final record = PendingCheckoutRecord(
        clientTxUuid: 'f1000001-1111-4111-8111-111111111111',
        number: 'TBT261228.000101',
        storeId: 62,
        organisasiId: 76,
        status: PendingCheckoutStatus.sending,
        total: 45000,
        ongkir: 5000,
        caraBayarId: 1,
        voucher: 'PROMO10',
        updatedAt: '2026-12-28T10:00:00.000',
      );

      await PendingCheckoutStore.save(record, prefs: prefs);

      // Simulate cold app restart reading from SharedPreferences
      final recovered = await PendingCheckoutStore.loadUnverified(
        storeId: 62,
        organisasiId: 76,
        prefs: prefs,
      );
      expect(recovered, isNotNull);
      expect(recovered!.clientTxUuid, 'f1000001-1111-4111-8111-111111111111');
      expect(recovered.number, 'TBT261228.000101');
      expect(recovered.status, PendingCheckoutStatus.sending);
      expect(recovered.requiresVerification, true);
      expect(recovered.shortId, 'F1000001');
      expect(recovered.total, 45000);
      expect(recovered.ongkir, 5000);
      expect(recovered.voucher, 'PROMO10');
    });

    test('ambiguous timeout status survives restart and blocks same-store new tx',
        () async {
      final prefs = await SharedPreferences.getInstance();
      final sending = PendingCheckoutRecord(
        clientTxUuid: 'f1000002-2222-4222-8222-222222222222',
        number: 'TBT261228.000102',
        storeId: 62,
        organisasiId: 76,
        status: PendingCheckoutStatus.sending,
        updatedAt: '2026-12-28T10:05:00.000',
      );
      await PendingCheckoutStore.save(sending, prefs: prefs);
      await PendingCheckoutStore.save(
        sending.copyWith(status: PendingCheckoutStatus.ambiguous),
        prefs: prefs,
      );

      final loaded = await PendingCheckoutStore.loadUnverified(
        storeId: 62,
        organisasiId: 76,
        prefs: prefs,
      );
      expect(loaded, isNotNull);
      expect(loaded!.status, PendingCheckoutStatus.ambiguous);
      expect(loaded.requiresVerification, true);

      // Different tenant / store does not leak another store's unverified checkout
      final otherStore = await PendingCheckoutStore.loadUnverified(
        storeId: 99,
        organisasiId: 76,
        prefs: prefs,
      );
      expect(otherStore, isNull);
    });

    test('normal checkout clears persisted UUID (no leftover record)', () async {
      final prefs = await SharedPreferences.getInstance();
      await PendingCheckoutStore.save(
        const PendingCheckoutRecord(
          clientTxUuid: 'f1000003-3333-4333-8333-333333333333',
          number: 'TBT261228.000103',
          storeId: 62,
          organisasiId: 76,
          status: PendingCheckoutStatus.sending,
          updatedAt: '2026-12-28T10:10:00.000',
        ),
        prefs: prefs,
      );

      // Simulate confirmed commit -> clear()
      await PendingCheckoutStore.clear(prefs: prefs);

      expect(await PendingCheckoutStore.load(prefs: prefs), isNull);
      expect(
        await PendingCheckoutStore.loadUnverified(
          storeId: 62,
          organisasiId: 76,
          prefs: prefs,
        ),
        isNull,
      );
    });

    test('draft status does not trigger startup unverified block', () async {
      final prefs = await SharedPreferences.getInstance();
      await PendingCheckoutStore.save(
        const PendingCheckoutRecord(
          clientTxUuid: 'f1000004-4444-4444-8444-444444444444',
          number: 'TBT261228.000104',
          storeId: 62,
          organisasiId: 76,
          status: PendingCheckoutStatus.draft,
          updatedAt: '2026-12-28T10:15:00.000',
        ),
        prefs: prefs,
      );

      final rawLoaded = await PendingCheckoutStore.load(prefs: prefs);
      expect(rawLoaded, isNotNull);
      expect(rawLoaded!.requiresVerification, false);

      final unverified = await PendingCheckoutStore.loadUnverified(
        storeId: 62,
        organisasiId: 76,
        prefs: prefs,
      );
      expect(unverified, isNull);
    });

    test('corrupted persisted JSON safely returns null without throwing',
        () async {
      SharedPreferences.setMockInitialValues({
        'pos_pending_checkout_tx_v1': '{invalid-json',
      });
      final prefs = await SharedPreferences.getInstance();
      expect(await PendingCheckoutStore.load(prefs: prefs), isNull);
    });
  });
}
