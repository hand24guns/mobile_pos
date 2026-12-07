import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_pos/providers/penjualan_provider.dart';

void main() {
  group('PenjualanNotifier Price Zona state', () {
    test('setInitialData with updateZona sets and clears zona cleanly', () {
      final notifier = PenjualanNotifier();

      notifier.setInitialData(
        number: 'INV-001',
        storeID: 10,
        storeName: 'Outlet Bandung',
        organisasiID: 1,
        salesTipeID: 2,
        dimZonaId: 5,
        zonaKode: 'Z2',
        zonaNama: 'Zona 2',
        updateZona: true,
      );

      expect(notifier.state.dimZonaId, 5);
      expect(notifier.state.zonaKode, 'Z2');
      expect(notifier.state.zonaNama, 'Zona 2');

      // setInitialData without updateZona (e.g. retrievePending) preserves zona
      notifier.setInitialData(
        number: 'INV-002',
        storeID: 10,
        storeName: 'Outlet Bandung',
        organisasiID: 1,
        salesTipeID: 3,
      );
      expect(notifier.state.dimZonaId, 5);
      expect(notifier.state.zonaNama, 'Zona 2');

      // Switching to store without zona clears dimZonaId to null and zonaNama to ''
      notifier.setInitialData(
        number: 'INV-003',
        storeID: 11,
        storeName: 'Outlet Tanpa Zona',
        organisasiID: 1,
        salesTipeID: 1,
        dimZonaId: null,
        zonaKode: '',
        zonaNama: '',
        updateZona: true,
      );
      expect(notifier.state.dimZonaId, isNull);
      expect(notifier.state.zonaKode, '');
      expect(notifier.state.zonaNama, '');
    });

    test('setStoreZona updates and clears zona metadata', () {
      final notifier = PenjualanNotifier();

      notifier.setStoreZona(
        dimZonaId: 7,
        zonaKode: 'Z1',
        zonaNama: '  Zona Default  ',
      );
      expect(notifier.state.dimZonaId, 7);
      expect(notifier.state.zonaKode, 'Z1');
      expect(notifier.state.zonaNama, 'Zona Default');

      notifier.setStoreZona(dimZonaId: 0, zonaKode: '', zonaNama: '');
      expect(notifier.state.dimZonaId, isNull);
      expect(notifier.state.zonaKode, '');
      expect(notifier.state.zonaNama, '');
    });

    test('setMember preserves active store zona metadata', () {
      final notifier = PenjualanNotifier();
      notifier.setInitialData(
        number: 'INV-001',
        storeID: 10,
        storeName: 'Outlet Bandung',
        organisasiID: 1,
        salesTipeID: 1,
        dimZonaId: 3,
        zonaKode: 'Z3',
        zonaNama: 'Zona Luar Kota',
        updateZona: true,
      );

      notifier.setMember(42, 'Budi', memberEmail: 'budi@example.com');
      expect(notifier.state.memberID, 42);
      expect(notifier.state.dimZonaId, 3);
      expect(notifier.state.zonaKode, 'Z3');
      expect(notifier.state.zonaNama, 'Zona Luar Kota');

      notifier.setMember(null, '');
      expect(notifier.state.memberID, isNull);
      expect(notifier.state.dimZonaId, 3);
      expect(notifier.state.zonaNama, 'Zona Luar Kota');
    });

    test('reset preserves zona on same-store reset and clears on full reset', () {
      final notifier = PenjualanNotifier();
      notifier.setInitialData(
        number: 'INV-001',
        storeID: 10,
        storeName: 'Outlet Bandung',
        organisasiID: 1,
        salesTipeID: 1,
        dimZonaId: 9,
        zonaKode: 'Z9',
        zonaNama: 'Zona Bandara',
        updateZona: true,
      );

      notifier.reset(preserveLoyaltyConfig: true);
      expect(notifier.state.dimZonaId, 9);
      expect(notifier.state.zonaKode, 'Z9');
      expect(notifier.state.zonaNama, 'Zona Bandara');

      notifier.reset(preserveLoyaltyConfig: false);
      expect(notifier.state.dimZonaId, isNull);
      expect(notifier.state.zonaKode, '');
      expect(notifier.state.zonaNama, '');
    });
  });
}
