import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/foundation.dart' show kIsWeb, visibleForTesting;
import 'package:http/http.dart' as http;
import 'package:image/image.dart' as img;
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:print_bluetooth_thermal/print_bluetooth_thermal.dart';
import 'package:esc_pos_utils_plus/esc_pos_utils_plus.dart';
import '../services/device_identity_service.dart';
import 'input_validators.dart';
import 'url_security.dart';

// ── Ukuran kertas yang didukung ────────────────────────────────
//
// [normalCols]  — jumlah karakter per baris untuk font normal
// [logoWidth]   — lebar logo (px) saat di-resize untuk thermal
//
// Simpan pilihan user via [PrinterPaper.name] (mis. di SharedPreferences),
// lalu baca lagi dengan [PrinterPaper.fromName].
enum PrinterPaper {
  mm58(PaperSize.mm58, 32, 200, 384, '58 mm'),
  mm80(PaperSize.mm80, 48, 320, 576, '80 mm');

  const PrinterPaper(
    this.paperSize,
    this.normalCols,
    this.logoWidth,
    this.dots,
    this.label,
  );

  final PaperSize paperSize;
  final int normalCols;
  final int logoWidth;

  /// Lebar area cetak dalam dot (58mm = 384, 80mm = 576).
  final int dots;
  final String label;

  /// Baca dari string tersimpan. Default mm58 jika null / tidak dikenal
  /// (supaya perilaku lama tidak berubah untuk user yang belum set).
  static PrinterPaper fromName(String? name) {
    return PrinterPaper.values.firstWhere(
      (p) => p.name == name,
      orElse: () => PrinterPaper.mm58,
    );
  }
}

class PrinterHelper {
  @visibleForTesting
  static Future<bool> Function(List<int> bytes)? debugWriteBytes;

  @visibleForTesting
  static Future<bool> Function()? debugIsConnectedOverride;

  @visibleForTesting
  static Future<bool> Function(String mac)? debugConnectOverride;

  @visibleForTesting
  static Future<void> Function()? debugDisconnectOverride;

  @visibleForTesting
  static Future<bool> Function({required bool requestIfNeeded})?
      debugBluetoothPermissionOverride;

  static String? _activeConnectedMac;

  /// MAC address Bluetooth yang saat ini terhubung melalui [PrinterHelper.connect].
  static String? get activeConnectedMac => _activeConnectedMac;

  static final RegExp _macPattern =
      RegExp(r'^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$');

  /// F3-5: Validasi format alamat MAC Bluetooth (`AA:BB:CC:DD:EE:FF`).
  static bool isValidMacAddress(String? mac) {
    final cleaned = (mac ?? '').trim();
    return cleaned.isNotEmpty && _macPattern.hasMatch(cleaned);
  }

  /// F3-5: Reset state test & hook internal [PrinterHelper].
  @visibleForTesting
  static void resetTestHooks() {
    debugWriteBytes = null;
    debugIsConnectedOverride = null;
    debugConnectOverride = null;
    debugDisconnectOverride = null;
    debugBluetoothPermissionOverride = null;
    _activeConnectedMac = null;
  }

  /// F3-5: Cek/minta izin Bluetooth secara aman mengikuti versi Android SDK.
  /// - Android <= 11 (SDK <= 30): `BLUETOOTH`/`BLUETOOTH_ADMIN` adalah izin
  ///   install-time; TIDAK meminta `ACCESS_FINE/COARSE_LOCATION` untuk
  ///   membaca daftar paired devices (`bondedDevices`) atau RFCOMM print.
  /// - Android 12+ (SDK >= 31): hanya meminta `Permission.bluetoothConnect`
  ///   (izin "Perangkat Terdekat" yang dibutuhkan `print_bluetooth_thermal`).
  static Future<bool> ensureBluetoothPermissions({
    bool requestIfNeeded = true,
    int? sdkIntOverride,
    Future<PermissionStatus> Function()? bluetoothConnectStatusOverride,
    Future<PermissionStatus> Function()? bluetoothConnectRequestOverride,
  }) async {
    final permOverride = debugBluetoothPermissionOverride;
    if (permOverride != null) {
      return permOverride(requestIfNeeded: requestIfNeeded);
    }

    if (sdkIntOverride == null && (kIsWeb || !Platform.isAndroid)) {
      return true;
    }

    final int? sdkInt =
        sdkIntOverride ?? (await DeviceIdentityService.getIdentity()).androidSdkInt;

    // Android <= 11 (API <= 30): tidak perlu runtime permission lokasi / Nearby Devices
    if (sdkInt != null && sdkInt <= 30) {
      return true;
    }

    // Android 12+ (API >= 31) atau fallback saat SDK tidak terbaca:
    // permission_handler otomatis mengembalikan granted pada API < 31 untuk bluetoothConnect.
    try {
      final status = bluetoothConnectStatusOverride != null
          ? await bluetoothConnectStatusOverride()
          : await Permission.bluetoothConnect.status;
      if (status.isGranted) return true;
      if (!requestIfNeeded) return false;
      final requested = bluetoothConnectRequestOverride != null
          ? await bluetoothConnectRequestOverride()
          : await Permission.bluetoothConnect.request();
      return requested.isGranted;
    } catch (_) {
      return false;
    }
  }

  /// F3-5: Pastikan printer terhubung KHUSUS ke printer yang dipilih & tersimpan
  /// di `SharedPreferences` (`printer_mac`), sehingga struk tidak pernah terkirim
  /// ke perangkat Bluetooth lain yang tidak terkonfigurasi.
  static Future<({bool connected, String? errorMessage, String? mac})>
      ensureSavedPrinterConnected({bool requestPermission = true}) async {
    final hasPerm = await ensureBluetoothPermissions(
      requestIfNeeded: requestPermission,
    );
    if (!hasPerm) {
      return (
        connected: false,
        errorMessage:
            'Izin Bluetooth (Perangkat Terdekat) belum diizinkan. Buka Pengaturan Aplikasi untuk mengaktifkan.',
        mac: null,
      );
    }

    final prefs = await SharedPreferences.getInstance();
    final savedMac = (prefs.getString('printer_mac') ?? '').trim();
    if (!isValidMacAddress(savedMac)) {
      return (
        connected: false,
        errorMessage:
            'Belum ada printer yang dipilih. Buka menu Pengaturan Printer terlebih dahulu.',
        mac: null,
      );
    }

    final alreadyConn = await isConnected();
    if (alreadyConn &&
        _activeConnectedMac != null &&
        _activeConnectedMac!.toUpperCase() == savedMac.toUpperCase()) {
      return (connected: true, errorMessage: null, mac: savedMac);
    }

    // Jika sedang terhubung ke perangkat lain atau perangkat tidak teridentifikasi,
    // putuskan dulu agar struk hanya terkirim ke printer terpilih.
    if (alreadyConn) {
      await disconnect();
    }

    final ok = await connect(savedMac);
    if (!ok) {
      return (
        connected: false,
        errorMessage:
            'Gagal menghubungkan ke printer terpilih ($savedMac). Periksa koneksi Bluetooth printer.',
        mac: savedMac,
      );
    }

    return (connected: true, errorMessage: null, mac: savedMac);
  }

  static Future<bool> _writeBytes(List<int> bytes) {
    final override = debugWriteBytes;
    if (override != null) return override(bytes);
    return PrintBluetoothThermal.writeBytes(bytes);
  }

