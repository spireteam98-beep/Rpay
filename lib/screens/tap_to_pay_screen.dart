import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../services/api_service.dart';
import '../services/sound_service.dart';
import '../services/tap_pay_service.dart';
import '../widgets/bybit_wallet_ui.dart';
import '../widgets/pin_verification_sheet.dart';
import '../widgets/touch_scale.dart';
import '../widgets/kash_widgets.dart' show kashRoute;
import 'receipt_screen.dart';

enum _Stage { searching, checking, confirm, paying, done, failed }

/// Customer side of phone-to-phone tap: the phone reads the Fareenn
/// merchant phone held against it over NFC (the merchant's Android phone
/// acts as the tag, see TapHceService.kt), shows who is asking and how
/// much, asks for the PIN, and pays from the customer's Fareenn wallet.
class TapToPayScreen extends StatefulWidget {
  const TapToPayScreen({super.key});

  @override
  State<TapToPayScreen> createState() => _TapToPayScreenState();
}

class _TapToPayScreenState extends State<TapToPayScreen> {
  _Stage _stage = _Stage.searching;
  String? _error;
  Map<String, dynamic>? _receipt;

  /// The merchant phone's request: code, then {merchant, amount, currency}.
  String? _code;
  Map<String, dynamic>? _request;

  @override
  void initState() {
    super.initState();
    _search();
  }

  @override
  void dispose() {
    TapPayService.stopScan();
    super.dispose();
  }

  Future<void> _search() async {
    if (!TapPayService.supported) {
      setState(() {
        _stage = _Stage.failed;
        _error = 'Tap to pay needs the Fareenn phone app.';
      });
      return;
    }
    setState(() {
      _stage = _Stage.searching;
      _error = null;
    });
    try {
      final code = await TapPayService.findMerchant(
        timeout: const Duration(seconds: 90),
      );
      if (!mounted) return;
      HapticFeedback.mediumImpact();
      setState(() => _stage = _Stage.checking);
      final request = await ApiService.tapLookup(code);
      if (!mounted) return;
      setState(() {
        _code = code;
        _request = request;
        _stage = _Stage.confirm;
      });
    } on TapPayException catch (e) {
      if (e.message == 'Cancelled.') {
        if (mounted) Navigator.of(context).pop();
        return;
      }
      _fail(e.message);
    } on ApiException catch (e) {
      _fail(e.message);
    } catch (_) {
      _fail('Could not read the payment request. Try again.');
    }
  }

  Future<void> _pay() async {
    final code = _code;
    final request = _request;
    if (code == null || request == null) return;
    if (!await confirmWithPin(context) || !mounted) return;
    setState(() => _stage = _Stage.paying);
    try {
      final receipt = await ApiService.tapPay(
        code,
        amount: (request['amount'] as num?)?.toDouble(),
        currency: request['currency'] as String?,
      );
      HapticFeedback.heavyImpact();
      SoundService.paymentSuccess();
      if (mounted) {
        setState(() {
          _receipt = receipt;
          _stage = _Stage.done;
        });
      }
    } on ApiException catch (e) {
      _fail(e.message);
    } catch (_) {
      _fail('Payment failed. Try again.');
    }
  }

