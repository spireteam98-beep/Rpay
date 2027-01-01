import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../screens/stablecoin_screen.dart';
import '../services/api_service.dart';
import 'bybit_wallet_ui.dart';
import 'kash_widgets.dart';
import 'touch_scale.dart';

/// Home: the customer's USDT / USDC balances with Buy and Sell. Only built
/// when `stablecoinFeaturesEnabled` (off in normal builds).
class HomeStablecoinCard extends StatefulWidget {
  const HomeStablecoinCard({super.key});

  @override
  State<HomeStablecoinCard> createState() => _HomeStablecoinCardState();
}

class _HomeStablecoinCardState extends State<HomeStablecoinCard> {
  static final _fmt = NumberFormat('#,##0.00');
  Map<String, double> _balances = const {'USDT': 0, 'USDC': 0};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final o = await ApiService.stablecoinOverview();
      final b = <String, double>{};
      for (final a in (o['assets'] as List? ?? const [])) {
        b[(a as Map)['asset'] as String] = (a['balance'] as num).toDouble();
      }
      if (mounted) setState(() => _balances = {'USDT': 0, 'USDC': 0, ...b});
    } catch (_) {
      // Balances stay at what we last showed; the screen itself reports errors.
    }
  }

  Future<void> _open(String side) async {
    await Navigator.of(
      context,
    ).push(kashRoute(StablecoinScreen(initialSide: side)));
    _load();
  }

  @override
  Widget build(BuildContext context) {
    Widget coin(String asset) => Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            asset,
            style: const TextStyle(
              color: BybitPalette.muted,
              fontSize: 12.5,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            _fmt.format(_balances[asset] ?? 0),
            style: const TextStyle(
              color: Colors.white,
              fontSize: 20,
              fontWeight: FontWeight.w900,
            ),
          ),
        ],
      ),
    );
    Widget button(String label, String side, {bool primary = false}) =>
        Expanded(
          child: TouchScale(
            onTap: () => _open(side),
            child: Container(
              height: 42,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: primary ? BybitPalette.accent : BybitPalette.surface2,
                borderRadius: BorderRadius.circular(100),
              ),
              child: Text(
                label,
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
          ),
        );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Container(
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          color: BybitPalette.surface,
          borderRadius: BorderRadius.circular(20),
        ),
        child: Column(
          children: [
            Row(children: [coin('USDT'), coin('USDC')]),
            const SizedBox(height: 16),
            Row(
              children: [
                button('Buy', 'BUY', primary: true),
                const SizedBox(width: 10),
                button('Sell', 'SELL'),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
