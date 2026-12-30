import 'dart:io';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import '../../services/petty_cash_service.dart';
import '../../services/session_service.dart';
import '../../services/store_service.dart';
import '../../utils/input_validators.dart';

const Color _navy = Color(0xFF0D1B3E);
const Color _blue = Color(0xFF2563EB);
const Color _bgGray = Color(0xFFF0F4FA);
const Color _red = Color(0xFFEF4444);

class _KasKecilRow {
  final kategoriId = ValueNotifier<int?>(null);
  final kategoriCtrl = TextEditingController();
  final kategoriFocus = FocusNode();
  final deskripsiCtrl = TextEditingController();
  final nominalCtrl = TextEditingController(text: '0');

  void dispose() {
    kategoriId.dispose();
    kategoriCtrl.dispose();
    kategoriFocus.dispose();
    deskripsiCtrl.dispose();
    nominalCtrl.dispose();
  }
}

class KasKecilEntryScreen extends StatefulWidget {
  // Sama seperti KasKecilScreen: outlets dari session login
  // (diteruskan dari KasKecilScreen, bukan di-fetch ulang di sini).
  final List<int> outlets;
  final int initialStoreId;
  final int organisasiID;
  // Opsional: id store -> nama store, kalau parent (KasKecilScreen)
  // kebetulan sudah punya datanya dan mau menghindari fetch dobel.
  // Kalau tidak dikirim, screen ini fetch sendiri lewat action
  // 'getStores' (sama seperti pola di ItemTerjualReportScreen).
  final Map<int, String> storeNames;

  // Hook opsional untuk pengujian terisolasi (tanpa HTTP/SQLite nyata).
  final Future<List<Map<String, dynamic>>> Function()? loadStoresOverride;
  final Future<Map<int, String>> Function()? loadLocalStoreNamesOverride;
  final Future<Map<String, dynamic>> Function(int storeId)?
      resolveOrganisasiIdOverride;
  final Future<List<Map<String, dynamic>>> Function(int organisasiId)?
      loadOpexOverride;
  final Future<String?> Function(String tipe, int organisasiId)?
      loadNumberOverride;
  final Future<Map<String, dynamic>> Function({
    required int storeId,
    required int organisasiId,
    required String tipe,
    required String tanggal,
    required String number,
    required String keterangan,
    required List<int> kategori,
    required List<String> deskripsi,
    required List<String> nominal,
    required List<String> imagePaths,
  })? submitOverride;

  const KasKecilEntryScreen({
    super.key,
    required this.outlets,
    required this.initialStoreId,
    required this.organisasiID,
    this.storeNames = const {},
    this.loadStoresOverride,
    this.loadLocalStoreNamesOverride,
    this.resolveOrganisasiIdOverride,
    this.loadOpexOverride,
    this.loadNumberOverride,
    this.submitOverride,
  });

  @override
  State<KasKecilEntryScreen> createState() => _KasKecilEntryScreenState();
}

class _KasKecilEntryScreenState extends State<KasKecilEntryScreen> {
  late int _selectedStoreId;
  late int _organisasiID;
  late List<int> _availableOutlets;
  int _storeSwitchRequestId = 0;
  DateTime _tanggal = DateTime.now();
  String? _tipe; // 'masuk' atau 'keluar'
  String _number = '';
  final _keteranganCtrl = TextEditingController();

  List<Map<String, dynamic>> _opexList = [];
  Map<int, String> _storeNames = {}; // id -> nama, dari action getStores
  final List<_KasKecilRow> _rows = [_KasKecilRow()];
  final List<XFile> _images = [];

  bool _isLoadingOpex = true;
  bool _isLoadingStores = false;
  bool _isLoadingNumber = false;
  bool _isSaving = false;

  static List<int> _dedupeOutlets(List<int> outlets, {int? ensureInclude}) {
    final result = <int>[];
    for (final id in outlets) {
      if (id > 0 && !result.contains(id)) {
        result.add(id);
      }
    }
    if (ensureInclude != null &&
        ensureInclude > 0 &&
        !result.contains(ensureInclude)) {
      result.insert(0, ensureInclude);
    }
    return result;
  }

  @override
  void initState() {
    super.initState();
    _selectedStoreId = widget.initialStoreId;
    _organisasiID = widget.organisasiID;
    _availableOutlets = _dedupeOutlets(
      widget.outlets,
      ensureInclude: _selectedStoreId,
    );
    _storeNames = {
      for (final entry in widget.storeNames.entries)
        if (entry.value.trim().isNotEmpty) entry.key: entry.value.trim(),
    };
    final hasAllStoreNames = _availableOutlets.every(
      (id) => (_storeNames[id] ?? '').isNotEmpty,
    );
    _isLoadingStores = !hasAllStoreNames;
    _init();
  }

