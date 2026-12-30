import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class DeviceIdentity {
  final String? androidId;
  final String deviceName;
  final String manufacturer;
  final String model;
  final int? androidSdkInt;

  const DeviceIdentity({
    required this.androidId,
    required this.deviceName,
    this.manufacturer = '',
    this.model = '',
    this.androidSdkInt,
  });
}

/// Membaca identitas fisik perangkat Android (`Settings.Secure.ANDROID_ID` &
/// label `MANUFACTURER + MODEL`) lewat MethodChannel `com.aibipi.pos/device`.
///
/// Selalu gagal secara aman (mengembalikan `androidId: null`) di platform
/// non-Android atau bila channel tidak tersedia, tanpa pernah crash.
class DeviceIdentityService {
  static const MethodChannel _channel = MethodChannel('com.aibipi.pos/device');

  static DeviceIdentity? _cached;
  static DeviceIdentity? _testOverride;

  static const Set<String> _invalidAndroidIds = {
    '9774d56d682e549c',
    '0123456789abcdef',
    'fedcba9876543210',
    'unknown',
    'null',
    'none',
    'android_id',
  };

  static final RegExp _validPattern = RegExp(r'^[a-z0-9\-_]{8,64}$');
  static final RegExp _repeatedCharPattern = RegExp(r'^(.)\1+$');

  /// Sanitasi & validasi `ANDROID_ID` (parity penuh dengan backend
  /// `offlineSanitizeAndroidId()` di `api/penjualan/offline_helpers.php`).
  static String? sanitizeAndroidId(String? raw) {
    final aid = (raw ?? '').trim().toLowerCase();
    if (aid.isEmpty || aid.length < 8 || aid.length > 64) {
      return null;
    }
    if (!_validPattern.hasMatch(aid)) {
      return null;
    }
    if (_invalidAndroidIds.contains(aid)) {
      return null;
    }
    if (_repeatedCharPattern.hasMatch(aid)) {
      return null;
    }
    return aid;
  }

  /// Ambil identitas perangkat (hasil di-cache selama proses aplikasi hidup).
  static Future<DeviceIdentity> getIdentity({bool forceRefresh = false}) async {
    if (_testOverride != null) return _testOverride!;
    if (_cached != null && !forceRefresh) return _cached!;

    try {
      final raw = await _channel.invokeMethod<dynamic>('getDeviceIdentity');
      if (raw is Map) {
        final androidId = sanitizeAndroidId(raw['android_id']?.toString());
        final manufacturer = (raw['manufacturer'] ?? '').toString().trim();
        final model = (raw['model'] ?? '').toString().trim();
        var deviceName = (raw['device_name'] ?? '').toString().trim();
        if (deviceName.length > 100) {
          deviceName = deviceName.substring(0, 100);
        }
        final rawSdk = raw['sdk_int'];
        final sdkInt = rawSdk is int
            ? rawSdk
            : int.tryParse(rawSdk?.toString() ?? '');
        _cached = DeviceIdentity(
          androidId: androidId,
          deviceName: deviceName,
          manufacturer: manufacturer,
          model: model,
          androidSdkInt: sdkInt,
        );
        return _cached!;
      }
    } on MissingPluginException {
      // Non-Android / unit test environment — fallback halus.
    } catch (e) {
      debugPrint('[DeviceIdentityService] Gagal membaca identitas device: $e');
    }

    _cached = const DeviceIdentity(androidId: null, deviceName: '');
    return _cached!;
  }

  @visibleForTesting
  static void setTestOverride(DeviceIdentity? identity) {
    _testOverride = identity;
    _cached = null;
  }
}
