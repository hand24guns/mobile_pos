import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/cart_item.dart';

class PenjualanState {
  final String number;
  final int storeID;
  final String storeName;
  final int organisasiID;
  final int? dimZonaId;
  final String zonaKode;
  final String zonaNama;
  final String deviceCode;
  final bool offlineFirstEnabled;
  final int salesTipeID;
  final int? memberID;
  final String memberNama;
  final String memberEmail;
  final List<CartItem> items;
  final double gross;
  final double diskon;
  final double total;
  final double dpp;
  final double pajak;
  final int caraBayarID;
  final double nominalBayar;
  final String returSource;

  // Konfigurasi loyalty store aktif (dipertahankan saat reset transaksi)
  final bool loyaltyActive;
  final bool loyaltyCanEarn;
  final bool loyaltyCanRedeem;
  final double loyaltyEarnNominal;
  final double loyaltyRedeemValue;

  // Status & input loyalty pada transaksi berjalan
  final int redeemPoints;
  final double redeemDiscount;
  final int memberPoints;
  final int maxRedeemPoints;
  final double maxRedeemNominal;
  final int estimatedEarnPoints;
  final bool canRedeemNow;
  final String loyaltyBlockReason;
  final String loyaltyPolicyNote;

  PenjualanState({
    this.number = '',
    this.storeID = 0,
    this.storeName = '',
    this.organisasiID = 0,
    this.dimZonaId,
    this.zonaKode = '',
    this.zonaNama = '',
    this.deviceCode = '',
    this.offlineFirstEnabled = false,
    this.salesTipeID = 1,
    this.memberID,
    this.memberNama = '',
    this.memberEmail = '',
    this.items = const [],
    this.gross = 0,
    this.diskon = 0,
    this.total = 0,
    this.dpp = 0,
    this.pajak = 0,
    this.caraBayarID = 0,
    this.nominalBayar = 0,
    this.returSource = '',
    this.loyaltyActive = false,
    this.loyaltyCanEarn = false,
    this.loyaltyCanRedeem = false,
    this.loyaltyEarnNominal = 0,
    this.loyaltyRedeemValue = 0,
    this.redeemPoints = 0,
    this.redeemDiscount = 0,
    this.memberPoints = 0,
    this.maxRedeemPoints = 0,
    this.maxRedeemNominal = 0,
    this.estimatedEarnPoints = 0,
    this.canRedeemNow = false,
    this.loyaltyBlockReason = '',
    this.loyaltyPolicyNote = '',
  });

  PenjualanState copyWith({
    String? number,
    int? storeID,
    String? storeName,
    int? organisasiID,
    int? dimZonaId,
    bool clearDimZonaId = false,
    String? zonaKode,
    String? zonaNama,
    String? deviceCode,
    bool? offlineFirstEnabled,
    int? salesTipeID,
    int? memberID,
    String? memberNama,
    String? memberEmail,
    List<CartItem>? items,
    double? gross,
    double? diskon,
    double? total,
    double? dpp,
    double? pajak,
    int? caraBayarID,
    double? nominalBayar,
    String? returSource,
    bool? loyaltyActive,
    bool? loyaltyCanEarn,
    bool? loyaltyCanRedeem,
    double? loyaltyEarnNominal,
    double? loyaltyRedeemValue,
    int? redeemPoints,
    double? redeemDiscount,
    int? memberPoints,
    int? maxRedeemPoints,
    double? maxRedeemNominal,
    int? estimatedEarnPoints,
    bool? canRedeemNow,
    String? loyaltyBlockReason,
    String? loyaltyPolicyNote,
  }) {
    return PenjualanState(
      number: number ?? this.number,
      storeID: storeID ?? this.storeID,
      storeName: storeName ?? this.storeName,
      organisasiID: organisasiID ?? this.organisasiID,
      dimZonaId: clearDimZonaId ? null : (dimZonaId ?? this.dimZonaId),
      zonaKode: zonaKode ?? this.zonaKode,
      zonaNama: zonaNama ?? this.zonaNama,
      deviceCode: deviceCode ?? this.deviceCode,
      offlineFirstEnabled: offlineFirstEnabled ?? this.offlineFirstEnabled,
      salesTipeID: salesTipeID ?? this.salesTipeID,
      memberID: memberID ?? this.memberID,
      memberNama: memberNama ?? this.memberNama,
      memberEmail: memberEmail ?? this.memberEmail,
      items: items ?? this.items,
      gross: gross ?? this.gross,
      diskon: diskon ?? this.diskon,
      total: total ?? this.total,
      dpp: dpp ?? this.dpp,
      pajak: pajak ?? this.pajak,
      caraBayarID: caraBayarID ?? this.caraBayarID,
      nominalBayar: nominalBayar ?? this.nominalBayar,
      returSource: returSource ?? this.returSource,
      loyaltyActive: loyaltyActive ?? this.loyaltyActive,
      loyaltyCanEarn: loyaltyCanEarn ?? this.loyaltyCanEarn,
      loyaltyCanRedeem: loyaltyCanRedeem ?? this.loyaltyCanRedeem,
      loyaltyEarnNominal: loyaltyEarnNominal ?? this.loyaltyEarnNominal,
      loyaltyRedeemValue: loyaltyRedeemValue ?? this.loyaltyRedeemValue,
      redeemPoints: redeemPoints ?? this.redeemPoints,
      redeemDiscount: redeemDiscount ?? this.redeemDiscount,
      memberPoints: memberPoints ?? this.memberPoints,
      maxRedeemPoints: maxRedeemPoints ?? this.maxRedeemPoints,
      maxRedeemNominal: maxRedeemNominal ?? this.maxRedeemNominal,
      estimatedEarnPoints: estimatedEarnPoints ?? this.estimatedEarnPoints,
      canRedeemNow: canRedeemNow ?? this.canRedeemNow,
      loyaltyBlockReason: loyaltyBlockReason ?? this.loyaltyBlockReason,
      loyaltyPolicyNote: loyaltyPolicyNote ?? this.loyaltyPolicyNote,
    );
  }
}