  @override
  void dispose() {
    for (final r in _rows) {
      r.dispose();
    }
    _keteranganCtrl.dispose();
    super.dispose();
  }

  Future<void> _init() async {
    final futures = <Future<void>>[_loadOpex()];
    if (_isLoadingStores) {
      futures.add(_loadStoreNames());
    }
    await Future.wait(futures);
  }

  // Sama seperti pola di ItemTerjualReportScreen: action 'getStores'
  // (MasterHandler.php) mengembalikan {id, nama} untuk semua outlet
  // yang bisa diakses user, dipakai supaya header tampilkan nama store
  // (bukan ID mentah).
  Future<void> _loadStoreNames() async {
    try {
      List<Map<String, dynamic>> list;
      if (widget.loadStoresOverride != null) {
        list = await widget.loadStoresOverride!();
      } else {
        final session = await SessionService.getSession();
        final userId = int.tryParse('${session['user_id'] ?? ''}');
        list = await StoreService.getStores(userId: userId);
      }

      var resolved = StoreService.resolveAccessibleStores(
        allowedOutlets: _availableOutlets,
        rawStores: list,
        fallbackNames: _storeNames,
      );

      final missingName = resolved.outlets.any(
        (id) => (resolved.names[id] ?? '').trim().isEmpty,
      );
      if (missingName) {
        final localNames = widget.loadLocalStoreNamesOverride != null
            ? await widget.loadLocalStoreNamesOverride!()
            : await StoreService.getLocalStoreNames();
        if (localNames.isNotEmpty) {
          resolved = StoreService.resolveAccessibleStores(
            allowedOutlets: _availableOutlets,
            rawStores: list,
            fallbackNames: {
              ...localNames,
              ..._storeNames,
            },
          );
        }
      }

      if (!mounted) return;
      final nextOutlets = List<int>.from(resolved.outlets);
      if (_selectedStoreId > 0 && !nextOutlets.contains(_selectedStoreId)) {
        nextOutlets.insert(0, _selectedStoreId);
      }
      setState(() {
        _availableOutlets = nextOutlets;
        _storeNames = {
          ..._storeNames,
          ...resolved.names,
        };
      });
    } catch (_) {
      // gagal ambil nama store — header fallback tampilkan "Store {id}"
    } finally {
      if (mounted) {
        setState(() => _isLoadingStores = false);
      }
    }
  }

  Future<void> _loadOpex({int? requestId}) async {
    try {
      final list = widget.loadOpexOverride != null
          ? await widget.loadOpexOverride!(_organisasiID)
          : await PettyCashService.getOpexCategories(
              organisasiId: _organisasiID,
            );

      if (!mounted) return;
      if (requestId != null && requestId != _storeSwitchRequestId) return;
      setState(() {
        _opexList = list;
      });
    } catch (_) {
      // gagal memuat kategori, biarkan kosong; pesan error muncul
      // saat validasi submit
    } finally {
      if (mounted &&
          (requestId == null || requestId == _storeSwitchRequestId)) {
        setState(() => _isLoadingOpex = false);
      }
    }
  }

  Future<void> _fetchNumberForCurrentStore({
    required String tipe,
    int? requestId,
  }) async {
    setState(() => _isLoadingNumber = true);
    try {
      final number = widget.loadNumberOverride != null
          ? await widget.loadNumberOverride!(tipe, _organisasiID)
          : await PettyCashService.getPettyCashNumber(
              tipe: tipe,
              organisasiId: _organisasiID,
            );

      if (!mounted) return;
      if (requestId != null && requestId != _storeSwitchRequestId) return;
      if (number != null && number.isNotEmpty) {
        setState(() => _number = number);
      } else {
        _showSnack('Gagal generate nomor dokumen.');
      }
    } catch (_) {
      if (!mounted) return;
      if (requestId != null && requestId != _storeSwitchRequestId) return;
      _showSnack('Gagal terhubung ke server.');
    } finally {
      if (mounted &&
          (requestId == null || requestId == _storeSwitchRequestId)) {
        setState(() => _isLoadingNumber = false);
      }
    }
  }

