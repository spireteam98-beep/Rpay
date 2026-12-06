import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../services/api_service.dart';
import '../../services/auth_service.dart';
import '../../state/kash_app_state.dart';
import '../../widgets/kash_widgets.dart';
import '../../widgets/touch_scale.dart';
import 'auth_flow.dart';
import 'kyc_screen.dart';
import 'onboarding_ui.dart';

enum _PinStep { create, confirm }

/// Step 3: a 4-digit PIN. It unlocks sending money and is the fallback
/// whenever Face ID / fingerprint isn't available.
///
/// [data] is set on the Google onboarding path. The older email-signup path
/// (landing-page deep link) passes only [email] and continues to KYC.
class PinSetupScreen extends StatefulWidget {
  final OnboardingData? data;
  final String? email;

  const PinSetupScreen({super.key, this.data, this.email});

  @override
  State<PinSetupScreen> createState() => _PinSetupScreenState();
}

class _PinSetupScreenState extends State<PinSetupScreen> {
  static const _pinLength = 4;

  String _entry = '';
  _PinStep _step = _PinStep.create;
  String _firstPin = '';
  bool _submitting = false;
  String? _error;

  void _tapKey(String v) {
    if (_submitting || _entry.length >= _pinLength) return;
    HapticFeedback.selectionClick();
    setState(() {
      _error = null;
      _entry += v;
    });
    if (_entry.length == _pinLength) {
      // Let the last dot fill before moving on.
      Future.delayed(const Duration(milliseconds: 120), () {
        if (mounted) _onCompleted(_entry);
      });
    }
  }

  void _backspace() {
    if (_submitting || _entry.isEmpty) return;
    setState(() => _entry = _entry.substring(0, _entry.length - 1));
  }

  void _restart(String message) {
    HapticFeedback.heavyImpact();
    setState(() {
      _submitting = false;
      _error = message;
      _step = _PinStep.create;
      _firstPin = '';
      _entry = '';
    });
  }

  Future<void> _onCompleted(String pin) async {
    if (_step == _PinStep.create) {
      if (_isWeak(pin)) {
        setState(() {
          _entry = '';
          _error = 'Choose a less predictable PIN. Sequences and repeated digits are not allowed.';
        });
        HapticFeedback.heavyImpact();
        return;
      }
      setState(() {
        _firstPin = pin;
        _step = _PinStep.confirm;
        _entry = '';
      });
      return;
    }

    if (pin != _firstPin) {
      _restart('The PINs do not match. Please try again.');
      return;
    }

    setState(() => _submitting = true);
    try {
      await ApiService.setPin(pin: pin);
      if (!mounted) return;
      final appState = context.read<KashAppState>();
      appState.markPinSet();

      final data = widget.data;
      if (data != null) {
        await AuthFlow.afterPin(context, data);
        if (mounted) setState(() => _submitting = false);
        return;
      }

      // Legacy email-signup path.
      appState.verifyPhone();
      final signedIn = await AuthService.signInSavedUser();
      if (!mounted) return;
      if (!signedIn) {
        _restart('Unable to sign in. Try again.');
        return;
      }
      Navigator.of(context).push(kashRoute(const KycScreen()));
    } on ApiException catch (err) {
      if (!mounted) return;
      _restart(err.message);
    } catch (_) {
      if (!mounted) return;
      _restart("Couldn't save your PIN. Check your connection and try again.");
    }
  }

  bool _isWeak(String pin) {
    const weak = {'1234', '4321', '0000', '1212', '2580', '0123', '9876'};
    if (weak.contains(pin)) return true;
    return pin.split('').toSet().length == 1; // 1111, 2222…
  }

