import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../state/kash_app_state.dart';
import '../widgets/bybit_wallet_ui.dart';
import '../widgets/kash_widgets.dart';
import 'home_dashboard_screen.dart';
import 'market_screen.dart';
import 'merchant_pay_screen.dart';
import 'trading_screen.dart';
import '../constants/features.dart';
import 'wallet_screen.dart';

class MainNavigation extends StatefulWidget {
  const MainNavigation({super.key});

  @override
  State<MainNavigation> createState() => _MainNavigationState();
}

class _MainNavigationState extends State<MainNavigation> {
  int _currentIndex = 0;

  /// Tabs are built the first time they're opened (then kept alive by the
  /// IndexedStack), so login only renders — and only fetches data for —
  /// the wallet. Markets/Trade no longer fire their API calls up front.
  static const int _tabCount = 4;
  final Set<int> _visited = {0};

  Widget _buildTab(int index) {
    switch (index) {
      case 0:
        return const WalletScreen();
      case 1:
        return const MarketScreen();
      case 2:
        return const TradingScreen();
      default:
        return const HomeDashboardScreen();
    }
  }

  static const _barColor = Color(0xFF151515);

  @override
  void initState() {
    super.initState();
    // Replace the local placeholder balances with the real Postgres-backed
    // numbers as soon as the app shell is up.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) context.read<KashAppState>().syncFromBackend();
    });
  }

  void _select(int index) {
    HapticFeedback.selectionClick();
    setState(() {
      _currentIndex = index;
      _visited.add(index);
    });
  }

  void _openPay() {
    HapticFeedback.mediumImpact();
    // Pay = pay a business (QR code or till number). Sending to a person
    // stays on Home > Send.
    Navigator.of(context).push(kashRoute(const MerchantPayScreen()));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: IndexedStack(
        index: _currentIndex,
        children: [
          for (var i = 0; i < _tabCount; i++)
            _visited.contains(i) ? _buildTab(i) : const SizedBox.shrink(),
        ],
      ),
      // Flat, full-width tab bar docked to the screen edge with a raised
      // red "Pay" button in the centre slot, per the wallet reference.
      bottomNavigationBar: Container(
        decoration: const BoxDecoration(
          color: _barColor,
          border: Border(top: BorderSide(color: Color(0xFF262628))),
        ),
        child: SafeArea(
          top: false,
          child: SizedBox(
            height: 66,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _tab(0, Icons.home_outlined, Icons.home_rounded, 'Home'),
                // HIDDEN FOR NOW (crypto/markets) - to bring back, build with --dart-define=CRYPTO_FEATURES=true
                if (cryptoFeaturesEnabled)
                _tab(
                  1,
                  Icons.candlestick_chart_outlined,
                  Icons.candlestick_chart_rounded,
                  'Markets',
                ),
                Expanded(child: _payButton()),
                // HIDDEN FOR NOW (crypto/markets) - to bring back, build with --dart-define=CRYPTO_FEATURES=true
                if (cryptoFeaturesEnabled)
                _tab(
                  2,
                  Icons.swap_vert_circle_outlined,
                  Icons.swap_vert_circle_rounded,
                  'Trade',
                ),
                _tab(3, Icons.grid_view_outlined, Icons.grid_view_rounded, 'Hub'),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _tab(int index, IconData icon, IconData activeIcon, String label) {
    final selected = _currentIndex == index;
    final color = selected ? Colors.white : BybitPalette.muted;
    return Expanded(
      child: InkResponse(
        onTap: () => _select(index),
        radius: 36,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              selected ? activeIcon : icon,
              color: selected ? BybitPalette.accentIcon : color,
              size: 25,
            ),
            const SizedBox(height: 4),
            Text(
              label,
              style: TextStyle(
                color: color,
                fontSize: 11.5,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _payButton() {
    return GestureDetector(
      onTap: _openPay,
      behavior: HitTestBehavior.opaque,
      child: Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.center,
        children: [
          Positioned(
            top: -24,
            child: Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                color: BybitPalette.accent,
                shape: BoxShape.circle,
                border: Border.all(color: _barColor, width: 4),
                boxShadow: [
                  BoxShadow(
                    color: BybitPalette.accent.withValues(alpha: 0.35),
                    blurRadius: 16,
                    offset: const Offset(0, 6),
                  ),
                ],
              ),
              child: const Icon(
                Icons.qr_code_scanner_rounded,
                color: Colors.white,
                size: 26,
              ),
            ),
          ),
          const Positioned(
            bottom: 9,
            child: Text(
              'Pay',
              style: TextStyle(
                color: Colors.white,
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
