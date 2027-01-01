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
import '../widgets/agent_code_prompt.dart';
import 'wallet_screen.dart' show showConvertSheet;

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
    SendChannel.waafi => 'Somalia · EVC Plus, Zaad, Sahal',
    SendChannel.mpesa => 'Kenya · Safaricom M-Pesa',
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

  /// Fixed country code for mobile sends; the user types only the rest.
  String? get dialCode => switch (this) {
    SendChannel.fareenn => null,
    SendChannel.waafi => '+252',
    SendChannel.mpesa => '+254',
  };

  String get flag => switch (this) {
    SendChannel.fareenn => '',
    SendChannel.waafi => '🇸🇴',
    SendChannel.mpesa => '🇰🇪',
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

  /// Digits typed after the fixed country code.
  String get _localDigits => _recipient.text.replaceAll(RegExp(r'\D'), '');

  /// The full number as the backend wants it, or null if incomplete.
  String? get _phone {
    final d = _localDigits;
    switch (_channel) {
      case SendChannel.waafi:
        return RegExp(r'^\d{9}$').hasMatch(d) ? '+252$d' : null;
      case SendChannel.mpesa:
        return RegExp(r'^[17]\d{8}$').hasMatch(d) ? '+254$d' : null;
      case SendChannel.fareenn:
        return null;
    }
  }

  String? get _recipientProblem {
    if (_recipient.text.trim().isEmpty) return null;
    switch (_channel) {
      case SendChannel.fareenn:
        return _lookupError;
      case SendChannel.waafi:
        return null; // a digit counter shows until all 9 are in
      case SendChannel.mpesa:
        final d = _localDigits;
        return d.isNotEmpty && !RegExp(r'^[17]').hasMatch(d)
            ? 'Kenyan mobile numbers start with 7 or 1'
            : null;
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
      // M-Pesa pays out in KES and Waafi in USD: send from that wallet.
      final fixed = c.payoutCurrency;
      if (fixed != null) _currency = fixed;
      _recipient.clear();
      _found = null;
      _lookupError = null;
    });
  }

  // ── Build ─────────────────────────────────────────────────────────

  static const _gap = 14.0; // between sections
  static const _pad = 16.0; // inside a section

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
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                children: [
                  _section('1', 'Send from', _currencyPicker(s)),
                  const SizedBox(height: _gap),
                  _section('2', 'Send to', _channelList(), padBody: false),
                  const SizedBox(height: _gap),
                  _section('3', 'Recipient', _recipientField(s)),
                  const SizedBox(height: _gap),
                  _section('4', 'Amount', _amountSection(s)),
                ],
              ),
            ),
            Container(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
              decoration: const BoxDecoration(
                color: BybitPalette.bg,
                border: Border(top: BorderSide(color: BybitPalette.hairline)),
              ),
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

  /// One numbered card. Every section has the same header, padding and
  /// corner radius so the page reads as one column.
  Widget _section(
    String step,
    String title,
    Widget body, {
    bool padBody = true,
  }) {
    return Container(
      decoration: BoxDecoration(
        color: BybitPalette.surface,
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(_pad, _pad, _pad, 12),
            child: Row(
              children: [
                Container(
                  width: 22,
                  height: 22,
                  alignment: Alignment.center,
                  decoration: const BoxDecoration(
                    color: BybitPalette.accent,
                    shape: BoxShape.circle,
                  ),
                  child: Text(
                    step,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Text(
                  title,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding:
                padBody
                    ? const EdgeInsets.fromLTRB(_pad, 0, _pad, _pad)
                    : const EdgeInsets.only(bottom: 6),
            child: body,
          ),
        ],
      ),
    );
  }

  /// A label on the left, its value on the right: one height, one style,
  /// used for every line of the amount details.
  Widget _detailRow(String label, String value, {bool total = false}) {
    return SizedBox(
      height: total ? 40 : 32,
      child: Row(
        children: [
          Text(
            label,
            style: TextStyle(
              color: total ? Colors.white : BybitPalette.muted,
              fontSize: total ? 14.5 : 13.5,
              fontWeight: total ? FontWeight.w700 : FontWeight.w500,
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.right,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: Colors.white,
                fontSize: total ? 17 : 13.5,
                fontWeight: total ? FontWeight.w800 : FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _radio(bool on) => Icon(
    on ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded,
    size: 20,
    color: on ? BybitPalette.accent : BybitPalette.muted,
  );

  Widget _currencyPicker(KashAppState s) {
    Widget tile(String code, String flag, String name, KashAccountType type) {
      final selected = _currency == code;
      final balance = s.accountByType(type).nativeAmount;
      final fixed = _channel.payoutCurrency;
      final locked = fixed != null && fixed != code;
      return Expanded(
        child: Opacity(
          opacity: locked ? 0.4 : 1,
          child: TouchScale(
            onTap: locked ? null : () => setState(() => _currency = code),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 160),
              height: 96,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: BybitPalette.surface2,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: selected ? BybitPalette.accent : Colors.transparent,
                  width: 1.5,
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Row(
                    children: [
                      Text(flag, style: const TextStyle(fontSize: 18)),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              code,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 14,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            Text(
                              name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: BybitPalette.muted,
                                fontSize: 11,
                              ),
                            ),
                          ],
                        ),
                      ),
                      _radio(selected),
                    ],
                  ),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      _money(balance, code),
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    final fixed = _channel.payoutCurrency;
    final fixedBalance =
        fixed == null
            ? 0.0
            : s
                .accountByType(
                  fixed == 'KES'
                      ? KashAccountType.walletKes
                      : KashAccountType.walletUsd,
                )
                .nativeAmount;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            tile('USD', '🇺🇸', 'US dollar', KashAccountType.walletUsd),
            const SizedBox(width: 10),
            tile('KES', '🇰🇪', 'Kenyan shilling', KashAccountType.walletKes),
          ],
        ),
        if (fixed != null) ...[
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: Text(
                  '${_channel.title} sends from your $fixed wallet.',
                  style: const TextStyle(
                    color: BybitPalette.muted,
                    fontSize: 12.5,
                  ),
                ),
              ),
              if (fixedBalance <= 0)
                TouchScale(
                  onTap: () => showConvertSheet(context),
                  child: Text(
                    'Convert to $fixed',
                    style: const TextStyle(
                      color: BybitPalette.accentSoft,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _channelList() {
    final items = SendChannel.values;
    return Column(
      children: [
        for (var i = 0; i < items.length; i++) ...[
          if (i > 0)
            const Divider(
              height: 1,
              thickness: 1,
              indent: _pad + 40 + 12,
              endIndent: _pad,
              color: BybitPalette.hairline,
            ),
          _channelRow(items[i]),
        ],
      ],
    );
  }

  Widget _channelRow(SendChannel c) {
    final selected = c == _channel;
    return InkWell(
      onTap: () => _selectChannel(c),
      child: SizedBox(
        height: 64,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: _pad),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color:
                      selected
                          ? BybitPalette.accent.withValues(alpha: 0.15)
                          : BybitPalette.surface2,
                  shape: BoxShape.circle,
                ),
                child:
                    c == SendChannel.fareenn
                        ? Icon(
                          c.icon,
                          size: 20,
                          color: selected ? BybitPalette.accent : Colors.white,
                        )
                        : Text(c.flag, style: const TextStyle(fontSize: 19)),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      c.title,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 14.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      c.subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: BybitPalette.muted,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              _radio(selected),
            ],
          ),
        ),
      ),
    );
  }

  Widget _recipientField(KashAppState s) {
    final isFareenn = _channel == SendChannel.fareenn;
    final problem = _recipientProblem;
    final field = TextField(
      controller: _recipient,
      keyboardType:
          isFareenn ? TextInputType.emailAddress : TextInputType.phone,
      autocorrect: false,
      inputFormatters:
          isFareenn
              ? null
              : [
                _LocalNumberFormatter(
                  countryDigits: _channel == SendChannel.waafi ? '252' : '254',
                  groups:
                      _channel == SendChannel.waafi
                          ? const [2, 3, 4]
                          : const [3, 3, 3],
                ),
              ],
      onChanged: (_) => isFareenn ? _scheduleLookup() : setState(() {}),
      style: const TextStyle(
        color: Colors.white,
        fontSize: 16,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.3,
      ),
      decoration: InputDecoration(
        isCollapsed: true,
        border: InputBorder.none,
        hintText: switch (_channel) {
          SendChannel.fareenn => 'Wallet ID, email or phone',
          SendChannel.waafi => '61 234 5678',
          SendChannel.mpesa => '712 345 678',
        },
        hintStyle: const TextStyle(
          color: BybitPalette.muted,
          fontWeight: FontWeight.w500,
        ),
      ),
    );

    // The line under the field: error, found name, or a short guide. It
    // always takes the same space so the card doesn't jump while typing.
    Widget helper;
    if (problem != null) {
      helper = _helperText(problem, color: BybitPalette.red);
    } else if (isFareenn && _found != null) {
      helper = _foundRow(_found!);
    } else if (isFareenn) {
      helper = _helperText(
        _lookingUp
            ? 'Checking…'
            : 'Wallet ID 0001, Merchant ID 001, email or phone',
      );
    } else {
      final n = _localDigits.length;
      helper = _helperText(
        _phone != null
            ? 'Sending to ${_channel.dialCode} ${_recipient.text.trim()}'
            : '${_channel == SendChannel.waafi ? 'Somali' : 'Kenyan'} mobile number · $n of 9 digits',
        color: _phone != null ? BybitPalette.green : BybitPalette.muted,
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (isFareenn && s.frequentRecipients.isNotEmpty) ...[
          _recentRecipients(s),
          const SizedBox(height: 12),
        ],
        Container(
          height: 54,
          decoration: BoxDecoration(
            color: BybitPalette.input,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: problem != null ? BybitPalette.red : Colors.transparent,
            ),
          ),
          child: Row(
            children: [
              if (isFareenn)
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 14),
                  child: Icon(
                    Icons.person_search_rounded,
                    color: BybitPalette.muted,
                    size: 20,
                  ),
                )
              else ...[
                // Fixed country code: shown, never edited.
                Padding(
                  padding: const EdgeInsets.only(left: 14, right: 12),
                  child: Row(
                    children: [
                      Text(_channel.flag, style: const TextStyle(fontSize: 18)),
                      const SizedBox(width: 8),
                      Text(
                        _channel.dialCode!,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
                Container(width: 1, height: 26, color: BybitPalette.hairline),
                const SizedBox(width: 12),
              ],
              Expanded(child: field),
              if (isFareenn && _lookingUp)
                const Padding(
                  padding: EdgeInsets.only(right: 14),
                  child: SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: BybitPalette.accent,
                    ),
                  ),
                )
              else
                const SizedBox(width: 14),
            ],
          ),
        ),
        const SizedBox(height: 10),
        helper,
      ],
    );
  }

  Widget _helperText(String text, {Color color = BybitPalette.muted}) =>
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: Text(
          text,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: color,
            fontSize: 12.5,
            fontWeight: FontWeight.w500,
          ),
        ),
      );

  Widget _foundRow(Map<String, dynamic> user) {
    final name = user['fullName'] as String? ?? '';
    final merchantId = user['merchantId'] as String?;
    final id =
        merchantId != null
            ? 'Merchant ID $merchantId'
            : (user['walletId'] as String?) != null
            ? 'Wallet ID ${user['walletId']}'
            : '';
    return Container(
      height: 36,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: BybitPalette.green.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.verified_rounded,
            color: BybitPalette.green,
            size: 17,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          if (id.isNotEmpty)
            Text(
              id,
              style: const TextStyle(color: BybitPalette.muted2, fontSize: 12),
            ),
        ],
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

  Widget _amountSection(KashAppState s) {
    final available = _account(s).nativeAmount;
    final held = s.onHold(_currency);
    final over = _amountValue > available;
    final converts = _recipientCurrency != _currency;
    final rate = s.kesPerUsd;
    final rateText =
        rate == rate.roundToDouble()
            ? rate.toStringAsFixed(0)
            : rate.toStringAsFixed(2);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          height: 64,
          padding: const EdgeInsets.only(left: 16, right: 8),
          decoration: BoxDecoration(
            color: BybitPalette.input,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: over ? BybitPalette.red : Colors.transparent,
            ),
          ),
          child: Row(
            children: [
              Text(
                _currency,
                style: const TextStyle(
                  color: BybitPalette.muted,
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: TextField(
                  controller: _amount,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  inputFormatters: [
                    FilteringTextInputFormatter.allow(
                      RegExp(r'^\d*\.?\d{0,2}'),
                    ),
                  ],
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 26,
                    fontWeight: FontWeight.w800,
                  ),
                  decoration: const InputDecoration(
                    isCollapsed: true,
                    border: InputBorder.none,
                    hintText: '0.00',
                    hintStyle: TextStyle(color: BybitPalette.muted),
                  ),
                ),
              ),
              TouchScale(
                onTap:
                    available > 0
                        ? () => _amount.text = available.toStringAsFixed(2)
                        : null,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 7,
                  ),
                  decoration: BoxDecoration(
                    color: BybitPalette.surface,
                    borderRadius: BorderRadius.circular(100),
                  ),
                  child: const Text(
                    'Max',
                    style: TextStyle(
                      color: BybitPalette.accentSoft,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        if (over)
          _detailRowColored(
            'Not enough balance',
            _money(available, _currency),
            BybitPalette.red,
          )
        else
          _detailRow('Available balance', _money(available, _currency)),
        if (held > 0) _detailRow('On hold', _money(held, _currency)),
        if (_amountValue > 0) ...[
          if (converts) _detailRow('Exchange rate', '1 USD = $rateText KES'),
          _detailRow('Fee', 'Free'),
          _detailRow(
            'Arrives',
            _channel == SendChannel.fareenn
                ? 'Instantly'
                : 'Once Fareenn pays it',
          ),
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 6),
            child: Divider(height: 1, color: BybitPalette.hairline),
          ),
          _detailRow(
            'Recipient gets',
            _money(_recipientGets(s), _recipientCurrency),
            total: true,
          ),
        ],
      ],
    );
  }

  Widget _detailRowColored(String label, String value, Color color) => SizedBox(
    height: 32,
    child: Row(
      children: [
        Text(
          label,
          style: TextStyle(
            color: color,
            fontSize: 13.5,
            fontWeight: FontWeight.w600,
          ),
        ),
        const Spacer(),
        Text(
          value,
          style: TextStyle(
            color: color,
            fontSize: 13.5,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    ),
  );

  // ── Review, PIN, send ─────────────────────────────────────────────

  String get _recipientDisplay {
    if (_channel == SendChannel.fareenn) {
      final name = _found?['fullName'] as String? ?? _recipient.text.trim();
      final id =
          _found?['merchantId'] as String? ?? _found?['walletId'] as String?;
      return id == null ? name : '$name · $id';
    }
    return _phone ?? _recipient.text.trim();
  }

  Future<void> _review(KashAppState s) async {
    if (!_ready(s)) return;
    await maybeAskAgentCode(context);
    if (!mounted) return;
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
              style: const TextStyle(
                color: BybitPalette.muted2,
                fontSize: 13.5,
              ),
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

/// Keeps only the digits after a fixed country code: drops a pasted
/// country code (252 / 254) or leading 0, caps at 9 digits, and groups
/// them for reading (61 234 5678 / 712 345 678).
class _LocalNumberFormatter extends TextInputFormatter {
  final String countryDigits;
  final List<int> groups;

  const _LocalNumberFormatter({
    required this.countryDigits,
    required this.groups,
  });

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    var d = newValue.text.replaceAll(RegExp(r'\D'), '');
    if (d.length > 9 && d.startsWith(countryDigits)) {
      d = d.substring(countryDigits.length);
    }
    while (d.startsWith('0')) {
      d = d.substring(1);
    }
    if (d.length > 9) d = d.substring(0, 9);
    final out = StringBuffer();
    var i = 0;
    for (final g in groups) {
      if (i >= d.length) break;
      if (out.isNotEmpty) out.write(' ');
      final end = (i + g).clamp(0, d.length);
      out.write(d.substring(i, end));
      i = end;
    }
    final text = out.toString();
    return TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }
}
