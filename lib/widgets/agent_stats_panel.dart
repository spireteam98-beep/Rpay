import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../services/api_service.dart';
import 'bybit_wallet_ui.dart';

/// The agent's own numbers: customers and merchants who joined with their
/// code, what those customers topped up, sent and spent, and commission.
class AgentStatsPanel extends StatefulWidget {
  const AgentStatsPanel({super.key});

  @override
  State<AgentStatsPanel> createState() => _AgentStatsPanelState();
}

class _AgentStatsPanelState extends State<AgentStatsPanel> {
  late Future<Map<String, dynamic>?> _future = ApiService.agentDashboard();

  static double _n(dynamic v) => double.tryParse(v?.toString() ?? '') ?? 0;
  static String _usd(dynamic v) =>
      '\$${NumberFormat('#,##0.00').format(_n(v))}';

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Map<String, dynamic>?>(
      future: _future,
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return const SizedBox(
            height: 120,
            child: Center(
              child: CircularProgressIndicator(color: BybitPalette.accent),
            ),
          );
        }
        final d = snap.data;
        if (d == null) {
          return TextButton(
            onPressed:
                () => setState(() => _future = ApiService.agentDashboard()),
            child: const Text(
              "Couldn't load your stats. Tap to retry.",
              style: TextStyle(color: BybitPalette.muted2),
            ),
          );
        }
        final c = (d['commission'] as Map?) ?? const {};
        final pct = _n(d['commissionPercent']);
        final recent = List<Map<String, dynamic>>.from(
          (d['recentCustomers'] as List?) ?? const [],
        );
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Commission headline.
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: BybitPalette.surface,
                borderRadius: BorderRadius.circular(18),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Commission earned',
                    style: TextStyle(color: BybitPalette.muted, fontSize: 13),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    _usd(c['totalUsd']),
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 28,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                  const SizedBox(height: 10),
                  _line('Last 30 days', _usd(c['last30DaysUsd'])),
                  _line(
                    'From top-ups (${pct == pct.roundToDouble() ? pct.toStringAsFixed(0) : pct.toString()}%)',
                    _usd(c['topUpUsd']),
                  ),
                  if (_n(c['onboardingUsd']) > 0)
                    _line('Earlier sign-up bonuses', _usd(c['onboardingUsd'])),
                  if (_n(c['otherUsd']) > 0)
                    _line('Other', _usd(c['otherUsd'])),
                ],
              ),
            ),
            const SizedBox(height: 12),
            // Counts and volumes, two per row.
            Row(
              children: [
                _tile(
                  'Customers',
                  '${d['customers'] ?? 0}',
                  '+${d['customersLast30Days'] ?? 0} this month',
                ),
                const SizedBox(width: 10),
                _tile(
                  'Merchants',
                  '${d['merchants'] ?? 0}',
                  'joined with your code',
                ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                _tile(
                  'Topped up',
                  _usd(d['toppedUpUsd']),
                  '${d['topUps'] ?? 0} top-ups',
                ),
                const SizedBox(width: 10),
                _tile('Sent', _usd(d['sentUsd']), '${d['sends'] ?? 0} sends'),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                _tile(
                  'Spent at shops',
                  _usd(d['spentUsd']),
                  '${d['payments'] ?? 0} payments',
                ),
                const SizedBox(width: 10),
                _tile(
                  'To withdraw',
                  _usd(c['balanceUsd']),
                  'commission balance',
                ),
              ],
            ),
            if (recent.isNotEmpty) ...[
              const SizedBox(height: 18),
              const Text(
                'Your customers',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 8),
              Container(
                decoration: BoxDecoration(
                  color: BybitPalette.surface,
                  borderRadius: BorderRadius.circular(18),
                ),
                child: Column(
                  children: [
                    for (var i = 0; i < recent.length; i++) ...[
                      if (i > 0)
                        const Divider(
                          height: 1,
                          indent: 16,
                          endIndent: 16,
                          color: BybitPalette.hairline,
                        ),
                      _customerRow(recent[i]),
                    ],
                  ],
                ),
              ),
            ],
          ],
        );
      },
    );
  }

  Widget _line(String label, String value) => SizedBox(
    height: 26,
    child: Row(
      children: [
        Text(
          label,
          style: const TextStyle(color: BybitPalette.muted2, fontSize: 13),
        ),
        const Spacer(),
        Text(
          value,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 13,
            fontWeight: FontWeight.w700,
          ),
        ),
      ],
    ),
  );

  Widget _tile(String label, String value, String note) => Expanded(
    child: Container(
      height: 92,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: BybitPalette.surface,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            label,
            style: const TextStyle(color: BybitPalette.muted, fontSize: 12.5),
          ),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              value,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 19,
                fontWeight: FontWeight.w900,
              ),
            ),
          ),
          Text(
            note,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: BybitPalette.muted2, fontSize: 11.5),
          ),
        ],
      ),
    ),
  );

  Widget _customerRow(Map<String, dynamic> c) {
    final joined = DateTime.tryParse(c['joinedAt']?.toString() ?? '');
    final id = c['walletId'] as String?;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  c['name'] as String? ?? '',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Text(
                  [
                    if (id != null) 'Wallet ID $id',
                    if (joined != null)
                      'joined ${DateFormat('d MMM yyyy').format(joined.toLocal())}',
                  ].join(' · '),
                  style: const TextStyle(
                    color: BybitPalette.muted,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
          Text(
            '${_usd(c['toppedUpUsd'])} topped up',
            style: const TextStyle(color: BybitPalette.muted2, fontSize: 12.5),
          ),
        ],
      ),
    );
  }
}
