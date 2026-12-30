import 'dart:convert';
import 'package:dio/dio.dart';
import 'api_service.dart';

class ReportPagination {
  final int page;
  final int perPage;
  final int total;
  final int totalPages;
  final bool hasMore;

  const ReportPagination({
    this.page = 1,
    this.perPage = 50,
    this.total = 0,
    this.totalPages = 1,
    this.hasMore = false,
  });

  factory ReportPagination.fromJson(Map<String, dynamic> json) {
    int parseInt(dynamic v, int def) {
      if (v is num) return v.toInt();
      return int.tryParse(v?.toString() ?? '') ?? def;
    }

    final page = parseInt(json['page'], 1);
    final perPage = parseInt(json['per_page'], 50);
    final total = parseInt(json['total'], 0);
    final totalPages = parseInt(json['total_pages'], 1);
    final hasMore = json['has_more'] == true ||
        json['has_more'] == 1 ||
        page < totalPages;
    return ReportPagination(
      page: page,
      perPage: perPage,
      total: total,
      totalPages: totalPages,
      hasMore: hasMore,
    );
  }
}

class PaymentReportResult {
  final bool success;
  final String? message;
  final List<Map<String, dynamic>> rows;
  final int totalFrequency;
  final double totalAmount;

  const PaymentReportResult({
    this.success = true,
    this.message,
    this.rows = const [],
    this.totalFrequency = 0,
    this.totalAmount = 0.0,
  });
}

class OnhandReportResult {
  final bool success;
  final String? message;
  final List<Map<String, dynamic>> items;
  final Map<String, dynamic> summary;
  final Map<String, dynamic>? zona;
  final ReportPagination? pagination;

  const OnhandReportResult({
    this.success = false,
    this.message,
    this.items = const [],
    this.summary = const {},
    this.zona,
    this.pagination,
  });
}

class ItemTerjualReportResult {
  final bool success;
  final String? message;
  final List<Map<String, dynamic>> items;
  final Map<String, dynamic> summary;
  final ReportPagination? pagination;

  const ItemTerjualReportResult({
    this.success = false,
    this.message,
    this.items = const [],
    this.summary = const {},
    this.pagination,
  });
}

class ChannelTerjualReportResult {
  final bool success;
  final String? message;
  final List<Map<String, dynamic>> items;
  final Map<String, dynamic> summary;
  final ReportPagination? pagination;

  const ChannelTerjualReportResult({
    this.success = false,
    this.message,
    this.items = const [],
    this.summary = const {},
    this.pagination,
  });
}

class KemasanTerpakaiReportResult {
  final bool success;
  final String? message;
  final List<Map<String, dynamic>> items;
  final Map<String, dynamic> summary;
  final ReportPagination? pagination;

  const KemasanTerpakaiReportResult({
    this.success = false,
    this.message,
    this.items = const [],
    this.summary = const {},
    this.pagination,
  });
}

class ReportService {
  static ReportPagination? _parsePagination(Map<String, dynamic> data) {
    final raw = data['pagination'];
    if (raw is Map) {
      return ReportPagination.fromJson(Map<String, dynamic>.from(raw));
    }
    return null;
  }

