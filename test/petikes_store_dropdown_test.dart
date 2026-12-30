import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_pos/screens/petikes/petikes_entry_screen.dart';
import 'package:mobile_pos/screens/petikes/petikes_screen.dart';
import 'package:mobile_pos/services/store_service.dart';

void main() {
  group('StoreService.resolveAccessibleStores', () {
    test('maps standard and alternate id/name keys and filters by allowedOutlets',
        () {
      final resolved = StoreService.resolveAccessibleStores(
        allowedOutlets: const [69, 70, 69],
        rawStores: const [
          {'id': 69, 'nama': 'Toko Kemang'},
          {'dim_divisi_id': '70', 'store_name': 'Toko Sudirman'},
          {'store_id': 99, 'name': 'Toko Org Lain'},
        ],
      );

      expect(resolved.outlets, [69, 70]);
      expect(resolved.names, {69: 'Toko Kemang', 70: 'Toko Sudirman'});
    });

    test('excludes stale or out-of-org outlet IDs when server returns active matches',
        () {
      final resolved = StoreService.resolveAccessibleStores(
        allowedOutlets: const [69, 70, 88],
        rawStores: const [
          {'id': 69, 'nama': 'Toko Kemang'},
          {'id': 70, 'nama': 'Toko Sudirman'},
        ],
      );

      expect(resolved.outlets, [69, 70]);
      expect(resolved.names.containsKey(88), isFalse);
    });

    test('falls back to local store names when server list is empty', () {
      final resolved = StoreService.resolveAccessibleStores(
        allowedOutlets: const [69, 70],
        rawStores: const [],
        fallbackNames: const {
          69: 'Toko Kemang Cache',
          70: 'Toko Sudirman Cache',
          99: 'Store Lain',
        },
      );

      expect(resolved.outlets, [69, 70]);
      expect(resolved.names, {
        69: 'Toko Kemang Cache',
        70: 'Toko Sudirman Cache',
      });
    });

    test('fails closed when allowedOutlets is empty', () {
      final resolved = StoreService.resolveAccessibleStores(
        allowedOutlets: const [],
        rawStores: const [
          {'id': 69, 'nama': 'Toko Kemang'},
        ],
      );

      expect(resolved.outlets, isEmpty);
      expect(resolved.names, isEmpty);
    });
  });

  group('KasKecilScreen store dropdown', () {
    testWidgets(
        'displays store names from getStores instead of Store <dim_divisi_id> and loads data on select',
        (tester) async {
      final storeCompleter = Completer<List<Map<String, dynamic>>>();
      final orgCalls = <int>[];
      final listCalls = <String>[];

      await tester.pumpWidget(
        MaterialApp(
          home: KasKecilScreen(
            outlets: const [69, 70, 69],
            loadStoresOverride: () => storeCompleter.future,
            loadLocalStoreNamesOverride: () async => const {},
            resolveOrganisasiIdOverride: (storeId) async {
              orgCalls.add(storeId);
              return {'organisasi_id': 12};
            },
            loadPettyCashListOverride: ({
              required int storeId,
              required int organisasiId,
              required String startDate,
              required String endDate,
            }) async {
              listCalls.add('$storeId:$organisasiId');
              return {
                'success': true,
                'data': <Map<String, dynamic>>[],
                'saldo_total': 250000.0,
              };
            },
          ),
        ),
      );

      // Saat masih loading, tidak boleh menampilkan kode "Store 69" / "Store 70"
      expect(find.text('Memuat daftar toko...'), findsOneWidget);
      expect(find.text('Store 69'), findsNothing);
      expect(find.text('Store 70'), findsNothing);

      // Selesaikan load stores (termasuk toko organisasi lain yang tidak ada di session outlets)
      storeCompleter.complete(const [
        {'id': 69, 'nama': 'Outlet Kemang'},
        {'id': 70, 'nama': 'Outlet Tebet'},
        {'id': 99, 'nama': 'Outlet Org Lain'},
      ]);
      await tester.pumpAndSettle();

      // Buka dropdown Store
      await tester.tap(find.byType(DropdownButtonFormField<int>));
      await tester.pumpAndSettle();

      expect(find.text('Outlet Kemang'), findsWidgets);
      expect(find.text('Outlet Tebet'), findsWidgets);
      expect(find.text('Outlet Org Lain'), findsNothing);
      expect(find.text('Store 69'), findsNothing);
      expect(find.text('Store 70'), findsNothing);

      // Pilih Outlet Tebet (id 70)
      await tester.tap(find.text('Outlet Tebet').last);
      await tester.pumpAndSettle();

      expect(orgCalls, [70]);
      expect(listCalls, ['70:12']);
      expect(find.text('Rp 250.000'), findsWidgets);
    });

    testWidgets(
        'falls back to local store names when getStores returns empty',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: KasKecilScreen(
            outlets: const [69, 70],
            loadStoresOverride: () async => const [],
            loadLocalStoreNamesOverride: () async => const {
              69: 'Cabang Pusat',
              70: 'Cabang Timur',
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byType(DropdownButtonFormField<int>));
      await tester.pumpAndSettle();

      expect(find.text('Cabang Pusat'), findsWidgets);
      expect(find.text('Cabang Timur'), findsWidgets);
      expect(find.text('Store 69'), findsNothing);
      expect(find.text('Store 70'), findsNothing);
    });

    testWidgets(
        'hides dropdown and auto-loads when server resolves only 1 active outlet',
        (tester) async {
      final listCalls = <String>[];

      await tester.pumpWidget(
        MaterialApp(
          home: KasKecilScreen(
            outlets: const [69, 70],
            loadStoresOverride: () async => const [
              {'id': 69, 'nama': 'Outlet Aktif Saja'},
            ],
            loadLocalStoreNamesOverride: () async => const {},
            resolveOrganisasiIdOverride: (storeId) async =>
                {'organisasi_id': 7},
            loadPettyCashListOverride: ({
              required int storeId,
              required int organisasiId,
              required String startDate,
              required String endDate,
            }) async {
              listCalls.add('$storeId:$organisasiId');
              return {
                'success': true,
                'data': <Map<String, dynamic>>[],
                'saldo_total': 100000.0,
              };
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(DropdownButtonFormField<int>), findsNothing);
      expect(listCalls, ['69:7']);
    });
  });

  group('KasKecilEntryScreen store name resolution', () {
    testWidgets(
        'waits for store names when not passed by parent and never flashes Store <id>',
        (tester) async {
      final storeCompleter = Completer<List<Map<String, dynamic>>>();

      await tester.pumpWidget(
        MaterialApp(
          home: KasKecilEntryScreen(
            outlets: const [69, 70],
            initialStoreId: 69,
            organisasiID: 12,
            loadStoresOverride: () => storeCompleter.future,
            loadLocalStoreNamesOverride: () async => const {},
            loadOpexOverride: (_) async => const [],
          ),
        ),
      );
      await tester.pump();

      // Opex sudah selesai, tapi store names masih loading -> tampilkan spinner, bukan "Store 69"
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.text('Store 69'), findsNothing);

      storeCompleter.complete(const [
        {'dim_divisi_id': 69, 'store_name': 'Outlet Kemang'},
        {'dim_divisi_id': 70, 'store_name': 'Outlet Tebet'},
      ]);
      await tester.pumpAndSettle();

      expect(find.text('Outlet Kemang'), findsOneWidget);
      expect(find.text('Store 69'), findsNothing);

      await tester.tap(find.text('Outlet Kemang'));
      await tester.pumpAndSettle();

      expect(find.text('Outlet Tebet'), findsWidgets);
      expect(find.text('Store 70'), findsNothing);
    });

    testWidgets(
        'uses parent storeNames directly without calling getStores again',
        (tester) async {
      var getStoresCalled = false;

      await tester.pumpWidget(
        MaterialApp(
          home: KasKecilEntryScreen(
            outlets: const [69],
            initialStoreId: 69,
            organisasiID: 12,
            storeNames: const {69: 'Outlet Tunggal'},
            loadStoresOverride: () async {
              getStoresCalled = true;
              return const [];
            },
            loadOpexOverride: (_) async => const [],
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(getStoresCalled, isFalse);
      expect(find.text('Outlet Tunggal'), findsOneWidget);
      expect(find.text('Store 69'), findsNothing);
    });
  });
}
