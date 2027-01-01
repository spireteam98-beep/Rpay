import 'dart:convert';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../services/api_service.dart';
import '../widgets/bybit_wallet_ui.dart';
import '../widgets/kash_widgets.dart';
import '../widgets/pin_verification_sheet.dart';
import '../widgets/polish.dart';
import '../widgets/touch_scale.dart';

// ─────────────────────────────────────────────────────────────────────────
// Digital banking: yearly spending plan, budgets, savings / investment
// goals and planned loans. Opt-in: the customer allows access first.
// ─────────────────────────────────────────────────────────────────────────

const bankCategories = [
  'School',
  'Rent',
  'Electricity',
  'Water',
  'Food',
  'Transport',
  'Health',
  'Phone & internet',
  'Business',
  'Family',
  'Savings',
  'Other',
];

const bankMethods = <(String, String, IconData)>[
  ('FAREENN', 'Fareenn', Icons.account_balance_wallet_rounded),
  ('MPESA', 'M-Pesa', Icons.phone_android_rounded),
  ('EVC', 'EVC Plus', Icons.smartphone_rounded),
  ('CARD', 'Card', Icons.credit_card_rounded),
  ('CRYPTO', 'Crypto', Icons.currency_bitcoin_rounded),
  ('CASH', 'Cash', Icons.payments_rounded),
];

String bankMethodName(String? id) =>
    bankMethods.firstWhere((m) => m.$1 == id, orElse: () => bankMethods.first).$2;
IconData bankMethodIcon(String? id) =>
    bankMethods.firstWhere((m) => m.$1 == id, orElse: () => bankMethods.first).$3;

IconData categoryIcon(String c) => switch (c) {
  'School' => Icons.school_rounded,
  'Rent' => Icons.home_rounded,
  'Electricity' => Icons.bolt_rounded,
  'Water' => Icons.water_drop_rounded,
  'Food' => Icons.restaurant_rounded,
  'Transport' => Icons.directions_bus_rounded,
  'Health' => Icons.local_hospital_rounded,
  'Phone & internet' => Icons.wifi_rounded,
  'Business' => Icons.storefront_rounded,
  'Family' => Icons.family_restroom_rounded,
  'Savings' => Icons.savings_rounded,
  _ => Icons.category_rounded,
};

const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
const _gold = Color(0xFFFFC857);
const _teal = Color(0xFF20C997);
const _blue = Color(0xFF6CB8F2);

String usd(num v) {
  final neg = v < 0;
  final s = v.abs().toStringAsFixed(2);
  final parts = s.split('.');
  final whole = parts[0].replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (_) => ',');
  return '${neg ? '-' : ''}\$$whole.${parts[1]}';
}

num _n(dynamic v) => (v as num?) ?? 0;

String _niceDate(String? iso) {
  if (iso == null || iso.length < 10) return '—';
  final d = DateTime.parse(iso);
  return '${d.day} ${_months[d.month - 1]} ${d.year}';
}

String _iso(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

void _err(BuildContext context, Object e) => BybitToast.show(
  context,
  e is ApiException ? e.message : 'Something went wrong. Try again.',
  type: BybitToastType.error,
);

// ── Shared pieces ─────────────────────────────────────────────────────────

class _Panel extends StatelessWidget {
  final Widget child;
  final EdgeInsets padding;
  final Gradient? gradient;
  const _Panel({required this.child, this.padding = const EdgeInsets.all(16), this.gradient});

  @override
  Widget build(BuildContext context) => Container(
    padding: padding,
    decoration: BoxDecoration(
      color: gradient == null ? BybitPalette.surface : null,
      gradient: gradient,
      borderRadius: BorderRadius.circular(20),
      border: Border.all(color: BybitPalette.hairline),
    ),
    child: child,
  );
}

class _Title extends StatelessWidget {
  final String text;
  final String? action;
  final VoidCallback? onAction;
  const _Title(this.text, {this.action, this.onAction});

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(2, 24, 2, 12),
    child: Row(
      children: [
        Expanded(
          child: Text(
            text,
            style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w900),
          ),
        ),
        if (action != null)
          GestureDetector(
            onTap: onAction,
            child: Text(
              action!,
              style: const TextStyle(color: BybitPalette.accentSoft, fontWeight: FontWeight.w800),
            ),
          ),
      ],
    ),
  );
}

class _Chip extends StatelessWidget {
  final String label;
  final Color color;
  const _Chip(this.label, this.color);

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.16),
      borderRadius: BorderRadius.circular(100),
    ),
    child: Text(label, style: TextStyle(color: color, fontSize: 11.5, fontWeight: FontWeight.w800)),
  );
}

Color loanStatusColor(String? s) => switch (s) {
  'PENDING' => _gold,
  'ACTIVE' => _blue,
  'REPAID' => _teal,
  'PAID' => _teal,
  'LATE' => BybitPalette.red,
  _ => BybitPalette.muted,
};

String loanStatusLabel(String? s) => switch (s) {
  'PENDING' => 'Waiting for approval',
  'ACTIVE' => 'Active',
  'REPAID' => 'Repaid',
  'REJECTED' => 'Not approved',
  'CANCELLED' => 'Cancelled',
  _ => s ?? '',
};

class _Bar extends StatelessWidget {
  final double value; // 0..1
  final Color color;
  final double height;
  const _Bar(this.value, {this.color = BybitPalette.accent, this.height = 8});

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(100),
    child: Stack(
      children: [
        Container(height: height, color: BybitPalette.surface2),
        FractionallySizedBox(
          widthFactor: value.clamp(0, 1).toDouble(),
          child: Container(height: height, color: color),
        ),
      ],
    ),
  );
}

/// Ring progress used on the dashboard.
class _Ring extends StatelessWidget {
  final double value;
  final Color color;
  final Widget center;
  final double size;
  const _Ring({required this.value, required this.color, required this.center, this.size = 92});

  @override
  Widget build(BuildContext context) => SizedBox(
    width: size,
    height: size,
    child: CustomPaint(
      painter: _RingPainter(value.clamp(0, 1).toDouble(), color),
      child: Center(child: center),
    ),
  );
}

class _RingPainter extends CustomPainter {
  final double v;
  final Color color;
  _RingPainter(this.v, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final p = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 9
      ..strokeCap = StrokeCap.round;
    canvas.drawArc(rect.deflate(6), 0, math.pi * 2, false, p..color = BybitPalette.surface2);
    canvas.drawArc(rect.deflate(6), -math.pi / 2, math.pi * 2 * v, false, p..color = color);
  }

  @override
  bool shouldRepaint(covariant _RingPainter old) => old.v != v || old.color != color;
}

/// 12 monthly bars of planned spending.
class _MonthBars extends StatelessWidget {
  final List<dynamic> months;
  final int? highlight;
  const _MonthBars(this.months, {this.highlight});

