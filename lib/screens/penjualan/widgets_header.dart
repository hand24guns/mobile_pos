// AUTO-SPLIT FROM penjualan_screen.dart — bagian: Header full & compact (store info, channel, member, sku search).
// Berisi method/widget yang dipindah ke extension agar file utama lebih ringkas.
// Behavior identik dengan versi monolitik sebelumnya.
part of 'penjualan_screen.dart';

extension PenjualanHeaderWidgetsX on _PenjualanScreenState {
  // ============================================================
  // HANDLER GANTI CHANNEL — dipakai baik oleh header full maupun
  // compact. Dibungkus _runCartMutation supaya tombol Pending/Bayar
  // otomatis ter-disable selama recalculateChannel berjalan —
  // mencegah kasir simpan pending dengan harga channel lama kalau
  // keburu pencet Pending sebelum harga baru selesai ter-update
  // di server.
  // ============================================================
  Future<void> _onChannelChanged(int? val) async {
    if (_isCartLockedByUnverifiedCheckout) {
      _showUnverifiedLockReminder();
      return;
    }
    if (val == null) return;
    final stateBefore = ref.read(penjualanProvider);
    final prevSalesTipeId = stateBefore.salesTipeID;
    if (val == prevSalesTipeId) return;

    if (_isOfflineFirstMode) {
      ref.read(penjualanProvider.notifier).setSalesTipe(val);
      await _runCartMutation(() async {
        final localRes = await LocalCartRepository.changeChannel(
          storeId: stateBefore.storeID,
          organisasiId: stateBefore.organisasiID,
          salesTipeId: val,
        );
        if (localRes.snapshot != null) {
          _applyLocalSnapshot(localRes.snapshot!);
          if (!localRes.voucherValid && localRes.voucherReason.isNotEmpty) {
            await _showWarningAlert(
              localRes.voucherReason,
              title: 'Voucher Dilepas',
            );
          }
        }
      });
      _loadImageProducts();
      _focusSku();
      return;
    }

    // F3-2: Jangan ubah state channel secara permanen sebelum recalculateChannel
    // sukses — jika gagal, kembalikan ke channel lama agar UI & server konsisten.
    if (stateBefore.items.isNotEmpty) {
      bool updatedOk = false;
      await _runCartMutation(() async {
        try {
          final chRes = await CartService.recalculateChannel(
            number: stateBefore.number,
            salesTipeId: val,
            storeId: stateBefore.storeID,
            organisasiId: stateBefore.organisasiID,
            deviceToken: _deviceToken,
            voucher: _activeVoucher,
            memberId: stateBefore.memberID ?? 0,
          );
          if (!PaymentParsing.isSuccessFlag(chRes['success'])) {
            await _showErrorAlert(
              chRes['message']?.toString().isNotEmpty == true
                  ? chRes['message'].toString()
                  : 'Gagal update harga channel — channel sebelumnya dipertahankan.',
              title: 'Gagal Ganti Channel',
            );
            return;
          }
          ref.read(penjualanProvider.notifier).setSalesTipe(val);
          final updatedState = ref.read(penjualanProvider);
          final voucherWarning = await _syncVoucherAfterMutation(
            chRes,
            updatedState,
            forceRecalculate: !chRes.containsKey('voucher_valid') &&
                (_activeVoucher.isNotEmpty || (updatedState.memberID ?? 0) > 0),
          );
          await _refreshFromApi();
          final finalWarning = voucherWarning ?? _clearVoucherIfNoPaidItems();
          if (finalWarning != null) {
            await _showWarningAlert(finalWarning, title: 'Voucher Dilepas');
          }
          updatedOk = true;
        } catch (_) {
          ref.read(penjualanProvider.notifier).setSalesTipe(prevSalesTipeId);
          await _showErrorAlert(
            'Gagal update harga channel — channel sebelumnya dipertahankan.',
            title: 'Gagal Ganti Channel',
          );
        }
      });
      if (!updatedOk) {
        _focusSku();
        return;
      }
    } else {
      ref.read(penjualanProvider.notifier).setSalesTipe(val);
    }
    _loadImageProducts();
    _focusSku();
  }

