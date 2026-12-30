import '../services/api_service.dart';

/// F3-4: Validator whitelist host & skema URL untuk seluruh tautan eksternal
/// dan konten media (logo toko, gambar produk, foto nota kas kecil) yang berasal
/// dari respons server.
///
/// Prinsip fail-closed:
/// - Hanya mengizinkan skema `https://` pada port standar (tanpa `userInfo`).
/// - Pencocokan host bersifat eksak (case-insensitive) — menolak lookalike
///   seperti `pos.aibipi.com.evil.com` atau subdomain tak terdaftar.
/// - Menolak path traversal (`..`, `%2e%2e`, backslash) pada path URL maupun
///   nama file lokal.
class UrlSecurity {
  UrlSecurity._();

  /// Batas ukuran unduhan file logo / gambar lokal (5 MB) untuk mencegah OOM.
  static const int maxLogoDownloadBytes = 5 * 1024 * 1024;

  /// Host resmi API/media yang diturunkan langsung dari [ApiService.baseUrl].
  static String get officialMediaHost {
    final uri = Uri.tryParse(ApiService.baseUrl);
    return (uri?.host ?? 'pos.aibipi.com').trim().toLowerCase();
  }

  /// Daftar host resmi yang diizinkan untuk konten media (logo, produk, foto nota).
  static Set<String> get allowedMediaHosts => {
        officialMediaHost,
        'pos.aibipi.com',
      };

  /// Daftar host resmi yang diizinkan untuk tautan WhatsApp / dukungan resmi.
  static const Set<String> allowedWhatsAppHosts = {
    'wa.me',
    'api.whatsapp.com',
  };

  /// Parse & validasi URI media dari server secara aman (tidak pernah throw).
  /// Mengembalikan `null` apabila skema bukan `https`, host tidak ada di
  /// whitelist, mengandung `userInfo`, port non-standar, atau path traversal.
  static Uri? validateMediaUri(
    String? rawUrl, {
    Set<String>? extraAllowedHosts,
  }) {
    final trimmed = (rawUrl ?? '').trim();
    if (_hasRawUnsafePath(trimmed)) return null;

    final uri = _parseStrictHttpsUri(trimmed);
    if (uri == null) return null;

    final allowed = <String>{
      ...allowedMediaHosts,
      if (extraAllowedHosts != null)
        ...extraAllowedHosts.map((h) => h.trim().toLowerCase()),
    };
    if (!allowed.contains(uri.host.toLowerCase())) {
      return null;
    }

    if (_hasUnsafePath(uri)) {
      return null;
    }

    return uri;
  }

  /// Mengembalikan string URL media yang telah divalidasi atau `null` bila ditolak.
  static String? sanitizeMediaUrl(
    String? rawUrl, {
    Set<String>? extraAllowedHosts,
  }) {
    final uri = validateMediaUri(rawUrl, extraAllowedHosts: extraAllowedHosts);
    return uri?.toString();
  }

  /// True bila [rawUrl] adalah URL media `https://` dari host resmi.
  static bool isAllowedMediaUrl(
    String? rawUrl, {
    Set<String>? extraAllowedHosts,
  }) {
    return validateMediaUri(rawUrl, extraAllowedHosts: extraAllowedHosts) !=
        null;
  }

  /// Parse & validasi URI WhatsApp eksternal (mis. tombol perpanjangan trial).
  /// Hanya mengizinkan `https://wa.me/...` dan `https://api.whatsapp.com/...`.
  static Uri? validateWhatsAppUri(String? rawUrl) {
    final trimmed = (rawUrl ?? '').trim();
    if (_hasRawUnsafePath(trimmed)) return null;

    final uri = _parseStrictHttpsUri(trimmed);
    if (uri == null) return null;

    final host = uri.host.toLowerCase();
    if (!allowedWhatsAppHosts.contains(host)) {
      return null;
    }

    if (_hasUnsafePath(uri)) {
      return null;
    }

    return uri;
  }

  /// Sanitasi nama file lokal (mis. `logoFileName` dari server) agar bebas dari
  /// path traversal (`../`, `/`, `\`, null byte, atau karakter kontrol).
  static String? sanitizeSafeFileName(String? rawName) {
    final raw = (rawName ?? '').trim();
    if (raw.isEmpty) return null;
    if (raw.contains('\u0000') ||
        raw.contains('/') ||
        raw.contains('\\') ||
        raw.contains('..')) {
      return null;
    }
    if (raw == '.' || raw == '..' || raw.length > 200) {
      return null;
    }
    // Tolak karakter kontrol ASCII
    if (RegExp(r'[\x00-\x1F\x7F]').hasMatch(raw)) {
      return null;
    }
    return raw;
  }

  static Uri? _parseStrictHttpsUri(String? rawUrl) {
    final trimmed = (rawUrl ?? '').trim();
    if (trimmed.isEmpty) return null;
    if (RegExp(r'[\x00-\x1F\x7F\r\n]').hasMatch(trimmed)) return null;

    try {
      final uri = Uri.tryParse(trimmed);
      if (uri == null) return null;
      if (uri.scheme.toLowerCase() != 'https') return null;
      if (uri.host.trim().isEmpty) return null;
      if (uri.userInfo.isNotEmpty) return null;
      if (uri.hasPort && uri.port != 443) return null;
      return uri;
    } catch (_) {
      return null;
    }
  }

  static bool _hasRawUnsafePath(String rawUrl) {
    if (rawUrl.isEmpty) return true;
    // Ambil hanya bagian path (sebelum '?' atau '#'), agar query text seperti
    // '?text=Halo...' pada tautan WhatsApp tidak keliru dianggap path traversal.
    var beforeQuery = rawUrl;
    final qIdx = beforeQuery.indexOf('?');
    if (qIdx >= 0) beforeQuery = beforeQuery.substring(0, qIdx);
    final hIdx = beforeQuery.indexOf('#');
    if (hIdx >= 0) beforeQuery = beforeQuery.substring(0, hIdx);

    final schemeIdx = beforeQuery.indexOf('://');
    final pathStart = schemeIdx >= 0
        ? beforeQuery.indexOf('/', schemeIdx + 3)
        : beforeQuery.indexOf('/');
    if (pathStart < 0) return false;

    final rawPath = beforeQuery.substring(pathStart).toLowerCase();
    if (rawPath.contains('..') ||
        rawPath.contains('%2e%2e') ||
        rawPath.contains('\\') ||
        rawPath.contains('%5c')) {
      return true;
    }
    return false;
  }

  static bool _hasUnsafePath(Uri uri) {
    final rawPath = uri.path;
    final lowerRaw = rawPath.toLowerCase();
    if (rawPath.contains('\\') ||
        lowerRaw.contains('%2e%2e') ||
        lowerRaw.contains('%5c')) {
      return true;
    }
    for (final seg in uri.pathSegments) {
      final trimmed = seg.trim();
      if (trimmed == '..' || trimmed == '.') {
        return true;
      }
    }
    return false;
  }
}
