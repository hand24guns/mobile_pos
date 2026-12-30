import 'dart:async';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import '../local/local_database.dart';
import '../local/sync_engine.dart';
import 'api_service.dart';
import 'session_service.dart';

class AuthService {
  /// F3-1: Cegah enumerasi username/password di layar login dengan menormalkan
  /// pesan penolakan kredensial spesifik menjadi pesan seragam, sambil tetap
  /// mempertahankan pesan operasional penting (trial habis, rate limit, update APK,
  /// atau gangguan koneksi).
  static String sanitizeAuthErrorMessage(Map<String, dynamic> responseData) {
    final errorCode = (responseData['error_code'] ?? '').toString().trim();
    final rawMsg = (responseData['message'] ?? '').toString().trim();
    if (responseData['trial_ended'] == true ||
        errorCode == 'LOGIN_RATE_LIMITED' ||
        errorCode == 'LEGACY_CLIENT_UNSUPPORTED' ||
        errorCode == 'TOKEN_MISSING') {
      return rawMsg.isNotEmpty ? rawMsg : 'Login tidak dapat diproses saat ini.';
    }

    final lower = rawMsg.toLowerCase();

    // Jangan bocorkan exception internal mentah ke kasir (cek sebelum hint kredensial
    // agar error SQL/PHP seperti "Table not found" atau "Access denied for user" tidak
    // salah diklasifikasikan sebagai password salah).
    final looksInternal = lower.contains('exception') ||
        lower.contains('sqlstate') ||
        lower.contains('mysqli') ||
        lower.contains('socketexception') ||
        lower.contains('formatexception') ||
        lower.contains('stack trace') ||
        lower.contains('type \'');
    if (looksInternal || rawMsg.isEmpty) {
      return 'Login gagal. Periksa koneksi atau coba lagi.';
    }

    final isCredentialHint = lower.contains('username') ||
        lower.contains('user tidak') ||
        lower.contains('akun tidak') ||
        lower.contains('tidak aktif') ||
        lower.contains('password salah') ||
        lower.contains('kata sandi') ||
        lower.contains('invalid credential') ||
        lower.contains('user not found') ||
        lower.contains('account not found');
    if (isCredentialHint) {
      return 'Username atau password salah';
    }

    return rawMsg;
  }
  // ============================================================
  // LOGIN — kirim kredensial ke RPC /auth.php
  // F2-6: Tolak login bila token kosong agar tidak pernah masuk HomeScreen tanpa sesi valid.
  // ============================================================
  static Future<Map<String, dynamic>> login(
    String username,
    String password, {
    Dio? dioOverride,
    String? deviceTokenOverride,
    Future<void> Function({
      required String token,
      required int userID,
      required String nama,
      required String username,
      required List<int> outlets,
      required List<String> menus,
      required List<String> editable,
    })? saveSessionOverride,
  }) async {
    try {
      String deviceToken = (deviceTokenOverride ?? '').trim();
      if (deviceToken.isEmpty) {
        try {
          deviceToken = (await SessionService.getDeviceToken()).trim();
        } catch (_) {}
      }

      final dio = dioOverride ?? ApiService.getDio();
      final response = await dio.post(
        '/auth.php',
        data: FormData.fromMap({
          'action': 'login',
          'username': username,
          'password': password,
          if (deviceToken.isNotEmpty) 'device_token': deviceToken,
        }),
      );

      final dynamic rawData = response.data;
      final Map<String, dynamic> responseData =
          rawData is Map<String, dynamic> ? rawData : <String, dynamic>{};

      final bool isSuccess = responseData['success'] == true;

      if (isSuccess) {
        final payload = (responseData['data'] is Map<String, dynamic>)
            ? responseData['data'] as Map<String, dynamic>
            : responseData;

        final rawToken = payload['token'] ?? responseData['token'];
        final token = (rawToken?.toString() ?? '').trim();

        // F2-6: Tolak login bila token kosong — jangan simpan sesi atau navigasi ke HomeScreen
        if (token.isEmpty) {
          return {
            'success': false,
            'error_code': 'TOKEN_MISSING',
            'message':
                'Login gagal: token sesi tidak diterima dari server. Silakan coba lagi.',
          };
        }

        final rawUserId =
            payload['user_id'] ?? payload['id'] ?? responseData['user_id'];
        final userId = rawUserId is int
            ? rawUserId
            : int.tryParse(rawUserId?.toString() ?? '') ?? 0;

        final nama =
            (payload['nama'] ?? payload['name'] ?? responseData['nama'] ?? '')
                .toString();

        final usernameVal =
            (payload['username'] ?? responseData['username'] ?? username)
                .toString();

        final dynamic rawOutlets = payload['outlets'] ??
            payload['stores'] ??
            payload['divisi'] ??
            payload['user']?['outlets'] ??
            responseData['outlets'] ??
            responseData['stores'] ??
            responseData['divisi'];

        List<int> outlets = [];
        if (rawOutlets is List) {
          outlets = rawOutlets
              .map((e) {
                if (e is int) return e;
                if (e is num) return e.toInt();
                if (e is Map) {
                  final id = e['id'] ??
                      e['dim_divisi_id'] ??
                      e['store_id'] ??
                      e['outlet_id'];
                  return int.tryParse(id?.toString() ?? '') ?? 0;
                }
                return int.tryParse(e.toString().trim()) ?? 0;
              })
              .where((e) => e > 0)
              .toList();
        } else if (rawOutlets is String && rawOutlets.trim().isNotEmpty) {
          outlets = rawOutlets
              .split(',')
              .map((e) => int.tryParse(e.trim()) ?? 0)
              .where((e) => e > 0)
              .toList();
        }

        final rawMenus = payload['menus'] ?? responseData['menus'];
        final menus = List<String>.from(
            (rawMenus as List? ?? []).map((e) => e.toString()));

        final rawEditable = payload['editable'] ?? responseData['editable'];
        final editable = List<String>.from(
            (rawEditable as List? ?? []).map((e) => e.toString()));

        final saveFn = saveSessionOverride ?? SessionService.saveSession;
        await saveFn(
          token: token,
          userID: userId,
          nama: nama,
          username: usernameVal,
          outlets: outlets,
          menus: menus,
          editable: editable,
        );
        if (saveSessionOverride == null) {
          unawaited(SyncEngine.instance.onReauthenticated());
        }
      }

      return responseData;
    } on DioException catch (e) {
      if (e.response != null && e.response?.data is Map<String, dynamic>) {
        final data = Map<String, dynamic>.from(
          e.response!.data as Map<String, dynamic>,
        );
        data['message'] = sanitizeAuthErrorMessage(data);
        return data;
      }
      return _handleDioError(e);
    } catch (e) {
      debugPrint('[AuthService.login] unexpected error: $e');
      return {
        'success': false,
        'message': 'Terjadi kesalahan sistem. Silakan coba lagi.',
      };
    }
  }