  // ============================================================
  // HANDLER MEMBER (search, select, clear) — berbagi logika antara
  // header full & compact. Selalu memicu recalculate + refreshFromApi
  // agar diskon grup member, voucher, saldo loyalty & estimasi earn
  // langsung tersinkronisasi dari server.
  // ============================================================
  Future<void> _onMemberCleared() async {
    if (_isCartLockedByUnverifiedCheckout) {
      _showUnverifiedLockReminder();
      return;
    }
    final stateBefore = ref.read(penjualanProvider);
    final prevMemberId = stateBefore.memberID;
    final prevMemberNama = stateBefore.memberNama;
    final prevMemberEmail = stateBefore.memberEmail;
    final prevMemberPoints = stateBefore.memberPoints;
    final prevMemberText = _memberController.text;

    if (_isOfflineFirstMode) {
      _memberController.clear();
      ref.read(penjualanProvider.notifier).setMember(null, '');
      await _runCartMutation(() async {
        final localRes = await LocalCartRepository.setMember(
          storeId: stateBefore.storeID,
          organisasiId: stateBefore.organisasiID,
          salesTipeId: stateBefore.salesTipeID,
          memberId: null,
        );
        if (localRes.snapshot != null) {
          _applyLocalSnapshot(localRes.snapshot!);
          if (!localRes.voucherValid && localRes.voucherReason.isNotEmpty) {
            await _showWarningAlert(
              localRes.voucherReason,
              title: 'Voucher Dilepas',
            );
          }
        }
      });
      _focusSku();
      return;
    }

    // F3-2: Jalankan recalculate dulu saat ada item sebelum commit perubahan member
    if (stateBefore.items.isNotEmpty || stateBefore.loyaltyActive) {
      await _runCartMutation(() async {
        String? voucherWarning;
        if (stateBefore.items.isNotEmpty) {
          final recalcRes = await CartService.recalculate(
            number: stateBefore.number,
            storeId: stateBefore.storeID,
            organisasiId: stateBefore.organisasiID,
            memberId: 0,
            voucher: _activeVoucher,
            deviceToken: _deviceToken,
            salesTipeId: stateBefore.salesTipeID,
          );
          if (!PaymentParsing.isSuccessFlag(recalcRes['success'])) {
            await _showErrorAlert(
              recalcRes['message']?.toString().isNotEmpty == true
                  ? recalcRes['message'].toString()
                  : 'Gagal menghapus member dari keranjang. Member sebelumnya dipertahankan.',
              title: 'Gagal Hapus Member',
            );
            return;
          }
          voucherWarning = _consumeVoucherValidResult(recalcRes);
        }
        _memberController.clear();
        ref.read(penjualanProvider.notifier).setMember(null, '');
        final refreshed = await _refreshFromApi();
        if (!refreshed && stateBefore.items.isEmpty) {
          _memberController.text = prevMemberText;
          ref.read(penjualanProvider.notifier).setMember(
                prevMemberId,
                prevMemberNama,
                memberEmail: prevMemberEmail,
                initialPoints: prevMemberPoints,
              );
          return;
        }
        final finalWarning = voucherWarning ?? _clearVoucherIfNoPaidItems();
        if (finalWarning != null) {
          await _showWarningAlert(finalWarning, title: 'Voucher Dilepas');
        }
      });
    } else {
      _memberController.clear();
      ref.read(penjualanProvider.notifier).setMember(null, '');
    }
    _focusSku();
  }