  @override
  Widget build(BuildContext context) {
    final max = months.fold<num>(0, (m, e) => math.max(m, _n(e['total'])));
    return SizedBox(
      height: 130,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (var i = 0; i < months.length; i++)
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 3),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    AnimatedContainer(
                      duration: Duration(milliseconds: 400 + i * 40),
                      curve: Curves.easeOutCubic,
                      height: max == 0 ? 4 : math.max(4, 96 * _n(months[i]['total']) / max).toDouble(),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(6),
                        gradient: LinearGradient(
                          begin: Alignment.bottomCenter,
                          end: Alignment.topCenter,
                          colors:
                              i + 1 == highlight
                                  ? const [BybitPalette.accentDeep, BybitPalette.accentSoft]
                                  : [BybitPalette.surface2, BybitPalette.selected],
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      _months[i].substring(0, 1),
                      style: TextStyle(
                        color: i + 1 == highlight ? Colors.white : BybitPalette.muted2,
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

Future<DateTime?> _pickDate(BuildContext context, {DateTime? initial, DateTime? first, DateTime? last}) {
  final now = DateTime.now();
  return showDatePicker(
    context: context,
    initialDate: initial ?? now,
    firstDate: first ?? DateTime(now.year - 1),
    lastDate: last ?? DateTime(now.year + 2),
    builder:
        (ctx, child) => Theme(
          data: ThemeData.dark().copyWith(
            colorScheme: const ColorScheme.dark(primary: BybitPalette.accent, surface: BybitPalette.surface),
          ),
          child: child!,
        ),
  );
}

InputDecoration _field(String label, {String? hint, Widget? prefix}) => InputDecoration(
  labelText: label,
  hintText: hint,
  prefixIcon: prefix,
  labelStyle: const TextStyle(color: BybitPalette.muted),
  hintStyle: const TextStyle(color: BybitPalette.muted2),
  filled: true,
  fillColor: BybitPalette.surface2,
  border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
);

Widget _choiceRow<T>(List<(T, String, IconData?)> options, T selected, ValueChanged<T> onPick) => Wrap(
  spacing: 8,
  runSpacing: 8,
  children: [
    for (final (v, label, icon) in options)
      ChoiceChip(
        avatar: icon == null ? null : Icon(icon, size: 16, color: v == selected ? Colors.white : BybitPalette.muted),
        label: Text(label),
        selected: v == selected,
        onSelected: (_) => onPick(v),
        showCheckmark: false,
        selectedColor: BybitPalette.accent,
        backgroundColor: BybitPalette.surface2,
        side: BorderSide.none,
        labelStyle: TextStyle(
          color: v == selected ? Colors.white : BybitPalette.muted,
          fontWeight: FontWeight.w800,
        ),
      ),
  ],
);

Future<T?> _sheet<T>(BuildContext context, Widget child) => showModalBottomSheet<T>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  backgroundColor: BybitPalette.surface,
  shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
  builder:
      (ctx) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
        child: SafeArea(child: SingleChildScrollView(padding: const EdgeInsets.fromLTRB(20, 14, 20, 20), child: child)),
      ),
);

Widget _sheetHandle(String title) => Column(
  children: [
    Container(width: 40, height: 4, decoration: BoxDecoration(color: BybitPalette.selected, borderRadius: BorderRadius.circular(4))),
    const SizedBox(height: 16),
    Align(
      alignment: Alignment.centerLeft,
      child: Text(title, style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w900)),
    ),
    const SizedBox(height: 16),
  ],
);

// ── Entry: consent or dashboard ───────────────────────────────────────────

class DigitalBankingEntry extends StatefulWidget {
  const DigitalBankingEntry({super.key});

  @override
  State<DigitalBankingEntry> createState() => _DigitalBankingEntryState();
}

class _DigitalBankingEntryState extends State<DigitalBankingEntry> {
  bool? _enrolled;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final s = await ApiService.bankStatus();
      if (mounted) setState(() => _enrolled = s['enrolled'] == true);
    } catch (e) {
      if (mounted) setState(() => _error = e is ApiException ? e.message : 'Could not load');
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_enrolled == true) return const DigitalBankingDashboard();
    if (_enrolled == false) return _ConsentScreen(onAllowed: () => setState(() => _enrolled = true));
    return Scaffold(
      backgroundColor: BybitPalette.bg,
      appBar: const BybitSubHeader('Digital banking'),
      body: Center(
        child:
            _error == null
                ? const CircularProgressIndicator(color: BybitPalette.accent)
                : Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(_error!, textAlign: TextAlign.center, style: const TextStyle(color: BybitPalette.muted)),
                ),
      ),
    );
  }
}

class _ConsentScreen extends StatefulWidget {
  final VoidCallback onAllowed;
  const _ConsentScreen({required this.onAllowed});

  @override
  State<_ConsentScreen> createState() => _ConsentScreenState();
}

class _ConsentScreenState extends State<_ConsentScreen> {
  bool _agree = false;
  bool _busy = false;

  Future<void> _allow() async {
    setState(() => _busy = true);
    try {
      await ApiService.bankEnroll();
      HapticFeedback.mediumImpact();
      widget.onAllowed();
    } catch (e) {
      if (mounted) _err(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _feature(IconData icon, Color color, String title, String sub) => Padding(
    padding: const EdgeInsets.only(bottom: 14),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(color: color.withValues(alpha: 0.15), borderRadius: BorderRadius.circular(14)),
          child: Icon(icon, color: color),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 15)),
              const SizedBox(height: 2),
              Text(sub, style: const TextStyle(color: BybitPalette.muted, fontSize: 13, height: 1.35)),
            ],
          ),
        ),
      ],
    ),
  );

  Widget _term(String t) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Padding(
          padding: EdgeInsets.only(top: 6),
          child: Icon(Icons.circle, size: 6, color: BybitPalette.muted),
        ),
        const SizedBox(width: 10),
        Expanded(child: Text(t, style: const TextStyle(color: BybitPalette.muted, fontSize: 13, height: 1.4))),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: BybitPalette.bg,
      appBar: const BybitSubHeader('Digital banking'),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 30),
          children: [
            _Panel(
              padding: const EdgeInsets.all(22),
              gradient: const LinearGradient(
                colors: [Color(0xFF5A0000), Color(0xFF1C1C1E)],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
              child: const Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.account_balance_rounded, color: Colors.white, size: 36),
                  SizedBox(height: 14),
                  Text(
                    'Your own bank, planned your way',
                    style: TextStyle(color: Colors.white, fontSize: 24, fontWeight: FontWeight.w900, height: 1.15),
                  ),
                  SizedBox(height: 8),
                  Text(
                    'Plan every dollar of your year, even before you have it. Set budgets, grow goals, and plan loans item by item.',
                    style: TextStyle(color: Color(0xFFE0E0E0), fontSize: 14, height: 1.4),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 22),
            _feature(Icons.calendar_month_rounded, _blue, 'Plan your year', 'School, rent, electricity… what, where, when and which company.'),
            _feature(Icons.pie_chart_rounded, _gold, 'Budgets', 'A monthly limit per category, and a warning when a plan goes over.'),
            _feature(Icons.trending_up_rounded, _teal, 'Savings & investment goals', 'See when you reach each goal with what you put away each month.'),
            _feature(Icons.request_quote_rounded, BybitPalette.accentSoft, 'Planned loans', 'Borrow for a plan. We pay each item for you by M-Pesa, EVC, card, crypto, cash or Fareenn, and send you the proof.'),
            const SizedBox(height: 6),
            _Panel(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Before you allow access', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
                  const SizedBox(height: 10),
                  _term('Fareenn keeps your plans, budgets and goals to show them to you. We never share them or sell them.'),
                  _term('Loan requests are checked by our team using your Fareenn account and verification. Approval is not guaranteed.'),
                  _term('Loan cost is shown before you apply: a flat fee and its APR (never above 36% a year). Repayment always runs for more than 60 days.'),
                  _term('Goals are for planning. Fareenn does not invest your money.'),
                  _term('You can stop using digital banking at any time. An open loan still has to be repaid.'),
                ],
              ),
            ),
            const SizedBox(height: 14),
            GestureDetector(
              onTap: () => setState(() => _agree = !_agree),
              child: Row(
                children: [
                  Checkbox(
                    value: _agree,
                    onChanged: (v) => setState(() => _agree = v == true),
                    activeColor: BybitPalette.accent,
                  ),
                  const Expanded(
                    child: Text('I agree to the digital banking terms above', style: TextStyle(color: Colors.white)),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 10),
            BybitPrimaryButton(
              label: _busy ? 'Opening…' : 'Allow access to digital banking',
              enabled: _agree && !_busy,
              onTap: _allow,
            ),
          ],
        ),
      ),
    );
  }
}

// ── Dashboard ─────────────────────────────────────────────────────────────

class DigitalBankingDashboard extends StatefulWidget {
  const DigitalBankingDashboard({super.key});

  @override
  State<DigitalBankingDashboard> createState() => _DigitalBankingDashboardState();
}

