import 'package:material_ui/material_ui.dart';

import '../screens/digital_banking_screens.dart';
import '../services/api_service.dart';
import 'bybit_wallet_ui.dart';
import 'kash_widgets.dart';
import 'touch_scale.dart';

/// Home entry to digital banking (took the place of "Become an agent").
///
/// Three states:
///  - not turned on: "Start digital banking";
///  - turned on, setup not finished: "Finish your digital banking setup"
///    with the steps done so far;
///  - set up: the next payment due and a way in.
class HomeBankingCard extends StatefulWidget {
  const HomeBankingCard({super.key});

  @override
  State<HomeBankingCard> createState() => _HomeBankingCardState();
}

class _HomeBankingCardState extends State<HomeBankingCard> {
  Map<String, dynamic>? _setup;
  bool _enrolled = false;
  Map<String, dynamic>? _next;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final s = await ApiService.bankStatus();
      final enrolled = s['enrolled'] == true;
      final setup = s['setup'] as Map<String, dynamic>?;
      Map<String, dynamic>? next;
      if (enrolled && setup?['complete'] == true) {
        final d = await ApiService.bankDue(days: 30);
        final list = (d['events'] as List? ?? []).cast<Map<String, dynamic>>();
        next = list.where((e) => e['kind'] != 'PAYOUT').firstOrNull;
      }
      if (!mounted) return;
      setState(() {
        _enrolled = enrolled;
        _setup = setup;
        _next = next;
      });
    } catch (_) {
      // Keep the "Start" card if status can't be read.
    }
  }

  Future<void> _open() async {
    await Navigator.of(context).push(kashRoute(const DigitalBankingEntry()));
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final setup = _setup;
    final done = (setup?['done'] as num?)?.toInt() ?? 0;
    final total = (setup?['total'] as num?)?.toInt() ?? 5;
    final complete = setup?['complete'] == true;
    final inProgress = _enrolled && !complete;

    final String title;
    final String subtitle;
    final String action;
    if (!_enrolled) {
      title = 'Start digital banking';
      subtitle = 'Plan your year, sub-accounts, bills, budgets and loans';
      action = 'Start';
    } else if (inProgress) {
      final steps = (setup?['steps'] as List? ?? []).cast<Map<String, dynamic>>();
      final next = steps.where((s) => s['done'] != true).firstOrNull;
      title = 'Finish your digital banking setup';
      subtitle = next == null ? '$done of $total done' : '$done of $total done · next: ${next['title']}';
      action = 'Continue';
    } else {
      title = 'Digital banking';
      final n = _next;
      subtitle = n == null
          ? 'Nothing due in the next 30 days'
          : 'Next: ${n['title']} ${usd((n['left'] ?? n['amount']) as num)} · ${_short(n['date'] as String?)}';
      action = 'Open';
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: TouchScale(
        onTap: _open,
        child: Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              colors: [Color(0xFF2A0A0A), Color(0xFF1C1C1E)],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: BybitPalette.accent.withValues(alpha: 0.35)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 44,
                    height: 44,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: BybitPalette.accent.withValues(alpha: 0.18),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      inProgress ? Icons.checklist_rounded : Icons.account_balance_rounded,
                      color: BybitPalette.accent,
                      size: 22,
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w800),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          subtitle,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: BybitPalette.muted, fontSize: 12.5, height: 1.3),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    decoration: BoxDecoration(
                      color: BybitPalette.accent,
                      borderRadius: BorderRadius.circular(100),
                    ),
                    child: Text(
                      action,
                      style: const TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w800),
                    ),
                  ),
                ],
              ),
              if (inProgress) ...[
                const SizedBox(height: 14),
                Row(
                  children: [
                    for (var i = 0; i < total; i++) ...[
                      if (i > 0) const SizedBox(width: 6),
                      Expanded(
                        child: Container(
                          height: 6,
                          decoration: BoxDecoration(
                            color: i < done ? BybitPalette.accent : BybitPalette.surface2,
                            borderRadius: BorderRadius.circular(6),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  static const _m = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  static String _short(String? iso) {
    if (iso == null || iso.length < 10) return '';
    final d = DateTime.parse(iso);
    return '${d.day} ${_m[d.month - 1]}';
  }
}