  Future<void> _onMemberSelected(Map<String, dynamic> m) async {
    if (_isCartLockedByUnverifiedCheckout) {
      _showUnverifiedLockReminder();
      return;
    }
    final id = PaymentParsing.parseIntSafe(m['dim_bp_id']);
    if (id <= 0) return;
    final nama = (m['nama'] ?? '').toString();
    final telp = (m['telp'] ?? '').toString();
    final emailMasked =
        (m['email_masked'] ?? m['email'] ?? '').toString().trim();
    final pts = (m['point'] as num?)?.toInt() ?? 0;

    final stateBefore = ref.read(penjualanProvider);
    if (_isOfflineFirstMode) {
      _memberController.text = '$nama - $telp';
      ref.read(penjualanProvider.notifier).setMember(
            id,
            nama,
            memberEmail: emailMasked,
            initialPoints: pts,
          );
      await _runCartMutation(() async {
        final localRes = await LocalCartRepository.setMember(
          storeId: stateBefore.storeID,
          organisasiId: stateBefore.organisasiID,
          salesTipeId: stateBefore.salesTipeID,
          memberId: id,
          nama: nama,
          telp: telp,
          email: (m['email'] ?? emailMasked).toString(),
          diskonGrupBpOverride: (m['diskon_grupbp'] as num?)?.toDouble(),
          activePointOverride: pts,
        );
        if (localRes.snapshot != null) {
          _applyLocalSnapshot(localRes.snapshot!);
          if (!localRes.voucherValid && localRes.voucherReason.isNotEmpty) {
            await _showWarningAlert(
              localRes.voucherReason,
              title: 'Voucher Dilepas',
            );
          }
        }
      });
      _focusSku();
      return;
    }

    // F3-2: Jangan ubah state member sebelum recalculation server sukses
    if (stateBefore.items.isNotEmpty || stateBefore.loyaltyActive) {
      await _runCartMutation(() async {
        String? voucherWarning;
        if (stateBefore.items.isNotEmpty) {
          final recalcRes = await CartService.recalculate(
            number: stateBefore.number,
            storeId: stateBefore.storeID,
            organisasiId: stateBefore.organisasiID,
            memberId: id,
            voucher: _activeVoucher,
            deviceToken: _deviceToken,
            salesTipeId: stateBefore.salesTipeID,
          );
          if (!PaymentParsing.isSuccessFlag(recalcRes['success'])) {
            await _showErrorAlert(
              recalcRes['message']?.toString().isNotEmpty == true
                  ? recalcRes['message'].toString()
                  : 'Gagal menerapkan diskon member. Coba pilih member lagi.',
              title: 'Gagal Pilih Member',
            );
            return;
          }
          voucherWarning = _consumeVoucherValidResult(recalcRes);
        }
        _memberController.text = '$nama - $telp';
        ref.read(penjualanProvider.notifier).setMember(
              id,
              nama,
              memberEmail: emailMasked,
              initialPoints: pts,
            );
        await _refreshFromApi();
        final finalWarning = voucherWarning ?? _clearVoucherIfNoPaidItems();
        if (finalWarning != null) {
          await _showWarningAlert(finalWarning, title: 'Voucher Dilepas');
        }
      });
    } else {
      _memberController.text = '$nama - $telp';
      ref.read(penjualanProvider.notifier).setMember(
            id,
            nama,
            memberEmail: emailMasked,
            initialPoints: pts,
          );
    }
    _focusSku();
  }