class _DigitalBankingDashboardState extends State<DigitalBankingDashboard> {
  Map<String, dynamic>? _d;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final d = await ApiService.bankDashboard();
      if (mounted) setState(() => _d = d);
    } catch (e) {
      if (mounted) _err(context, e);
    }
  }

  Future<void> _open(Widget screen) async {
    await Navigator.of(context).push(kashRoute(screen));
    _load();
  }

  Widget _tile(IconData icon, Color color, String label, String value, Widget screen) => Expanded(
    child: TouchScale(
      onTap: () => _open(screen),
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: BybitPalette.surface,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: BybitPalette.hairline),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(color: color.withValues(alpha: 0.16), borderRadius: BorderRadius.circular(12)),
              child: Icon(icon, color: color, size: 20),
            ),
            const SizedBox(height: 12),
            Text(label, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 15)),
            const SizedBox(height: 2),
            Text(value, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: BybitPalette.muted, fontSize: 12.5)),
          ],
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final d = _d;
    return Scaffold(
      backgroundColor: BybitPalette.bg,
      appBar: const BybitSubHeader('Digital banking'),
      body: SafeArea(
        child:
            d == null
                ? const Center(child: CircularProgressIndicator(color: BybitPalette.accent))
                : RefreshIndicator(
                  onRefresh: _load,
                  color: BybitPalette.accent,
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(20, 4, 20, 36),
                    children: [
                      _hero(d),
                      const SizedBox(height: 14),
                      Row(
                        children: [
                          _tile(Icons.calendar_month_rounded, _blue, 'Year plan', '${usd(_n(d['yearPlanned']))} planned', const BankPlanScreen()),
                          const SizedBox(width: 12),
                          _tile(Icons.pie_chart_rounded, _gold, 'Budget', '${usd(_n(d['thisMonth']['planned']))} this month', const BankBudgetScreen()),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          _tile(Icons.trending_up_rounded, _teal, 'Goals', '${(d['goals'] as List).length} goals', const BankGoalsScreen()),
                          const SizedBox(width: 12),
                          _tile(Icons.request_quote_rounded, BybitPalette.accentSoft, 'Loans', d['loan'] == null ? 'Plan a loan' : loanStatusLabel(d['loan']['status']), const BankLoansScreen()),
                        ],
                      ),
                      _Title('Your ${d['year']}', action: 'Open plan', onAction: () => _open(const BankPlanScreen())),
                      _Panel(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(usd(_n(d['yearPlanned'])), style: const TextStyle(color: Colors.white, fontSize: 24, fontWeight: FontWeight.w900)),
                            const Text('planned spending this year', style: TextStyle(color: BybitPalette.muted, fontSize: 13)),
                            const SizedBox(height: 16),
                            _MonthBars(d['months'] as List, highlight: DateTime.now().month),
                          ],
                        ),
                      ),
                      if (d['loan'] != null) ...[
                        _Title('Your loan', action: 'Details', onAction: () => _open(BankLoanDetailScreen(loanId: d['loan']['id']))),
                        _loanCard(d['loan'] as Map<String, dynamic>),
                      ],
                      _Title('Coming up', action: 'Add', onAction: () async {
                        final ok = await showPlanItemSheet(context);
                        if (ok == true) _load();
                      }),
                      if ((d['upcoming'] as List).isEmpty)
                        const _Empty(icon: Icons.event_available_rounded, text: 'Nothing planned yet. Add school fees, rent, bills…')
                      else
                        ...(d['upcoming'] as List).map((i) => _PlanRow(item: i as Map<String, dynamic>)),
                      if ((d['goals'] as List).isNotEmpty) ...[
                        _Title('Goals', action: 'All', onAction: () => _open(const BankGoalsScreen())),
                        ...(d['goals'] as List).take(3).map((g) => _GoalCard(goal: g as Map<String, dynamic>)),
                      ],
                    ],
                  ),
                ),
      ),
    );
  }

  Widget _hero(Map<String, dynamic> d) {
    final month = d['thisMonth'] as Map<String, dynamic>;
    final limit = _n(month['limit']);
    final planned = _n(month['planned']);
    final inBudget = _n(month['plannedInBudget']);
    final used = limit > 0 ? inBudget / limit : 0.0;
    return _Panel(
      padding: const EdgeInsets.all(20),
      gradient: const LinearGradient(
        colors: [Color(0xFF7A0000), Color(0xFF2A0A0A), Color(0xFF1C1C1E)],
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Hi ${(d['name'] as String? ?? '').split(' ').first}', style: const TextStyle(color: Color(0xFFE0E0E0), fontSize: 14)),
                const SizedBox(height: 6),
                Text(usd(_n(d['balances']['USD'])), style: const TextStyle(color: Colors.white, fontSize: 30, fontWeight: FontWeight.w900)),
                const Text('in your USD wallet', style: TextStyle(color: Color(0xFFBDBDBD), fontSize: 12.5)),
                const SizedBox(height: 14),
                Text(
                  limit > 0
                      ? '${usd(planned)} planned this month\n${usd(inBudget)} of ${usd(limit)} budgeted'
                      : '${usd(planned)} planned this month',
                  style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w700),
                ),
              ],
            ),
          ),
          _Ring(
            value: used.toDouble(),
            color: used > 1 ? BybitPalette.red : _gold,
            center: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(limit > 0 ? '${(used * 100).round()}%' : '—', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 18)),
                const Text('budget', style: TextStyle(color: Color(0xFFBDBDBD), fontSize: 11)),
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
      onTap: () => _open(BankLoanDetailScreen(loanId: l['id'])),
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

class _Empty extends StatelessWidget {
  final IconData icon;
  final String text;
  const _Empty({required this.icon, required this.text});

  @override
  Widget build(BuildContext context) => _Panel(
    padding: const EdgeInsets.all(20),
    child: Row(
      children: [
        Icon(icon, color: BybitPalette.muted),
        const SizedBox(width: 14),
        Expanded(child: Text(text, style: const TextStyle(color: BybitPalette.muted))),
      ],
    ),
  );
}

// ── Year plan ─────────────────────────────────────────────────────────────

class _PlanRow extends StatelessWidget {
  final Map<String, dynamic> item;
  final VoidCallback? onTap;
  final ValueChanged<bool>? onDone;
  const _PlanRow({required this.item, this.onTap, this.onDone});

  @override
  Widget build(BuildContext context) {
    final done = item['done'] == true;
    final sub = [
      _niceDate(item['date']),
      if (item['company'] != null) item['company'],
      bankMethodName(item['method']),
      if (item['repeatMonthly'] == true) 'every month',
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: TouchScale(
        onTap: onTap ?? () {},
        child: _Panel(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(color: BybitPalette.surface2, borderRadius: BorderRadius.circular(13)),
                child: Icon(categoryIcon(item['category'] ?? ''), color: done ? _teal : Colors.white, size: 20),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item['title'] ?? '',
                      style: TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w800,
                        decoration: done ? TextDecoration.lineThrough : null,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: BybitPalette.muted, fontSize: 12)),
                  ],
                ),
              ),
              Text(usd(_n(item['amount'])), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900)),
              if (onDone != null)
                Checkbox(value: done, onChanged: (v) => onDone!(v == true), activeColor: _teal),
            ],
          ),
        ),
      ),
    );
  }
}

/// Add (or edit) a plan item. Returns true when saved.
Future<bool?> showPlanItemSheet(BuildContext context, {Map<String, dynamic>? item}) =>
    _sheet<bool>(context, _PlanItemForm(item: item));

class _PlanItemForm extends StatefulWidget {
  final Map<String, dynamic>? item;
  const _PlanItemForm({this.item});

  @override
  State<_PlanItemForm> createState() => _PlanItemFormState();
}

class _PlanItemFormState extends State<_PlanItemForm> {
  late final _title = TextEditingController(text: widget.item?['title']);
  late final _amount = TextEditingController(text: widget.item == null ? '' : _n(widget.item!['amount']).toString());
  late final _company = TextEditingController(text: widget.item?['company']);
  late final _place = TextEditingController(text: widget.item?['place']);
  late String _category = widget.item?['category'] ?? 'School';
  late String _method = widget.item?['method'] ?? 'MPESA';
  late DateTime _date = widget.item == null ? DateTime.now().add(const Duration(days: 7)) : DateTime.parse(widget.item!['date']);
  late bool _repeat = widget.item?['repeatMonthly'] == true;
  bool _busy = false;

  Future<void> _save() async {
    setState(() => _busy = true);
    final body = {
      'title': _title.text.trim().isEmpty ? _category : _title.text.trim(),
      'category': _category,
      'amount': double.tryParse(_amount.text.trim()) ?? 0,
      'date': _iso(_date),
      'company': _company.text.trim(),
      'place': _place.text.trim(),
      'method': _method,
      'repeatMonthly': _repeat,
    };
    try {
      if (widget.item == null) {
        await ApiService.bankAddPlanItem(body);
      } else {
        await ApiService.bankUpdatePlanItem(widget.item!['id'], body);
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
      _sheetHandle(widget.item == null ? 'Plan a payment' : 'Edit payment'),
      _choiceRow<String>([for (final c in bankCategories) (c, c, categoryIcon(c))], _category, (v) => setState(() => _category = v)),
      const SizedBox(height: 14),
      TextField(controller: _title, style: const TextStyle(color: Colors.white), decoration: _field('What for', hint: 'e.g. Term 1 school fees')),
      const SizedBox(height: 10),
      TextField(
        controller: _amount,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        style: const TextStyle(color: Colors.white),
        decoration: _field('Amount (USD)', prefix: const Icon(Icons.attach_money_rounded, color: BybitPalette.muted)),
      ),
      const SizedBox(height: 10),
      TextField(controller: _company, style: const TextStyle(color: Colors.white), decoration: _field('Company / who gets paid', hint: 'e.g. Hillside Academy')),
      const SizedBox(height: 10),
      TextField(controller: _place, style: const TextStyle(color: Colors.white), decoration: _field('Where', hint: 'e.g. Nairobi')),
      const SizedBox(height: 10),
      ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.event_rounded, color: BybitPalette.muted),
        title: const Text('When', style: TextStyle(color: BybitPalette.muted)),
        trailing: Text(_niceDate(_iso(_date)), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
        onTap: () async {
          final d = await _pickDate(context, initial: _date);
          if (d != null) setState(() => _date = d);
        },
      ),
      const Text('Paid by', style: TextStyle(color: BybitPalette.muted)),
      const SizedBox(height: 8),
      _choiceRow<String>([for (final m in bankMethods) (m.$1, m.$2, m.$3)], _method, (v) => setState(() => _method = v)),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('Repeats every month', style: TextStyle(color: Colors.white)),
        value: _repeat,
        activeThumbColor: BybitPalette.accent,
        onChanged: (v) => setState(() => _repeat = v),
      ),
      const SizedBox(height: 6),
      BybitPrimaryButton(label: _busy ? 'Saving…' : 'Save', enabled: !_busy, onTap: _save),
    ],
  );
}