  // ============================================================
  // GET ONHAND REPORT — Laporan stok produk onhand per store / agregasi
  // RPC: POST /penjualan.php (action: getOnhand)
  // ============================================================
  static Future<OnhandReportResult> getOnhandReport({
    int? storeId,
    int? page,
    int? perPage,
    Dio? dioOverride,
  }) async {
    final dio = dioOverride ?? ApiService.getDio();
    dynamic responseData;

    try {
      final response = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'getOnhand',
          'store_id': (storeId ?? 0).toString(),
          if (page != null && page > 0) 'page': page.toString(),
          if (perPage != null && perPage > 0) 'per_page': perPage.toString(),
        }),
      );
      responseData = response.data;
    } catch (_) {
      return const OnhandReportResult(
        success: false,
        message: 'Gagal terhubung ke server',
      );
    }

    final data = _parseResponse(responseData);
    final isSuccess = data['success'] == true ||
        data['success'] == 1 ||
        data['success'] == 'true';

    if (isSuccess) {
      final payload = (data['data'] is Map<String, dynamic>)
          ? data['data'] as Map<String, dynamic>
          : data;

      final rawItems = payload['items'] ?? payload['data'] ?? [];
      final List<Map<String, dynamic>> items = [];
      if (rawItems is List) {
        for (final item in rawItems) {
          if (item is Map) {
            items.add(Map<String, dynamic>.from(item));
          }
        }
      }

      final summary = (payload['summary'] is Map)
          ? Map<String, dynamic>.from(payload['summary'])
          : <String, dynamic>{};

      final zona = (payload['zona'] is Map)
          ? Map<String, dynamic>.from(payload['zona'] as Map)
          : null;

      return OnhandReportResult(
        success: true,
        items: items,
        summary: summary,
        zona: zona,
        pagination: _parsePagination(data),
      );
    }

    return OnhandReportResult(
      success: false,
      message: data['message']?.toString() ?? 'Gagal memuat data onhand',
    );
  }

  // ============================================================
  // GET ITEM TERJUAL REPORT — Rekap item terjual per rentang tanggal
  // RPC: POST /penjualan.php (action: getItemTerjual)
  // ============================================================
  static Future<ItemTerjualReportResult> getItemTerjualReport({
    int? storeId,
    required String startDate,
    required String endDate,
    int? page,
    int? perPage,
    Dio? dioOverride,
  }) async {
    final dio = dioOverride ?? ApiService.getDio();
    dynamic responseData;

    try {
      final response = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'getItemTerjual',
          'store_id': (storeId ?? 0).toString(),
          'start_date': startDate,
          'end_date': endDate,
          if (page != null && page > 0) 'page': page.toString(),
          if (perPage != null && perPage > 0) 'per_page': perPage.toString(),
        }),
      );
      responseData = response.data;
    } catch (_) {
      return const ItemTerjualReportResult(
        success: false,
        message: 'Gagal terhubung ke server',
      );
    }

    final data = _parseResponse(responseData);
    final isSuccess = data['success'] == true ||
        data['success'] == 1 ||
        data['success'] == 'true';

    if (isSuccess) {
      final payload = (data['data'] is Map<String, dynamic>)
          ? data['data'] as Map<String, dynamic>
          : data;

      final rawItems = payload['items'] ?? payload['data'] ?? [];
      final List<Map<String, dynamic>> items = [];
      if (rawItems is List) {
        for (final item in rawItems) {
          if (item is Map) {
            items.add(Map<String, dynamic>.from(item));
          }
        }
      }

      final summary = (payload['summary'] is Map)
          ? Map<String, dynamic>.from(payload['summary'])
          : <String, dynamic>{};

      return ItemTerjualReportResult(
        success: true,
        items: items,
        summary: summary,
        pagination: _parsePagination(data),
      );
    }

    return ItemTerjualReportResult(
      success: false,
      message: data['message']?.toString() ?? 'Gagal memuat data item terjual',
    );
  }

  // ============================================================
  // GET CHANNEL TERJUAL REPORT — Rekap transaksi & nominal per channel
  // RPC: POST /penjualan.php (action: getChannelTerjual)
  // ============================================================
  static Future<ChannelTerjualReportResult> getChannelTerjualReport({
    int? storeId,
    required String startDate,
    required String endDate,
    int? page,
    int? perPage,
    Dio? dioOverride,
  }) async {
    final dio = dioOverride ?? ApiService.getDio();
    dynamic responseData;

    try {
      final response = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'getChannelTerjual',
          'store_id': (storeId ?? 0).toString(),
          'start_date': startDate,
          'end_date': endDate,
          if (page != null && page > 0) 'page': page.toString(),
          if (perPage != null && perPage > 0) 'per_page': perPage.toString(),
        }),
      );
      responseData = response.data;
    } catch (_) {
      return const ChannelTerjualReportResult(
        success: false,
        message: 'Gagal terhubung ke server',
      );
    }

    final data = _parseResponse(responseData);
    final isSuccess = data['success'] == true ||
        data['success'] == 1 ||
        data['success'] == 'true';

    if (isSuccess) {
      final payload = (data['data'] is Map<String, dynamic>)
          ? data['data'] as Map<String, dynamic>
          : data;

      final rawItems = payload['items'] ?? payload['data'] ?? [];
      final List<Map<String, dynamic>> items = [];
      if (rawItems is List) {
        for (final item in rawItems) {
          if (item is Map) {
            items.add(Map<String, dynamic>.from(item));
          }
        }
      }

      final summary = (payload['summary'] is Map)
          ? Map<String, dynamic>.from(payload['summary'])
          : <String, dynamic>{};

      return ChannelTerjualReportResult(
        success: true,
        items: items,
        summary: summary,
        pagination: _parsePagination(data),
      );
    }

    return ChannelTerjualReportResult(
      success: false,
      message: data['message']?.toString() ?? 'Gagal memuat data channel terjual',
    );
  }

  // ============================================================
  // GET KEMASAN TERPAKAI REPORT — Rekap penggunaan box/kemasan
  // (tr_invoice_kemasan) per rentang tanggal
  // RPC: POST /penjualan.php (action: getKemasanTerpakai)
  // ============================================================
  static Future<KemasanTerpakaiReportResult> getKemasanTerpakaiReport({
    int? storeId,
    required String startDate,
    required String endDate,
  }) async {
    final dio = ApiService.getDio();
    dynamic responseData;

    try {
      final response = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'getKemasanTerpakai',
          'store_id': (storeId ?? 0).toString(),
          'start_date': startDate,
          'end_date': endDate,
        }),
      );
      responseData = response.data;
    } catch (_) {
      return const KemasanTerpakaiReportResult(
        success: false,
        message: 'Gagal terhubung ke server',
      );
    }

    final data = _parseResponse(responseData);
    final isSuccess = data['success'] == true ||
        data['success'] == 1 ||
        data['success'] == 'true';

    if (isSuccess) {
      final payload = (data['data'] is Map<String, dynamic>)
          ? data['data'] as Map<String, dynamic>
          : data;

      final rawItems = payload['items'] ?? payload['data'] ?? [];
      final List<Map<String, dynamic>> items = [];
      if (rawItems is List) {
        for (final item in rawItems) {
          if (item is Map) {
            items.add(Map<String, dynamic>.from(item));
          }
        }
      }

      final summary = (payload['summary'] is Map)
          ? Map<String, dynamic>.from(payload['summary'])
          : <String, dynamic>{};

      return KemasanTerpakaiReportResult(
        success: true,
        items: items,
        summary: summary,
      );
    }

    return KemasanTerpakaiReportResult(
      success: false,
      message:
          data['message']?.toString() ?? 'Gagal memuat penggunaan box',
    );
  }

  // ============================================================
  // GET PAYMENT REPORT — Rekap pembayaran per metode transaksi
  // RPC: POST /penjualan.php (action: getLaporanPembayaran)
  // ============================================================
  static Future<PaymentReportResult> getPaymentReport({
    String? storeIds,
    int? storeId,
    required String startDate,
    required String endDate,
    Dio? dioOverride,
  }) async {
    final targetStoreIds = (storeIds != null && storeIds.isNotEmpty)
        ? storeIds
        : (storeId != null && storeId > 0 ? storeId.toString() : '');

    if (targetStoreIds.isEmpty) {
      return const PaymentReportResult(
        success: false,
        message: 'Tidak ada outlet yang dapat diakses',
      );
    }

    final dio = dioOverride ?? ApiService.getDio();
    dynamic responseData;

    try {
      final response = await dio.post(
        '/penjualan.php',
        data: FormData.fromMap({
          'action': 'getLaporanPembayaran',
          'store_ids': targetStoreIds,
          'start_date': startDate,
          'end_date': endDate,
        }),
      );
      responseData = response.data;
    } catch (_) {
      return const PaymentReportResult(
        success: false,
        message: 'Gagal terhubung ke server',
      );
    }

    // 3. Parse response data (baik Map maupun String JSON)
    final data = _parseResponse(responseData);
    final isSuccess = data['success'] == true ||
        data['success'] == 1 ||
        data['success'] == 'true';

    if (isSuccess) {
      final payload = (data['data'] is Map<String, dynamic>)
          ? data['data'] as Map<String, dynamic>
          : data;

      final dynamic rawRows =
          payload['rows'] ?? payload['data'] ?? data['rows'];
      final List<Map<String, dynamic>> rowsList = [];
      int freq = 0;
      double amt = 0.0;

      if (rawRows is List) {
        for (final item in rawRows) {
          if (item is Map) {
            final m = Map<String, dynamic>.from(item);
            final nama =
                (m['nama'] ?? m['cara_bayar'] ?? m['payment_method'] ?? '-')
                    .toString();
            final jumlah =
                _parseNum(m['jumlah'] ?? m['qty'] ?? m['frequency']).toInt();
            final total = _parseNum(m['total'] ?? m['amount']);

            freq += jumlah;
            amt += total;

            rowsList.add({
              'nama': nama,
              'jumlah': jumlah,
              'total': total,
            });
          }
        }
      }

      // Urutkan terbesar berdasarkan total nominal transaksi
      rowsList.sort(
          (a, b) => _parseNum(b['total']).compareTo(_parseNum(a['total'])));

      return PaymentReportResult(
        success: true,
        rows: rowsList,
        totalFrequency: payload['total_frequency'] != null
            ? _parseNum(payload['total_frequency']).toInt()
            : freq,
        totalAmount: payload['total_amount'] != null
            ? _parseNum(payload['total_amount'])
            : amt,
      );
    }

    return PaymentReportResult(
      success: false,
      message: data['message']?.toString() ?? 'Gagal memuat laporan pembayaran',
    );
  }

  // ── Helper parsing angka & response ────────────────────────
  static double _parseNum(dynamic v) {
    if (v == null) return 0.0;
    if (v is num) return v.toDouble();
    return double.tryParse(v.toString()) ?? 0.0;
  }

  static Map<String, dynamic> _parseResponse(dynamic rawData) {
    if (rawData is Map<String, dynamic>) {
      return rawData;
    } else if (rawData is String && rawData.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(rawData);
        if (decoded is Map<String, dynamic>) {
          return decoded;
        }
      } catch (_) {}
    }
    return {};
  }
}
