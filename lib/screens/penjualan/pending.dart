// AUTO-SPLIT FROM penjualan_screen.dart — bagian: Pending order: simpan, retrieve, delete, print pending (customer/kitchen/both).
// Berisi method/widget yang dipindah ke extension agar file utama lebih ringkas.
// Behavior identik dengan versi monolitik sebelumnya.
part of 'penjualan_screen.dart';

extension PenjualanPendingX on _PenjualanScreenState {
  Future<void> _showPendingDialog() async {
    if (_isCartLockedByUnverifiedCheckout) {
      _showUnverifiedLockReminder();
      return;
    }
    if (_isCheckoutBusy) return;
    final state = ref.read(penjualanProvider);

    if (state.items.isEmpty) {
      await _showWarningAlert(
        'Tambahkan produk terlebih dahulu sebelum menyimpan pending order.',
        title: 'Belum Ada Produk',
      );
      return;
    }

    // Tampilkan dialog — untuk update, field label sudah terisi nama sebelumnya
    final labelController = TextEditingController(
      text: _activePendingOrderID != null ? _activePendingLabel : '',
    );
    final confirm = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Hold Order'),
        content: TextField(
          controller: labelController,
          decoration: const InputDecoration(
            labelText: 'Label / No. Meja (opsional)',
            border: OutlineInputBorder(),
          ),
          autofocus: true,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Batal'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
            child: const Text('Simpan', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );

    if (confirm != true) return;
    if (_isCheckoutBusy) return;

    await _doSimpanPending(
      state: state,
      label: labelController.text.trim(),
      pendingOrderID: _activePendingOrderID,
    );
  }

  Future<void> _doSimpanPending({
    required PenjualanState state,
    required String? label,
    required int? pendingOrderID,
  }) async {
    if (_isCheckoutBusy) return;
    if (mounted) _setState(() => _isPaying = true);
    try {
      final session = await SessionService.getSession();
      final res = await PendingOrderService.savePending(
        number: state.number,
        storeId: state.storeID,
        organisasiId: state.organisasiID,
        memberId: state.memberID ?? 0,
        userId: session['user_id'],
        label: label ?? '',
        deviceToken: _deviceToken,
        salesTipeId: state.salesTipeID,
        keterangan: _keteranganController.text.trim(),
        pendingOrderId: pendingOrderID,
      );

      if (res['success'] == true) {
        _showInfoToast(
          pendingOrderID != null
              ? 'Pending order diperbarui'
              : 'Order disimpan sebagai pending',
          backgroundColor: Colors.orange.shade800,
          icon: Icons.pause_circle_outline_rounded,
        );
        _setState(() => _activePendingOrderID = null);
        await _resetTransaksi();
      } else {
        await _showErrorAlert(
          res['message']?.toString() ?? 'Gagal simpan pending',
          title: 'Gagal Simpan Pending',
        );
      }
    } finally {
      if (mounted) _setState(() => _isPaying = false);
    }
  }

  // ============================================================
  // RETRIEVE ORDER
  // ============================================================
  Future<void> _showRetrieveDialog() async {
    if (_isCartLockedByUnverifiedCheckout) {
      _showUnverifiedLockReminder();
      return;
    }
    final state = ref.read(penjualanProvider);
    final orders = await PendingOrderService.getPendingOrders(
      storeId: state.storeID,
    );

    if (orders.isEmpty) {
      await _showWarningAlert(
        'Saat ini tidak ada pending order untuk outlet ini.',
        title: 'Tidak Ada Pending Order',
      );
      return;
    }
    if (!mounted) return;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (_) => SizedBox(
        height: MediaQuery.of(context).size.height * 0.6,
        child: Column(
          children: [
            Container(
              padding: const EdgeInsets.all(16),
              color: const Color(0xFF1D273B),
              width: double.infinity,
              child: const Text(
                'Pending Orders',
                style: TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.bold,
                  fontSize: 16,
                ),
              ),
            ),
            Expanded(
              child: ListView.builder(
                itemCount: orders.length,
                itemBuilder: (_, i) {
                  final order = orders[i];
                  // Status 'REQ VO' = void sudah diajukan, menunggu approval
                  final isReqVoid =
                      (order['status']?.toString() ?? '') == 'REQ VO';
                  return Card(
                    margin: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    child: ListTile(
                      leading: const Icon(
                        Icons.receipt_long,
                        color: Color(0xFF1D273B),
                      ),
                      title: Row(
                        children: [
                          Flexible(
                            child: Text(
                              order['label']?.isNotEmpty == true
                                  ? order['label']
                                  : order['kode'],
                              style:
                                  const TextStyle(fontWeight: FontWeight.bold),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          if (isReqVoid) ...[
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.red.shade50,
                                border: Border.all(color: Colors.red),
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: const Text(
                                'REQ VOID',
                                style: TextStyle(
                                  color: Colors.red,
                                  fontSize: 10,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                      subtitle: Text(
                        '${(order['member'] as String?)?.isNotEmpty == true ? order['member'] : 'Tanpa Member'} • ${order['created_date'].toString().substring(0, 16)}',
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          // Print pending
                          IconButton(
                            icon: const Icon(
                              Icons.print_outlined,
                              color: Colors.blueGrey,
                            ),
                            tooltip: 'Print Struk Pending',
                            onPressed: () async {
                              await _printPendingOrder(order);
                            },
                          ),
                          IconButton(
                            icon: Icon(
                              Icons.play_circle,
                              color: isReqVoid ? Colors.grey : Colors.green,
                            ),
                            // Order yang sudah REQ VO tidak bisa di-retrieve
                            onPressed: isReqVoid
                                ? null
                                : () async {
                                    Navigator.pop(context);
                                    await _retrievePending(
                                      int.parse(order['id'].toString()),
                                      order['member'] as String? ?? '',
                                    );
                                  },
                          ),
                          IconButton(
                            icon: Icon(
                              Icons.delete,
                              color: isReqVoid ? Colors.grey : Colors.red,
                            ),
                            tooltip: 'Ajukan Void',
                            // Sudah diajukan void → tidak perlu diajukan lagi
                            onPressed: isReqVoid
                                ? null
                                : () async {
                              final del = await showDialog<bool>(
                                context: context,
                                builder: (_) => AlertDialog(
                                  title: const Text('Ajukan Void Order?'),
                                  content: Text(
                                    'Request void untuk order ${order['label']?.toString().isNotEmpty == true ? order['label'] : order['kode']} akan diajukan.',
                                  ),
                                  actions: [
                                    TextButton(
                                      onPressed: () =>
                                          Navigator.pop(context, false),
                                      child: const Text('Batal'),
                                    ),
                                    ElevatedButton(
                                      onPressed: () =>
                                          Navigator.pop(context, true),
                                      style: ElevatedButton.styleFrom(
                                        backgroundColor: Colors.red,
                                      ),
                                      child: const Text(
                                        'Ajukan',
                                        style: TextStyle(color: Colors.white),
                                      ),
                                    ),
                                  ],
                                ),
                              );
                              if (del == true) {
                                if (mounted)
                                  Navigator.pop(
                                      context); // Tutup bottom sheet aktif
                                final ok = await _deletePending(
                                    int.parse(order['id'].toString()));
                                if (ok) {
                                  _showInfoToast(
                                    'Request void pending order diajukan',
                                    backgroundColor: Colors.orange.shade800,
                                  );
                                } else {
                                  await _showErrorAlert(
                                    'Gagal mengajukan void pending order.',
                                    title: 'Gagal Ajukan Void',
                                  );
                                }
                                if (mounted) {
                                  _showRetrieveDialog(); // Panggil dialog segar dari konteks utama
                                }
                              }
                            },
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _retrievePending(int salesOrderID, String member) async {
    if (_isCartLockedByUnverifiedCheckout) {
      _showUnverifiedLockReminder();
      return;
    }
    final state = ref.read(penjualanProvider);

    Map<String, dynamic> res;
    try {
      res = await PendingOrderService.retrievePending(
        salesOrderId: salesOrderID,
        number: state.number,
        deviceToken: _deviceToken,
      );
    } catch (e) {
      await _showErrorAlert(
        'Gagal retrieve order: $e',
        title: 'Gagal Retrieve Order',
      );
      return;
    }

    if (res['success'] == true) {
      final restoredNumber = res['number'] as String? ?? state.number;

      // Resolve salestipe dulu sebelum setInitialData
      final salestipeID = res['salestipe_id'];
      final resolvedSalesTipeID =
          (salestipeID != null && int.parse(salestipeID.toString()) > 0)
              ? int.parse(salestipeID.toString())
              : state.salesTipeID;

      // Set semua data awal sekaligus — number, store, DAN salestipe dalam satu call
      // agar tidak ada state yang ter-reset atau ter-timpa oleh call berikutnya
      ref.read(penjualanProvider.notifier).setInitialData(
            number: restoredNumber,
            storeID: state.storeID,
            storeName: state.storeName,
            organisasiID: state.organisasiID,
            salesTipeID: resolvedSalesTipeID,
          );

      // Set member
      final memberID = res['member_id'];
      if (memberID != null && int.parse(memberID.toString()) > 0) {
        _memberController.text = res['member'] ?? '';
        ref.read(penjualanProvider.notifier).setMember(
              int.parse(memberID.toString()),
              member,
              memberEmail: (res['member_email'] ?? '').toString().trim(),
            );
      } else {
        _memberController.clear();
        ref.read(penjualanProvider.notifier).setMember(null, '');
      }

      // Restore keterangan
      final keterangan = res['keterangan'] as String? ?? '';
      _keteranganController.text = keterangan;

      // Reload grid image jika salestipe berubah
      _loadImageProducts();

      // Bersihkan voucher, ongkir, & redeem poin dari keranjang sebelumnya
      // agar tidak terbawa ke order pending
      ref.read(penjualanProvider.notifier).setReturSource('');
      ref.read(penjualanProvider.notifier).setRedeemPoints(0);
      _setState(() {
        _activeVoucher = '';
        _ongkir = 0;
        _activePendingOrderID = salesOrderID;
        _activePendingLabel = res['order_nama'] as String? ?? '';
      });
      // Override box dari keranjang sebelumnya tidak boleh terbawa
      _clearKemasanState();

      // FIX: Load items langsung dari temp_invoice tanpa recalculate harga.
      // _refreshFromApi() yang lama menyebabkan hpj di-overwrite dengan harga
      // default dari dim_produk, mengabaikan harga salestipe (ShopeeFood, GrabFood, dll).
      await _loadItemsFromTemp(restoredNumber);

      // Sinkronkan status loyalty member (saldo aktif, estimasi earn, batas redeem)
      // tanpa menimpa harga salestipe di temp_invoice.
      final latestState = ref.read(penjualanProvider);
      if (latestState.loyaltyActive && latestState.memberID != null) {
        final loyaltyRes = await CartService.getMemberLoyaltyStatus(
          number: restoredNumber,
          storeId: latestState.storeID,
          organisasiId: latestState.organisasiID,
          memberId: latestState.memberID!,
          voucher: '',
          returSource: '',
          redeemPoints: 0,
          deviceToken: _deviceToken,
        );
        if (loyaltyRes['success'] == true && loyaltyRes['loyalty'] is Map) {
          ref.read(penjualanProvider.notifier).updateLoyaltyStatus(
                Map<String, dynamic>.from(loyaltyRes['loyalty'] as Map),
              );
        }
      }

      // Fokus ke SKU setelah retrieve agar scanner langsung bisa scan item berikutnya
      _focusSku();

      _showSuccessToast('Order berhasil di-retrieve');
    } else {
      await _showErrorAlert(
        res['message']?.toString() ?? 'Gagal retrieve order',
        title: 'Gagal Retrieve Order',
      );
    }
  }

  // ============================================================
  // LOAD ITEMS FROM TEMP (tanpa recalculate harga)
  // Dipakai khusus setelah retrievePending agar harga salestipe
  // tidak ter-overwrite oleh _refreshFromApi().
  //
  // REST API: GET /v1/cart/items-as-is
  // Fallback: POST /penjualan.php (action: getCartItemsAsIs)
  // ============================================================
  Future<void> _loadItemsFromTemp(String number) async {
    final rawItems = await CartService.getCartItemsAsIs(
      number: number,
      deviceToken: _deviceToken,
    );

    if (rawItems.isEmpty) return;

    final items = rawItems.map((j) => CartItem.fromJson(j)).toList();

    // updateItems() menghitung ulang gross/diskon/total dari item.subtotal
    // yang sudah tersimpan di temp — hpj tidak diubah sama sekali.
    ref.read(penjualanProvider.notifier).updateItems(items);
  }

  // Ajukan void pending order (server: UPDATE status = 'REQ VO', bukan delete
  // keras — histori order & detail tetap ada untuk audit). Return true kalau
  // pengajuan berhasil.
  Future<bool> _deletePending(int salesOrderID) async {
    final session = await SessionService.getSession();
    // PendingOrderService.deletePending sudah mengembalikan bool
    // (true kalau server membalas success: true).
    return await PendingOrderService.deletePending(
      salesOrderId: salesOrderID,
      userId: session['user_id'],
    );
  }

  // ============================================================
  // PRINT PENDING ORDER
  // Jika FnB: tampilkan bottom sheet pilih Customer/Kitchen/Keduanya
  // Jika non-FnB: langsung print customer copy (sama seperti penjualan normal)
  // ============================================================
  Future<void> _printPendingOrder(Map<String, dynamic> order) async {
    if (_isFnb) {
      // FnB → tampilkan pilihan print seperti penjualan normal
      await _showPendingPrintSheet(order);
    } else {
      // Non-FnB → langsung print customer copy
      await _doPrintPendingCustomer(order);
    }
  }

  // ── Bottom sheet pilih Customer / Kitchen / Keduanya untuk pending ──
  Future<void> _showPendingPrintSheet(Map<String, dynamic> order) async {
    final invoiceLabel = (order['label'] as String? ?? '').isNotEmpty
        ? order['label'] as String
        : order['kode'] as String;

    await showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 40,
                height: 4,
                margin: const EdgeInsets.only(bottom: 12),
                decoration: BoxDecoration(
                  color: Colors.grey.shade300,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 4,
                ),
                child: Text(
                  'Print Pending — $invoiceLabel',
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 15,
                  ),
                ),
              ),
              const Divider(),
              ListTile(
                leading: const Icon(
                  Icons.receipt_long,
                  color: Color(0xFF1D273B),
                ),
                title: const Text('Customer Copy'),
                subtitle: const Text('Struk estimasi untuk pelanggan'),
                onTap: () {
                  Navigator.pop(ctx);
                  _doPrintPendingCustomer(order);
                },
              ),
              ListTile(
                leading: const Icon(Icons.kitchen, color: Colors.orange),
                title: const Text('Kitchen Copy'),
                subtitle: const Text('Struk order untuk dapur'),
                onTap: () {
                  Navigator.pop(ctx);
                  _doPrintPendingKitchen(order);
                },
              ),
              ListTile(
                leading: const Icon(Icons.print_rounded, color: Colors.green),
                title: const Text('Customer + Kitchen'),
                subtitle: const Text('Print dua-duanya'),
                onTap: () {
                  Navigator.pop(ctx);
                  _doPrintPendingBoth(order);
                },
              ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }

  // ── Helper: ambil data store + items pending ──────────────────
  Future<Map<String, dynamic>?> _fetchPendingPrintData(
    Map<String, dynamic> order,
  ) async {
    // Pastikan printer terhubung
    final connected = await PrinterHelper.isConnected();
    if (!connected) {
      final prefs = await SharedPreferences.getInstance();
      final savedMac = prefs.getString('printer_mac');
      if (savedMac == null) {
        await _showWarningAlert(
          'Belum ada printer terhubung. Buka menu pengaturan printer terlebih dahulu.',
          title: 'Printer Belum Terhubung',
        );
        return null;
      }
      await PrinterHelper.connect(savedMac);
    }

    final salesOrderID = int.parse(order['id'].toString());
    final state = ref.read(penjualanProvider);

    final itemsRes = await PendingOrderService.getPendingOrderItems(
      salesOrderId: salesOrderID,
    );

    if (itemsRes['success'] != true) {
      await _showErrorAlert(
        'Gagal mengambil data item pending order.',
        title: 'Gagal Memuat Data',
      );
      return null;
    }

    final storeRes = await StoreService.getStoreData(state.storeID);

    // Gunakan salestipe_nama & keterangan dari header order (bukan dari state aktif)
    final salesTipeNama = (itemsRes['salestipe_nama'] as String? ?? '')
            .isNotEmpty
        ? itemsRes['salestipe_nama'] as String
        : (_channels.isNotEmpty
            ? (_channels
                    .firstWhere(
                      (c) =>
                          int.parse(c['dim_salestipe_id'].toString()) ==
                          (itemsRes['salestipe_id'] as num? ?? 0).toInt(),
                      orElse: () => {'nama': ''},
                    )['nama']
                    ?.toString() ??
                '')
            : '');
    final keteranganOrder = itemsRes['keterangan_order'] as String? ?? '';
    // Tanggal dari tr_sales_order.tanggal (date saat order dibuat)
    final tanggalRaw = itemsRes['tanggal']?.toString() ?? '';
    final tanggal = tanggalRaw.isNotEmpty
        ? tanggalRaw.substring(
            0,
            tanggalRaw.length >= 10 ? 10 : tanggalRaw.length,
          )
        : DateTime.now().toString().substring(0, 10); // fallback
    // Jam transaksi dari created_date order pending (format: "2024-01-15 14:30:00" → "14:30")
    final createdDateRaw = itemsRes['created_date']?.toString() ?? '';
    final jamTransaksiPending = createdDateRaw.length >= 16
        ? createdDateRaw.substring(11, 16)
        : (createdDateRaw.length >= 13 ? createdDateRaw.substring(11) : '');

    final kasirNama =
        (await SessionService.getSession())['nama'] as String? ?? '';
    final invoiceLabel = (order['label'] as String? ?? '').isNotEmpty
        ? order['label'] as String
        : order['kode'] as String;

    // Backend getPendingOrderItems hanya balikin 'total' (sum netto per item),
    // bukan gross/diskon per order — jadi dihitung di sini dari tiap item:
    // gross = qty x hpj (sebelum diskon), diskon = gross - subtotal (netto).
    final pendingItems = List<Map<String, dynamic>>.from(itemsRes['data'] ?? []);
    double computedGross = 0;
    double computedDiskon = 0;
    for (final item in pendingItems) {
      final qty = (item['qty'] as num?)?.toDouble() ?? 0;
      final hpj = (item['hpj'] as num?)?.toDouble() ?? 0;
      final subtotal = (item['subtotal'] as num?)?.toDouble() ?? 0;
      final lineGross = qty * hpj;
      computedGross += lineGross;
      computedDiskon += (lineGross - subtotal);
    }

    return {
      'items': pendingItems,
      'total': (itemsRes['total'] as num? ?? 0).toDouble(),
      'gross': computedGross,
      'diskon': computedDiskon,
      'storeName': storeRes['nama'] ?? '',
      'storeAddress': storeRes['alamat'] ?? '',
      'storeNpwp': storeRes['npwp'] ?? '',
      'invoiceNote': storeRes['invoice_note'] ?? '',
      'logoFileName': storeRes['logo_file_name'] ?? '',
      'logoUrl': storeRes['logo_url'] ?? '',
      'salesTipeNama': salesTipeNama,
      'kasirNama': kasirNama,
      'tanggal': tanggal,
      'invoiceLabel': invoiceLabel,
      'memberNama': order['member'] as String? ?? '',
      'keterangan': keteranganOrder,
      'jamTransaksi': jamTransaksiPending,
    };
  }

  // ── Print customer copy pending ───────────────────────────────
  Future<void> _doPrintPendingCustomer(Map<String, dynamic> order) async {
    try {
      final d = await _fetchPendingPrintData(order);
      if (d == null) return;

      await PrinterHelper.printPendingOrder(
        storeName: d['storeName'],
        storeAddress: d['storeAddress'],
        invoiceNumber: d['invoiceLabel'],
        tanggal: d['tanggal'],
        kasir: d['kasirNama'],
        memberNama: d['memberNama'],
        items: d['items'],
        gross: d['gross'],
        diskon: d['diskon'],
        total: d['total'],
        npwp: (d['storeNpwp'] as String).isNotEmpty ? d['storeNpwp'] : null,
        invoiceNote:
            (d['invoiceNote'] as String).isNotEmpty ? d['invoiceNote'] : null,
        salesTipe: (d['salesTipeNama'] as String).isNotEmpty
            ? d['salesTipeNama']
            : null,
        keterangan:
            (d['keterangan'] as String).isNotEmpty ? d['keterangan'] : null,
        logoFileName:
            (d['logoFileName'] as String).isNotEmpty ? d['logoFileName'] : null,
        logoUrl: (d['logoUrl'] as String).isNotEmpty ? d['logoUrl'] : null,
        jamTransaksi:
            (d['jamTransaksi'] as String).isNotEmpty ? d['jamTransaksi'] : null,
      );

      _showSuccessToast('Print Customer pending berhasil!');
    } catch (e) {
      await _showErrorAlert('Gagal print: $e', title: 'Print Gagal');
    }
  }

  // ── Print kitchen copy pending ────────────────────────────────
  Future<void> _doPrintPendingKitchen(Map<String, dynamic> order) async {
    try {
      final d = await _fetchPendingPrintData(order);
      if (d == null) return;

      await PrinterHelper.printKitchen(
        storeName: d['storeName'],
        invoiceNumber: d['invoiceLabel'],
        tanggal: d['tanggal'],
        kasir: d['kasirNama'],
        memberNama: d['memberNama'],
        items: d['items'],
        total: d['total'],
        salesTipe: (d['salesTipeNama'] as String).isNotEmpty
            ? d['salesTipeNama']
            : null,
        keterangan:
            (d['keterangan'] as String).isNotEmpty ? d['keterangan'] : null,
        jamTransaksi:
            (d['jamTransaksi'] as String).isNotEmpty ? d['jamTransaksi'] : null,
      );

      _showSuccessToast('Print Kitchen pending berhasil!');
    } catch (e) {
      await _showErrorAlert(
        'Gagal print kitchen: $e',
        title: 'Print Kitchen Gagal',
      );
    }
  }

  // ── Print customer + kitchen pending sekaligus ────────────────
  Future<void> _doPrintPendingBoth(Map<String, dynamic> order) async {
    try {
      final d = await _fetchPendingPrintData(order);
      if (d == null) return;

      // Customer copy
      await PrinterHelper.printPendingOrder(
        storeName: d['storeName'],
        storeAddress: d['storeAddress'],
        invoiceNumber: d['invoiceLabel'],
        tanggal: d['tanggal'],
        kasir: d['kasirNama'],
        memberNama: d['memberNama'],
        items: d['items'],
        gross: d['gross'],
        diskon: d['diskon'],
        total: d['total'],
        npwp: (d['storeNpwp'] as String).isNotEmpty ? d['storeNpwp'] : null,
        invoiceNote:
            (d['invoiceNote'] as String).isNotEmpty ? d['invoiceNote'] : null,
        salesTipe: (d['salesTipeNama'] as String).isNotEmpty
            ? d['salesTipeNama']
            : null,
        keterangan:
            (d['keterangan'] as String).isNotEmpty ? d['keterangan'] : null,
        logoFileName:
            (d['logoFileName'] as String).isNotEmpty ? d['logoFileName'] : null,
        logoUrl: (d['logoUrl'] as String).isNotEmpty ? d['logoUrl'] : null,
        jamTransaksi:
            (d['jamTransaksi'] as String).isNotEmpty ? d['jamTransaksi'] : null,
      );

      await Future.delayed(const Duration(milliseconds: 500));

      // Kitchen copy
      await PrinterHelper.printKitchen(
        storeName: d['storeName'],
        invoiceNumber: d['invoiceLabel'],
        tanggal: d['tanggal'],
        kasir: d['kasirNama'],
        memberNama: d['memberNama'],
        items: d['items'],
        total: d['total'],
        salesTipe: (d['salesTipeNama'] as String).isNotEmpty
            ? d['salesTipeNama']
            : null,
        keterangan:
            (d['keterangan'] as String).isNotEmpty ? d['keterangan'] : null,
        jamTransaksi:
            (d['jamTransaksi'] as String).isNotEmpty ? d['jamTransaksi'] : null,
      );

      _showSuccessToast('Print Customer + Kitchen pending berhasil!');
    } catch (e) {
      await _showErrorAlert('Gagal print: $e', title: 'Print Gagal');
    }
  }
}