class BankPlanScreen extends StatefulWidget {
  const BankPlanScreen({super.key});

  @override
  State<BankPlanScreen> createState() => _BankPlanScreenState();
}

class _BankPlanScreenState extends State<BankPlanScreen> {
  int _year = DateTime.now().year;
  int? _month;
  Map<String, dynamic>? _plan;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final p = await ApiService.bankPlan(_year);
      if (mounted) setState(() => _plan = p);
    } catch (e) {
      if (mounted) _err(context, e);
    }
  }

  bool _inMonth(Map<String, dynamic> i, int m) {
    final d = DateTime.parse(i['date']);
    if (i['repeatMonthly'] == true) return d.year < _year || (d.year == _year && d.month <= m);
    return d.year == _year && d.month == m;
  }

  @override
  Widget build(BuildContext context) {
    final p = _plan;
    final items = ((p?['items'] as List?) ?? const []).cast<Map<String, dynamic>>();
    return Scaffold(
      backgroundColor: BybitPalette.bg,
      appBar: const BybitSubHeader('Year plan'),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: BybitPalette.accent,
        onPressed: () async {
          if (await showPlanItemSheet(context) == true) _load();
        },
        icon: const Icon(Icons.add_rounded, color: Colors.white),
        label: const Text('Plan a payment', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
      ),
      body: SafeArea(
        child:
            p == null
                ? const Center(child: CircularProgressIndicator(color: BybitPalette.accent))
                : ListView(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 100),
                  children: [
                    Row(
                      children: [
                        IconButton(
                          onPressed: () {
                            setState(() => _year--);
                            _load();
                          },
                          icon: const Icon(Icons.chevron_left_rounded, color: Colors.white),
                        ),
                        Expanded(
                          child: Text('$_year', textAlign: TextAlign.center, style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.w900)),
                        ),
                        IconButton(
                          onPressed: () {
                            setState(() => _year++);
                            _load();
                          },
                          icon: const Icon(Icons.chevron_right_rounded, color: Colors.white),
                        ),
                      ],
                    ),
                    _Panel(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            usd((p['months'] as List).fold<num>(0, (s, m) => s + _n(m['total']))),
                            style: const TextStyle(color: Colors.white, fontSize: 26, fontWeight: FontWeight.w900),
                          ),
                          const Text('planned for the year · tap a month', style: TextStyle(color: BybitPalette.muted, fontSize: 13)),
                          const SizedBox(height: 14),
                          GestureDetector(
                            onTapUp: (t) {
                              final w = context.size!.width - 72;
                              final m = (t.localPosition.dx / w * 12).floor().clamp(0, 11) + 1;
                              setState(() => _month = _month == m ? null : m);
                            },
                            child: _MonthBars(p['months'] as List, highlight: _month ?? (DateTime.now().year == _year ? DateTime.now().month : null)),
                          ),
                        ],
                      ),
                    ),
                    for (var m = 1; m <= 12; m++)
                      if (_month == null || _month == m) ...() {
                        final list = items.where((i) => _inMonth(i, m)).toList();
                        if (list.isEmpty) return <Widget>[];
                        final total = list.fold<num>(0, (s, i) => s + _n(i['amount']));
                        return [
                          _Title('${_months[m - 1]} · ${usd(total)}'),
                          ...list.map(
                            (i) => Dismissible(
                              key: ValueKey('${i['id']}-$m'),
                              direction: DismissDirection.endToStart,
                              background: Container(
                                alignment: Alignment.centerRight,
                                padding: const EdgeInsets.only(right: 20),
                                child: const Icon(Icons.delete_rounded, color: BybitPalette.red),
                              ),
                              confirmDismiss: (_) async {
                                try {
                                  await ApiService.bankDeletePlanItem(i['id']);
                                  _load();
                                  return true;
                                } catch (e) {
                                  if (context.mounted) _err(context, e);
                                  return false;
                                }
                              },
                              child: _PlanRow(
                                item: i,
                                onTap: () async {
                                  if (await showPlanItemSheet(context, item: i) == true) _load();
                                },
                                onDone:
                                    i['repeatMonthly'] == true
                                        ? null
                                        : (v) async {
                                          try {
                                            await ApiService.bankUpdatePlanItem(i['id'], {'done': v});
                                            _load();
                                          } catch (e) {
                                            if (context.mounted) _err(context, e);
                                          }
                                        },
                              ),
                            ),
                          ),
                        ];
                      }(),
                    if (items.isEmpty) ...[
                      const SizedBox(height: 20),
                      const _Empty(icon: Icons.edit_calendar_rounded, text: 'Start your plan: add school fees, rent, electricity, anything you will pay this year.'),
                    ],
                  ],
                ),
      ),
    );
  }
}

// ── Budget ────────────────────────────────────────────────────────────────

class BankBudgetScreen extends StatefulWidget {
  const BankBudgetScreen({super.key});

  @override
  State<BankBudgetScreen> createState() => _BankBudgetScreenState();
}

class _BankBudgetScreenState extends State<BankBudgetScreen> {
  DateTime _month = DateTime(DateTime.now().year, DateTime.now().month);
  Map<String, dynamic>? _b;

