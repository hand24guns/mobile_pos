import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_pos/local/clock_service.dart';
import 'package:mobile_pos/local/local_database.dart';
import 'package:mobile_pos/local/local_storage_pruner.dart';
import 'package:mobile_pos/local/local_sync_monitor_repository.dart';
import 'package:mobile_pos/services/api_service.dart';
import 'package:mobile_pos/services/background_sync_worker.dart';
import 'package:mobile_pos/services/connectivity_service.dart';
import 'package:mobile_pos/services/shift_service.dart';
import 'package:mobile_pos/services/sync_engine.dart';
import 'package:mobile_pos/widgets/unsynced_guard_dialog.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:workmanager/workmanager.dart';

typedef _MockHttpHandler = Future<ResponseBody> Function(
  RequestOptions options,
  Map<String, String> fields,
);

class _FakeAdapter implements HttpClientAdapter {
  final _MockHttpHandler handler;

  _FakeAdapter(this.handler);

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final fields = <String, String>{};
    final data = options.data;
    if (data is FormData) {
      for (final entry in data.fields) {
        fields[entry.key] = entry.value;
      }
    } else if (data is Map) {
      data.forEach((k, v) => fields[k.toString()] = v?.toString() ?? '');
    }
    return handler(options, fields);
  }
}

Dio _buildMockDio(_MockHttpHandler handler) {
  final dio = Dio(BaseOptions(baseUrl: 'https://test.aibipi.local/api'));
  dio.httpClientAdapter = _FakeAdapter(handler);
  return dio;
}

ResponseBody _jsonBody(Map<String, dynamic> body, {int statusCode = 200}) {
  return ResponseBody.fromString(
    jsonEncode(body),
    statusCode,
    headers: {
      Headers.contentTypeHeader: ['application/json'],
    },
  );
}

class _FakeWorkmanagerPlatform extends WorkmanagerPlatform {
  Function? initializedDispatcher;
  String? registeredUniqueName;
  String? registeredTaskName;
  Duration? registeredFrequency;
  Constraints? registeredConstraints;
  ExistingPeriodicWorkPolicy? registeredPolicy;
  BackoffPolicy? registeredBackoffPolicy;
  Duration? registeredBackoffDelay;
  String? registeredTag;
  String? cancelledUniqueName;
  bool throwOnInitialize = false;

  @override
  Future<void> initialize(
    Function callbackDispatcher, {
    @Deprecated('Use WorkmanagerDebug handlers instead.')
    bool isInDebugMode = false,
  }) async {
    if (throwOnInitialize) {
      throw StateError('Simulated WorkManager failure');
    }
    initializedDispatcher = callbackDispatcher;
  }

  @override
  Future<void> registerPeriodicTask(
    String uniqueName,
    String taskName, {
    Duration? frequency,
    Duration? flexInterval,
    Map<String, dynamic>? inputData,
    Duration? initialDelay,
    Constraints? constraints,
    ExistingPeriodicWorkPolicy? existingWorkPolicy,
    BackoffPolicy? backoffPolicy,
    Duration? backoffPolicyDelay,
    String? tag,
    ForegroundServiceConfig? foregroundServiceConfig,
  }) async {
    registeredUniqueName = uniqueName;
    registeredTaskName = taskName;
    registeredFrequency = frequency;
    registeredConstraints = constraints;
    registeredPolicy = existingWorkPolicy;
    registeredBackoffPolicy = backoffPolicy;
    registeredBackoffDelay = backoffPolicyDelay;
    registeredTag = tag;
  }

  @override
  Future<void> cancelByUniqueName(String uniqueName) async {
    cancelledUniqueName = uniqueName;
  }
}

