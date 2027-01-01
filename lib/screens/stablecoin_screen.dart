import 'dart:async';

import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../services/api_service.dart';
import '../state/kash_app_state.dart';
import '../widgets/bybit_wallet_ui.dart';
import '../widgets/pin_verification_sheet.dart';
import '../widgets/polish.dart';
import '../widgets/touch_scale.dart';

/// Buy and sell USDT / USDC with the USD or KES wallet (Fareenn stablecoins,
/// phase 1). Shown only when `stablecoinFeaturesEnabled`; the server has its
/// own admin switch and refuses trades while that is off.
class StablecoinScreen extends StatefulWidget {
  const StablecoinScreen({
    super.key,
    this.initialSide = 'BUY',
    this.initialAsset = 'USDT',
  });

  final String initialSide;
  final String initialAsset;

  @override
  State<StablecoinScreen> createState() => _StablecoinScreenState();
}

class _StablecoinScreenState extends State<StablecoinScreen> {
  static final _fmt = NumberFormat('#,##0.00');

  late String _side = widget.initialSide;
  late String _asset = widget.initialAsset;
  String _currency = 'USD';
  final _amount = TextEditingController();

  Map<String, dynamic>? _overview;
  String? _loadError;
  Map<String, dynamic>? _quote;
  String? _quoteError;
  bool _quoting = false;
  bool _busy = false;
  Timer? _debounce;

