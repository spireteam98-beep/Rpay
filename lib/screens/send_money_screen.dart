import 'dart:async';

import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../models/kash_account.dart';
import '../services/api_service.dart';
import '../state/kash_app_state.dart';
import '../widgets/bybit_wallet_ui.dart';
import '../widgets/pin_verification_sheet.dart';
import '../widgets/receipt_dialog.dart';
import '../widgets/receipt_ticket.dart';
import '../widgets/touch_scale.dart';

/// Where the money goes.
enum SendChannel { fareenn, waafi, mpesa }

extension on SendChannel {
  String get title => switch (this) {
    SendChannel.fareenn => 'Fareenn',
    SendChannel.waafi => 'Waafi / EVC Plus',
    SendChannel.mpesa => 'M-Pesa',
  };

  String get subtitle => switch (this) {
    SendChannel.fareenn => 'Instant and free, to any Fareenn wallet',
    SendChannel.waafi => 'Somalia · +252 · EVC Plus, Zaad, Sahal',
    SendChannel.mpesa => 'Kenya · 07… mobile number',
  };

  IconData get icon => switch (this) {
    SendChannel.fareenn => Icons.account_balance_wallet_rounded,
    SendChannel.waafi => Icons.phone_android_rounded,
    SendChannel.mpesa => Icons.phone_iphone_rounded,
  };

  /// The backend rail name for Waafi / M-Pesa payouts.
  String get rail => switch (this) {
    SendChannel.fareenn => 'Fareenn',
    SendChannel.waafi => 'Waafi',
    SendChannel.mpesa => 'M-Pesa',
  };

  /// Currency the recipient receives.
  String? get payoutCurrency => switch (this) {
    SendChannel.fareenn => null, // same as sent
    SendChannel.waafi => 'USD',
    SendChannel.mpesa => 'KES',
  };
}

/// Send money: pick the wallet to send from (USD or KES), where it goes
/// (Fareenn, Waafi or M-Pesa), the recipient and the amount, then review
/// and confirm with the PIN.
///
/// Fareenn sends arrive instantly. Waafi and M-Pesa sends are held from the
/// balance straight away and paid by Fareenn; the user is notified when the
/// payment is made (or refunded if it can't be).
class SendMoneyScreen extends StatefulWidget {
  final KashAccount? sourceAccount;
  final String? initialRecipient;

  const SendMoneyScreen({super.key, this.sourceAccount, this.initialRecipient});

  @override
  State<SendMoneyScreen> createState() => _SendMoneyScreenState();
}

class _SendMoneyScreenState extends State<SendMoneyScreen> {
  late String _currency;
  SendChannel _channel = SendChannel.fareenn;
  final _recipient = TextEditingController();
  final _amount = TextEditingController();
  bool _submitting = false;

  // Fareenn recipient lookup (name shown before sending).
  Timer? _lookupDebounce;
  bool _lookingUp = false;
  Map<String, dynamic>? _found;
  String? _lookupError;

  @override
  void initState() {
    super.initState();
    _currency =
        widget.sourceAccount?.type == KashAccountType.walletKes ? 'KES' : 'USD';
    if (widget.initialRecipient != null) {
      _recipient.text = widget.initialRecipient!;
      _scheduleLookup();
    }
    _amount.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _lookupDebounce?.cancel();
    _recipient.dispose();
    _amount.dispose();
    super.dispose();
  }

  // ── Values ────────────────────────────────────────────────────────

  double get _amountValue => double.tryParse(_amount.text.trim()) ?? 0;

  KashAccount _account(KashAppState s) => s.accountByType(
    _currency == 'KES' ? KashAccountType.walletKes : KashAccountType.walletUsd,
  );

  String _money(double v, String c) =>
      '$c ${NumberFormat('#,##0.00').format(v)}';

  /// What the recipient gets, in their currency.
  double _recipientGets(KashAppState s) {
    final to = _channel.payoutCurrency ?? _currency;
    if (to == _currency) return _amountValue;
    return to == 'KES'
        ? _amountValue * s.kesPerUsd
        : _amountValue / s.kesPerUsd;
  }

  String get _recipientCurrency => _channel.payoutCurrency ?? _currency;