  // ── Setting ukuran kertas (global) ───────────────────────────
  //
  // Set sekali saat app start dan setiap kali user mengubah
  // pilihan di halaman setting printer:
  //   PrinterHelper.paper = PrinterPaper.fromName(prefs.getString('printer_paper'));
  static PrinterPaper paper = PrinterPaper.mm58;

  // Override jumlah karakter per baris (font normal).
  // Beberapa printer 80mm murah hanya mencetak 512 dot (72mm), bukan 576,
  // sehingga 48 kolom terpotong di kanan. Untuk kasus itu set ke 42.
  // null = pakai nilai default dari [paper].
  static int? normalColsOverride;

  // Rata tengah manual. Perintah rata tengah printer (ESC a) dihitung
  // terhadap area cetak printer (mis. 80mm), bukan lebar kertas yang
  // terpasang (mis. 58mm), sehingga teks rata tengah bergeser ke kanan
  // dan terpotong. Saat aktif, rata tengah dihitung di app: teks diberi
  // spasi di depan berdasarkan jumlah kolom kertas, dan logo ditaruh di
  // tengah kanvas putih selebar kertas. Hanya memakai spasi dan data
  // gambar biasa, tidak ada perintah ESC/POS tambahan, jadi aman di
  // printer yang tidak mendukung GS L / GS W.
  static bool softCenter = false;

  static const String _kPaper = 'printer_paper';
  static const String _kCols = 'printer_cols_override';
  static const String _kSoft = 'printer_soft_center';

