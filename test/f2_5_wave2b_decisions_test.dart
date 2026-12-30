import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:mobile_pos/local/local_cart_repository.dart';
import 'package:mobile_pos/local/local_database.dart';

Future<Database> _openLatestInMemoryDb() async {
  final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
  await LocalDatabase.configureDatabase(db);
  await LocalDatabase.createLatestSchema(db);
  return db;
}

void main() {
  sqfliteFfiInit();

  group('Fase 2.5 Gelombang 2B — F2 Pencarian Member Offline (telp_last4)', () {
    late Database db;

    setUp(() async {
      db = await _openLatestInMemoryDb();
      LocalDatabase.instance.setTestDatabase(db);

      final now = DateTime.now().millisecondsSinceEpoch;
      final members = [
        {
          'organisasi_id': 76,
          'dim_bp_id': 101,
          'kode': 'MBR001',
          'nama': 'Adi Nugroho',
          'telp': LocalDatabase.maskPhone('081234567890'), // 0812*****890
          'telp_last4': '7890',
          'email': '',
          'email_masked': LocalDatabase.maskEmail('adi@example.com'),
          'has_telp': 1,
          'has_email': 1,
          'diskon_grupbp': 5.0,
          'active_point': 120,
          'synced_at': now,
        },
        {
          'organisasi_id': 76,
          'dim_bp_id': 102,
          'kode': 'MBR002',
          'nama': 'Budi Santoso',
          'telp': LocalDatabase.maskPhone('085799997890'), // 0857*****890
          'telp_last4': '7890',
          'email': '',
          'email_masked': LocalDatabase.maskEmail('budi@example.com'),
          'has_telp': 1,
          'has_email': 1,
          'diskon_grupbp': 10.0,
          'active_point': 250,
          'synced_at': now,
        },
        {
          'organisasi_id': 76,
          'dim_bp_id': 103,
          'kode': 'MBR003',
          'nama': 'Citra Lestari',
          'telp': LocalDatabase.maskPhone('+6281200004321'), // +628*****321
          'telp_last4': '4321',
          'email': '',
          'email_masked': '',
          'has_telp': 1,
          'has_email': 0,
          'diskon_grupbp': 0.0,
          'active_point': 10,
          'synced_at': now,
        },
        {
          'organisasi_id': 76,
          'dim_bp_id': 104,
          'kode': 'MBR7890',
          'nama': 'Dewi Kartika',
          'telp': LocalDatabase.maskPhone('081355551111'),
          'telp_last4': '1111',
          'email': '',
          'email_masked': '',
          'has_telp': 1,
          'has_email': 0,
          'diskon_grupbp': 0.0,
          'active_point': 0,
          'synced_at': now,
        },
      ];

      for (final m in members) {
        await db.insert('local_members', m);
      }
    });

    tearDown(() async {
      await LocalDatabase.instance.closeAndResetForTesting();
    });

    test('input nomor HP penuh 0857... cocok ke telp_last4 & memprioritaskan awalan 0857 di urutan pertama', () async {
      final results = await LocalCartRepository.searchMembers(
        organisasiId: 76,
        keyword: '085799997890',
        loyaltyActive: true,
      );

      expect(results.length, 2);
      // Budi (0857*****890) harus berada di urutan #1 di atas Adi (0812*****890)
      expect(results[0]['dim_bp_id'], 102);
      expect(results[0]['nama'], 'Budi Santoso');
      expect(results[1]['dim_bp_id'], 101);
      // Pastikan tidak pernah membocorkan email atau HP mentah
      expect(results[0]['email'], '');
      expect(results[0]['telp'].toString().contains('*'), isTrue);
      expect(results[0]['telp_last4'], '7890');
    });

    test('input nomor HP berformat (+62 812-0000-4321) dan 0812-0000-4321 sama-sama menemukan member +62', () async {
      final resIntl = await LocalCartRepository.searchMembers(
        organisasiId: 76,
        keyword: '+62 812-0000-4321',
      );
      expect(resIntl.length, 1);
      expect(resIntl.first['dim_bp_id'], 103);

      final resLocal = await LocalCartRepository.searchMembers(
        organisasiId: 76,
        keyword: '0812-0000-4321',
      );
      expect(resLocal.length, 1);
      expect(resLocal.first['dim_bp_id'], 103);
    });

    test('input 4 digit terakhir HP (7890) tetap menemukan semua member berakhiran 7890 + kode MBR7890', () async {
      final results = await LocalCartRepository.searchMembers(
        organisasiId: 76,
        keyword: '7890',
      );

      final ids = results.map((r) => r['dim_bp_id']).toSet();
      expect(ids, containsAll([101, 102, 104]));
    });

    test('input kode member berhuruf+angka (MBR7890) TIDAK memicu pencocokan palsu telp_last4', () async {
      final results = await LocalCartRepository.searchMembers(
        organisasiId: 76,
        keyword: 'MBR7890',
      );

      expect(results.length, 1);
      expect(results.first['dim_bp_id'], 104);
      expect(results.first['kode'], 'MBR7890');
    });

    test('input nama tetap bekerja & tidak pernah mengekspos PII mentah', () async {
      final results = await LocalCartRepository.searchMembers(
        organisasiId: 76,
        keyword: 'adi',
      );

      expect(results.length, 1);
      expect(results.first['dim_bp_id'], 101);
      expect(results.first['email'], '');
      expect(results.first['email_masked'], isNotEmpty);
      expect(results.first['has_email'], isTrue);
      expect(results.first['has_telp'], isTrue);
    });
  });
}
