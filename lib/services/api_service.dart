import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:shared_preferences/shared_preferences.dart';
import '../screens/login_screen.dart';
import 'session_service.dart';

class ApiService {
  /// Global navigator key untuk navigasi tanpa BuildContext (misal auto-logout saat token 401 expired).
  static final GlobalKey<NavigatorState> navigatorKey =
      GlobalKey<NavigatorState>();

  /// URL default (dipakai kalau user belum pernah setting custom URL).
  static const String defaultBaseUrl = 'https://pos.aibipi.com/api';

  static const String _prefsKey = 'custom_base_url';

  static String _baseUrl = defaultBaseUrl;
  static bool _initialized = false;

  /// URL API yang sedang aktif (default atau hasil custom setting user).
  static String get baseUrl => _baseUrl;

  /// True kalau user sudah pernah set custom URL (bukan default).
  static bool get isCustomBaseUrl => _baseUrl != defaultBaseUrl;

  /// WAJIB dipanggil sekali di awal (main.dart) sebelum widget lain
  /// memakai ApiService.baseUrl atau ApiService.getDio().
  /// Membaca custom URL yang tersimpan (kalau ada) dari local storage.
  static Future<void> init() async {
    if (_initialized) return;
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString(_prefsKey);
    if (saved != null && saved.trim().isNotEmpty) {
      _baseUrl = saved.trim();
    }
    _initialized = true;
  }

  /// Normalisasi calon URL server tanpa mengubah state aktif — dipakai
  /// untuk mengecek apakah URL benar-benar berubah sebelum `setBaseUrl`.
  static String normalizeBaseUrl(String? url) {
    if (url == null || url.trim().isEmpty) {
      return defaultBaseUrl;
    }
    var cleaned = url.trim();
    while (cleaned.endsWith('/')) {
      cleaned = cleaned.substring(0, cleaned.length - 1);
    }
    if (!cleaned.startsWith('http://') && !cleaned.startsWith('https://')) {
      cleaned = 'https://$cleaned';
    }
    return cleaned;
  }

  /// Simpan custom base URL. Kirim null / string kosong untuk reset
  /// kembali ke [defaultBaseUrl].
  ///
  /// Kalau URL yang aktif benar-benar berubah (pindah server), session
  /// lama otomatis di-clear (`SessionService.clearSession()`) karena
  /// token dari server sebelumnya tidak akan valid di server baru.
  /// `device_token` dan SQLite outbox lokal TIDAK ikut terhapus sehingga
  /// antrean sync tetap aman saat kembali ke server sebelumnya.
  static Future<void> setBaseUrl(String? url) async {
    final prefs = await SharedPreferences.getInstance();
    final oldUrl = _baseUrl;

    final newUrl = normalizeBaseUrl(url);
    if (url == null || url.trim().isEmpty) {
      await prefs.remove(_prefsKey);
    } else {
      await prefs.setString(_prefsKey, newUrl);
    }

    _baseUrl = newUrl;

    if (newUrl != oldUrl) {
      await SessionService.clearSession();
    }
  }

  /// Base URL untuk gambar produk.
  /// Otomatis derived dari [baseUrl] → strip '/api' → tambah path gambar.
  static String get productImageUrl {
    final origin = _baseUrl.endsWith('/api')
        ? _baseUrl.substring(0, _baseUrl.length - 4)
        : _baseUrl;
    return '$origin/dist/img/produk/';
  }

  /// Deteksi respons token expired/invalid baik dari HTTP 401 maupun
  /// body JSON PHP middleware (`error_code: 'TOKEN_EXPIRED'` / `'TOKEN_INVALID'`).
  static bool isTokenExpiredResponse(dynamic rawData, {int? statusCode}) {
    if (statusCode == 401) return true;
    Map<String, dynamic>? map;
    if (rawData is Map<String, dynamic>) {
      map = rawData;
    } else if (rawData is Map) {
      map = Map<String, dynamic>.from(rawData);
    } else if (rawData is String && rawData.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(rawData);
        if (decoded is Map<String, dynamic>) {
          map = decoded;
        } else if (decoded is Map) {
          map = Map<String, dynamic>.from(decoded);
        }
      } catch (_) {}
    }
    if (map == null || map['success'] == true) return false;
    final code = (map['error_code'] ?? '').toString().trim().toUpperCase();
    return code == 'TOKEN_EXPIRED' || code == 'TOKEN_INVALID';
  }

  /// Instance Dio terkonfigurasi dengan BaseOptions, Auth Interceptor,
  /// 401 Unauthorized Interceptor, dan Debug Logger.
  ///
  /// Set [suppressAutoLogout] = `true` untuk background worker (`SyncEngine`)
  /// agar token expired tidak memaksa logout / menendang kasir keluar layar POS
  /// dan tidak menyentuh SQLite lokal — worker cukup pause & tampilkan banner
  /// re-login halus.
  static Dio getDio({String? token, bool suppressAutoLogout = false}) {
    final headers = <String, dynamic>{
      'Accept': 'application/json',
    };
    if (token != null && token.isNotEmpty) {
      headers['Authorization'] = 'Bearer $token';
    }

    final options = BaseOptions(
      baseUrl: _baseUrl,
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 15),
      headers: headers,
    );

    final dio = Dio(options);

    // Auth & 401 Interceptors
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) async {
          // Jika token belum ada di header request, ambil otomatis dari SessionService
          if (!options.headers.containsKey('Authorization') ||
              options.headers['Authorization'] == null ||
              options.headers['Authorization'].toString().isEmpty) {
            final savedToken = await SessionService.getToken();
            if (savedToken != null && savedToken.isNotEmpty) {
              options.headers['Authorization'] = 'Bearer $savedToken';
            }
          }
          return handler.next(options);
        },
        onError: (DioException error, handler) async {
          // Tangani 401 Unauthorized
          if (error.response?.statusCode == 401) {
            final path = error.requestOptions.path;
            final isLoginEndpoint =
                path.contains('/auth/login') || path.contains('auth.php');
            final shouldSuppress = suppressAutoLogout ||
                error.requestOptions.extra['suppress_auto_logout'] == true;

            // Hanya auto-logout bila 401 bukan dari endpoint login dan bukan
            // dari background SyncEngine.
            if (!isLoginEndpoint && !shouldSuppress) {
              await SessionService.clearSession();
              if (navigatorKey.currentState != null) {
                navigatorKey.currentState!.pushAndRemoveUntil(
                  MaterialPageRoute(builder: (_) => const LoginScreen()),
                  (route) => false,
                );
              }
            }
          }
          return handler.next(error);
        },
      ),
    );

    // Interceptor untuk debug — HANYA aktif di debug build, supaya
    // response.body (yang berisi token saat login) dan header lain
    // tidak pernah ke-print di build release / production.
    // requestHeader sengaja dimatikan juga: kalau dinyalakan, dia
    // akan nge-print header "Authorization: Bearer <token>" di
    // setiap request setelah login, bukan cuma saat login.
    if (kDebugMode) {
      dio.interceptors.add(LogInterceptor(
        requestHeader: false,
        responseBody: true,
      ));
    }

    return dio;
  }
}