  /// Persiapan sebelum F1-1 enforce: mengganti dropdown Store wajib
  /// memperbarui organisasiId, memuat ulang _opexList, mereset kategori
  /// baris yang sudah dipilih, dan men-generate ulang _number (bila tipe sudah dipilih).
  Future<void> _onStoreChanged(int newStoreId) async {
    if (newStoreId == _selectedStoreId) return;
    final reqId = ++_storeSwitchRequestId;

    setState(() {
      _selectedStoreId = newStoreId;
      _number = '';
      _opexList = [];
      _isLoadingOpex = true;
      _isLoadingNumber = _tipe != null;
      for (final row in _rows) {
        row.kategoriId.value = null;
        row.kategoriCtrl.clear();
      }
    });

    try {
      final orgData = widget.resolveOrganisasiIdOverride != null
          ? await widget.resolveOrganisasiIdOverride!(newStoreId)
          : await StoreService.getOrganisasiId(newStoreId);

      if (!mounted || reqId != _storeSwitchRequestId) return;

      final resolvedOrgId =
          int.tryParse('${orgData['organisasi_id'] ?? ''}') ?? 0;
      if (resolvedOrgId > 0) {
        _organisasiID = resolvedOrgId;
      } else {
        _showSnack('Gagal memuat organisasi untuk store terpilih.');
      }

      final tasks = <Future<void>>[_loadOpex(requestId: reqId)];
      if (_tipe != null) {
        tasks.add(
          _fetchNumberForCurrentStore(tipe: _tipe!, requestId: reqId),
        );
      }
      await Future.wait(tasks);
    } catch (_) {
      if (!mounted || reqId != _storeSwitchRequestId) return;
      setState(() {
        _isLoadingOpex = false;
        _isLoadingNumber = false;
      });
      _showSnack('Gagal memuat data store terpilih.');
    }
  }