  /// The number as the backend wants it, or null if incomplete.
  String? get _phone {
    final d = _recipient.text.replaceAll(RegExp(r'\D'), '');
    if (_channel == SendChannel.waafi) {
      final n = d.replaceFirst(RegExp(r'^0'), '');
      return n.length == 9 ? '+252$n' : null;
    }
    if (_channel == SendChannel.mpesa) {
      final n = d.replaceFirst(RegExp(r'^0'), '');
      return RegExp(r'^[17]\d{8}$').hasMatch(n) ? '+254$n' : null;
    }
    return null;
  }

  String? get _recipientProblem {
    final text = _recipient.text.trim();
    if (text.isEmpty) return null;
    switch (_channel) {
      case SendChannel.fareenn:
        return _lookupError;
      case SendChannel.waafi:
        return _phone == null ? 'Enter 9 digits after +252' : null;
      case SendChannel.mpesa:
        return _phone == null ? 'Enter a Kenyan number like 0712 345 678' : null;
    }
  }

  bool _ready(KashAppState s) {
    if (_amountValue <= 0 || _amountValue > _account(s).nativeAmount) {
      return false;
    }
    return switch (_channel) {
      SendChannel.fareenn => _found != null,
      _ => _phone != null,
    };
  }

  // ── Fareenn lookup ─────────────────────────────────────────────────

  void _scheduleLookup() {
    _lookupDebounce?.cancel();
    setState(() {
      _found = null;
      _lookupError = null;
    });
    final q = _recipient.text.trim();
    if (_channel != SendChannel.fareenn || q.isEmpty) return;
    _lookupDebounce = Timer(const Duration(milliseconds: 450), () async {
      setState(() => _lookingUp = true);
      try {
        final user = await ApiService.lookupRecipient(q);
        if (!mounted || _recipient.text.trim() != q) return;
        setState(() => _found = user);
      } on ApiException catch (e) {
        if (!mounted || _recipient.text.trim() != q) return;
        setState(() => _lookupError = e.message);
      } catch (_) {
        if (!mounted) return;
        setState(() => _lookupError = 'Could not check this account');
      } finally {
        if (mounted) setState(() => _lookingUp = false);
      }
    });
  }

  void _selectChannel(SendChannel c) {
    if (c == _channel) return;
    setState(() {
      _channel = c;
      _recipient.clear();
      _found = null;
      _lookupError = null;
    });
  }

