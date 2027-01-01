import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../models/kash_account.dart';
import '../services/api_service.dart';
import '../state/kash_app_state.dart';
import '../widgets/bybit_wallet_ui.dart';
import '../widgets/pin_verification_sheet.dart';
import '../widgets/polish.dart';
import '../widgets/touch_scale.dart';

/// Real USDT / USDC in and out, through Fareenn's Binance account.
/// Deposit: choose a network and amount, then send EXACTLY the amount shown
/// (its cents identify you) to the address shown. Withdraw: send coins to an
/// outside wallet; Fareenn checks and sends it, minus the network fee.

String _money(num v) => v.toStringAsFixed(2);

Future<Map<String, dynamic>?> _loadChain(BuildContext context) async {
  try {
    return await ApiService.stablecoinChain();
  } on ApiException catch (e) {
    if (context.mounted) {
      BybitToast.show(context, e.message, type: BybitToastType.error);
    }
    return null;
  }
}

class _NetworkPicker extends StatelessWidget {
  final List<dynamic> networks;
  final String? selected;
  final ValueChanged<String> onPick;
  final bool showFee;

  const _NetworkPicker({
    required this.networks,
    required this.selected,
    required this.onPick,
    this.showFee = false,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        for (final n in networks.cast<Map<String, dynamic>>())
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: TouchScale(
              onTap: () => onPick(n['network'] as String),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 14,
                ),
                decoration: BoxDecoration(
                  color: BybitPalette.surface,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color:
                        selected == n['network']
                            ? BybitPalette.accent
                            : const Color(0xFF2C2C2E),
                  ),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            n['name'] as String? ?? n['network'] as String,
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          if (showFee && n['withdrawFee'] != null)
                            Text(
                              'Network fee ${n['withdrawFee']} · minimum ${n['withdrawMin']}',
                              style: const TextStyle(
                                color: BybitPalette.muted,
                                fontSize: 12,
                              ),
                            ),
                        ],
                      ),
                    ),
                    Icon(
                      selected == n['network']
                          ? Icons.radio_button_checked_rounded
                          : Icons.radio_button_off_rounded,
                      color:
                          selected == n['network']
                              ? BybitPalette.accent
                              : BybitPalette.muted,
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}

Widget _label(String text) => Padding(
  padding: const EdgeInsets.only(bottom: 10, top: 18),
  child: Text(
    text,
    style: const TextStyle(
      color: Colors.white,
      fontSize: 16,
      fontWeight: FontWeight.w800,
    ),
  ),
);

Widget _amountField(TextEditingController c, String hint) => TextField(
  controller: c,
  keyboardType: const TextInputType.numberWithOptions(decimal: true),
  style: const TextStyle(color: Colors.white, fontSize: 16),
  decoration: InputDecoration(
    filled: true,
    fillColor: BybitPalette.surface2,
    hintText: hint,
    hintStyle: const TextStyle(color: BybitPalette.muted),
    border: OutlineInputBorder(
      borderRadius: BorderRadius.circular(14),
      borderSide: BorderSide.none,
    ),
  ),
);

Widget _statusChip(String status) {
  final (label, color) = switch (status) {
    'CREDITED' || 'SENT' => ('Completed', const Color(0xFF30D158)),
    'OPEN' => ('Waiting for coins', BybitPalette.muted),
    'PENDING_APPROVAL' => ('Being checked', const Color(0xFFFFD60A)),
    'SENDING' => ('Sending', const Color(0xFFFFD60A)),
    'FAILED' || 'REJECTED' => ('Returned', const Color(0xFFFF453A)),
    'EXPIRED' => ('Expired', BybitPalette.muted),
    _ => (status, BybitPalette.muted),
  };
  return Text(
    label,
    style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w700),
  );
}

// ── Deposit ────────────────────────────────────────────────────────────

class StablecoinDepositScreen extends StatefulWidget {
  final String asset;
  const StablecoinDepositScreen({super.key, required this.asset});

