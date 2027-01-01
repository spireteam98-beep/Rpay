part of 'digital_banking_screens.dart';

// ─────────────────────────────────────────────────────────────────────────
// Digital banking home: five tabs (Home, Calendar, Accounts, Bills, Plan),
// setup progress, charts, the payment calendar, sub-accounts with cards,
// and prepaid monthly bills.
// ─────────────────────────────────────────────────────────────────────────

const _subGradients = <List<Color>>[
  [Color(0xFFD0102A), Color(0xFF4A0010)],
  [Color(0xFF2F74D0), Color(0xFF0B2347)],
  [Color(0xFF12A37E), Color(0xFF06382B)],
  [Color(0xFFE09A1B), Color(0xFF4D2F02)],
  [Color(0xFF8456C4), Color(0xFF26143D)],
  [Color(0xFF546E7A), Color(0xFF101619)],
];
List<Color> subGradient(dynamic i) => _subGradients[((i as num?)?.toInt() ?? 0) % _subGradients.length];

const _chartColors = [
  Color(0xFFFF4D5E),
  Color(0xFF6CB8F2),
  Color(0xFFFFC857),
  Color(0xFF20C997),
  Color(0xFFB388FF),
  Color(0xFFFF8A65),
  Color(0xFF90A4AE),
];

Color kindColor(String? k) => switch (k) {
  'PLAN' => _blue,
  'BILL' => _gold,
  'REPAYMENT' => BybitPalette.accentSoft,
  'PAYOUT' => _teal,
  _ => BybitPalette.muted,
};

IconData kindIcon(String? k) => switch (k) {
  'PLAN' => Icons.event_note_rounded,
  'BILL' => Icons.receipt_long_rounded,
  'REPAYMENT' => Icons.request_quote_rounded,
  'PAYOUT' => Icons.send_rounded,
  _ => Icons.circle,
};

String kindLabel(String? k) => switch (k) {
  'PLAN' => 'Planned payment',
  'BILL' => 'Prepaid bill',
  'REPAYMENT' => 'Loan repayment',
  'PAYOUT' => 'Paid from your loan',
  _ => '',
};

String _shortDate(String? iso) {
  if (iso == null || iso.length < 10) return '';
  final d = DateTime.parse(iso);
  return '${d.day} ${_months[d.month - 1]}';
}

String _monthKey(DateTime d) => '${d.year}-${d.month.toString().padLeft(2, '0')}';

/// A section heading with room above it, so sections stand apart.
class _Section extends StatelessWidget {
  final String title;
  final String? subtitle;
  final String? action;
  final VoidCallback? onAction;
  const _Section(this.title, {this.subtitle, this.action, this.onAction});

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(2, 28, 2, 12),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: const TextStyle(color: Colors.white, fontSize: 19, fontWeight: FontWeight.w900)),
              if (subtitle != null) ...[
                const SizedBox(height: 2),
                Text(subtitle!, style: const TextStyle(color: BybitPalette.muted, fontSize: 12.5)),
              ],
            ],
          ),
        ),
        if (action != null)
          GestureDetector(
            onTap: onAction,
            child: Padding(
              padding: const EdgeInsets.only(left: 12, bottom: 2),
              child: Text(action!, style: const TextStyle(color: BybitPalette.accentSoft, fontWeight: FontWeight.w800)),
            ),
          ),
      ],
    ),
  );
}

/// Date block used in schedules: day number over short month.
class _DateBadge extends StatelessWidget {
  final String iso;
  final Color color;
  const _DateBadge(this.iso, {this.color = Colors.white});

  @override
  Widget build(BuildContext context) {
    final d = DateTime.parse(iso);
    return Container(
      width: 48,
      padding: const EdgeInsets.symmetric(vertical: 7),
      decoration: BoxDecoration(color: BybitPalette.surface2, borderRadius: BorderRadius.circular(13)),
      child: Column(
        children: [
          Text('${d.day}', style: TextStyle(color: color, fontSize: 18, fontWeight: FontWeight.w900, height: 1.1)),
          Text(_months[d.month - 1].toUpperCase(), style: const TextStyle(color: BybitPalette.muted, fontSize: 10.5, fontWeight: FontWeight.w800)),
        ],
      ),
    );
  }
}

/// One dated money event (plan, prepaid bill, repayment, loan payout).
class _EventRow extends StatelessWidget {
  final Map<String, dynamic> e;
  final VoidCallback? onTap;
  const _EventRow(this.e, {this.onTap});

  @override
  Widget build(BuildContext context) {
    final kind = e['kind'] as String?;
    final status = e['status'] as String?;
    final late = status == 'LATE';
    final settled = status == 'PAID' || status == 'DONE';
    final amount = _n(e['left'] ?? e['amount']);
    final sub = [
      kindLabel(kind),
      if (e['company'] != null) e['company'],
      if (e['methodName'] != null && kind != 'REPAYMENT') e['methodName'],
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: TouchScale(
        onTap: onTap ?? () {},
        child: _Panel(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              _DateBadge(e['date'] as String, color: late ? BybitPalette.red : Colors.white),
              const SizedBox(width: 12),
              Container(width: 4, height: 38, decoration: BoxDecoration(color: kindColor(kind), borderRadius: BorderRadius.circular(4))),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      e['title'] ?? '',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w800,
                        decoration: settled ? TextDecoration.lineThrough : null,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: BybitPalette.muted, fontSize: 12)),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(usd(amount), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900)),
                  if (late || settled || status == 'PREPAID') ...[
                    const SizedBox(height: 4),
                    _Chip(
                      late ? 'Late' : status == 'PREPAID' ? 'Prepaid' : 'Paid',
                      late ? BybitPalette.red : status == 'PREPAID' ? _gold : _teal,
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Donut chart: planned spend by category.
class _Donut extends StatelessWidget {
  final List<(String, num)> parts;
  final double size;
  final Widget center;
  const _Donut(this.parts, {required this.center, this.size = 140});

  @override
  Widget build(BuildContext context) => SizedBox(
    width: size,
    height: size,
    child: CustomPaint(painter: _DonutPainter(parts.map((p) => p.$2.toDouble()).toList()), child: Center(child: center)),
  );
}

class _DonutPainter extends CustomPainter {
  final List<double> values;
  _DonutPainter(this.values);

  @override
  void paint(Canvas canvas, Size size) {
    final rect = (Offset.zero & size).deflate(10);
    final p = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 18
      ..strokeCap = StrokeCap.butt;
    final total = values.fold<double>(0, (a, b) => a + b);
    if (total <= 0) {
      canvas.drawArc(rect, 0, math.pi * 2, false, p..color = BybitPalette.surface2);
      return;
    }
    var start = -math.pi / 2;
    const gap = 0.03;
    for (var i = 0; i < values.length; i++) {
      final sweep = math.pi * 2 * values[i] / total;
      canvas.drawArc(rect, start + gap / 2, math.max(0.01, sweep - gap), false, p..color = _chartColors[i % _chartColors.length]);
      start += sweep;
    }
  }

  @override
  bool shouldRepaint(covariant _DonutPainter old) => old.values.join(',') != values.join(',');
}

Widget _legendDot(Color c) => Container(width: 10, height: 10, decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(3)));

// ── The shell with bottom tabs ────────────────────────────────────────────

class DigitalBankingDashboard extends StatefulWidget {
  const DigitalBankingDashboard({super.key});

  @override
  State<DigitalBankingDashboard> createState() => _DigitalBankingDashboardState();
}

class _DigitalBankingDashboardState extends State<DigitalBankingDashboard> {
  Map<String, dynamic>? _d;
  int _tab = 0;
  int _refresh = 0;

  static const _titles = ['Digital banking', 'Calendar', 'Accounts', 'Prepaid bills', 'Plan'];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final d = await ApiService.bankDashboard();
      if (mounted) {
        setState(() {
          _d = d;
          _refresh++;
        });
      }
    } catch (e) {
      if (mounted) _err(context, e);
    }
  }

  Future<void> _open(Widget screen) async {
    await Navigator.of(context).push(kashRoute(screen));
    _load();
  }

  Future<void> _sheetThenReload(Future<bool?> Function() show) async {
    final ok = await show();
    if (ok == true) _load();
  }

  @override
  Widget build(BuildContext context) {
    final d = _d;
    return Scaffold(
      backgroundColor: BybitPalette.bg,
      appBar: BybitSubHeader(_titles[_tab]),
      body: SafeArea(
        bottom: false,
        child:
            d == null
                ? const Center(child: CircularProgressIndicator(color: BybitPalette.accent))
                : IndexedStack(
                  index: _tab,
                  children: [
                    _OverviewTab(d: d, host: this),
                    _CalendarTab(refresh: _refresh, host: this),
                    _AccountsTab(d: d, refresh: _refresh, host: this),
                    _BillsTab(refresh: _refresh, host: this),
                    _PlanTab(d: d, host: this),
                  ],
                ),
      ),
      bottomNavigationBar: NavigationBarTheme(
        data: NavigationBarThemeData(
          backgroundColor: BybitPalette.surface,
          indicatorColor: BybitPalette.accent.withValues(alpha: 0.22),
          labelTextStyle: WidgetStateProperty.resolveWith(
            (s) => TextStyle(
              color: s.contains(WidgetState.selected) ? Colors.white : BybitPalette.muted,
              fontSize: 11.5,
              fontWeight: FontWeight.w800,
            ),
          ),
          iconTheme: WidgetStateProperty.resolveWith(
            (s) => IconThemeData(color: s.contains(WidgetState.selected) ? BybitPalette.accentSoft : BybitPalette.muted),
          ),
        ),
        child: NavigationBar(
          selectedIndex: _tab,
          height: 68,
          onDestinationSelected: (i) => setState(() => _tab = i),
          destinations: const [
            NavigationDestination(icon: Icon(Icons.space_dashboard_rounded), label: 'Home'),
            NavigationDestination(icon: Icon(Icons.calendar_month_rounded), label: 'Calendar'),
            NavigationDestination(icon: Icon(Icons.account_balance_wallet_rounded), label: 'Accounts'),
            NavigationDestination(icon: Icon(Icons.receipt_long_rounded), label: 'Bills'),
            NavigationDestination(icon: Icon(Icons.insights_rounded), label: 'Plan'),
          ],
        ),
      ),
    );
  }

  void goTab(int i) => setState(() => _tab = i);

  /// Opens what a calendar / due event points at.
  Future<void> openEvent(Map<String, dynamic> e) async {
    final ref = e['ref'] as Map<String, dynamic>?;
    switch (ref?['type']) {
      case 'plan':
        await _sheetThenReload(() => showPlanItemSheet(context, item: e['item'] as Map<String, dynamic>?));
      case 'loan':
        await _open(BankLoanDetailScreen(loanId: ref!['id'] as String));
      case 'bill':
        await _open(BankBillDetailScreen(billId: ref!['id'] as String));
    }
  }

  Future<void> doSetupStep(String id) async {
    switch (id) {
      case 'plan':
        await _sheetThenReload(() => showPlanItemSheet(context));
      case 'budget':
        await _open(const BankBudgetScreen());
      case 'account':
        await _sheetThenReload(() => showOpenSubaccountSheet(context));
      case 'goal':
        await _open(const BankGoalsScreen());
    }
  }
}

// ── Home tab ──────────────────────────────────────────────────────────────

class _OverviewTab extends StatelessWidget {
  final Map<String, dynamic> d;
  final _DigitalBankingDashboardState host;
  const _OverviewTab({required this.d, required this.host});

