import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_pos/services/pos_data_service.dart';
import 'package:mobile_pos/widgets/send_invoice_email_dialog.dart';

void main() {
  group('F2-3 PosDataService PII masking helpers', () {
    test('maskName hides full member name while keeping readable hints', () {
      expect(PosDataService.maskName('Budi Santoso'), 'B**i S****o');
      expect(PosDataService.maskName('Al'), 'A*');
      expect(PosDataService.maskName('A'), '*');
      expect(PosDataService.maskName('B**i S****o'), 'B**i S****o');
      expect(PosDataService.maskName(''), '');
    });

    test('maskEmail hides raw email local and domain parts', () {
      final masked = PosDataService.maskEmail('budi.santoso@gmail.com');
      expect(masked, 'b***o@g***.com');
      expect(masked.contains('budi.santoso'), isFalse);
      expect(PosDataService.maskEmail('ab@co.id'), 'a*@c***.id');
      expect(PosDataService.maskEmail('b***o@g***.com'), 'b***o@g***.com');
      expect(PosDataService.maskEmail('not-an-email'), '');
    });
  });

  group('F2-3 SendInvoiceEmailDialog masked member email UX', () {
    testWidgets(
      'defaults to registered masked member email without exposing raw email in TextField',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (ctx) => Scaffold(
                body: ElevatedButton(
                  onPressed: () => showSendInvoiceEmailDialog(
                    context: ctx,
                    invoiceNumber: 'INV-001',
                    storeId: 62,
                    organisasiId: 76,
                    memberId: 123,
                    memberNama: 'Budi',
                    initialEmail: '',
                    memberEmailMasked: 'b***i@g***.com',
                    hasMemberEmail: true,
                  ),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();

        expect(find.text('Email terdaftar member'), findsOneWidget);
        expect(find.text('b***i@g***.com'), findsOneWidget);
        // Custom TextField hidden while registered-member-email option is active
        expect(find.byType(TextField), findsNothing);

        // Switch to custom email option -> empty TextField appears (no raw email prefilled)
        await tester.tap(find.text('Kirim ke alamat email lain'));
        await tester.pumpAndSettle();

        expect(find.byType(TextField), findsOneWidget);
        final tf = tester.widget<TextField>(find.byType(TextField));
        expect(tf.controller?.text, '');
      },
    );

    testWidgets(
      'masks legacy raw initialEmail for member instead of prefilling raw PII',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (ctx) => Scaffold(
                body: ElevatedButton(
                  onPressed: () => showSendInvoiceEmailDialog(
                    context: ctx,
                    invoiceNumber: 'INV-002',
                    storeId: 62,
                    organisasiId: 76,
                    memberId: 123,
                    memberNama: 'Budi',
                    initialEmail: 'secret.raw@example.com',
                  ),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();

        expect(find.text('secret.raw@example.com'), findsNothing);
        expect(find.text('s***w@e***.com'), findsOneWidget);
      },
    );
  });
}