  String get _key => '${_month.year}-${_month.month.toString().padLeft(2, '0')}';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final b = await ApiService.bankBudgets(_key);
      if (mounted) setState(() => _b = b);
    } catch (e) {
      if (mounted) _err(context, e);
    }
  }

  Future<void> _setLimit(String category, num? current) async {
    final c = TextEditingController(text: current == null ? '' : current.toString());
    final v = await _sheet<String>(
      context,
      Column(
        children: [
          _sheetHandle('$category budget'),
          TextField(
            controller: c,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            style: const TextStyle(color: Colors.white, fontSize: 22),
            decoration: _field('Monthly limit (USD) · 0 removes it'),
          ),
          const SizedBox(height: 14),
          Builder(builder: (ctx) => BybitPrimaryButton(label: 'Save', onTap: () => Navigator.of(ctx).pop(c.text.trim()))),
        ],
      ),
    );
    if (v == null) return;
    try {
      final b = await ApiService.bankSetBudget(category, double.tryParse(v) ?? 0, _key);
      if (mounted) setState(() => _b = b);
    } catch (e) {
      if (mounted) _err(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final b = _b;
    final cats = ((b?['categories'] as List?) ?? const []).cast<Map<String, dynamic>>();
    final have = cats.map((c) => c['category']).toSet();
    final limit = _n(b?['totalLimit']);
    final planned = _n(b?['plannedInBudget']);
    final allPlanned = _n(b?['totalPlanned']);
    return Scaffold(
      backgroundColor: BybitPalette.bg,
      appBar: const BybitSubHeader('Budget'),
      body: SafeArea(
        child:
            b == null
                ? const Center(child: CircularProgressIndicator(color: BybitPalette.accent))
                : ListView(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 40),
                  children: [
                    Row(
                      children: [
                        IconButton(
                          onPressed: () {
                            setState(() => _month = DateTime(_month.year, _month.month - 1));
                            _load();
                          },
                          icon: const Icon(Icons.chevron_left_rounded, color: Colors.white),
                        ),
                        Expanded(
                          child: Text('${_months[_month.month - 1]} ${_month.year}', textAlign: TextAlign.center, style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w900)),
                        ),
                        IconButton(
                          onPressed: () {
                            setState(() => _month = DateTime(_month.year, _month.month + 1));
                            _load();
                          },
                          icon: const Icon(Icons.chevron_right_rounded, color: Colors.white),
                        ),
                      ],
                    ),
                    _Panel(
                      child: Row(
                        children: [
                          _Ring(
                            value: limit == 0 ? 0 : (planned / limit).toDouble(),
                            color: planned > limit && limit > 0 ? BybitPalette.red : _gold,
                            center: Text(limit == 0 ? '—' : '${(planned / limit * 100).round()}%', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 18)),
                          ),
                          const SizedBox(width: 18),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(usd(planned), style: const TextStyle(color: Colors.white, fontSize: 24, fontWeight: FontWeight.w900)),
                                Text(limit == 0 ? 'planned · set limits below' : 'planned of ${usd(limit)} budget', style: const TextStyle(color: BybitPalette.muted)),
                                if (allPlanned > planned)
                                  Text('${usd(allPlanned - planned)} more in categories with no limit', style: const TextStyle(color: BybitPalette.muted2, fontSize: 12)),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    const _Title('Categories'),
                    for (final c in cats)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: TouchScale(
                          onTap: () => _setLimit(c['category'], c['limit'] as num?),
                          child: _Panel(
                            child: Column(
                              children: [
                                Row(
                                  children: [
                                    Icon(categoryIcon(c['category']), color: Colors.white, size: 20),
                                    const SizedBox(width: 10),
                                    Expanded(child: Text(c['category'], style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800))),
                                    Text(
                                      c['limit'] == null ? '${usd(_n(c['planned']))} · no limit' : '${usd(_n(c['planned']))} / ${usd(_n(c['limit']))}',
                                      style: TextStyle(color: c['over'] == true ? BybitPalette.red : BybitPalette.muted, fontWeight: FontWeight.w700),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 10),
                                _Bar(
                                  c['limit'] == null || _n(c['limit']) == 0 ? 0 : (_n(c['planned']) / _n(c['limit'])).toDouble(),
                                  color: c['over'] == true ? BybitPalette.red : _gold,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    const _Title('Add a budget'),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final c in bankCategories.where((c) => !have.contains(c)))
                          ActionChip(
                            avatar: Icon(categoryIcon(c), size: 16, color: BybitPalette.muted),
                            label: Text(c),
                            backgroundColor: BybitPalette.surface,
                            side: const BorderSide(color: BybitPalette.hairline),
                            labelStyle: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700),
                            onPressed: () => _setLimit(c, null),
                          ),
                      ],
                    ),
                  ],
                ),
      ),
    );
  }
}

// ── Goals ─────────────────────────────────────────────────────────────────

class _GoalCard extends StatelessWidget {
  final Map<String, dynamic> goal;
  final VoidCallback? onTap;
  const _GoalCard({required this.goal, this.onTap});

  @override
  Widget build(BuildContext context) {
    final inv = goal['kind'] == 'INVESTMENT';
    final months = goal['monthsToTarget'];
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: TouchScale(
        onTap: onTap ?? () {},
        child: _Panel(
          child: Row(
            children: [
              _Ring(
                size: 64,
                value: _n(goal['progress']).toDouble(),
                color: inv ? _blue : _teal,
                center: Icon(inv ? Icons.trending_up_rounded : Icons.savings_rounded, color: Colors.white, size: 22),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(goal['name'] ?? '', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 15)),
                    const SizedBox(height: 2),
                    Text('${usd(_n(goal['saved']))} of ${usd(_n(goal['target']))}', style: const TextStyle(color: BybitPalette.muted, fontSize: 13)),
                    const SizedBox(height: 2),
                    Text(
                      months == null
                          ? 'Add a monthly amount to see when'
                          : months == 0
                          ? 'Reached 🎉'
                          : 'Reached by ${_niceDate(goal['reachBy'])} at ${usd(_n(goal['monthly']))}/month',
                      style: TextStyle(color: inv ? _blue : _teal, fontSize: 12.5, fontWeight: FontWeight.w700),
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
}

class BankGoalsScreen extends StatefulWidget {
  const BankGoalsScreen({super.key});

  @override
  State<BankGoalsScreen> createState() => _BankGoalsScreenState();
}

class _BankGoalsScreenState extends State<BankGoalsScreen> {
  List<Map<String, dynamic>>? _goals;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final g = await ApiService.bankGoals();
      if (mounted) setState(() => _goals = (g['goals'] as List).cast<Map<String, dynamic>>());
    } catch (e) {
      if (mounted) _err(context, e);
    }
  }

  Future<void> _add() async {
    final name = TextEditingController();
    final target = TextEditingController();
    final monthly = TextEditingController();
    final ret = TextEditingController(text: '0');
    var kind = 'SAVINGS';
    final ok = await _sheet<bool>(
      context,
      StatefulBuilder(
        builder:
            (ctx, set) => Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _sheetHandle('New goal'),
                _choiceRow<String>(
                  const [('SAVINGS', 'Savings', Icons.savings_rounded), ('INVESTMENT', 'Investment', Icons.trending_up_rounded)],
                  kind,
                  (v) => set(() => kind = v),
                ),
                const SizedBox(height: 12),
                TextField(controller: name, style: const TextStyle(color: Colors.white), decoration: _field('Goal', hint: 'e.g. New laptop, land, business stock')),
                const SizedBox(height: 10),
                TextField(controller: target, keyboardType: const TextInputType.numberWithOptions(decimal: true), style: const TextStyle(color: Colors.white), decoration: _field('Target (USD)')),
                const SizedBox(height: 10),
                TextField(controller: monthly, keyboardType: const TextInputType.numberWithOptions(decimal: true), style: const TextStyle(color: Colors.white), decoration: _field('Put away each month (USD)')),
                if (kind == 'INVESTMENT') ...[
                  const SizedBox(height: 10),
                  TextField(controller: ret, keyboardType: const TextInputType.numberWithOptions(decimal: true), style: const TextStyle(color: Colors.white), decoration: _field('Expected return % a year (estimate)')),
                  const SizedBox(height: 6),
                  const Text('For planning only. Fareenn does not invest your money.', style: TextStyle(color: BybitPalette.muted, fontSize: 12)),
                ],
                const SizedBox(height: 14),
                BybitPrimaryButton(
                  label: 'Create goal',
                  onTap: () async {
                    try {
                      await ApiService.bankAddGoal({
                        'name': name.text.trim(),
                        'kind': kind,
                        'target': double.tryParse(target.text.trim()) ?? 0,
                        'monthly': double.tryParse(monthly.text.trim()) ?? 0,
                        'expectedReturnPercent': kind == 'INVESTMENT' ? double.tryParse(ret.text.trim()) ?? 0 : 0,
                      });
                      if (ctx.mounted) Navigator.of(ctx).pop(true);
                    } catch (e) {
                      if (ctx.mounted) _err(ctx, e);
                    }
                  },
                ),
              ],
            ),
      ),
    );
    if (ok == true) _load();
  }

  Future<void> _goalActions(Map<String, dynamic> g) async {
    final amount = TextEditingController();
    final action = await _sheet<String>(
      context,
      Builder(
        builder:
            (ctx) => Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _sheetHandle(g['name']),
                TextField(
                  controller: amount,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
                  style: const TextStyle(color: Colors.white, fontSize: 20),
                  decoration: _field('Record money put aside (USD)', hint: 'e.g. 50'),
                ),
                const SizedBox(height: 14),
                BybitPrimaryButton(label: 'Add to goal', onTap: () => Navigator.of(ctx).pop('add')),
                const SizedBox(height: 8),
                Center(
                  child: TextButton(
                    onPressed: () => Navigator.of(ctx).pop('delete'),
                    child: const Text('Delete goal', style: TextStyle(color: BybitPalette.red)),
                  ),
                ),
              ],
            ),
      ),
    );
    try {
      if (action == 'add') {
        await ApiService.bankUpdateGoal(g['id'], {'addSaved': double.tryParse(amount.text.trim()) ?? 0});
      } else if (action == 'delete') {
        await ApiService.bankDeleteGoal(g['id']);
      } else {
        return;
      }
      _load();
    } catch (e) {
      if (mounted) _err(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final goals = _goals;
    return Scaffold(
      backgroundColor: BybitPalette.bg,
      appBar: const BybitSubHeader('Goals'),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: BybitPalette.accent,
        onPressed: _add,
        icon: const Icon(Icons.add_rounded, color: Colors.white),
        label: const Text('New goal', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
      ),
      body: SafeArea(
        child:
            goals == null
                ? const Center(child: CircularProgressIndicator(color: BybitPalette.accent))
                : ListView(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 100),
                  children: [
                    if (goals.isEmpty)
                      const _Empty(icon: Icons.flag_rounded, text: 'Set a goal: a laptop, land, school for next year, stock for your shop…')
                    else
                      ...goals.map((g) => _GoalCard(goal: g, onTap: () => _goalActions(g))),
                  ],
                ),
      ),
    );
  }
}

// ── Loans ─────────────────────────────────────────────────────────────────

class BankLoansScreen extends StatefulWidget {
  const BankLoansScreen({super.key});

  @override
  State<BankLoansScreen> createState() => _BankLoansScreenState();
}

class _BankLoansScreenState extends State<BankLoansScreen> {
  List<Map<String, dynamic>>? _loans;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await ApiService.bankLoans();
      if (mounted) setState(() => _loans = (r['loans'] as List).cast<Map<String, dynamic>>());
    } catch (e) {
      if (mounted) _err(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final loans = _loans;
    final open = loans?.any((l) => l['status'] == 'PENDING' || l['status'] == 'ACTIVE') ?? true;
    return Scaffold(
      backgroundColor: BybitPalette.bg,
      appBar: const BybitSubHeader('Loans'),
      body: SafeArea(
        child:
            loans == null
                ? const Center(child: CircularProgressIndicator(color: BybitPalette.accent))
                : ListView(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 40),
                  children: [
                    _Panel(
                      padding: const EdgeInsets.all(20),
                      gradient: const LinearGradient(colors: [Color(0xFF5A0000), Color(0xFF1C1C1E)], begin: Alignment.topLeft, end: Alignment.bottomRight),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text('Borrow for a plan', style: TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w900)),
                          const SizedBox(height: 6),
                          const Text(
                            'Tell us what the money is for, who gets paid, how and when. We pay each item for you and send the proof. You repay monthly from your wallet.',
                            style: TextStyle(color: Color(0xFFE0E0E0), height: 1.4),
                          ),
                          const SizedBox(height: 16),
                          BybitPrimaryButton(
                            label: open ? 'You have a loan in progress' : 'Plan a new loan',
                            enabled: !open,
                            onTap: () async {
                              await Navigator.of(context).push(kashRoute(const BankLoanApplyScreen()));
                              _load();
                            },
                          ),
                        ],
                      ),
                    ),
                    const _Title('Your loans'),
                    if (loans.isEmpty) const _Empty(icon: Icons.request_quote_rounded, text: 'No loans yet.'),
                    for (final l in loans)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: TouchScale(
                          onTap: () async {
                            await Navigator.of(context).push(kashRoute(BankLoanDetailScreen(loanId: l['id'])));
                            _load();
                          },
                          child: _Panel(
                            child: Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(usd(_n(l['amount'])), style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w900)),
                                      Text('${l['termMonths']} months · applied ${_niceDate((l['createdAt'] as String?)?.substring(0, 10))}', style: const TextStyle(color: BybitPalette.muted, fontSize: 12.5)),
                                    ],
                                  ),
                                ),
                                _Chip(loanStatusLabel(l['status']), loanStatusColor(l['status'])),
                              ],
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

/// Three steps: how much and how long → what it pays for → when you repay.
class BankLoanApplyScreen extends StatefulWidget {
  const BankLoanApplyScreen({super.key});

  @override
  State<BankLoanApplyScreen> createState() => _BankLoanApplyScreenState();
}

class _BankLoanApplyScreenState extends State<BankLoanApplyScreen> {
  int _step = 0;
  Map<String, dynamic>? _settings;
  final _amount = TextEditingController(text: '1200');
  int _term = 12;
  Map<String, dynamic>? _quote;
  String? _quoteError;
  final _items = <Map<String, dynamic>>[];
  late DateTime _firstDue = DateTime.now().add(const Duration(days: 30));
  final _purpose = TextEditingController();
  bool _busy = false;

  double get _amountValue => double.tryParse(_amount.text.trim()) ?? 0;
  double get _planned => _items.fold(0, (s, i) => s + (i['amount'] as num).toDouble());

  @override
  void initState() {
    super.initState();
    ApiService.bankStatus().then((s) {
      if (!mounted) return;
      final l = s['loans'] as Map<String, dynamic>;
      setState(() {
        _settings = l;
        final min = (l['minTermMonths'] as num?)?.toInt() ?? 6;
        if (_term < min) _term = min;
      });
      _requote();
    });
  }

  Future<void> _requote() async {
    try {
      final q = await ApiService.bankLoanQuote(_amountValue, _term);
      if (mounted) {
        setState(() {
          _quote = q['quote'];
          _quoteError = null;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _quote = null;
          _quoteError = e is ApiException ? e.message : 'Could not price this loan';
        });
      }
    }
  }

  Future<void> _addItem([int? index]) async {
    final existing = index == null ? null : _items[index];
    final item = await _sheet<Map<String, dynamic>>(context, _LoanItemForm(item: existing, remaining: _amountValue - _planned + ((existing?['amount'] as num?) ?? 0)));
    if (item == null) return;
    setState(() => index == null ? _items.add(item) : _items[index] = item);
  }

  Future<void> _submit() async {
    if (!await confirmWithPin(context)) return;
    setState(() => _busy = true);
    try {
      final r = await ApiService.bankApplyLoan({
        'amount': _amountValue,
        'termMonths': _term,
        'firstRepaymentDate': _iso(_firstDue),
        'purpose': _purpose.text.trim(),
        'items': _items,
      });
      if (!mounted) return;
      BybitToast.show(context, 'Loan sent for approval', type: BybitToastType.success);
      Navigator.of(context).pushReplacement(kashRoute(BankLoanDetailScreen(loanId: r['loan']['id'])));
    } catch (e) {
      if (mounted) _err(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _steps() => Row(
    children: [
      for (final (i, label) in const [(0, 'Amount'), (1, 'Spending plan'), (2, 'Repayment')])
        Expanded(
          child: Column(
            children: [
              Container(height: 4, margin: const EdgeInsets.symmetric(horizontal: 3), decoration: BoxDecoration(color: i <= _step ? BybitPalette.accent : BybitPalette.surface2, borderRadius: BorderRadius.circular(4))),
              const SizedBox(height: 6),
              Text(label, style: TextStyle(color: i == _step ? Colors.white : BybitPalette.muted2, fontSize: 12, fontWeight: FontWeight.w700)),
            ],
          ),
        ),
    ],
  );

  Widget _quoteRow(String a, String b, {bool bold = false}) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Row(
      children: [
        Expanded(child: Text(a, style: TextStyle(color: bold ? Colors.white : BybitPalette.muted, fontWeight: bold ? FontWeight.w800 : FontWeight.w600))),
        Text(b, style: TextStyle(color: Colors.white, fontWeight: bold ? FontWeight.w900 : FontWeight.w700, fontSize: bold ? 16 : 14)),
      ],
    ),
  );

  Widget _stepAmount() {
    final s = _settings;
    final minT = (s?['minTermMonths'] as num?)?.toInt() ?? 6;
    final maxT = (s?['maxTermMonths'] as num?)?.toInt() ?? 24;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _Title('How much do you need?'),
        TextField(
          controller: _amount,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          style: const TextStyle(color: Colors.white, fontSize: 30, fontWeight: FontWeight.w900),
          decoration: _field('Loan amount (USD)', prefix: const Icon(Icons.attach_money_rounded, color: BybitPalette.muted)),
          onChanged: (_) => _requote(),
        ),
        if (s != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text('From ${usd(_n(s['minAmount']))} to ${usd(_n(s['maxAmount']))}', style: const TextStyle(color: BybitPalette.muted, fontSize: 12.5)),
          ),
        _Title('Repay over $_term months'),
        SliderTheme(
          data: SliderTheme.of(context).copyWith(activeTrackColor: BybitPalette.accent, thumbColor: Colors.white, inactiveTrackColor: BybitPalette.surface2),
          child: Slider(
            value: _term.toDouble().clamp(minT.toDouble(), maxT.toDouble()),
            min: minT.toDouble(),
            max: maxT.toDouble(),
            divisions: math.max(1, maxT - minT),
            label: '$_term months',
            onChanged: (v) => setState(() => _term = v.round()),
            onChangeEnd: (_) => _requote(),
          ),
        ),
        const SizedBox(height: 8),
        _Panel(
          child:
              _quote == null
                  ? Text(_quoteError ?? 'Working it out…', style: const TextStyle(color: BybitPalette.muted))
                  : Column(
                    children: [
                      _quoteRow('You borrow', usd(_n(_quote!['amount']))),
                      _quoteRow('Fee (${_n(_quote!['feePercent'])}%, charged once)', usd(_n(_quote!['fee']))),
                      const Divider(color: BybitPalette.hairline),
                      _quoteRow('You repay in total', usd(_n(_quote!['total'])), bold: true),
                      _quoteRow('Each month', '${usd(_n(_quote!['monthly']))} × $_term'),
                      _quoteRow('APR', '${_n(_quote!['aprPercent']).toStringAsFixed(2)}%'),
                    ],
                  ),
        ),
        const SizedBox(height: 18),
        TextField(controller: _purpose, style: const TextStyle(color: Colors.white), decoration: _field('What is this loan for? (optional)', hint: 'e.g. School term and bills')),
        const SizedBox(height: 18),
        BybitPrimaryButton(label: 'Next: plan the spending', enabled: _quote != null, onTap: () => setState(() => _step = 1)),
      ],
    );
  }

  Widget _stepItems() {
    final left = _amountValue - _planned;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _Title('Where does the money go?'),
        _Panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(usd(_planned), style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.w900)),
                  Text(' of ${usd(_amountValue)} planned', style: const TextStyle(color: BybitPalette.muted)),
                ],
              ),
              const SizedBox(height: 10),
              _Bar(_amountValue == 0 ? 0 : _planned / _amountValue, color: left.abs() < 0.005 ? _teal : (left < 0 ? BybitPalette.red : _gold)),
              const SizedBox(height: 8),
              Text(
                left.abs() < 0.005 ? 'All planned ✓' : left > 0 ? '${usd(left)} still to plan' : '${usd(-left)} over the loan amount',
                style: TextStyle(color: left.abs() < 0.005 ? _teal : (left < 0 ? BybitPalette.red : _gold), fontWeight: FontWeight.w800),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        for (var i = 0; i < _items.length; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: TouchScale(
              onTap: () => _addItem(i),
              child: _Panel(
                padding: const EdgeInsets.all(14),
                child: Row(
                  children: [
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(color: BybitPalette.surface2, borderRadius: BorderRadius.circular(12)),
                      child: Icon(bankMethodIcon(_items[i]['method']), color: Colors.white, size: 20),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(_items[i]['title'], style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
                          Text(
                            [
                              _niceDate(_items[i]['date']),
                              if ((_items[i]['company'] as String?)?.isNotEmpty == true) _items[i]['company'],
                              bankMethodName(_items[i]['method']),
                            ].join(' · '),
                            style: const TextStyle(color: BybitPalette.muted, fontSize: 12),
                          ),
                        ],
                      ),
                    ),
                    Text(usd(_items[i]['amount'] as num), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900)),
                    IconButton(
                      onPressed: () => setState(() => _items.removeAt(i)),
                      icon: const Icon(Icons.close_rounded, color: BybitPalette.muted, size: 18),
                    ),
                  ],
                ),
              ),
            ),
          ),
        OutlinedButton.icon(
          style: OutlinedButton.styleFrom(
            minimumSize: const Size.fromHeight(52),
            side: const BorderSide(color: BybitPalette.accent),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(100)),
          ),
          onPressed: () => _addItem(),
          icon: const Icon(Icons.add_rounded, color: BybitPalette.accentSoft),
          label: const Text('Add a payment', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
        ),
        const SizedBox(height: 18),
        BybitPrimaryButton(label: 'Next: repayment', enabled: _items.isNotEmpty && left.abs() < 0.005, onTap: () => setState(() => _step = 2)),
      ],
    );
  }

  Widget _stepRepay() {
    final q = _quote!;
    final monthly = _n(q['monthly']);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _Title('When do you start repaying?'),
        TouchScale(
          onTap: () async {
            final now = DateTime.now();
            final d = await _pickDate(context, initial: _firstDue, first: now.add(const Duration(days: 7)), last: now.add(const Duration(days: 62)));
            if (d != null) setState(() => _firstDue = d);
          },
          child: _Panel(
            child: Row(
              children: [
                const Icon(Icons.event_repeat_rounded, color: BybitPalette.accentSoft),
                const SizedBox(width: 12),
                const Expanded(child: Text('First repayment', style: TextStyle(color: BybitPalette.muted))),
                Text(_niceDate(_iso(_firstDue)), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900)),
                const Icon(Icons.chevron_right_rounded, color: BybitPalette.muted),
              ],
            ),
          ),
        ),
        const _Title('Your repayments'),
        _Panel(
          child: Column(
            children: [
              for (var i = 0; i < _term; i++)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 5),
                  child: Row(
                    children: [
                      Container(
                        width: 26,
                        height: 26,
                        alignment: Alignment.center,
                        decoration: const BoxDecoration(color: BybitPalette.surface2, shape: BoxShape.circle),
                        child: Text('${i + 1}', style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w800)),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          _niceDate(_iso(DateTime(_firstDue.year, _firstDue.month + i, math.min(_firstDue.day, DateUtils.getDaysInMonth(_firstDue.year, _firstDue.month + i))))),
                          style: const TextStyle(color: BybitPalette.muted),
                        ),
                      ),
                      Text(usd(i == _term - 1 ? _n(q['total']) - (monthly * 100).floor() / 100 * (_term - 1) : (monthly * 100).floor() / 100), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
                    ],
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Text(
          'You borrow ${usd(_n(q['amount']))} and repay ${usd(_n(q['total']))} (fee ${usd(_n(q['fee']))}, APR ${_n(q['aprPercent']).toStringAsFixed(2)}%). Repayments come from your USD wallet; you can repay early any time at no extra cost.',
          style: const TextStyle(color: BybitPalette.muted, fontSize: 12.5, height: 1.4),
        ),
        const SizedBox(height: 18),
        BybitPrimaryButton(label: _busy ? 'Sending…' : 'Send for approval', enabled: !_busy, onTap: _submit),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: _step == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) setState(() => _step--);
      },
      child: Scaffold(
        backgroundColor: BybitPalette.bg,
        appBar: BybitSubHeader('Plan a loan', onBack: () => _step == 0 ? Navigator.of(context).maybePop() : setState(() => _step--)),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 40),
            children: [
              _steps(),
              switch (_step) {
                0 => _stepAmount(),
                1 => _stepItems(),
                _ => _stepRepay(),
              },
            ],
          ),
        ),
      ),
    );
  }
}