  // ============================================================
  // LOGOUT — panggil revoke token di server (best-effort) sebelum
  // membersihkan sesi lokal agar token tidak bisa dipakai ulang (F2-6).
  // ============================================================
  static Future<void> logout({
    Dio? dioOverride,
    Future<String?> Function()? getTokenOverride,
    Future<void> Function()? clearSessionOverride,
  }) async {
    try {
      final token = ((getTokenOverride != null
                  ? await getTokenOverride()
                  : await SessionService.getToken()) ??
              '')
          .trim();

      if (token.isNotEmpty) {
        final dio = dioOverride ?? ApiService.getDio(token: token);
        await dio.post(
          '/auth.php',
          data: FormData.fromMap({
            'action': 'logout',
          }),
          options: Options(
            headers: {'Authorization': 'Bearer $token'},
            sendTimeout: const Duration(seconds: 5),
            receiveTimeout: const Duration(seconds: 5),
          ),
        );
      }
    } catch (_) {
      // Best-effort: tetap lanjut hapus sesi lokal meski jaringan offline/timeout
    } finally {
      final clearFn = clearSessionOverride ?? SessionService.clearSession;
      await clearFn();
      // F3-8: Bersihkan cache PII member & payload transaksi tersinkron saat logout
      // tanpa menghapus antrean transaksi offline yang belum tersinkron.
      if (clearSessionOverride == null) {
        await LocalDatabase.instance.purgeNonQueueMemberPiiOnLogout();
      }
    }
  }