  @override
  Widget build(BuildContext context) {
    final setup = d['setup'] as Map<String, dynamic>? ?? {};
    final due = (d['due'] as List? ?? []).cast<Map<String, dynamic>>();
    final cats = (d['spendingByCategory'] as List? ?? []).cast<Map<String, dynamic>>();
    return RefreshIndicator(
      onRefresh: host._load,
      color: BybitPalette.accent,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 40),
        children: [
          _hero(),
          if (setup['complete'] != true) ...[
            const SizedBox(height: 16),
            _setupCard(setup),
          ],
          const SizedBox(height: 18),
          _quickActions(context),

          _Section(
            'Due soon',
            subtitle: 'Next 30 days: ${usd(_n(d['dueTotal30']))}',
            action: 'Calendar',
            onAction: () => host.goTab(1),
          ),
          if (due.isEmpty)
            const _Empty(icon: Icons.event_available_rounded, text: 'Nothing due. Plan a payment or prepay a bill.')
          else
            ...due.take(5).map((e) => _EventRow(e, onTap: () => host.openEvent(e))),

          _Section('This month', subtitle: 'Planned spending by category'),
          _categoryChart(cats),

          _Section('Your ${d['year']}', subtitle: '${usd(_n(d['yearPlanned']))} planned this year', action: 'Open plan', onAction: () => host._open(const BankPlanScreen())),
          _Panel(child: _MonthBars(d['months'] as List, highlight: DateTime.now().month)),

          if (d['loan'] != null) ...[
            _Section('Your loan', action: 'Details', onAction: () => host._open(BankLoanDetailScreen(loanId: d['loan']['id']))),
            _loanCard(d['loan'] as Map<String, dynamic>),
          ],
          if ((d['goals'] as List).isNotEmpty) ...[
            _Section('Goals', action: 'All', onAction: () => host._open(const BankGoalsScreen())),
            ...(d['goals'] as List).take(2).map((g) => _GoalCard(goal: g as Map<String, dynamic>)),
          ],
        ],
      ),
    );
  }

  Widget _hero() {
    final wallet = _n(d['balances']['USD']);
    final subs = _n(d['subaccounts']?['total']);
    final prepaid = _n(d['bills']?['prepaidHeld']);
    Widget pill(String label, num v) => Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 10),
        decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.08), borderRadius: BorderRadius.circular(14)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: const TextStyle(color: Color(0xFFD0D0D0), fontSize: 11.5)),
            const SizedBox(height: 2),
            FittedBox(child: Text(usd(v), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 14.5))),
          ],
        ),
      ),
    );
    return _Panel(
      padding: const EdgeInsets.all(20),
      gradient: const LinearGradient(
        colors: [Color(0xFF8A0010), Color(0xFF3A0A10), Color(0xFF1C1C1E)],
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Hi ${(d['name'] as String? ?? '').split(' ').first}', style: const TextStyle(color: Color(0xFFE0E0E0), fontSize: 14)),
          const SizedBox(height: 6),
          Text(usd(wallet + subs), style: const TextStyle(color: Colors.white, fontSize: 32, fontWeight: FontWeight.w900)),
          const Text('your money in Fareenn', style: TextStyle(color: Color(0xFFBDBDBD), fontSize: 12.5)),
          const SizedBox(height: 16),
          Row(
            children: [
              pill('Wallet', wallet),
              const SizedBox(width: 8),
              pill('Sub-accounts', subs),
              const SizedBox(width: 8),
              pill('Bills prepaid', prepaid),
            ],
          ),
        ],
      ),
    );
  }

  Widget _setupCard(Map<String, dynamic> setup) {
    final steps = (setup['steps'] as List? ?? []).cast<Map<String, dynamic>>();
    final done = _n(setup['done']).toInt();
    final total = _n(setup['total']).toInt();
    return _Panel(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text('Finish your setup', style: TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w900)),
              ),
              _Chip('$done of $total', _gold),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              for (var i = 0; i < total; i++) ...[
                if (i > 0) const SizedBox(width: 6),
                Expanded(
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 400),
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
          const SizedBox(height: 10),
          for (var i = 0; i < steps.length; i++)
            InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: steps[i]['done'] == true ? null : () => host.doSetupStep(steps[i]['id'] as String),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(
                  children: [
                    Container(
                      width: 30,
                      height: 30,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: steps[i]['done'] == true ? _teal.withValues(alpha: 0.18) : BybitPalette.surface2,
                        shape: BoxShape.circle,
                      ),
                      child:
                          steps[i]['done'] == true
                              ? const Icon(Icons.check_rounded, color: _teal, size: 18)
                              : Text('${i + 1}', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900)),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            steps[i]['title'] ?? '',
                            style: TextStyle(
                              color: steps[i]['done'] == true ? BybitPalette.muted : Colors.white,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          if (steps[i]['done'] != true)
                            Text(steps[i]['subtitle'] ?? '', style: const TextStyle(color: BybitPalette.muted, fontSize: 12)),
                        ],
                      ),
                    ),
                    if (steps[i]['done'] != true) const Icon(Icons.chevron_right_rounded, color: BybitPalette.muted),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _quickActions(BuildContext context) {
    Widget action(IconData icon, Color color, String label, VoidCallback onTap) => Expanded(
      child: TouchScale(
        onTap: onTap,
        child: Column(
          children: [
            Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(color: color.withValues(alpha: 0.16), borderRadius: BorderRadius.circular(18)),
              child: Icon(icon, color: color, size: 26),
            ),
            const SizedBox(height: 8),
            Text(label, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700)),
          ],
        ),
      ),
    );
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        action(Icons.event_note_rounded, _blue, 'Plan a\npayment', () => host._sheetThenReload(() => showPlanItemSheet(context))),
        action(Icons.swap_vert_rounded, _teal, 'Move\nmoney', () => host.goTab(2)),
        action(Icons.receipt_long_rounded, _gold, 'Prepay\na bill', () => host._open(const BankPrepayBillScreen())),
        action(Icons.request_quote_rounded, BybitPalette.accentSoft, 'Plan a\nloan', () => host._open(const BankLoansScreen())),
      ],
    );
  }

  Widget _categoryChart(List<Map<String, dynamic>> cats) {
    if (cats.isEmpty) {
      return const _Empty(icon: Icons.donut_large_rounded, text: 'Plan payments to see where your money goes this month.');
    }
    final top = cats.take(6).toList();
    final rest = cats.skip(6).fold<num>(0, (s, c) => s + _n(c['amount']));
    final parts = [
      for (final c in top) (c['category'] as String, _n(c['amount'])),
      if (rest > 0) ('Other', rest),
    ];
    final total = parts.fold<num>(0, (s, p) => s + p.$2);
    return _Panel(
      padding: const EdgeInsets.all(18),
      child: Row(
        children: [
          _Donut(
            parts,
            size: 132,
            center: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                FittedBox(child: Text(usd(total), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 15))),
                const Text('this month', style: TextStyle(color: BybitPalette.muted, fontSize: 11)),
              ],
            ),
          ),
          const SizedBox(width: 18),
          Expanded(
            child: Column(
              children: [
                for (var i = 0; i < parts.length; i++)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(
                      children: [
                        _legendDot(_chartColors[i % _chartColors.length]),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(parts[i].$1, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontSize: 12.5)),
                        ),
                        Text(
                          '${(100 * parts[i].$2 / (total == 0 ? 1 : total)).round()}%',
                          style: const TextStyle(color: BybitPalette.muted, fontSize: 12, fontWeight: FontWeight.w700),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _loanCard(Map<String, dynamic> l) {
    final next = l['nextInstallment'] as Map<String, dynamic>?;
    final total = _n(l['total']);
    return TouchScale(
      onTap: () => host._open(BankLoanDetailScreen(loanId: l['id'])),
      child: _Panel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(usd(_n(l['amount'])), style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.w900)),
                const Spacer(),
                _Chip(loanStatusLabel(l['status']), loanStatusColor(l['status'])),
              ],
            ),
            const SizedBox(height: 12),
            _Bar(total == 0 ? 0 : (_n(l['repaid']) / total).toDouble(), color: _teal),
            const SizedBox(height: 8),
            Text(
              '${usd(_n(l['repaid']))} repaid of ${usd(total)}'
              '${next != null && l['status'] == 'ACTIVE' ? ' · next ${usd(_n(next['amount']) - _n(next['paid']))} on ${_niceDate(next['dueDate'])}' : ''}',
              style: const TextStyle(color: BybitPalette.muted, fontSize: 12.5),
            ),
          ],
        ),
      ),
    );
  }
}

