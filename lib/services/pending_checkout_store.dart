import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';

/// Status siklus hidup UUID checkout di penyimpanan lokal (F1 / F2 / F3).
///
/// - [draft]     : UUID baru dibuat untuk keranjang berjalan (belum dikirim).
/// - [sending]   : Request `prosesBayar` sedang/baru saja dikirim ke server
///                 (jika app crash/di-kill di tengah jalan, wajib diverifikasi).
/// - [ambiguous] : Timeout/gangguan jaringan/error pasca-kirim; status server
///                 belum diketahui dan keranjang wajib dikunci sampai dicek.
enum PendingCheckoutStatus {
  draft,
  sending,
  ambiguous;

  static PendingCheckoutStatus fromWire(String? raw) {
    switch ((raw ?? '').trim().toLowerCase()) {
      case 'sending':
        return PendingCheckoutStatus.sending;
      case 'ambiguous':
        return PendingCheckoutStatus.ambiguous;
      default:
        return PendingCheckoutStatus.draft;
    }
  }
}

/// Snapshot minimal transaksi checkout berjalan yang dipersist ke disk agar
/// tetap bertahan melintasi app kill / crash / restart (F1).
class PendingCheckoutRecord {
  final String clientTxUuid;
  final String number;
  final int storeId;
  final int organisasiId;
  final PendingCheckoutStatus status;
  final double total;
  final double ongkir;
  final int caraBayarId;
  final String voucher;
  final int redeemPoints;
  final bool isStrictOffline;
  final String updatedAt;

  const PendingCheckoutRecord({
    required this.clientTxUuid,
    required this.number,
    required this.storeId,
    required this.organisasiId,
    required this.status,
    this.total = 0,
    this.ongkir = 0,
    this.caraBayarId = 0,
    this.voucher = '',
    this.redeemPoints = 0,
    this.isStrictOffline = false,
    required this.updatedAt,
  });

  /// True jika request checkout sudah (atau mungkin sudah) terkirim ke server
  /// dan belum mendapat konfirmasi akhir (committed atau not_found).
  bool get requiresVerification =>
      status == PendingCheckoutStatus.sending ||
      status == PendingCheckoutStatus.ambiguous;

  String get shortId {
    final trimmed = clientTxUuid.trim();
    if (trimmed.length >= 8) {
      return trimmed.substring(0, 8).toUpperCase();
    }
    return trimmed.toUpperCase();
  }

