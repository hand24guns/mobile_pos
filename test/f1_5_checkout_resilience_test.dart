import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:mobile_pos/screens/penjualan/penjualan_screen.dart';
import 'package:mobile_pos/services/order_service.dart';
import 'package:mobile_pos/services/pending_checkout_store.dart';
import 'package:mobile_pos/widgets/unverified_checkout_lock_banner.dart';

class _MockAdapter implements HttpClientAdapter {
  final Future<ResponseBody> Function(RequestOptions options) handler;
  _MockAdapter(this.handler);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) =>
      handler(options);

  @override
  void close({bool force = false}) {}
}

void main() {
  group('F1 PendingCheckoutStore persistence & crash/kill recovery', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('persists checkout UUID before send and recovers across app restart',
        () async {
      final prefs = await SharedPreferences.getInstance();
      const record = PendingCheckoutRecord(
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
      const sending = PendingCheckoutRecord(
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

  group('F2 Unverified checkout cart lock banner & supervisor audit override',
      () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    testWidgets(
        'UnverifiedCheckoutLockBanner shows shortId and triggers Cek Status while AbsorbPointer locks cart buttons',
        (tester) async {
      var verifyTapped = false;
      var cartActionTapped = false;

      const rec = PendingCheckoutRecord(
        clientTxUuid: 'deadbeef-1111-4111-8111-111111111111',
        number: 'TBT261228.000201',
        storeId: 62,
        organisasiId: 76,
        status: PendingCheckoutStatus.ambiguous,
        updatedAt: '2026-12-28T11:00:00.000',
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                UnverifiedCheckoutLockBanner(
                  record: rec,
                  onVerifyPressed: () => verifyTapped = true,
                ),
                Expanded(
                  child: AbsorbPointer(
                    absorbing: rec.requiresVerification,
                    child: Column(
                      children: [
                        ElevatedButton(
                          onPressed: () => cartActionTapped = true,
                          child: const Text('BAYAR'),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );

      expect(find.textContaining('DEADBEEF'), findsOneWidget);
      expect(find.text('Cek Status'), findsOneWidget);

      // Tapping BAYAR inside locked workspace is absorbed
      await tester.tap(find.text('BAYAR'), warnIfMissed: false);
      await tester.pump();
      expect(cartActionTapped, isFalse);

      // Tapping Cek Status on banner works
      await tester.tap(find.text('Cek Status'));
      await tester.pump();
      expect(verifyTapped, isTrue);
    });

    testWidgets(
        'showSupervisorCheckoutOverrideDialog requires both non-trivial reason and checkbox before enabling confirm',
        (tester) async {
      String? dialogResult;
      const rec = PendingCheckoutRecord(
        clientTxUuid: 'cafe1234-1111-4111-8111-111111111111',
        number: 'TBT261228.000202',
        storeId: 62,
        organisasiId: 76,
        status: PendingCheckoutStatus.ambiguous,
        total: 30000,
        updatedAt: '2026-12-28T11:05:00.000',
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (ctx) => Scaffold(
              body: ElevatedButton(
                onPressed: () async {
                  dialogResult = await showSupervisorCheckoutOverrideDialog(
                    ctx,
                    record: rec,
                  );
                },
                child: const Text('Open Override'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open Override'));
      await tester.pumpAndSettle();

      ElevatedButton confirmBtn() => tester.widget<ElevatedButton>(
            find.widgetWithText(ElevatedButton, 'Konfirmasi & Buka Kunci'),
          );

      // Initially disabled
      expect(confirmBtn().onPressed, isNull);

      // Reason too short (<5 chars) + checked -> still disabled
      await tester.enterText(find.byType(TextField), 'ok');
      await tester.tap(find.byType(CheckboxListTile));
      await tester.pump();
      expect(confirmBtn().onPressed, isNull);

      // Valid reason + checked -> enabled
      await tester.enterText(
        find.byType(TextField),
        'SPV Andi - sudah cek Invoice List kosong',
      );
      await tester.pump();
      expect(confirmBtn().onPressed, isNotNull);

      await tester.tap(find.text('Konfirmasi & Buka Kunci'));
      await tester.pumpAndSettle();

      expect(dialogResult, 'SPV Andi - sudah cek Invoice List kosong');

      // Record audit log and verify persistence
      final prefs = await SharedPreferences.getInstance();
      await PendingCheckoutStore.recordSupervisorOverride(
        record: rec,
        userId: 42,
        reason: dialogResult!,
        prefs: prefs,
      );
      final logs =
          await PendingCheckoutStore.loadSupervisorOverrides(prefs: prefs);
      expect(logs, hasLength(1));
      expect(logs.first['client_tx_uuid'], rec.clientTxUuid);
      expect(logs.first['user_id'], 42);
      expect(logs.first['reason'], 'SPV Andi - sudah cek Invoice List kosong');
    });
  });

  group('F3 Post-send / post-commit catch-all classification & malformed response',
      () {
    test('resolveCheckoutCatchAction routes post-send exception to verification',
        () {
      expect(
        resolveCheckoutCatchAction(
          requestDispatched: true,
          definitiveServerRejection: false,
        ),
        CheckoutCatchAction.showUnknownStatusVerification,
      );
    });

    test('resolveCheckoutCatchAction shows failure only for pre-send or definitive rejection',
        () {
      expect(
        resolveCheckoutCatchAction(
          requestDispatched: false,
          definitiveServerRejection: false,
        ),
        CheckoutCatchAction.showDefinitiveFailure,
      );
      expect(
        resolveCheckoutCatchAction(
          requestDispatched: true,
          definitiveServerRejection: true,
        ),
        CheckoutCatchAction.showDefinitiveFailure,
      );
    });

    test(
        'checkoutOrder treats truncated/malformed HTTP 200 body after commit as ambiguous and checkCheckoutStatus recovers invoice',
        () async {
      const txUuid = 'f3000001-1111-4111-8111-111111111111';
      final adapter = _MockAdapter((opts) async {
        final fields = <String, String>{};
        if (opts.data is FormData) {
          for (final e in (opts.data as FormData).fields) {
            fields[e.key] = e.value;
          }
        }
        if (fields['action'] == 'prosesBayar') {
          // Simulasi server sudah commit namun respons HTTP 200 terpotong/rusak
          return ResponseBody.fromString('{"success": tru', 200);
        }
        if (fields['action'] == 'cekStatusCheckout' &&
            fields['client_tx_uuid'] == txUuid) {
          return ResponseBody.fromString(
            jsonEncode({
              'success': true,
              'found': true,
              'status': 'committed',
              'invoice_id': 9876,
              'nomor_invoice': 'TBT261228.000999',
              'kembalian': 2500,
            }),
            200,
            headers: {
              Headers.contentTypeHeader: [Headers.jsonContentType],
            },
          );
        }
        return ResponseBody.fromString('{}', 404);
      });
      final dio = Dio(BaseOptions(baseUrl: 'https://pos.aibipi.com/api'))
        ..httpClientAdapter = adapter;

      final checkoutRes = await OrderService.checkoutOrder(
        number: 'TBT261228.000999',
        caraBayarId: 1,
        storeId: 62,
        organisasiId: 76,
        userId: 42,
        salesTipeId: 1,
        nominalBayar: 50000,
        deviceToken: 'dev-f3',
        clientTxUuid: txUuid,
        dioOverride: dio,
      );

      expect(checkoutRes['success'], false);
      expect(checkoutRes['ambiguous_network_error'], true);

      // Verifikasi status menemukan invoice yang sudah commit di server
      final statusRes = await OrderService.checkCheckoutStatus(
        clientTxUuid: txUuid,
        organisasiId: 76,
        storeId: 62,
        dioOverride: dio,
      );
      expect(statusRes['success'], true);
      expect(statusRes['found'], true);
      expect(statusRes['nomor_invoice'], 'TBT261228.000999');
    });

    test('checkoutOrder keeps definitive server rejection (success:false) as NOT ambiguous',
        () async {
      final adapter = _MockAdapter((opts) async {
        return ResponseBody.fromString(
          jsonEncode({
            'success': false,
            'message': 'Voucher sudah habis',
          }),
          200,
          headers: {
            Headers.contentTypeHeader: [Headers.jsonContentType],
          },
        );
      });
      final dio = Dio(BaseOptions(baseUrl: 'https://pos.aibipi.com/api'))
        ..httpClientAdapter = adapter;

      final res = await OrderService.checkoutOrder(
        number: 'TBT261228.001000',
        caraBayarId: 1,
        storeId: 62,
        organisasiId: 76,
        userId: 42,
        salesTipeId: 1,
        nominalBayar: 50000,
        deviceToken: 'dev-f3',
        clientTxUuid: 'f3000002-1111-4111-8111-111111111111',
        dioOverride: dio,
      );

      expect(res['success'], false);
      expect(res['ambiguous_network_error'], isNot(true));
      expect(res['message'], 'Voucher sudah habis');
    });
  });
}
