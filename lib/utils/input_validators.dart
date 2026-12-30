/// F3-2: Helper parsing defensif jalur pembayaran & validasi input frontend.
///
/// Dirancang agar:
/// - Menangani `success: true / 1 / '1' / 'true'` secara konsisten.
/// - Parsing nominal aman terhadap format Indonesia (`15.000`, `15.000,50`)
///   maupun format desimal standar (`15000.50`) tanpa crash cast `num`.
/// - Deteksi tunai (`isCashPaymentMethod`) mengutamakan flag `is_cash` dari
///   server dengan fallback aman yang menolak `"Non Tunai"`, `"Cashless"`, dll.
/// - Validator form non-destruktif (meminta user memperbaiki saat simpan,
///   tidak mengunci data lama yang sudah tersimpan).
class PaymentParsing {
  static bool isSuccessFlag(dynamic val) {
    if (val is bool) return val;
    if (val is num) return val == 1;
    final s = (val?.toString() ?? '').trim().toLowerCase();
    return s == 'true' || s == '1';
  }

  /// Parsing angka uang/qty defensif (tidak pernah throw).
  /// Mendukung:
  /// - `num` (int/double, menolak NaN/Infinity)
  /// - String standar `"15000"`, `"15000.50"`
  /// - Format Indonesia `"15.000"`, `"1.250.000,50"`, `"Rp 15.000"`
  static double parseAmount(dynamic val, {double fallback = 0.0}) {
    if (val == null) return fallback;
    if (val is num) {
      final d = val.toDouble();
      return (d.isNaN || d.isInfinite) ? fallback : d;
    }
    var s = val.toString().trim();
    if (s.isEmpty) return fallback;

    // Hilangkan prefix mata uang & spasi
    s = s.replaceAll(RegExp(r'^(rp\.?\s*)', caseSensitive: false), '');
    s = s.replaceAll(RegExp(r'\s+'), '');
    if (s.isEmpty) return fallback;

    // Deteksi format ribuan Indonesia vs US
    final hasDot = s.contains('.');
    final hasComma = s.contains(',');

    if (hasDot && hasComma) {
      final lastDot = s.lastIndexOf('.');
      final lastComma = s.lastIndexOf(',');
      if (lastComma > lastDot) {
        // Format Indonesia: 1.250.000,50
        s = s.replaceAll('.', '').replaceAll(',', '.');
      } else {
        // Format US: 1,250,000.50
        s = s.replaceAll(',', '');
      }
    } else if (hasComma && !hasDot) {
      // Contoh "15,000" (ribuan US) vs "15,5" / "15,50" (desimal Indonesia)
      if (RegExp(r'^-?\d{1,3}(,\d{3})+$').hasMatch(s)) {
        s = s.replaceAll(',', '');
      } else {
        s = s.replaceAll(',', '.');
      }
    } else if (hasDot && !hasComma) {
      // Contoh "15.000" atau "1.250.000" (ribuan Indonesia) vs "15.5" / "15.50"
      if (RegExp(r'^-?\d{1,3}(\.\d{3})+$').hasMatch(s)) {
        s = s.replaceAll('.', '');
      }
    }

    final parsed = double.tryParse(s);
    if (parsed == null || parsed.isNaN || parsed.isInfinite) {
      return fallback;
    }
    return parsed;
  }

  static int parseIntSafe(dynamic val, {int fallback = 0}) {
    if (val is int) return val;
    if (val is num) {
      final d = val.toDouble();
      if (d.isNaN || d.isInfinite) return fallback;
      return d.round();
    }
    final s = (val?.toString() ?? '').trim();
    if (s.isEmpty) return fallback;
    final direct = int.tryParse(s);
    if (direct != null) return direct;
    final d = parseAmount(s, fallback: double.nan);
    if (d.isNaN || d.isInfinite) return fallback;
    return d.round();
  }

  static const List<String> _nonCashPatterns = [
    'non tunai',
    'non-tunai',
    'nontunai',
    'non cash',
    'non-cash',
    'noncash',
    'cashless',
    'e-cash',
    'ecash',
    'cashback',
    'qris',
    'transfer',
    'edc',
    'debit',
    'kredit',
    'credit',
    'e-payment',
    'epayment',
    'e-wallet',
    'ewallet',
    'virtual account',
    'gofood',
    'grabfood',
    'shopeefood',
    'gopay',
    'ovo',
    'dana',
    'linkaja',
    'shopeepay',
  ];

  static final RegExp _cashWordRegex = RegExp(
    r'(?:^|[^a-z0-9])(cash|tunai)(?:$|[^a-z0-9])',
    caseSensitive: false,
  );

  /// Deteksi tunai dari nama metode bayar (fallback aman bila flag `is_cash`
  /// belum tersedia dari server versi lama).
  static bool isCashPaymentName(String nama) {
    final norm = nama.trim().toLowerCase();
    if (norm.isEmpty) return false;
    for (final nc in _nonCashPatterns) {
      if (norm.contains(nc)) return false;
    }
    return _cashWordRegex.hasMatch(norm);
  }