class PenjualanNotifier extends StateNotifier<PenjualanState> {
  PenjualanNotifier() : super(PenjualanState());

  static bool _parseBool(dynamic v) =>
      v == true || v == 1 || v == '1' || v == 'true';

  static int _parseInt(dynamic v) =>
      v is num ? v.toInt() : (int.tryParse(v?.toString() ?? '') ?? 0);

  static double _parseDouble(dynamic v) =>
      v is num
          ? v.toDouble()
          : (double.tryParse((v?.toString() ?? '').replaceAll(',', '')) ?? 0);

  void setInitialData({
    required String number,
    required int storeID,
    required String storeName,
    required int organisasiID,
    required int salesTipeID,
    int? dimZonaId,
    String? zonaKode,
    String? zonaNama,
    bool updateZona = false,
  }) {
    final normalizedZonaId =
        (dimZonaId != null && dimZonaId > 0) ? dimZonaId : null;
    state = state.copyWith(
      number: number,
      storeID: storeID,
      storeName: storeName,
      organisasiID: organisasiID,
      salesTipeID: salesTipeID,
      dimZonaId: updateZona ? normalizedZonaId : null,
      clearDimZonaId: updateZona && normalizedZonaId == null,
      zonaKode: updateZona ? (zonaKode ?? '').trim() : null,
      zonaNama: updateZona ? (zonaNama ?? '').trim() : null,
    );
  }

  void setStoreZona({
    int? dimZonaId,
    String zonaKode = '',
    String zonaNama = '',
  }) {
    final normalizedZonaId =
        (dimZonaId != null && dimZonaId > 0) ? dimZonaId : null;
    state = state.copyWith(
      dimZonaId: normalizedZonaId,
      clearDimZonaId: normalizedZonaId == null,
      zonaKode: zonaKode.trim(),
      zonaNama: zonaNama.trim(),
    );
  }

  void setDeviceConfig({
    required String deviceCode,
    required bool offlineFirstEnabled,
  }) {
    state = state.copyWith(
      deviceCode: deviceCode.trim().toUpperCase(),
      offlineFirstEnabled: offlineFirstEnabled,
    );
  }

  void setNumber(String number) {
    state = state.copyWith(number: number);
  }

  void setLoyaltyConfig(Map<String, dynamic>? config) {
    if (config == null || config.isEmpty) {
      state = state.copyWith(
        loyaltyActive: false,
        loyaltyCanEarn: false,
        loyaltyCanRedeem: false,
        loyaltyEarnNominal: 0,
        loyaltyRedeemValue: 0,
        redeemPoints: 0,
        redeemDiscount: 0,
        memberPoints: 0,
        maxRedeemPoints: 0,
        maxRedeemNominal: 0,
        estimatedEarnPoints: 0,
        canRedeemNow: false,
        loyaltyBlockReason: '',
        loyaltyPolicyNote: '',
      );
      return;
    }

    final isActive = _parseBool(config['is_active']);
    final canEarn = isActive && _parseBool(config['can_earn']);
    final canRedeem = isActive &&
        (_parseBool(config['can_redeem']) ||
            _parseBool(config['redeem_enabled_in_setting']));
    final earnNominal = _parseDouble(config['earn_nominal_per_point']);
    final redeemVal = _parseDouble(config['redeem_value_per_point']);

    state = state.copyWith(
      loyaltyActive: isActive,
      loyaltyCanEarn: canEarn,
      loyaltyCanRedeem: canRedeem,
      loyaltyEarnNominal: earnNominal,
      loyaltyRedeemValue: redeemVal,
    );

    if (!isActive) {
      clearTransactionLoyalty();
    }
  }

