import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_pos/screens/penjualan/penjualan_screen.dart';
import 'package:mobile_pos/utils/printer_helper.dart';
import 'package:shared_preferences/shared_preferences.dart';

String _decodePrintableAscii(List<int> bytes) {
  final buffer = StringBuffer();
  for (final b in bytes) {
    if (b == 0x0A) {
      buffer.write('\n');
    } else if (b >= 0x20 && b <= 0x7E) {
      buffer.writeCharCode(b);
    }
  }
  return buffer.toString();
}

Future<({bool customer, bool kitchen})> _runSamplePrint({
  required bool printCustomer,
  required bool printKitchen,
  String? salesTipe = 'Dine In',
}) {
  return executePostPaymentPrint(
    printCustomer: printCustomer,
    printKitchen: printKitchen,
    storeName: 'Resto Nusantara',
    storeAddress: 'Jl. Merdeka No. 10',
    invoiceNumber: 'INV-FNB-001',
    tanggal: '2026-12-07 14:20',
    kasir: 'Siti',
    memberNama: 'Budi',
    items: [
      {
        'nama': 'Nasi Goreng Spesial',
        'qty': 2,
        'hpj': 25000.0,
        'subtotal': 50000.0,
        'diskon_persen': 0.0,
        'diskon_nominal': 0.0,
        'packages_notes': '',
        'keterangan': 'Pedas sedang',
      },
    ],
    gross: 50000,
    diskon: 5000,
    total: 45000,
    ongkir: 0,
    dpp: 40541,
    pajak: 4459,
    caraBayar: 'Cash',
    nominalBayar: 50000,
    kembalian: 5000,
    storeTax: 11,
    voucherKode: 'HEMAT5',
    npwp: '01.234.567.8-901.000',
    invoiceNote: 'Terima kasih',
    salesTipe: salesTipe,
    keterangan: 'Meja 7',
    jamTransaksi: '14:20',
    showLoyalty: true,
    pointRedeemed: 50,
    pointDiscount: 5000,
    pointEarned: 10,
    activePoints: 160,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<List<int>> capturedJobs;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PrinterHelper.paper = PrinterPaper.mm58;
    PrinterHelper.normalColsOverride = null;
    PrinterHelper.softCenter = false;
    capturedJobs = [];
    PrinterHelper.debugWriteBytes = (bytes) async {
      capturedJobs.add(List<int>.from(bytes));
      return true;
    };
  });

  tearDown(() {
    PrinterHelper.debugWriteBytes = null;
  });

  group('resolvePostPaymentPrintTargets', () {
    test('maps customer, kitchen, both, and null/unknown correctly', () {
      expect(
        resolvePostPaymentPrintTargets('customer'),
        (printCustomer: true, printKitchen: false),
      );
      expect(
        resolvePostPaymentPrintTargets('kitchen'),
        (printCustomer: false, printKitchen: true),
      );
      expect(
        resolvePostPaymentPrintTargets('both'),
        (printCustomer: true, printKitchen: true),
      );
      expect(resolvePostPaymentPrintTargets(null), isNull);
      expect(resolvePostPaymentPrintTargets('invalid'), isNull);
    });
  });

  group('FnB post-payment bottom sheet (showPostPaymentPrintSheet)', () {
    Future<String?> openAndSelect(
      WidgetTester tester, {
      String? tapLabel,
      bool dismiss = false,
    }) async {
      String? selected = 'UNSET';
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () async {
                  selected = await showPostPaymentPrintSheet(
                    context,
                    invoiceNumber: 'INV-FNB-001',
                  );
                },
                child: const Text('Print'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Print'));
      await tester.pumpAndSettle();

      expect(find.text('Pilih Print — INV-FNB-001'), findsOneWidget);
      expect(find.text('Customer Copy'), findsOneWidget);
      expect(find.text('Kitchen Copy'), findsOneWidget);
      expect(find.text('Customer + Kitchen'), findsOneWidget);

      if (tapLabel != null) {
        await tester.tap(find.text(tapLabel));
        await tester.pumpAndSettle();
      } else if (dismiss) {
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();
      }

      return selected;
    }

    testWidgets('selecting Customer Copy returns "customer" and prints 1 customer job only',
        (tester) async {
      final choice = await openAndSelect(tester, tapLabel: 'Customer Copy');
      expect(choice, 'customer');

      final targets = resolvePostPaymentPrintTargets(choice)!;
      final res = await tester.runAsync(
        () => _runSamplePrint(
          printCustomer: targets.printCustomer,
          printKitchen: targets.printKitchen,
        ),
      );

      expect(res, (customer: true, kitchen: false));
      expect(capturedJobs, hasLength(1));

      final text = _decodePrintableAscii(capturedJobs.single);
      expect(text, contains('INV-FNB-001'));
      expect(text, contains('Resto Nusantara'));
      expect(text, contains('Nasi Goreng Spesial'));
      expect(text, contains('DINE IN'));
      expect(text, contains('Meja 7'));
      expect(text, contains('Pedas sedang'));
      expect(text, contains('Sisa Saldo'));
      expect(text, contains('160 Poin'));
      expect(text, isNot(contains('*** KITCHEN ORDER ***')));
      expect(text, isNot(contains('*** COPY')));
    });

    testWidgets('selecting Kitchen Copy returns "kitchen" and prints 1 kitchen job with salesTipe',
        (tester) async {
      final choice = await openAndSelect(tester, tapLabel: 'Kitchen Copy');
      expect(choice, 'kitchen');

      final targets = resolvePostPaymentPrintTargets(choice)!;
      final res = await tester.runAsync(
        () => _runSamplePrint(
          printCustomer: targets.printCustomer,
          printKitchen: targets.printKitchen,
          salesTipe: 'Takeaway',
        ),
      );

      expect(res, (customer: false, kitchen: true));
      expect(capturedJobs, hasLength(1));

      final text = _decodePrintableAscii(capturedJobs.single);
      expect(text, contains('*** KITCHEN ORDER ***'));
      expect(text, contains('INV-FNB-001'));
      expect(text, contains('Resto Nusantara'));
      expect(text, contains('TAKEAWAY'));
      expect(text, contains('2 x Nasi Goreng'));
      expect(text, contains('Budi'));
      expect(text, contains('Meja 7'));
      expect(text, contains('Pedas sedang'));
      expect(text, isNot(contains('25.000')));
      expect(text, isNot(contains('Sisa Saldo')));
      expect(text, isNot(contains('Kembalian')));
      expect(text, isNot(contains('*** COPY')));
    });

    testWidgets('selecting Customer + Kitchen returns "both" and prints customer then kitchen',
        (tester) async {
      final choice =
          await openAndSelect(tester, tapLabel: 'Customer + Kitchen');
      expect(choice, 'both');

      final targets = resolvePostPaymentPrintTargets(choice)!;
      final res = await tester.runAsync(
        () => _runSamplePrint(
          printCustomer: targets.printCustomer,
          printKitchen: targets.printKitchen,
        ),
      );

      expect(res, (customer: true, kitchen: true));
      expect(capturedJobs, hasLength(2));

      final customerText = _decodePrintableAscii(capturedJobs[0]);
      final kitchenText = _decodePrintableAscii(capturedJobs[1]);

      expect(customerText, contains('INV-FNB-001'));
      expect(customerText, contains('Sisa Saldo'));
      expect(customerText, isNot(contains('*** KITCHEN ORDER ***')));

      expect(kitchenText, contains('*** KITCHEN ORDER ***'));
      expect(kitchenText, contains('INV-FNB-001'));
      expect(kitchenText, contains('DINE IN'));
      expect(kitchenText, isNot(contains('Sisa Saldo')));
    });

    testWidgets('dismissing sheet returns null and prints nothing',
        (tester) async {
      final choice = await openAndSelect(tester, dismiss: true);
      expect(choice, isNull);
      expect(resolvePostPaymentPrintTargets(choice), isNull);
      expect(capturedJobs, isEmpty);
    });
  });

  group('executePostPaymentPrint edge cases & failure reporting', () {
    test('returns (false, false) and writes nothing when both flags are false',
        () async {
      final res = await _runSamplePrint(
        printCustomer: false,
        printKitchen: false,
      );
      expect(res, (customer: false, kitchen: false));
      expect(capturedJobs, isEmpty);
    });

    test('propagates customer-only writeBytes failure', () async {
      PrinterHelper.debugWriteBytes = (_) async => false;
      final res = await _runSamplePrint(
        printCustomer: true,
        printKitchen: false,
      );
      expect(res, (customer: false, kitchen: false));
    });

    test('propagates kitchen-only writeBytes failure', () async {
      PrinterHelper.debugWriteBytes = (_) async => false;
      final res = await _runSamplePrint(
        printCustomer: false,
        printKitchen: true,
      );
      expect(res, (customer: false, kitchen: false));
    });

    test('propagates partial failure when customer ok and kitchen fails',
        () async {
      int call = 0;
      PrinterHelper.debugWriteBytes = (bytes) async {
        capturedJobs.add(List<int>.from(bytes));
        call++;
        return call == 1;
      };
      final res = await _runSamplePrint(
        printCustomer: true,
        printKitchen: true,
      );
      expect(capturedJobs, hasLength(2));
      expect(res, (customer: true, kitchen: false));
    });

    test('propagates partial failure when customer fails and kitchen ok',
        () async {
      int call = 0;
      PrinterHelper.debugWriteBytes = (bytes) async {
        capturedJobs.add(List<int>.from(bytes));
        call++;
        return call == 2;
      };
      final res = await _runSamplePrint(
        printCustomer: true,
        printKitchen: true,
      );
      expect(capturedJobs, hasLength(2));
      expect(res, (customer: false, kitchen: true));
    });
  });

  group('Reprint parity (PrinterHelper copyCount >= 2)', () {
    test('customer copy reprint emits 1 job with COPY ribbon and no kitchen header',
        () async {
      final ok = await PrinterHelper.printInvoice(
        storeName: 'Resto Nusantara',
        storeAddress: 'Jl. Merdeka No. 10',
        invoiceNumber: 'INV-FNB-001',
        tanggal: '2026-12-07 14:20',
        kasir: 'Siti',
        memberNama: 'Budi',
        items: [
          {
            'nama': 'Nasi Goreng Spesial',
            'qty': 1,
            'hpj': 25000.0,
            'subtotal': 25000.0,
          },
        ],
        gross: 25000,
        diskon: 0,
        total: 25000,
        dpp: 0,
        pajak: 0,
        caraBayar: 'Cash',
        nominalBayar: 30000,
        kembalian: 5000,
        salesTipe: 'Dine In',
        copyCount: 2,
      );

      expect(ok, isTrue);
      expect(capturedJobs, hasLength(1));
      final text = _decodePrintableAscii(capturedJobs.single);
      expect(text, contains('COPY 2'));
      expect(text, isNot(contains('*** KITCHEN ORDER ***')));
    });

    test('kitchen copy reprint emits 1 job with COPY ribbon, kitchen header, and channel',
        () async {
      final ok = await PrinterHelper.printKitchen(
        storeName: 'Resto Nusantara',
        invoiceNumber: 'INV-FNB-001',
        tanggal: '2026-12-07 14:20',
        kasir: 'Siti',
        memberNama: 'Budi',
        items: [
          {
            'nama': 'Nasi Goreng Spesial',
            'qty': 1,
            'keterangan': 'Tanpa acar',
          },
        ],
        salesTipe: 'Dine In',
        copyCount: 2,
      );

      expect(ok, isTrue);
      expect(capturedJobs, hasLength(1));
      final text = _decodePrintableAscii(capturedJobs.single);
      expect(text, contains('*** KITCHEN ORDER ***'));
      expect(text, contains('*** COPY 2 ***'));
      expect(text, contains('DINE IN'));
      expect(text, contains('Tanpa acar'));
    });
  });
}