  // ============================================================
  // CHANGE PASSWORD — ubah password kasir / user yang sedang login via RPC (F1-5)
  // Wajib kirim current_password untuk verifikasi password_verify di server.
  // ============================================================
  static Future<Map<String, dynamic>> changePassword({
    required String currentPassword,
    required String password,
    required String passwordConfirmation,
    Dio? dioOverride,
  }) async {
    try {
      final dio = dioOverride ?? ApiService.getDio();
      final response = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'changePassword',
          'current_password': currentPassword,
          'password': password,
          'password_confirmation': passwordConfirmation,
        }),
      );

      final dynamic rawData = response.data;
      final Map<String, dynamic> responseData =
          rawData is Map<String, dynamic> ? rawData : <String, dynamic>{};

      return responseData;
    } on DioException catch (e) {
      return _handleDioError(e);
    } catch (e) {
      debugPrint('[AuthService.changePassword] unexpected error: $e');
      return {
        'success': false,
        'message': 'Terjadi kesalahan sistem. Silakan coba lagi.',
      };
    }
  }

  // ── Helper penanganan error Dio & HTTP Status Codes ────────
  static Map<String, dynamic> _handleDioError(DioException e) {
    if (e.response != null) {
      final status = e.response?.statusCode;
      final data = e.response?.data;

      if (data is Map<String, dynamic>) {
        String message = data['message']?.toString() ?? '';

        // Ekstraksi pesan validasi dari field 'errors': {"field": ["pesan"]}
        if (message.isEmpty && data['errors'] is Map) {
          final errors = data['errors'] as Map;
          if (errors.isNotEmpty) {
            final firstVal = errors.values.first;
            if (firstVal is List && firstVal.isNotEmpty) {
              message = firstVal.first.toString();
            } else {
              message = firstVal.toString();
            }
          }
        }

        if (message.isEmpty) {
          if (status == 401) {
            message = 'Username atau password salah.';
          } else if (status == 422) {
            message = 'Data login yang dikirim tidak valid.';
          } else if (status != null && status >= 500) {
            message = 'Terjadi gangguan pada server ($status).';
          } else {
            message = 'Terjadi kesalahan pada server ($status).';
          }
        }

        return {
          'success': false,
          'message': message,
          'errors': data['errors'],
          'status_code': status,
        };
      }

      if (status == 401) {
        return {
          'success': false,
          'message': 'Username atau password salah.',
          'status_code': 401,
        };
      }

      return {
        'success': false,
        'message': 'Server merespon dengan status $status.',
        'status_code': status,
      };
    }

    switch (e.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
        return {
          'success': false,
          'message':
              'Batas waktu koneksi habis (timeout). Silakan periksa jaringan Anda.',
        };
      case DioExceptionType.connectionError:
        return {
          'success': false,
          'message': 'Gagal terhubung ke server. Periksa koneksi internet Anda.',
        };
      case DioExceptionType.cancel:
        return {
          'success': false,
          'message': 'Permintaan login dibatalkan.',
        };
      default:
        debugPrint('[AuthService._handleDioError] dio error: ${e.message}');
        return {
          'success': false,
          'message': 'Terjadi kesalahan koneksi ke server. Silakan coba lagi.',
        };
    }
  }
}