  @override
  State<StablecoinDepositScreen> createState() =>
      _StablecoinDepositScreenState();
}

class _StablecoinDepositScreenState extends State<StablecoinDepositScreen> {
  final _amount = TextEditingController();
  Map<String, dynamic>? _chain;
  String? _network;
  Map<String, dynamic>? _deposit;
  List<dynamic> _history = const [];
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _amount.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final chain = await _loadChain(context);
    List<dynamic> history = const [];
    try {
      history = await ApiService.stablecoinDeposits();
    } on ApiException catch (_) {}
    if (!mounted) return;
    setState(() {
      _chain = chain;
      _history = history;
      final nets = (chain?['assets']?[widget.asset] as List?) ?? const [];
      _network ??= nets.isEmpty ? null : nets.first['network'] as String;
    });
  }

  Future<void> _start() async {
    final amount = double.tryParse(_amount.text.trim()) ?? 0;
    if (amount <= 0 || _network == null) {
      BybitToast.show(
        context,
        'Enter how much ${widget.asset} you will send',
        type: BybitToastType.error,
      );
      return;
    }
    setState(() => _busy = true);
    try {
      final d = await ApiService.stablecoinDeposit(
        asset: widget.asset,
        network: _network!,
        amount: amount,
      );
      if (mounted) setState(() => _deposit = d);
    } on ApiException catch (e) {
      if (mounted) {
        BybitToast.show(context, e.message, type: BybitToastType.error);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _check() async {
    setState(() => _busy = true);
    await _load();
    if (!mounted) return;
    await context.read<KashAppState>().syncFromBackend();
    if (!mounted) return;
    setState(() => _busy = false);
    final mine = _history.cast<Map<String, dynamic>>().where(
      (d) => d['id'] == _deposit?['id'],
    );
    if (mine.isNotEmpty && mine.first['status'] == 'CREDITED') {
      BybitToast.show(
        context,
        '${_money(mine.first['amount'] as num)} ${widget.asset} added to your balance',
        type: BybitToastType.success,
      );
      setState(() => _deposit = null);
    } else {
      BybitToast.show(
        context,
        'Not arrived yet. Blockchains can take a few minutes; we keep checking.',
      );
    }
  }

  void _copy(String text, String what) {
    Clipboard.setData(ClipboardData(text: text));
    BybitToast.show(context, '$what copied', type: BybitToastType.success);
  }

  @override
  Widget build(BuildContext context) {
    final nets = (_chain?['assets']?[widget.asset] as List?) ?? const [];
    return Scaffold(
      backgroundColor: BybitPalette.bg,
      appBar: BybitSubHeader('Deposit ${widget.asset}'),
      body: SafeArea(
        child:
            _chain == null
                ? const Center(
                  child: CircularProgressIndicator(color: BybitPalette.accent),
                )
                : ListView(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
                  children: [
                    if (_chain!['canDeposit'] != true)
                      const Text(
                        'Deposits are only open to testers for now.',
                        style: TextStyle(color: BybitPalette.muted),
                      )
                    else if (_deposit == null) ...[
                      _label('Network'),
                      _NetworkPicker(
                        networks: nets,
                        selected: _network,
                        onPick: (n) => setState(() => _network = n),
                      ),
                      _label('How much will you send?'),
                      _amountField(_amount, 'Amount in ${widget.asset}'),
                      const SizedBox(height: 20),
                      BybitPrimaryButton(
                        label: _busy ? 'Please wait…' : 'Show deposit details',
                        enabled: !_busy,
                        onTap: _start,
                      ),
                    ] else
                      _details(),
                    if (_history.isNotEmpty) ...[
                      _label('Your deposits'),
                      for (final d in _history.cast<Map<String, dynamic>>())
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            '${_money(d['amount'] as num)} ${d['asset']}',
                            style: const TextStyle(color: Colors.white),
                          ),
                          subtitle: Text(
                            d['networkName'] as String? ?? '',
                            style: const TextStyle(color: BybitPalette.muted),
                          ),
                          trailing: _statusChip(d['status'] as String),
                        ),
                    ],
                  ],
                ),
      ),
    );
  }

  Widget _details() {
    final d = _deposit!;
    final amount = _money(d['amount'] as num);
    final address = d['address'] as String;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: const Color(0xFF3A2A00),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Text(
            'Send EXACTLY $amount ${d['asset']} on ${d['networkName']}. '
            'The exact amount tells us it is yours. Another amount or network '
            'can be lost or delayed. Valid for 24 hours.',
            style: const TextStyle(color: Color(0xFFFFD60A), height: 1.4),
          ),
        ),
        const SizedBox(height: 18),
        Center(
          child: Container(
            padding: const EdgeInsets.all(12),
            color: Colors.white,
            child: QrImageView(data: address, size: 180),
          ),
        ),
        _label('Amount'),
        _copyRow('$amount ${d['asset']}', () => _copy(amount, 'Amount')),
        _label('Address (${d['networkName']})'),
        _copyRow(address, () => _copy(address, 'Address')),
        const SizedBox(height: 20),
        BybitPrimaryButton(
          label: _busy ? 'Checking…' : "I've sent it",
          enabled: !_busy,
          onTap: _check,
        ),
      ],
    );
  }

  Widget _copyRow(String text, VoidCallback onCopy) => TouchScale(
    onTap: onCopy,
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: BybitPalette.surface,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          Expanded(
            child: SelectableText(
              text,
              style: const TextStyle(color: Colors.white, fontSize: 14),
            ),
          ),
          const Icon(Icons.copy_rounded, color: BybitPalette.muted, size: 18),
        ],
      ),
    ),
  );
}

