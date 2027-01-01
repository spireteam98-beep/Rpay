import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../models/kash_account.dart';
import '../services/api_service.dart';
import '../state/kash_app_state.dart';
import '../widgets/agent_code_prompt.dart';
import '../widgets/bybit_wallet_ui.dart';
import '../widgets/kash_widgets.dart';
import '../widgets/pin_verification_sheet.dart';
import '../widgets/polish.dart';
import '../widgets/touch_scale.dart';
import 'pay_merchant_screen.dart';

/// Pay one known Fareenn person (from their QR code or pay link): who it
/// is, the amount, Send. Nothing else to fill in.
class QuickSendScreen extends StatefulWidget {
  final String recipient; // Wallet ID, email or phone
  const QuickSendScreen({super.key, required this.recipient});

  @override
  State<QuickSendScreen> createState() => _QuickSendScreenState();
}

class _QuickSendScreenState extends State<QuickSendScreen> {
  final _amount = TextEditingController();
  String _currency = 'USD';
  Map<String, dynamic>? _who;
  String? _error;
  bool _loading = true;
  bool _sending = false;

  @override
  void initState() {
    super.initState();
    _amount.addListener(() => setState(() {}));
    _lookup();
  }

  @override
  void dispose() {
    _amount.dispose();
    super.dispose();
  }

