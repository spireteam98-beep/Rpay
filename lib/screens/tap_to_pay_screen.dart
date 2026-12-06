import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../services/api_service.dart';
import '../services/sound_service.dart';
import '../services/tap_pay_service.dart';
import '../widgets/bybit_wallet_ui.dart';
import '../widgets/touch_scale.dart';
import '../widgets/kash_widgets.dart' show kashRoute;
import 'receipt_screen.dart';

enum _Stage { searching, paying, done, failed }

/// Customer side of phone-to-phone tap: while this screen is open the phone
/// looks for a Fareenn merchant phone held against it, and pays the amount
/// the merchant entered straight from the customer's wallet (their default
/// Fareenn virtual card).
class TapToPayScreen extends StatefulWidget {
  const TapToPayScreen({super.key});

  @override
  State<TapToPayScreen> createState() => _TapToPayScreenState();
}

class _TapToPayScreenState extends State<TapToPayScreen> {
  _Stage _stage = _Stage.searching;
  String? _error;
  Map<String, dynamic>? _receipt;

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
      setState(() => _stage = _Stage.paying);
      final receipt = await ApiService.tapPay(code);
      HapticFeedback.heavyImpact();
      SoundService.paymentSuccess();
      if (mounted) {
        setState(() {
          _receipt = receipt;
          _stage = _Stage.done;
        });
      }
    } on TapPayException catch (e) {
      _fail(e.message);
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
            _Stage.paying => _payingView(),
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
          'Put the back of your phone against theirs.\nThe amount they entered is paid from your\nFareenn wallet as soon as the phones touch.',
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

  Widget _payingView() {
    return const Column(
      children: [
        Spacer(),
        SizedBox(
          width: 56,
          height: 56,
          child: CircularProgressIndicator(
            strokeWidth: 4,
            color: BybitPalette.accent,
          ),
        ),
        SizedBox(height: 24),
        Text(
          'Paying…',
          style: TextStyle(
            color: Colors.white,
            fontSize: 19,
            fontWeight: FontWeight.w700,
          ),
        ),
        SizedBox(height: 6),
        Text(
          'Keep the app open.',
          style: TextStyle(color: BybitPalette.muted, fontSize: 14.5),
        ),
        Spacer(),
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