  void setRedeemPoints(int points) {
    final safePts = points < 0 ? 0 : points;
    state = state.copyWith(
      redeemPoints: safePts,
      redeemDiscount:
          safePts == 0 ? 0 : safePts * state.loyaltyRedeemValue,
    );
  }

  void clearTransactionLoyalty() {
    state = state.copyWith(
      redeemPoints: 0,
      redeemDiscount: 0,
      memberPoints: 0,
      maxRedeemPoints: 0,
      maxRedeemNominal: 0,
      estimatedEarnPoints: 0,
      canRedeemNow: false,
      loyaltyBlockReason: '',
      loyaltyPolicyNote: '',
    );
  }

  void updateLoyaltyStatus(Map<String, dynamic>? loyaltyJson) {
    if (loyaltyJson == null || loyaltyJson.isEmpty) {
      if (!state.loyaltyActive) {
        clearTransactionLoyalty();
      }
      return;
    }

    final isActive = _parseBool(loyaltyJson['is_active']);
    final bpId = _parseInt(loyaltyJson['bp_id']);
    final isRetur = _parseBool(loyaltyJson['is_retur']);
    final blockReason =
        (loyaltyJson['redeem_block_reason'] ?? '').toString().trim();

    final canEarnCfg = loyaltyJson.containsKey('can_earn')
        ? (isActive && _parseBool(loyaltyJson['can_earn']))
        : state.loyaltyCanEarn;
    final canRedeemCfg = loyaltyJson.containsKey('redeem_enabled_in_setting')
        ? (isActive && _parseBool(loyaltyJson['redeem_enabled_in_setting']))
        : state.loyaltyCanRedeem;
    final earnNomCfg = loyaltyJson.containsKey('earn_nominal_per_point')
        ? _parseDouble(loyaltyJson['earn_nominal_per_point'])
        : state.loyaltyEarnNominal;
    final redeemValCfg = loyaltyJson.containsKey('redeem_value_per_point')
        ? _parseDouble(loyaltyJson['redeem_value_per_point'])
        : state.loyaltyRedeemValue;

    if (!isActive || bpId <= 0 || isRetur) {
      state = state.copyWith(
        loyaltyActive: isActive,
        loyaltyCanEarn: canEarnCfg,
        loyaltyCanRedeem: canRedeemCfg,
        loyaltyEarnNominal: earnNomCfg,
        loyaltyRedeemValue: redeemValCfg,
        redeemPoints: 0,
        redeemDiscount: 0,
        memberPoints: 0,
        maxRedeemPoints: 0,
        maxRedeemNominal: 0,
        estimatedEarnPoints: 0,
        canRedeemNow: false,
        loyaltyBlockReason: blockReason,
        loyaltyPolicyNote: '',
      );
      return;
    }

    final memberPts = _parseInt(loyaltyJson['member_points']);
    final redeemPts = _parseInt(loyaltyJson['redeem_points']);
    final redeemDisc = _parseDouble(loyaltyJson['redeem_discount']);
    final maxPts = _parseInt(loyaltyJson['max_redeem_points']);
    final maxNom = _parseDouble(loyaltyJson['max_redeem_nominal']);
    final estEarn = _parseInt(loyaltyJson['points_earned']);
    final canRedeemNow = _parseBool(loyaltyJson['can_redeem']) && maxPts > 0;
    final policyNote =
        (loyaltyJson['redeem_policy_note'] ?? '').toString().trim();

    state = state.copyWith(
      loyaltyActive: isActive,
      loyaltyCanEarn: canEarnCfg,
      loyaltyCanRedeem: canRedeemCfg,
      loyaltyEarnNominal: earnNomCfg,
      loyaltyRedeemValue: redeemValCfg,
      redeemPoints: redeemPts,
      redeemDiscount: redeemDisc,
      memberPoints: memberPts,
      maxRedeemPoints: maxPts,
      maxRedeemNominal: maxNom,
      estimatedEarnPoints: estEarn,
      canRedeemNow: canRedeemNow,
      loyaltyBlockReason: blockReason,
      loyaltyPolicyNote: policyNote,
    );
  }