  Future<void> _lookup() async {
    try {
      final who = await ApiService.lookupRecipient(widget.recipient);
      if (!mounted) return;
      if (who['isMerchant'] == true && who['tillNumber'] != null) {
        // It's a business: use the shop payment screen instead.
        Navigator.of(context).pushReplacement(
          kashRoute(
            PayMerchantScreen(tillNumber: who['tillNumber'].toString()),
          ),
        );
        return;
      }
      setState(() => _who = who);
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted)
        setState(() => _error = 'Could not reach Fareenn. Try again.');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  double get _value => double.tryParse(_amount.text.trim()) ?? 0;

  double _balance(KashAppState s) =>
      s
          .accountByType(
            _currency == 'KES'
                ? KashAccountType.walletKes
                : KashAccountType.walletUsd,
          )
          .nativeAmount;

  String _money(double v) => '$_currency ${NumberFormat('#,##0.00').format(v)}';

  Future<void> _send(KashAppState s) async {
    FocusScope.of(context).unfocus();
    await maybeAskAgentCode(context);
    if (!mounted || !await confirmWithPin(context) || !mounted) return;
    setState(() => _sending = true);
    final amount = _value;
    final result = await s.submitTransfer(
      sourceType:
          _currency == 'KES'
              ? KashAccountType.walletKes
              : KashAccountType.walletUsd,
      rail: 'Fareenn',
      recipient: widget.recipient,
      amount: amount,
    );
    if (!mounted) return;
    setState(() => _sending = false);
    if (!result.success) {
      BybitToast.error(context, result.message);
      return;
    }
    HapticFeedback.mediumImpact();
    await showDialog<void>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            backgroundColor: BybitPalette.surface,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(24),
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(height: 8),
                const Icon(
                  Icons.check_circle_rounded,
                  color: BybitPalette.green,
                  size: 56,
                ),
                const SizedBox(height: 12),
                Text(
                  _money(amount),
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 26,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Sent to ${_who?['fullName'] ?? widget.recipient}',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: BybitPalette.muted2,
                    fontSize: 14,
                  ),
                ),
                const SizedBox(height: 18),
                BybitPrimaryButton(
                  label: 'Done',
                  onTap: () => Navigator.of(ctx).pop(),
                ),
              ],
            ),
          ),
    );
    if (!mounted) return;
    // Opened from a link there may be nothing behind this screen.
    if (Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    } else {
      GoRouter.of(context).go('/home');
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<KashAppState>();
    final balance = _balance(s);
    final over = _value > balance;
    final name = _who?['fullName'] as String? ?? '';
    final walletId = _who?['walletId'] as String?;
    final initials =
        name.trim().isEmpty
            ? '?'
            : name
                .trim()
                .split(RegExp(r'\s+'))
                .take(2)
                .map((w) => w[0].toUpperCase())
                .join();

    return Scaffold(
      backgroundColor: BybitPalette.bg,
      appBar: const BybitSubHeader('Send'),
      body: SafeArea(
        child:
            _loading
                ? const Center(
                  child: CircularProgressIndicator(color: BybitPalette.accent),
                )
                : _error != null
                ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      _error!,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: BybitPalette.muted2,
                        fontSize: 15,
                      ),
                    ),
                  ),
                )
                : Column(
                  children: [
                    Expanded(
                      child: ListView(
                        padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
                        children: [
                          // Who
                          Column(
                            children: [
                              Container(
                                width: 72,
                                height: 72,
                                alignment: Alignment.center,
                                decoration: const BoxDecoration(
                                  color: BybitPalette.accent,
                                  shape: BoxShape.circle,
                                ),
                                child: Text(
                                  initials,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 26,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 10),
                              Text(
                                name,
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 19,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                              if (walletId != null)
                                Padding(
                                  padding: const EdgeInsets.only(top: 2),
                                  child: Text(
                                    'Wallet ID $walletId',
                                    style: const TextStyle(
                                      color: BybitPalette.muted,
                                      fontSize: 13,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 26),
                          // Amount
                          Container(
                            padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
                            decoration: BoxDecoration(
                              color: BybitPalette.surface,
                              borderRadius: BorderRadius.circular(18),
                              border: Border.all(
                                color:
                                    over
                                        ? BybitPalette.red
                                        : Colors.transparent,
                              ),
                            ),
                            child: Column(
                              children: [
                                Row(
                                  children: [
                                    for (final c in const ['USD', 'KES']) ...[
                                      TouchScale(
                                        onTap:
                                            () => setState(() => _currency = c),
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 14,
                                            vertical: 7,
                                          ),
                                          decoration: BoxDecoration(
                                            color:
                                                _currency == c
                                                    ? Colors.white
                                                    : BybitPalette.surface2,
                                            borderRadius: BorderRadius.circular(
                                              100,
                                            ),
                                          ),
                                          child: Text(
                                            c,
                                            style: TextStyle(
                                              color:
                                                  _currency == c
                                                      ? Colors.black
                                                      : Colors.white,
                                              fontSize: 13,
                                              fontWeight: FontWeight.w800,
                                            ),
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                    ],
                                    const Spacer(),
                                    TouchScale(
                                      onTap:
                                          balance > 0
                                              ? () =>
                                                  _amount.text = balance
                                                      .toStringAsFixed(2)
                                              : null,
                                      child: const Text(
                                        'Max',
                                        style: TextStyle(
                                          color: BybitPalette.accentSoft,
                                          fontSize: 13,
                                          fontWeight: FontWeight.w800,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 12),
                                TextField(
                                  controller: _amount,
                                  autofocus: true,
                                  textAlign: TextAlign.center,
                                  keyboardType:
                                      const TextInputType.numberWithOptions(
                                        decimal: true,
                                      ),
                                  inputFormatters: [
                                    FilteringTextInputFormatter.allow(
                                      RegExp(r'^\d*\.?\d{0,2}'),
                                    ),
                                  ],
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 38,
                                    fontWeight: FontWeight.w900,
                                  ),
                                  decoration: const InputDecoration(
                                    isCollapsed: true,
                                    border: InputBorder.none,
                                    hintText: '0.00',
                                    hintStyle: TextStyle(
                                      color: BybitPalette.muted,
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 10),
                                Text(
                                  over
                                      ? 'Not enough balance (${_money(balance)})'
                                      : 'Available ${_money(balance)} · Free',
                                  style: TextStyle(
                                    color:
                                        over
                                            ? BybitPalette.red
                                            : BybitPalette.muted,
                                    fontSize: 12.5,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
                      child: BybitPrimaryButton(
                        label:
                            _sending
                                ? 'Sending…'
                                : _value > 0
                                ? 'Send ${_money(_value)}'
                                : 'Send',
                        enabled: !_sending && _value > 0 && !over,
                        onTap: () => _send(s),
                      ),
                    ),
                  ],
                ),
      ),
    );
  }
}
