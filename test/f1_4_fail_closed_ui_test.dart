import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:mobile_pos/screens/adjustment_screen.dart';
import 'package:mobile_pos/screens/invoice_list_screen.dart';
import 'package:mobile_pos/screens/laporan_pembayaran_screen.dart';
import 'package:mobile_pos/screens/laporan_screen.dart';
import 'package:mobile_pos/screens/pengaturan/outlet_setting_screen.dart';
import 'package:mobile_pos/screens/pengaturan_screen.dart';
import 'package:mobile_pos/screens/transfer_order/transfer_order_screen.dart';
import 'package:mobile_pos/services/session_service.dart';
import 'package:mobile_pos/utils/access_control.dart';

void main() {
  tearDown(() {
    SessionService.resetTestOverrides();
  });

  group('F1-4 AccessControl fail-closed rules', () {
    test('denies all access while sessionLoaded is false', () {
      const allMenus = [
        'Penjualan',
        'penyesuaian/Adjustment',
        'petikes/Kas',
        'rolling/TransferOrder',
        'PenjualanList',
        'Pembayaran',
        'report/Onhand',
        'report/PenjualanDetil',
        'PenjualanProduk',
        'PenjualanChannel',
        'konfigurasi/MasterStore',
      ];
      const allEditable = ['konfigurasi/MasterStore'];

      expect(
        AccessControl.hasPenjualanAccess(allMenus, [1], sessionLoaded: false),
        isFalse,
      );
      expect(
        AccessControl.hasInvoiceAccess(allMenus, sessionLoaded: false),
        isFalse,
      );
      expect(
        AccessControl.hasRekapBayarAccess(allMenus, sessionLoaded: false),
        isFalse,
      );
      expect(
        AccessControl.hasAnyLaporanAccess(allMenus, sessionLoaded: false),
        isFalse,
      );
      expect(
        AccessControl.hasOutletSettingAccess(allMenus, allEditable,
            sessionLoaded: false),
        isFalse,
      );
      expect(
        AccessControl.hasTransferAccess(allMenus, [1], sessionLoaded: false),
        isFalse,
      );
    });

    test('denies all access when sessionLoaded is true and menus is empty', () {
      expect(
        AccessControl.hasPenjualanAccess(const [], [1], sessionLoaded: true),
        isFalse,
      );
      expect(
        AccessControl.hasOnhandAccess(const [], sessionLoaded: true),
        isFalse,
      );
      expect(
        AccessControl.hasItemTerjualAccess(const [], sessionLoaded: true),
        isFalse,
      );
      expect(
        AccessControl.hasChannelAccess(const [], sessionLoaded: true),
        isFalse,
      );
      expect(
        AccessControl.hasOutletSettingAccess(const [], const [],
            sessionLoaded: true),
        isFalse,
      );
      expect(
        AccessControl.hasInvoiceAccess(const [], sessionLoaded: true),
        isFalse,
      );
      expect(
        AccessControl.hasRekapBayarAccess(const [], sessionLoaded: true),
        isFalse,
      );
    });

    test('requires both view and edit on MasterStore for OutletSetting', () {
      expect(
        AccessControl.hasOutletSettingAccess(
          const ['konfigurasi/MasterStore'],
          const [],
          sessionLoaded: true,
        ),
        isFalse,
      );
      expect(
        AccessControl.hasOutletSettingAccess(
          const ['konfigurasi/MasterStore'],
          const ['konfigurasi/MasterStore'],
          sessionLoaded: true,
        ),
        isTrue,
      );
    });

    test('store-bound menus require non-empty outlets', () {
      expect(
        AccessControl.hasAdjustmentAccess(
          const ['penyesuaian/Adjustment'],
          const [],
          sessionLoaded: true,
        ),
        isFalse,
      );
      expect(
        AccessControl.hasTransferAccess(
          const ['rolling/TransferOrder'],
          const [],
          sessionLoaded: true,
        ),
        isFalse,
      );
      expect(
        AccessControl.hasTransferAccess(
          const ['rolling/TransferOrder'],
          const [62],
          sessionLoaded: true,
        ),
        isTrue,
      );
    });
  });

  group('F1-4 Legacy session detection in SessionService', () {
    test('detects legacy session when token exists but menus key was never saved',
        () async {
      SharedPreferences.setMockInitialValues({
        'user_id': 48,
        'nama': 'Kasir Lama',
        'username': 'kasir_lama',
        'outlets': '62',
        // sengaja tidak ada key 'menus'
      });
      SessionService.tokenReaderOverride = () async => 'legacy-token-123';

      final session = await SessionService.getSession();
      expect(session['has_menus_key'], isFalse);
      expect(session['is_legacy_session'], isTrue);
      expect(session['menus'], isEmpty);
    });

    test('is_legacy_session is false once menus key exists (even if empty)',
        () async {
      SharedPreferences.setMockInitialValues({
        'user_id': 48,
        'nama': 'Kasir Tanpa Menu',
        'username': 'kasir_nomenu',
        'outlets': '62',
        'menus': '[]',
        'editable': '[]',
      });
      SessionService.tokenReaderOverride = () async => 'modern-token-123';

      final session = await SessionService.getSession();
      expect(session['has_menus_key'], isTrue);
      expect(session['is_legacy_session'], isFalse);
    });
  });

  group('F1-4 Fail-closed widgets & sensitive screen initState guards', () {
    testWidgets('LaporanScreen distinguishes loading vs loaded-empty',
        (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: LaporanScreen(
              outlets: [62],
              menus: [],
              sessionLoaded: false,
            ),
          ),
        ),
      );
      expect(find.text('Memuat hak akses...'), findsOneWidget);
      expect(find.text('Onhand'), findsNothing);

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: LaporanScreen(
              outlets: [62],
              menus: [],
              sessionLoaded: true,
            ),
          ),
        ),
      );
      expect(find.text('Tidak ada laporan yang dapat diakses'), findsOneWidget);
      expect(find.text('Onhand'), findsNothing);
      expect(find.text('Item Terjual'), findsNothing);
      expect(find.text('Channel'), findsNothing);
    });

    testWidgets('PengaturanScreen hides Outlet on empty or view-only permission',
        (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: PengaturanScreen(
              outlets: [62],
              menus: ['konfigurasi/MasterStore'],
              editable: [],
              sessionLoaded: true,
            ),
          ),
        ),
      );
      expect(find.text('Outlet'), findsNothing);
      expect(
        find.text('Tidak ada menu pengaturan yang dapat diakses'),
        findsOneWidget,
      );
    });

    Future<void> setUnauthorizedSession() async {
      SessionService.sessionReaderOverride = () async => {
            'token': 'tok',
            'user_id': 48,
            'nama': 'Kasir',
            'username': 'kasir',
            'outlets': <int>[62],
            'menus': <String>[],
            'editable': <String>[],
            'has_menus_key': true,
            'is_legacy_session': false,
          };
    }

    testWidgets('InvoiceListScreen blocks unauthorized access in initState',
        (tester) async {
      await setUnauthorizedSession();
      await tester.pumpWidget(const MaterialApp(home: InvoiceListScreen()));
      await tester.pumpAndSettle();
      expect(find.text('Tidak Ada Akses'), findsOneWidget);
    });

    testWidgets('LaporanPembayaranScreen blocks unauthorized access in initState',
        (tester) async {
      await setUnauthorizedSession();
      await tester.pumpWidget(
        const ProviderScope(child: MaterialApp(home: LaporanPembayaranScreen())),
      );
      await tester.pumpAndSettle();
      expect(find.text('Tidak Ada Akses'), findsOneWidget);
    });

    testWidgets('OutletSettingScreen blocks unauthorized access in initState',
        (tester) async {
      await setUnauthorizedSession();
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: OutletSettingScreen(outlets: [62])),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Tidak Ada Akses'), findsOneWidget);
    });

    testWidgets('AdjustmentScreen blocks unauthorized access in initState',
        (tester) async {
      await setUnauthorizedSession();
      await tester.pumpWidget(
        const ProviderScope(child: MaterialApp(home: AdjustmentScreen())),
      );
      await tester.pumpAndSettle();
      expect(find.text('Tidak Ada Akses'), findsOneWidget);
    });

    testWidgets('TransferOrderScreen blocks unauthorized access in initState',
        (tester) async {
      await setUnauthorizedSession();
      await tester.pumpWidget(
        const MaterialApp(home: TransferOrderScreen(outlets: [62])),
      );
      await tester.pumpAndSettle();
      expect(find.text('Tidak Ada Akses'), findsOneWidget);
    });
  });
}