  @override
  Widget build(BuildContext context) {
    final confirming = _step == _PinStep.confirm;
    return FzStepScaffold(
      step: 11,
      chapter: 'SECURITY',
      eyebrow: 'ACCOUNT SECURITY',
      title: confirming ? 'Confirm transaction PIN' : 'Create transaction PIN',
      subtitle: confirming
          ? 'Enter the same 4 digits again.'
          : 'Set a 4-digit PIN to authorise payments. Avoid sequences such as 1234.',
      animationKey: _step,
      bottom: _FzKeypad(
        onDigit: _tapKey,
        onBackspace: _backspace,
        onBack: () => Navigator.of(context).maybePop(),
      ),
      child: Column(
        children: [
          if (_error != null) ...[FzError(_error!), const SizedBox(height: 22)],
          _PinBoxes(filled: _entry.length, length: _pinLength),
          const SizedBox(height: 20),
          SizedBox(
            height: 26,
            child: _submitting
                ? const SizedBox(
                    width: 24,
                    height: 24,
                    child: CircularProgressIndicator(strokeWidth: 3, color: Fz.hot),
                  )
                : null,
          ),
        ],
      ),
    );
  }
}

/// Four PIN boxes: filled ones glow red, the next one shows a blinking caret.
class _PinBoxes extends StatefulWidget {
  final int filled;
  final int length;
  const _PinBoxes({required this.filled, required this.length});

  @override
  State<_PinBoxes> createState() => _PinBoxesState();
}

class _PinBoxesState extends State<_PinBoxes> with SingleTickerProviderStateMixin {
  late final AnimationController _blink = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1000),
  )..repeat();

  @override
  void dispose() {
    _blink.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        for (var i = 0; i < widget.length; i++) ...[
          if (i > 0) const SizedBox(width: 12),
          AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            width: 58,
            height: 66,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(18),
              color: i < widget.filled ? null : Fz.field,
              gradient: i < widget.filled
                  ? const LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [Color(0x40FF2D2D), Color(0x0FE60000)],
                    )
                  : null,
              border: Border.all(
                color: i <= widget.filled ? Fz.hot : Fz.line,
                width: 1.5,
              ),
              boxShadow: i == widget.filled
                  ? const [BoxShadow(color: Color(0x1FFF2D2D), spreadRadius: 4)]
                  : null,
            ),
            alignment: Alignment.center,
            child: i < widget.filled
                ? Container(
                    width: 14,
                    height: 14,
                    decoration: const BoxDecoration(color: Colors.white, shape: BoxShape.circle),
                  )
                : i == widget.filled
                    ? AnimatedBuilder(
                        animation: _blink,
                        builder: (context, _) => Opacity(
                          opacity: _blink.value < 0.5 ? 1 : 0,
                          child: Container(width: 2, height: 26, color: Fz.hot),
                        ),
                      )
                    : null,
          ),
        ],
      ],
    );
  }
}

/// Glass number pad; the bottom-left key goes back a screen.
class _FzKeypad extends StatelessWidget {
  final ValueChanged<String> onDigit;
  final VoidCallback onBackspace;
  final VoidCallback onBack;
  const _FzKeypad({required this.onDigit, required this.onBackspace, required this.onBack});

  Widget _key({required Widget child, required VoidCallback onTap}) {
    return Expanded(
      child: TouchScale(
        onTap: onTap,
        child: Container(
          height: 62,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: Fz.field,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: Fz.line),
          ),
          child: child,
        ),
      ),
    );
  }

  Widget _digit(String d) => _key(
        onTap: () => onDigit(d),
        child: Text(d, style: Fz.head(26, weight: FontWeight.w600)),
      );

  @override
  Widget build(BuildContext context) {
    Widget row(List<Widget> keys) => Row(
          children: [
            for (var i = 0; i < keys.length; i++) ...[
              if (i > 0) const SizedBox(width: 10),
              keys[i],
            ],
          ],
        );
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        row([_digit('1'), _digit('2'), _digit('3')]),
        const SizedBox(height: 10),
        row([_digit('4'), _digit('5'), _digit('6')]),
        const SizedBox(height: 10),
        row([_digit('7'), _digit('8'), _digit('9')]),
        const SizedBox(height: 10),
        row([
          _key(
            onTap: onBack,
            child: const Icon(Icons.chevron_left_rounded, color: Colors.white, size: 28),
          ),
          _digit('0'),
          _key(
            onTap: onBackspace,
            child: const Icon(Icons.backspace_outlined, color: Colors.white, size: 22),
          ),
        ]),
      ],
    );
  }
}