  /// Deteksi tunai dari map cara bayar: utamakan flag eksplisit `is_cash` dari
  /// server (`1`/`0`/`true`/`false`), fallback ke [isCashPaymentName].
  static bool isCashPaymentMethod(Map<String, dynamic> row) {
    if (row.containsKey('is_cash') && row['is_cash'] != null) {
      final raw = row['is_cash'];
      if (raw is bool) return raw;
      if (raw is num) {
        if (raw == 1) return true;
        if (raw == 0) return false;
      }
      final s = raw.toString().trim().toLowerCase();
      if (s == '1' || s == 'true') return true;
      if (s == '0' || s == 'false') return false;
    }
    return isCashPaymentName((row['nama'] ?? '').toString());
  }
}

class InputValidators {
  static const double maxPettyCashNominalPerEntry = 100000000.0; // Rp 100 jt
  static const int maxPettyCashBackdateDays = 90;
  static const int maxPettyCashPhotos = 5;
  static const double maxAdjustmentAbsQty = 100000.0;
  static const int maxKemasanQtyPerRow = 999;
  static const int maxTextFieldShort = 100;
  static const int maxTextFieldMedium = 255;
  static const int maxInvoiceNoteLength = 500;

  static final RegExp _emailRegex = RegExp(
    r'^[^\s@]+@[^\s@]+\.[^\s@]{2,}$',
  );

  /// Validasi tarif pajak outlet (0% s/d 100%).
  /// Mengembalikan null jika valid, atau pesan error jika tidak valid.
  static String? validateOutletTax(String rawText) {
    final trimmed = rawText.trim();
    if (trimmed.isEmpty) return null; // dianggap 0%
    final parsed = double.tryParse(trimmed.replaceAll(',', '.'));
    if (parsed == null || parsed.isNaN || parsed.isInfinite) {
      return 'Tarif pajak harus berupa angka valid (0 - 100%)';
    }
    if (parsed < 0 || parsed > 100) {
      return 'Tarif pajak harus antara 0% sampai 100%';
    }
    return null;
  }

  /// Validasi NPWP opsional: boleh kosong; jika diisi wajib 15 atau 16 digit
  /// (boleh dipisah titik/strip standar NPWP seperti `01.234.567.8-901.000`).
  static String? validateOptionalNpwp(String rawText) {
    final trimmed = rawText.trim();
    if (trimmed.isEmpty) return null;
    if (!RegExp(r'^[0-9.\-\s]+$').hasMatch(trimmed)) {
      return 'Format NPWP hanya boleh berisi angka, titik, atau strip';
    }
    final digits = trimmed.replaceAll(RegExp(r'[^0-9]'), '');
    if (digits.length != 15 && digits.length != 16) {
      return 'NPWP harus terdiri dari 15 atau 16 digit angka';
    }
    return null;
  }

  /// Validasi email opsional (member, dsb.).
  static String? validateOptionalEmail(String? rawText) {
    final trimmed = (rawText ?? '').trim();
    if (trimmed.isEmpty) return null;
    if (trimmed.length > maxTextFieldShort) {
      return 'Email maksimal $maxTextFieldShort karakter';
    }
    if (!_emailRegex.hasMatch(trimmed)) {
      return 'Format email tidak valid (contoh: nama@domain.com)';
    }
    return null;
  }

  /// Validasi tanggal kas kecil: tidak boleh di masa depan & tidak backdating > 90 hari.
  static String? validatePettyCashDate(DateTime date, {DateTime? now}) {
    final ref = now ?? DateTime.now();
    final today = DateTime(ref.year, ref.month, ref.day);
    final picked = DateTime(date.year, date.month, date.day);
    if (picked.isAfter(today)) {
      return 'Tanggal transaksi tidak boleh melebihi hari ini';
    }
    final earliest = today.subtract(
      const Duration(days: maxPettyCashBackdateDays),
    );
    if (picked.isBefore(earliest)) {
      return 'Tanggal transaksi tidak boleh lebih dari $maxPettyCashBackdateDays hari ke belakang';
    }
    return null;
  }

  /// Validasi nominal kas kecil per baris / total.
  static String? validatePettyCashNominal(double nominal, {String label = 'Nominal'}) {
    if (nominal.isNaN || nominal.isInfinite || nominal <= 0) {
      return '$label harus lebih dari 0';
    }
    if (nominal > maxPettyCashNominalPerEntry) {
      return '$label melebihi batas maksimal (Rp 100.000.000)';
    }
    return null;
  }

  /// Validasi qty penyesuaian stok: batas absolut, presisi maks 2 desimal, dan
  /// melarang negatif pada mode `count`.
  static String? validateAdjustmentQty(
    double qty, {
    required bool allowNegative,
  }) {
    if (qty.isNaN || qty.isInfinite) {
      return 'Qty tidak valid';
    }
    if (!allowNegative && qty < 0) {
      return 'Mode Set Total tidak boleh bernilai negatif';
    }
    if (qty.abs() > maxAdjustmentAbsQty) {
      return 'Qty melebihi batas wajar maksimal (${maxAdjustmentAbsQty.toInt()})';
    }
    // Maks 2 angka di belakang koma
    final scaled = (qty * 100).roundToDouble();
    if ((qty * 100 - scaled).abs() > 1e-6) {
      return 'Qty maksimal 2 angka desimal';
    }
    return null;
  }

  /// Validasi panjang teks bebas.
  static String? validateMaxLength(
    String? rawText, {
    required int maxLength,
    required String fieldLabel,
  }) {
    final text = (rawText ?? '').trim();
    if (text.length > maxLength) {
      return '$fieldLabel maksimal $maxLength karakter';
    }
    return null;
  }
}
