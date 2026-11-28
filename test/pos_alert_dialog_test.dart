import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_pos/widgets/pos_alert_dialog.dart';

void main() {
  testWidgets('showPosAlert renders prominent warning dialog and closes on button tap',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () {
                  showPosAlert(
                    context,
                    title: 'Voucher Tidak Berlaku',
                    message: 'Minimal belanja Rp 30.000',
                    type: PosAlertType.warning,
                  );
                },
                child: const Text('Trigger'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Trigger'));
    await tester.pumpAndSettle();

    expect(find.text('Voucher Tidak Berlaku'), findsOneWidget);
    expect(find.text('Minimal belanja Rp 30.000'), findsOneWidget);
    expect(find.byIcon(Icons.warning_amber_rounded), findsOneWidget);
    expect(find.text('Mengerti'), findsOneWidget);

    // Tap outside barrier should not dismiss warning dialog accidentally
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(find.text('Voucher Tidak Berlaku'), findsOneWidget);

    // Tap Mengerti dismisses dialog
    await tester.tap(find.text('Mengerti'));
    await tester.pumpAndSettle();
    expect(find.text('Voucher Tidak Berlaku'), findsNothing);
  });

  testWidgets('showPosNotice renders floating notice with icon and message',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () {
                  showPosNotice(
                    context,
                    message: 'Voucher DIGI15 berhasil diterapkan',
                    backgroundColor: Colors.green,
                    icon: Icons.check_circle_outline_rounded,
                  );
                },
                child: const Text('Toast'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Toast'));
    await tester.pump();

    expect(find.text('Voucher DIGI15 berhasil diterapkan'), findsOneWidget);
    expect(find.byIcon(Icons.check_circle_outline_rounded), findsOneWidget);
  });
}