class _LoanItemForm extends StatefulWidget {
  final Map<String, dynamic>? item;
  final double remaining;
  const _LoanItemForm({this.item, required this.remaining});

  @override
  State<_LoanItemForm> createState() => _LoanItemFormState();
}

class _LoanItemFormState extends State<_LoanItemForm> {
  late final _title = TextEditingController(text: widget.item?['title']);
  late final _amount = TextEditingController(
    text: widget.item != null ? '${widget.item!['amount']}' : (widget.remaining > 0 ? widget.remaining.toStringAsFixed(2) : ''),
  );
  late final _company = TextEditingController(text: widget.item?['company']);
  late final _place = TextEditingController(text: widget.item?['place']);
  late final _payee = TextEditingController(text: widget.item?['payee']);
  late String _method = widget.item?['method'] ?? 'MPESA';
  late DateTime _date = widget.item == null ? DateTime.now().add(const Duration(days: 3)) : DateTime.parse(widget.item!['date']);
  String? _error;

  String get _payeeLabel => switch (_method) {
    'MPESA' => 'M-Pesa number to pay',
    'EVC' => 'EVC Plus number to pay',
    'CRYPTO' => 'Wallet address and network',
    'CARD' => 'Name on card and last 4 digits only',
    'CASH' => 'Who collects the cash, and where',
    _ => 'Fareenn Wallet ID (leave empty for your own wallet)',
  };

