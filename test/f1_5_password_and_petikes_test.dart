import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_pos/screens/home_screen.dart';
import 'package:mobile_pos/screens/petikes/petikes_entry_screen.dart';
import 'package:mobile_pos/services/auth_service.dart';

class _StubAdapter implements HttpClientAdapter {
  final Future<ResponseBody> Function(RequestOptions options) handler;

  _StubAdapter(this.handler);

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

Map<String, String> _extractFields(RequestOptions options) {
  final map = <String, String>{};
  final data = options.data;
  if (data is FormData) {
    for (final f in data.fields) {
      map[f.key] = f.value;
    }
  }
  return map;
}

void main() {
  group('F1-5 AuthService.changePassword', () {
    test('sends current_password, password, and password_confirmation',
        () async {
      final adapter = _StubAdapter((opts) async {
        final fields = _extractFields(opts);
        expect(fields['action'], 'changePassword');
        expect(fields['current_password'], 'OldPass123');
        expect(fields['password'], 'NewPass1234');
        expect(fields['password_confirmation'], 'NewPass1234');
        return ResponseBody.fromString(
          jsonEncode({
            'success': true,
            'message': 'Password berhasil diubah',
            'revoked_other_sessions': 2,
          }),
          200,
          headers: {
            Headers.contentTypeHeader: [Headers.jsonContentType],
          },
        );
      });
      final dio = Dio(BaseOptions(baseUrl: 'https://pos.aibipi.com/api'))
        ..httpClientAdapter = adapter;

      final res = await AuthService.changePassword(
        currentPassword: 'OldPass123',
        password: 'NewPass1234',
        passwordConfirmation: 'NewPass1234',
        dioOverride: dio,
      );

      expect(res['success'], true);
      expect(res['revoked_other_sessions'], 2);
    });
  });

  group('F1-5 ChangePasswordDialog UI validation', () {
    testWidgets(
        'requires Password Lama and min 8 chars for Password Baru (no PIN lock)',
        (tester) async {
      String? submittedCurrent;
      String? submittedNew;
      String? submittedConfirm;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ChangePasswordDialog(
              nama: 'Kasir Uji',
              onSubmitOverride: ({
                required String currentPassword,
                required String password,
                required String passwordConfirmation,
              }) async {
                submittedCurrent = currentPassword;
                submittedNew = password;
                submittedConfirm = passwordConfirmation;
                return {'success': true, 'message': 'Password berhasil diubah'};
              },
            ),
          ),
        ),
      );

      // Pastikan tidak ada field PIN kunci aplikasi (menunggu keputusan Hendra)
      expect(find.textContaining('PIN'), findsNothing);
      expect(find.text('Password Lama'), findsOneWidget);
      expect(find.text('Password Baru'), findsOneWidget);
      expect(find.text('Ulangi Password'), findsOneWidget);

      ElevatedButton saveButton() =>
          tester.widget<ElevatedButton>(find.widgetWithText(ElevatedButton, 'Simpan'));

      // Awal: tombol Simpan disabled
      expect(saveButton().onPressed, isNull);

      final fields = find.byType(TextField);
      // Isi password baru < 8 karakter + password lama kosong -> tetap disabled + tampilkan error min 8 char
      await tester.enterText(fields.at(1), '1234567');
      await tester.enterText(fields.at(2), '1234567');
      await tester.pump();
      expect(find.text('Password baru minimal 8 karakter'), findsOneWidget);
      expect(saveButton().onPressed, isNull);

      // Isi password baru >= 8 karakter tapi Password Lama masih kosong -> tetap disabled
      await tester.enterText(fields.at(1), 'StrongPass123');
      await tester.enterText(fields.at(2), 'StrongPass123');
      await tester.pump();
      expect(find.text('Password baru minimal 8 karakter'), findsNothing);
      expect(saveButton().onPressed, isNull);

      // Isi Password Lama -> tombol Simpan aktif & kirim semua field
      await tester.enterText(fields.at(0), 'OldPass123');
      await tester.pump();
      expect(saveButton().onPressed, isNotNull);

      await tester.tap(find.widgetWithText(ElevatedButton, 'Simpan'));
      await tester.pumpAndSettle();

      expect(submittedCurrent, 'OldPass123');
      expect(submittedNew, 'StrongPass123');
      expect(submittedConfirm, 'StrongPass123');
    });
  });

  group('Kas Kecil (petikes_entry_screen) store switch refresh before F1-1 enforce',
      () {
    testWidgets(
        'switching store refreshes organisasiId, _opexList, and _number',
        (tester) async {
      final resolvedStoreIds = <int>[];
      final loadedOpexOrgs = <int>[];
      final loadedNumberCalls = <String>[];

      await tester.pumpWidget(
        MaterialApp(
          home: KasKecilEntryScreen(
            outlets: const [62, 111],
            initialStoreId: 62,
            organisasiID: 76,
            storeNames: const {62: 'Outlet Org 76', 111: 'Outlet Org 1'},
            resolveOrganisasiIdOverride: (storeId) async {
              resolvedStoreIds.add(storeId);
              return {'organisasi_id': storeId == 111 ? 1 : 76};
            },
            loadOpexOverride: (orgId) async {
              loadedOpexOrgs.add(orgId);
              return [
                {
                  'dim_opex_id': orgId * 10,
                  'dim_coa_id': 100,
                  'keterangan': 'Biaya Org $orgId',
                }
              ];
            },
            loadNumberOverride: (tipe, orgId) async {
              loadedNumberCalls.add('$tipe:$orgId');
              return 'APC.ORG$orgId.000001';
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(loadedOpexOrgs, [76]);

      // Pilih Tipe Kas = Kas Keluar -> generate nomor untuk org 76
      await tester.tap(find.text('Tipe Kas'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Kas Keluar').last);
      await tester.pumpAndSettle();

      expect(loadedNumberCalls, ['keluar:76']);
      expect(find.text('APC.ORG76.000001'), findsOneWidget);

      // Ganti Store dropdown ke Outlet Org 1 (store 111)
      await tester.tap(find.text('Outlet Org 76'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Outlet Org 1').last);
      await tester.pumpAndSettle();

      expect(resolvedStoreIds, [111]);
      expect(loadedOpexOrgs, [76, 1]);
      expect(loadedNumberCalls, ['keluar:76', 'keluar:1']);
      expect(find.text('APC.ORG1.000001'), findsOneWidget);
    });
  });
}