  // Nomor dokumen digenerate ulang setiap kali tipe (masuk/keluar)
  // berubah, sama seperti event 'change' pada #tipe di InputPetikes.js.
  Future<void> _onTipeChanged(String? value) async {
    setState(() {
      _tipe = value;
      _number = '';
    });
    if (value == null) return;
    await _fetchNumberForCurrentStore(
      tipe: value,
      requestId: _storeSwitchRequestId,
    );
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final earliest = DateTime(now.year, now.month, now.day).subtract(
      const Duration(days: InputValidators.maxPettyCashBackdateDays),
    );
    final initial = _tanggal.isBefore(earliest)
        ? earliest
        : (_tanggal.isAfter(now) ? now : _tanggal);
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: earliest,
      lastDate: now,
    );
    if (picked != null) setState(() => _tanggal = picked);
  }

  void _addRow() => setState(() => _rows.add(_KasKecilRow()));

  void _removeRow(int index) {
    if (_rows.length <= 1) {
      // minimal 1 baris — kosongkan saja isinya, sama seperti versi web
      setState(() {
        _rows[index].kategoriId.value = null;
        _rows[index].kategoriCtrl.clear();
        _rows[index].deskripsiCtrl.clear();
        _rows[index].nominalCtrl.text = '0';
      });
      return;
    }
    setState(() {
      _rows[index].dispose();
      _rows.removeAt(index);
    });
  }

  Future<void> _pickImages() async {
    final remaining = InputValidators.maxPettyCashPhotos - _images.length;
    if (remaining <= 0) {
      _showSnack(
        'Maksimal ${InputValidators.maxPettyCashPhotos} foto nota per transaksi.',
      );
      return;
    }

    final picker = ImagePicker();
    final picked = await picker.pickMultiImage(imageQuality: 80);
    if (picked.isEmpty) return;

    const maxSize = 4 * 1024 * 1024; // 4 MB, samakan dengan batas backend
    final valid = <XFile>[];
    bool truncated = false;
    for (final f in picked) {
      if (valid.length >= remaining) {
        truncated = true;
        break;
      }
      final size = await f.length();
      if (size > maxSize) {
        _showSnack('File "${f.name}" melebihi 4 MB, dilewati.');
        continue;
      }
      valid.add(f);
    }

    if (truncated) {
      _showSnack(
        'Hanya ${InputValidators.maxPettyCashPhotos} foto nota pertama yang dapat dilampirkan.',
      );
    }

    if (!mounted) return;
    setState(() => _images.addAll(valid));
  }

  void _removeImage(int index) => setState(() => _images.removeAt(index));

  double _parseNominal(String raw) =>
      PaymentParsing.parseAmount(raw, fallback: 0.0);

  String? _validate() {
    if (_tipe == null) return 'Tipe Kas belum dipilih.';
    if (_number.isEmpty) {
      return 'Nomor dokumen belum ter-generate. Pilih tipe kas terlebih dahulu.';
    }

    final dateErr = InputValidators.validatePettyCashDate(_tanggal);
    if (dateErr != null) return dateErr;

    final ketErr = InputValidators.validateMaxLength(
      _keteranganCtrl.text,
      maxLength: InputValidators.maxTextFieldMedium,
      fieldLabel: 'Keterangan',
    );
    if (ketErr != null) return ketErr;

    if (_images.length > InputValidators.maxPettyCashPhotos) {
      return 'Maksimal ${InputValidators.maxPettyCashPhotos} foto nota per transaksi.';
    }

    bool hasAnyValid = false;
    double grandTotal = 0.0;

    for (var i = 0; i < _rows.length; i++) {
      final row = _rows[i];
      final desc = row.deskripsiCtrl.text.trim();
      final nominal = _parseNominal(row.nominalCtrl.text);

      final isBlankRow =
          desc.isEmpty && nominal == 0 && row.kategoriId.value == null;
      if (isBlankRow && _rows.length == 1) continue;

      if (row.kategoriId.value == null) {
        return 'Kategori pada baris ke-${i + 1} belum dipilih.';
      }
      if (desc.isEmpty) {
        return 'Deskripsi pada baris ke-${i + 1} tidak boleh kosong.';
      }
      final descErr = InputValidators.validateMaxLength(
        desc,
        maxLength: InputValidators.maxTextFieldMedium,
        fieldLabel: 'Deskripsi baris ke-${i + 1}',
      );
      if (descErr != null) return descErr;

      final nomErr = InputValidators.validatePettyCashNominal(
        nominal,
        label: 'Nominal baris ke-${i + 1}',
      );
      if (nomErr != null) return nomErr;

      grandTotal += nominal;
      hasAnyValid = true;
    }

    if (!hasAnyValid) return 'Tidak ada data kas yang valid untuk disimpan.';
    final totalErr = InputValidators.validatePettyCashNominal(
      grandTotal,
      label: 'Total nominal kas',
    );
    if (totalErr != null) return totalErr;

    return null;
  }

  Future<void> _submit() async {
    final error = _validate();
    if (error != null) {
      _showSnack(error);
      return;
    }

    setState(() => _isSaving = true);

    try {
      final List<int> kategoriList = [];
      final List<String> deskripsiList = [];
      final List<String> nominalList = [];

      for (final row in _rows) {
        final desc = row.deskripsiCtrl.text.trim();
        final nominal = _parseNominal(row.nominalCtrl.text);
        if (desc.isEmpty && nominal == 0) continue;

        kategoriList.add(row.kategoriId.value ?? 0);
        deskripsiList.add(desc);
        nominalList.add('$nominal');
      }

      final imagePaths = _images.map((img) => img.path).toList();

      final res = widget.submitOverride != null
          ? await widget.submitOverride!(
              storeId: _selectedStoreId,
              organisasiId: _organisasiID,
              tipe: _tipe!,
              tanggal: DateFormat('yyyy-MM-dd').format(_tanggal),
              number: _number,
              keterangan: _keteranganCtrl.text.trim(),
              kategori: kategoriList,
              deskripsi: deskripsiList,
              nominal: nominalList,
              imagePaths: imagePaths,
            )
          : await PettyCashService.submitPettyCash(
              storeId: _selectedStoreId,
              organisasiId: _organisasiID,
              tipe: _tipe!,
              tanggal: DateFormat('yyyy-MM-dd').format(_tanggal),
              number: _number,
              keterangan: _keteranganCtrl.text.trim(),
              kategori: kategoriList,
              deskripsi: deskripsiList,
              nominal: nominalList,
              imagePaths: imagePaths,
            );

      if (!mounted) return;

      if (res['success'] == true) {
        Navigator.pop(context, true);
      } else {
        _showSnack(res['message']?.toString() ?? 'Gagal menyimpan.');
      }
    } catch (e) {
      if (!mounted) return;
      _showSnack('Terjadi kesalahan tak terduga: $e');
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  String _storeLabel(int id) {
    final nama = (_storeNames[id] ?? widget.storeNames[id] ?? '').trim();
    return nama.isNotEmpty ? nama : 'Store $id';
  }

  void _showSnack(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _bgGray,
      appBar: AppBar(
        backgroundColor: _navy,
        foregroundColor: Colors.white,
        title: const Text('Input Kas Kecil'),
      ),
      body: (_isLoadingOpex || _isLoadingStores)
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(14, 14, 14, 100),
              children: [
                _buildHeaderCard(),
                const SizedBox(height: 12),
                _buildRowsCard(),
                const SizedBox(height: 12),
                _buildImagesCard(),
              ],
            ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: SizedBox(
            width: double.infinity,
            height: 46,
            child: ElevatedButton.icon(
              style: ElevatedButton.styleFrom(backgroundColor: _blue),
              onPressed: (_isSaving ||
                      _isLoadingOpex ||
                      _isLoadingStores ||
                      _isLoadingNumber)
                  ? null
                  : _submit,
              icon: _isSaving
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.white),
                    )
                  : const Icon(Icons.save_outlined, color: Colors.white),
              label: Text(_isSaving ? 'Menyimpan...' : 'Simpan',
                  style: const TextStyle(color: Colors.white)),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeaderCard() {
    return Card(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          children: [
            // Baris 1: Store - Tanggal
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: _availableOutlets.length > 1
                      ? DropdownButtonFormField<int>(
                          initialValue: _selectedStoreId,
                          isExpanded: true,
                          decoration: const InputDecoration(
                            labelText: 'Store',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                          items: _availableOutlets
                              .map((o) => DropdownMenuItem<int>(
                                    value: o,
                                    child: Text(_storeLabel(o),
                                        overflow: TextOverflow.ellipsis),
                                  ))
                              .toList(),
                          onChanged: (v) {
                            if (v != null) {
                              _onStoreChanged(v);
                            }
                          },
                        )
                      : InputDecorator(
                          decoration: const InputDecoration(
                            labelText: 'Store',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                          child: Text(_storeLabel(_selectedStoreId),
                              overflow: TextOverflow.ellipsis),
                        ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: InkWell(
                    onTap: _pickDate,
                    child: InputDecorator(
                      decoration: const InputDecoration(
                        labelText: 'Tanggal',
                        border: OutlineInputBorder(),
                        isDense: true,
                        suffixIcon:
                            Icon(Icons.calendar_today_outlined, size: 18),
                      ),
                      child: Text(DateFormat('yyyy-MM-dd').format(_tanggal)),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            // Baris 2: Tipe Kas - No. Dokumen
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: DropdownButtonFormField<String>(
                    initialValue: _tipe,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Tipe Kas',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    items: const [
                      DropdownMenuItem(
                          value: 'masuk', child: Text('Kas Masuk')),
                      DropdownMenuItem(
                          value: 'keluar', child: Text('Kas Keluar')),
                    ],
                    onChanged: _onTipeChanged,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: InputDecorator(
                    decoration: InputDecoration(
                      labelText: 'No. Dokumen',
                      border: const OutlineInputBorder(),
                      isDense: true,
                      suffixIcon: _isLoadingNumber
                          ? const Padding(
                              padding: EdgeInsets.all(10),
                              child: SizedBox(
                                width: 14,
                                height: 14,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2),
                              ),
                            )
                          : null,
                    ),
                    child: Text(_number.isEmpty ? '-' : _number,
                        overflow: TextOverflow.ellipsis),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            // Baris 3: Keterangan header (full width, opsional)
            TextField(
              controller: _keteranganCtrl,
              maxLines: 2,
              minLines: 1,
              decoration: const InputDecoration(
                labelText: 'Keterangan',
                hintText: 'Isi Keterangan...',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRowsCard() {
    return Card(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Detail Transaksi',
                style: TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            for (var i = 0; i < _rows.length; i++) _buildRow(i),
            const SizedBox(height: 4),
            OutlinedButton.icon(
              onPressed: _addRow,
              icon: const Icon(Icons.add),
              label: const Text('Tambah Baris'),
            ),
          ],
        ),
      ),
    );
  }

  // Kategori searchable (ketik untuk cari), pakai RawAutocomplete bawaan
  // Flutter — tidak perlu tambah dependency baru untuk perilaku ala select2.
  Widget _buildKategoriField(_KasKecilRow row) {
    return RawAutocomplete<Map<String, dynamic>>(
      textEditingController: row.kategoriCtrl,
      focusNode: row.kategoriFocus,
      optionsBuilder: (textEditingValue) {
        final q = textEditingValue.text.trim().toLowerCase();
        if (q.isEmpty) return _opexList;
        return _opexList
            .where((o) => '${o['keterangan']}'.toLowerCase().contains(q));
      },
      displayStringForOption: (o) => '${o['keterangan']}',
      onSelected: (o) {
        final id = o['dim_opex_id'] is int
            ? o['dim_opex_id']
            : int.tryParse('${o['dim_opex_id']}');
        row.kategoriId.value = id;
      },
      fieldViewBuilder: (context, controller, focusNode, onFieldSubmitted) {
        return TextField(
          controller: controller,
          focusNode: focusNode,
          decoration: InputDecoration(
            labelText: 'Kategori',
            hintText: 'Ketik untuk cari...',
            isDense: true,
            border: const OutlineInputBorder(),
            suffixIcon: controller.text.isEmpty
                ? const Icon(Icons.search, size: 18)
                : IconButton(
                    icon: const Icon(Icons.clear, size: 18),
                    onPressed: () {
                      controller.clear();
                      row.kategoriId.value = null;
                    },
                  ),
          ),
          onChanged: (text) {
            // Kalau teks diubah manual sampai tidak cocok lagi dengan
            // kategori yang sudah dipilih, anggap belum ada pilihan.
            if (row.kategoriId.value != null &&
                !_opexList.any((o) => '${o['keterangan']}' == text)) {
              row.kategoriId.value = null;
            }
          },
        );
      },
      optionsViewBuilder: (context, onSelected, options) {
        return Align(
          alignment: Alignment.topLeft,
          child: Material(
            elevation: 4,
            borderRadius: BorderRadius.circular(8),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 260, maxWidth: 360),
              child: options.isEmpty
                  ? const Padding(
                      padding: EdgeInsets.all(12),
                      child: Text('Kategori tidak ditemukan.'),
                    )
                  : ListView.builder(
                      padding: EdgeInsets.zero,
                      shrinkWrap: true,
                      itemCount: options.length,
                      itemBuilder: (context, index) {
                        final o = options.elementAt(index);
                        return ListTile(
                          dense: true,
                          title: Text('${o['keterangan']}',
                              overflow: TextOverflow.ellipsis),
                          onTap: () => onSelected(o),
                        );
                      },
                    ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildRow(int index) {
    final row = _rows[index];
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Colors.grey[50],
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.grey.shade300),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          // 1 baris penuh di layar lebar (tablet/landscape). Di HP
          // (sempit), field terlalu kecil kalau dipaksa 1 baris, jadi
          // dipecah jadi 2 baris supaya masih nyaman diketik.
          final isWide = constraints.maxWidth >= 640;

          final kategoriField = _buildKategoriField(row);

          final deskripsiField = TextField(
            controller: row.deskripsiCtrl,
            decoration: const InputDecoration(
              labelText: 'Deskripsi',
              isDense: true,
              border: OutlineInputBorder(),
            ),
          );

          final nominalField = TextField(
            controller: row.nominalCtrl,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(
              labelText: 'Nominal',
              isDense: true,
              border: OutlineInputBorder(),
            ),
          );

          final deleteBtn = IconButton(
            icon: const Icon(Icons.close, color: _red, size: 20),
            onPressed: () => _removeRow(index),
            tooltip: 'Hapus baris',
          );

          if (isWide) {
            return Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(flex: 3, child: kategoriField),
                const SizedBox(width: 8),
                Expanded(flex: 3, child: deskripsiField),
                const SizedBox(width: 8),
                Expanded(flex: 2, child: nominalField),
                deleteBtn,
              ],
            );
          }

          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(child: kategoriField),
                  deleteBtn,
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(flex: 3, child: deskripsiField),
                  const SizedBox(width: 8),
                  Expanded(flex: 2, child: nominalField),
                ],
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildImagesCard() {
    return Card(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text('Foto Nota (opsional)',
                    style: TextStyle(fontWeight: FontWeight.w600)),
                TextButton.icon(
                  onPressed: _pickImages,
                  icon: const Icon(Icons.add_photo_alternate_outlined),
                  label: const Text('Tambah'),
                ),
              ],
            ),
            if (_images.isNotEmpty)
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: List.generate(_images.length, (i) {
                  return Stack(
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: Image.file(
                          File(_images[i].path),
                          width: 80,
                          height: 80,
                          fit: BoxFit.cover,
                        ),
                      ),
                      Positioned(
                        top: -6,
                        right: -6,
                        child: IconButton(
                          icon: const Icon(Icons.cancel, color: _red, size: 20),
                          onPressed: () => _removeImage(i),
                        ),
                      ),
                    ],
                  );
                }),
              ),
          ],
        ),
      ),
    );
  }
}