  void _done() {
    final amount = double.tryParse(_amount.text.trim()) ?? 0;
    if (_title.text.trim().isEmpty) return setState(() => _error = 'What is this payment for?');
    if (amount <= 0) return setState(() => _error = 'Enter an amount');
    if (['MPESA', 'EVC', 'CRYPTO'].contains(_method) && _payee.text.trim().isEmpty) {
      return setState(() => _error = 'Add the $_payeeLabel');
    }
    if (_method == 'CARD' && RegExp(r'\d[\d\s-]{11,}\d').hasMatch(_payee.text)) {
      return setState(() => _error = 'Never type a full card number. Name and last 4 digits only.');
    }
    Navigator.of(context).pop({
      'title': _title.text.trim(),
      'amount': amount,
      'method': _method,
      'company': _company.text.trim(),
      'place': _place.text.trim(),
      'payee': _payee.text.trim(),
      'date': _iso(_date),
    });
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      _sheetHandle(widget.item == null ? 'Add a payment' : 'Edit payment'),
      TextField(controller: _title, style: const TextStyle(color: Colors.white), decoration: _field('What for', hint: 'e.g. School fees')),
      const SizedBox(height: 10),
      TextField(
        controller: _amount,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        style: const TextStyle(color: Colors.white),
        decoration: _field('Amount (USD)', prefix: const Icon(Icons.attach_money_rounded, color: BybitPalette.muted)),
      ),
      const SizedBox(height: 10),
      TextField(controller: _company, style: const TextStyle(color: Colors.white), decoration: _field('Company / who gets paid', hint: 'e.g. Hillside Academy, KPLC')),
      const SizedBox(height: 10),
      TextField(controller: _place, style: const TextStyle(color: Colors.white), decoration: _field('Where', hint: 'e.g. Mogadishu, Nairobi')),
      const SizedBox(height: 14),
      const Text('How should it be paid?', style: TextStyle(color: BybitPalette.muted)),
      const SizedBox(height: 8),
      _choiceRow<String>([for (final m in bankMethods) (m.$1, m.$2, m.$3)], _method, (v) => setState(() => _method = v)),
      const SizedBox(height: 10),
      TextField(controller: _payee, style: const TextStyle(color: Colors.white), decoration: _field(_payeeLabel)),
      ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.event_rounded, color: BybitPalette.muted),
        title: const Text('Pay on', style: TextStyle(color: BybitPalette.muted)),
        trailing: Text(_niceDate(_iso(_date)), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
        onTap: () async {
          final now = DateTime.now();
          final d = await _pickDate(context, initial: _date, first: now, last: now.add(const Duration(days: 365)));
          if (d != null) setState(() => _date = d);
        },
      ),
      if (_error != null)
        Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(_error!, style: const TextStyle(color: BybitPalette.red))),
      BybitPrimaryButton(label: 'Save payment', onTap: _done),
    ],
  );
}