// ── Withdraw ───────────────────────────────────────────────────────────

class StablecoinWithdrawScreen extends StatefulWidget {
  final String asset;
  const StablecoinWithdrawScreen({super.key, required this.asset});

  @override
  State<StablecoinWithdrawScreen> createState() =>
      _StablecoinWithdrawScreenState();
}

class _StablecoinWithdrawScreenState extends State<StablecoinWithdrawScreen> {
  final _address = TextEditingController();
  final _amount = TextEditingController();
  Map<String, dynamic>? _chain;
  String? _network;
  List<dynamic> _history = const [];
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _amount.addListener(() => setState(() {}));
    _load();
  }

  @override
  void dispose() {
    _address.dispose();
    _amount.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final chain = await _loadChain(context);
    List<dynamic> history = const [];
    try {
      history = await ApiService.stablecoinWithdrawals();
    } on ApiException catch (_) {}
    if (!mounted) return;
    setState(() {
      _chain = chain;
      _history = history;
      final nets = (chain?['assets']?[widget.asset] as List?) ?? const [];
      _network ??= nets.isEmpty ? null : nets.first['network'] as String;
    });
  }

  Map<String, dynamic>? get _net {
    final nets = (_chain?['assets']?[widget.asset] as List?) ?? const [];
    for (final n in nets.cast<Map<String, dynamic>>()) {
      if (n['network'] == _network) return n;
    }
    return null;
  }

  Future<void> _submit() async {
    final amount = double.tryParse(_amount.text.trim()) ?? 0;
    final address = _address.text.trim();
    if (address.isEmpty || amount <= 0 || _network == null) {
      BybitToast.show(
        context,
        'Enter the address and amount',
        type: BybitToastType.error,
      );
      return;
    }
    if (!await confirmWithPin(context)) return;
    if (!mounted) return;
    setState(() => _busy = true);
    try {
      await ApiService.stablecoinWithdraw(
        asset: widget.asset,
        network: _network!,
        address: address,
        amount: amount,
      );
      if (!mounted) return;
      await context.read<KashAppState>().syncFromBackend();
      if (!mounted) return;
      _address.clear();
      _amount.clear();
      BybitToast.show(
        context,
        _chain?['withdrawalsNeedApproval'] == true
            ? "Withdrawal requested. We'll check it and send it shortly."
            : 'Withdrawal on its way',
        type: BybitToastType.success,
      );
      await _load();
    } on ApiException catch (e) {
      if (mounted) {
        BybitToast.show(context, e.message, type: BybitToastType.error);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final appState = context.watch<KashAppState>();
    final balance =
        appState
            .accountByType(
              widget.asset == 'USDT'
                  ? KashAccountType.walletUsdt
                  : KashAccountType.walletUsdc,
            )
            .nativeAmount;
    final nets = (_chain?['assets']?[widget.asset] as List?) ?? const [];
    final amount = double.tryParse(_amount.text.trim()) ?? 0;
    final fee = (_net?['withdrawFee'] as num?)?.toDouble() ?? 0;
    return Scaffold(
      backgroundColor: BybitPalette.bg,
      appBar: BybitSubHeader('Withdraw ${widget.asset}'),
      body: SafeArea(
        child:
            _chain == null
                ? const Center(
                  child: CircularProgressIndicator(color: BybitPalette.accent),
                )
                : ListView(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
                  children: [
                    Text(
                      'Available: ${_money(balance)} ${widget.asset}',
                      style: const TextStyle(color: BybitPalette.muted),
                    ),
                    _label('Network'),
                    _NetworkPicker(
                      networks: nets,
                      selected: _network,
                      showFee: true,
                      onPick: (n) => setState(() => _network = n),
                    ),
                    _label('Wallet address'),
                    TextField(
                      controller: _address,
                      style: const TextStyle(color: Colors.white),
                      autocorrect: false,
                      decoration: InputDecoration(
                        filled: true,
                        fillColor: BybitPalette.surface2,
                        hintText: 'Paste the ${_net?['name'] ?? ''} address',
                        hintStyle: const TextStyle(color: BybitPalette.muted),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: BorderSide.none,
                        ),
                        suffixIcon: IconButton(
                          icon: const Icon(
                            Icons.content_paste_rounded,
                            color: BybitPalette.muted,
                          ),
                          onPressed: () async {
                            final data = await Clipboard.getData('text/plain');
                            if (data?.text != null) {
                              _address.text = data!.text!.trim();
                            }
                          },
                        ),
                      ),
                    ),
                    _label('Amount'),
                    _amountField(_amount, 'Amount in ${widget.asset}'),
                    const SizedBox(height: 10),
                    if (amount > 0)
                      Text(
                        amount > balance
                            ? 'Not enough ${widget.asset}'
                            : 'They receive ${_money((amount - fee).clamp(0, amount))} ${widget.asset} '
                                '(network fee ${_money(fee)})',
                        style: TextStyle(
                          color:
                              amount > balance
                                  ? const Color(0xFFFF453A)
                                  : Colors.white,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    const SizedBox(height: 8),
                    const Text(
                      'Check the address and network carefully. Coins sent to '
                      'a wrong address or network cannot be recovered.',
                      style: TextStyle(color: BybitPalette.muted, fontSize: 12),
                    ),
                    const SizedBox(height: 20),
                    BybitPrimaryButton(
                      label: _busy ? 'Sending…' : 'Withdraw',
                      enabled: !_busy && amount > 0 && amount <= balance,
                      onTap: _submit,
                    ),
                    if (_history.isNotEmpty) ...[
                      _label('Your withdrawals'),
                      for (final w in _history.cast<Map<String, dynamic>>())
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            '${_money(w['amount'] as num)} ${w['asset']}',
                            style: const TextStyle(color: Colors.white),
                          ),
                          subtitle: Text(
                            '${w['networkName']} · ${(w['address'] as String).length > 14 ? '${(w['address'] as String).substring(0, 6)}…${(w['address'] as String).substring((w['address'] as String).length - 6)}' : w['address']}',
                            style: const TextStyle(color: BybitPalette.muted),
                          ),
                          trailing: _statusChip(w['status'] as String),
                        ),
                    ],
                  ],
                ),
      ),
    );
  }
}
