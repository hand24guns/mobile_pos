import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:mobile_pos/local/local_database.dart';
import 'package:mobile_pos/local/sync_engine.dart';
import 'package:mobile_pos/screens/printer_screen.dart';
import 'package:mobile_pos/services/dashboard_service.dart';
import 'package:mobile_pos/utils/printer_helper.dart';
import 'package:mobile_pos/utils/url_security.dart';
import 'package:mobile_pos/widgets/trial_alert_banner.dart';

class _StubAdapter implements HttpClientAdapter {
  final Future<ResponseBody> Function(RequestOptions options) onFetch;
  _StubAdapter(this.onFetch);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) =>
      onFetch(options);

  @override
  void close({bool force = false}) {}
}

ResponseBody _jsonResp(Map<String, dynamic> data, {int statusCode = 200}) {
  return ResponseBody.fromString(
    jsonEncode(data),
    statusCode,
    headers: {
      Headers.contentTypeHeader: ['application/json; charset=utf-8'],
    },
  );
}

void main() {
  sqfliteFfiInit();

  tearDown(() {
    PrinterHelper.resetTestHooks();
  });

  group('F3-4: Whitelist URL & host konten dari server', () {
    test('UrlSecurity hanya izinkan media HTTPS dari host resmi pos.aibipi.com', () {
      expect(
        UrlSecurity.isAllowedMediaUrl(
          'https://pos.aibipi.com/dist/img/logo/org/logo.png',
        ),
        isTrue,
      );
      expect(
        UrlSecurity.isAllowedMediaUrl(
          'https://POS.AIBIPI.COM/dist/img/produk/kopi_thumb.webp?w=200',
        ),
        isTrue,
      );
      expect(
        UrlSecurity.isAllowedMediaUrl(
          'https://pos.aibipi.com/dist/img/petikes/nota_01.png',
        ),
        isTrue,
      );

      // Tolak non-HTTPS, host asing, lookalike, userInfo, port aneh, path traversal
      expect(
        UrlSecurity.isAllowedMediaUrl('http://pos.aibipi.com/dist/img/a.png'),
        isFalse,
      );
      expect(
        UrlSecurity.isAllowedMediaUrl('https://evil.example.com/logo.png'),
        isFalse,
      );
      expect(
        UrlSecurity.isAllowedMediaUrl(
          'https://pos.aibipi.com.evil.com/logo.png',
        ),
        isFalse,
      );
      expect(
        UrlSecurity.isAllowedMediaUrl(
          'https://sub.pos.aibipi.com/logo.png',
        ),
        isFalse,
      );
      expect(
        UrlSecurity.isAllowedMediaUrl(
          'https://user:pass@pos.aibipi.com/logo.png',
        ),
        isFalse,
      );
      expect(
        UrlSecurity.isAllowedMediaUrl(
          'https://pos.aibipi.com:8443/logo.png',
        ),
        isFalse,
      );
      expect(
        UrlSecurity.isAllowedMediaUrl(
          'https://pos.aibipi.com/dist/img/../../etc/passwd',
        ),
        isFalse,
      );
      expect(
        UrlSecurity.isAllowedMediaUrl('javascript:alert(1)'),
        isFalse,
      );
      expect(UrlSecurity.isAllowedMediaUrl(''), isFalse);
      expect(UrlSecurity.isAllowedMediaUrl('http://[::1'), isFalse);
    });

    test('UrlSecurity.sanitizeSafeFileName menolak path traversal & karakter kontrol', () {
      expect(UrlSecurity.sanitizeSafeFileName('logo_toko-1.png'), 'logo_toko-1.png');
      expect(UrlSecurity.sanitizeSafeFileName('../evil.png'), isNull);
      expect(UrlSecurity.sanitizeSafeFileName('dir/logo.png'), isNull);
      expect(UrlSecurity.sanitizeSafeFileName(r'dir\logo.png'), isNull);
      expect(UrlSecurity.sanitizeSafeFileName('..'), isNull);
      expect(UrlSecurity.sanitizeSafeFileName('.'), isNull);
      expect(UrlSecurity.sanitizeSafeFileName('bad\x00name.png'), isNull);
    });

    test('TrialAlertBanner.resolveTrustedWhatsAppUri hanya terima wa.me / api.whatsapp.com HTTPS', () {
      const validServer = TrialStatus(
        organisasi: 'PT Aibipi',
        whatsappUrl: 'https://wa.me/6282116597095?text=Halo',
      );
      expect(
        TrialAlertBanner.resolveTrustedWhatsAppUri(validServer)?.host,
        'wa.me',
      );

      const validApiWa = TrialStatus(
        organisasi: 'PT Aibipi',
        whatsappUrl: 'https://api.whatsapp.com/send?phone=6282116597095',
      );
      expect(
        TrialAlertBanner.resolveTrustedWhatsAppUri(validApiWa)?.host,
        'api.whatsapp.com',
      );

      // URL server di luar daftar WAJIB ditolak (null) — tidak dibuka
      for (final badUrl in [
        'https://evil.example.com/phish',
        'https://wa.me.evil.com/6282116597095',
        'http://wa.me/6282116597095',
        'javascript:alert(1)',
        'tel:+6282116597095',
        'http://[invalid-uri',
      ]) {
        final badStatus = TrialStatus(organisasi: 'PT Uji', whatsappUrl: badUrl);
        expect(
          TrialAlertBanner.resolveTrustedWhatsAppUri(badStatus),
          isNull,
          reason: 'URL tidak sah harus ditolak: $badUrl',
        );
      }

      // Jika server kirim kosong, fallback ke nomor resmi bawaan
      const emptyStatus = TrialStatus(organisasi: 'PT Uji', whatsappUrl: '');
      final fallbackUri =
          TrialAlertBanner.resolveTrustedWhatsAppUri(emptyStatus);
      expect(fallbackUri, isNotNull);
      expect(fallbackUri!.scheme, 'https');
      expect(fallbackUri.host, 'wa.me');
    });
  });

  group('F3-5: Printer Bluetooth, izin Android SDK, manifest & lifecycle mounted', () {
    test('validasi format MAC address printer Bluetooth', () {
      expect(PrinterHelper.isValidMacAddress('AA:BB:CC:DD:EE:FF'), isTrue);
      expect(PrinterHelper.isValidMacAddress('00:11:22:33:44:55'), isTrue);
      expect(PrinterHelper.isValidMacAddress(''), isFalse);
      expect(PrinterHelper.isValidMacAddress('not-a-mac'), isFalse);
      expect(PrinterHelper.isValidMacAddress('AA:BB:CC:DD:EE:GG'), isFalse);
      expect(PrinterHelper.isValidMacAddress('AA-BB-CC-DD-EE-FF'), isFalse);
    });

    test('ensureBluetoothPermissions cabang SDK <= 30 vs SDK >= 31 tanpa minta lokasi', () async {
      int requestCalls = 0;

      // Android 11 (SDK 30): BLUETOOTH adalah izin install-time -> langsung true tanpa popup
      final okApi30 = await PrinterHelper.ensureBluetoothPermissions(
        sdkIntOverride: 30,
        bluetoothConnectStatusOverride: () async => PermissionStatus.denied,
        bluetoothConnectRequestOverride: () async {
          requestCalls++;
          return PermissionStatus.granted;
        },
      );
      expect(okApi30, isTrue);
      expect(requestCalls, 0);

      // Android 12+ (SDK 31): meminta Permission.bluetoothConnect
      final okApi31Granted = await PrinterHelper.ensureBluetoothPermissions(
        sdkIntOverride: 31,
        bluetoothConnectStatusOverride: () async => PermissionStatus.denied,
        bluetoothConnectRequestOverride: () async {
          requestCalls++;
          return PermissionStatus.granted;
        },
      );
      expect(okApi31Granted, isTrue);
      expect(requestCalls, 1);

      final okApi31Denied = await PrinterHelper.ensureBluetoothPermissions(
        sdkIntOverride: 31,
        bluetoothConnectStatusOverride: () async => PermissionStatus.denied,
        bluetoothConnectRequestOverride: () async {
          requestCalls++;
          return PermissionStatus.denied;
        },
      );
      expect(okApi31Denied, isFalse);
      expect(requestCalls, 2);
    });

    test('ensureSavedPrinterConnected membatasi cetak hanya ke printer_mac terpilih', () async {
      SharedPreferences.setMockInitialValues({});
      PrinterHelper.debugBluetoothPermissionOverride =
          ({required bool requestIfNeeded}) async => true;

      // 1. Belum ada printer_mac -> tolak walau isConnected() == true
      PrinterHelper.debugIsConnectedOverride = () async => true;
      final noPrinter = await PrinterHelper.ensureSavedPrinterConnected();
      expect(noPrinter.connected, isFalse);
      expect(noPrinter.errorMessage, contains('Belum ada printer'));

      // 2. Ada printer_mac tersimpan, tapi koneksi aktif bukan printer terpilih -> disconnect lalu connect ke savedMac
      const targetMac = 'AA:BB:CC:DD:EE:01';
      SharedPreferences.setMockInitialValues({'printer_mac': targetMac});
      bool disconnected = false;
      String? connectedTo;
      PrinterHelper.debugIsConnectedOverride = () async => true;
      PrinterHelper.debugDisconnectOverride = () async {
        disconnected = true;
      };
      PrinterHelper.debugConnectOverride = (mac) async {
        connectedTo = mac;
        return true;
      };

      final switched = await PrinterHelper.ensureSavedPrinterConnected();
      expect(switched.connected, isTrue);
      expect(disconnected, isTrue);
      expect(connectedTo, targetMac);
      expect(PrinterHelper.activeConnectedMac, targetMac);

      // 3. Panggilan berikutnya ketika sudah terhubung ke targetMac yang sama -> reuse tanpa disconnect ulang
      disconnected = false;
      connectedTo = null;
      final reused = await PrinterHelper.ensureSavedPrinterConnected();
      expect(reused.connected, isTrue);
      expect(disconnected, isFalse);
      expect(connectedTo, isNull);
    });

    test('AndroidManifest.xml eksplisit INTERNET, tanpa lokasi, & izin Bluetooth sesuai SDK', () {
      final manifest = File('android/app/src/main/AndroidManifest.xml')
          .readAsStringSync();
      expect(manifest, contains('android.permission.INTERNET'));
      expect(manifest, isNot(contains('ACCESS_FINE_LOCATION')));
      expect(manifest, isNot(contains('ACCESS_COARSE_LOCATION')));
      expect(manifest, contains('android.permission.BLUETOOTH_CONNECT'));
      expect(manifest, contains('android:maxSdkVersion="30"'));
      expect(manifest, contains('neverForLocation'));
    });

    testWidgets('PrinterScreen tidak crash setState setelah dispose saat scan async berjalan', (tester) async {
      SharedPreferences.setMockInitialValues({});
      PrinterHelper.debugBluetoothPermissionOverride =
          ({required bool requestIfNeeded}) async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        return false;
      };

      await tester.pumpWidget(const MaterialApp(home: PrinterScreen()));
      await tester.pump();

      await tester.tap(find.text('Scan Perangkat Bluetooth'));
      await tester.pump();

      // Unmount segera sebelum Future permission selesai
      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      await tester.pump(const Duration(milliseconds: 100));

      expect(tester.takeException(), isNull);
    });
  });

  group('F3-7 & F3-8: SyncEngine payload_conflict & verifikasi backup exclusions', () {
    test('SyncEngine menandai status payload_conflict sebagai failed_manual tanpa retry loop', () async {
      final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      await LocalDatabase.createLatestSchema(db);
      LocalDatabase.instance.setTestDatabase(db);
      try {
        final now = DateTime.now().millisecondsSinceEpoch;
        final invId = await db.insert('local_invoices', {
          'client_tx_uuid': 'uuid-conflict-001',
          'base_url': 'https://pos.aibipi.com/api',
          'store_id': 62,
          'organisasi_id': 76,
          'user_id': 1,
          'shift_id': 1,
          'device_token': 'dev-1',
          'device_code': 'A',
          'printed_kode': 'TBT261230.A00001',
          'sales_tipe_id': 1,
          'cara_bayar_id': 1,
          'gross': 10000,
          'total': 10000,
          'nominal_bayar': 10000,
          'device_created_at': '2026-12-30 10:00:00',
          'device_created_at_ms': now,
          'sync_status': 'pending',
          'payload_json': jsonEncode({
            'client_tx_uuid': 'uuid-conflict-001',
            'kode': 'TBT261230.A00001',
            'store_id': 62,
            'organisasi_id': 76,
            'cara_bayar_id': 1,
            'items': [
              {'dim_produk_id': 1, 'qty': 1, 'hpj': 10000, 'subtotal': 10000},
            ],
          }),
          'created_at': now,
          'updated_at': now,
        });
        await db.insert('local_sync_queue', {
          'local_invoice_id': invId,
          'client_tx_uuid': 'uuid-conflict-001',
          'base_url': 'https://pos.aibipi.com/api',
          'store_id': 62,
          'status': 'pending',
          'created_at': now,
          'updated_at': now,
        });

        final dio = Dio(BaseOptions(baseUrl: 'https://pos.aibipi.com/api'));
        dio.httpClientAdapter = _StubAdapter((opts) async {
          return _jsonResp({
            'success': true,
            'results': [
              {
                'success': false,
                'status': 'payload_conflict',
                'error_code': 'IDEMPOTENCY_PAYLOAD_CONFLICT',
                'client_tx_uuid': 'uuid-conflict-001',
                'message': 'Konflik idempotensi: isi transaksi berbeda.',
              },
            ],
          });
        });

        await SyncEngine.instance.syncNow(dioOverride: dio);

        final invRows = await db.query(
          'local_invoices',
          where: 'local_id = ?',
          whereArgs: [invId],
        );
        final qRows = await db.query(
          'local_sync_queue',
          where: 'local_invoice_id = ?',
          whereArgs: [invId],
        );
        expect(invRows.first['sync_status'], 'failed_manual');
        expect(qRows.first['status'], 'failed_manual');
        expect(
          invRows.first['last_error'].toString(),
          contains('Konflik idempotensi'),
        );
      } finally {
        await LocalDatabase.instance.closeAndResetForTesting();
      }
    });

    test('F3-8: Konfigurasi Auto Backup Android mengecualikan database & sharedpref', () {
      final manifest = File('android/app/src/main/AndroidManifest.xml')
          .readAsStringSync();
      final fullBackup = File('android/app/src/main/res/xml/full_backup_content.xml')
          .readAsStringSync();
      final extractRules = File('android/app/src/main/res/xml/data_extraction_rules.xml')
          .readAsStringSync();

      expect(manifest, contains('android:fullBackupContent="@xml/full_backup_content"'));
      expect(manifest, contains('android:dataExtractionRules="@xml/data_extraction_rules"'));
      expect(fullBackup, contains('domain="database"'));
      expect(fullBackup, contains('domain="sharedpref"'));
      expect(extractRules, contains('domain="database"'));
      expect(extractRules, contains('domain="sharedpref"'));
    });

    test('F3-8: pruneLocalPii hapus member >7 hari, scrub payload_json/PII pasca-sync & jaga antrean pending', () async {
      final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      await LocalDatabase.createLatestSchema(db);
      LocalDatabase.instance.setTestDatabase(db);
      try {
        final nowMs = DateTime(2026, 12, 30, 12, 0).millisecondsSinceEpoch;
        final oldMs = DateTime(2026, 12, 15, 12, 0).millisecondsSinceEpoch;
        final freshMs = DateTime(2026, 12, 29, 12, 0).millisecondsSinceEpoch;

        // Member lama (>7 hari) vs member baru (<7 hari)
        await db.insert('local_members', {
          'organisasi_id': 76,
          'dim_bp_id': 1,
          'kode': 'M01',
          'nama': 'Member Lama',
          'telp': '0812****890',
          'email': '',
          'email_masked': 'a***z@g***.com',
          'telp_last4': '7890',
          'synced_at': oldMs,
        });
        await db.insert('local_members', {
          'organisasi_id': 76,
          'dim_bp_id': 2,
          'kode': 'M02',
          'nama': 'Member Baru',
          'telp': '0813****111',
          'email': '',
          'email_masked': 'b***y@g***.com',
          'telp_last4': '1111',
          'synced_at': freshMs,
        });

        // Invoice synced (harus di-scrub) vs invoice pending (harus utuh!)
        final syncedId = await db.insert('local_invoices', {
          'client_tx_uuid': 'uuid-synced-pii',
          'base_url': 'https://pos.aibipi.com/api',
          'store_id': 62,
          'organisasi_id': 76,
          'user_id': 1,
          'shift_id': 1,
          'device_token': 'dev-secret-tok',
          'device_code': 'A',
          'printed_kode': 'TBT261230.A00010',
          'member_telp': '0812****890',
          'member_email': 'a***z@g***.com',
          'device_created_at': '2026-12-30 10:00:00',
          'device_created_at_ms': nowMs,
          'sync_status': 'synced',
          'synced_at': nowMs,
          'payload_json': '{"raw":"sensitive"}',
          'created_at': nowMs,
          'updated_at': nowMs,
        });
        final pendingId = await db.insert('local_invoices', {
          'client_tx_uuid': 'uuid-pending-keep',
          'base_url': 'https://pos.aibipi.com/api',
          'store_id': 62,
          'organisasi_id': 76,
          'user_id': 1,
          'shift_id': 1,
          'device_token': 'dev-secret-tok',
          'device_code': 'A',
          'printed_kode': 'TBT261230.A00011',
          'member_telp': '0813****111',
          'device_created_at': '2026-12-30 11:00:00',
          'device_created_at_ms': nowMs,
          'sync_status': 'pending',
          'payload_json': '{"must_keep":true}',
          'created_at': nowMs,
          'updated_at': nowMs,
        });

        // Notif sent lama (>7 hari -> hapus), sent baru (scrub recipient/payload), queued (jaga!)
        await db.insert('local_notification_queue', {
          'local_invoice_id': syncedId,
          'client_tx_uuid': 'uuid-synced-pii',
          'store_id': 62,
          'organisasi_id': 76,
          'channel': 'email_manual',
          'recipient': 'pelanggan@example.com',
          'payload_json': '{"email":"pelanggan@example.com"}',
          'status': 'sent',
          'created_at': freshMs,
          'updated_at': freshMs,
        });
        await db.insert('local_notification_queue', {
          'local_invoice_id': syncedId,
          'client_tx_uuid': 'uuid-synced-pii',
          'store_id': 62,
          'organisasi_id': 76,
          'channel': 'email_manual',
          'recipient': 'lama@example.com',
          'status': 'sent',
          'created_at': oldMs,
          'updated_at': oldMs,
        });
        await db.insert('local_notification_queue', {
          'local_invoice_id': pendingId,
          'client_tx_uuid': 'uuid-pending-keep',
          'store_id': 62,
          'organisasi_id': 76,
          'channel': 'email_manual',
          'recipient': 'antre@example.com',
          'status': 'queued',
          'created_at': nowMs,
          'updated_at': nowMs,
        });

        final stats = await LocalDatabase.pruneLocalPii(db, nowMsOverride: nowMs);
        expect(stats['expired_members'], 1);
        expect(stats['scrubbed_invoices'], 1);
        expect(stats['deleted_sent_notifs'], 1);

        final remMembers = await db.query('local_members');
        expect(remMembers.length, 1);
        expect(remMembers.first['dim_bp_id'], 2);

        final syncedRow = (await db.query('local_invoices', where: 'local_id = ?', whereArgs: [syncedId])).first;
        expect(syncedRow['payload_json'], isNull);
        expect(syncedRow['member_telp'], '');
        expect(syncedRow['member_email'], '');

        final pendingRow = (await db.query('local_invoices', where: 'local_id = ?', whereArgs: [pendingId])).first;
        expect(pendingRow['payload_json'], '{"must_keep":true}');

        final sentFresh = await db.query('local_notification_queue', where: "status = 'sent'");
        expect(sentFresh.length, 1);
        expect(sentFresh.first['recipient'], '');
        expect(sentFresh.first['payload_json'], isNull);

        final queuedRows = await db.query('local_notification_queue', where: "status = 'queued'");
        expect(queuedRows.length, 1);
        expect(queuedRows.first['recipient'], 'antre@example.com');

        // Export backup JSON menyembunyikan device_token & me-mask email antrean
        final exported = jsonDecode(await SyncEngine.instance.exportQueueBackupJson()) as Map<String, dynamic>;
        final expInvoices = exported['invoices'] as List;
        expect(expInvoices.every((e) => !(e as Map).containsKey('device_token')), isTrue);
        final expNotifs = exported['notification_queue'] as List;
        final queuedExport = expNotifs.firstWhere((e) => (e as Map)['status'] == 'queued') as Map;
        expect(queuedExport['recipient'].toString(), isNot('antre@example.com'));
        expect(queuedExport['recipient'].toString(), contains('***'));

        // Logout purge menghapus local_members tetapi mempertahankan invoice pending
        await LocalDatabase.instance.purgeNonQueueMemberPiiOnLogout();
        expect((await db.query('local_members')).isEmpty, isTrue);
        expect(
          (await db.query('local_invoices', where: 'local_id = ?', whereArgs: [pendingId])).length,
          1,
        );
      } finally {
        await LocalDatabase.instance.closeAndResetForTesting();
      }
    });
  });
}
