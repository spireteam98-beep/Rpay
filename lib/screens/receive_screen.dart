import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:qr_flutter/qr_flutter.dart';
import '../services/api_service.dart';
import '../state/kash_app_state.dart';
import '../widgets/bybit_wallet_ui.dart';
import '../constants/features.dart';
import '../widgets/touch_scale.dart';
import '../services/fareenn_links.dart';
import '../widgets/receive_qr_card.dart';

/// Real custody deposit address + QR code — the counterpart to Buy/Cash-in.
/// Fareenn currently derives one ETH address per user (Sepolia testnet),
/// so unlike a multi-chain exchange there's no coin/network picker here;
/// showing a selector for assets that don't exist would just be decorative.
class ReceiveScreen extends StatelessWidget {
  const ReceiveScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final appState = context.watch<KashAppState>();
    return Scaffold(
      backgroundColor: BybitPalette.bg,
      appBar: const BybitSubHeader('Receive'),
      body: SafeArea(
        child: SingleChildScrollView(
          physics: const BouncingScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 28),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if ((appState.walletNumber ?? '').isNotEmpty)
                ReceiveQrCard(
                  name: appState.profileName,
                  idLabel: 'Wallet ID',
                  idValue: appState.walletNumber!,
                  link: personPayLink(appState.walletNumber!),
                  shareText:
                      'Send me money on Fareenn. My Wallet ID is ${appState.walletNumber}.\n${personPayLink(appState.walletNumber!)}',
                )
              else
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 60),
                  child: Center(
                    child: CircularProgressIndicator(color: BybitPalette.accent),
                  ),
                ),
              const SizedBox(height: 18),
              const Text(
                'Fareenn users scan this code or enter your Wallet ID to pay you instantly. They can also use your phone number or email.',
                textAlign: TextAlign.center,
                style: TextStyle(color: BybitPalette.muted, fontSize: 13, height: 1.4),
              ),
              const SizedBox(height: 14),
              _walletIdCard(context, appState.walletId, appState.walletIdType),
              // HIDDEN FOR NOW (crypto/markets) - to bring back, build with --dart-define=CRYPTO_FEATURES=true
              if (cryptoFeaturesEnabled) ...[
              const SizedBox(height: 32),
              const Text(
                'Your deposit address',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 28,
                  fontWeight: FontWeight.w900,
                  letterSpacing: -0.6,
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                'Send ETH on Sepolia testnet to this address to fund your custody wallet.',
                style: TextStyle(color: BybitPalette.muted2, fontSize: 14),
              ),
              const SizedBox(height: 24),
              FutureBuilder<Map<String, dynamic>?>(
                future: ApiService.walletSummary(),
                builder: (context, snapshot) {
                  if (snapshot.connectionState != ConnectionState.done) {
                    return const Padding(
                      padding: EdgeInsets.symmetric(vertical: 60),
                      child: Center(
                        child: CircularProgressIndicator(
                          color: BybitPalette.accent,
                        ),
                      ),
                    );
                  }
                  final data = snapshot.data;
                  final address = data?['depositAddress'] as String?;
                  if (address == null || address.isEmpty) {
                    return BybitCard(
                      child: Text(
                        ApiService.hasSession
                            ? "Couldn't load your deposit address. Pull down to try again."
                            : 'Sign in to see your deposit address.',
                        style: const TextStyle(
                          color: BybitPalette.muted,
                          fontSize: 13,
                        ),
                      ),
                    );
                  }
                  final network =
                      data?['network'] as String? ?? 'Sepolia testnet';
                  return _addressContent(context, address, network);
                },
              ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// Whichever identifier (phone, email, or a custom username) the user
  /// picked as their Wallet ID during signup — the Send screen already
  /// accepts any of the three as the recipient (backend looks up
  /// `WHERE phone = $1 OR email = $2 OR username = $2`), but until now
  /// there was nowhere in the app telling a user *their own* ID is what
  /// they hand out to get paid.
  Widget _walletIdCard(BuildContext context, String walletId, String walletIdType) {
    final icon = switch (walletIdType) {
      'email' => Icons.alternate_email_rounded,
      'username' => Icons.badge_outlined,
      _ => Icons.phone_iphone_rounded,
    };
    final label = switch (walletIdType) {
      'email' => 'Also pay me by email',
      'username' => 'Also pay me by username',
      _ => 'Also pay me by phone',
    };
    final displayValue = walletIdType == 'username' ? '@$walletId' : walletId;
    return TouchScale(
      onTap: () {
        Clipboard.setData(ClipboardData(text: walletId));
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Copied'),
            backgroundColor: BybitPalette.surface2,
          ),
        );
      },
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          color: BybitPalette.surface,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: BybitPalette.accent.withValues(alpha: 0.35),
          ),
        ),
        child: Row(
          children: [
            Container(
              width: 46,
              height: 46,
              decoration: BoxDecoration(
                color: BybitPalette.accent.withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(16),
              ),
              child: Icon(icon, color: BybitPalette.accent, size: 22),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: const TextStyle(color: BybitPalette.muted, fontSize: 12),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    displayValue,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 17,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ],
              ),
            ),
            const Icon(
              Icons.copy_rounded,
              color: BybitPalette.accent,
              size: 20,
            ),
          ],
        ),
      ),
    );
  }

  Widget _addressContent(BuildContext context, String address, String network) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        BybitCard(
          child: Row(
            children: [
              Container(
                width: 46,
                height: 46,
                decoration: BoxDecoration(
                  color: BybitPalette.accent.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: const Icon(
                  Icons.link_rounded,
                  color: BybitPalette.accent,
                  size: 22,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Network',
                      style: TextStyle(color: BybitPalette.muted, fontSize: 12),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      network,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 20),
        Center(
          child: Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(24),
              boxShadow: const [
                BoxShadow(
                  color: Colors.black26,
                  blurRadius: 16,
                  offset: Offset(0, 6),
                ),
              ],
            ),
            child: QrImageView(
              data: address,
              size: 220,
              backgroundColor: Colors.white,
            ),
          ),
        ),
        const SizedBox(height: 20),
        const Text(
          'Deposit address',
          style: TextStyle(
            color: BybitPalette.muted,
            fontSize: 13,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 8),
        TouchScale(
          onTap: () {
            Clipboard.setData(ClipboardData(text: address));
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text('Address copied'),
                backgroundColor: BybitPalette.surface2,
              ),
            );
          },
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
            decoration: BoxDecoration(
              color: BybitPalette.surface,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: const Color(0xFF2C2C2E)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    address,
                    style: const TextStyle(
                      color: BybitPalette.muted2,
                      fontSize: 13.5,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                const Icon(
                  Icons.copy_rounded,
                  color: BybitPalette.accent,
                  size: 20,
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 24),
        BybitCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: const [
              Text(
                'Before you send',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 14,
                  fontWeight: FontWeight.w800,
                ),
              ),
              SizedBox(height: 10),
              _InfoLine(
                'Send only ETH, and only on Sepolia testnet — assets on other networks or mainnet ETH cannot be recovered.',
              ),
              _InfoLine(
                'This is a testnet address. Testnet ETH has no real-world value.',
              ),
              _InfoLine(
                'Deposits appear once the transaction is confirmed on-chain.',
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _InfoLine extends StatelessWidget {
  final String text;
  const _InfoLine(this.text);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Text(
        '•  $text',
        style: const TextStyle(
          color: BybitPalette.muted,
          fontSize: 12.5,
          height: 1.4,
        ),
      ),
    );
  }
}
