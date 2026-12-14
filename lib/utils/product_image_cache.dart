import 'package:flutter_cache_manager/flutter_cache_manager.dart';

/// CacheManager bersama khusus gambar produk POS.
///
/// - Dipisah dari default cache manager agar tidak ter-evict cache lain.
/// - `stalePeriod: 7 hari`, `maxNrOfCacheObjects: 300`.
/// - Dipakai oleh `PenjualanScreen` (grid produk) dan `MasterSyncService`
///   (pre-warm batch gambar saat sync snapshot offline).
final CacheManager productImageCacheManager = CacheManager(
  Config(
    'productImageCache',
    stalePeriod: const Duration(days: 7),
    maxNrOfCacheObjects: 300,
  ),
);