  // ── Muat setting dari SharedPreferences ──────────────────────
  //
  // Dipanggil otomatis di awal setiap print (murah), jadi tidak perlu
  // diinisialisasi di main(). Perubahan di halaman Pengaturan Printer
  // langsung berlaku di print berikutnya.
  static Future<void> loadSettings() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      paper = PrinterPaper.fromName(prefs.getString(_kPaper));
      softCenter = prefs.getBool(_kSoft) ?? false;
      final cols = prefs.getInt(_kCols);
      normalColsOverride = (cols == null || cols <= 0) ? null : cols;
    } catch (_) {
      // Pakai nilai yang sudah ada di memori
    }
  }

  // ── Simpan setting ukuran kertas & rata tengah manual ────────
  static Future<void> saveSettings({
    required PrinterPaper paper,
    bool softCenter = false,
  }) async {
    PrinterHelper.paper = paper;
    PrinterHelper.softCenter = softCenter;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kPaper, paper.name);
    await prefs.setBool(_kSoft, softCenter);
  }

  // ── Teks dengan rata tengah manual ───────────────────────────
  //
  // Pengganti generator.text(). Jika mode rata tengah manual aktif dan
  // style meminta PosAlign.center, teks diberi spasi di depan agar
  // berada di tengah kolom kertas (58mm: 32 kolom normal / 16 kolom
  // double), lalu dicetak rata kiri. Selain itu perilaku sama persis.
  static List<int> _gtext(
    Generator g,
    String text, {
    PosStyles styles = const PosStyles(),
    int linesAfter = 0,
  }) {
    if (softCenter && styles.align == PosAlign.center) {
      final int cols =
          styles.width == PosTextSize.size2 ? _doubleCols : _normalCols;
      final int pad = (cols - text.length) ~/ 2;
      if (pad > 0) text = ' ' * pad + text;
      styles = styles.copyWith(align: PosAlign.left);
    }
    return g.text(text, styles: styles, linesAfter: linesAfter);
  }

  // ── Logo dengan rata tengah manual ───────────────────────────
  //
  // Mode manual: logo ditaruh di tengah kanvas putih selebar kertas
  // (kolom normal x 12 dot), lalu dicetak rata kiri. Mode normal:
  // perilaku lama (rata tengah printer).
  static List<int> _gimage(Generator g, img.Image image) {
    if (softCenter) {
      final int canvasW = _normalCols * 12; // font A = 12 dot per karakter
      if (image.width < canvasW) {
        final canvas = img.Image(width: canvasW, height: image.height);
        img.fill(canvas, color: img.ColorRgb8(255, 255, 255));
        img.compositeImage(
          canvas,
          image,
          dstX: (canvasW - image.width) ~/ 2,
          dstY: 0,
        );
        return g.image(canvas, align: PosAlign.left);
      }
      return g.image(image, align: PosAlign.left);
    }
    return g.image(image, align: PosAlign.center);
  }

  // Karakter per baris untuk font normal (1x).
  static int get _normalCols => normalColsOverride ?? paper.normalCols;

  // Karakter per baris untuk font double width (2x).
  static int get _doubleCols => _normalCols ~/ 2;

  // Lebar logo, mengikuti jumlah kolom, kelipatan 8 (syarat raster ESC/POS).
  static int get _logoWidth =>
      ((paper.logoWidth * _normalCols ~/ paper.normalCols) ~/ 8) * 8;

  // ── Ambil logo untuk print ───────────────────────────────────
  //
  // Flow:
  //   1. Cek file lokal di app documents dir → pakai langsung jika ada
  //   2. Jika tidak ada → download dari [logoUrl] → simpan lokal → pakai
  //   3. Jika gagal semua → return null (cetak tanpa logo, graceful)
  //
  // File yang di-cache adalah file ASLI, resize dilakukan saat print
  // sesuai ukuran kertas aktif, jadi ganti 58mm <-> 80mm tidak perlu
  // clear cache.
  //
  // [logoFileName] — nama file saja, contoh: "logo_abc.png"
  // [logoUrl]      — full URL untuk download fallback
  static Future<img.Image?> _getLogoImage({
    required String logoFileName,
    required String logoUrl,
  }) async {
    try {
      // F3-4: Sanitasi nama file (cegah path traversal) & validasi whitelist host URL
      final safeName = UrlSecurity.sanitizeSafeFileName(logoFileName);
      if (safeName == null) return null;

      final dir = await getApplicationDocumentsDirectory();
      final localPath = '${dir.path}/logos/$safeName';
      final localFile = File(localPath);

      Uint8List imageBytes;

      if (await localFile.exists()) {
        // ── Pakai file lokal (cache) ──────────────────────────
        imageBytes = await localFile.readAsBytes();
      } else {
        // ── Download dari server (wajib lolos whitelist host HTTPS) ──
        final safeUri = UrlSecurity.validateMediaUri(logoUrl);
        if (safeUri == null) return null;

        final response = await http
            .get(safeUri)
            .timeout(const Duration(seconds: 8));
        if (response.statusCode != 200 ||
            response.bodyBytes.isEmpty ||
            response.bodyBytes.length > UrlSecurity.maxLogoDownloadBytes) {
          return null;
        }

        imageBytes = response.bodyBytes;

        // Simpan ke lokal untuk dipakai berikutnya
        await localFile.parent.create(recursive: true);
        await localFile.writeAsBytes(imageBytes);
      }

      // ── Decode & proses untuk thermal ────────────────────────
      // Resize sesuai lebar kertas (proporsional), lalu grayscale
      // agar hasil cetak bersih.
      final decoded = img.decodeImage(imageBytes);
      if (decoded == null) return null;

      final resized = img.copyResize(decoded, width: _logoWidth);
      final grayscaled = img.grayscale(resized);
      return grayscaled;
    } catch (_) {
      // Network error, decode error, dsb → skip logo
      return null;
    }
  }

  // ── Hapus semua cache logo lokal ─────────────────────────────
  //
  // Panggil ini saat logo toko diupdate di server,
  // supaya print berikutnya otomatis re-download yang baru.
  static Future<void> clearLogoCache() async {
    try {
      final dir = await getApplicationDocumentsDirectory();
      final logosDir = Directory('${dir.path}/logos');
      if (await logosDir.exists()) {
        await logosDir.delete(recursive: true);
      }
    } catch (_) {}
  }

  // ── Scan device bluetooth yang tersedia ─────────────────────
  static Future<List<BluetoothInfo>> scanDevices() async {
    final granted = await ensureBluetoothPermissions(requestIfNeeded: true);
    if (!granted) return [];

    final connected = await isConnected();
    if (connected) {
      await disconnect();
    }
    List<BluetoothInfo> devices = await PrintBluetoothThermal.pairedBluetooths;
    return devices;
  }

  // ── Connect ke printer ───────────────────────────────────────
  static Future<bool> connect(String macAddress) async {
    final cleanMac = macAddress.trim();
    if (!isValidMacAddress(cleanMac)) return false;

    final granted = await ensureBluetoothPermissions(requestIfNeeded: true);
    if (!granted) return false;

    final override = debugConnectOverride;
    final bool result = override != null
        ? await override(cleanMac)
        : await PrintBluetoothThermal.connect(macPrinterAddress: cleanMac);
    if (result) {
      _activeConnectedMac = cleanMac.toUpperCase();
    }
    return result;
  }

  // ── Disconnect ───────────────────────────────────────────────
  static Future<void> disconnect() async {
    _activeConnectedMac = null;
    final override = debugDisconnectOverride;
    if (override != null) {
      await override();
      return;
    }
    final granted = await ensureBluetoothPermissions(requestIfNeeded: false);
    if (!granted) return;
    await PrintBluetoothThermal.disconnect;
  }

  // ── Cek status koneksi ───────────────────────────────────────
  static Future<bool> isConnected() async {
    final override = debugIsConnectedOverride;
    if (override != null) return override();

    // F3-5: Jangan panggil PrintBluetoothThermal.connectionStatus di Android 12+
    // bila BLUETOOTH_CONNECT belum diberikan (plugin native akan menggantung).
    final granted = await ensureBluetoothPermissions(requestIfNeeded: false);
    if (!granted) return false;

    final connected = await PrintBluetoothThermal.connectionStatus;
    if (!connected) {
      _activeConnectedMac = null;
    }
    return connected;
  }

  // ── Print tes lebar kertas ───────────────────────────────────
  //
  // Cetak penggaris karakter + garis tepi kiri/kanan untuk mengecek
  // apakah ukuran kertas / jumlah kolom sudah pas di printer user.
  //   • Tepi kiri terpotong  → kertas lebih sempit dari setting
  //   • Tepi kanan terpotong → turunkan [normalColsOverride] (mis. 42)
  static Future<bool> printWidthTest() async {
    await loadSettings();
    final profile = await CapabilityProfile.load();
    final generator = Generator(paper.paperSize, profile);
    List<int> bytes = [];

    bytes += generator.reset();    bytes += _gtext(generator, 
      'TES LEBAR ${paper.label.toUpperCase()}',
      styles: const PosStyles(align: PosAlign.center, bold: true),
    );
    bytes += _gtext(generator, 'Kolom normal : $_normalCols');
    bytes += _gtext(generator, 'Kolom double : $_doubleCols');
    bytes += _gtext(generator, 'Rata tengah  : ${softCenter ? 'manual' : 'printer'}');
    bytes += _gtext(generator, 
      '[ TENGAH ]',
      styles: const PosStyles(align: PosAlign.center, bold: true),
    );
    bytes += generator.hr();

    final cols = _normalCols;
    bytes += _gtext(generator, '|${'-' * (cols - 2)}|');
    final digits = List.generate(cols, (i) => '${(i + 1) % 10}').join();
    bytes += _gtext(generator, digits);
    bytes += _gtext(generator, '|${'-' * (cols - 2)}|');
    bytes += generator.hr();

    final dcols = _doubleCols;
    bytes += _gtext(generator, 
      '[${'=' * (dcols - 2)}]',
      styles: const PosStyles(
        height: PosTextSize.size2,
        width: PosTextSize.size2,
      ),
    );

    bytes += generator.feed(1);
    bytes += generator.cut();

    return await _writeBytes(bytes);
  }

  // ── Print invoice (customer copy) ───────────────────────────
  //
  // [items] — setiap Map boleh mengandung field berikut:
  //   'nama'            String   — nama produk (wajib)
  //   'qty'             num      — kuantitas (wajib)
  //   'hpj'             num      — harga per unit (wajib)
  //   'subtotal'        num      — qty × hpj (wajib)
  //   'diskon_persen'   num?     — diskon persen (opsional)
  //   'diskon_nominal'  num?     — diskon nominal (opsional)
  //   'packages_notes'  String?  — JSON isian/addon gabungan (opsional)
  //   'isian'           List?    — list string nama isian (opsional, fallback)
  //   'addon'           List?    — list map/string addon (opsional, fallback)
  //
  // [salesTipe] — dari dim_salestipe.nama (JOIN tr_invoice → dim_salestipe
  //   via dim_salestipe_id). Contoh: "POS - OFFLINE", "ONLINE", "DINE IN".
  //   Ditampilkan di tengah dengan bold setelah info transaksi.
  static Future<bool> printInvoice({
    required String storeName,
    required String storeAddress,
    required String invoiceNumber,
    required String tanggal,
    required String kasir,
    required String memberNama,
    required List<Map<String, dynamic>> items,
    required double gross,
    required double diskon,
    required double total,
    required double dpp,
    required double pajak,
    required String caraBayar,
    required double nominalBayar,
    required double kembalian,
    // ── Field opsional ──────────────────────────────────────────
    int copyCount = 0, // 0 = first print, >=1 = reprint
    double storeTax = 0, // dari dim_divisi.tax — jika > 0 tampilkan DPP & pajak
    double ongkir = 0, // ongkos kirim — baris Ongkir hanya dicetak jika > 0
    String? voucherKode,
    String? npwp,
    String? invoiceNote, // dari dim_divisi.invoice_note
    String? salesTipe, // dari dim_salestipe.nama — channel penjualan
    String?
        keterangan, // catatan keseluruhan transaksi (dari tr_invoice.keterangan)
    String? logoFileName, // nama file logo saja, contoh: "logo_abc.png"
    String? logoUrl, // full URL untuk download fallback
    String? jamTransaksi, // jam transaksi dari created_date (HH:mm)
    // ── Field opsional Loyalty Point (Customer Copy Only) ───────
    bool showLoyalty = false,
    int pointRedeemed = 0,
    double pointDiscount = 0,
    int pointEarned = 0,
    int activePoints = 0,
    String? loyaltyStatusNote,
  }) async {
    await loadSettings();
    final profile = await CapabilityProfile.load();
    final generator = Generator(paper.paperSize, profile);
    List<int> bytes = [];

    // ── Sanitasi semua teks bebas sebelum diproses ke printer ───
    // Mencegah "Contains invalid characters" akibat smart-quote,
    // emoji, atau karakter non-ASCII lain dari input manual kasir.
    storeName = _sanitizeForPrint(storeName);
    storeAddress = _sanitizeForPrint(storeAddress);
    memberNama = _sanitizeForPrint(memberNama);
    if (npwp != null) npwp = _sanitizeForPrint(npwp);
    if (keterangan != null) keterangan = _sanitizeForPrint(keterangan);
    if (salesTipe != null) salesTipe = _sanitizeForPrint(salesTipe);
    if (voucherKode != null) voucherKode = _sanitizeForPrint(voucherKode);
    if (invoiceNote != null) invoiceNote = _sanitizeForPrint(invoiceNote);

    // ── RESET printer — pastikan mulai dari state bersih ────────
    bytes += generator.reset();
    // ── LOGO — sebelum nama toko ─────────────────────────────────
    // Cek lokal dulu, download jika belum ada, skip jika gagal
    if (logoFileName != null &&
        logoFileName.isNotEmpty &&
        logoUrl != null &&
        logoUrl.isNotEmpty) {
      final logoImage = await _getLogoImage(
        logoFileName: logoFileName,
        logoUrl: logoUrl,
      );
      if (logoImage != null) {
        bytes += _gimage(generator, logoImage);
        bytes += generator.feed(1);
      }
    }

    // ── HEADER — store name dengan word-wrap ─────────────────────
    // Double-size = setengah dari kolom normal (58mm: 16, 80mm: 24).
    // _wrapWords memastikan pecah di awal kata, bukan di tengah kata.
    final int headerLineWidth = _doubleCols;
    final storeNameLines = _wrapWords(storeName, headerLineWidth);
    for (final line in storeNameLines) {
      bytes += _gtext(generator, 
        line,
        styles: const PosStyles(
          align: PosAlign.center,
          height: PosTextSize.size2,
          width: PosTextSize.size2,
          bold: true,
        ),
      );
    }

    if (storeAddress.isNotEmpty) {
      for (final line in _wrapWords(storeAddress, _normalCols)) {
        bytes += _gtext(generator, 
          line,
          styles: const PosStyles(align: PosAlign.center),
        );
      }
    }

    // NPWP
    final npwpText =
        (npwp != null && npwp.isNotEmpty) ? npwp : '0 00.000.000.0-000.000';
    bytes += _gtext(generator, 
      'NPWP: $npwpText',
      styles: const PosStyles(align: PosAlign.center),
    );

    bytes += generator.hr();

    // ── FIX #4: RIBBON COPY — hanya muncul saat reprint ─────────
    if (copyCount >= 1) {
      bytes += _gtext(generator, 
        '*** COPY $copyCount ***',
        styles: const PosStyles(
          align: PosAlign.center,
          bold: true,
          height: PosTextSize.size2,
          width: PosTextSize.size2,
        ),
      );
      bytes += generator.hr();
    }

    // ── INFO TRANSAKSI ───────────────────────────────────────────
    bytes += _gtext(generator, 'No : $invoiceNumber');
    bytes += _gtext(generator, 'Tgl: $tanggal');
    if (jamTransaksi != null && jamTransaksi.isNotEmpty) {
      bytes += _gtext(generator, 'Jam: $jamTransaksi');
    }
    bytes += _gtext(generator, 'Kas: $kasir');
    if (memberNama.isNotEmpty) {
      bytes += _gtext(generator, 'Mbr: $memberNama');
    }
    if (keterangan != null && keterangan.isNotEmpty) {
      bytes += _gtext(generator, 'Ket: $keterangan');
    }

    // ── FIX #3: Sales tipe / channel penjualan ───────────────────
    // Nilai dari: tr_invoice JOIN dim_salestipe ON dim_salestipe_id
    // Pass via parameter salesTipe. Contoh: "POS - OFFLINE"
    if (salesTipe != null && salesTipe.isNotEmpty) {
      bytes += generator.hr();
      bytes += _gtext(generator, 
        salesTipe.toUpperCase(),
        styles: const PosStyles(
          align: PosAlign.center,
          bold: true,
        ),
      );
    }

    bytes += generator.hr();

    // ── FIX #2: ITEM LIST dengan isian & addon ───────────────────
    for (var item in items) {
      // Nama produk
      final namaProduk = _sanitizeForPrint(item['nama'] as String);
      bytes += _gtext(generator, 
        namaProduk,
        styles: const PosStyles(bold: true),
      );

      // Baris qty × harga = subtotal
      final qty = item['qty'];
      final hpj = _formatNumber(item['hpj']);
      final subtotal = _formatNumber(item['subtotal']);
      bytes += _gtext(generator, '  $qty x $hpj = $subtotal');

      // Diskon (jika ada)
      if ((item['diskon_persen'] ?? 0) > 0) {
        bytes += _gtext(generator, '  Diskon: ${item['diskon_persen']}%');
      } else if ((item['diskon_nominal'] ?? 0) > 0) {
        bytes += generator
            .text('  Diskon: ${_formatNumber(item['diskon_nominal'])}');
      }

      // ── Sub-item: isian & addon ──────────────────────────────
      // Prioritas 1: packages_notes (JSON string gabungan)
      // Prioritas 2: field 'isian' dan 'addon' langsung di map item
      final packagesNotesRaw = item['packages_notes'] as String? ?? '';
      if (packagesNotesRaw.isNotEmpty) {
        final packageLines = _buildPackageLines(packagesNotesRaw);
        for (final line in packageLines) {
          bytes += _gtext(generator, line);
        }
      } else {
        // Fallback: baca field isian/addon langsung dari item map
        final packageLines = _buildPackageLinesFromMap(item);
        for (final line in packageLines) {
          bytes += _gtext(generator, line);
        }
      }

      // Keterangan per item (jika ada)
      final itemKet = _sanitizeForPrint(item['keterangan'] as String? ?? '');
      if (itemKet.isNotEmpty) {
        bytes += _gtext(generator, '  >> Note : $itemKet');
      }
    }

    bytes += generator.hr();

    // ── SUMMARY ──────────────────────────────────────────────────
    bytes += generator.row([
      PosColumn(text: 'Gross', width: 6),
      PosColumn(
        text: _formatNumber(gross),
        width: 6,
        styles: const PosStyles(align: PosAlign.right),
      ),
    ]);

    final double diskonItem =
        (diskon - pointDiscount) > 0 ? (diskon - pointDiscount) : 0;

    if (diskonItem > 0) {
      bytes += generator.row([
        PosColumn(text: 'Diskon', width: 6),
        PosColumn(
          text: _formatNumber(diskonItem),
          width: 6,
          styles: const PosStyles(align: PosAlign.right),
        ),
      ]);
    }

    if (pointDiscount > 0) {
      bytes += generator.row([
        PosColumn(
          text: 'Redeem (-${_formatNumber(pointRedeemed)}pt)',
          width: 7,
        ),
        PosColumn(
          text: '-${_formatNumber(pointDiscount)}',
          width: 5,
          styles: const PosStyles(align: PosAlign.right),
        ),
      ]);
    }

    if (voucherKode != null && voucherKode.isNotEmpty) {
      bytes += generator.row([
        PosColumn(text: 'Voucher', width: 6),
        PosColumn(
          text: voucherKode,
          width: 6,
          styles: const PosStyles(align: PosAlign.right),
        ),
      ]);
    }

    // Ongkir — dinamis: hanya tampil bila ada nilainya (> 0).
    // `total` yang diterima sudah termasuk ongkir; DPP/pajak tanpa ongkir.
    if (ongkir > 0) {
      bytes += generator.row([
        PosColumn(text: 'Ongkir', width: 6),
        PosColumn(
          text: _formatNumber(ongkir),
          width: 6,
          styles: const PosStyles(align: PosAlign.right),
        ),
      ]);
    }

    bytes += generator.hr();

    // TOTAL — double size
    bytes += generator.row([
      PosColumn(
        text: 'TOTAL',
        width: 6,
        styles: const PosStyles(
          bold: true,
          height: PosTextSize.size2,
          width: PosTextSize.size2,
        ),
      ),
      PosColumn(
        text: _formatNumber(total),
        width: 6,
        styles: const PosStyles(
          align: PosAlign.right,
          bold: true,
          height: PosTextSize.size2,
          width: PosTextSize.size2,
        ),
      ),
    ]);

    bytes += generator.hr();

    // ── Bayar ────────────────────────────────────────────────────
    bytes += _gtext(generator, 'Bayar :');
    bytes += generator.row([
      PosColumn(text: caraBayar, width: 6),
      PosColumn(
        text: _formatNumber(nominalBayar),
        width: 6,
        styles: const PosStyles(align: PosAlign.right),
      ),
    ]);

    // ── Kembali — hanya untuk pembayaran tunai (F3-2: tolak Non Tunai/Cashless) ──
    final isCash = PaymentParsing.isCashPaymentName(caraBayar);

    if (isCash) {
      bytes += generator.row([
        PosColumn(
          text: 'Kembali',
          width: 6,
          styles: const PosStyles(bold: true),
        ),
        PosColumn(
          text: _formatNumber(kembalian),
          width: 6,
          styles: const PosStyles(align: PosAlign.right, bold: true),
        ),
      ]);
    }

    bytes += generator.hr();

    // ── DPP & PAJAK — hanya tampil jika storeTax > 0 dan pajak > 0 ──
    if (storeTax > 0 && pajak > 0) {
      bytes += generator.row([
        PosColumn(text: 'DPP', width: 6),
        PosColumn(
          text: _formatNumber(dpp),
          width: 6,
          styles: const PosStyles(align: PosAlign.right),
        ),
      ]);
      bytes += generator.row([
        PosColumn(text: 'Pajak', width: 6),
        PosColumn(
          text: _formatNumber(pajak),
          width: 6,
          styles: const PosStyles(align: PosAlign.right),
        ),
      ]);
      bytes += generator.hr();
    }

    // ── LOYALTY POINT (Customer Copy Only) ───────────────────────
    if (showLoyalty) {
      bytes += _gtext(
        generator,
        'LOYALTY POINT',
        styles: const PosStyles(bold: true),
      );
      if (pointRedeemed > 0) {
        bytes += generator.row([
          PosColumn(text: 'Point Dipakai', width: 6),
          PosColumn(
            text: '-${_formatNumber(pointRedeemed)} Poin',
            width: 6,
            styles: const PosStyles(align: PosAlign.right),
          ),
        ]);
      }
      bytes += generator.row([
        PosColumn(text: 'Point Didapat', width: 6),
        PosColumn(
          text: '+${_formatNumber(pointEarned)} Poin',
          width: 6,
          styles: const PosStyles(align: PosAlign.right),
        ),
      ]);
      bytes += generator.row([
        PosColumn(text: 'Sisa Saldo', width: 6),
        PosColumn(
          text: '${_formatNumber(activePoints)} Poin',
          width: 6,
          styles: const PosStyles(align: PosAlign.right, bold: true),
        ),
      ]);
      if (loyaltyStatusNote != null && loyaltyStatusNote.trim().isNotEmpty) {
        final cleanNote = _sanitizeForPrint(loyaltyStatusNote.trim());
        for (final line in _wrapWords(cleanNote, _normalCols)) {
          bytes += _gtext(generator, line);
        }
      }
      bytes += generator.hr();
    }

    // ── FOOTER — dari dim_divisi.invoice_note ────────────────────
    final noteText = (invoiceNote != null && invoiceNote.isNotEmpty)
        ? _sanitizeForPrint(
            invoiceNote.replaceAll(RegExp(r'<[^>]*>'), '').trim())
        : 'Terima kasih atas kunjungan Anda';
    for (final line in _wrapWords(noteText, _normalCols)) {
      bytes += _gtext(generator, 
        line,
        styles: const PosStyles(align: PosAlign.center),
      );
    }

    bytes += generator.feed(1);
    bytes += generator.cut();

    return await _writeBytes(bytes);
  }

  // ── Print kitchen order ──────────────────────────────────────
  //
  // Struk untuk dapur: tidak ada harga per item, hanya list item
  // beserta qty + catatan isian/addon. Di bawah hanya tampil
  // TOTAL akhir (tanpa breakdown gross/diskon/dll).
  //
  // Parameter [tableInfo] opsional — bisa diisi "Meja 3", "Takeaway",
  // nama customer, dll. sesuai kebutuhan bisnis.
  //
  static Future<bool> printKitchen({
    required String storeName,
    required String invoiceNumber,
    required String tanggal,
    required String kasir,
    required List<Map<String, dynamic>> items,
    double total =
        0, // tidak dipakai di struk, disimpan untuk kompatibilitas caller
    int copyCount = 0, // 0 = first print, >=1 = reprint
    String memberNama = '', // nama member — tampil di bawah kasir
    String? tableInfo, // meja / nama customer / takeaway
    String? salesTipe, // channel penjualan (dine-in, takeaway, dll)
    String? orderNote, // catatan order keseluruhan
    String? keterangan, // catatan transaksi (dari tr_invoice.keterangan)
    String? jamTransaksi, // jam transaksi dari created_date (HH:mm)
  }) async {
    await loadSettings();
    final profile = await CapabilityProfile.load();
    final generator = Generator(paper.paperSize, profile);
    List<int> bytes = [];

    // ── Sanitasi semua teks bebas sebelum diproses ke printer ───
    storeName = _sanitizeForPrint(storeName);
    memberNama = _sanitizeForPrint(memberNama);
    if (tableInfo != null) tableInfo = _sanitizeForPrint(tableInfo);
    if (salesTipe != null) salesTipe = _sanitizeForPrint(salesTipe);
    if (orderNote != null) orderNote = _sanitizeForPrint(orderNote);
    if (keterangan != null) keterangan = _sanitizeForPrint(keterangan);

    // ── RESET printer — pastikan mulai dari state bersih ────────
    bytes += generator.reset();
    // ── HEADER KITCHEN ───────────────────────────────────────────
    bytes += _gtext(generator, 
      '*** KITCHEN ORDER ***',
      styles: const PosStyles(
        align: PosAlign.center,
        bold: true,
      ),
    );

    // Store name dengan word-wrap (normal size, tidak double di kitchen)
    final int kitchenHeaderWidth = _normalCols;
    final storeNameLines = _wrapWords(storeName, kitchenHeaderWidth);
    for (final line in storeNameLines) {
      bytes += _gtext(generator, 
        line,
        styles: const PosStyles(align: PosAlign.center, bold: true),
      );
    }

    bytes += generator.hr();

    // ── RIBBON COPY KITCHEN — hanya saat reprint ─────────────────
    if (copyCount >= 1) {
      bytes += _gtext(generator, 
        '*** COPY $copyCount ***',
        styles: const PosStyles(
          align: PosAlign.center,
          bold: true,
          height: PosTextSize.size2,
          width: PosTextSize.size2,
        ),
      );
      bytes += generator.hr();
    }

    // ── INFO ORDER ───────────────────────────────────────────────
    bytes += _gtext(generator, 'No : $invoiceNumber');
    bytes += _gtext(generator, 'Tgl: $tanggal');
    if (jamTransaksi != null && jamTransaksi.isNotEmpty) {
      bytes += _gtext(generator, 'Jam: $jamTransaksi');
    }
    bytes += _gtext(generator, 'Kas: $kasir');
    if (memberNama.isNotEmpty) {
      bytes += _gtext(generator, 'Mbr: $memberNama');
    }
    if (keterangan != null && keterangan.isNotEmpty) {
      bytes += _gtext(generator, 'Ket: $keterangan');
    }

    if (tableInfo != null && tableInfo.isNotEmpty) {
      bytes += _gtext(generator, 
        'Meja: $tableInfo',
        styles: const PosStyles(bold: true),
      );
    }

    // ── Channel / tipe order ─────────────────────────────────────
    if (salesTipe != null && salesTipe.isNotEmpty) {
      bytes += generator.hr();
      bytes += _gtext(generator, 
        salesTipe.toUpperCase(),
        styles: const PosStyles(
          align: PosAlign.center,
          bold: true,
          height: PosTextSize.size2,
          width: PosTextSize.size2,
        ),
      );
    }

    bytes += generator.hr();

    // ── ITEM LIST (tanpa harga) ──────────────────────────────────
    //
    // Lebar karakter normal size mengikuti kertas (58mm: 32, 80mm: 48).
    // Format: baris pertama  "1 x Nama Awal"
    //         baris lanjutan "    Nama Lanjutan"
    final int kitchenLineWidth = _normalCols;
    for (int idx = 0; idx < items.length; idx++) {
      final item = items[idx];
      final qty = item['qty'];
      final nama = _sanitizeForPrint(item['nama'] as String);

      // Prefix baris pertama: "1 x " — lanjutan: spasi sejumlah prefix
      final prefix = '$qty x ';
      final prefixBlank = ' ' * prefix.length;
      final namaLines = _wrapWords(nama, kitchenLineWidth - prefix.length);

      for (int i = 0; i < namaLines.length; i++) {
        final lineText = (i == 0 ? prefix : prefixBlank) + namaLines[i];
        bytes += _gtext(generator, 
          lineText,
          styles: const PosStyles(
            bold: true,
            height: PosTextSize.size2,
            width: PosTextSize.size1,
          ),
        );
      }

      // ── Sub-item package (isian & addon) — tanpa harga addon ──
      final packagesNotesRaw = item['packages_notes'] as String? ?? '';
      if (packagesNotesRaw.isNotEmpty) {
        final packageLines =
            _buildPackageLines(packagesNotesRaw, showAddonPrice: false);
        for (final line in packageLines) {
          bytes += _gtext(generator, line);
        }
      } else {
        final packageLines =
            _buildPackageLinesFromMap(item, showAddonPrice: false);
        for (final line in packageLines) {
          bytes += _gtext(generator, line);
        }
      }

      // Catatan item (jika ada kolom 'note' per item)
      final itemNote = _sanitizeForPrint(item['note'] as String? ?? '');
      if (itemNote.isNotEmpty) {
        bytes += _gtext(generator, '  >> Note: $itemNote');
      }

      // Keterangan per item (dari kolom keterangan temp_invoice / tr_invoicedetil)
      final itemKet = _sanitizeForPrint(item['keterangan'] as String? ?? '');
      if (itemKet.isNotEmpty) {
        bytes += _gtext(generator, '  >> Note: $itemKet');
      }

      // ── Pemisah antar item (garis hr + jarak baris kosong) ──
      if (idx < items.length - 1) {
        bytes += generator.hr();
      }
    }

    bytes += generator.hr();

    // ── Catatan order keseluruhan ────────────────────────────────
    if (orderNote != null && orderNote.isNotEmpty) {
      bytes += _gtext(generator, 
        'Catatan: $orderNote',
        styles: const PosStyles(bold: true),
      );
      bytes += generator.hr();
    }

    bytes += generator.feed(1);
    bytes += generator.cut();

    return await _writeBytes(bytes);
  }

  // ── Helper: print customer + kitchen sekaligus (1 printer) ──
  //
  // Panggil method ini setelah payment sukses untuk FnB.
  // Jika bisnis punya 2 printer, panggil printInvoice dan
  // printKitchen secara terpisah dengan connect ke MAC masing-masing.
  static Future<({bool customer, bool kitchen})> printBoth({
    // — shared params —
    required String storeName,
    required String storeAddress,
    required String invoiceNumber,
    required String tanggal,
    required String kasir,
    required List<Map<String, dynamic>> items,
    required double total,
    // — customer-only params —
    required String memberNama,
    required double gross,
    required double diskon,
    required double dpp,
    required double pajak,
    required String caraBayar,
    required double nominalBayar,
    required double kembalian,
    double storeTax = 0,
    double ongkir = 0, // hanya dipakai customer copy
    String? voucherKode,
    String? npwp,
    String? invoiceNote,
    // — kitchen-only params —
    String? tableInfo,
    String? orderNote,
    // — shared optional —
    String? salesTipe,
    String? keterangan, // catatan transaksi — diteruskan ke customer & kitchen
    String? logoFileName, // nama file logo — hanya untuk customer copy
    String? logoUrl, // full URL fallback download logo
    String? jamTransaksi, // jam transaksi — diteruskan ke customer & kitchen
    // — customer-only loyalty params (TIDAK diteruskan ke kitchen) —
    bool showLoyalty = false,
    int pointRedeemed = 0,
    double pointDiscount = 0,
    int pointEarned = 0,
    int activePoints = 0,
    String? loyaltyStatusNote,
  }) async {
    final customerOk = await printInvoice(
      storeName: storeName,
      storeAddress: storeAddress,
      invoiceNumber: invoiceNumber,
      tanggal: tanggal,
      kasir: kasir,
      memberNama: memberNama,
      items: items,
      gross: gross,
      diskon: diskon,
      total: total,
      dpp: dpp,
      pajak: pajak,
      caraBayar: caraBayar,
      nominalBayar: nominalBayar,
      kembalian: kembalian,
      storeTax: storeTax,
      ongkir: ongkir,
      voucherKode: voucherKode,
      npwp: npwp,
      invoiceNote: invoiceNote,
      salesTipe: salesTipe,
      keterangan: keterangan,
      logoFileName: logoFileName,
      logoUrl: logoUrl,
      jamTransaksi: jamTransaksi,
      copyCount: 0,
      showLoyalty: showLoyalty,
      pointRedeemed: pointRedeemed,
      pointDiscount: pointDiscount,
      pointEarned: pointEarned,
      activePoints: activePoints,
      loyaltyStatusNote: loyaltyStatusNote,
    );

    await Future.delayed(const Duration(milliseconds: 500));

    final kitchenOk = await printKitchen(
      storeName: storeName,
      invoiceNumber: invoiceNumber,
      tanggal: tanggal,
      kasir: kasir,
      memberNama: memberNama,
      items: items,
      total: total,
      tableInfo: tableInfo,
      salesTipe: salesTipe,
      orderNote: orderNote,
      keterangan: keterangan,
      jamTransaksi: jamTransaksi,
      copyCount: 0,
    );

    return (customer: customerOk, kitchen: kitchenOk);
  }

  // ── Print struk pending order (customer copy, lengkap dengan harga) ─
  //
  // Struk untuk customer saat order di-hold (pending payment).
  // Sekarang disamakan dengan printInvoice — item list, diskon,
  // isian/addon, dan summary Diskon/Voucher/TOTAL semuanya identik.
  // Perbedaan dengan printInvoice:
  //   • Header "*** PENDING ORDER ***" sebelum nama toko
  //   • Tidak ada section Bayar / Cara Bayar / Kembali — diganti satu
  //     baris keterangan "--- Belum Dibayar ---" (bold, center)
  //   • Tidak ada ribbon COPY (selalu first print)
  //   • Tidak ada DPP / Pajak
  //   • Gross & Diskon hanya tampil jika diskon > 0 — jika tidak ada
  //     diskon, langsung tampilkan TOTAL saja
  //
  // [items] — sama seperti printInvoice: 'nama', 'qty', 'hpj', 'subtotal',
  //           'diskon_persen'/'diskon_nominal', 'packages_notes'
  //           (atau fallback 'isian'/'addon'), 'keterangan'.
  // [gross] / [diskon] / [total] — sama seperti printInvoice.
  static Future<bool> printPendingOrder({
    required String storeName,
    required String storeAddress,
    required String invoiceNumber,
    required String tanggal,
    required String kasir,
    required String memberNama,
    required List<Map<String, dynamic>> items,
    required double gross,
    required double diskon,
    required double total,
    // ── Field opsional ────────────────────────────────────────────
    String? voucherKode,
    String? npwp,
    String? invoiceNote,
    String? salesTipe,
    String? keterangan,
    String? logoFileName,
    String? logoUrl,
    String? jamTransaksi, // jam transaksi dari created_date (HH:mm)
  }) async {
    await loadSettings();
    final profile = await CapabilityProfile.load();
    final generator = Generator(paper.paperSize, profile);
    List<int> bytes = [];

    // ── Sanitasi semua teks bebas sebelum diproses ke printer ───
    storeName = _sanitizeForPrint(storeName);
    storeAddress = _sanitizeForPrint(storeAddress);
    memberNama = _sanitizeForPrint(memberNama);
    if (npwp != null) npwp = _sanitizeForPrint(npwp);
    if (keterangan != null) keterangan = _sanitizeForPrint(keterangan);
    if (salesTipe != null) salesTipe = _sanitizeForPrint(salesTipe);
    if (voucherKode != null) voucherKode = _sanitizeForPrint(voucherKode);

    // ── RESET printer — pastikan mulai dari state bersih ────────
    bytes += generator.reset();
    // ── LOGO ─────────────────────────────────────────────────────
    if (logoFileName != null &&
        logoFileName.isNotEmpty &&
        logoUrl != null &&
        logoUrl.isNotEmpty) {
      final logoImage = await _getLogoImage(
        logoFileName: logoFileName,
        logoUrl: logoUrl,
      );
      if (logoImage != null) {
        bytes += _gimage(generator, logoImage);
        bytes += generator.feed(1);
      }
    }

    // ── HEADER PENDING ───────────────────────────────────────────
    bytes += _gtext(generator, 
      '*** PENDING ORDER ***',
      styles: const PosStyles(
        align: PosAlign.center,
        bold: true,
      ),
    );

    // Store name (double size, word-wrap)
    final int headerLineWidth = _doubleCols;
    final storeNameLines = _wrapWords(storeName, headerLineWidth);
    for (final line in storeNameLines) {
      bytes += _gtext(generator, 
        line,
        styles: const PosStyles(
          align: PosAlign.center,
          height: PosTextSize.size2,
          width: PosTextSize.size2,
          bold: true,
        ),
      );
    }

    if (storeAddress.isNotEmpty) {
      for (final line in _wrapWords(storeAddress, _normalCols)) {
        bytes += _gtext(generator, 
          line,
          styles: const PosStyles(align: PosAlign.center),
        );
      }
    }

    final npwpText =
        (npwp != null && npwp.isNotEmpty) ? npwp : '0 00.000.000.0-000.000';
    bytes += _gtext(generator, 
      'NPWP: $npwpText',
      styles: const PosStyles(align: PosAlign.center),
    );

    bytes += generator.hr();

    // ── INFO TRANSAKSI ───────────────────────────────────────────
    bytes += _gtext(generator, 'No : $invoiceNumber');
    bytes += _gtext(generator, 'Tgl: $tanggal');
    if (jamTransaksi != null && jamTransaksi.isNotEmpty) {
      bytes += _gtext(generator, 'Jam: $jamTransaksi');
    }
    bytes += _gtext(generator, 'Kas: $kasir');
    if (memberNama.isNotEmpty) {
      bytes += _gtext(generator, 'Mbr: $memberNama');
    }
    if (keterangan != null && keterangan.isNotEmpty) {
      bytes += _gtext(generator, 'Ket: $keterangan');
    }

    // ── Channel / tipe order ─────────────────────────────────────
    if (salesTipe != null && salesTipe.isNotEmpty) {
      bytes += generator.hr();
      bytes += _gtext(generator, 
        salesTipe.toUpperCase(),
        styles: const PosStyles(
          align: PosAlign.center,
          bold: true,
        ),
      );
    }

    bytes += generator.hr();

    // ── ITEM LIST dengan harga, diskon, isian & addon ────────────
    // (identik dengan printInvoice)
    for (var item in items) {
      // Nama produk
      final namaProduk = _sanitizeForPrint(item['nama'] as String);
      bytes += _gtext(generator, 
        namaProduk,
        styles: const PosStyles(bold: true),
      );

      // Baris qty × harga = subtotal
      final qty = item['qty'];
      final hpj = _formatNumber(item['hpj']);
      final subtotal = _formatNumber(item['subtotal']);
      bytes += _gtext(generator, '  $qty x $hpj = $subtotal');

      // Diskon (jika ada)
      if ((item['diskon_persen'] ?? 0) > 0) {
        bytes += _gtext(generator, '  Diskon: ${item['diskon_persen']}%');
      } else if ((item['diskon_nominal'] ?? 0) > 0) {
        bytes += generator
            .text('  Diskon: ${_formatNumber(item['diskon_nominal'])}');
      }

      // ── Sub-item: isian & addon ──────────────────────────────
      // Prioritas 1: packages_notes (JSON string gabungan)
      // Prioritas 2: field 'isian' dan 'addon' langsung di map item
      final packagesNotesRaw = item['packages_notes'] as String? ?? '';
      if (packagesNotesRaw.isNotEmpty) {
        final packageLines = _buildPackageLines(packagesNotesRaw);
        for (final line in packageLines) {
          bytes += _gtext(generator, line);
        }
      } else {
        final packageLines = _buildPackageLinesFromMap(item);
        for (final line in packageLines) {
          bytes += _gtext(generator, line);
        }
      }

      // Keterangan per item (jika ada)
      final itemKet = _sanitizeForPrint(item['keterangan'] as String? ?? '');
      if (itemKet.isNotEmpty) {
        bytes += _gtext(generator, '  >> Note : $itemKet');
      }
    }

    bytes += generator.hr();

    // ── SUMMARY — Gross & Diskon hanya tampil jika ada diskon ────
    if (diskon > 0) {
      bytes += generator.row([
        PosColumn(text: 'Gross', width: 6),
        PosColumn(
          text: _formatNumber(gross),
          width: 6,
          styles: const PosStyles(align: PosAlign.right),
        ),
      ]);

      bytes += generator.row([
        PosColumn(text: 'Diskon', width: 6),
        PosColumn(
          text: _formatNumber(diskon),
          width: 6,
          styles: const PosStyles(align: PosAlign.right),
        ),
      ]);
    }

    if (voucherKode != null && voucherKode.isNotEmpty) {
      bytes += generator.row([
        PosColumn(text: 'Voucher', width: 6),
        PosColumn(
          text: voucherKode,
          width: 6,
          styles: const PosStyles(align: PosAlign.right),
        ),
      ]);
    }

    bytes += generator.hr();

    // TOTAL — double size
    bytes += generator.row([
      PosColumn(
        text: 'TOTAL',
        width: 6,
        styles: const PosStyles(
          bold: true,
          height: PosTextSize.size2,
          width: PosTextSize.size2,
        ),
      ),
      PosColumn(
        text: _formatNumber(total),
        width: 6,
        styles: const PosStyles(
          align: PosAlign.right,
          bold: true,
          height: PosTextSize.size2,
          width: PosTextSize.size2,
        ),
      ),
    ]);

    bytes += generator.hr();

    // ── Keterangan belum dibayar — pengganti section Bayar/Kembali ──
    bytes += _gtext(generator, 
      '--- Belum Dibayar ---',
      styles: const PosStyles(
        align: PosAlign.center,
        bold: true,
      ),
    );

    bytes += generator.hr();

    // ── FOOTER — dari dim_divisi.invoice_note ────────────────────
    final noteText = (invoiceNote != null && invoiceNote.isNotEmpty)
        ? _sanitizeForPrint(
            invoiceNote.replaceAll(RegExp(r'<[^>]*>'), '').trim())
        : 'Terima kasih atas kunjungan Anda';
    for (final line in _wrapWords(noteText, _normalCols)) {
      bytes += _gtext(generator, 
        line,
        styles: const PosStyles(align: PosAlign.center),
      );
    }

    bytes += generator.feed(1);
    bytes += generator.cut();

    return await _writeBytes(bytes);
  }

  // ── Word-wrap: pecah teks per kata agar tidak terpotong ─────
  //
  // [maxWidth] = maks jumlah karakter per baris.
  // Pindah baris selalu di awal kata, bukan di tengah.
  // Kata yang lebih panjang dari [maxWidth] dipecah paksa.
  static List<String> _wrapWords(String text, int maxWidth) {
    if (maxWidth <= 0) return [text];
    final words = text.split(' ');
    final List<String> lines = [];
    String current = '';

    for (var word in words) {
      // Kata tunggal lebih panjang dari satu baris → pecah paksa
      while (word.length > maxWidth) {
        if (current.isNotEmpty) {
          lines.add(current);
          current = '';
        }
        lines.add(word.substring(0, maxWidth));
        word = word.substring(maxWidth);
      }

      if (current.isEmpty) {
        current = word;
      } else if ((current.length + 1 + word.length) <= maxWidth) {
        current += ' $word';
      } else {
        lines.add(current);
        current = word;
      }
    }
    if (current.isNotEmpty) lines.add(current);
    return lines.isEmpty ? [''] : lines;
  }

  // ── Parse packages_notes (JSON string) dan bangun baris struk ─
  //
  // Format baru (setelah fix PHP):
  //   {"isian":["Gurita","Crabstick"],"addon":[{"nama":"Bon Cabe","harga":1000}]}
  //
  // Format lama (data yang sudah ada sebelum fix):
  //   {"isian":["Gurita","Crabstick"],"addon":["Bon Cabe","Topping Terpisah"]}
  //
  // Kedua format ditangani.
  static List<String> _buildPackageLines(String notesJson,
      {bool showAddonPrice = true}) {
    if (notesJson.isEmpty) return [];
    try {
      final Map<String, dynamic> notes = jsonDecode(notesJson);
      return _extractIsianAddon(
        isianRaw: notes['isian'],
        addonRaw: notes['addon'],
        showAddonPrice: showAddonPrice,
      );
    } catch (_) {
      // JSON tidak valid — skip sub-item, tidak crash
      return [];
    }
  }

  // ── Fallback: baca isian/addon langsung dari item Map ────────
  //
  // Digunakan jika packages_notes tidak ada atau kosong.
  // Item map boleh mengandung:
  //   'isian'  → List<dynamic> berisi string nama isian
  //   'addon'  → List<dynamic> berisi string atau Map {nama, harga}
  static List<String> _buildPackageLinesFromMap(Map<String, dynamic> item,
      {bool showAddonPrice = true}) {
    final isianRaw = item['isian'];
    final addonRaw = item['addon'];
    if (isianRaw == null && addonRaw == null) return [];
    return _extractIsianAddon(
        isianRaw: isianRaw, addonRaw: addonRaw, showAddonPrice: showAddonPrice);
  }

  // ── Core extractor: dari raw isian/addon ke list baris teks ──
  //
  // [showAddonPrice] — true untuk customer copy (tampilkan +harga addon),
  //                    false untuk kitchen (addon tanpa harga)
  static List<String> _extractIsianAddon({
    dynamic isianRaw,
    dynamic addonRaw,
    bool showAddonPrice = true,
  }) {
    final List<String> lines = [];

    // Isian
    if (isianRaw is List && isianRaw.isNotEmpty) {
      lines.add('  Isian:');
      for (final item in isianRaw) {
        if (item is Map) {
          // Format baru: {"id": 4, "nama": "Keju"} → tampilkan nama saja
          final nama = _sanitizeForPrint(item['nama']?.toString() ?? '');
          if (nama.isNotEmpty) {
            lines.add('    * $nama');
          }
        } else {
          // Format lama: string biasa
          final nama = _sanitizeForPrint(item.toString());
          if (nama.isNotEmpty) {
            lines.add('    * $nama');
          }
        }
      }
    }

    // Addon
    if (addonRaw is List && addonRaw.isNotEmpty) {
      lines.add('  Add On:');
      for (final addon in addonRaw) {
        if (addon is Map) {
          // Format baru: {"nama": "Bon Cabe", "harga": 1000}
          final nama = _sanitizeForPrint(addon['nama']?.toString() ?? '');
          final harga = double.tryParse(addon['harga'].toString()) ?? 0;
          if (nama.isNotEmpty) {
            final hargaStr = (showAddonPrice && harga > 0)
                ? ' +${_formatNumber(harga)}'
                : '';
            lines.add('    * $nama$hargaStr');
          }
        } else {
          // Format lama: string biasa tanpa harga
          final nama = _sanitizeForPrint(addon.toString());
          if (nama.isNotEmpty) {
            lines.add('    * $nama');
          }
        }
      }
    }

    return lines;
  }

  // ── Sanitasi teks bebas sebelum dikirim ke printer ───────────
  //
  // Thermal printer (via esc_pos_utils_plus) encode teks pakai
  // code page terbatas (mis. CP437/CP1252). Karakter "smart"
  // typographic (smart quote, en/em dash, ellipsis) atau emoji
  // dari autocorrect keyboard TIDAK ada di code page itu, dan
  // pemanggilan text() akan throw:
  //   "Invalid argument (string): Contains invalid characters."
  //
  // Fungsi ini:
  //   1. Ganti karakter smart/typographic umum ke padanan ASCII-nya
  //   2. Buang sisa karakter apa pun di luar printable ASCII (0x20-0x7E)
  //      supaya print tidak pernah gagal karena karakter aneh.
  static String _sanitizeForPrint(String text) {
    if (text.isEmpty) return text;
    var t = text
        .replaceAll(RegExp(r'[\u2018\u2019\u201A\u201B]'), "'") // ‘ ’ ‚ ‛
        .replaceAll(RegExp(r'[\u201C\u201D\u201E\u201F]'), '"') // “ ” „ ‟
        .replaceAll(RegExp(r'[\u2013\u2014]'), '-') // – —
        .replaceAll('\u2026', '...'); // …
    // Buang semua karakter di luar printable ASCII (termasuk emoji, dsb)
    t = t.replaceAll(RegExp(r'[^\x20-\x7E]'), '');
    return t;
  }

  // ── Format angka dengan titik ribuan ────────────────────────
  static String _formatNumber(dynamic value) {
    if (value == null) return '0';
    final double val = double.tryParse(value.toString()) ?? 0;
    return val.toStringAsFixed(0).replaceAllMapped(
          RegExp(r'(\d{1,3})(?=(\d{3})+(?!\d))'),
          (m) => '${m[1]}.',
        );
  }
}
