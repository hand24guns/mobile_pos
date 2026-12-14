import 'package:flutter/material.dart';
import '../local/local_sync_monitor_repository.dart';
import '../services/auth_service.dart';
import '../services/api_service.dart';
import '../services/sync_engine.dart';
import '../widgets/unsynced_guard_dialog.dart';
import 'home_screen.dart';

/// Palet warna login screen (basis: #151F2C)
class _LoginColors {
  // Gradient background (gelap -> utama -> sedikit lebih terang)
  static const Color bgDark = Color(0xFF0B121B);
  static const Color bgMain = Color(0xFF151F2C);
  static const Color bgLight = Color(0xFF1F2E42);

  // Surface dialog
  static const Color surface = Color(0xFF1A2636);

  // Aksen (fokus input, tombol, dekorasi)
  static const Color accent = Color(0xFF38BDF8);
  static const Color buttonStart = Color(0xFF2563EB);
  static const Color buttonEnd = Color(0xFF0EA5E9);
}

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _usernameController = TextEditingController();
  final _passwordController = TextEditingController();

  bool _isLoading = false;
  bool _obscurePassword = true;

  Future<void> _login() async {
    if (_usernameController.text.isEmpty || _passwordController.text.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Username dan password harus diisi'),
        ),
      );
      return;
    }

    setState(() => _isLoading = true);

    final result = await AuthService.login(
      _usernameController.text.trim(),
      _passwordController.text.trim(),
    );

    setState(() => _isLoading = false);

    if (result['success'] == true) {
      if (mounted) {
        Navigator.pushReplacement(
          context,
          MaterialPageRoute(
            builder: (_) => const HomeScreen(),
          ),
        );
      }
    } else {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              result['message'] ?? 'Login gagal',
            ),
          ),
        );
      }
    }
  }

  // ---------------------------------------------------------------------
  // Pengaturan Base URL (multi-domain)
  // ---------------------------------------------------------------------

  Future<void> _showBaseUrlDialog() async {
    final controller = TextEditingController(
      text: ApiService.isCustomBaseUrl ? ApiService.baseUrl : '',
    );

    await showDialog(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (dialogContext, setDialogState) {
            return AlertDialog(
              backgroundColor: _LoginColors.surface,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
              title: const Text(
                'Pengaturan Server',
                style: TextStyle(color: Colors.white),
              ),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Default: ${ApiService.defaultBaseUrl}',
                    style: TextStyle(
                      color: Colors.white54,
                      fontSize: 12,
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: controller,
                    autofocus: true,
                    style: const TextStyle(color: Colors.black87),
                    keyboardType: TextInputType.url,
                    decoration: InputDecoration(
                      hintText: 'https://domain-anda.com/api',
                      hintStyle: const TextStyle(color: Colors.grey),
                      filled: true,
                      fillColor: Colors.white,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide.none,
                      ),
                    ),
                  ),
                  const SizedBox(height: 4),
                  const Text(
                    'Kosongkan lalu tekan Simpan untuk kembali ke default.',
                    style: TextStyle(color: Colors.white38, fontSize: 11),
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: const Text('Batal'),
                ),
                TextButton(
                  onPressed: () async {
                    final oldUrl = ApiService.baseUrl;
                    final targetUrl = ApiService.normalizeBaseUrl(null);
                    if (targetUrl != oldUrl) {
                      final unsynced =
                          await LocalSyncMonitorRepository.getUnsyncedSummary(
                        baseUrlOverride: oldUrl,
                      );
                      if (!dialogContext.mounted) return;
                      if (unsynced.hasAnyUnsynced) {
                        final proceed = await showUnsyncedOutboxWarningDialog(
                          context: dialogContext,
                          summary: unsynced,
                          actionTitle: 'Ganti Server — Ada Antrean Belum Sync',
                          confirmLabel: 'Tetap Reset Server',
                          explanation:
                              'Server saat ini ($oldUrl) masih memiliki transaksi lokal yang belum tersinkronisasi.',
                          showOpenQueueButton: false,
                        );
                        if (!proceed || !dialogContext.mounted) return;
                      }
                    }
                    await ApiService.setBaseUrl(null);
                    await SyncEngine.instance.refreshCounts();
                    if (mounted && dialogContext.mounted) {
                      Navigator.pop(dialogContext);
                      _showSnack(
                        ApiService.baseUrl != oldUrl
                            ? 'URL server direset ke default. Sesi lama direset (antrean lokal tetap aman).'
                            : 'URL server direset ke default',
                      );
                    }
                  },
                  child: const Text('Reset'),
                ),
                ElevatedButton(
                  onPressed: () async {
                    final oldUrl = ApiService.baseUrl;
                    final value = controller.text.trim();
                    final targetUrl = ApiService.normalizeBaseUrl(
                      value.isEmpty ? null : value,
                    );
                    if (targetUrl != oldUrl) {
                      final unsynced =
                          await LocalSyncMonitorRepository.getUnsyncedSummary(
                        baseUrlOverride: oldUrl,
                      );
                      if (!dialogContext.mounted) return;
                      if (unsynced.hasAnyUnsynced) {
                        final proceed = await showUnsyncedOutboxWarningDialog(
                          context: dialogContext,
                          summary: unsynced,
                          actionTitle: 'Ganti Server — Ada Antrean Belum Sync',
                          confirmLabel: 'Tetap Ganti Server',
                          explanation:
                              'Server saat ini ($oldUrl) masih memiliki transaksi lokal yang belum tersinkronisasi.',
                          showOpenQueueButton: false,
                        );
                        if (!proceed || !dialogContext.mounted) return;
                      }
                    }
                    await ApiService.setBaseUrl(
                      value.isEmpty ? null : value,
                    );
                    await SyncEngine.instance.refreshCounts();
                    if (mounted && dialogContext.mounted) {
                      Navigator.pop(dialogContext);
                      _showSnack(
                        ApiService.baseUrl != oldUrl
                            ? 'URL server disimpan: ${ApiService.baseUrl}. Sesi lama direset (antrean lokal tetap aman).'
                            : 'URL server disimpan: ${ApiService.baseUrl}',
                      );
                    }
                  },
                  child: const Text('Simpan'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  void _showSnack(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;

    final isLandscape = size.width > size.height;
    final isSmallHeight = size.height <= 600;

    return Scaffold(
      resizeToAvoidBottomInset: true,
      body: Stack(
        children: [
          Container(
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  _LoginColors.bgDark,
                  _LoginColors.bgMain,
                  _LoginColors.bgLight,
                ],
              ),
            ),
          ),
          _buildBubble(
            size: 260,
            top: -80,
            left: -50,
            opacity: 0.05,
          ),
          _buildBubble(
            size: 180,
            top: 120,
            left: 150,
            opacity: 0.03,
          ),
          _buildBubble(
            size: 320,
            top: 450,
            left: -120,
            opacity: 0.05,
          ),
          Positioned(
            right: 120,
            bottom: -80,
            child: Container(
              width: 250,
              height: 250,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: _LoginColors.accent.withValues(alpha: 0.05),
              ),
            ),
          ),
          SafeArea(
            child: LayoutBuilder(
              builder: (context, constraints) {
                return SingleChildScrollView(
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      minHeight: constraints.maxHeight,
                    ),
                    child: isLandscape
                        ? _buildLandscape(isSmallHeight)
                        : _buildPortrait(),
                  ),
                );
              },
            ),
          ),
          // Ikon setting base URL — pojok kanan atas, di atas SafeArea
          SafeArea(
            child: Align(
              alignment: Alignment.topRight,
              child: IconButton(
                icon:
                    const Icon(Icons.settings_ethernet, color: Colors.white54),
                tooltip: 'Pengaturan Server',
                onPressed: _showBaseUrlDialog,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBubble({
    required double size,
    required double top,
    required double left,
    double opacity = 0.05,
  }) {
    return Positioned(
      top: top,
      left: left,
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: Colors.white.withValues(alpha: opacity),
        ),
      ),
    );
  }

  Widget _buildLandscape(bool isSmallHeight) {
    return SizedBox(
      height: MediaQuery.of(context).size.height,
      child: Row(
        children: [
          Expanded(
            flex: 5,
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Image.asset(
                    'assets/icon/aibipi_pos.png',
                    height: 110,
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'v1.8.1',
                    style: TextStyle(
                      color: Colors.white54,
                      fontSize: 13,
                    ),
                  ),
                ],
              ),
            ),
          ),
          Expanded(
            flex: 5,
            child: Align(
              alignment: const Alignment(0, -0.12),
              child: SizedBox(
                width: 460,
                child: _buildLoginCard(),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPortrait() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            maxWidth: 420,
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              SizedBox(
                height: 140,
                child: Center(
                  child: Image.asset(
                    'assets/icon/aibipi_pos.png',
                    fit: BoxFit.contain,
                  ),
                ),
              ),
              const SizedBox(height: 12),
              const Text(
                'v1.8.1',
                style: TextStyle(
                  color: Colors.white54,
                  fontSize: 14,
                ),
              ),
              const SizedBox(height: 32),
              _buildLoginCard(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildFeatureRow(
    IconData icon,
    String title,
  ) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Row(
        children: [
          Icon(
            icon,
            color: Colors.white70,
            size: 20,
          ),
          const SizedBox(width: 12),
          Text(
            title,
            style: const TextStyle(
              color: Colors.white70,
              fontSize: 15,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLoginCard() {
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(30),
        color: Colors.white.withValues(alpha: 0.06),
        border: Border.all(
          color: Colors.white.withValues(alpha: 0.10),
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.35),
            blurRadius: 30,
            offset: const Offset(0, 15),
          ),
        ],
      ),
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'Login',
              style: TextStyle(
                color: Colors.white,
                fontSize: 34,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 12),
            const Text(
              'Silahkan login untuk melanjutkan',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: Colors.white70,
                fontSize: 15,
              ),
            ),
            const SizedBox(height: 32),
            TextField(
              controller: _usernameController,
              style: const TextStyle(
                color: Colors.white,
              ),
              decoration: InputDecoration(
                filled: true,
                fillColor: Colors.white.withValues(alpha: 0.05),
                labelText: 'Username',
                labelStyle: const TextStyle(color: Colors.white70),
                floatingLabelStyle: const TextStyle(color: _LoginColors.accent),
                prefixIcon: const Icon(
                  Icons.person_outline,
                  color: Colors.white70,
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(16),
                  borderSide: BorderSide(
                    color: Colors.white.withValues(alpha: 0.12),
                  ),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(16),
                  borderSide: const BorderSide(
                    color: _LoginColors.accent,
                    width: 1.5,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 18),
            TextField(
              controller: _passwordController,
              obscureText: _obscurePassword,
              style: const TextStyle(
                color: Colors.white,
              ),
              decoration: InputDecoration(
                filled: true,
                fillColor: Colors.white.withValues(alpha: 0.05),
                labelText: 'Password',
                labelStyle: const TextStyle(color: Colors.white70),
                floatingLabelStyle: const TextStyle(color: _LoginColors.accent),
                prefixIcon: const Icon(
                  Icons.lock_outline,
                  color: Colors.white70,
                ),
                suffixIcon: IconButton(
                  icon: Icon(
                    _obscurePassword ? Icons.visibility : Icons.visibility_off,
                    color: Colors.white70,
                  ),
                  onPressed: () {
                    setState(() {
                      _obscurePassword = !_obscurePassword;
                    });
                  },
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(16),
                  borderSide: BorderSide(
                    color: Colors.white.withValues(alpha: 0.12),
                  ),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(16),
                  borderSide: const BorderSide(
                    color: _LoginColors.accent,
                    width: 1.5,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 28),
            SizedBox(
              width: double.infinity,
              height: 58,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(16),
                  gradient: const LinearGradient(
                    begin: Alignment.centerLeft,
                    end: Alignment.centerRight,
                    colors: [
                      _LoginColors.buttonStart,
                      _LoginColors.buttonEnd,
                    ],
                  ),
                ),
                child: ElevatedButton(
                  onPressed: _isLoading ? null : _login,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.transparent,
                    shadowColor: Colors.transparent,
                  ),
                  child: _isLoading
                      ? const CircularProgressIndicator(
                          color: Colors.white,
                        )
                      : const Text(
                          'LOGIN',
                          style: TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                            letterSpacing: 1,
                            fontSize: 16,
                          ),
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
