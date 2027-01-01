import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:share_plus/share_plus.dart';

import 'bybit_wallet_ui.dart';
import 'touch_scale.dart';

/// "Get paid" card: name, a QR code others scan to pay, the short ID
/// (Wallet ID 0001 / Merchant ID 001) and Share / Copy buttons. Used on
/// Receive, the agent dashboard and the merchant screen.
class ReceiveQrCard extends StatelessWidget {
  final String name;
  final String idLabel; // "Wallet ID" or "Merchant ID"
  final String idValue;
  final String link; // what the QR holds; opens a ready-to-pay screen
  final String shareText;

  const ReceiveQrCard({
    super.key,
    required this.name,
    required this.idLabel,
    required this.idValue,
    required this.link,
    required this.shareText,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(20, 22, 20, 18),
      decoration: BoxDecoration(
        color: BybitPalette.surface,
        borderRadius: BorderRadius.circular(24),
      ),
      child: Column(
        children: [
          Text(
            name,
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 18,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 16),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(20),
            ),
            child: QrImageView(
              data: link,
              size: 200,
              backgroundColor: Colors.white,
              eyeStyle: const QrEyeStyle(
                eyeShape: QrEyeShape.square,
                color: Colors.black,
              ),
              dataModuleStyle: const QrDataModuleStyle(
                dataModuleShape: QrDataModuleShape.square,
                color: Colors.black,
              ),
            ),
          ),
          const SizedBox(height: 16),
          Text(
            idLabel,
            style: const TextStyle(color: BybitPalette.muted, fontSize: 13),
          ),
          const SizedBox(height: 2),
          Text(
            idValue,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 32,
              fontWeight: FontWeight.w900,
              letterSpacing: 3,
            ),
          ),
          const SizedBox(height: 18),
          Row(
            children: [
              Expanded(
                child: _button(
                  icon: Icons.ios_share_rounded,
                  label: 'Share',
                  filled: true,
                  onTap: () => SharePlus.instance.share(ShareParams(text: shareText)),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _button(
                  icon: Icons.copy_rounded,
                  label: 'Copy ID',
                  filled: false,
                  onTap: () {
                    Clipboard.setData(ClipboardData(text: idValue));
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text('$idLabel $idValue copied')),
                    );
                  },
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _button({
    required IconData icon,
    required String label,
    required bool filled,
    required VoidCallback onTap,
  }) => TouchScale(
    onTap: onTap,
    child: Container(
      height: 48,
      decoration: BoxDecoration(
        color: filled ? BybitPalette.accent : BybitPalette.surface2,
        borderRadius: BorderRadius.circular(100),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, color: Colors.white, size: 18),
          const SizedBox(width: 8),
          Text(
            label,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 14,
              fontWeight: FontWeight.w800,
            ),
          ),
        ],
      ),
    ),
  );
}
