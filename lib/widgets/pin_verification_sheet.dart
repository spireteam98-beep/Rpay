import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../services/api_service.dart';
import '../state/kash_app_state.dart';
import 'bybit_wallet_ui.dart';
import 'pin_keypad.dart';
import 'touch_scale.dart';

/// Asks for the 4-digit transaction PIN. Returns true only when it was
/// verified (or, for a user with no PIN yet, set). Used before any money
/// leaves the wallet: Send and merchant payments.
Future<bool> confirmWithPin(BuildContext context) async {
  final ok = await showModalBottomSheet<bool>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    builder: (_) => const PinVerificationSheet(),
  );
  return ok == true;
}

/// Final gate before a transfer actually fires — a 4-digit transaction PIN,
/// same shape as the payment confirmation step every major wallet app uses.
class PinVerificationSheet extends StatefulWidget {
  const PinVerificationSheet({super.key});

  @override
  State<PinVerificationSheet> createState() =>
      _PinVerificationSheetState();
}

class _PinVerificationSheetState
    extends State<PinVerificationSheet> {
  static const _pinLength = 4;
  String _pin = '';
  bool _verifying = false;
  String? _error;

  void _tapDigit(String digit) {
    if (_pin.length >= _pinLength) return;
    setState(() {
      _pin += digit;
      _error = null;
    });
    if (_pin.length == _pinLength) {
      Future.delayed(const Duration(milliseconds: 180), _submit);
    }
  }

  void _backspace() {
    if (_pin.isEmpty) return;
    setState(() {
      _pin = _pin.substring(0, _pin.length - 1);
      _error = null;
    });
  }

  /// Checks the PIN against the real backend hash. The very first time a
  /// user enters a PIN here (no PIN set yet — e.g. an account created
  /// before PIN setup was part of signup), those same 4 digits become
  /// their PIN — no separate mandatory setup screen blocking a first send.
  Future<void> _submit() async {
    if (!mounted || _pin.length != _pinLength) return;
    if (!ApiService.hasSession) {
      Navigator.of(context).pop(true);
      return;
    }

    final appState = context.read<KashAppState>();
    setState(() => _verifying = true);
    try {
      if (!appState.hasPin) {
        await ApiService.setPin(pin: _pin);
        appState.markPinSet();
        if (!mounted) return;
        Navigator.of(context).pop(true);
        return;
      }

      final verified = await ApiService.verifyPin(_pin);
      if (!mounted) return;
      if (verified) {
        Navigator.of(context).pop(true);
      } else {
        setState(() {
          _pin = '';
          _verifying = false;
          _error = 'Incorrect PIN — try again';
        });
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _pin = '';
        _verifying = false;
        _error = 'Could not verify PIN — try again';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: Container(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
        decoration: const BoxDecoration(
          color: BybitPalette.surface,
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Stack(
              alignment: Alignment.center,
              children: [
                const Text(
                  'Security Verification',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 19,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                Align(
                  alignment: Alignment.centerRight,
                  child: TouchScale(
                    onTap: () => Navigator.of(context).pop(false),
                    child: Container(
                      width: 30,
                      height: 30,
                      decoration: const BoxDecoration(
                        color: BybitPalette.surface2,
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(
                        Icons.close_rounded,
                        color: BybitPalette.muted2,
                        size: 18,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),
            const Text(
              'Transaction PIN',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: BybitPalette.muted,
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 12),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: List.generate(_pinLength, (index) {
                final filled = index < _pin.length;
                return Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 5),
                  child: Container(
                    width: 42,
                    height: 48,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: BybitPalette.input,
                      borderRadius: BorderRadius.circular(12),
                      border:
                          filled
                              ? Border.all(color: BybitPalette.accent)
                              : null,
                    ),
                    child:
                        filled
                            ? const Icon(
                              Icons.circle,
                              color: Colors.white,
                              size: 12,
                            )
                            : null,
                  ),
                );
              }),
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: BybitPalette.red,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
            const SizedBox(height: 24),
            BybitPrimaryButton(
              label: _verifying ? 'Verifying...' : 'Confirm',
              enabled: _pin.length == _pinLength && !_verifying,
              onTap: _submit,
            ),
            const SizedBox(height: 14),
            const Center(
              child: Text(
                'Having problems with verification?',
                style: TextStyle(
                  color: BybitPalette.accent,
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            const SizedBox(height: 20),
            NumericKeypad(onDigit: _tapDigit, onBackspace: _backspace),
          ],
        ),
      ),
    );
  }
}