  void setMember(
    int? memberID,
    String memberNama, {
    String memberEmail = '',
    int initialPoints = 0,
  }) {
    final bool isSameMember = memberID != null && memberID == state.memberID;
    state = PenjualanState(
      number: state.number,
      storeID: state.storeID,
      storeName: state.storeName,
      organisasiID: state.organisasiID,
      dimZonaId: state.dimZonaId,
      zonaKode: state.zonaKode,
      zonaNama: state.zonaNama,
      deviceCode: state.deviceCode,
      offlineFirstEnabled: state.offlineFirstEnabled,
      salesTipeID: state.salesTipeID,
      memberID: memberID,
      memberNama: memberNama,
      memberEmail: memberEmail,
      items: state.items,
      gross: state.gross,
      diskon: state.diskon,
      total: state.total,
      dpp: state.dpp,
      pajak: state.pajak,
      caraBayarID: state.caraBayarID,
      nominalBayar: state.nominalBayar,
      returSource: state.returSource,
      loyaltyActive: state.loyaltyActive,
      loyaltyCanEarn: state.loyaltyCanEarn,
      loyaltyCanRedeem: state.loyaltyCanRedeem,
      loyaltyEarnNominal: state.loyaltyEarnNominal,
      loyaltyRedeemValue: state.loyaltyRedeemValue,
      // Reset redeem & loyalty transaksi bila member berganti atau dihapus
      redeemPoints: isSameMember ? state.redeemPoints : 0,
      redeemDiscount: isSameMember ? state.redeemDiscount : 0,
      memberPoints: memberID != null
          ? (isSameMember ? state.memberPoints : initialPoints)
          : 0,
      maxRedeemPoints: isSameMember ? state.maxRedeemPoints : 0,
      maxRedeemNominal: isSameMember ? state.maxRedeemNominal : 0,
      estimatedEarnPoints: isSameMember ? state.estimatedEarnPoints : 0,
      canRedeemNow: isSameMember ? state.canRedeemNow : false,
      loyaltyBlockReason: isSameMember ? state.loyaltyBlockReason : '',
      loyaltyPolicyNote: isSameMember ? state.loyaltyPolicyNote : '',
    );
  }

  void setSalesTipe(int salesTipeID) {
    state = state.copyWith(salesTipeID: salesTipeID);
  }

  void setCaraBayar(int caraBayarID) {
    state = state.copyWith(caraBayarID: caraBayarID);
  }

  void setNominalBayar(double nominal) {
    state = state.copyWith(nominalBayar: nominal);
  }

  void updateItems(List<CartItem> items) {
    double gross = 0;
    double diskon = 0;
    double total = 0;

    for (var item in items) {
      gross += item.gross;
      diskon += item.gross - item.subtotal;
      total += item.subtotal;
    }

    state = state.copyWith(
      items: items,
      gross: gross,
      diskon: diskon,
      total: total,
    );
  }

  void updateSummary({
    required double gross,
    required double diskon,
    required double total,
    required double dpp,
    required double pajak,
  }) {
    state = state.copyWith(
      gross: gross,
      diskon: diskon,
      total: total,
      dpp: dpp,
      pajak: pajak,
    );
  }

  void reset({bool preserveLoyaltyConfig = true}) {
    if (preserveLoyaltyConfig) {
      state = PenjualanState(
        dimZonaId: state.dimZonaId,
        zonaKode: state.zonaKode,
        zonaNama: state.zonaNama,
        deviceCode: state.deviceCode,
        offlineFirstEnabled: state.offlineFirstEnabled,
        loyaltyActive: state.loyaltyActive,
        loyaltyCanEarn: state.loyaltyCanEarn,
        loyaltyCanRedeem: state.loyaltyCanRedeem,
        loyaltyEarnNominal: state.loyaltyEarnNominal,
        loyaltyRedeemValue: state.loyaltyRedeemValue,
      );
    } else {
      state = PenjualanState();
    }
  }

  void setReturSource(String source) {
    if (source.isNotEmpty) {
      state = state.copyWith(
        returSource: source,
        redeemPoints: 0,
        redeemDiscount: 0,
        maxRedeemPoints: 0,
        maxRedeemNominal: 0,
        estimatedEarnPoints: 0,
        canRedeemNow: false,
      );
    } else {
      state = state.copyWith(returSource: source);
    }
  }
}

final penjualanProvider =
    StateNotifierProvider<PenjualanNotifier, PenjualanState>(
  (ref) => PenjualanNotifier(),
);