  // ── Build ─────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final s = context.watch<KashAppState>();
    return Scaffold(
      backgroundColor: BybitPalette.bg,
      appBar: const BybitSubHeader('Send money'),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: ListView(
                physics: const BouncingScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                children: [
                  _label('1', 'Send from'),
                  _currencyPicker(s),
                  const SizedBox(height: 26),
                  _label('2', 'Send to'),
                  ...SendChannel.values.map(_channelCard),
                  const SizedBox(height: 18),
                  _label('3', 'Recipient'),
                  _recipientField(s),
                  const SizedBox(height: 26),
                  _label('4', 'Amount'),
                  _amountField(s),
                  if (_amountValue > 0) ...[
                    const SizedBox(height: 18),
                    _summary(s),
                  ],
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
              child: BybitPrimaryButton(
                label: _submitting ? 'Sending…' : 'Continue',
                enabled: !_submitting && _ready(s),
                onTap: () => _review(s),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _label(String step, String text) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Row(
      children: [
        Container(
          width: 20,
          height: 20,
          alignment: Alignment.center,
          decoration: const BoxDecoration(
            color: BybitPalette.accent,
            shape: BoxShape.circle,
          ),
          child: Text(
            step,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 11,
              fontWeight: FontWeight.w900,
            ),
          ),
        ),
        const SizedBox(width: 8),
        Text(
          text,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 15,
            fontWeight: FontWeight.w800,
          ),
        ),
      ],
    ),
  );

  Widget _currencyPicker(KashAppState s) {
    Widget card(String code, String name, KashAccountType type) {
      final selected = _currency == code;
      final account = s.accountByType(type);
      final held = s.onHold(code);
      return Expanded(
        child: TouchScale(
          onTap: () => setState(() => _currency = code),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: BybitPalette.surface,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: selected ? BybitPalette.accent : BybitPalette.hairline,
                width: selected ? 1.6 : 1,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      code,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    const Spacer(),
                    Icon(
                      selected
                          ? Icons.radio_button_checked_rounded
                          : Icons.radio_button_off_rounded,
                      size: 18,
                      color:
                          selected ? BybitPalette.accent : BybitPalette.muted,
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  name,
                  style: const TextStyle(
                    color: BybitPalette.muted,
                    fontSize: 11.5,
                  ),
                ),
                const SizedBox(height: 10),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    _money(account.nativeAmount, code),
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 15,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                if (held > 0)
                  Padding(
                    padding: const EdgeInsets.only(top: 3),
                    child: Text(
                      '${_money(held, code)} on hold',
                      style: const TextStyle(
                        color: BybitPalette.muted2,
                        fontSize: 11,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
    }

    return Row(
      children: [
        card('USD', 'US dollar', KashAccountType.walletUsd),
        const SizedBox(width: 10),
        card('KES', 'Kenyan shilling', KashAccountType.walletKes),
      ],
    );
  }

  Widget _channelCard(SendChannel c) {
    final selected = c == _channel;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: TouchScale(
        onTap: () => _selectChannel(c),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            color: BybitPalette.surface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: selected ? BybitPalette.accent : BybitPalette.hairline,
              width: selected ? 1.6 : 1,
            ),
          ),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color:
                      selected
                          ? BybitPalette.accent.withValues(alpha: 0.15)
                          : BybitPalette.surface2,
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  c.icon,
                  size: 20,
                  color: selected ? BybitPalette.accent : Colors.white,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      c.title,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 14.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      c.subtitle,
                      style: const TextStyle(
                        color: BybitPalette.muted,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(
                selected
                    ? Icons.radio_button_checked_rounded
                    : Icons.radio_button_off_rounded,
                size: 20,
                color: selected ? BybitPalette.accent : BybitPalette.muted,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _recipientField(KashAppState s) {
    final isFareenn = _channel == SendChannel.fareenn;
    final prefix = switch (_channel) {
      SendChannel.waafi => '+252 ',
      _ => null,
    };
    final hint = switch (_channel) {
      SendChannel.fareenn => 'Wallet ID (0001), email or phone',
      SendChannel.waafi => '61 234 5678',
      SendChannel.mpesa => '0712 345 678',
    };
    final problem = _recipientProblem;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (isFareenn && s.frequentRecipients.isNotEmpty) ...[
          _recentRecipients(s),
          const SizedBox(height: 10),
        ],
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: BoxDecoration(
            color: BybitPalette.input,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: problem != null ? BybitPalette.red : Colors.transparent,
            ),
          ),
          child: Row(
            children: [
              Icon(
                isFareenn ? Icons.person_search_rounded : Icons.dialpad_rounded,
                color: BybitPalette.muted,
                size: 20,
              ),
              const SizedBox(width: 10),
              if (prefix != null)
                Text(
                  prefix,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              Expanded(
                child: TextField(
                  controller: _recipient,
                  keyboardType:
                      isFareenn
                          ? TextInputType.emailAddress
                          : TextInputType.phone,
                  autocorrect: false,
                  inputFormatters:
                      isFareenn
                          ? null
                          : [
                            FilteringTextInputFormatter.digitsOnly,
                            LengthLimitingTextInputFormatter(
                              _channel == SendChannel.waafi ? 10 : 12,
                            ),
                          ],
                  onChanged: (_) {
                    if (isFareenn) {
                      _scheduleLookup();
                    } else {
                      setState(() {});
                    }
                  },
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                  decoration: InputDecoration(
                    border: InputBorder.none,
                    hintText: hint,
                    hintStyle: const TextStyle(color: BybitPalette.muted),
                    contentPadding: const EdgeInsets.symmetric(vertical: 16),
                  ),
                ),
              ),
              if (isFareenn && _lookingUp)
                const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: BybitPalette.accent,
                  ),
                ),
            ],
          ),
        ),
        if (isFareenn && _found != null) _foundRow(_found!),
        if (problem != null)
          Padding(
            padding: const EdgeInsets.only(top: 6, left: 4),
            child: Text(
              problem,
              style: const TextStyle(color: BybitPalette.red, fontSize: 12),
            ),
          ),
      ],
    );
  }

  Widget _foundRow(Map<String, dynamic> user) {
    final name = user['fullName'] as String? ?? '';
    final id = user['walletId'] as String? ?? '';
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: BybitPalette.green.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          children: [
            const Icon(
              Icons.verified_rounded,
              color: BybitPalette.green,
              size: 18,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            if (id.isNotEmpty)
              Text(
                'Wallet ID $id',
                style: const TextStyle(
                  color: BybitPalette.muted2,
                  fontSize: 12,
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _recentRecipients(KashAppState s) {
    return SizedBox(
      height: 34,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        physics: const BouncingScrollPhysics(),
        itemCount: s.frequentRecipients.length,
        separatorBuilder: (_, __) => const SizedBox(width: 8),
        itemBuilder: (context, i) {
          final person = s.frequentRecipients[i];
          final label = person['label'] as String? ?? '';
          final identifier = person['identifier'] as String? ?? '';
          return TouchScale(
            onTap: () {
              _recipient.text = identifier;
              _scheduleLookup();
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              decoration: BoxDecoration(
                color: BybitPalette.surface2,
                borderRadius: BorderRadius.circular(100),
              ),
              child: Text(
                label,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _amountField(KashAppState s) {
    final available = _account(s).nativeAmount;
    final over = _amountValue > available;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          decoration: BoxDecoration(
            color: BybitPalette.input,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: over ? BybitPalette.red : Colors.transparent,
            ),
          ),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _amount,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  inputFormatters: [
                    FilteringTextInputFormatter.allow(RegExp(r'^\d*\.?\d{0,2}')),
                  ],
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 28,
                    fontWeight: FontWeight.w800,
                  ),
                  decoration: const InputDecoration(
                    border: InputBorder.none,
                    hintText: '0.00',
                    hintStyle: TextStyle(color: BybitPalette.muted),
                  ),
                ),
              ),
              Text(
                _currency,
                style: const TextStyle(
                  color: BybitPalette.muted2,
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Text(
              over
                  ? 'More than your ${_money(available, _currency)} balance'
                  : 'Available ${_money(available, _currency)}',
              style: TextStyle(
                color: over ? BybitPalette.red : BybitPalette.muted,
                fontSize: 12,
              ),
            ),
            const Spacer(),
            if (available > 0)
              TouchScale(
                onTap: () => _amount.text = available.toStringAsFixed(2),
                child: const Text(
                  'Send all',
                  style: TextStyle(
                    color: BybitPalette.accentSoft,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }

  Widget _summary(KashAppState s) {
    final converts = _recipientCurrency != _currency;
    final rate = s.kesPerUsd;
    Widget row(String l, String v, {bool bold = false}) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            l,
            style: TextStyle(
              color: bold ? Colors.white : BybitPalette.muted2,
              fontSize: 13,
              fontWeight: bold ? FontWeight.w800 : FontWeight.w600,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              v,
              textAlign: TextAlign.right,
              style: TextStyle(
                color: Colors.white,
                fontSize: bold ? 15 : 13,
                fontWeight: bold ? FontWeight.w800 : FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: BybitPalette.surface,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        children: [
          row('You send', _money(_amountValue, _currency)),
          if (converts)
            row(
              'Rate',
              '1 USD = ${rate == rate.roundToDouble() ? rate.toStringAsFixed(0) : rate.toStringAsFixed(2)} KES',
            ),
          row('Fee', 'Free'),
          row(
            'Arrives',
            _channel == SendChannel.fareenn
                ? 'Instantly'
                : 'After Fareenn confirms payment',
          ),
          const Divider(color: BybitPalette.hairline, height: 18),
          row(
            'Recipient gets',
            _money(_recipientGets(s), _recipientCurrency),
            bold: true,
          ),
        ],
      ),
    );
  }

  // ── Review, PIN, send ─────────────────────────────────────────────

  String get _recipientDisplay {
    if (_channel == SendChannel.fareenn) {
      final name = _found?['fullName'] as String? ?? _recipient.text.trim();
      final id = _found?['walletId'] as String?;
      return id == null ? name : '$name · $id';
    }
    return _phone ?? _recipient.text.trim();
  }

  Future<void> _review(KashAppState s) async {
    if (!_ready(s)) return;
    final gets = _recipientGets(s);
    final ok = await showModalBottomSheet<bool>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder:
          (_) => _ReviewSheet(
            channel: _channel,
            recipient: _recipientDisplay,
            youSend: _money(_amountValue, _currency),
            theyGet: _money(gets, _recipientCurrency),
          ),
    );
    if (ok != true || !mounted) return;
    if (!await confirmWithPin(context) || !mounted) return;

    setState(() => _submitting = true);
    final result =
        _channel == SendChannel.fareenn
            ? await s.submitTransfer(
              sourceType:
                  _currency == 'KES'
                      ? KashAccountType.walletKes
                      : KashAccountType.walletUsd,
              rail: 'Fareenn',
              recipient: _recipient.text.trim(),
              amount: _amountValue,
            )
            : await s.sendToMobile(
              rail: _channel.rail,
              sourceCurrency: _currency,
              amount: _amountValue,
              phone: _phone!,
            );
    if (!mounted) return;
    setState(() => _submitting = false);

    if (!result.success) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(result.message)));
      return;
    }

    final held = _channel != SendChannel.fareenn;
    await showReceiptDialog(
      context,
      statusTitle: held ? 'Sent for payment' : 'Money sent',
      reference:
          result.transactionId ??
          DateTime.now().millisecondsSinceEpoch.toString(),
      dateTime: DateFormat('d MMM yyyy, hh:mm a').format(DateTime.now()),
      paymentMethod: _channel.title,
      details: [
        ReceiptLine('To', _recipientDisplay),
        if (held)
          const ReceiptLine(
            'Status',
            "On hold. We'll notify you when it's paid.",
          ),
      ],
      amountLines: [
        ReceiptLine('You sent', _money(_amountValue, _currency)),
        const ReceiptLine('Fee', 'Free'),
      ],
      total: ReceiptLine(
        'Recipient gets',
        _money(gets, _recipientCurrency),
        emphasize: true,
      ),
    );
  }
}

/// Last look before the PIN: who, how, how much.
class _ReviewSheet extends StatelessWidget {
  final SendChannel channel;
  final String recipient;
  final String youSend;
  final String theyGet;

  const _ReviewSheet({
    required this.channel,
    required this.recipient,
    required this.youSend,
    required this.theyGet,
  });

  @override
  Widget build(BuildContext context) {
    Widget row(String l, String v, {bool bold = false}) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 120,
            child: Text(
              l,
              style: const TextStyle(color: BybitPalette.muted2, fontSize: 13.5),
            ),
          ),
          Expanded(
            child: Text(
              v,
              textAlign: TextAlign.right,
              style: TextStyle(
                color: Colors.white,
                fontSize: bold ? 17 : 14,
                fontWeight: bold ? FontWeight.w900 : FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
    final held = channel != SendChannel.fareenn;
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
      decoration: const BoxDecoration(
        color: BybitPalette.surface,
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: BybitPalette.muted.withValues(alpha: 0.4),
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
            ),
            const SizedBox(height: 18),
            const Text(
              'Review and send',
              style: TextStyle(
                color: Colors.white,
                fontSize: 19,
                fontWeight: FontWeight.w900,
              ),
            ),
            const SizedBox(height: 12),
            row('To', recipient),
            row('Via', channel.title),
            row('You send', youSend),
            row('Fee', 'Free'),
            const Divider(color: BybitPalette.hairline),
            row('Recipient gets', theyGet, bold: true),
            if (held) ...[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: BybitPalette.surface2,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.schedule_rounded,
                      color: BybitPalette.muted2,
                      size: 18,
                    ),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        "The amount is held from your balance now. Fareenn sends it and notifies you when it's paid. If it can't be paid, it comes back to your wallet.",
                        style: TextStyle(
                          color: BybitPalette.muted2,
                          fontSize: 12.5,
                          height: 1.35,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 18),
            BybitPrimaryButton(
              label: 'Confirm with PIN',
              onTap: () => Navigator.of(context).pop(true),
            ),
            const SizedBox(height: 6),
            Center(
              child: TextButton(
                onPressed: () => Navigator.of(context).pop(false),
                child: const Text(
                  'Edit',
                  style: TextStyle(color: BybitPalette.muted2),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
