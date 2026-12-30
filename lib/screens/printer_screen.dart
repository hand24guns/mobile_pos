import 'package:flutter/material.dart';
import 'package:print_bluetooth_thermal/print_bluetooth_thermal.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../utils/printer_helper.dart';

class PrinterScreen extends StatefulWidget {
  const PrinterScreen({super.key});

  @override
  State<PrinterScreen> createState() => _PrinterScreenState();
}

class _PrinterScreenState extends State<PrinterScreen> {
  List<BluetoothInfo> _devices = [];
  String? _connectedMac;
  String? _connectedName;
  bool _isScanning = false;
  bool _isConnecting = false;

  // Setting layout cetak
  PrinterPaper _paper = PrinterPaper.mm58;
  bool _isTesting = false;
  bool _softCenter = false; // rata tengah dihitung manual oleh app

  @override
  void initState() {
    super.initState();
    _loadSavedPrinter();
  }

  Future<void> _loadSavedPrinter() async {
    final prefs = await SharedPreferences.getInstance();
    await PrinterHelper.loadSettings();
    if (!mounted) return;
    setState(() {
      _connectedMac = prefs.getString('printer_mac');
      _connectedName = prefs.getString('printer_name');
      _paper = PrinterHelper.paper;
      _softCenter = PrinterHelper.softCenter;
    });
  }

  Future<void> _saveLayout() async {
    await PrinterHelper.saveSettings(
      paper: _paper,
      softCenter: _softCenter,
    );
  }

  void _setPaper(PrinterPaper p) {
    setState(() => _paper = p);
    _saveLayout();
  }

  Future<void> _testPrint() async {
    if (!mounted) return;
    setState(() => _isTesting = true);
    try {
      final conn = await PrinterHelper.ensureSavedPrinterConnected();
      if (!mounted) return;
      if (!conn.connected) {
        _snack(
          conn.errorMessage ?? 'Printer belum terhubung. Connect dulu.',
          Colors.red,
        );
      } else {
        final ok = await PrinterHelper.printWidthTest();
        if (!mounted) return;
        _snack(
          ok ? 'Tes cetak dikirim' : 'Tes cetak gagal',
          ok ? Colors.green : Colors.red,
        );
      }
    } catch (_) {
      _snack('Gagal melakukan tes cetak. Periksa koneksi printer.', Colors.red);
    } finally {
      if (mounted) setState(() => _isTesting = false);
    }
  }

