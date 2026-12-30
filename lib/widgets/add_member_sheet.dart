import 'package:flutter/material.dart';
import '../services/pos_data_service.dart';
import '../utils/input_validators.dart';

// ============================================================
// AddMemberSheet
//
// Dipanggil dari _PenjualanScreenState._showAddMemberSheet()
// Trigger: tap icon person_add di sebelah field member
//
// Flow:
//   1. User isi form (Nama*, HP*, Email, IG, Tgl Lahir)
//   2. Tap "Simpan"
//   3. POST cekHPMember → cek duplikat HP
//   4. POST insertMember → simpan ke dim_bp
//   5. Callback onSuccess(id, namaHP) → set member di state
// ============================================================

class AddMemberSheet extends StatefulWidget {
  final String token;
  final int organisasiID;
  final int storeID;

  /// Dipanggil setelah member berhasil disimpan.
  /// [memberID]  — dim_bp_id baru
  /// [display]   — string untuk ditampilkan di field member (nama - hp)
  /// [nama]      — nama saja (untuk provider)
  /// [email]     — email member (opsional, untuk pre-fill kirim email invoice)
  final void Function(int memberID, String display, String nama, String email)
      onSuccess;

  const AddMemberSheet({
    super.key,
    required this.token,
    required this.organisasiID,
    this.storeID = 0,
    required this.onSuccess,
  });

  @override
  State<AddMemberSheet> createState() => _AddMemberSheetState();
}

class _AddMemberSheetState extends State<AddMemberSheet> {
  final _namaCtrl    = TextEditingController();
  final _hpCtrl      = TextEditingController();
  final _emailCtrl   = TextEditingController();
  final _igCtrl      = TextEditingController();
  final _tglCtrl     = TextEditingController();

  final _formKey = GlobalKey<FormState>();
  bool _isSaving = false;

  @override
  void dispose() {
    _namaCtrl.dispose();
    _hpCtrl.dispose();
    _emailCtrl.dispose();
    _igCtrl.dispose();
    _tglCtrl.dispose();
    super.dispose();
  }

  // Validasi format HP: awali 08, panjang 10–13 digit
  String? _validateHP(String? val) {
    if (val == null || val.isEmpty) return 'No HP wajib diisi';
    final pattern = RegExp(r'^08[1-9][0-9]{7,10}$');
    if (!pattern.hasMatch(val)) {
      return 'Format HP: 08xxxxxxxxx (10–13 digit)';
    }
    return null;
  }

  Future<void> _simpan() async {
    if (!_formKey.currentState!.validate()) return;

    final nama  = _namaCtrl.text.trim();
    final hp    = _hpCtrl.text.trim();
    final email = _emailCtrl.text.trim();
    final ig    = _igCtrl.text.trim();
    final tgl   = _tglCtrl.text.trim();

    setState(() => _isSaving = true);

    try {
      // ── Step 1: Cek duplikat HP ──────────────────────────
      final cekRes = await PosDataService.checkMemberHp(
        hp: hp,
        organisasiId: widget.organisasiID,
      );

      if (cekRes['network_error'] == true) {
        if (mounted) {
          _showError(
            cekRes['message']?.toString() ??
                'Gagal memverifikasi nomor HP ke server. Coba lagi.',
          );
        }
        setState(() => _isSaving = false);
        return;
      }

      if (cekRes['exists'] == true || cekRes['success'] == true) {
        final rawMasked =
            (cekRes['nama_masked'] ?? cekRes['nama'] ?? '').toString().trim();
        final namaMasked =
            rawMasked.isNotEmpty ? PosDataService.maskName(rawMasked) : '';
        if (mounted) {
          _showError(
            namaMasked.isNotEmpty
                ? 'No HP sudah terdaftar atas nama $namaMasked'
                : 'No HP sudah terdaftar sebagai member',
          );
        }
        setState(() => _isSaving = false);
        return;
      }

      // ── Step 2: Insert member ─────────────────────────────
      final insertRes = await PosDataService.createMember(
        nama: nama,
        hp: hp,
        email: email,
        ig: ig,
        tglLahir: tgl,
        organisasiId: widget.organisasiID,
        storeId: widget.storeID,
      );

      if (insertRes['success'] == true) {
        final newID = PaymentParsing.parseIntSafe(insertRes['id']);
        if (newID <= 0) {
          _showError('Respons server tidak valid saat menyimpan member.');
        } else if (mounted) {
          Navigator.pop(context); // tutup sheet
          widget.onSuccess(newID, '$nama - $hp', nama, email);
        }
      } else {
        _showError(insertRes['message']?.toString() ?? 'Gagal menyimpan member. Coba lagi.');
      }
    } catch (e) {
      debugPrint('[AddMemberSheet._simpan] error: $e');
      _showError('Gagal menyimpan member. Periksa koneksi lalu coba lagi.');
    }

    if (mounted) setState(() => _isSaving = false);
  }