  Future<void> _onSearchMemberSubmitted(String rawVal) async {
    final val = rawVal.trim();
    if (val.isEmpty) return;
    final state = ref.read(penjualanProvider);

    final data = _isOfflineFirstMode
        ? await LocalCartRepository.searchMembers(
            organisasiId: state.organisasiID,
            keyword: val,
            loyaltyActive: state.loyaltyActive,
          )
        : await PosDataService.searchMember(
            keyword: val,
            organisasiId: state.organisasiID,
            storeId: state.storeID,
          );
    if (data.isEmpty) {
      await _showWarningAlert(
        _isOfflineFirstMode
            ? 'Member "$val" tidak ditemukan di cache lokal.\nCoba cari dengan nama, kode, atau 4 digit terakhir nomor HP.'
            : 'Member "$val" tidak ditemukan.',
        title: 'Member Tidak Ditemukan',
      );
      return;
    }
    if (!mounted) return;

    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (_) => SafeArea(
        child: ListView.separated(
          shrinkWrap: true,
          itemCount: data.length,
          separatorBuilder: (_, __) => const Divider(height: 1),
          itemBuilder: (_, i) {
            final m = data[i];
            final showPts = m['loyalty_active'] == true ||
                m['loyalty_active'] == 1 ||
                state.loyaltyActive;
            final pts = (m['point'] as num?)?.toInt() ?? 0;
            return ListTile(
              leading: const Icon(Icons.person, color: Color(0xFF1D273B)),
              title: Text(
                (m['nama'] ?? '').toString(),
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              subtitle: Text((m['telp'] ?? '').toString()),
              trailing: showPts
                  ? Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.deepPurple.shade50,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: Colors.deepPurple.shade200),
                      ),
                      child: Text(
                        '${CurrencyFormat.format(pts)} Poin',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: Colors.deepPurple.shade700,
                        ),
                      ),
                    )
                  : null,
              onTap: () {
                Navigator.pop(context);
                _onMemberSelected(m);
              },
            );
          },
        ),
      ),
    );
  }

  // ============================================================
  // LOYALTY MEMBER BAR — tampil kompak di bawah field Member
  // hanya saat loyalty store aktif, member terpilih, dan bukan retur.
  // ============================================================
  Widget _buildLoyaltyMemberBar(PenjualanState state, {bool compact = false}) {
    if (!state.loyaltyActive ||
        state.memberID == null ||
        state.returSource.isNotEmpty) {
      return const SizedBox.shrink();
    }

    final fontSize = compact ? 10.5 : 11.5;
    final hasRedeem = state.redeemPoints > 0 && state.redeemDiscount > 0;

    String statusNote = '';
    if (!state.canRedeemNow &&
        state.items.isNotEmpty &&
        state.loyaltyCanRedeem &&
        state.loyaltyBlockReason.isNotEmpty) {
      statusNote = state.loyaltyBlockReason;
    } else if (state.loyaltyPolicyNote.isNotEmpty) {
      statusNote = state.loyaltyPolicyNote;
    } else if (!state.canRedeemNow &&
        state.memberPoints <= 0 &&
        state.loyaltyCanRedeem) {
      statusNote = 'Saldo poin masih 0.';
    }

    return Container(
      width: double.infinity,
      margin: EdgeInsets.only(top: compact ? 3 : 5),
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 6 : 8,
        vertical: compact ? 4 : 6,
      ),
      decoration: BoxDecoration(
        color: Colors.deepPurple.shade50.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.deepPurple.shade100),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Wrap(
            spacing: 6,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              // Badge Saldo Aktif
              Container(
                padding: EdgeInsets.symmetric(
                  horizontal: compact ? 6 : 7,
                  vertical: 2,
                ),
                decoration: BoxDecoration(
                  color: Colors.deepPurple.shade100,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.stars_rounded,
                      size: fontSize + 2,
                      color: Colors.deepPurple.shade800,
                    ),
                    const SizedBox(width: 3),
                    Text(
                      'Saldo: ${CurrencyFormat.format(state.memberPoints)} Poin',
                      style: TextStyle(
                        fontSize: fontSize,
                        fontWeight: FontWeight.w700,
                        color: Colors.deepPurple.shade900,
                      ),
                    ),
                  ],
                ),
              ),

              // Tombol atau chip Redeem Poin
              if (state.loyaltyCanRedeem)
                if (hasRedeem)
                  InkWell(
                    onTap: _isCartSyncing ? null : _showRedeemPointDialog,
                    borderRadius: BorderRadius.circular(10),
                    child: Container(
                      padding: const EdgeInsets.fromLTRB(7, 2, 4, 2),
                      decoration: BoxDecoration(
                        color: Colors.red.shade50,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: Colors.red.shade300),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            'Redeem: -${CurrencyFormat.format(state.redeemPoints)} Poin (Rp ${CurrencyFormat.format(state.redeemDiscount)})',
                            style: TextStyle(
                              fontSize: fontSize,
                              fontWeight: FontWeight.w600,
                              color: Colors.red.shade700,
                            ),
                          ),
                          const SizedBox(width: 3),
                          Icon(
                            Icons.edit_outlined,
                            size: fontSize + 1,
                            color: Colors.red.shade700,
                          ),
                          InkWell(
                            onTap: _isCartSyncing ? null : _clearRedeemPoints,
                            child: Padding(
                              padding: const EdgeInsets.only(left: 3, right: 2),
                              child: Icon(
                                Icons.close,
                                size: fontSize + 2,
                                color: Colors.red.shade700,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  )
                else
                  InkWell(
                    onTap: (!state.canRedeemNow || _isCartSyncing)
                        ? null
                        : _showRedeemPointDialog,
                    borderRadius: BorderRadius.circular(10),
                    child: Container(
                      padding: EdgeInsets.symmetric(
                        horizontal: compact ? 7 : 8,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: state.canRedeemNow
                            ? Colors.deepPurple
                            : Colors.grey.shade200,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        'Redeem Poin',
                        style: TextStyle(
                          fontSize: fontSize,
                          fontWeight: FontWeight.w600,
                          color: state.canRedeemNow
                              ? Colors.white
                              : Colors.grey.shade600,
                        ),
                      ),
                    ),
                  ),

              // Badge Estimasi Earn
              if (state.loyaltyCanEarn && state.items.isNotEmpty)
                Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: compact ? 6 : 7,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.green.shade100,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    'Estimasi: +${CurrencyFormat.format(state.estimatedEarnPoints)} Poin',
                    style: TextStyle(
                      fontSize: fontSize,
                      fontWeight: FontWeight.w600,
                      color: Colors.green.shade800,
                    ),
                  ),
                ),
            ],
          ),
          if (statusNote.isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(
              statusNote,
              style: TextStyle(
                fontSize: compact ? 9.5 : 10.5,
                color: Colors.grey.shade700,
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ],
      ),
    );
  }

  // ============================================================
  // BADGE ZONA HARGA (read-only, non-intrusif)
  // Hanya tampil jika store memiliki zona aktif (zonaNama tidak kosong).
  // Tidak ada dropdown/edit di layar kasir agar zona harga tidak dapat
  // diubah manual oleh kasir.
  // ============================================================
  Widget _buildZonaBadge(PenjualanState state, {bool compact = false}) {
    final zonaNama = state.zonaNama.trim();
    if (zonaNama.isEmpty) return const SizedBox.shrink();

    final fontSize = compact ? 9.5 : 10.5;
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 5 : 7,
        vertical: compact ? 1 : 2,
      ),
      decoration: BoxDecoration(
        color: Colors.blue.shade50,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.blue.shade200),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.location_on_outlined,
            size: fontSize + 1.5,
            color: Colors.blue.shade700,
          ),
          const SizedBox(width: 2),
          Flexible(
            child: Text(
              zonaNama,
              style: TextStyle(
                fontSize: fontSize,
                fontWeight: FontWeight.w600,
                color: Colors.blue.shade800,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }

  // ============================================================
  // BADGE KODE PERANGKAT (Phase 2 — read-only, non-intrusif)
  // Hanya tampil jika registrasi device (`registerDevice`) berhasil.
  // ============================================================
  Widget _buildDeviceBadge(PenjualanState state, {bool compact = false}) {
    final code = state.deviceCode.trim();
    if (code.isEmpty) return const SizedBox.shrink();

    final fontSize = compact ? 9.5 : 10.5;
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 5 : 6,
        vertical: compact ? 1 : 2,
      ),
      decoration: BoxDecoration(
        color: const Color(0xFF1D273B).withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: const Color(0xFF1D273B).withValues(alpha: 0.25),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.tablet_android_outlined,
            size: fontSize + 1,
            color: const Color(0xFF1D273B),
          ),
          const SizedBox(width: 2),
          Text(
            'Dev $code',
            style: TextStyle(
              fontSize: fontSize,
              fontWeight: FontWeight.w700,
              color: const Color(0xFF1D273B),
            ),
          ),
        ],
      ),
    );
  }

  // Header SELALU menggunakan input box (bukan ikon) untuk Member,
  // Voucher, Retur, dan Keterangan — termasuk pada tablet 7" dengan
  // 3-button navigation (body ~390-530dp landscape). Untuk ruang yang
  // sangat sempit, _buildHeaderCompact memangkas padding/ukuran font
  // via flag `ultraCompact` di dalamnya, bukan mengganti field jadi ikon.
  Widget _buildHeader(PenjualanState state) {
    if (_isCompactHeader) return _buildHeaderCompact(state);
    return _buildHeaderFull(state);
  }


  // ── FULL HEADER (portrait / tablet besar) ───────────────────
  Widget _buildHeaderFull(PenjualanState state) {
    // Dekorasi input kompak — tanpa labelText (pakai hintText saja)
    // agar tidak ada float label yang makan tinggi ekstra.
    const inputDeco = InputDecoration(
      border: OutlineInputBorder(),
      contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      isDense: true,
    );

    return Container(
      color: Colors.white,
      padding: _panelPadding,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // ── Baris 1: Store + Badge Zona (read-only) + No. Invoice inline ──
          Row(
            children: [
              const Icon(Icons.store_outlined, size: 14, color: Colors.grey),
              const SizedBox(width: 4),
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: Text(
                        state.storeName,
                        style: TextStyle(
                          fontSize: _labelFontSize,
                          fontWeight: FontWeight.w600,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (state.zonaNama.trim().isNotEmpty) ...[
                      const SizedBox(width: 6),
                      Flexible(
                        child: _buildZonaBadge(state),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              if (state.deviceCode.trim().isNotEmpty) ...[
                _buildDeviceBadge(state),
                const SizedBox(width: 6),
              ],
              Text(
                state.number,
                style: TextStyle(
                  fontSize: _smallFontSize,
                  color: Colors.grey.shade600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),

          // ── Baris 2: Channel ──
          // Dropdown ikut ter-disable selama _isCartSyncing agar kasir
          // tidak bisa ganti channel lagi sebelum recalculateChannel
          // sebelumnya selesai (mencegah request overlap).
          DropdownButtonFormField<int>(
            initialValue: state.salesTipeID,
            decoration: inputDeco.copyWith(hintText: 'Channel'),
            // Backend (getChannels) sudah ORDER BY is_default DESC, nama ASC
            // jadi channel default otomatis berada di posisi pertama list —
            // tanpa perlu penanda visual tambahan, tampil apa adanya dari DB.
            items: _channels.map((c) {
              return DropdownMenuItem<int>(
                value: int.parse(c['dim_salestipe_id'].toString()),
                child: Text(c['nama']),
              );
            }).toList(),
            onChanged: _isCartSyncing ? null : _onChannelChanged,
          ),
          const SizedBox(height: 6),

          // ── Baris 3: Member | Aksi ──
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _memberController,
                  decoration: inputDeco.copyWith(
                    hintText: _isOfflineFirstMode
                        ? 'Member (nama / kode / 4 digit HP)'
                        : 'Member (opsional)',
                    prefixIcon: state.memberID != null
                        ? IconButton(
                            icon: const Icon(
                              Icons.close,
                              size: 16,
                              color: Colors.red,
                            ),
                            tooltip: 'Hapus member',
                            onPressed: _isCartSyncing ? null : _onMemberCleared,
                          )
                        : IconButton(
                            icon: const Icon(
                              Icons.person_add,
                              size: 16,
                              color: Color(0xFF1D273B),
                            ),
                            tooltip: 'Tambah member baru',
                            onPressed: _showAddMemberSheet,
                          ),
                    suffixIcon: IconButton(
                      icon: const Icon(Icons.search, size: 16),
                      onPressed: () =>
                          _onSearchMemberSubmitted(_memberController.text),
                    ),
                  ),
                  onSubmitted: _onSearchMemberSubmitted,
                ),
              ),
              const SizedBox(width: 8),
              _buildAksiButton(iconSize: 16, hPad: 14, vPad: 9),
            ],
          ),
          _buildLoyaltyMemberBar(state),
          _buildVoucherIndicator(),
          _buildKemasanIndicator(),
          _buildOngkirIndicator(),
          const SizedBox(height: 6),

          // ── Baris 4: Keterangan | Cari SKU (2 kolom dalam 1 baris) ──
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _keteranganController,
                  decoration: inputDeco.copyWith(
                    hintText: 'Keterangan (opsional)',
                    prefixIcon:
                        const Icon(Icons.notes_outlined, size: 16),
                  ),
                  maxLines: 1,
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) => _focusSku(),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: TextField(
                  controller: _skuController,
                  focusNode: _skuFocusNode,
                  keyboardType: _skuKeyboardVisible
                      ? TextInputType.text
                      : TextInputType.none,
                  onTap: _focusSkuWithKeyboard,
                  decoration: inputDeco.copyWith(
                    hintText: 'Cari produk (nama / SKU)',
                    prefixIcon:
                        const Icon(Icons.qr_code_scanner, size: 16),
                    suffixIcon: IconButton(
                      icon: const Icon(Icons.search, size: 18),
                      onPressed: () =>
                          _searchProduk(_skuController.text.trim()),
                    ),
                  ),
                  onSubmitted: (val) {
                    _searchProduk(val.trim());
                    _setState(() => _skuKeyboardVisible = false);
                  },
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  // ── COMPACT HEADER (landscape kecil/sedang, termasuk tablet 7" ──
  // dengan 3-button navigation, body ~390-620dp) ───────────────────
  // Tetap 3 baris input box biasa (Store+Channel / Member+Voucher+Retur /
  // Keterangan+SKU) seperti layout besar — hanya lebih ringkas.
  // Saat ruang sangat sempit (`ultraCompact`, body < 520dp — kasus
  // umum tablet 7" 3-button nav), padding/font dipangkas lebih jauh
  // agar tetap muat, TANPA mengubah field jadi ikon.
  Widget _buildHeaderCompact(PenjualanState state) {
    final ultraCompact = _isHeaderTiny;
    final p = _compactPadding;
    final fieldVPad = ultraCompact ? 4.0 : 6.0;
    final rowGap = ultraCompact ? 3.0 : 5.0;
    final fontSize = ultraCompact ? 11.0 : _labelFontSize;
    final smallFont = ultraCompact ? 9.5 : _smallFontSize;
    final iconSize = ultraCompact ? 14.0 : 16.0;

    final inputDeco = InputDecoration(
      border: const OutlineInputBorder(),
      contentPadding:
          EdgeInsets.symmetric(horizontal: 10, vertical: fieldVPad),
      isDense: true,
    );

    return Container(
      color: Colors.white,
      padding: p,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // ── Baris A: Store | No.Invoice | Channel ──
          Row(
            children: [
              // Store + Badge Zona + Invoice (compact inline)
              Expanded(
                flex: 2,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            state.storeName,
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: fontSize,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (state.zonaNama.trim().isNotEmpty) ...[
                          const SizedBox(width: 4),
                          Flexible(
                            child: _buildZonaBadge(state, compact: true),
                          ),
                        ],
                      ],
                    ),
                    Row(
                      children: [
                        if (state.deviceCode.trim().isNotEmpty) ...[
                          _buildDeviceBadge(state, compact: true),
                          const SizedBox(width: 4),
                        ],
                        Flexible(
                          child: Text(
                            state.number,
                            style: TextStyle(
                              fontSize: smallFont,
                              color: Colors.grey,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              // Channel dropdown — hintText saja (bukan labelText) agar
              // tidak ada floating label yang makan tinggi ekstra.
              Expanded(
                flex: 3,
                child: DropdownButtonFormField<int>(
                  initialValue: state.salesTipeID,
                  decoration: inputDeco.copyWith(hintText: 'Channel'),
                  style: TextStyle(
                    fontSize: fontSize,
                    color: Colors.black87,
                  ),
                  isDense: true,
                  // Sama seperti header full: urutan sudah dijamin backend
                  // (is_default DESC, nama ASC), tampil apa adanya dari DB.
                  items: _channels.map((c) {
                    return DropdownMenuItem<int>(
                      value: int.parse(c['dim_salestipe_id'].toString()),
                      child: Text(
                        c['nama'],
                        style: TextStyle(fontSize: fontSize),
                      ),
                    );
                  }).toList(),
                  onChanged: _isCartSyncing ? null : _onChannelChanged,
                ),
              ),
            ],
          ),
          SizedBox(height: rowGap),

          // ── Baris B: Member | Aksi ──
          Row(
            children: [
              Expanded(
                flex: 3,
                child: TextField(
                  controller: _memberController,
                  style: TextStyle(fontSize: fontSize),
                  decoration: inputDeco.copyWith(
                    hintText: _isOfflineFirstMode
                        ? 'Member (nama/4 digit HP)'
                        : 'Member',
                    prefixIcon: state.memberID != null
                        ? IconButton(
                            icon: Icon(Icons.close,
                                size: iconSize, color: Colors.red),
                            tooltip: 'Hapus member',
                            padding: EdgeInsets.zero,
                            onPressed: _isCartSyncing ? null : _onMemberCleared,
                          )
                        : IconButton(
                            icon: Icon(
                              Icons.person_add,
                              size: iconSize,
                              color: const Color(0xFF1D273B),
                            ),
                            tooltip: 'Tambah member baru',
                            padding: EdgeInsets.zero,
                            onPressed: _showAddMemberSheet,
                          ),
                    suffixIcon: IconButton(
                      icon: Icon(Icons.search, size: iconSize),
                      padding: EdgeInsets.zero,
                      onPressed: () =>
                          _onSearchMemberSubmitted(_memberController.text),
                    ),
                  ),
                  onSubmitted: _onSearchMemberSubmitted,
                ),
              ),
              SizedBox(width: ultraCompact ? 4 : 6),
              _buildAksiButton(
                iconSize: iconSize,
                hPad: ultraCompact ? 8 : 10,
                vPad: fieldVPad,
                fontSize: smallFont,
              ),
            ],
          ),
          _buildLoyaltyMemberBar(state, compact: true),
          _buildVoucherIndicator(),
          _buildKemasanIndicator(),
          _buildOngkirIndicator(),
          SizedBox(height: rowGap),

          // ── Baris C: Keterangan | SKU Search (2-kolom) ──
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _keteranganController,
                  style: TextStyle(fontSize: fontSize),
                  decoration: inputDeco.copyWith(
                    hintText: 'Keterangan',
                    prefixIcon: Icon(Icons.notes_outlined, size: iconSize),
                  ),
                  maxLines: 1,
                  textInputAction: TextInputAction.done,
                ),
              ),
              SizedBox(width: ultraCompact ? 4 : 6),
              Expanded(
                child: TextField(
                  controller: _skuController,
                  focusNode: _skuFocusNode,
                  style: TextStyle(fontSize: fontSize),
                  keyboardType: _skuKeyboardVisible
                      ? TextInputType.text
                      : TextInputType.none,
                  onTap: _focusSkuWithKeyboard,
                  decoration: inputDeco.copyWith(
                    hintText: 'Cari produk (nama / SKU)',
                    prefixIcon: Icon(Icons.qr_code_scanner, size: iconSize),
                    suffixIcon: IconButton(
                      icon: Icon(Icons.search, size: iconSize + 2),
                      padding: EdgeInsets.zero,
                      onPressed: () =>
                          _searchProduk(_skuController.text.trim()),
                    ),
                  ),
                  onSubmitted: (val) {
                    _searchProduk(val.trim());
                    _setState(() => _skuKeyboardVisible = false);
                  },
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }


  // ============================================================
  // PRODUCT IMAGE GRID (kiri bawah)
  // ============================================================

}