  bool get _buy => _side == 'BUY';

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _amount.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final o = await ApiService.stablecoinOverview();
      if (!mounted) return;
      setState(() {
        _overview = o;
        _loadError = null;
      });
    } on ApiException catch (e) {
      if (mounted) setState(() => _loadError = e.message);
    } catch (_) {
      if (mounted) setState(() => _loadError = "Couldn't load your balances.");
    }
  }

  double _coinBalance(String asset) {
    final list = (_overview?['assets'] as List?) ?? const [];
    for (final a in list) {
      if ((a as Map)['asset'] == asset) return (a['balance'] as num).toDouble();
    }
    return 0;
  }

  double _fiatBalance(String currency) =>
      ((_overview?['fiat'] as Map?)?[currency] as num?)?.toDouble() ?? 0;

  double? get _amountValue {
    final v = double.tryParse(_amount.text.replaceAll(',', '').trim());
    return (v == null || v <= 0) ? null : v;
  }

  void _requote() {
    _debounce?.cancel();
    setState(() {
      _quote = null;
      _quoteError = null;
    });
    final v = _amountValue;
    if (v == null) return;
    _debounce = Timer(const Duration(milliseconds: 350), () async {
      setState(() => _quoting = true);
      try {
        final q = await ApiService.stablecoinQuote(
          side: _side,
          asset: _asset,
          currency: _currency,
          amount: v,
        );
        if (!mounted || _amountValue != v) return;
        setState(() => _quote = q);
      } on ApiException catch (e) {
        if (mounted) setState(() => _quoteError = e.message);
      } catch (_) {
        if (mounted) {
          setState(() => _quoteError = "Couldn't get a price. Try again.");
        }
      } finally {
        if (mounted) setState(() => _quoting = false);
      }
    });
  }

  String? get _balanceProblem {
    final v = _amountValue;
    if (v == null) return null;
    if (_buy && v > _fiatBalance(_currency) + 0.001) {
      return 'Not enough $_currency balance';
    }
    if (!_buy && v > _coinBalance(_asset) + 0.001) return 'Not enough $_asset';
    return null;
  }

  Future<void> _submit() async {
    final v = _amountValue;
    if (v == null || _quote == null || _balanceProblem != null) return;
    if (!await confirmWithPin(context) || !mounted) return;
    setState(() => _busy = true);
    try {
      final r = await ApiService.stablecoinTrade(
        side: _side,
        asset: _asset,
        currency: _currency,
        amount: v,
      );
      if (!mounted) return;
      final coins = _fmt.format((r['coinAmount'] as num).toDouble());
      final fiat =
          '${r['currency']} ${_fmt.format((r['fiatAmount'] as num).toDouble())}';
      BybitToast.show(
        context,
        _buy
            ? 'You bought $coins $_asset for $fiat'
            : 'You sold $coins $_asset for $fiat',
        type: BybitToastType.success,
      );
      _amount.clear();
      setState(() => _quote = null);
      await _load();
      if (mounted) unawaited(context.read<KashAppState>().syncFromBackend());
    } on ApiException catch (e) {
      if (mounted) {
        BybitToast.show(context, e.message, type: BybitToastType.error);
      }
    } catch (_) {
      if (mounted) {
        BybitToast.show(
          context,
          'Something went wrong. Nothing was charged.',
          type: BybitToastType.error,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final available = _overview?['available'] == true;
    return Scaffold(
      backgroundColor: BybitPalette.bg,
      appBar: const BybitSubHeader('USDT & USDC'),
      body:
          _overview == null
              ? Center(
                child:
                    _loadError == null
                        ? const CircularProgressIndicator(
                          color: BybitPalette.accent,
                        )
                        : _message(_loadError!, retry: _load),
              )
              : ListView(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 40),
                children: [
                  Row(
                    children: [
                      Expanded(child: _balanceCard('USDT')),
                      const SizedBox(width: 12),
                      Expanded(child: _balanceCard('USDC')),
                    ],
                  ),
                  const SizedBox(height: 22),
                  if (!available)
                    _message(
                      'Buying and selling USDT and USDC is not available yet.',
                    )
                  else ...[
                    _segmented(
                      const ['BUY', 'SELL'],
                      _side,
                      (v) => _side = v,
                      label: (v) => v == 'BUY' ? 'Buy' : 'Sell',
                    ),
                    const SizedBox(height: 18),
                    _fieldLabel('Coin'),
                    _segmented(
                      const ['USDT', 'USDC'],
                      _asset,
                      (v) => _asset = v,
                    ),
                    const SizedBox(height: 16),
                    _fieldLabel(_buy ? 'Pay from' : 'Get paid in'),
                    _segmented(
                      const ['USD', 'KES'],
                      _currency,
                      (v) => _currency = v,
                      label: (v) => '$v wallet',
                    ),
                    const SizedBox(height: 18),
                    _amountField(),
                    const SizedBox(height: 14),
                    _quoteBox(),
                    const SizedBox(height: 22),
                    _busy
                        ? const Center(
                          child: CircularProgressIndicator(
                            color: BybitPalette.accent,
                          ),
                        )
                        : BybitPrimaryButton(
                          label: _buy ? 'Buy $_asset' : 'Sell $_asset',
                          enabled:
                              _quote != null &&
                              _balanceProblem == null &&
                              !_quoting,
                          onTap: _submit,
                        ),
                    const SizedBox(height: 16),
                    _limitsLine(),
                  ],
                ],
              ),
    );
  }

  Widget _balanceCard(String asset) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: BybitPalette.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: _asset == asset ? BybitPalette.accent : BybitPalette.hairline,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            asset,
            style: const TextStyle(
              color: BybitPalette.muted,
              fontSize: 13,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 6),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              _fmt.format(_coinBalance(asset)),
              style: const TextStyle(
                color: Colors.white,
                fontSize: 24,
                fontWeight: FontWeight.w900,
              ),
            ),
          ),
          const SizedBox(height: 2),
          Text(
            '≈ USD ${_fmt.format(_coinBalance(asset))}',
            style: const TextStyle(color: BybitPalette.muted2, fontSize: 12),
          ),
        ],
      ),
    );
  }

  Widget _fieldLabel(String text) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Text(
      text,
      style: const TextStyle(
        color: BybitPalette.muted,
        fontSize: 13,
        fontWeight: FontWeight.w700,
      ),
    ),
  );

  Widget _segmented(
    List<String> values,
    String current,
    void Function(String) onPick, {
    String Function(String)? label,
  }) {
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: BybitPalette.segment,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          for (final v in values)
            Expanded(
              child: TouchScale(
                onTap: () {
                  if (v == current) return;
                  setState(() => onPick(v));
                  _requote();
                },
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  height: 40,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color:
                        v == current
                            ? BybitPalette.selected
                            : Colors.transparent,
                    borderRadius: BorderRadius.circular(11),
                  ),
                  child: Text(
                    label?.call(v) ?? v,
                    style: TextStyle(
                      color: v == current ? Colors.white : BybitPalette.muted,
                      fontWeight: FontWeight.w800,
                      fontSize: 14,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _amountField() {
    final unit = _buy ? _currency : _asset;
    final available = _buy ? _fiatBalance(_currency) : _coinBalance(_asset);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: _fieldLabel(_buy ? 'You pay ($unit)' : 'You sell ($unit)'),
            ),
            TouchScale(
              onTap: () {
                _amount.text = available.toStringAsFixed(2);
                _requote();
              },
              child: Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  'Available $unit ${_fmt.format(available)}',
                  style: const TextStyle(
                    color: BybitPalette.accentSoft,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
          ],
        ),
        TextField(
          controller: _amount,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          inputFormatters: [
            FilteringTextInputFormatter.allow(RegExp(r'^\d*\.?\d{0,2}')),
          ],
          onChanged: (_) => _requote(),
          style: const TextStyle(
            color: Colors.white,
            fontSize: 22,
            fontWeight: FontWeight.w800,
          ),
          decoration: InputDecoration(
            hintText: '0.00',
            hintStyle: const TextStyle(color: BybitPalette.muted2),
            prefixText: '$unit  ',
            prefixStyle: const TextStyle(
              color: BybitPalette.muted,
              fontSize: 18,
              fontWeight: FontWeight.w800,
            ),
            errorText: _balanceProblem,
            filled: true,
            fillColor: BybitPalette.input,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(14),
              borderSide: BorderSide.none,
            ),
          ),
        ),
      ],
    );
  }

  Widget _quoteBox() {
    if (_quoting) {
      return const SizedBox(
        height: 60,
        child: Center(
          child: CircularProgressIndicator(
            color: BybitPalette.accent,
            strokeWidth: 2,
          ),
        ),
      );
    }
    if (_quoteError != null) {
      return Text(
        _quoteError!,
        style: const TextStyle(
          color: BybitPalette.red,
          fontWeight: FontWeight.w700,
        ),
      );
    }
    final q = _quote;
    if (q == null) return const SizedBox(height: 60);
    double n(String k) => (q[k] as num).toDouble();
    final gets =
        _buy
            ? '${_fmt.format(n('coinAmount'))} $_asset'
            : '$_currency ${_fmt.format(n('fiatAmount'))}';
    Widget row(String a, String b, {bool bold = false}) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(
            child: Text(
              a,
              style: const TextStyle(color: BybitPalette.muted, fontSize: 13.5),
            ),
          ),
          Text(
            b,
            style: TextStyle(
              color: Colors.white,
              fontSize: bold ? 16 : 13.5,
              fontWeight: bold ? FontWeight.w900 : FontWeight.w700,
            ),
          ),
        ],
      ),
    );
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: BybitPalette.surface,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        children: [
          row('You get', gets, bold: true),
          row(
            'Price',
            '1 $_asset = $_currency ${_fmt.format(n('pricePerCoin'))}',
          ),
          row(
            'Fareenn fee',
            '${_fmt.format(n('spreadPercent'))}% (USD ${_fmt.format(n('spreadUsd'))})',
          ),
        ],
      ),
    );
  }

  Widget _limitsLine() {
    final o = _overview!;
    final limit = (o['dailyLimitUsd'] as num).toDouble();
    final used = (o['usedTodayUsd'] as num).toDouble();
    final left = (limit - used).clamp(0, limit);
    return Text(
      'Daily limit USD ${_fmt.format(limit)} · USD ${_fmt.format(left)} left today.\n'
      '1 USDT or USDC is worth about 1 US dollar.',
      textAlign: TextAlign.center,
      style: const TextStyle(
        color: BybitPalette.muted2,
        fontSize: 12,
        height: 1.5,
      ),
    );
  }

  Widget _message(String text, {VoidCallback? retry}) {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: BybitPalette.surface,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            text,
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.w700,
            ),
          ),
          if (retry != null) ...[
            const SizedBox(height: 12),
            TextButton(onPressed: retry, child: const Text('Try again')),
          ],
        ],
      ),
    );
  }
}
