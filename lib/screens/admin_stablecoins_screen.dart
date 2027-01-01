import 'package:material_ui/material_ui.dart';

import '../services/api_service.dart';
import '../widgets/bybit_wallet_ui.dart';
import '../widgets/polish.dart';

/// Admin: USDT / USDC. On/off switch, fee, limits, tester list, what the
/// Binance account holds against what customers own, withdrawals waiting
/// for approval, deposits that matched nobody, and each customer's balance.
class AdminStablecoinsScreen extends StatefulWidget {
  const AdminStablecoinsScreen({super.key});

  @override
  State<AdminStablecoinsScreen> createState() => _AdminStablecoinsScreenState();
}

class _AdminStablecoinsScreenState extends State<AdminStablecoinsScreen> {
  Map<String, dynamic>? _report;
  Map<String, dynamic>? _queue;
  List<dynamic> _holders = const [];
  bool _loading = true;
  bool _saving = false;

  // Settings being edited.
  bool _enabled = false;
  bool _testersOnly = true;
  bool _needApproval = true;
  final _spread = TextEditingController();
  final _limit = TextEditingController();
  final _testers = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _spread.dispose();
    _limit.dispose();
    _testers.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final results = await Future.wait([
        ApiService.adminStablecoins(),
        ApiService.adminStablecoinQueue(),
        ApiService.adminStablecoinHolders(),
      ]);
      if (!mounted) return;
      final s = results[0]['settings'] as Map<String, dynamic>;
      setState(() {
        _report = results[0];
        _queue = results[1];
        _holders = (results[2]['holders'] as List?) ?? const [];
        _enabled = s['enabled'] == true;
        _testersOnly = s['testersOnly'] != false;
        _needApproval = s['withdrawalsNeedApproval'] != false;
        _spread.text = '${s['spreadPercent']}';
        _limit.text = '${s['dailyLimitUsd']}';
        _testers.text = ((s['testerWallets'] as List?) ?? const []).join(', ');
      });
    } on ApiException catch (e) {
      if (mounted) BybitToast.show(context, e.message, type: BybitToastType.error);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      await ApiService.adminStablecoinSettings({
        'enabled': _enabled,
        'spreadPercent': double.tryParse(_spread.text.trim()) ?? 1,
        'dailyLimitUsd': double.tryParse(_limit.text.trim()) ?? 1000,
        'testersOnly': _testersOnly,
        'testerWallets': _testers.text
            .split(RegExp(r'[,\s]+'))
            .map((w) => w.trim())
            .where((w) => w.isNotEmpty)
            .toList(),
        'withdrawalsNeedApproval': _needApproval,
      });
      if (!mounted) return;
      BybitToast.show(context, 'Saved', type: BybitToastType.success);
      await _load();
    } on ApiException catch (e) {
      if (mounted) BybitToast.show(context, e.message, type: BybitToastType.error);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _run(Future<void> Function() action, String done) async {
    try {
      await action();
      if (!mounted) return;
      BybitToast.show(context, done, type: BybitToastType.success);
      await _load();
    } on ApiException catch (e) {
      if (mounted) BybitToast.show(context, e.message, type: BybitToastType.error);
    }
  }

  Future<String?> _ask(String title, String hint) {
    final c = TextEditingController();
    return showDialog<String>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            backgroundColor: BybitPalette.surface,
            title: Text(title, style: const TextStyle(color: Colors.white)),
            content: TextField(
              controller: c,
              autofocus: true,
              style: const TextStyle(color: Colors.white),
              decoration: InputDecoration(
                hintText: hint,
                hintStyle: const TextStyle(color: BybitPalette.muted),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text('Cancel'),
              ),
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(c.text.trim()),
                child: const Text('OK'),
              ),
            ],
          ),
    );
  }

  Widget _h(String t) => Padding(
    padding: const EdgeInsets.only(top: 22, bottom: 10),
    child: Text(
      t,
      style: const TextStyle(
        color: Colors.white,
        fontSize: 17,
        fontWeight: FontWeight.w900,
      ),
    ),
  );

  Widget _card(List<Widget> children) => Container(
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: BybitPalette.surface,
      borderRadius: BorderRadius.circular(16),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: children,
    ),
  );

  Widget _field(String label, TextEditingController c, {bool number = true}) =>
      Padding(
        padding: const EdgeInsets.only(top: 8),
        child: TextField(
          controller: c,
          keyboardType:
              number
                  ? const TextInputType.numberWithOptions(decimal: true)
                  : TextInputType.text,
          style: const TextStyle(color: Colors.white),
          decoration: InputDecoration(
            labelText: label,
            labelStyle: const TextStyle(color: BybitPalette.muted),
          ),
        ),
      );

  Widget _switch(String label, bool v, ValueChanged<bool> on) => SwitchListTile(
    contentPadding: EdgeInsets.zero,
    title: Text(label, style: const TextStyle(color: Colors.white)),
    value: v,
    activeThumbColor: BybitPalette.accent,
    onChanged: (x) => setState(() => on(x)),
  );

  Widget _line(String a, String b, {Color? color}) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 3),
    child: Row(
      children: [
        Expanded(
          child: Text(a, style: const TextStyle(color: BybitPalette.muted)),
        ),
        Text(
          b,
          style: TextStyle(
            color: color ?? Colors.white,
            fontWeight: FontWeight.w700,
          ),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final reserve = _report?['reserve'] as Map<String, dynamic>?;
    final mustHold = _report?['mustHold'] as Map<String, dynamic>? ?? {};
    final held = reserve?['held'] as Map<String, dynamic>?;
    final covered = reserve?['covered'] as Map<String, dynamic>?;
    final withdrawals =
        ((_queue?['withdrawals'] as List?) ?? const [])
            .cast<Map<String, dynamic>>();
    final pending =
        withdrawals
            .where((w) => w['status'] == 'PENDING_APPROVAL' || w['status'] == 'SENDING')
            .toList();
    final unmatched =
        ((_queue?['deposits'] as List?) ?? const [])
            .cast<Map<String, dynamic>>()
            .where((d) => d['status'] == 'UNMATCHED')
            .toList();

    return Scaffold(
      backgroundColor: BybitPalette.bg,
      appBar: const BybitSubHeader('USDT & USDC'),
      body: SafeArea(
        child:
            _loading && _report == null
                ? const Center(
                  child: CircularProgressIndicator(color: BybitPalette.accent),
                )
                : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
                    children: [
                      _h('Binance reserve'),
                      _card([
                        if (reserve?['ok'] != true)
                          Text(
                            'Binance not connected: ${reserve?['error'] ?? 'unknown'}. '
                            'Add STABLECOIN_RESERVE_API_KEY and STABLECOIN_RESERVE_SECRET in Railway.',
                            style: const TextStyle(color: Color(0xFFFF453A)),
                          ),
                        for (final a in const ['USDT', 'USDC']) ...[
                          _line(
                            '$a on Binance',
                            held == null ? '—' : (held[a] as num).toStringAsFixed(2),
                          ),
                          _line(
                            '$a owed to customers',
                            (mustHold[a] as num? ?? 0).toStringAsFixed(2),
                            color:
                                covered == null || covered[a] == true
                                    ? null
                                    : const Color(0xFFFF453A),
                          ),
                        ],
                      ]),
                      _h('Settings'),
                      _card([
                        _switch('USDT & USDC switched on', _enabled, (v) => _enabled = v),
                        _switch('Testers only', _testersOnly, (v) => _testersOnly = v),
                        _field('Tester Wallet IDs (comma separated)', _testers, number: false),
                        _field('Conversion fee %', _spread),
                        _field('Daily limit per customer (USD)', _limit),
                        _switch(
                          'Withdrawals need my approval',
                          _needApproval,
                          (v) => _needApproval = v,
                        ),
                        const SizedBox(height: 10),
                        BybitPrimaryButton(
                          label: _saving ? 'Saving…' : 'Save',
                          enabled: !_saving,
                          onTap: _save,
                        ),
                      ]),
                      _h('Withdrawals to approve (${pending.length})'),
                      if (pending.isEmpty)
                        const Text(
                          'Nothing waiting.',
                          style: TextStyle(color: BybitPalette.muted),
                        ),
                      for (final w in pending)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: _card([
                            Text(
                              '${(w['amount'] as num).toStringAsFixed(2)} ${w['asset']} · ${w['customer']} (${w['walletId']})',
                              style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            const SizedBox(height: 4),
                            SelectableText(
                              '${w['networkName']}\n${w['address']}',
                              style: const TextStyle(color: BybitPalette.muted, fontSize: 12),
                            ),
                            if (w['status'] == 'SENDING')
                              const Padding(
                                padding: EdgeInsets.only(top: 6),
                                child: Text(
                                  'Sending on Binance…',
                                  style: TextStyle(color: Color(0xFFFFD60A)),
                                ),
                              )
                            else
                              Row(
                                children: [
                                  TextButton(
                                    onPressed: () => _run(
                                      () => ApiService.adminApproveStablecoinWithdrawal(w['id'] as String),
                                      'Sent to Binance',
                                    ),
                                    child: const Text('Approve & send'),
                                  ),
                                  TextButton(
                                    onPressed: () async {
                                      final reason = await _ask('Reject withdrawal', 'Reason');
                                      if (reason == null) return;
                                      await _run(
                                        () => ApiService.adminRejectStablecoinWithdrawal(w['id'] as String, reason),
                                        'Rejected, coins returned',
                                      );
                                    },
                                    child: const Text(
                                      'Reject',
                                      style: TextStyle(color: Color(0xFFFF453A)),
                                    ),
                                  ),
                                ],
                              ),
                          ]),
                        ),
                      _h('Deposits that matched nobody (${unmatched.length})'),
                      if (unmatched.isEmpty)
                        const Text(
                          'None.',
                          style: TextStyle(color: BybitPalette.muted),
                        ),
                      for (final d in unmatched)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: _card([
                            Text(
                              '${(d['amount'] as num).toStringAsFixed(2)} ${d['asset']} on ${d['network']}',
                              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800),
                            ),
                            SelectableText(
                              'tx ${d['txId'] ?? '—'}',
                              style: const TextStyle(color: BybitPalette.muted, fontSize: 12),
                            ),
                            TextButton(
                              onPressed: () async {
                                final w = await _ask('Credit to customer', 'Wallet ID, e.g. 0007');
                                if (w == null || w.isEmpty) return;
                                await _run(
                                  () => ApiService.adminCreditStablecoinDeposit(d['id'] as String, w),
                                  'Credited',
                                );
                              },
                              child: const Text('Credit to a Wallet ID'),
                            ),
                          ]),
                        ),
                      _h("Customers' balances (${_holders.length})"),
                      _card([
                        if (_holders.isEmpty)
                          const Text('No one holds USDT or USDC yet.', style: TextStyle(color: BybitPalette.muted)),
                        for (final h in _holders.cast<Map<String, dynamic>>())
                          _line(
                            '${h['name']} · ${h['walletId']}',
                            'USDT ${(h['USDT'] as num).toStringAsFixed(2)} · USDC ${(h['USDC'] as num).toStringAsFixed(2)}',
                          ),
                      ]),
                    ],
                  ),
                ),
      ),
    );
  }
}