  void _fail(String message) {
    if (!mounted) return;
    HapticFeedback.vibrate();
    setState(() {
      _stage = _Stage.failed;
      _error = message;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: BybitPalette.bg,
      appBar: const BybitSubHeader('Tap to pay'),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
          child: switch (_stage) {
            _Stage.searching => _searchingView(),
            _Stage.checking => _payingView('Checking…'),
            _Stage.confirm => _confirmView(),
            _Stage.paying => _payingView('Paying…'),
            _Stage.done => _doneView(),
            _Stage.failed => _failedView(),
          },
        ),
      ),
    );
  }

  Widget _searchingView() {
    return Column(
      children: [
        const Spacer(),
        Container(
          width: 210,
          height: 210,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: BybitPalette.accent.withAlpha(30),
            border: Border.all(color: BybitPalette.accent, width: 2),
          ),
          child: const Icon(
            Icons.phonelink_ring_rounded,
            color: Colors.white,
            size: 96,
          ),
        ),
        const SizedBox(height: 30),
        const Text(
          'Hold near the merchant\'s phone',
          textAlign: TextAlign.center,
          style: TextStyle(
            color: Colors.white,
            fontSize: 21,
            fontWeight: FontWeight.w800,
          ),
        ),
        const SizedBox(height: 10),
        const Text(
          'Put the top of your phone against the back of\ntheirs. You will see the amount and confirm\nwith your PIN before anything is paid.',
          textAlign: TextAlign.center,
          style: TextStyle(color: BybitPalette.muted, fontSize: 14.5, height: 1.45),
        ),
        const SizedBox(height: 24),
        const SizedBox(
          width: 26,
          height: 26,
          child: CircularProgressIndicator(
            strokeWidth: 3,
            color: BybitPalette.accent,
          ),
        ),
        const Spacer(),
        _textButton('Cancel', () => Navigator.of(context).pop()),
      ],
    );
  }

  Widget _confirmView() {
    final r = _request ?? const {};
    final amount = (r['amount'] as num?)?.toStringAsFixed(2) ?? '';
    final merchant = r['merchant'] as String? ?? 'Merchant';
    return Column(
      children: [
        const Spacer(),
        Container(
          width: 96,
          height: 96,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: BybitPalette.accent.withAlpha(30),
          ),
          child: const Icon(
            Icons.storefront_rounded,
            color: BybitPalette.accent,
            size: 48,
          ),
        ),
        const SizedBox(height: 22),
        Text(
          merchant,
          textAlign: TextAlign.center,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 20,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 10),
        Text(
          '${r['currency'] ?? ''} $amount',
          style: const TextStyle(
            color: Colors.white,
            fontSize: 34,
            fontWeight: FontWeight.w800,
          ),
        ),
        const SizedBox(height: 8),
        const Text(
          'Paid from your Fareenn wallet',
          style: TextStyle(color: BybitPalette.muted, fontSize: 14.5),
        ),
        const Spacer(),
        BybitPrimaryButton(label: 'Pay $merchant', onTap: _pay),
        _textButton('Cancel', () => Navigator.of(context).pop()),
      ],
    );
  }

  Widget _payingView(String label) {
    return Column(
      children: [
        const Spacer(),
        const SizedBox(
          width: 56,
          height: 56,
          child: CircularProgressIndicator(
            strokeWidth: 4,
            color: BybitPalette.accent,
          ),
        ),
        const SizedBox(height: 24),
        Text(
          label,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 19,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 6),
        const Text(
          'Keep the app open.',
          style: TextStyle(color: BybitPalette.muted, fontSize: 14.5),
        ),
        const Spacer(),
      ],
    );
  }

  Widget _doneView() {
    final r = _receipt ?? const {};
    final amount = (r['amount'] as num?)?.toStringAsFixed(2) ?? '';
    return Column(
      children: [
        const Spacer(),
        Container(
          width: 110,
          height: 110,
          decoration: const BoxDecoration(
            shape: BoxShape.circle,
            color: BybitPalette.green,
          ),
          child: const Icon(Icons.check_rounded, color: Colors.white, size: 64),
        ),
        const SizedBox(height: 24),
        const Text(
          'Paid',
          style: TextStyle(
            color: Colors.white,
            fontSize: 26,
            fontWeight: FontWeight.w800,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          '${r['currency'] ?? ''} $amount to ${r['merchant'] ?? 'merchant'}',
          textAlign: TextAlign.center,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 17,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          'Ref ${r['ref'] ?? ''}',
          style: const TextStyle(color: BybitPalette.muted, fontSize: 13),
        ),
        const Spacer(),
        if (r['id'] is String)
          _textButton(
            'View e-receipt',
            () => Navigator.of(context).push(
              kashRoute(ReceiptScreen(receiptId: r['id'] as String)),
            ),
          ),
        BybitPrimaryButton(
          label: 'Done',
          onTap: () => Navigator.of(context).pop(),
        ),
      ],
    );
  }

  Widget _failedView() {
    return Column(
      children: [
        const Spacer(),
        Container(
          width: 110,
          height: 110,
          decoration: const BoxDecoration(
            shape: BoxShape.circle,
            color: Color(0x33FF4D57),
          ),
          child: const Icon(
            Icons.close_rounded,
            color: BybitPalette.red,
            size: 64,
          ),
        ),
        const SizedBox(height: 24),
        const Text(
          'Not paid',
          style: TextStyle(
            color: Colors.white,
            fontSize: 24,
            fontWeight: FontWeight.w800,
          ),
        ),
        const SizedBox(height: 10),
        Text(
          _error ?? 'Payment failed.',
          textAlign: TextAlign.center,
          style: const TextStyle(
            color: BybitPalette.muted,
            fontSize: 15,
            height: 1.4,
          ),
        ),
        const Spacer(),
        if (TapPayService.supported)
          BybitPrimaryButton(label: 'Try again', onTap: _search),
        _textButton('Close', () => Navigator.of(context).pop()),
      ],
    );
  }

  Widget _textButton(String label, VoidCallback onTap) => TouchScale(
    onTap: onTap,
    child: Padding(
      padding: const EdgeInsets.all(14),
      child: Text(
        label,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 15,
          fontWeight: FontWeight.w700,
        ),
      ),
    ),
  );
}