  void _snack(String msg, [Color? color]) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), backgroundColor: color),
    );
  }

  Future<void> _scanDevices() async {
    if (!mounted) return;
    setState(() => _isScanning = true);
    try {
      // F3-5: Minta izin Bluetooth sesuai versi Android SDK (tanpa lokasi).
      final granted = await PrinterHelper.ensureBluetoothPermissions(
        requestIfNeeded: true,
      );
      if (!mounted) return;

      if (!granted) {
        _snack(
          'Izin Bluetooth (Perangkat Terdekat) belum diizinkan. Buka Settings → Apps → Permissions.',
          Colors.red,
        );
        return;
      }

      final devices = await PrinterHelper.scanDevices();
      if (!mounted) return;
      setState(() => _devices = devices);

      if (_devices.isEmpty) {
        _snack('Tidak ada perangkat Bluetooth yang paired');
      }
    } catch (_) {
      _snack('Gagal memindai perangkat Bluetooth.', Colors.red);
    } finally {
      if (mounted) setState(() => _isScanning = false);
    }
  }

  Future<void> _connectPrinter(BluetoothInfo device) async {
    if (!PrinterHelper.isValidMacAddress(device.macAdress)) {
      _snack('Alamat MAC perangkat Bluetooth tidak valid.', Colors.red);
      return;
    }

    // F3-5: Konfirmasi eksplisit bila mengganti tujuan printer terpilih
    // untuk mencegah salah arah cetak struk ke perangkat lain.
    final prevMac = (_connectedMac ?? '').trim();
    if (prevMac.isNotEmpty &&
        prevMac.toUpperCase() != device.macAdress.trim().toUpperCase()) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Ganti Printer Terpilih?'),
          content: Text(
            'Tujuan cetak struk saat ini adalah ${_connectedName ?? prevMac} ($prevMac).\n\n'
            'Yakin ingin mengalihkan tujuan struk ke ${device.name} (${device.macAdress})?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Batal'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Ya, Ganti'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }

    setState(() => _isConnecting = true);
    try {
      final granted = await PrinterHelper.ensureBluetoothPermissions(
        requestIfNeeded: true,
      );
      if (!mounted) return;
      if (!granted) {
        _snack(
          'Izin Bluetooth (Perangkat Terdekat) belum diizinkan.',
          Colors.red,
        );
        return;
      }

      final result = await PrinterHelper.connect(device.macAdress);
      if (!mounted) return;
      if (result) {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('printer_mac', device.macAdress);
        await prefs.setString('printer_name', device.name);
        if (!mounted) return;
        setState(() {
          _connectedMac = device.macAdress;
          _connectedName = device.name;
        });
        _snack('Terhubung ke ${device.name}', Colors.green);
      } else {
        _snack('Gagal terhubung ke printer', Colors.red);
      }
    } catch (_) {
      _snack('Terjadi kesalahan saat menghubungkan ke printer.', Colors.red);
    } finally {
      if (mounted) setState(() => _isConnecting = false);
    }
  }

  Future<void> _disconnect() async {
    try {
      await PrinterHelper.disconnect();
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('printer_mac');
      await prefs.remove('printer_name');
      if (!mounted) return;
      setState(() {
        _connectedMac = null;
        _connectedName = null;
      });
      _snack('Printer disconnected');
    } catch (_) {
      _snack('Gagal memutus koneksi printer.', Colors.red);
    }
  }

  // ── Card ukuran kertas & posisi cetak ────────────────────────
  Widget _buildLayoutCard() {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Ukuran Kertas',
                style: TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: SegmentedButton<PrinterPaper>(
                segments: [
                  for (final p in PrinterPaper.values)
                    ButtonSegment<PrinterPaper>(
                      value: p,
                      label: Text(p.label),
                    ),
                ],
                selected: {_paper},
                showSelectedIcon: false,
                onSelectionChanged: (s) => _setPaper(s.first),
              ),
            ),
            const Divider(height: 24),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: const Text('Rata tengah manual',
                  style: TextStyle(fontWeight: FontWeight.w600)),
              subtitle: const Text(
                'Nyalakan jika printer 80mm dipasang kertas 58mm dan teks '
                'rata tengah (nama toko, NPWP, footer) bergeser ke kanan '
                'dan terpotong. Solusi permanen: pakai kertas sesuai '
                'ukuran printer.',
                style: TextStyle(fontSize: 11, color: Colors.grey),
              ),
              value: _softCenter,
              onChanged: (v) {
                setState(() => _softCenter = v);
                _saveLayout();
              },
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                ElevatedButton.icon(
                  onPressed: _isTesting ? null : _testPrint,
                  icon: _isTesting
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.print_outlined, size: 18),
                  label: const Text('Tes Cetak'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF1D273B),
                    foregroundColor: Colors.white,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        backgroundColor: const Color(0xFF1D273B),
        title: const Text('Pengaturan Printer',
            style: TextStyle(color: Colors.white)),
        iconTheme: const IconThemeData(color: Colors.white),
      ),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Status printer aktif
            if (_connectedName != null)
              Card(
                color: Colors.green.shade50,
                child: ListTile(
                  leading: const Icon(Icons.print, color: Colors.green),
                  title: Text(_connectedName!,
                      style: const TextStyle(fontWeight: FontWeight.bold)),
                  subtitle: Text(_connectedMac ?? ''),
                  trailing: TextButton(
                    onPressed: _disconnect,
                    child: const Text('Disconnect',
                        style: TextStyle(color: Colors.red)),
                  ),
                ),
              ),
            if (_connectedName == null)
              const Card(
                color: Color(0xFFFFF3E0),
                child: ListTile(
                  leading: Icon(Icons.print_disabled, color: Colors.orange),
                  title: Text('Belum ada printer terhubung'),
                ),
              ),
            // Ukuran kertas & posisi cetak
            _buildLayoutCard(),
            const SizedBox(height: 16),
            // Tombol scan
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                onPressed: _isScanning ? null : _scanDevices,
                icon: _isScanning
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.bluetooth_searching),
                label: Text(
                    _isScanning ? 'Scanning...' : 'Scan Perangkat Bluetooth'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF1D273B),
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
              ),
            ),
            const SizedBox(height: 16),
            // List device
            if (_devices.isNotEmpty) ...[
              const Text('Perangkat Tersedia:',
                  style: TextStyle(fontWeight: FontWeight.bold)),
              const SizedBox(height: 8),
              Expanded(
                child: ListView.builder(
                  itemCount: _devices.length,
                  itemBuilder: (_, i) {
                    final device = _devices[i];
                    final isActive = device.macAdress == _connectedMac;
                    return Card(
                      child: ListTile(
                        leading: Icon(
                          Icons.bluetooth,
                          color: isActive ? Colors.green : Colors.blue,
                        ),
                        title: Text(device.name),
                        subtitle: Text(device.macAdress),
                        trailing: isActive
                            ? const Chip(
                                label: Text('Connected'),
                                backgroundColor: Colors.green,
                                labelStyle: TextStyle(color: Colors.white),
                              )
                            : ElevatedButton(
                                onPressed: _isConnecting
                                    ? null
                                    : () => _connectPrinter(device),
                                child: const Text('Connect'),
                              ),
                      ),
                    );
                  },
                ),
              ),
            ],
            if (_devices.isEmpty && !_isScanning)
              const Center(
                child: Text('Tap "Scan" untuk mencari printer',
                    style: TextStyle(color: Colors.grey)),
              ),
          ],
        ),
      ),
    );
  }
}
