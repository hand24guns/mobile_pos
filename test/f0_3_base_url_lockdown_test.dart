import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:mobile_pos/screens/login_screen.dart';
import 'package:mobile_pos/services/api_service.dart';

void main() {
  setUp(() {
    ApiService.resetForTesting();
    SharedPreferences.setMockInitialValues({});
  });

  group('F0-3 ApiService base URL lockdown & HTTPS enforcement', () {
    test('baseUrl dan productImageUrl terkunci ke server resmi HTTPS', () {
      expect(ApiService.baseUrl, 'https://pos.aibipi.com/api');
      expect(
        ApiService.productImageUrl,
        'https://pos.aibipi.com/dist/img/produk/',
      );
      expect(() => ApiService.assertHttpsUrl(ApiService.baseUrl), returnsNormally);
    });

    test('assertHttpsUrl menolak skema selain https:// atau host kosong', () {
      expect(
        () => ApiService.assertHttpsUrl('http://pos.aibipi.com/api'),
        throwsStateError,
      );
      expect(
        () => ApiService.assertHttpsUrl('ftp://pos.aibipi.com/api'),
        throwsStateError,
      );
      expect(
        () => ApiService.assertHttpsUrl('pos.aibipi.com/api'),
        throwsStateError,
      );
      expect(
        () => ApiService.assertHttpsUrl('https://'),
        throwsStateError,
      );
      expect(
        () => ApiService.assertHttpsUrl(''),
        throwsStateError,
      );
    });

    test('Dio interceptor menolak request non-HTTPS secara berlapis', () async {
      final dio = ApiService.getDio(token: 'dummy-token');

      await expectLater(
        () => dio.get('http://evil.example/api/auth.php'),
        throwsA(
          isA<DioException>().having(
            (e) => e.message,
            'message',
            contains('non-HTTPS'),
          ),
        ),
      );
    });
  });

  group('F0-3 Migrasi perangkat existing dari custom_base_url lama', () {
    test(
      'override URL berbeda: hapus key, paksa logout, catat log lokal, dan set pesan login ulang',
      () async {
        SharedPreferences.setMockInitialValues({
          ApiService.legacyCustomBaseUrlPrefsKey: 'http://fake.server/api/',
        });

        var sessionCleared = false;
        await ApiService.init(
          clearSessionOverride: () async {
            sessionCleared = true;
          },
        );

        final prefs = await SharedPreferences.getInstance();
        expect(
          prefs.containsKey(ApiService.legacyCustomBaseUrlPrefsKey),
          isFalse,
        );
        expect(ApiService.baseUrl, 'https://pos.aibipi.com/api');
        expect(sessionCleared, isTrue);
        expect(ApiService.hasPendingReloginNotice, isTrue);

        final rawLog = prefs.getString(ApiService.migrationLogPrefsKey);
        expect(rawLog, isNotNull);
        final logMap = jsonDecode(rawLog!) as Map<String, dynamic>;
        expect(logMap['previous_url'], 'http://fake.server/api');
        expect(logMap['official_url'], 'https://pos.aibipi.com/api');
        expect((logMap['migrated_at'] as String).isNotEmpty, isTrue);

        final notice = ApiService.consumeReloginNotice();
        expect(notice, isNotNull);
        expect(notice, contains('login ulang'));
        expect(ApiService.hasPendingReloginNotice, isFalse);
        expect(ApiService.consumeReloginNotice(), isNull);
      },
    );

    test(
      'override URL sama dengan server resmi (beda slash/kapitalisasi): hapus key tanpa paksa logout',
      () async {
        SharedPreferences.setMockInitialValues({
          ApiService.legacyCustomBaseUrlPrefsKey:
              '  https://POS.AIBIPI.COM/api/// ',
        });

        var sessionCleared = false;
        await ApiService.init(
          clearSessionOverride: () async {
            sessionCleared = true;
          },
        );

        final prefs = await SharedPreferences.getInstance();
        expect(
          prefs.containsKey(ApiService.legacyCustomBaseUrlPrefsKey),
          isFalse,
        );
        expect(sessionCleared, isFalse);
        expect(ApiService.hasPendingReloginNotice, isFalse);
        expect(prefs.containsKey(ApiService.migrationLogPrefsKey), isFalse);
      },
    );

    test('perangkat baru tanpa override lama: init bersih tanpa logout', () async {
      var sessionCleared = false;
      await ApiService.init(
        clearSessionOverride: () async {
          sessionCleared = true;
        },
      );

      expect(sessionCleared, isFalse);
      expect(ApiService.hasPendingReloginNotice, isFalse);
    });
  });

  group('F0-3 LoginScreen UI', () {
    testWidgets('tidak ada tombol atau dialog Pengaturan Server', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: LoginScreen(),
        ),
      );

      expect(find.byIcon(Icons.settings_ethernet), findsNothing);
      expect(find.byIcon(Icons.settings), findsNothing);
      expect(find.byTooltip('Pengaturan Server'), findsNothing);
      expect(find.text('Pengaturan Server'), findsNothing);
    });

    testWidgets(
      'menampilkan pesan login ulang setelah migrasi dari custom URL berbeda',
      (tester) async {
        SharedPreferences.setMockInitialValues({
          ApiService.legacyCustomBaseUrlPrefsKey: 'https://other.domain/api',
        });

        await ApiService.init(clearSessionOverride: () async {});

        await tester.pumpWidget(
          const MaterialApp(
            home: LoginScreen(),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.textContaining('login ulang'), findsOneWidget);
        expect(ApiService.hasPendingReloginNotice, isFalse);
      },
    );
  });
}