// ── Calendar tab ──────────────────────────────────────────────────────────

class _CalendarTab extends StatefulWidget {
  final int refresh;
  final _DigitalBankingDashboardState host;
  const _CalendarTab({required this.refresh, required this.host});

  @override
  State<_CalendarTab> createState() => _CalendarTabState();
}

class _CalendarTabState extends State<_CalendarTab> {
  DateTime _month = DateTime(DateTime.now().year, DateTime.now().month);
  int? _day;
  Map<String, dynamic>? _cal;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant _CalendarTab old) {
    super.didUpdateWidget(old);
    if (old.refresh != widget.refresh) _load();
  }

  Future<void> _load() async {
    try {
      final c = await ApiService.bankCalendar(_monthKey(_month));
      if (mounted) setState(() => _cal = c);
    } catch (e) {
      if (mounted) _err(context, e);
    }
  }

  void _shift(int by) {
    setState(() {
      _month = DateTime(_month.year, _month.month + by);
      _day = null;
      _cal = null;
    });
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final events = (_cal?['events'] as List? ?? []).cast<Map<String, dynamic>>();
    final byDay = <int, List<Map<String, dynamic>>>{};
    for (final e in events) {
      byDay.putIfAbsent(DateTime.parse(e['date'] as String).day, () => []).add(e);
    }
    final totals = (_cal?['totals'] as Map<String, dynamic>?) ?? {};
    final shown = _day == null ? events : (byDay[_day] ?? []);
    return RefreshIndicator(
      onRefresh: _load,
      color: BybitPalette.accent,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 40),
        children: [
          _Panel(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 16),
            child: Column(
              children: [
                Row(
                  children: [
                    IconButton(onPressed: () => _shift(-1), icon: const Icon(Icons.chevron_left_rounded, color: Colors.white)),
                    Expanded(
                      child: Text(
                        '${_months[_month.month - 1]} ${_month.year}',
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w900),
                      ),
                    ),
                    IconButton(onPressed: () => _shift(1), icon: const Icon(Icons.chevron_right_rounded, color: Colors.white)),
                  ],
                ),
                const SizedBox(height: 6),
                _grid(byDay),
              ],
            ),
          ),
          const SizedBox(height: 14),
          _legend(),
          _Section('This month'),
          Row(
            children: [
              for (final k in ['PLAN', 'BILL', 'REPAYMENT']) ...[
                if (k != 'PLAN') const SizedBox(width: 10),
                Expanded(child: _totalBox(k, _n(totals[k]))),
              ],
            ],
          ),
          _Section(
            _day == null ? 'Payment schedule' : '$_day ${_months[_month.month - 1]}',
            subtitle: _day == null ? 'Everything dated this month' : null,
            action: _day == null ? null : 'Whole month',
            onAction: () => setState(() => _day = null),
          ),
          if (_cal == null)
            const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator(color: BybitPalette.accent)))
          else if (shown.isEmpty)
            _Empty(icon: Icons.event_available_rounded, text: _day == null ? 'Nothing this month.' : 'Nothing on this day.')
          else
            ...shown.map((e) => _EventRow(e, onTap: () => widget.host.openEvent(e))),
        ],
      ),
    );
  }

  Widget _grid(Map<int, List<Map<String, dynamic>>> byDay) {
    final first = DateTime(_month.year, _month.month, 1);
    final daysIn = DateTime(_month.year, _month.month + 1, 0).day;
    final lead = first.weekday - 1; // Monday first
    final now = DateTime.now();
    final cells = lead + daysIn;
    final rows = (cells / 7).ceil();
    const heads = ['M', 'T', 'W', 'T', 'F', 'S', 'S'];
    return Column(
      children: [
        Row(
          children: [
            for (final h in heads)
              Expanded(child: Center(child: Text(h, style: const TextStyle(color: BybitPalette.muted2, fontSize: 12, fontWeight: FontWeight.w800)))),
          ],
        ),
        const SizedBox(height: 8),
        for (var r = 0; r < rows; r++)
          Row(
            children: [
              for (var c = 0; c < 7; c++)
                Expanded(
                  child: Builder(
                    builder: (_) {
                      final day = r * 7 + c - lead + 1;
                      if (day < 1 || day > daysIn) return const SizedBox(height: 48);
                      final list = byDay[day] ?? const [];
                      final kinds = list.map((e) => e['kind'] as String).toSet().take(3).toList();
                      final isToday = now.year == _month.year && now.month == _month.month && now.day == day;
                      final selected = _day == day;
                      final late = list.any((e) => e['status'] == 'LATE');
                      return GestureDetector(
                        onTap: () => setState(() => _day = selected ? null : day),
                        child: Container(
                          height: 48,
                          margin: const EdgeInsets.all(2),
                          decoration: BoxDecoration(
                            color: selected ? BybitPalette.accent : list.isNotEmpty ? BybitPalette.surface2 : null,
                            borderRadius: BorderRadius.circular(12),
                            border: isToday && !selected ? Border.all(color: BybitPalette.accentSoft, width: 1.5) : null,
                          ),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Text(
                                '$day',
                                style: TextStyle(
                                  color: late && !selected ? BybitPalette.red : Colors.white,
                                  fontWeight: list.isNotEmpty || isToday ? FontWeight.w900 : FontWeight.w500,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  for (final k in kinds)
                                    Container(
                                      width: 6,
                                      height: 6,
                                      margin: const EdgeInsets.symmetric(horizontal: 1.5),
                                      decoration: BoxDecoration(color: selected ? Colors.white : kindColor(k), shape: BoxShape.circle),
                                    ),
                                  if (kinds.isEmpty) const SizedBox(height: 6),
                                ],
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
            ],
          ),
      ],
    );
  }

  Widget _legend() => Wrap(
    spacing: 16,
    runSpacing: 8,
    children: [
      for (final k in ['PLAN', 'BILL', 'REPAYMENT', 'PAYOUT'])
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(width: 8, height: 8, decoration: BoxDecoration(color: kindColor(k), shape: BoxShape.circle)),
            const SizedBox(width: 6),
            Text(kindLabel(k), style: const TextStyle(color: BybitPalette.muted, fontSize: 12)),
          ],
        ),
    ],
  );

  Widget _totalBox(String k, num v) => _Panel(
    padding: const EdgeInsets.all(12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(kindIcon(k), color: kindColor(k), size: 20),
        const SizedBox(height: 8),
        FittedBox(child: Text(usd(v), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 15))),
        Text(
          switch (k) { 'PLAN' => 'Planned', 'BILL' => 'Bills', _ => 'Repayments' },
          style: const TextStyle(color: BybitPalette.muted, fontSize: 11.5),
        ),
      ],
    ),
  );
}

// ── Accounts tab ──────────────────────────────────────────────────────────

class _AccountsTab extends StatefulWidget {
  final Map<String, dynamic> d;
  final int refresh;
  final _DigitalBankingDashboardState host;
  const _AccountsTab({required this.d, required this.refresh, required this.host});

  @override
  State<_AccountsTab> createState() => _AccountsTabState();
}

class _AccountsTabState extends State<_AccountsTab> {
  List<Map<String, dynamic>> _cards = [];

  @override
  void initState() {
    super.initState();
    _loadCards();
  }

  @override
  void didUpdateWidget(covariant _AccountsTab old) {
    super.didUpdateWidget(old);
    if (old.refresh != widget.refresh) _loadCards();
  }

  Future<void> _loadCards() async {
    try {
      final r = await ApiService.bankCards();
      if (mounted) setState(() => _cards = (r['cards'] as List).cast<Map<String, dynamic>>());
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final d = widget.d;
    final subs = ((d['subaccounts']?['accounts'] as List?) ?? []).cast<Map<String, dynamic>>();
    final activeCards = _cards.where((c) => c['status'] == 'REQUESTED' || c['status'] == 'ISSUED').toList();
    return RefreshIndicator(
      onRefresh: widget.host._load,
      color: BybitPalette.accent,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 40),
        children: [
          _AccountCard(
            name: 'Main USD wallet',
            purpose: 'Everyday money',
            balance: _n(d['balances']['USD']),
            gradient: const [Color(0xFF3A3A3C), Color(0xFF151517)],
            icon: Icons.account_balance_wallet_rounded,
          ),
          _Section(
            'Sub-accounts',
            subtitle: subs.isEmpty ? 'Keep money apart for one purpose' : '${subs.length} · ${usd(_n(d['subaccounts']['total']))} in total',
          ),
          for (final s in subs) ...[
            TouchScale(
              onTap: () => widget.host._open(BankSubaccountScreen(id: s['id'] as String, holderName: d['name'] as String?)),
              child: _AccountCard(
                name: s['name'] ?? '',
                purpose: s['purpose'] ?? 'Sub-account',
                balance: _n(s['balance']),
                gradient: subGradient(s['color']),
                card: s['card'] as Map<String, dynamic>?,
              ),
            ),
            const SizedBox(height: 12),
          ],
          TouchScale(
            onTap: () => widget.host._sheetThenReload(() => showOpenSubaccountSheet(context)),
            child: Container(
              height: 76,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: BybitPalette.selected, width: 1.5),
              ),
              child: const Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.add_circle_outline_rounded, color: Colors.white),
                  SizedBox(width: 10),
                  Text('Open a sub-account', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 15)),
                ],
              ),
            ),
          ),
          _Section('Cards', subtitle: 'Order a card for any sub-account'),
          if (activeCards.isEmpty)
            const _Empty(icon: Icons.credit_card_rounded, text: 'No cards yet. Open a sub-account, then order a virtual or physical card for it.')
          else
            ...activeCards.map((c) => _CardOrderRow(card: c)),
        ],
      ),
    );
  }
}