  void _showError(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), backgroundColor: Colors.red),
    );
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: DateTime(now.year - 20),
      firstDate: DateTime(1940),
      lastDate: now,
      helpText: 'Tanggal Lahir',
    );
    if (picked != null) {
      _tglCtrl.text =
          '${picked.year}-${picked.month.toString().padLeft(2, '0')}-${picked.day.toString().padLeft(2, '0')}';
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      // Geser form ke atas saat keyboard muncul
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: Container(
        decoration: const BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // ── Handle bar ──────────────────────────────────
            Container(
              margin: const EdgeInsets.only(top: 12),
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: Colors.grey.shade300,
                borderRadius: BorderRadius.circular(2),
              ),
            ),

            // ── Header ──────────────────────────────────────
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 4),
              child: Row(
                children: [
                  const Icon(Icons.person_add,
                      color: Color(0xFF1D273B), size: 22),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: Text(
                      'Tambah Member Baru',
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.bold,
                        color: Color(0xFF1D273B),
                      ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(context),
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(),
                  ),
                ],
              ),
            ),

            const Divider(height: 1),

            // ── Form ─────────────────────────────────────────
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
                child: Form(
                  key: _formKey,
                  child: Column(
                    children: [
                      // Nama (wajib)
                      TextFormField(
                        controller: _namaCtrl,
                        maxLength: InputValidators.maxTextFieldShort,
                        decoration: const InputDecoration(
                          labelText: 'Nama *',
                          border: OutlineInputBorder(),
                          isDense: true,
                          counterText: '',
                          prefixIcon: Icon(Icons.person_outline),
                        ),
                        textCapitalization: TextCapitalization.words,
                        validator: (v) {
                          if (v == null || v.trim().isEmpty) {
                            return 'Nama wajib diisi';
                          }
                          return InputValidators.validateMaxLength(
                            v,
                            maxLength: InputValidators.maxTextFieldShort,
                            fieldLabel: 'Nama',
                          );
                        },
                      ),
                      const SizedBox(height: 14),

                      // No HP (wajib)
                      TextFormField(
                        controller: _hpCtrl,
                        maxLength: 15,
                        decoration: const InputDecoration(
                          labelText: 'No HP / WA *',
                          border: OutlineInputBorder(),
                          isDense: true,
                          counterText: '',
                          prefixIcon: Icon(Icons.phone_android_outlined),
                          hintText: '08xxxxxxxxx',
                        ),
                        keyboardType: TextInputType.phone,
                        validator: _validateHP,
                      ),
                      const SizedBox(height: 14),

                      // Email (opsional — validasi format bila diisi)
                      TextFormField(
                        controller: _emailCtrl,
                        maxLength: InputValidators.maxTextFieldShort,
                        decoration: const InputDecoration(
                          labelText: 'Email',
                          border: OutlineInputBorder(),
                          isDense: true,
                          counterText: '',
                          prefixIcon: Icon(Icons.mail_outline),
                        ),
                        keyboardType: TextInputType.emailAddress,
                        validator: InputValidators.validateOptionalEmail,
                      ),
                      const SizedBox(height: 14),

                      // Instagram (opsional)
                      TextFormField(
                        controller: _igCtrl,
                        maxLength: 60,
                        decoration: const InputDecoration(
                          labelText: 'Akun Instagram',
                          border: OutlineInputBorder(),
                          isDense: true,
                          counterText: '',
                          prefixIcon: Icon(Icons.camera_alt_outlined),
                          hintText: '@username',
                        ),
                        validator: (v) => InputValidators.validateMaxLength(
                          v,
                          maxLength: 60,
                          fieldLabel: 'Akun Instagram',
                        ),
                      ),
                      const SizedBox(height: 14),

                      // Tanggal Lahir (opsional, date picker)
                      TextFormField(
                        controller: _tglCtrl,
                        readOnly: true,
                        decoration: InputDecoration(
                          labelText: 'Tanggal Lahir',
                          border: const OutlineInputBorder(),
                          isDense: true,
                          prefixIcon:
                              const Icon(Icons.calendar_today_outlined),
                          suffixIcon: _tglCtrl.text.isNotEmpty
                              ? IconButton(
                                  icon: const Icon(Icons.close, size: 18),
                                  onPressed: () =>
                                      setState(() => _tglCtrl.clear()),
                                )
                              : null,
                        ),
                        onTap: _pickDate,
                      ),
                      const SizedBox(height: 20),

                      // Tombol Simpan
                      SizedBox(
                        width: double.infinity,
                        height: 48,
                        child: ElevatedButton.icon(
                          onPressed: _isSaving ? null : _simpan,
                          icon: _isSaving
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : const Icon(Icons.save_outlined),
                          label: Text(_isSaving ? 'Menyimpan...' : 'Simpan Member'),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFF1D273B),
                            foregroundColor: Colors.white,
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(8)),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
