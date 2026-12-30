import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show kDebugMode, visibleForTesting;
import 'package:shared_preferences/shared_preferences.dart';
import '../screens/login_screen.dart';
import 'session_service.dart';

class ApiService {
  /// Global navigator key untuk navigasi tanpa BuildContext (misal auto-logout saat token 401 expired).
  static final GlobalKey<NavigatorState> navigatorKey =
      GlobalKey<NavigatorState>();

  /// URL server API resmi (konstanta build — tidak dapat diubah dari runtime/UI).
  static const String baseUrl = 'https://pos.aibipi.com/api';

  /// Kunci SharedPreferences lama dari fitur override custom base URL (dihapus saat migrasi).
  static const String legacyCustomBaseUrlPrefsKey = 'custom_base_url';

  /// Kunci log lokal untuk mencatat perangkat yang bermigrasi dari custom URL lama.
  static const String migrationLogPrefsKey = 'legacy_base_url_migration_log';

  static const String _reloginNoticeText =
      'Pengaturan server telah diselaraskan ke server resmi. '
      'Silakan login ulang untuk melanjutkan.';

  static bool _initialized = false;
  static String? _pendingReloginNotice;

  /// True jika perangkat baru saja bermigrasi dari custom URL berbeda dan kasir perlu login ulang.
  static bool get hasPendingReloginNotice =>
      _pendingReloginNotice != null && _pendingReloginNotice!.isNotEmpty;

  /// Ambil dan konsumsi pesan login ulang (dipanggil sekali oleh LoginScreen).
  static String? consumeReloginNotice() {
    final msg = _pendingReloginNotice;
    _pendingReloginNotice = null;
    return msg;
  }

  /// Validasi pertahanan berlapis: pastikan URL menggunakan skema `https://` dengan host valid.
  static void assertHttpsUrl(String url) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null ||
        uri.scheme.toLowerCase() != 'https' ||
        uri.host.trim().isEmpty) {
      throw StateError(
        'API base URL wajib menggunakan skema https:// yang valid.',
      );
    }
  }

  static String _normalizeUrl(String url) {
    var cleaned = url.trim();
    while (cleaned.endsWith('/')) {
      cleaned = cleaned.substring(0, cleaned.length - 1);
    }
    final uri = Uri.tryParse(cleaned);
    if (uri != null && uri.hasScheme && uri.host.isNotEmpty) {
      var normalizedPath = uri.path;
      while (normalizedPath.endsWith('/')) {
        normalizedPath = normalizedPath.substring(0, normalizedPath.length - 1);
      }
      return uri
          .replace(
            scheme: uri.scheme.toLowerCase(),
            host: uri.host.toLowerCase(),
            path: normalizedPath,
          )
          .toString();
    }
    return cleaned;
  }

  /// WAJIB dipanggil sekali di awal (main.dart) sebelum widget lain
  /// memakai ApiService.baseUrl atau ApiService.getDio().
  ///
  /// - Memvalidasi konstanta [baseUrl] wajib `https://`.
  /// - Migrasi perangkat existing: menghapus override `custom_base_url` lama
  ///   dari SharedPreferences. Jika override lama berbeda dari server resmi,
  ///   paksa logout sesi lama, catat kejadian di log lokal, dan tandai pesan
  ///   agar kasir diminta login ulang.
  static Future<void> init({
    Future<void> Function()? clearSessionOverride,
  }) async {
    assertHttpsUrl(baseUrl);
    if (_initialized) return;

    final prefs = await SharedPreferences.getInstance();
    final hasLegacyKey = prefs.containsKey(legacyCustomBaseUrlPrefsKey);
    final rawSaved = prefs.getString(legacyCustomBaseUrlPrefsKey);

    if (hasLegacyKey) {
      await prefs.remove(legacyCustomBaseUrlPrefsKey);
    }

    if (rawSaved != null && rawSaved.trim().isNotEmpty) {
      final normalizedSaved = _normalizeUrl(rawSaved);
      final normalizedOfficial = _normalizeUrl(baseUrl);

      if (normalizedSaved != normalizedOfficial) {
        final logEntry = jsonEncode({
          'migrated_at': DateTime.now().toIso8601String(),
          'previous_url': normalizedSaved,
          'official_url': normalizedOfficial,
        });
        await prefs.setString(migrationLogPrefsKey, logEntry);
        debugPrint(
          '[ApiService] Migrasi override URL lama terdeteksi '
          '(previous=$normalizedSaved -> official=$normalizedOfficial). '
          'Memaksa logout sesi lama.',
        );

        _pendingReloginNotice = _reloginNoticeText;
        try {
          final clearFn = clearSessionOverride ?? SessionService.clearSession;
          await clearFn();
        } catch (e) {
          debugPrint('[ApiService] Gagal clearSession saat migrasi URL: $e');
        }
      }
    }

    _initialized = true;
  }

  @visibleForTesting
  static void resetForTesting() {
    _initialized = false;
    _pendingReloginNotice = null;
  }

  /// Base URL untuk gambar produk.
  /// Otomatis derived dari [baseUrl] → strip '/api' → tambah path gambar.
  static String get productImageUrl {
    assertHttpsUrl(baseUrl);
    final origin = baseUrl.endsWith('/api')
        ? baseUrl.substring(0, baseUrl.length - 4)
        : baseUrl;
    return '$origin/dist/img/produk/';
  }

  /// Instance Dio terkonfigurasi dengan BaseOptions, HTTPS Guard, Auth Interceptor,
  /// 401 Unauthorized Interceptor, dan Debug Logger.
  ///
  /// E3: Set [autoLogoutOn401] ke `false` untuk proses background (mis. SyncEngine,
  /// MasterSyncService, DeviceConfigService) agar 401 dari sync latar TIDAK menendang
  /// kasir ke LoginScreen di tengah shift; worker background yang akan mem-pause antrean
  /// dan menampilkan banner login ulang sambil mempertahankan cart & outbox.
  static Dio getDio({
    String? token,
    bool autoLogoutOn401 = true,
  }) {
    assertHttpsUrl(baseUrl);

    final headers = <String, dynamic>{
      'Accept': 'application/json',
    };
    if (token != null && token.isNotEmpty) {
      headers['Authorization'] = 'Bearer $token';
    }

    final options = BaseOptions(
      baseUrl: baseUrl,
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 15),
      headers: headers,
    );

    final dio = Dio(options);

    // HTTPS Guard + Auth & 401 Interceptors
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) async {
          // Pertahanan berlapis: tolak request dengan skema selain https://
          if (options.uri.scheme.toLowerCase() != 'https') {
            return handler.reject(
              DioException(
                requestOptions: options,
                type: DioExceptionType.unknown,
                error: StateError(
                  'Koneksi non-HTTPS ditolak: ${options.uri.scheme}',
                ),
                message: 'Koneksi tidak aman (non-HTTPS) ditolak.',
              ),
            );
          }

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
          // Tangani 401 Unauthorized hanya untuk request foreground (autoLogoutOn401 == true)
          if (autoLogoutOn401 && error.response?.statusCode == 401) {
            final path = error.requestOptions.path;
            final isLoginEndpoint =
                path.contains('/auth/login') || path.contains('auth.php');

            // Hanya auto-logout bila 401 bukan dari endpoint login
            if (!isLoginEndpoint) {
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