/// A sub-account drawn like a bank card.
class _AccountCard extends StatelessWidget {
  final String name;
  final String purpose;
  final num balance;
  final List<Color> gradient;
  final IconData icon;
  final Map<String, dynamic>? card;
  final bool big;
  const _AccountCard({
    required this.name,
    required this.purpose,
    required this.balance,
    required this.gradient,
    this.icon = Icons.savings_rounded,
    this.card,
    this.big = false,
  });

  @override
  Widget build(BuildContext context) {
    final issued = card?['status'] == 'ISSUED';
    final requested = card?['status'] == 'REQUESTED';
    return Container(
      height: big ? 200 : 150,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        gradient: LinearGradient(colors: gradient, begin: Alignment.topLeft, end: Alignment.bottomRight),
        borderRadius: BorderRadius.circular(22),
        boxShadow: [BoxShadow(color: gradient.first.withValues(alpha: 0.25), blurRadius: 18, offset: const Offset(0, 8))],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, color: Colors.white70, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 16)),
              ),
              if (card != null)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.16), borderRadius: BorderRadius.circular(100)),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.credit_card_rounded, color: Colors.white, size: 14),
                      const SizedBox(width: 4),
                      Text(
                        issued ? (card!['last4'] != null ? '•••• ${card!['last4']}' : 'Card') : requested ? 'Card ordered' : '',
                        style: const TextStyle(color: Colors.white, fontSize: 11.5, fontWeight: FontWeight.w800),
                      ),
                    ],
                  ),
                ),
            ],
          ),
          const Spacer(),
          Text(purpose, style: const TextStyle(color: Colors.white70, fontSize: 12.5)),
          const SizedBox(height: 2),
          Text(usd(balance), style: TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: big ? 34 : 26)),
        ],
      ),
    );
  }
}

class _CardOrderRow extends StatelessWidget {
  final Map<String, dynamic> card;
  final VoidCallback? onCancel;
  const _CardOrderRow({required this.card, this.onCancel});

