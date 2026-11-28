import 'package:flutter/material.dart';

enum PosAlertType { warning, error, info }

/// Dialog peringatan / error yang menonjol di tengah layar agar kasir
/// langsung menyadarinya (tidak mudah terlewat seperti SnackBar kecil di bawah).
Future<void> showPosAlert(
  BuildContext context, {
  required String title,
  required String message,
  PosAlertType type = PosAlertType.warning,
  String buttonLabel = 'Mengerti',
}) {
  final Color accentColor;
  final Color softBgColor;
  final IconData icon;

  switch (type) {
    case PosAlertType.warning:
      accentColor = const Color(0xFFE65100);
      softBgColor = const Color(0xFFFFF3E0);
      icon = Icons.warning_amber_rounded;
      break;
    case PosAlertType.error:
      accentColor = const Color(0xFFC62828);
      softBgColor = const Color(0xFFFFEBEE);
      icon = Icons.error_outline_rounded;
      break;
    case PosAlertType.info:
      accentColor = const Color(0xFF1565C0);
      softBgColor = const Color(0xFFE3F2FD);
      icon = Icons.info_outline_rounded;
      break;
  }

  return showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => Dialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      clipBehavior: Clip.antiAlias,
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 400),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              height: 6,
              width: double.infinity,
              color: accentColor,
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 22, 24, 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 60,
                    height: 60,
                    decoration: BoxDecoration(
                      color: softBgColor,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: accentColor.withValues(alpha: 0.35),
                        width: 2,
                      ),
                    ),
                    child: Icon(icon, size: 34, color: accentColor),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    title,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                      color: accentColor,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    message,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 15,
                      height: 1.4,
                      color: Colors.black87,
                    ),
                  ),
                  const SizedBox(height: 20),
                  SizedBox(
                    width: double.infinity,
                    height: 46,
                    child: ElevatedButton(
                      onPressed: () => Navigator.of(ctx).pop(),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: accentColor,
                        foregroundColor: Colors.white,
                        elevation: 0,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                      child: Text(
                        buttonLabel,
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

/// Notifikasi ringan (non-blocking) untuk status sukses / info singkat
/// yang tidak perlu menghentikan alur input kasir.
void showPosNotice(
  BuildContext context, {
  required String message,
  Color backgroundColor = const Color(0xFF1D273B),
  IconData icon = Icons.info_outline_rounded,
  Duration duration = const Duration(seconds: 2),
}) {
  final messenger = ScaffoldMessenger.of(context);
  messenger.clearSnackBars();
  messenger.showSnackBar(
    SnackBar(
      behavior: SnackBarBehavior.floating,
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      backgroundColor: backgroundColor,
      duration: duration,
      content: Row(
        children: [
          Icon(icon, color: Colors.white, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 14,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    ),
  );
}