  PendingCheckoutRecord copyWith({
    String? clientTxUuid,
    String? number,
    int? storeId,
    int? organisasiId,
    PendingCheckoutStatus? status,
    double? total,
    double? ongkir,
    int? caraBayarId,
    String? voucher,
    int? redeemPoints,
    bool? isStrictOffline,
    String? updatedAt,
  }) {
    return PendingCheckoutRecord(
      clientTxUuid: clientTxUuid ?? this.clientTxUuid,
      number: number ?? this.number,
      storeId: storeId ?? this.storeId,
      organisasiId: organisasiId ?? this.organisasiId,
      status: status ?? this.status,
      total: total ?? this.total,
      ongkir: ongkir ?? this.ongkir,
      caraBayarId: caraBayarId ?? this.caraBayarId,
      voucher: voucher ?? this.voucher,
      redeemPoints: redeemPoints ?? this.redeemPoints,
      isStrictOffline: isStrictOffline ?? this.isStrictOffline,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, dynamic> toJson() => {
        'client_tx_uuid': clientTxUuid,
        'number': number,
        'store_id': storeId,
        'organisasi_id': organisasiId,
        'status': status.name,
        'total': total,
        'ongkir': ongkir,
        'cara_bayar_id': caraBayarId,
        'voucher': voucher,
        'redeem_points': redeemPoints,
        'is_strict_offline': isStrictOffline,
        'updated_at': updatedAt,
      };

  static PendingCheckoutRecord? fromJson(Map<String, dynamic>? json) {
    if (json == null) return null;
    final uuid = (json['client_tx_uuid'] ?? '').toString().trim();
    if (uuid.isEmpty) return null;
    return PendingCheckoutRecord(
      clientTxUuid: uuid,
      number: (json['number'] ?? '').toString(),
      storeId: (json['store_id'] as num?)?.toInt() ?? 0,
      organisasiId: (json['organisasi_id'] as num?)?.toInt() ?? 0,
      status: PendingCheckoutStatus.fromWire(json['status']?.toString()),
      total: (json['total'] as num?)?.toDouble() ?? 0,
      ongkir: (json['ongkir'] as num?)?.toDouble() ?? 0,
      caraBayarId: (json['cara_bayar_id'] as num?)?.toInt() ?? 0,
      voucher: (json['voucher'] ?? '').toString(),
      redeemPoints: (json['redeem_points'] as num?)?.toInt() ?? 0,
      isStrictOffline: json['is_strict_offline'] == true ||
          json['is_strict_offline'] == 1,
      updatedAt: (json['updated_at'] ?? '').toString(),
    );
  }
}

/// Penyimpanan persisten (SharedPreferences) untuk UUID transaksi checkout
/// berjalan dan jejak audit override manual supervisor (F1 / F2).
class PendingCheckoutStore {
  static const String _keyRecord = 'pos_pending_checkout_tx_v1';
  static const String _keyOverrideAuditLog =
      'pos_checkout_override_audit_log_v1';
  static const int _maxAuditEntries = 100;

  static Future<SharedPreferences> _resolvePrefs(
    SharedPreferences? prefs,
  ) async {
    return prefs ?? await SharedPreferences.getInstance();
  }

  /// Simpan atau perbarui record UUID checkout berjalan.
  static Future<void> save(
    PendingCheckoutRecord record, {
    SharedPreferences? prefs,
  }) async {
    final p = await _resolvePrefs(prefs);
    await p.setString(_keyRecord, jsonEncode(record.toJson()));
  }

  /// Muat record UUID checkout yang tersimpan (semua status), atau null.
  static Future<PendingCheckoutRecord?> load({
    SharedPreferences? prefs,
  }) async {
    final p = await _resolvePrefs(prefs);
    final raw = p.getString(_keyRecord);
    if (raw == null || raw.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return PendingCheckoutRecord.fromJson(decoded);
      }
      if (decoded is Map) {
        return PendingCheckoutRecord.fromJson(
          Map<String, dynamic>.from(decoded),
        );
      }
    } catch (_) {
      return null;
    }
    return null;
  }

  /// Muat record checkout yang WAJIB diverifikasi (status `sending`/`ambiguous`).
  /// Jika [storeId] / [organisasiId] diberikan (> 0), hanya mengembalikan record
  /// milik tenant/store yang sama (bila record menyimpan ID > 0).
  static Future<PendingCheckoutRecord?> loadUnverified({
    int? storeId,
    int? organisasiId,
    SharedPreferences? prefs,
  }) async {
    final rec = await load(prefs: prefs);
    if (rec == null || !rec.requiresVerification) return null;
    if (organisasiId != null &&
        organisasiId > 0 &&
        rec.organisasiId > 0 &&
        rec.organisasiId != organisasiId) {
      return null;
    }
    if (storeId != null &&
        storeId > 0 &&
        rec.storeId > 0 &&
        rec.storeId != storeId) {
      return null;
    }
    return rec;
  }

  /// Hapus UUID tersimpan — HANYA dipanggil setelah status terkonfirmasi
  /// (committed di server, confirmed `not_found`, penolakan definitif server,
  /// atau override eksplisit supervisor yang sudah tercatat audit).
  static Future<void> clear({SharedPreferences? prefs}) async {
    final p = await _resolvePrefs(prefs);
    await p.remove(_keyRecord);
  }

  /// Catat audit log lokal ketika kasir/supervisor menggunakan jalan keluar
  /// manual untuk membuka kunci keranjang pasca-ambigu (F2).
  static Future<void> recordSupervisorOverride({
    required PendingCheckoutRecord record,
    required int userId,
    required String reason,
    SharedPreferences? prefs,
  }) async {
    final p = await _resolvePrefs(prefs);
    final existing = await loadSupervisorOverrides(prefs: p);
    final entry = <String, dynamic>{
      'timestamp': DateTime.now().toIso8601String(),
      'user_id': userId,
      'client_tx_uuid': record.clientTxUuid,
      'number': record.number,
      'store_id': record.storeId,
      'organisasi_id': record.organisasiId,
      'previous_status': record.status.name,
      'total': record.total,
      'reason': reason.trim(),
    };
    final updated = [entry, ...existing];
    if (updated.length > _maxAuditEntries) {
      updated.removeRange(_maxAuditEntries, updated.length);
    }
    await p.setString(_keyOverrideAuditLog, jsonEncode(updated));
  }

  /// Baca riwayat audit override supervisor (terbaru di indeks 0).
  static Future<List<Map<String, dynamic>>> loadSupervisorOverrides({
    SharedPreferences? prefs,
  }) async {
    final p = await _resolvePrefs(prefs);
    final raw = p.getString(_keyOverrideAuditLog);
    if (raw == null || raw.trim().isEmpty) return [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return decoded
            .whereType<Map>()
            .map((m) => Map<String, dynamic>.from(m))
            .toList();
      }
    } catch (_) {
      return [];
    }
    return [];
  }
}