  @override
  Widget build(BuildContext context) {
    final st = card['status'] as String?;
    final physical = card['type'] == 'PHYSICAL';
    final sub = card['subaccount'] as Map<String, dynamic>?;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: _Panel(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            Container(
              width: 56,
              height: 38,
              decoration: BoxDecoration(
                gradient: LinearGradient(colors: subGradient(sub?['color'])),
                borderRadius: BorderRadius.circular(7),
              ),
              alignment: Alignment.bottomRight,
              padding: const EdgeInsets.all(4),
              child: Icon(physical ? Icons.contactless_rounded : Icons.phone_iphone_rounded, color: Colors.white, size: 14),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${physical ? 'Physical' : 'Virtual'} card${card['last4'] != null ? ' •••• ${card['last4']}' : ''}',
                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    [if (sub != null) sub['name'], card['nameOnCard'], if (card['note'] != null && st != 'REQUESTED') card['note']].join(' · '),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: BybitPalette.muted, fontSize: 12),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                _Chip(
                  switch (st) {
                    'REQUESTED' => 'Ordered',
                    'ISSUED' => physical ? 'Sent' : 'Ready',
                    'REJECTED' => 'Declined',
                    'CANCELLED' => 'Cancelled',
                    _ => st ?? '',
                  },
                  switch (st) { 'REQUESTED' => _gold, 'ISSUED' => _teal, 'REJECTED' => BybitPalette.red, _ => BybitPalette.muted },
                ),
                if (onCancel != null && st == 'REQUESTED')
                  TextButton(onPressed: onCancel, child: const Text('Cancel', style: TextStyle(color: BybitPalette.muted))),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Open a sub-account. Returns true when opened.
Future<bool?> showOpenSubaccountSheet(BuildContext context) => _sheet<bool>(context, const _OpenSubForm());

const _subPurposes = ['Savings', 'School', 'Rent', 'Bills', 'Business', 'Family', 'Travel', 'Emergency', 'Other'];

class _OpenSubForm extends StatefulWidget {
  final Map<String, dynamic>? existing;
  const _OpenSubForm({this.existing});

  @override
  State<_OpenSubForm> createState() => _OpenSubFormState();
}

class _OpenSubFormState extends State<_OpenSubForm> {
  late final _name = TextEditingController(text: widget.existing?['name'] as String? ?? '');
  late String _purpose = widget.existing?['purpose'] as String? ?? 'Savings';
  late int _color = (widget.existing?['color'] as num?)?.toInt() ?? 0;
  bool _busy = false;

  Future<void> _save() async {
    setState(() => _busy = true);
    try {
      final body = {'name': _name.text.trim(), 'purpose': _purpose, 'color': _color};
      if (widget.existing == null) {
        await ApiService.bankOpenSubaccount(body);
      } else {
        await ApiService.bankUpdateSubaccount(widget.existing!['id'] as String, body);
      }
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) _err(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      _sheetHandle(widget.existing == null ? 'Open a sub-account' : 'Edit sub-account'),
      _AccountCard(
        name: _name.text.isEmpty ? 'My sub-account' : _name.text,
        purpose: _purpose,
        balance: _n(widget.existing?['balance']),
        gradient: subGradient(_color),
      ),
      const SizedBox(height: 16),
      TextField(
        controller: _name,
        maxLength: 40,
        onChanged: (_) => setState(() {}),
        style: const TextStyle(color: Colors.white),
        decoration: _field('Name', hint: 'e.g. School fund'),
      ),
      const Text('What is it for?', style: TextStyle(color: BybitPalette.muted, fontWeight: FontWeight.w700)),
      const SizedBox(height: 8),
      _choiceRow<String>([for (final p in _subPurposes) (p, p, null)], _purpose, (v) => setState(() => _purpose = v)),
      const SizedBox(height: 16),
      const Text('Colour', style: TextStyle(color: BybitPalette.muted, fontWeight: FontWeight.w700)),
      const SizedBox(height: 8),
      Row(
        children: [
          for (var i = 0; i < _subGradients.length; i++)
            GestureDetector(
              onTap: () => setState(() => _color = i),
              child: Container(
                width: 38,
                height: 38,
                margin: const EdgeInsets.only(right: 10),
                decoration: BoxDecoration(
                  gradient: LinearGradient(colors: _subGradients[i]),
                  shape: BoxShape.circle,
                  border: Border.all(color: _color == i ? Colors.white : Colors.transparent, width: 2.5),
                ),
              ),
            ),
        ],
      ),
      const SizedBox(height: 20),
      BybitPrimaryButton(
        label: _busy ? 'Saving…' : widget.existing == null ? 'Open sub-account' : 'Save',
        enabled: !_busy && _name.text.trim().isNotEmpty,
        onTap: _save,
      ),
    ],
  );
}

// ── Sub-account screen ────────────────────────────────────────────────────

class BankSubaccountScreen extends StatefulWidget {
  final String id;
  final String? holderName;
  const BankSubaccountScreen({super.key, required this.id, this.holderName});

  @override
  State<BankSubaccountScreen> createState() => _BankSubaccountScreenState();
}

class _BankSubaccountScreenState extends State<BankSubaccountScreen> {
  Map<String, dynamic>? _a;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await ApiService.bankSubaccount(widget.id);
      if (mounted) setState(() => _a = r['account'] as Map<String, dynamic>);
    } catch (e) {
      if (mounted) _err(context, e);
    }
  }

  Future<void> _move(String dir) async {
    final a = _a!;
    final c = TextEditingController();
    final amount = await _sheet<num>(
      context,
      Builder(
        builder:
            (ctx) => Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _sheetHandle(dir == 'IN' ? 'Add money to ${a['name']}' : 'Take money out of ${a['name']}'),
                Text(
                  dir == 'IN' ? 'From your main USD wallet' : 'Back to your main USD wallet · ${a['name']} has ${usd(_n(a['balance']))}',
                  style: const TextStyle(color: BybitPalette.muted),
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: c,
                  autofocus: true,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))],
                  style: const TextStyle(color: Colors.white, fontSize: 26, fontWeight: FontWeight.w900),
                  decoration: _field('Amount (USD)', prefix: const Icon(Icons.attach_money_rounded, color: BybitPalette.muted)),
                ),
                const SizedBox(height: 18),
                BybitPrimaryButton(label: 'Continue', onTap: () => Navigator.of(ctx).pop(num.tryParse(c.text.trim()))),
              ],
            ),
      ),
    );
    if (amount == null || amount <= 0 || !mounted) return;
    if (!await confirmWithPin(context)) return;
    try {
      final r = await ApiService.bankMoveMoney(widget.id, dir, amount);
      if (!mounted) return;
      setState(() => _a = r['account'] as Map<String, dynamic>);
      BybitToast.show(context, dir == 'IN' ? '${usd(amount)} added' : '${usd(amount)} moved to your wallet', type: BybitToastType.success);
    } catch (e) {
      if (mounted) _err(context, e);
    }
  }

  Future<void> _edit() async {
    final ok = await _sheet<bool>(
      context,
      Column(
        children: [
          _OpenSubForm(existing: _a),
          const SizedBox(height: 8),
          Builder(
            builder:
                (ctx) => TextButton.icon(
                  onPressed: () => Navigator.of(ctx).pop(false),
                  icon: const Icon(Icons.close_rounded, color: BybitPalette.red),
                  label: const Text('Close this sub-account', style: TextStyle(color: BybitPalette.red, fontWeight: FontWeight.w800)),
                ),
          ),
        ],
      ),
    );
    if (ok == true) {
      _load();
    } else if (ok == false) {
      _close();
    }
  }

  Future<void> _close() async {
    final a = _a!;
    final yes = await showDialog<bool>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            backgroundColor: BybitPalette.surface,
            title: Text('Close ${a['name']}?', style: const TextStyle(color: Colors.white)),
            content: Text(
              '${usd(_n(a['balance']))} goes back to your main USD wallet. Card requests not yet handled are cancelled.',
              style: const TextStyle(color: BybitPalette.muted),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep it')),
              TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Close', style: TextStyle(color: BybitPalette.red))),
            ],
          ),
    );
    if (yes != true || !mounted) return;
    try {
      await ApiService.bankCloseSubaccount(widget.id);
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (mounted) _err(context, e);
    }
  }

  Future<void> _orderCard() async {
    final ok = await Navigator.of(context).push<bool>(
      kashRoute(BankOrderCardScreen(subaccount: _a!, holderName: widget.holderName)),
    );
    if (ok == true) _load();
  }

  Future<void> _cancelCard(Map<String, dynamic> c) async {
    try {
      await ApiService.bankCancelCard(c['id'] as String);
      _load();
    } catch (e) {
      if (mounted) _err(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final a = _a;
    final cards = ((a?['cards'] as List?) ?? []).cast<Map<String, dynamic>>();
    final tx = ((a?['transactions'] as List?) ?? []).cast<Map<String, dynamic>>();
    final bills = ((a?['bills'] as List?) ?? []).cast<Map<String, dynamic>>();
    final hasOpenCards = cards.where((c) => c['status'] == 'REQUESTED' || c['status'] == 'ISSUED').length >= 2;
    Widget action(IconData icon, String label, VoidCallback onTap, {bool enabled = true}) => Expanded(
      child: Opacity(
        opacity: enabled ? 1 : 0.4,
        child: TouchScale(
          onTap: enabled ? onTap : () {},
          child: Column(
            children: [
              Container(
                width: 54,
                height: 54,
                decoration: BoxDecoration(color: BybitPalette.surface, borderRadius: BorderRadius.circular(18), border: Border.all(color: BybitPalette.hairline)),
                child: Icon(icon, color: Colors.white),
              ),
              const SizedBox(height: 8),
              Text(label, style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700)),
            ],
          ),
        ),
      ),
    );
    return Scaffold(
      backgroundColor: BybitPalette.bg,
      appBar: BybitSubHeader(a?['name'] as String? ?? 'Sub-account'),
      body: SafeArea(
        child:
            a == null
                ? const Center(child: CircularProgressIndicator(color: BybitPalette.accent))
                : RefreshIndicator(
                  onRefresh: _load,
                  color: BybitPalette.accent,
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(20, 4, 20, 40),
                    children: [
                      _AccountCard(
                        name: a['name'] ?? '',
                        purpose: a['purpose'] ?? 'Sub-account',
                        balance: _n(a['balance']),
                        gradient: subGradient(a['color']),
                        card: a['card'] as Map<String, dynamic>?,
                        big: true,
                      ),
                      const SizedBox(height: 20),
                      Row(
                        children: [
                          action(Icons.add_rounded, 'Add money', () => _move('IN')),
                          action(Icons.north_east_rounded, 'Take out', () => _move('OUT'), enabled: _n(a['balance']) > 0),
                          action(Icons.credit_card_rounded, 'Order card', _orderCard, enabled: !hasOpenCards),
                          action(Icons.tune_rounded, 'Edit', _edit),
                        ],
                      ),
                      _Section('Cards'),
                      if (cards.isEmpty)
                        _Empty(icon: Icons.credit_card_rounded, text: 'No card for ${a['name']} yet. Tap "Order card".')
                      else
                        ...cards.map(
                          (c) => _CardOrderRow(
                            card: {...c, 'subaccount': {'name': a['name'], 'color': a['color']}},
                            onCancel: () => _cancelCard(c),
                          ),
                        ),
                      if (bills.isNotEmpty) ...[
                        _Section('Prepaid bills from here'),
                        ...bills.map(
                          (b) => Padding(
                            padding: const EdgeInsets.only(bottom: 10),
                            child: TouchScale(
                              onTap: () async {
                                await Navigator.of(context).push(kashRoute(BankBillDetailScreen(billId: b['id'] as String)));
                                _load();
                              },
                              child: _Panel(
                                padding: const EdgeInsets.all(14),
                                child: Row(
                                  children: [
                                    const Icon(Icons.receipt_long_rounded, color: _gold),
                                    const SizedBox(width: 12),
                                    Expanded(child: Text(b['title'] ?? '', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800))),
                                    Text('${usd(_n(b['monthly']))} × ${b['months']}', style: const TextStyle(color: BybitPalette.muted)),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                      _Section('Activity'),
                      if (tx.isEmpty)
                        const _Empty(icon: Icons.history_rounded, text: 'No activity yet. Add money to get started.')
                      else
                        _Panel(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                          child: Column(
                            children: [
                              for (var i = 0; i < tx.length; i++) ...[
                                if (i > 0) const Divider(color: BybitPalette.hairline, height: 1),
                                _txRow(tx[i]),
                              ],
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
      ),
    );
  }

  Widget _txRow(Map<String, dynamic> t) {
    final incoming = t['kind'] == 'IN' || t['kind'] == 'REFUND';
    final at = DateTime.tryParse('${t['at']}')?.toLocal();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Row(
        children: [
          Icon(incoming ? Icons.south_west_rounded : Icons.north_east_rounded, color: incoming ? _teal : BybitPalette.muted, size: 20),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(t['note'] ?? '', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
                if (at != null) Text('${at.day} ${_months[at.month - 1]} ${at.year}', style: const TextStyle(color: BybitPalette.muted, fontSize: 12)),
              ],
            ),
          ),
          Text(
            '${incoming ? '+' : '−'}${usd(_n(t['amount']))}',
            style: TextStyle(color: incoming ? _teal : Colors.white, fontWeight: FontWeight.w900),
          ),
        ],
      ),
    );
  }
}

// ── Order a card ──────────────────────────────────────────────────────────

class BankOrderCardScreen extends StatefulWidget {
  final Map<String, dynamic> subaccount;
  final String? holderName;
  const BankOrderCardScreen({super.key, required this.subaccount, this.holderName});

  @override
  State<BankOrderCardScreen> createState() => _BankOrderCardScreenState();
}

class _BankOrderCardScreenState extends State<BankOrderCardScreen> {
  String _type = 'VIRTUAL';
  late final _name = TextEditingController(text: (widget.holderName ?? '').toUpperCase());
  final _phone = TextEditingController();
  final _address = TextEditingController();
  final _city = TextEditingController();
  bool _busy = false;

  Set<String> get _taken => ((widget.subaccount['cards'] as List?) ?? [])
      .cast<Map<String, dynamic>>()
      .where((c) => c['status'] == 'REQUESTED' || c['status'] == 'ISSUED')
      .map((c) => c['type'] as String)
      .toSet();

  @override
  void initState() {
    super.initState();
    if (_taken.contains('VIRTUAL')) _type = 'PHYSICAL';
  }

  bool get _ready =>
      _name.text.trim().isNotEmpty &&
      !_taken.contains(_type) &&
      (_type == 'VIRTUAL' || (_phone.text.trim().isNotEmpty && _address.text.trim().isNotEmpty && _city.text.trim().isNotEmpty));

  Future<void> _submit() async {
    if (!await confirmWithPin(context)) return;
    setState(() => _busy = true);
    try {
      await ApiService.bankOrderCard(widget.subaccount['id'] as String, {
        'type': _type,
        'nameOnCard': _name.text.trim(),
        if (_type == 'PHYSICAL') ...{'phone': _phone.text.trim(), 'address': _address.text.trim(), 'city': _city.text.trim()},
      });
      if (!mounted) return;
      BybitToast.show(context, 'Card ordered. We\'ll let you know when it\'s ready.', type: BybitToastType.success);
      Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) _err(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _typeTile(String type, IconData icon, String title, String sub) {
    final selected = _type == type;
    final taken = _taken.contains(type);
    return Expanded(
      child: Opacity(
        opacity: taken ? 0.4 : 1,
        child: TouchScale(
          onTap: taken ? () {} : () => setState(() => _type = type),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: selected ? BybitPalette.accent.withValues(alpha: 0.14) : BybitPalette.surface,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: selected ? BybitPalette.accent : BybitPalette.hairline, width: selected ? 1.6 : 1),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(icon, color: selected ? BybitPalette.accentSoft : Colors.white),
                const SizedBox(height: 10),
                Text(title, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900)),
                const SizedBox(height: 2),
                Text(taken ? 'Already ordered' : sub, style: const TextStyle(color: BybitPalette.muted, fontSize: 12)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.subaccount;
    final g = subGradient(s['color']);
    return Scaffold(
      backgroundColor: BybitPalette.bg,
      appBar: const BybitSubHeader('Order a card'),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 40),
          children: [
            // Card preview
            AspectRatio(
              aspectRatio: 1.586,
              child: Container(
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  gradient: LinearGradient(colors: g, begin: Alignment.topLeft, end: Alignment.bottomRight),
                  borderRadius: BorderRadius.circular(22),
                  boxShadow: [BoxShadow(color: g.first.withValues(alpha: 0.3), blurRadius: 24, offset: const Offset(0, 10))],
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Text('fareenn', style: TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w900)),
                        const Spacer(),
                        Icon(_type == 'PHYSICAL' ? Icons.contactless_rounded : Icons.phone_iphone_rounded, color: Colors.white70),
                      ],
                    ),
                    const Spacer(),
                    Container(
                      width: 42,
                      height: 30,
                      decoration: BoxDecoration(color: const Color(0xFFE6C36A), borderRadius: BorderRadius.circular(6)),
                    ),
                    const SizedBox(height: 14),
                    const Text('••••  ••••  ••••  ••••', style: TextStyle(color: Colors.white, fontSize: 18, letterSpacing: 1.5)),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            _name.text.trim().isEmpty ? 'YOUR NAME' : _name.text.trim().toUpperCase(),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, letterSpacing: 1),
                          ),
                        ),
                        Text(s['name'] ?? '', style: const TextStyle(color: Colors.white70, fontSize: 12)),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            _Section('Card type'),
            Row(
              children: [
                _typeTile('VIRTUAL', Icons.phone_iphone_rounded, 'Virtual', 'In the app, for online and tap payments'),
                const SizedBox(width: 12),
                _typeTile('PHYSICAL', Icons.contactless_rounded, 'Physical', 'A plastic card delivered to you'),
              ],
            ),
            _Section('Details'),
            TextField(
              controller: _name,
              maxLength: 26,
              textCapitalization: TextCapitalization.characters,
              onChanged: (_) => setState(() {}),
              style: const TextStyle(color: Colors.white),
              decoration: _field('Name on card'),
            ),
            if (_type == 'PHYSICAL') ...[
              TextField(
                controller: _phone,
                keyboardType: TextInputType.phone,
                onChanged: (_) => setState(() {}),
                style: const TextStyle(color: Colors.white),
                decoration: _field('Phone for delivery'),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _address,
                onChanged: (_) => setState(() {}),
                style: const TextStyle(color: Colors.white),
                decoration: _field('Delivery address', hint: 'Street, building, floor'),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _city,
                onChanged: (_) => setState(() {}),
                style: const TextStyle(color: Colors.white),
                decoration: _field('City'),
              ),
            ],
            const SizedBox(height: 16),
            _Panel(
              child: Row(
                children: [
                  const Icon(Icons.info_outline_rounded, color: BybitPalette.muted),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      'Fareenn reviews each card order and tells you when your card is ${_type == 'PHYSICAL' ? 'on its way' : 'ready'}. '
                      'The card is linked to ${s['name']}.',
                      style: const TextStyle(color: BybitPalette.muted, fontSize: 12.5, height: 1.35),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 20),
            BybitPrimaryButton(label: _busy ? 'Ordering…' : 'Order ${_type == 'PHYSICAL' ? 'physical' : 'virtual'} card', enabled: _ready && !_busy, onTap: _submit),
          ],
        ),
      ),
    );
  }
}

// ── Bills tab ─────────────────────────────────────────────────────────────

class _BillsTab extends StatefulWidget {
  final int refresh;
  final _DigitalBankingDashboardState host;
  const _BillsTab({required this.refresh, required this.host});

  @override
  State<_BillsTab> createState() => _BillsTabState();
}

class _BillsTabState extends State<_BillsTab> {
  List<Map<String, dynamic>>? _bills;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant _BillsTab old) {
    super.didUpdateWidget(old);
    if (old.refresh != widget.refresh) _load();
  }

  Future<void> _load() async {
    try {
      final r = await ApiService.bankBills();
      if (mounted) setState(() => _bills = (r['bills'] as List).cast<Map<String, dynamic>>());
    } catch (e) {
      if (mounted) _err(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final bills = _bills;
    if (bills == null) return const Center(child: CircularProgressIndicator(color: BybitPalette.accent));
    final active = bills.where((b) => b['status'] == 'ACTIVE').toList();
    final past = bills.where((b) => b['status'] != 'ACTIVE').toList();
    num held = 0;
    for (final b in active) {
      for (final p in (b['payments'] as List).cast<Map<String, dynamic>>()) {
        if (p['status'] == 'PENDING') held += _n(p['amount']);
      }
    }
    return RefreshIndicator(
      onRefresh: _load,
      color: BybitPalette.accent,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 40),
        children: [
          _Panel(
            padding: const EdgeInsets.all(20),
            gradient: const LinearGradient(
              colors: [Color(0xFF5A3A00), Color(0xFF2A1C05), Color(0xFF1C1C1E)],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Prepaid and set aside', style: TextStyle(color: Color(0xFFE0E0E0), fontSize: 13.5)),
                const SizedBox(height: 6),
                Text(usd(held), style: const TextStyle(color: Colors.white, fontSize: 30, fontWeight: FontWeight.w900)),
                Text(
                  active.isEmpty ? 'Pay rent, power or school fees months ahead' : '${active.length} bill${active.length == 1 ? '' : 's'} · we pay each month and send you the proof',
                  style: const TextStyle(color: Color(0xFFBDBDBD), fontSize: 12.5),
                ),
                const SizedBox(height: 16),
                BybitPrimaryButton(label: 'Prepay a bill', onTap: () => widget.host._open(const BankPrepayBillScreen())),
              ],
            ),
          ),
          _Section('Active'),
          if (active.isEmpty)
            const _Empty(icon: Icons.receipt_long_rounded, text: 'No prepaid bills yet.')
          else
            ...active.map((b) => _BillCard(bill: b, onTap: () => widget.host._open(BankBillDetailScreen(billId: b['id'] as String)))),
          if (past.isNotEmpty) ...[
            _Section('Finished'),
            ...past.map((b) => _BillCard(bill: b, onTap: () => widget.host._open(BankBillDetailScreen(billId: b['id'] as String)))),
          ],
        ],
      ),
    );
  }
}

class _BillCard extends StatelessWidget {
  final Map<String, dynamic> bill;
  final VoidCallback onTap;
  const _BillCard({required this.bill, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final months = _n(bill['months']).toInt();
    final paid = _n(bill['paidMonths']).toInt();
    final next = bill['nextPayment'] as Map<String, dynamic>?;
    final status = bill['status'] as String?;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: TouchScale(
        onTap: onTap,
        child: _Panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(color: _gold.withValues(alpha: 0.16), borderRadius: BorderRadius.circular(13)),
                    child: Icon(categoryIcon(bill['category'] ?? ''), color: _gold, size: 20),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(bill['title'] ?? '', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 15)),
                        Text(
                          [if (bill['company'] != null) bill['company'], bill['methodName']].join(' · '),
                          style: const TextStyle(color: BybitPalette.muted, fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(usd(_n(bill['monthly'])), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900)),
                      const Text('a month', style: TextStyle(color: BybitPalette.muted, fontSize: 11.5)),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  for (var i = 0; i < months; i++) ...[
                    if (i > 0) const SizedBox(width: 4),
                    Expanded(
                      child: Container(
                        height: 6,
                        decoration: BoxDecoration(
                          color: i < paid ? _teal : status == 'CANCELLED' ? BybitPalette.surface2 : _gold.withValues(alpha: 0.35),
                          borderRadius: BorderRadius.circular(6),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 8),
              Text(
                status == 'ACTIVE'
                    ? '$paid of $months months paid${next != null ? ' · next ${_shortDate(next['dueDate'] as String?)}' : ''}'
                    : status == 'DONE'
                    ? 'All $months months paid'
                    : 'Cancelled · $paid of $months paid, rest refunded',
                style: const TextStyle(color: BybitPalette.muted, fontSize: 12.5),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ── Bill detail ───────────────────────────────────────────────────────────

class BankBillDetailScreen extends StatefulWidget {
  final String billId;
  const BankBillDetailScreen({super.key, required this.billId});

  @override
  State<BankBillDetailScreen> createState() => _BankBillDetailScreenState();
}

class _BankBillDetailScreenState extends State<BankBillDetailScreen> {
  Map<String, dynamic>? _b;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await ApiService.bankBill(widget.billId);
      if (mounted) setState(() => _b = r['bill'] as Map<String, dynamic>);
    } catch (e) {
      if (mounted) _err(context, e);
    }
  }

  Future<void> _cancel() async {
    final b = _b!;
    final pending = (b['payments'] as List).cast<Map<String, dynamic>>().where((p) => p['status'] == 'PENDING');
    final refund = pending.fold<num>(0, (s, p) => s + _n(p['amount']));
    final from = b['fundedFrom'];
    final yes = await showDialog<bool>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            backgroundColor: BybitPalette.surface,
            title: const Text('Cancel this bill?', style: TextStyle(color: Colors.white)),
            content: Text(
              '${usd(refund)} for the ${pending.length} months not yet paid goes back to '
              '${from is Map ? from['name'] ?? 'the sub-account' : 'your USD wallet'}.',
              style: const TextStyle(color: BybitPalette.muted),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep it')),
              TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Cancel bill', style: TextStyle(color: BybitPalette.red))),
            ],
          ),
    );
    if (yes != true || !mounted) return;
    try {
      final r = await ApiService.bankCancelBill(widget.billId);
      if (!mounted) return;
      setState(() => _b = r['bill'] as Map<String, dynamic>);
      BybitToast.show(context, '${usd(_n(r['refunded']))} refunded to ${r['to']}', type: BybitToastType.success);
    } catch (e) {
      if (mounted) _err(context, e);
    }
  }

  Future<void> _proof(Map<String, dynamic> p) async {
    try {
      final r = await ApiService.bankBillProof(widget.billId, p['id'] as String);
      if (mounted) await showProofImage(context, r['image'] as String, reference: r['reference'] as String?);
    } catch (e) {
      if (mounted) _err(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final b = _b;
    final payments = ((b?['payments'] as List?) ?? []).cast<Map<String, dynamic>>();
    final from = b?['fundedFrom'];
    return Scaffold(
      backgroundColor: BybitPalette.bg,
      appBar: BybitSubHeader(b?['title'] as String? ?? 'Bill'),
      body: SafeArea(
        child:
            b == null
                ? const Center(child: CircularProgressIndicator(color: BybitPalette.accent))
                : ListView(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 40),
                  children: [
                    _Panel(
                      padding: const EdgeInsets.all(20),
                      gradient: const LinearGradient(
                        colors: [Color(0xFF5A3A00), Color(0xFF2A1C05), Color(0xFF1C1C1E)],
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Text(usd(_n(b['monthly'])), style: const TextStyle(color: Colors.white, fontSize: 30, fontWeight: FontWeight.w900)),
                              const Text('  a month', style: TextStyle(color: Color(0xFFBDBDBD))),
                              const Spacer(),
                              _Chip(
                                switch (b['status']) { 'ACTIVE' => 'Active', 'DONE' => 'All paid', _ => 'Cancelled' },
                                switch (b['status']) { 'ACTIVE' => _gold, 'DONE' => _teal, _ => BybitPalette.muted },
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          Text(
                            '${b['months']} months prepaid · ${usd(_n(b['total']))} · paid from ${from is Map ? from['name'] ?? 'a sub-account' : 'USD wallet'}',
                            style: const TextStyle(color: Color(0xFFE0E0E0), fontSize: 13),
                          ),
                        ],
                      ),
                    ),
                    _Section('Paid to'),
                    _Panel(
                      child: Column(
                        children: [
                          for (final (label, value) in [
                            ('Company', b['company']),
                            ('Account / meter', b['accountRef']),
                            ('Paid by', b['methodName']),
                            ('Number or address', b['payee']),
                            ('Day of month', '${b['dayOfMonth']}'),
                          ])
                            if (value != null)
                              Padding(
                                padding: const EdgeInsets.symmetric(vertical: 6),
                                child: Row(
                                  children: [
                                    Text(label, style: const TextStyle(color: BybitPalette.muted)),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Text('$value', textAlign: TextAlign.end, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
                                    ),
                                  ],
                                ),
                              ),
                        ],
                      ),
                    ),
                    _Section('Months'),
                    _Panel(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                      child: Column(
                        children: [
                          for (var i = 0; i < payments.length; i++) ...[
                            if (i > 0) const Divider(color: BybitPalette.hairline, height: 1),
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 10),
                              child: Row(
                                children: [
                                  _DateBadge(payments[i]['dueDate'] as String),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text('Month ${payments[i]['seq']}', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
                                        Text(usd(_n(payments[i]['amount'])), style: const TextStyle(color: BybitPalette.muted, fontSize: 12.5)),
                                      ],
                                    ),
                                  ),
                                  if (payments[i]['status'] == 'PAID' && payments[i]['hasProof'] == true)
                                    TextButton(onPressed: () => _proof(payments[i]), child: const Text('Proof', style: TextStyle(color: BybitPalette.accentSoft))),
                                  _Chip(
                                    switch (payments[i]['status']) { 'PAID' => 'Paid', 'REFUNDED' => 'Refunded', _ => 'Prepaid' },
                                    switch (payments[i]['status']) { 'PAID' => _teal, 'REFUNDED' => BybitPalette.muted, _ => _gold },
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    if (b['status'] == 'ACTIVE') ...[
                      const SizedBox(height: 24),
                      Center(
                        child: TextButton(
                          onPressed: _cancel,
                          child: const Text('Cancel and refund the months not paid', style: TextStyle(color: BybitPalette.muted, fontWeight: FontWeight.w800)),
                        ),
                      ),
                    ],
                  ],
                ),
      ),
    );
  }
}

// ── Prepay a bill ─────────────────────────────────────────────────────────

const _billMethods = ['MPESA', 'EVC', 'CARD', 'CRYPTO', 'CASH'];

class BankPrepayBillScreen extends StatefulWidget {
  const BankPrepayBillScreen({super.key});

  @override
  State<BankPrepayBillScreen> createState() => _BankPrepayBillScreenState();
}

class _BankPrepayBillScreenState extends State<BankPrepayBillScreen> {
  String _category = 'Electricity';
  final _title = TextEditingController();
  final _company = TextEditingController();
  final _ref = TextEditingController();
  final _payee = TextEditingController();
  final _monthly = TextEditingController();
  String _method = 'MPESA';
  int _count = 3;
  int _day = 5;
  String _from = 'WALLET';
  num _wallet = 0;
  List<Map<String, dynamic>> _subs = [];
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _loadFunds();
  }

  Future<void> _loadFunds() async {
    try {
      final d = await ApiService.bankDashboard();
      if (!mounted) return;
      setState(() {
        _wallet = _n(d['balances']['USD']);
        _subs = ((d['subaccounts']?['accounts'] as List?) ?? []).cast<Map<String, dynamic>>();
      });
    } catch (_) {}
  }

  num get _monthlyAmount => num.tryParse(_monthly.text.trim()) ?? 0;
  num get _total => _monthlyAmount * _count;
  num get _available => _from == 'WALLET' ? _wallet : _n(_subs.firstWhere((s) => s['id'] == _from, orElse: () => {})['balance']);

  DateTime get _firstDue {
    final t = DateTime.now();
    var first = DateTime(t.year, t.month, _day);
    if (first.isBefore(DateTime(t.year, t.month, t.day + 2))) first = DateTime(t.year, t.month + 1, _day);
    return first;
  }

  bool get _needsPayee => ['MPESA', 'EVC', 'CRYPTO'].contains(_method);
  String get _payeeLabel => switch (_method) {
    'MPESA' => 'M-Pesa number, till or paybill',
    'EVC' => 'EVC Plus number',
    'CRYPTO' => 'Wallet address',
    'CARD' => 'Name on card, last 4 digits (optional)',
    _ => 'Who collects the cash (optional)',
  };

  bool get _ready =>
      _title.text.trim().isNotEmpty && _monthlyAmount > 0 && (!_needsPayee || _payee.text.trim().isNotEmpty) && _total <= _available;

  Future<void> _submit() async {
    if (!await confirmWithPin(context)) return;
    setState(() => _busy = true);
    try {
      final r = await ApiService.bankPrepayBill({
        'title': _title.text.trim(),
        'category': _category,
        'company': _company.text.trim(),
        'accountRef': _ref.text.trim(),
        'method': _method,
        'payee': _payee.text.trim(),
        'monthly': _monthlyAmount,
        'months': _count,
        'dayOfMonth': _day,
        'fundFrom': _from,
      });
      if (!mounted) return;
      BybitToast.show(context, '${_title.text.trim()} prepaid for $_count months', type: BybitToastType.success);
      Navigator.of(context).pushReplacement(kashRoute(BankBillDetailScreen(billId: r['bill']['id'] as String)));
    } catch (e) {
      if (mounted) _err(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _stepper(String label, String value, VoidCallback? minus, VoidCallback? plus) => _Panel(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
    child: Row(
      children: [
        const SizedBox(width: 6),
        Expanded(child: Text(label, style: const TextStyle(color: BybitPalette.muted, fontWeight: FontWeight.w700))),
        IconButton(onPressed: minus, icon: Icon(Icons.remove_circle_outline_rounded, color: minus == null ? BybitPalette.selected : Colors.white)),
        SizedBox(width: 44, child: Text(value, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w900))),
        IconButton(onPressed: plus, icon: Icon(Icons.add_circle_outline_rounded, color: plus == null ? BybitPalette.selected : Colors.white)),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final first = _firstDue;
    final last = DateTime(first.year, first.month + _count - 1, _day);
    final short = _total > _available;
    return Scaffold(
      backgroundColor: BybitPalette.bg,
      appBar: const BybitSubHeader('Prepay a bill'),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 40),
          children: [
            const Text(
              'Pay a monthly bill months ahead. The money is set aside now; each month we pay it and send you the proof.',
              style: TextStyle(color: BybitPalette.muted, height: 1.35),
            ),
            _Section('What bill?'),
            _choiceRow<String>(
              [for (final c in ['Electricity', 'Water', 'Rent', 'School', 'Phone & internet', 'Health', 'Other']) (c, c, categoryIcon(c))],
              _category,
              (v) => setState(() => _category = v),
            ),
            const SizedBox(height: 14),
            TextField(controller: _title, onChanged: (_) => setState(() {}), style: const TextStyle(color: Colors.white), decoration: _field('Bill name', hint: 'e.g. KPLC tokens')),
            const SizedBox(height: 12),
            TextField(controller: _company, style: const TextStyle(color: Colors.white), decoration: _field('Company', hint: 'e.g. Kenya Power')),
            const SizedBox(height: 12),
            TextField(controller: _ref, style: const TextStyle(color: Colors.white), decoration: _field('Account or meter number (optional)')),
            _Section('How we pay them'),
            _choiceRow<String>(
              [for (final m in bankMethods.where((m) => _billMethods.contains(m.$1))) (m.$1, m.$2, m.$3)],
              _method,
              (v) => setState(() => _method = v),
            ),
            const SizedBox(height: 14),
            TextField(controller: _payee, onChanged: (_) => setState(() {}), style: const TextStyle(color: Colors.white), decoration: _field(_payeeLabel)),
            _Section('Amount and months'),
            TextField(
              controller: _monthly,
              onChanged: (_) => setState(() {}),
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))],
              style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w900),
              decoration: _field('Each month (USD)', prefix: const Icon(Icons.attach_money_rounded, color: BybitPalette.muted)),
            ),
            const SizedBox(height: 12),
            _stepper('Months to prepay', '$_count', _count > 1 ? () => setState(() => _count--) : null, _count < 12 ? () => setState(() => _count++) : null),
            const SizedBox(height: 10),
            _stepper('Pay on day', '$_day', _day > 1 ? () => setState(() => _day--) : null, _day < 28 ? () => setState(() => _day++) : null),
            _Section('Pay from'),
            _choiceRow<String>(
              [
                ('WALLET', 'USD wallet · ${usd(_wallet)}', Icons.account_balance_wallet_rounded),
                for (final s in _subs) (s['id'] as String, '${s['name']} · ${usd(_n(s['balance']))}', Icons.savings_rounded),
              ],
              _from,
              (v) => setState(() => _from = v),
            ),
            const SizedBox(height: 18),
            _Panel(
              padding: const EdgeInsets.all(18),
              child: Column(
                children: [
                  for (final (l, v) in [
                    ('Each month', usd(_monthlyAmount)),
                    ('Months', '$_count'),
                    ('First payment', '${first.day} ${_months[first.month - 1]} ${first.year}'),
                    ('Last payment', '${last.day} ${_months[last.month - 1]} ${last.year}'),
                  ])
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 5),
                      child: Row(
                        children: [
                          Text(l, style: const TextStyle(color: BybitPalette.muted)),
                          const Spacer(),
                          Text(v, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
                        ],
                      ),
                    ),
                  const Divider(color: BybitPalette.hairline, height: 20),
                  Row(
                    children: [
                      const Text('You pay now', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
                      const Spacer(),
                      Text(usd(_total), style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w900)),
                    ],
                  ),
                  if (short) ...[
                    const SizedBox(height: 8),
                    Text('Not enough there: you have ${usd(_available)}', style: const TextStyle(color: BybitPalette.red, fontSize: 12.5)),
                  ],
                  const SizedBox(height: 6),
                  const Text('No fee. Cancel any time and get back the months not yet paid.', style: TextStyle(color: BybitPalette.muted, fontSize: 12)),
                ],
              ),
            ),
            const SizedBox(height: 20),
            BybitPrimaryButton(label: _busy ? 'Paying…' : 'Prepay ${usd(_total)}', enabled: _ready && !_busy, onTap: _submit),
          ],
        ),
      ),
    );
  }
}

// ── Plan tab ──────────────────────────────────────────────────────────────

class _PlanTab extends StatelessWidget {
  final Map<String, dynamic> d;
  final _DigitalBankingDashboardState host;
  const _PlanTab({required this.d, required this.host});

  @override
  Widget build(BuildContext context) {
    final month = d['thisMonth'] as Map<String, dynamic>;
    final limit = _n(month['limit']);
    final inBudget = _n(month['plannedInBudget']);
    final used = limit > 0 ? (inBudget / limit).toDouble() : 0.0;
    final goals = (d['goals'] as List).cast<Map<String, dynamic>>();
    final target = _n(d['goalsTarget']);
    final saved = _n(d['goalsSaved']);
    final loan = d['loan'] as Map<String, dynamic>?;

    Widget row({
      required IconData icon,
      required Color color,
      required String title,
      required String sub,
      required Widget visual,
      required Widget screen,
    }) => Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: TouchScale(
        onTap: () => host._open(screen),
        child: _Panel(
          padding: const EdgeInsets.all(18),
          child: Row(
            children: [
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(color: color.withValues(alpha: 0.16), borderRadius: BorderRadius.circular(15)),
                child: Icon(icon, color: color),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 16)),
                    const SizedBox(height: 3),
                    Text(sub, style: const TextStyle(color: BybitPalette.muted, fontSize: 12.5)),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              visual,
            ],
          ),
        ),
      ),
    );

    final months = (d['months'] as List).cast<Map<String, dynamic>>();
    final maxM = months.fold<num>(0, (m, e) => math.max(m, _n(e['total'])));

    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 40),
      children: [
        row(
          icon: Icons.calendar_month_rounded,
          color: _blue,
          title: 'Year plan',
          sub: '${usd(_n(d['yearPlanned']))} planned in ${d['year']}',
          screen: const BankPlanScreen(),
          visual: SizedBox(
            width: 60,
            height: 34,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                for (final m in months)
                  Expanded(
                    child: Container(
                      margin: const EdgeInsets.symmetric(horizontal: 0.8),
                      height: maxM == 0 ? 3 : math.max(3, 34 * _n(m['total']) / maxM).toDouble(),
                      decoration: BoxDecoration(color: _blue.withValues(alpha: 0.7), borderRadius: BorderRadius.circular(2)),
                    ),
                  ),
              ],
            ),
          ),
        ),
        row(
          icon: Icons.pie_chart_rounded,
          color: _gold,
          title: 'Budget',
          sub: limit > 0 ? '${usd(inBudget)} of ${usd(limit)} this month' : 'Set monthly limits',
          screen: const BankBudgetScreen(),
          visual: _Ring(
            value: used,
            size: 52,
            color: used > 1 ? BybitPalette.red : _gold,
            center: Text(limit > 0 ? '${(used * 100).round()}%' : '—', style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w900)),
          ),
        ),
        row(
          icon: Icons.trending_up_rounded,
          color: _teal,
          title: 'Goals',
          sub: goals.isEmpty ? 'Savings and investment goals' : '${usd(saved)} of ${usd(target)} saved',
          screen: const BankGoalsScreen(),
          visual: _Ring(
            value: target == 0 ? 0 : (saved / target).toDouble(),
            size: 52,
            color: _teal,
            center: Text('${goals.length}', style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w900)),
          ),
        ),
        row(
          icon: Icons.request_quote_rounded,
          color: BybitPalette.accentSoft,
          title: 'Loans',
          sub: loan == null ? 'Borrow for a plan, item by item' : '${usd(_n(loan['amount']))} · ${loanStatusLabel(loan['status'])}',
          screen: const BankLoansScreen(),
          visual: const Icon(Icons.chevron_right_rounded, color: BybitPalette.muted),
        ),
      ],
    );
  }
}