/// Shows a payment proof image full screen.
Future<void> showProofImage(BuildContext context, String data, {String? reference}) {
  final raw = data.contains(',') ? data.split(',').last : data;
  return showDialog<void>(
    context: context,
    builder:
        (ctx) => Dialog(
          backgroundColor: BybitPalette.surface,
          insetPadding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 16, 8, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        reference == null || reference.isEmpty ? 'Payment proof' : 'Payment proof · $reference',
                        style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800),
                      ),
                    ),
                    IconButton(onPressed: () => Navigator.of(ctx).pop(), icon: const Icon(Icons.close_rounded, color: Colors.white)),
                  ],
                ),
              ),
              Flexible(
                child: InteractiveViewer(
                  child: Image.memory(base64Decode(raw.replaceAll(RegExp(r'\s'), '')), fit: BoxFit.contain, errorBuilder: (_, __, ___) => const Padding(padding: EdgeInsets.all(30), child: Text('Could not show the image', style: TextStyle(color: BybitPalette.muted)))),
                ),
              ),
              const SizedBox(height: 12),
            ],
          ),
        ),
  );
}

class BankLoanDetailScreen extends StatefulWidget {
  final String loanId;
  const BankLoanDetailScreen({super.key, required this.loanId});

  @override
  State<BankLoanDetailScreen> createState() => _BankLoanDetailScreenState();
}

class _BankLoanDetailScreenState extends State<BankLoanDetailScreen> {
  Map<String, dynamic>? _l;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await ApiService.bankLoan(widget.loanId);
      if (mounted) setState(() => _l = r['loan']);
    } catch (e) {
      if (mounted) _err(context, e);
    }
  }

  Future<void> _proof(Map<String, dynamic> item) async {
    try {
      final p = await ApiService.bankItemProof(widget.loanId, item['id']);
      if (mounted) await showProofImage(context, p['proofImage'], reference: p['reference']);
    } catch (e) {
      if (mounted) _err(context, e);
    }
  }

  Future<void> _repay() async {
    final l = _l!;
    final next = l['nextInstallment'] as Map<String, dynamic>?;
    final due = next == null ? 0 : _n(next['amount']) - _n(next['paid']);
    final c = TextEditingController(text: due.toStringAsFixed(2));
    final choice = await _sheet<String>(
      context,
      Builder(
        builder:
            (ctx) => Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _sheetHandle('Repay'),
                Text('Outstanding ${usd(_n(l['outstanding']))}', style: const TextStyle(color: BybitPalette.muted)),
                const SizedBox(height: 12),
                TextField(
                  controller: c,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  style: const TextStyle(color: Colors.white, fontSize: 24, fontWeight: FontWeight.w900),
                  decoration: _field('Amount from your USD wallet'),
                ),
                const SizedBox(height: 14),
                BybitPrimaryButton(label: 'Repay this amount', onTap: () => Navigator.of(ctx).pop('amount')),
                const SizedBox(height: 8),
                Center(
                  child: TextButton(
                    onPressed: () => Navigator.of(ctx).pop('all'),
                    child: Text('Clear the whole loan (${usd(_n(l['outstanding']))})', style: const TextStyle(color: BybitPalette.accentSoft, fontWeight: FontWeight.w800)),
                  ),
                ),
              ],
            ),
      ),
    );
    if (choice == null || !mounted) return;
    if (!await confirmWithPin(context)) return;
    setState(() => _busy = true);
    try {
      final r = await ApiService.bankRepay(widget.loanId, choice == 'all' ? null : double.tryParse(c.text.trim()));
      if (!mounted) return;
      BybitToast.show(
        context,
        r['status'] == 'REPAID' ? 'Loan fully repaid 🎉' : '${usd(_n(r['paid']))} repaid',
        type: BybitToastType.success,
      );
      setState(() => _l = r['loan']);
    } catch (e) {
      if (mounted) _err(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = _l;
    return Scaffold(
      backgroundColor: BybitPalette.bg,
      appBar: const BybitSubHeader('Loan'),
      body: SafeArea(
        child:
            l == null
                ? const Center(child: CircularProgressIndicator(color: BybitPalette.accent))
                : RefreshIndicator(
                  onRefresh: _load,
                  color: BybitPalette.accent,
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(20, 4, 20, 40),
                    children: [
                      _Panel(
                        padding: const EdgeInsets.all(20),
                        gradient: const LinearGradient(colors: [Color(0xFF5A0000), Color(0xFF1C1C1E)], begin: Alignment.topLeft, end: Alignment.bottomRight),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Text(usd(_n(l['amount'])), style: const TextStyle(color: Colors.white, fontSize: 30, fontWeight: FontWeight.w900)),
                                const Spacer(),
                                _Chip(loanStatusLabel(l['status']), loanStatusColor(l['status'])),
                              ],
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'Repay ${usd(_n(l['total']))} over ${l['termMonths']} months · fee ${usd(_n(l['fee']))} · APR ${_n(l['aprPercent']).toStringAsFixed(2)}%',
                              style: const TextStyle(color: Color(0xFFE0E0E0), fontSize: 13),
                            ),
                            const SizedBox(height: 16),
                            _Bar(_n(l['total']) == 0 ? 0 : (_n(l['repaid']) / _n(l['total'])).toDouble(), color: _teal, height: 10),
                            const SizedBox(height: 8),
                            Text('${usd(_n(l['repaid']))} repaid · ${usd(_n(l['outstanding']))} left', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
                            if (l['adminNote'] != null && (l['adminNote'] as String).isNotEmpty) ...[
                              const SizedBox(height: 10),
                              Text('Note from Fareenn: ${l['adminNote']}', style: const TextStyle(color: _gold, fontSize: 13)),
                            ],
                            if (l['status'] == 'ACTIVE') ...[
                              const SizedBox(height: 16),
                              BybitPrimaryButton(label: _busy ? 'Repaying…' : 'Repay', enabled: !_busy, onTap: _repay),
                            ],
                            if (l['status'] == 'PENDING') ...[
                              const SizedBox(height: 12),
                              Center(
                                child: TextButton(
                                  onPressed: () async {
                                    try {
                                      final r = await ApiService.bankCancelLoan(widget.loanId);
                                      if (mounted) setState(() => _l = r['loan']);
                                    } catch (e) {
                                      if (context.mounted) _err(context, e);
                                    }
                                  },
                                  child: const Text('Cancel this request', style: TextStyle(color: Colors.white70)),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      const _Title('Spending plan'),
                      for (final it in (l['items'] as List).cast<Map<String, dynamic>>())
                        Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: _Panel(
                            padding: const EdgeInsets.all(14),
                            child: Row(
                              children: [
                                Container(
                                  width: 40,
                                  height: 40,
                                  decoration: BoxDecoration(color: (it['status'] == 'PAID' ? _teal : BybitPalette.surface2).withValues(alpha: it['status'] == 'PAID' ? 0.18 : 1), borderRadius: BorderRadius.circular(12)),
                                  child: Icon(it['status'] == 'PAID' ? Icons.check_rounded : bankMethodIcon(it['method']), color: it['status'] == 'PAID' ? _teal : Colors.white, size: 20),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(it['title'], style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
                                      Text(
                                        [
                                          _niceDate(it['date']),
                                          if (it['company'] != null) it['company'],
                                          it['methodName'],
                                        ].join(' · '),
                                        style: const TextStyle(color: BybitPalette.muted, fontSize: 12),
                                      ),
                                      if (it['hasProof'] == true)
                                        GestureDetector(
                                          onTap: () => _proof(it),
                                          child: const Padding(
                                            padding: EdgeInsets.only(top: 6),
                                            child: Text('View payment proof', style: TextStyle(color: BybitPalette.accentSoft, fontWeight: FontWeight.w800, fontSize: 12.5)),
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                                Column(
                                  crossAxisAlignment: CrossAxisAlignment.end,
                                  children: [
                                    Text(usd(_n(it['amount'])), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900)),
                                    const SizedBox(height: 4),
                                    _Chip(it['status'] == 'PAID' ? 'Paid' : 'Planned', it['status'] == 'PAID' ? _teal : BybitPalette.muted),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                      const _Title('Repayments'),
                      _Panel(
                        child: Column(
                          children: [
                            for (final i in (l['installments'] as List).cast<Map<String, dynamic>>())
                              Padding(
                                padding: const EdgeInsets.symmetric(vertical: 6),
                                child: Row(
                                  children: [
                                    Icon(
                                      i['status'] == 'PAID' ? Icons.check_circle_rounded : i['status'] == 'LATE' ? Icons.error_rounded : Icons.radio_button_unchecked_rounded,
                                      color: loanStatusColor(i['status']),
                                      size: 20,
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(child: Text(_niceDate(i['dueDate']), style: const TextStyle(color: Colors.white))),
                                    if (_n(i['paid']) > 0 && i['status'] != 'PAID')
                                      Text('${usd(_n(i['paid']))} of ', style: const TextStyle(color: BybitPalette.muted)),
                                    Text(usd(_n(i['amount'])), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
                                  ],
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
}
