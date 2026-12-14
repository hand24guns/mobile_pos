import 'dart:async';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Pembungkus aman `connectivity_plus` untuk memantau status konektivitas jaringan.
///
/// Selalu gagal secara defensif (asumsi online jika plugin tidak tersedia)
/// agar tidak pernah memblokir transaksi online eksisting.
class ConnectivityService {
  ConnectivityService._();

  static final ConnectivityService instance = ConnectivityService._();

  final Connectivity _connectivity = Connectivity();
  final StreamController<bool> _onlineController =
      StreamController<bool>.broadcast();

  StreamSubscription<List<ConnectivityResult>>? _subscription;
  bool _initialized = false;
  bool _isOnline = true;

  bool get isOnline => _isOnline;
  Stream<bool> get onStatusChanged => _onlineController.stream;

  static bool hasNetworkFromResults(List<ConnectivityResult> results) {
    if (results.isEmpty) return false;
    return results.any((r) => r != ConnectivityResult.none);
  }

  Future<void> init() async {
    if (_initialized) return;
    _initialized = true;
    try {
      final initial = await _connectivity.checkConnectivity();
      _updateStatus(hasNetworkFromResults(initial));
      _subscription = _connectivity.onConnectivityChanged.listen(
        (results) => _updateStatus(hasNetworkFromResults(results)),
        onError: (Object e) {
          debugPrint('[ConnectivityService] Stream error: $e');
        },
      );
    } catch (e) {
      debugPrint('[ConnectivityService] Init skipped/fallback online: $e');
      _isOnline = true;
    }
  }

  Future<bool> checkOnlineNow() async {
    try {
      final results = await _connectivity.checkConnectivity();
      final online = hasNetworkFromResults(results);
      _updateStatus(online);
      return online;
    } catch (_) {
      return _isOnline;
    }
  }

  void _updateStatus(bool online) {
    if (_isOnline != online) {
      _isOnline = online;
      if (!_onlineController.isClosed) {
        _onlineController.add(online);
      }
    }
  }

  @visibleForTesting
  void setOnlineForTesting(bool online) {
    _initialized = true;
    _updateStatus(online);
  }

  Future<void> dispose() async {
    await _subscription?.cancel();
    _subscription = null;
    _initialized = false;
  }
}

final connectivityStatusProvider = StreamProvider<bool>((ref) async* {
  await ConnectivityService.instance.init();
  yield ConnectivityService.instance.isOnline;
  yield* ConnectivityService.instance.onStatusChanged;
});
