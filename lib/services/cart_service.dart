import 'dart:convert';
import 'package:dio/dio.dart';
import 'api_service.dart';

class CartService {
  // ============================================================
  // GET ITEMS IN CART (temp_invoice)
  // RPC: POST /penjualan.php (action: getItems)
  // F2-5: Bedakan error jaringan/server vs keranjang kosong secara eksplisit.
  // ============================================================
  static bool isCartItemsSuccess(Map<String, dynamic> res) {
    if (res.isEmpty) return false;
    if (res['network_error'] == true) return false;
    if (res['success'] == false) return false;
    return res['data'] is List;
  }

  static bool isCartSummarySuccess(Map<String, dynamic> res) {
    if (res.isEmpty) return false;
    if (res['network_error'] == true) return false;
    if (res['success'] == false) return false;
    return res.containsKey('gross') || res.containsKey('total');
  }

  static Future<Map<String, dynamic>> getCartItems({
    required String number,
    required String deviceToken,
  }) async {
    final dio = ApiService.getDio();
    dynamic responseData;

    try {
      final res = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'getItems',
          'number': number,
          'device_token': deviceToken,
        }),
      );
      responseData = res.data;
    } catch (_) {
      return {
        'success': false,
        'network_error': true,
        'data': <dynamic>[],
        'message': 'Gagal terhubung ke server saat memuat keranjang',
      };
    }

    final parsed = _parseData(responseData);
    if (parsed.isEmpty || parsed['data'] is! List || parsed['success'] == false) {
      return {
        ...parsed,
        'success': false,
        'network_error': parsed.isEmpty,
        'data': <dynamic>[],
        'message': parsed['message']?.toString() ??
            'Respons keranjang dari server tidak valid',
      };
    }
    return {
      ...parsed,
      'success': true,
    };
  }

  // ============================================================
  // GET MEMBER LOYALTY STATUS (saldo aktif, batas redeem & estimasi earn)
  // RPC: POST /penjualan.php (action: getMemberLoyaltyStatus)
  // ============================================================
  static Future<Map<String, dynamic>> getMemberLoyaltyStatus({
    required String number,
    required int storeId,
    required int organisasiId,
    required int memberId,
    String voucher = '',
    String returSource = '',
    int redeemPoints = 0,
    required String deviceToken,
  }) async {
    final dio = ApiService.getDio();
    dynamic responseData;

    try {
      final res = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'getMemberLoyaltyStatus',
          'number': number,
          'store_id': storeId,
          'organisasi_id': organisasiId,
          'member_id': memberId,
          'voucher': voucher,
          'retur_source': returSource,
          'redeem_points': redeemPoints,
          'device_token': deviceToken,
        }),
      );
      responseData = res.data;
    } catch (_) {
      return {'success': false, 'message': 'Gagal mengambil status loyalty member'};
    }

    return _parseData(responseData);
  }

  // ============================================================
  // GET CART SUMMARY (gross, diskon, redeem, total, dpp, tax, loyalty)
  // RPC: POST /penjualan.php (action: getSummary)
  // ============================================================
  static Future<Map<String, dynamic>> getCartSummary({
    required String number,
    required int storeId,
    required String deviceToken,
    int organisasiId = 0,
    int memberId = 0,
    String voucher = '',
    String returSource = '',
    int redeemPoints = 0,
  }) async {
    final dio = ApiService.getDio();
    dynamic responseData;

    try {
      final res = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'getSummary',
          'number': number,
          'store_id': storeId,
          'device_token': deviceToken,
          if (organisasiId > 0) 'organisasi_id': organisasiId,
          'member_id': memberId,
          'voucher': voucher,
          'retur_source': returSource,
          'redeem_points': redeemPoints,
        }),
      );
      responseData = res.data;
    } catch (_) {
      return {
        'success': false,
        'network_error': true,
        'message': 'Gagal terhubung ke server saat memuat ringkasan keranjang',
      };
    }

    final parsed = _parseData(responseData);
    if (parsed.isEmpty ||
        parsed['success'] == false ||
        (!parsed.containsKey('gross') && !parsed.containsKey('total'))) {
      return {
        ...parsed,
        'success': false,
        'network_error': parsed.isEmpty,
        'message': parsed['message']?.toString() ??
            'Respons ringkasan transaksi tidak valid',
      };
    }
    return {
      ...parsed,
      'success': true,
    };
  }

  // ============================================================
  // INSERT ITEM BIASA
  // RPC: POST /penjualan.php (action: insertItem)
  // ============================================================
  static Future<Map<String, dynamic>> addItem({
    required String number,
    required String sku,
    required int organisasiId,
    required int storeId,
    int memberId = 0,
    String voucher = '',
    required String deviceToken,
    required int salesTipeId,
  }) async {
    final dio = ApiService.getDio();
    dynamic responseData;

    final payload = {
      'number': number,
      'sku': sku,
      'organisasi_id': organisasiId,
      'store_id': storeId,
      'member_id': memberId,
      'voucher': voucher,
      'device_token': deviceToken,
      'salestipe_id': salesTipeId,
    };

    try {
      final res = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'insertItem',
          ...payload,
        }),
      );
      responseData = res.data;
    } catch (_) {
      return {'success': false, 'message': 'Gagal terhubung ke server'};
    }

    return _parseData(responseData);
  }

  // ============================================================
  // INSERT PACKAGE
  // RPC: POST /penjualan.php (action: insertPackage)
  // ============================================================
  static Future<Map<String, dynamic>> addPackage({
    required String number,
    required String sku,
    required int organisasiId,
    required int storeId,
    int memberId = 0,
    String voucher = '',
    required String deviceToken,
    required List<Map<String, dynamic>> isianDipilih,
    required List<Map<String, dynamic>> addonDipilih,
    required double addonTotal,
    String keterangan = '',
    required int salesTipeId,
  }) async {
    final dio = ApiService.getDio();
    dynamic responseData;

    final payload = {
      'number': number,
      'sku': sku,
      'organisasi_id': organisasiId,
      'store_id': storeId,
      'member_id': memberId,
      'voucher': voucher,
      'device_token': deviceToken,
      'isian': jsonEncode(isianDipilih),
      'addon': jsonEncode(addonDipilih),
      'addon_harga': addonTotal,
      'keterangan': keterangan,
      'salestipe_id': salesTipeId,
    };

    try {
      final res = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'insertPackage',
          ...payload,
        }),
      );
      responseData = res.data;
    } catch (_) {
      return {'success': false, 'message': 'Gagal terhubung ke server'};
    }

    return _parseData(responseData);
  }

  // ============================================================
  // EDIT PACKAGE
  // RPC: POST /penjualan.php (action: editPackage)
  // F3-2: Kirim item_id agar baris tepat diidentifikasi oleh ID baris,
  //       tetap kirim old_packages_notes untuk kompatibilitas server lama.
  // ============================================================
  static Future<Map<String, dynamic>> editPackage({
    int? itemId,
    required String number,
    required String sku,
    required String oldPackagesNotes,
    required int organisasiId,
    required int storeId,
    int memberId = 0,
    String voucher = '',
    required String deviceToken,
    required List<Map<String, dynamic>> isianDipilih,
    required List<Map<String, dynamic>> addonDipilih,
    required double addonTotal,
    String keterangan = '',
    required int salesTipeId,
  }) async {
    final dio = ApiService.getDio();
    dynamic responseData;

    final payload = {
      if (itemId != null && itemId > 0) 'item_id': itemId,
      'number': number,
      'sku': sku,
      'old_packages_notes': oldPackagesNotes,
      'organisasi_id': organisasiId,
      'store_id': storeId,
      'member_id': memberId,
      'voucher': voucher,
      'device_token': deviceToken,
      'isian': jsonEncode(isianDipilih),
      'addon': jsonEncode(addonDipilih),
      'addon_harga': addonTotal,
      'keterangan': keterangan,
      'salestipe_id': salesTipeId,
    };

    try {
      final res = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'editPackage',
          ...payload,
        }),
      );
      responseData = res.data;
    } catch (_) {
      return {'success': false, 'message': 'Gagal terhubung ke server'};
    }

    return _parseData(responseData);
  }

  // ============================================================
  // DELETE ITEM DARI CART
  // RPC: POST /penjualan.php (action: deleteItem)
  // ============================================================
  static Future<Map<String, dynamic>> deleteItem({
    required int itemId,
    required String number,
    required String deviceToken,
    String voucher = '',
    int memberId = 0,
    required int organisasiId,
    required int storeId,
    required int salesTipeId,
  }) async {
    final dio = ApiService.getDio();
    dynamic responseData;

    try {
      final res = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'deleteItem',
          'id': itemId,
          'number': number,
          'device_token': deviceToken,
          'voucher': voucher,
          'member_id': memberId,
          'organisasi_id': organisasiId,
          'store_id': storeId,
          'salestipe_id': salesTipeId,
        }),
      );
      responseData = res.data;
    } catch (_) {
      return {'success': false};
    }

    return _parseData(responseData);
  }

  // ============================================================
  // UPDATE QTY ITEM (D1: mendukung qty negatif untuk retur parsial)
  // RPC: POST /penjualan.php (action: updateQty)
  // ============================================================
  static Future<Map<String, dynamic>> updateQty({
    required int itemId,
    required double qty,
    required String number,
    required String deviceToken,
    String voucher = '',
    int memberId = 0,
    required int organisasiId,
    required int storeId,
    required int salesTipeId,
    String returSource = '',
    Dio? dioOverride,
  }) async {
    final dio = dioOverride ?? ApiService.getDio();
    dynamic responseData;

    try {
      final res = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'updateQty',
          'id': itemId,
          // kirim int kalau bilangan bulat (PHP membaca (int), hindari "2.0")
          'qty': qty == qty.truncateToDouble() ? qty.toInt() : qty,
          'number': number,
          'device_token': deviceToken,
          'voucher': voucher,
          'member_id': memberId,
          'organisasi_id': organisasiId,
          'store_id': storeId,
          'salestipe_id': salesTipeId,
          if (returSource.trim().isNotEmpty) 'retur_source': returSource.trim(),
        }),
      );
      responseData = res.data;
    } on DioException catch (e) {
      final parsed = _parseData(e.response?.data);
      if (parsed.isNotEmpty) {
        return {...parsed, 'success': false};
      }
      return {'success': false, 'message': 'Gagal mengubah qty item'};
    } catch (_) {
      return {'success': false, 'message': 'Gagal mengubah qty item'};
    }

    return _parseData(responseData);
  }

  // ============================================================
  // UPDATE ITEM NOTES / KETERANGAN
  // RPC: POST /penjualan.php (action: updateItemKeterangan)
  // ============================================================
  static Future<bool> updateItemNotes({
    required int itemId,
    required String number,
    required String deviceToken,
    required String keterangan,
  }) async {
    final dio = ApiService.getDio();
    dynamic responseData;

    try {
      final res = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'updateItemKeterangan',
          'id': itemId,
          'number': number,
          'device_token': deviceToken,
          'keterangan': keterangan,
        }),
      );
      responseData = res.data;
    } catch (_) {
      return false;
    }

    final data = _parseData(responseData);
    return data['success'] == true;
  }

  // ============================================================
  // RECALCULATE CART
  // RPC: POST /penjualan.php (action: recalculate)
  // ============================================================
  static Future<Map<String, dynamic>> recalculate({
    required String number,
    required String deviceToken,
    String voucher = '',
    int memberId = 0,
    required int organisasiId,
    required int storeId,
    required int salesTipeId,
  }) async {
    final dio = ApiService.getDio();
    dynamic responseData;

    final payload = {
      'number': number,
      'device_token': deviceToken,
      'voucher': voucher,
      'member_id': memberId,
      'organisasi_id': organisasiId,
      'store_id': storeId,
      'salestipe_id': salesTipeId,
    };

    try {
      final res = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'recalculate',
          ...payload,
        }),
      );
      responseData = res.data;
    } catch (_) {
      return {'success': false};
    }

    return _parseData(responseData);
  }

  // ============================================================
  // RECALCULATE CHANNEL (ketika channel/sales_type diganti)
  // RPC: POST /penjualan.php (action: recalculateChannel)
  // ============================================================
  static Future<Map<String, dynamic>> recalculateChannel({
    required String number,
    required int salesTipeId,
    required int organisasiId,
    required String deviceToken,
    String voucher = '',
    int memberId = 0,
    required int storeId,
  }) async {
    final dio = ApiService.getDio();
    dynamic responseData;

    final payload = {
      'number': number,
      'salestipe_id': salesTipeId,
      'organisasi_id': organisasiId,
      'device_token': deviceToken,
      'voucher': voucher,
      'member_id': memberId,
      'store_id': storeId,
    };

    try {
      final res = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'recalculateChannel',
          ...payload,
        }),
      );
      responseData = res.data;
    } catch (_) {
      return {'success': false};
    }

    return _parseData(responseData);
  }

  // ============================================================
  // CEK VOUCHER
  // RPC: POST /penjualan.php (action: cekVoucher)
  // ============================================================
  static Future<Map<String, dynamic>> checkVoucher({
    required String code,
    required int organisasiId,
    required int storeId,
    required String number,
    required String deviceToken,
    int memberId = 0,
  }) async {
    final dio = ApiService.getDio();
    dynamic responseData;

    final payload = {
      'code': code,
      'organisasi_id': organisasiId,
      'store_id': storeId,
      'number': number,
      'device_token': deviceToken,
      'member_id': memberId,
    };

    try {
      final res = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'cekVoucher',
          ...payload,
        }),
      );
      responseData = res.data;
    } catch (_) {
      return {'success': false, 'message': 'Gagal cek voucher'};
    }

    return _parseData(responseData);
  }

  // ============================================================
  // RESET DISKON
  // RPC: POST /penjualan.php (action: resetDiskon)
  // ============================================================
  static Future<bool> resetDiscount({
    required String number,
    required String deviceToken,
  }) async {
    final dio = ApiService.getDio();
    dynamic responseData;

    try {
      final res = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'resetDiskon',
          'number': number,
          'device_token': deviceToken,
        }),
      );
      responseData = res.data;
    } catch (_) {
      return false;
    }

    final data = _parseData(responseData);
    return data['success'] == true;
  }

  // ============================================================
  // CEK RETUR (D1: sisa item kumulatif + D2: approval atasan > 48 jam)
  // RPC: POST /penjualan.php (action: cekRetur)
  // ============================================================
  static Future<Map<String, dynamic>> checkReturn({
    required String nomorInvoice,
    int storeId = 0,
    int organisasiId = 0,
    bool approveOver48h = false,
    String approverUsername = '',
    String approverPassword = '',
    String approvalReason = '',
    Dio? dioOverride,
  }) async {
    final dio = dioOverride ?? ApiService.getDio();
    dynamic responseData;

    try {
      final res = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'cekRetur',
          'nomor_invoice': nomorInvoice,
          'retur_number': nomorInvoice,
          if (storeId > 0) 'store_id': storeId,
          if (organisasiId > 0) 'organisasi_id': organisasiId,
          if (approveOver48h) 'approve_over_48h': '1',
          if (approverUsername.trim().isNotEmpty)
            'approver_username': approverUsername.trim(),
          if (approverPassword.isNotEmpty)
            'approver_password': approverPassword,
          if (approvalReason.trim().isNotEmpty)
            'approval_reason': approvalReason.trim(),
        }),
      );
      responseData = res.data;
    } on DioException catch (e) {
      final parsed = _parseData(e.response?.data);
      if (parsed.isNotEmpty) {
        return {...parsed, 'success': false};
      }
      return {'success': false, 'message': 'Gagal cek retur'};
    } catch (_) {
      return {'success': false, 'message': 'Gagal cek retur'};
    }

    return _parseData(responseData);
  }

  // ============================================================
  // LOAD RETUR (Muat item retur parsial/penuh ke transaksi aktif — D1/D2/D3)
  // RPC: POST /penjualan.php (action: loadRetur)
  // ============================================================
  static Future<Map<String, dynamic>> loadReturn({
    required String nomorInvoice,
    required String number,
    required int organisasiId,
    required int storeId,
    required String deviceToken,
    required int salesTipeId,
    List<Map<String, dynamic>>? returItems,
    bool approveOver48h = false,
    String approverUsername = '',
    String approverPassword = '',
    String approvalReason = '',
    Dio? dioOverride,
  }) async {
    final dio = dioOverride ?? ApiService.getDio();
    dynamic responseData;

    final payload = <String, dynamic>{
      'nomor_invoice': nomorInvoice,
      'number': number,
      'organisasi_id': organisasiId,
      'store_id': storeId,
      'device_token': deviceToken,
      'salestipe_id': salesTipeId,
      if (returItems != null && returItems.isNotEmpty)
        'retur_items': jsonEncode(returItems),
      if (approveOver48h) 'approve_over_48h': '1',
      if (approverUsername.trim().isNotEmpty)
        'approver_username': approverUsername.trim(),
      if (approverPassword.isNotEmpty) 'approver_password': approverPassword,
      if (approvalReason.trim().isNotEmpty)
        'approval_reason': approvalReason.trim(),
    };

    try {
      final res = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'loadRetur',
          ...payload,
        }),
      );
      responseData = res.data;
    } on DioException catch (e) {
      final parsed = _parseData(e.response?.data);
      if (parsed.isNotEmpty) {
        return {...parsed, 'success': false};
      }
      return {'success': false, 'message': 'Gagal memuat item retur'};
    } catch (_) {
      return {'success': false, 'message': 'Gagal memuat item retur'};
    }

    return _parseData(responseData);
  }

  // ============================================================
  // SET ITEM FREE
  // RPC: POST /penjualan.php (action: setItemFree)
  // ============================================================
  static Future<Map<String, dynamic>> setItemFree({
    required int itemId,
    required String number,
    required String deviceToken,
    required bool isFree,
    String reason = '',
    int storeId = 0,
    int organisasiId = 0,
    int memberId = 0,
    String voucher = '',
  }) async {
    final dio = ApiService.getDio();
    dynamic responseData;

    final payload = {
      'id': itemId,
      'number': number,
      'device_token': deviceToken,
      'is_free': isFree ? 1 : 0,
      'free_reason': reason,
      if (storeId > 0) 'store_id': storeId,
      if (organisasiId > 0) 'organisasi_id': organisasiId,
      'member_id': memberId,
      'voucher': voucher,
    };

    try {
      final res = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'setItemFree',
          ...payload,
        }),
      );
      responseData = res.data;
    } catch (_) {
      return {'success': false};
    }

    return _parseData(responseData);
  }

  // ============================================================
  // INSERT ITEM NEW ROW (tambah baris item baru langsung)
  // RPC: POST /penjualan.php (action: insertItemNewRow)
  // ============================================================
  static Future<Map<String, dynamic>> insertItemNewRow({
    required String number,
    required String sku,
    required int organisasiId,
    required int storeId,
    required String deviceToken,
    required int salesTipeId,
    int qty = 1,
    bool isFree = false,
    String reason = '',
    int memberId = 0,
    String voucher = '',
  }) async {
    final dio = ApiService.getDio();
    dynamic responseData;

    final payload = {
      'number': number,
      'sku': sku,
      'organisasi_id': organisasiId,
      'store_id': storeId,
      'device_token': deviceToken,
      'salestipe_id': salesTipeId,
      'qty': qty,
      'is_free': isFree ? 1 : 0,
      'free_reason': reason,
      'member_id': memberId,
      'voucher': voucher,
    };

    try {
      final res = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'insertItemNewRow',
          ...payload,
        }),
      );
      responseData = res.data;
    } catch (_) {
      return {'success': false};
    }

    return _parseData(responseData);
  }

  // ============================================================
  // GET CART ITEMS AS IS (Raw temp_invoice rows untuk pending order)
  // RPC: POST /penjualan.php (action: getCartItemsAsIs)
  // F2-4: Bedakan kegagalan jaringan/API vs keranjang kosong lewat Result helper.
  // ============================================================
  static Future<({bool success, List<Map<String, dynamic>> items, String? message})>
      getCartItemsAsIsResult({
    required String number,
    required String deviceToken,
  }) async {
    final dio = ApiService.getDio();
    dynamic responseData;

    try {
      final res = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'getCartItemsAsIs',
          'number': number,
          'device_token': deviceToken,
        }),
      );
      responseData = res.data;
    } catch (_) {
      return (
        success: false,
        items: <Map<String, dynamic>>[],
        message: 'Gagal terhubung ke server saat memuat item order.',
      );
    }

    final data = _parseData(responseData);
    if (data.isEmpty) {
      return (
        success: false,
        items: <Map<String, dynamic>>[],
        message: 'Respons server tidak valid saat memuat item order.',
      );
    }
    if (data['success'] == false) {
      return (
        success: false,
        items: <Map<String, dynamic>>[],
        message: data['message']?.toString() ?? 'Gagal memuat item order.',
      );
    }
    final raw = data['data'] ?? data['items'];
    if (raw is List) {
      final list = raw
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
      return (success: true, items: list, message: null);
    }
    return (
      success: false,
      items: <Map<String, dynamic>>[],
      message: 'Format daftar item order tidak valid.',
    );
  }

  static Future<List<Map<String, dynamic>>> getCartItemsAsIs({
    required String number,
    required String deviceToken,
  }) async {
    final res = await getCartItemsAsIsResult(
      number: number,
      deviceToken: deviceToken,
    );
    return res.items;
  }

  // ============================================================
  // KEMASAN / BOX (override kasir) — hanya lewat penjualan.php
  // Box dihitung otomatis server saat prosesBayar; 3 endpoint ini
  // hanya untuk melihat hitungan, menyimpan override, dan reset.
  // ============================================================
  static Future<Map<String, dynamic>> _postKemasan(
    Map<String, dynamic> fields,
  ) async {
    try {
      final res = await ApiService.getDio().post(
        '/penjualan.php',
        data: FormData.fromMap(fields),
      );
      final data = _parseData(res.data);
      if (data.isEmpty) {
        return {'success': false, 'message': 'Respons server tidak valid'};
      }
      return data;
    } catch (_) {
      return {'success': false, 'message': 'Gagal terhubung ke server'};
    }
  }

  /// Hitungan box saat ini (cart_kosong / sumber auto|manual / items / opsi).
  static Future<Map<String, dynamic>> getKemasan({
    required String number,
    required int storeId,
    required int organisasiId,
    required String deviceToken,
  }) {
    return _postKemasan({
      'action': 'getKemasan',
      'number': number,
      'store_id': storeId,
      'organisasi_id': organisasiId,
      'device_token': deviceToken,
    });
  }

  /// Simpan override. [items] = [{id, qty}]; list kosong = "tanpa box".
  static Future<Map<String, dynamic>> simpanKemasan({
    required String number,
    required int organisasiId,
    required String deviceToken,
    required List<Map<String, dynamic>> items,
  }) {
    return _postKemasan({
      'action': 'simpanKemasan',
      'number': number,
      'organisasi_id': organisasiId,
      'device_token': deviceToken,
      'items': jsonEncode(items),
    });
  }

  /// Hapus override → kembali ke hitungan otomatis.
  static Future<Map<String, dynamic>> resetKemasan({
    required String number,
    required String deviceToken,
  }) {
    return _postKemasan({
      'action': 'resetKemasan',
      'number': number,
      'device_token': deviceToken,
    });
  }

  static Map<String, dynamic> _parseData(dynamic rawData) {
    if (rawData is Map<String, dynamic>) {
      return rawData;
    } else if (rawData is Map) {
      return Map<String, dynamic>.from(rawData);
    } else if (rawData is String && rawData.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(rawData);
        if (decoded is Map) {
          return Map<String, dynamic>.from(decoded);
        }
      } catch (_) {}
    }
    return {};
  }
}