void main() {
  sqfliteFfiInit();
  TestWidgetsFlutterBinding.ensureInitialized();

  const baseUrl = 'https://test.aibipi.local/api';
  // 2026-12-15 12:00:00 WIB (= 05:00:00 UTC)
  final nowInstant = DateTime.utc(2026, 12, 15, 5, 0, 0);
  final nowMs = nowInstant.millisecondsSinceEpoch;
  const dayMs = 24 * 60 * 60 * 1000;

  late Database db;

  Future<int> insertInvoiceWithChildren({
    required String uuid,
    required String kode,
    required String syncStatus,
    required int createdAtMs,
    int? syncedAtMs,
    String? syncQueueStatus,
    String? notifStatus,
    String? printStatus,
    int? queueUpdatedAtMs,
    bool includePayload = true,
  }) async {
    final effUpdated = queueUpdatedAtMs ?? syncedAtMs ?? createdAtMs;
    final payload = includePayload
        ? jsonEncode({
            'client_tx_uuid': uuid,
            'kode': kode,
            'store_id': 5,
            'organisasi_id': 2,
            'strict_mode': 0,
            'items': [
              {'dim_produk_id': 101, 'qty': 1, 'hpj': 50000, 'subtotal': 50000},
            ],
          })
        : null;

    final invId = await db.insert('local_invoices', {
      'client_tx_uuid': uuid,
      'base_url': baseUrl,
      'store_id': 5,
      'organisasi_id': 2,
      'user_id': 11,
      'shift_id': 99,
      'device_token': 'dev-token-aaa',
      'device_code': 'A',
      'printed_kode': kode,
      'server_kode':
          (syncStatus == 'synced' || syncStatus == 'synced_with_warning')
              ? kode
              : null,
      'server_invoice_id':
          (syncStatus == 'synced' || syncStatus == 'synced_with_warning')
              ? 1000 + createdAtMs % 999
              : null,
      'sales_tipe_id': 1,
      'sales_tipe_nama': 'Walk In',
      'cara_bayar_id': 1,
      'cara_bayar_nama': 'Cash',
      'member_id': 77,
      'member_nama': 'Andi Member',
      'member_telp': '081234567890',
      'member_email': 'andi@example.com',
      'gross': 50000,
      'diskon': 0,
      'ongkir': 0,
      'dpp': 45045,
      'pajak': 4955,
      'total': 50000,
      'nominal_bayar': 50000,
      'kembalian': 0,
      'device_created_at': ClockService.formatWibDateTimeSql(
        DateTime.fromMillisecondsSinceEpoch(createdAtMs),
      ),
      'device_created_at_ms': createdAtMs,
      'sync_status': syncStatus,
      'synced_at': syncedAtMs,
      'payload_json': payload,
      'created_at': createdAtMs,
      'updated_at': effUpdated,
    });

    await db.insert('local_invoice_items', {
      'local_invoice_id': invId,
      'dim_produk_id': 101,
      'kode': 'BRW-01',
      'nama': 'Brownies Classic',
      'qty': 1,
      'hpj': 50000,
      'subtotal': 50000,
    });

    await db.insert('local_invoice_kemasan', {
      'local_invoice_id': invId,
      'kemasan_produk_id': 901,
      'nama': 'Box Medium',
      'qty': 1,
    });

    if (syncQueueStatus != null) {
      await db.insert('local_sync_queue', {
        'local_invoice_id': invId,
        'client_tx_uuid': uuid,
        'base_url': baseUrl,
        'store_id': 5,
        'status': syncQueueStatus,
        'retry_count': 0,
        'created_at': createdAtMs,
        'updated_at': effUpdated,
      });
    }

    if (notifStatus != null) {
      await db.insert('local_notification_queue', {
        'local_invoice_id': invId,
        'client_tx_uuid': uuid,
        'base_url': baseUrl,
        'store_id': 5,
        'organisasi_id': 2,
        'channel': 'email',
        'recipient': 'andi@example.com',
        'payload_json': jsonEncode({'email': 'andi@example.com', 'nama': 'Andi'}),
        'status': notifStatus,
        'retry_count': 0,
        'created_at': createdAtMs,
        'updated_at': effUpdated,
      });
    }

    if (printStatus != null) {
      await db.insert('local_print_queue', {
        'local_invoice_id': invId,
        'client_tx_uuid': uuid,
        'base_url': baseUrl,
        'store_id': 5,
        'organisasi_id': 2,
        'user_id': 11,
        'print_type': 'customer',
        'printed_at': '2026-11-10 10:00:00',
        'status': printStatus,
        'retry_count': 0,
        'created_at': createdAtMs,
        'updated_at': effUpdated,
      });
    }

    return invId;
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = await databaseFactoryFfiNoIsolate.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: LocalDatabase.schemaVersion,
        onConfigure: LocalDatabase.configureDatabase,
        onCreate: (database, version) => LocalDatabase.createAllSchemas(database),
      ),
    );
    LocalDatabase.instance.setTestDatabase(db);
    ClockService.instance.resetForTesting();
    ConnectivityService.instance.setOnlineForTesting(true);
    BackgroundSyncWorker.resetForTesting();
    await SyncEngine.instance.resetForTesting();
  });

  tearDown(() async {
    BackgroundSyncWorker.resetForTesting();
    await SyncEngine.instance.resetForTesting();
    ClockService.instance.resetForTesting();
    await LocalDatabase.instance.closeAndResetForTesting();
  });

  group('Phase 6 — LocalStoragePruner (30-Day Safe Auto-Prune)', () {
    test(
        'prunes synced invoices > 30 days with settled queues & leaves no orphan children',
        () async {
      final oldMs = nowMs - (31 * dayMs);
      final oldPermFailedMs = nowMs - (45 * dayMs);

      final idOldClean = await insertInvoiceWithChildren(
        uuid: 'uuid-prune-clean',
        kode: 'TBT261114.A00001',
        syncStatus: 'synced',
        createdAtMs: oldMs,
        syncedAtMs: oldMs,
        syncQueueStatus: 'synced',
        notifStatus: 'sent',
        printStatus: 'sent',
      );
      final idOldPermNotif = await insertInvoiceWithChildren(
        uuid: 'uuid-prune-perm-notif',
        kode: 'TBT261031.A00002',
        syncStatus: 'synced',
        createdAtMs: oldPermFailedMs,
        syncedAtMs: oldPermFailedMs,
        syncQueueStatus: 'synced',
        notifStatus: 'failed_permanent',
        printStatus: 'failed_permanent',
      );

      final result = await LocalStoragePruner.pruneSyncedInvoices(
        nowMsOverride: nowMs,
        dbOverride: db,
      );

      expect(result.skippedBecauseRecent, isFalse);
      expect(result.prunedInvoices, 2);
      expect(result.prunedItems, 2);
      expect(result.prunedKemasan, 2);
      expect(result.prunedSyncQueue, 2);
      expect(result.prunedNotifications, 2);
      expect(result.prunedPrints, 2);

      // Pastikan seluruh tabel anak & header bersih untuk kedua ID tsb
      expect(
        await db.query(
          'local_invoices',
          where: 'local_id IN (?, ?)',
          whereArgs: [idOldClean, idOldPermNotif],
        ),
        isEmpty,
      );
      expect(await db.query('local_invoice_items'), isEmpty);
      expect(await db.query('local_invoice_kemasan'), isEmpty);
      expect(await db.query('local_sync_queue'), isEmpty);
      expect(await db.query('local_notification_queue'), isEmpty);
      expect(await db.query('local_print_queue'), isEmpty);
    });

    test(
        'NEVER prunes recent (<=30d), recently synced, pending, failed_*, warning, or queued notif/print rows',
        () async {
      final veryOldMs = nowMs - (90 * dayMs);
      final exactBoundaryMs = nowMs - (30 * dayMs);
      final recentMs = nowMs - (5 * dayMs);

      // 1. Exact 30 hari (tidak > 30 hari) -> HARUS DIPERTAHANKAN
      await insertInvoiceWithChildren(
        uuid: 'uuid-keep-boundary',
        kode: 'TBT261115.A00001',
        syncStatus: 'synced',
        createdAtMs: exactBoundaryMs,
        syncedAtMs: exactBoundaryMs,
        syncQueueStatus: 'synced',
        notifStatus: 'sent',
        printStatus: 'sent',
      );

      // 2. Dibuat 90 hari lalu, tapi baru tersinkron 5 hari lalu -> DIPERTAHANKAN
      await insertInvoiceWithChildren(
        uuid: 'uuid-keep-recently-synced',
        kode: 'TBT260916.A00002',
        syncStatus: 'synced',
        createdAtMs: veryOldMs,
        syncedAtMs: recentMs,
        syncQueueStatus: 'synced',
      );

      // 3. pending 90 hari -> TIDAK BOLEH DIHAPUS
      await insertInvoiceWithChildren(
        uuid: 'uuid-keep-pending',
        kode: 'TBT260916.A00003',
        syncStatus: 'pending',
        createdAtMs: veryOldMs,
        syncQueueStatus: 'pending',
      );

      // 4. syncing 90 hari -> TIDAK BOLEH DIHAPUS
      await insertInvoiceWithChildren(
        uuid: 'uuid-keep-syncing',
        kode: 'TBT260916.A00004',
        syncStatus: 'syncing',
        createdAtMs: veryOldMs,
        syncQueueStatus: 'syncing',
      );

      // 5. failed_retryable 90 hari -> TIDAK BOLEH DIHAPUS
      await insertInvoiceWithChildren(
        uuid: 'uuid-keep-retryable',
        kode: 'TBT260916.A00005',
        syncStatus: 'failed_retryable',
        createdAtMs: veryOldMs,
        syncQueueStatus: 'failed_retryable',
      );

      // 6. failed_manual 90 hari -> TIDAK BOLEH DIHAPUS
      await insertInvoiceWithChildren(
        uuid: 'uuid-keep-manual',
        kode: 'TBT260916.A00006',
        syncStatus: 'failed_manual',
        createdAtMs: veryOldMs,
        syncQueueStatus: 'failed_manual',
      );

      // 7. synced_with_warning 90 hari (audit -R1 / drift) -> TIDAK BOLEH DIHAPUS
      await insertInvoiceWithChildren(
        uuid: 'uuid-keep-warning',
        kode: 'TBT260916.A00007',
        syncStatus: 'synced_with_warning',
        createdAtMs: veryOldMs,
        syncedAtMs: veryOldMs,
        syncQueueStatus: 'synced',
      );

      // 8. synced 90 hari, tetapi notifikasi WA/Email masih queued -> TIDAK BOLEH DIHAPUS
      await insertInvoiceWithChildren(
        uuid: 'uuid-keep-queued-notif',
        kode: 'TBT260916.A00008',
        syncStatus: 'synced',
        createdAtMs: veryOldMs,
        syncedAtMs: veryOldMs,
        syncQueueStatus: 'synced',
        notifStatus: 'queued',
      );

      // 9. synced 90 hari, tetapi notifikasi failed_manual -> TIDAK BOLEH DIHAPUS
      await insertInvoiceWithChildren(
        uuid: 'uuid-keep-failed-notif',
        kode: 'TBT260916.A00009',
        syncStatus: 'synced',
        createdAtMs: veryOldMs,
        syncedAtMs: veryOldMs,
        syncQueueStatus: 'synced',
        notifStatus: 'failed_manual',
      );

      // 10. synced 90 hari, tetapi print log masih queued -> TIDAK BOLEH DIHAPUS
      await insertInvoiceWithChildren(
        uuid: 'uuid-keep-queued-print',
        kode: 'TBT260916.A00010',
        syncStatus: 'synced',
        createdAtMs: veryOldMs,
        syncedAtMs: veryOldMs,
        syncQueueStatus: 'synced',
        printStatus: 'queued',
      );

      // 11. synced 90 hari, tetapi local_sync_queue belum synced -> TIDAK BOLEH DIHAPUS
      await insertInvoiceWithChildren(
        uuid: 'uuid-keep-unsynced-queue',
        kode: 'TBT260916.A00011',
        syncStatus: 'synced',
        createdAtMs: veryOldMs,
        syncedAtMs: veryOldMs,
        syncQueueStatus: 'pending',
      );

      // 12. Hanya baris ini yang benar-benar memenuhi seluruh syarat prune
      await insertInvoiceWithChildren(
        uuid: 'uuid-only-eligible',
        kode: 'TBT260916.A00012',
        syncStatus: 'synced',
        createdAtMs: veryOldMs,
        syncedAtMs: veryOldMs,
        syncQueueStatus: 'synced',
        notifStatus: 'sent',
        printStatus: 'sent',
      );

      final result = await LocalStoragePruner.pruneSyncedInvoices(
        nowMsOverride: nowMs,
        dbOverride: db,
      );

      expect(result.prunedInvoices, 1);
      final remaining = await db.query(
        'local_invoices',
        columns: ['client_tx_uuid'],
        orderBy: 'local_id ASC',
      );
      final remainingUuids =
          remaining.map((r) => r['client_tx_uuid'].toString()).toList();
      expect(remainingUuids, hasLength(11));
      expect(remainingUuids, isNot(contains('uuid-only-eligible')));
      expect(remainingUuids, containsAll([
        'uuid-keep-boundary',
        'uuid-keep-recently-synced',
        'uuid-keep-pending',
        'uuid-keep-syncing',
        'uuid-keep-retryable',
        'uuid-keep-manual',
        'uuid-keep-warning',
        'uuid-keep-queued-notif',
        'uuid-keep-failed-notif',
        'uuid-keep-queued-print',
        'uuid-keep-unsynced-queue',
      ]));
    });

    test('pruneIfDue throttles execution to once per 24 hours & handles >200 chunked rows',
        () async {
      final oldMs = nowMs - (40 * dayMs);
      for (var i = 0; i < 205; i++) {
        await insertInvoiceWithChildren(
          uuid: 'uuid-bulk-$i',
          kode: 'TBT261105.A${(i + 1).toString().padLeft(5, '0')}',
          syncStatus: 'synced',
          createdAtMs: oldMs,
          syncedAtMs: oldMs,
          syncQueueStatus: 'synced',
        );
      }

      // Run 1: harus menghapus seluruh 205 baris (2 chunk: 200 + 5)
      final r1 = await LocalStoragePruner.pruneIfDue(
        nowMsOverride: nowMs,
        dbOverride: db,
      );
      expect(r1.skippedBecauseRecent, isFalse);
      expect(r1.prunedInvoices, 205);
      expect(await db.query('local_invoices'), isEmpty);

      // Tambah 1 invoice tua baru, jalankan 6 jam kemudian -> harus di-throttle
      await insertInvoiceWithChildren(
        uuid: 'uuid-bulk-after',
        kode: 'TBT261105.A00999',
        syncStatus: 'synced',
        createdAtMs: oldMs,
        syncedAtMs: oldMs,
      );
      final r2 = await LocalStoragePruner.pruneIfDue(
        nowMsOverride: nowMs + (6 * 60 * 60 * 1000),
        dbOverride: db,
      );
      expect(r2.skippedBecauseRecent, isTrue);
      expect(r2.prunedInvoices, 0);
      expect(await db.query('local_invoices'), hasLength(1));

      // 24 jam kemudian -> boleh jalan lagi & menghapus invoice tua tsb
      final r3 = await LocalStoragePruner.pruneIfDue(
        nowMsOverride: nowMs + dayMs,
        dbOverride: db,
      );
      expect(r3.skippedBecauseRecent, isFalse);
      expect(r3.prunedInvoices, 1);
      expect(await db.query('local_invoices'), isEmpty);
    });
  });

  group('Phase 6 — BackgroundSyncWorker (Android WorkManager)', () {
    test('initializeAndSchedule registers 15-min NetworkType.connected periodic task on Android',
        () async {
      final previousPlatform = WorkmanagerPlatform.instance;
      final fakeWm = _FakeWorkmanagerPlatform();
      WorkmanagerPlatform.instance = fakeWm;
      debugDefaultTargetPlatformOverride = TargetPlatform.android;

      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        WorkmanagerPlatform.instance = previousPlatform;
        BackgroundSyncWorker.resetForTesting();
      });

      final ok = await BackgroundSyncWorker.initializeAndSchedule();
      expect(ok, isTrue);
      expect(BackgroundSyncWorker.isInitialized, isTrue);
      expect(fakeWm.initializedDispatcher, offlineSyncCallbackDispatcher);
      expect(
        fakeWm.registeredUniqueName,
        BackgroundSyncWorker.periodicUniqueName,
      );
      expect(fakeWm.registeredTaskName, BackgroundSyncWorker.periodicTaskName);
      expect(fakeWm.registeredFrequency, const Duration(minutes: 15));
      expect(fakeWm.registeredConstraints?.networkType, NetworkType.connected);
      expect(fakeWm.registeredPolicy, ExistingPeriodicWorkPolicy.update);
      expect(fakeWm.registeredBackoffPolicy, BackoffPolicy.exponential);
      expect(fakeWm.registeredTag, BackgroundSyncWorker.workTag);

      // Cancel bekerja aman
      await BackgroundSyncWorker.cancelScheduledSync();
      expect(
        fakeWm.cancelledUniqueName,
        BackgroundSyncWorker.periodicUniqueName,
      );
      expect(BackgroundSyncWorker.isInitialized, isFalse);
    });

    test('initializeAndSchedule swallows platform error safely without crashing startup',
        () async {
      final previousPlatform = WorkmanagerPlatform.instance;
      final fakeWm = _FakeWorkmanagerPlatform()..throwOnInitialize = true;
      WorkmanagerPlatform.instance = fakeWm;
      debugDefaultTargetPlatformOverride = TargetPlatform.android;

      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        WorkmanagerPlatform.instance = previousPlatform;
        BackgroundSyncWorker.resetForTesting();
      });

      final ok = await BackgroundSyncWorker.initializeAndSchedule();
      expect(ok, isFalse);
      expect(BackgroundSyncWorker.isInitialized, isFalse);
    });

    test(
        'executeBackgroundTask flushes queues with -R1 rename, respects active foreground in-flight rows, recovers stale rows, and runs auto-prune',
        () async {
      final oldSyncedMs = nowMs - (35 * dayMs);
      final staleInFlightMs = nowMs - (5 * 60 * 1000); // 5 menit lalu (> 2 menit)
      final activeForegroundMs = nowMs - (15 * 1000); // 15 detik lalu (< 2 menit)

      // 1. Invoice tua synced -> harus ikut di-prune saat background task selesai
      await insertInvoiceWithChildren(
        uuid: 'uuid-bg-old-prune',
        kode: 'TBT261110.A00001',
        syncStatus: 'synced',
        createdAtMs: oldSyncedMs,
        syncedAtMs: oldSyncedMs,
        syncQueueStatus: 'synced',
      );

      // 2. Invoice stuck 'syncing' dari crash 5 menit lalu -> harus dipulihkan & disync
      await insertInvoiceWithChildren(
        uuid: 'uuid-bg-stale',
        kode: 'TBT261215.A00001',
        syncStatus: 'syncing',
        createdAtMs: staleInFlightMs,
        queueUpdatedAtMs: staleInFlightMs,
        syncQueueStatus: 'syncing',
        notifStatus: 'queued',
        printStatus: 'queued',
      );

      // 3. Invoice sedang aktif disync foreground 15 detik lalu -> JANGAN diganggu!
      await insertInvoiceWithChildren(
        uuid: 'uuid-bg-active-fg',
        kode: 'TBT261215.A00002',
        syncStatus: 'syncing',
        createdAtMs: activeForegroundMs,
        queueUpdatedAtMs: activeForegroundMs,
        syncQueueStatus: 'syncing',
      );

      final syncedUuids = <String>[];
      String? emailedInvoiceNumber;
      String? trackedPrintKode;

      final dio = _buildMockDio((options, fields) async {
        final action = fields['action'] ?? '';
        if (action == 'syncOfflineBatch') {
          final list = jsonDecode(fields['transactions']!) as List;
          for (final item in list) {
            syncedUuids.add((item as Map)['client_tx_uuid'].toString());
          }
          return _jsonBody({
            'success': true,
            'server_time_ms': nowMs,
            'results': [
              {
                'success': true,
                'status': 'synced_with_warning',
                'client_tx_uuid': 'uuid-bg-stale',
                'invoice_id': 9901,
                'printed_kode': 'TBT261215.A00001',
                'final_kode': 'TBT261215.A00001-R1',
                'warnings': [
                  {'code': 'DUPLICATE_CODE_RENAMED', 'message': 'Renamed'},
                ],
              },
            ],
          });
        }
        if (action == 'kirimEmail') {
          emailedInvoiceNumber = fields['number'];
          return _jsonBody({'success': true});
        }
        if (action == 'trackPrint') {
          trackedPrintKode = fields['kode'];
          return _jsonBody({'success': true});
        }
        return _jsonBody({'success': false});
      });

      final result = await BackgroundSyncWorker.executeBackgroundTask(
        taskName: BackgroundSyncWorker.periodicTaskName,
        skipPlatformInit: true,
        dioOverride: dio,
        tokenOverride: 'valid-bg-token',
        isOnlineOverride: true,
        baseUrlOverride: baseUrl,
        nowMsOverride: nowMs,
        dbOverride: db,
      );

      expect(result, isTrue);
      // Hanya baris stale yang dipulihkan & dikirim; baris foreground aktif tetap utuh
      expect(syncedUuids, ['uuid-bg-stale']);
      expect(emailedInvoiceNumber, 'TBT261215.A00001-R1');
      expect(trackedPrintKode, 'TBT261215.A00001-R1');

      // Baris aktif foreground masih 'syncing' (tidak ditimpa background worker)
      final fgRow = (await db.query(
        'local_sync_queue',
        where: 'client_tx_uuid = ?',
        whereArgs: ['uuid-bg-active-fg'],
      ))
          .single;
      expect(fgRow['status'], 'syncing');

      // Baris tua synced >30 hari sudah di-prune oleh background task
      final oldRows = await db.query(
        'local_invoices',
        where: 'client_tx_uuid = ?',
        whereArgs: ['uuid-bg-old-prune'],
      );
      expect(oldRows, isEmpty);
    });

    test('executeBackgroundTask returns false (Result.retry) on retryable network failure and true on auth pause / offline / no token',
        () async {
      await insertInvoiceWithChildren(
        uuid: 'uuid-bg-retry',
        kode: 'TBT261215.A00010',
        syncStatus: 'pending',
        createdAtMs: nowMs,
        syncQueueStatus: 'pending',
      );

      // 1. Network timeout -> kembalikan false agar WorkManager backoff retry
      final timeoutDio = _buildMockDio((options, fields) async {
        throw DioException.connectionTimeout(
          timeout: const Duration(seconds: 10),
          requestOptions: options,
        );
      });
      final resTimeout = await BackgroundSyncWorker.executeBackgroundTask(
        taskName: BackgroundSyncWorker.periodicTaskName,
        skipPlatformInit: true,
        runAutoPrune: false,
        dioOverride: timeoutDio,
        tokenOverride: 'valid-token',
        isOnlineOverride: true,
        baseUrlOverride: baseUrl,
        nowMsOverride: nowMs,
        dbOverride: db,
      );
      expect(resTimeout, isFalse);

      // 2. Offline -> kembalikan true (tidak paksa retry loop saat offline)
      final resOffline = await BackgroundSyncWorker.executeBackgroundTask(
        taskName: BackgroundSyncWorker.periodicTaskName,
        skipPlatformInit: true,
        runAutoPrune: false,
        dioOverride: timeoutDio,
        tokenOverride: 'valid-token',
        isOnlineOverride: false,
        baseUrlOverride: baseUrl,
        nowMsOverride: nowMs + 60000,
        dbOverride: db,
      );
      expect(resOffline, isTrue);

      // 3. Token kosong -> kembalikan true
      final resNoToken = await BackgroundSyncWorker.executeBackgroundTask(
        taskName: BackgroundSyncWorker.periodicTaskName,
        skipPlatformInit: true,
        runAutoPrune: false,
        dioOverride: timeoutDio,
        tokenOverride: '',
        isOnlineOverride: true,
        baseUrlOverride: baseUrl,
        nowMsOverride: nowMs + 60000,
        dbOverride: db,
      );
      expect(resNoToken, isTrue);

      // 4. Token expired (HTTP 401) -> pause authRequired & kembalikan true tanpa wipe SQLite
      final auth401Dio = _buildMockDio((options, fields) async {
        return _jsonBody(
          {'success': false, 'message': 'Unauthorized'},
          statusCode: 401,
        );
      });
      final resAuth = await BackgroundSyncWorker.executeBackgroundTask(
        taskName: BackgroundSyncWorker.periodicTaskName,
        skipPlatformInit: true,
        runAutoPrune: false,
        dioOverride: auth401Dio,
        tokenOverride: 'expired-token',
        isOnlineOverride: true,
        baseUrlOverride: baseUrl,
        nowMsOverride: nowMs + 60000,
        dbOverride: db,
      );
      expect(resAuth, isTrue);
      expect(SyncEngine.instance.state.authRequired, isTrue);
      expect(await db.query('local_invoices'), hasLength(1));
    });
  });

  group('Phase 6 — ClockService & SyncEngine Additional Edge Cases', () {
    test('ClockService detects ahead drift (>5m), different calendar day, and backward jump beyond tolerance',
        () async {
      // Server: 2026-12-15 00:10:00 WIB (= 2026-12-14 17:10:00 UTC)
      final serverInstant = DateTime.utc(2026, 12, 14, 17, 10, 0);

      // 1. Jam perangkat lebih cepat 9 menit (hari WIB sama) -> ClockWarningLevel.drift
      final aheadStatus = await ClockService.instance.syncFromServer(
        serverTimeMs: serverInstant.millisecondsSinceEpoch,
        deviceNow: serverInstant.add(const Duration(minutes: 9)),
      );
      expect(aheadStatus.level, ClockWarningLevel.drift);
      expect(aheadStatus.message, contains('lebih cepat'));
      expect(aheadStatus.message, contains('9 menit'));

      // 2. Beda hari kalender WIB (device masih 2026-12-14 23:55 WIB, server sudah 2026-12-15 00:10 WIB)
      ClockService.instance.resetForTesting();
      final diffDayStatus = await ClockService.instance.syncFromServer(
        serverTimeMs: serverInstant.millisecondsSinceEpoch,
        deviceNow: serverInstant.subtract(const Duration(minutes: 15)),
      );
      expect(diffDayStatus.level, ClockWarningLevel.severe);
      expect(diffDayStatus.message, contains('berbeda hari'));
      expect(ClockService.formatWibDateYmd(diffDayStatus.effectiveNow), '261215');

      // 3. Mundur 30 detik (masih dalam toleransi 60s) -> ditahan ke high-water mark tanpa severe jump
      ClockService.instance.resetForTesting();
      await ClockService.instance.syncFromServer(
        serverTimeMs: serverInstant.millisecondsSinceEpoch,
        deviceNow: serverInstant,
      );
      final tinyBack = ClockService.instance.evaluateStatus(
        deviceNow: serverInstant.subtract(const Duration(seconds: 30)),
      );
      expect(tinyBack.usedHighWaterMark, isTrue);
      expect(tinyBack.level, ClockWarningLevel.none);

      // 4. Mundur 5 menit (> 60s toleransi) -> severe & ditahan ke high-water mark
      final bigBack = ClockService.instance.evaluateStatus(
        deviceNow: serverInstant.subtract(const Duration(minutes: 5)),
      );
      expect(bigBack.usedHighWaterMark, isTrue);
      expect(bigBack.level, ClockWarningLevel.severe);
      expect(bigBack.message, contains('mundur'));
    });

    test('SyncEngine batches >20 invoices in strict FIFO chunks and pauses cleanly if 401 happens during notification flush',
        () async {
      // Seed 25 invoice pending -> harus dikirim dalam 2 batch (20 + 5) berurutan FIFO
      for (var i = 1; i <= 25; i++) {
        await insertInvoiceWithChildren(
          uuid: 'uuid-chunk-${i.toString().padLeft(2, '0')}',
          kode: 'TBT261215.A${i.toString().padLeft(5, '0')}',
          syncStatus: 'pending',
          createdAtMs: nowMs + i * 1000,
          syncQueueStatus: 'pending',
          notifStatus: i == 1 ? 'queued' : null,
        );
      }

      final batchSizes = <int>[];
      final receivedOrder = <String>[];

      final dio = _buildMockDio((options, fields) async {
        final action = fields['action'] ?? '';
        if (action == 'syncOfflineBatch') {
          final list = jsonDecode(fields['transactions']!) as List;
          batchSizes.add(list.length);
          final results = <Map<String, dynamic>>[];
          for (final raw in list) {
            final map = raw as Map;
            final uuid = map['client_tx_uuid'].toString();
            final kode = map['kode'].toString();
            receivedOrder.add(uuid);
            results.add({
              'success': true,
              'status': 'synced',
              'client_tx_uuid': uuid,
              'invoice_id': 5000 + receivedOrder.length,
              'final_kode': kode,
              'warnings': [],
            });
          }
          return _jsonBody({
            'success': true,
            'server_time_ms': nowMs,
            'results': results,
          });
        }
        if (action == 'kirimEmail') {
          // Simulasi token expired tepat saat flush notifikasi
          return _jsonBody(
            {'success': false, 'error_code': 'TOKEN_EXPIRED', 'message': 'Expired'},
            statusCode: 401,
          );
        }
        return _jsonBody({'success': true});
      });

      final summary = await SyncEngine.instance.syncNow(
        dioOverride: dio,
        tokenOverride: 'valid-then-expired',
        isOnlineOverride: true,
        baseUrlOverride: baseUrl,
        nowMsOverride: nowMs,
        dbOverride: db,
      );

      expect(batchSizes, [20, 5]);
      expect(summary.invoicesSynced, 25);
      expect(summary.pausedForAuth, isTrue);
      expect(SyncEngine.instance.state.authRequired, isTrue);
      expect(
        receivedOrder,
        List.generate(25, (i) => 'uuid-chunk-${(i + 1).toString().padLeft(2, '0')}'),
      );

      // Notifikasi dikembalikan ke 'queued' (tidak hilang / tidak stuck 'sending')
      final notifRow = (await db.query('local_notification_queue')).single;
      expect(notifRow['status'], 'queued');
    });
  });

  group('Phase 6 — Mandatory Invoice Sync Gate Before Close Shift', () {
    test(
        'syncAndVerifyBeforeCloseShift blocks until ALL local invoices for store are synced (and blocks on offline/failed_manual/auth)',
        () async {
      await insertInvoiceWithChildren(
        uuid: 'uuid-cs-pending',
        kode: 'TBT261215.A00101',
        syncStatus: 'pending',
        createdAtMs: nowMs,
        syncQueueStatus: 'pending',
      );
      await insertInvoiceWithChildren(
        uuid: 'uuid-cs-manual',
        kode: 'TBT261215.A00102',
        syncStatus: 'failed_manual',
        createdAtMs: nowMs + 1000,
        syncQueueStatus: 'failed_manual',
      );

      // 1. Offline -> WAJIB diblokir (2 invoice belum sync)
      final offlineGate =
          await LocalSyncMonitorRepository.syncAndVerifyBeforeCloseShift(
        storeId: 5,
        isOnlineOverride: false,
        baseUrlOverride: baseUrl,
        dbOverride: db,
      );
      expect(offlineGate.canCloseShift, isFalse);
      expect(offlineGate.unsynced.unsyncedInvoices, 2);

      // 2. Online, invoice pending berhasil sync, tapi masih ada 1 failed_manual -> TETAP diblokir!
      final okDio = _buildMockDio((options, fields) async {
        final list = jsonDecode(fields['transactions']!) as List;
        final results = list.map((e) {
          final map = e as Map;
          return {
            'success': true,
            'status': 'synced',
            'client_tx_uuid': map['client_tx_uuid'],
            'invoice_id': 7700,
            'final_kode': map['kode'],
            'warnings': [],
          };
        }).toList();
        return _jsonBody({
          'success': true,
          'server_time_ms': nowMs,
          'results': results,
        });
      });

      final partialGate =
          await LocalSyncMonitorRepository.syncAndVerifyBeforeCloseShift(
        storeId: 5,
        dioOverride: okDio,
        tokenOverride: 'valid-token',
        isOnlineOverride: true,
        baseUrlOverride: baseUrl,
        dbOverride: db,
      );
      expect(partialGate.canCloseShift, isFalse);
      expect(partialGate.unsynced.unsyncedInvoices, 1);
      expect(partialGate.unsynced.failedManualInvoices, 1);

      // 3. Setelah failed_manual di-retry & berhasil sync -> BOLEH tutup shift!
      final failedRow = (await db.query(
        'local_invoices',
        where: 'client_tx_uuid = ?',
        whereArgs: ['uuid-cs-manual'],
      ))
          .single;
      await SyncEngine.instance.retryInvoice(
        (failedRow['local_id'] as num).toInt(),
        triggerImmediateSync: false,
        dbOverride: db,
      );

      final cleanGate =
          await LocalSyncMonitorRepository.syncAndVerifyBeforeCloseShift(
        storeId: 5,
        dioOverride: okDio,
        tokenOverride: 'valid-token',
        isOnlineOverride: true,
        baseUrlOverride: baseUrl,
        dbOverride: db,
      );
      expect(cleanGate.canCloseShift, isTrue);
      expect(cleanGate.unsynced.unsyncedInvoices, 0);
    });

    test(
        'ShiftService.tutupShift enforces hard service-level block while any local invoice is unsynced',
        () async {
      final invId = await insertInvoiceWithChildren(
        uuid: 'uuid-service-guard',
        kode: 'TBT261215.A00201',
        syncStatus: 'pending',
        createdAtMs: nowMs,
        syncQueueStatus: 'pending',
      );
      // Pastikan base_url cocok dengan ApiService.baseUrl default
      await db.update(
        'local_invoices',
        {'base_url': ApiService.baseUrl},
        where: 'local_id = ?',
        whereArgs: [invId],
      );
      await db.update(
        'local_sync_queue',
        {'base_url': ApiService.baseUrl},
        where: 'local_invoice_id = ?',
        whereArgs: [invId],
      );

      int httpCalls = 0;
      final dio = _buildMockDio((options, fields) async {
        httpCalls++;
        expect(fields['action'], 'tutupShift');
        return _jsonBody({'success': true});
      });

      // Masih ada 1 invoice pending -> ShiftService.tutupShift HARUS return false tanpa hit API!
      final blocked = await ShiftService.tutupShift(
        token: 'valid-token',
        shiftID: 99,
        storeID: 5,
        organisasiID: 2,
        totalSales: 50000,
        jumlahInvoice: 1,
        dioOverride: dio,
      );
      expect(blocked, isFalse);
      expect(httpCalls, 0);

      // Setelah invoice berstatus synced -> ShiftService.tutupShift diizinkan
      await db.update(
        'local_invoices',
        {'sync_status': 'synced', 'server_kode': 'TBT261215.A00201'},
        where: 'local_id = ?',
        whereArgs: [invId],
      );
      await db.update(
        'local_sync_queue',
        {'status': 'synced'},
        where: 'local_invoice_id = ?',
        whereArgs: [invId],
      );

      final allowed = await ShiftService.tutupShift(
        token: 'valid-token',
        shiftID: 99,
        storeID: 5,
        organisasiID: 2,
        totalSales: 50000,
        jumlahInvoice: 1,
        dioOverride: dio,
      );
      expect(allowed, isTrue);
      expect(httpCalls, 1);
    });

    testWidgets(
        'showCloseShiftSyncRequiredDialog blocks Close Shift with NO Tetap Tutup bypass and offers Sync Ulang / Login Ulang',
        (tester) async {
      CloseShiftSyncBlockAction? actionResult;

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (ctx) => Scaffold(
              body: Column(
                children: [
                  ElevatedButton(
                    onPressed: () async {
                      actionResult = await showCloseShiftSyncRequiredDialog(
                        context: ctx,
                        summary: const UnsyncedOutboxSummary(
                          unsyncedInvoices: 3,
                          pendingInvoices: 2,
                          failedManualInvoices: 1,
                          unsyncedTotal: 175000,
                        ),
                        isOnline: true,
                        authRequired: false,
                      );
                    },
                    child: const Text('Open Normal Block'),
                  ),
                  ElevatedButton(
                    onPressed: () async {
                      actionResult = await showCloseShiftSyncRequiredDialog(
                        context: ctx,
                        summary: const UnsyncedOutboxSummary(
                          unsyncedInvoices: 1,
                          pendingInvoices: 1,
                          unsyncedTotal: 50000,
                        ),
                        isOnline: true,
                        authRequired: true,
                      );
                    },
                    child: const Text('Open Auth Block'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      // 1. Mode normal: wajib ada "Sync Ulang" & "Lihat Antrean", TIDAK BOLEH ada "Tetap Tutup"
      await tester.tap(find.text('Open Normal Block'));
      await tester.pumpAndSettle();

      expect(find.text('Wajib Sync Sebelum Tutup Shift'), findsOneWidget);
      expect(
        find.textContaining('3 invoice lokal belum tersinkronisasi'),
        findsOneWidget,
      );
      expect(find.text('Tetap Tutup'), findsNothing);
      expect(find.text('Sync Ulang'), findsOneWidget);
      expect(find.text('Lihat Antrean'), findsOneWidget);

      await tester.tap(find.text('Sync Ulang'));
      await tester.pumpAndSettle();
      expect(actionResult, CloseShiftSyncBlockAction.retrySync);

      // 2. Mode authRequired: tawarkan "Login Ulang", tetap TIDAK ada "Tetap Tutup"
      await tester.tap(find.text('Open Auth Block'));
      await tester.pumpAndSettle();

      expect(find.text('Tetap Tutup'), findsNothing);
      expect(find.text('Login Ulang'), findsOneWidget);

      await tester.tap(find.text('Login Ulang'));
      await tester.pumpAndSettle();
      expect(actionResult, CloseShiftSyncBlockAction.reLogin);
    });
  });
}
