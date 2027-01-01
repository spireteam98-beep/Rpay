import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../../services/api_service.dart';
import '../../widgets/touch_scale.dart';
import 'auth_flow.dart';
import 'onboarding_ui.dart';
import 'profile_setup_screen.dart' show PhoneCountry, phoneCountries, pickPhoneCountry, splitPhone;

/// Asked once right after a new Apple (or Google / email) sign-up: name,
/// mobile number and the customer's own email. Apple often hands over a
/// hidden "privaterelay.appleid.com" address; the real email typed here is
/// confirmed with a 4-digit code and then saved as the profile email.
class ContactDetailsScreen extends StatefulWidget {
  final OnboardingData data;
  final bool profileComplete;
  final bool hasPin;
  const ContactDetailsScreen({
    super.key,
    required this.data,
    required this.profileComplete,
    required this.hasPin,
  });

  @override
  State<ContactDetailsScreen> createState() => _ContactDetailsScreenState();
}

class _ContactDetailsScreenState extends State<ContactDetailsScreen> {
  late final TextEditingController _first;
  late final TextEditingController _last;
  final _phone = TextEditingController();
  late final TextEditingController _email;
  final _code = TextEditingController();
  PhoneCountry _country = phoneCountries.first;

  bool _codeStep = false;
  bool _busy = false;
  String? _error;
  String? _info;

  static final _nameOk = RegExp(r"^[\p{L}\p{M}' .-]{1,50}$", unicode: true);
  static final _emailOk = RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]{2,}$');

  @override
  void initState() {
    super.initState();
    final d = widget.data;
    _first = TextEditingController(text: d.firstName);
    _last = TextEditingController(text: d.lastName);
    _email = TextEditingController(text: d.email);
    final split = splitPhone(d.phone);
    if (split != null) {
      _country = split.$1;
      _phone.text = split.$2;
    }
    for (final c in [_first, _last, _phone, _email]) {
      c.addListener(() => setState(() => _error = null));
    }
    _code.addListener(() {
      setState(() => _error = null);
      if (_code.text.length == 4 && !_busy) _confirm();
    });
  }

  @override
  void dispose() {
    for (final c in [_first, _last, _phone, _email, _code]) {
      c.dispose();
    }
    super.dispose();
  }

  String get _cleanEmail => _email.text.trim().toLowerCase();

  String get _e164 {
    var local = _phone.text.replaceAll(RegExp(r'\D'), '');
    if (local.startsWith('0')) local = local.substring(1);
    return '${_country.dial}$local';
  }

  bool get _filled =>
      _first.text.trim().isNotEmpty &&
      _last.text.trim().isNotEmpty &&
      _phone.text.replaceAll(RegExp(r'\D'), '').length >= 6 &&
      _email.text.trim().isNotEmpty;

  String? _check() {
    if (!_nameOk.hasMatch(_first.text.trim()) || !_nameOk.hasMatch(_last.text.trim())) {
      return 'Use letters only for your name.';
    }
    if (!RegExp(r'^\+[1-9]\d{7,14}$').hasMatch(_e164)) {
      return 'Enter a valid mobile number.';
    }
    if (!_emailOk.hasMatch(_cleanEmail)) return 'Enter a valid email address.';
    if (_cleanEmail.endsWith('@privaterelay.appleid.com')) {
      return 'Enter your own email, not the one Apple made for you.';
    }
    return null;
  }

  Future<void> _save() async {
    if (!_filled || _busy) return;
    final problem = _check();
    if (problem != null) {
      HapticFeedback.heavyImpact();
      setState(() => _error = problem);
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final res = await ApiService.saveContact(
        firstName: _first.text.trim(),
        lastName: _last.text.trim(),
        phone: _e164,
        email: _cleanEmail,
      );
      if (!mounted) return;
      widget.data
        ..firstName = _first.text.trim()
        ..lastName = _last.text.trim()
        ..phone = _e164;
      if (res['emailConfirmed'] == true) {
        widget.data.email = _cleanEmail;
        setState(() => _busy = false);
        AuthFlow.afterContact(context, widget.data, widget.profileComplete, widget.hasPin);
        return;
      }
      setState(() {
        _busy = false;
        _codeStep = true;
        _code.clear();
        _info = res['emailCodeSent'] == true ? null : res['warning'] as String?;
      });
    } on ApiException catch (err) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = err.message;
        });
      }
    }
  }

  Future<void> _confirm() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final email = await ApiService.confirmEmailChange(_code.text.trim());
      if (!mounted) return;
      HapticFeedback.mediumImpact();
      widget.data.email = email;
      setState(() => _busy = false);
      AuthFlow.afterContact(context, widget.data, widget.profileComplete, widget.hasPin);
    } on ApiException catch (err) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = err.message;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = "Can't reach Fareenn right now. Try again.";
        });
      }
    }
  }

  Future<void> _resend() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
      _info = null;
    });
    try {
      await ApiService.requestEmailChange(_cleanEmail);
      if (mounted) setState(() => _info = 'We sent a new code to $_cleanEmail.');
    } on ApiException catch (err) {
      if (mounted) setState(() => _error = err.message);
    } catch (_) {
      if (mounted) setState(() => _error = "Can't reach Fareenn right now. Try again.");
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _back() {
    if (_codeStep) {
      setState(() {
        _codeStep = false;
        _error = null;
        _info = null;
      });
      return;
    }
    Navigator.of(context).maybePop();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_codeStep,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: _codeStep ? _codeView() : _detailsView(),
    );
  }

  Widget _detailsView() {
    return FzStepScaffold(
      step: 1,
      chapter: 'YOU',
      eyebrow: 'WELCOME TO FAREENN',
      title: 'Your details',
      subtitle: 'Your name, mobile number and email. They go on your profile.',
      animationKey: 'details',
      bottom: FzNavBar(
        onBack: _back,
        onNext: _save,
        nextLabel: 'Continue',
        nextEnabled: _filled,
        busy: _busy,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_error != null) ...[FzError(_error!), const SizedBox(height: 16)],
          Row(
            children: [
              Expanded(
                child: FzBigField(
                  label: 'FIRST NAME',
                  controller: _first,
                  hint: 'Amina',
                  capitalization: TextCapitalization.words,
                  autofillHints: const [AutofillHints.givenName],
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FzBigField(
                  label: 'LAST NAME',
                  controller: _last,
                  hint: 'Hassan',
                  capitalization: TextCapitalization.words,
                  autofillHints: const [AutofillHints.familyName],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          FzBigField(
            label: 'MOBILE NUMBER',
            controller: _phone,
            hint: '61 234 5678',
            mono: true,
            keyboardType: TextInputType.phone,
            autofillHints: const [AutofillHints.telephoneNumberNational],
            prefix: TouchScale(
              onTap: () async {
                final picked = await pickPhoneCountry(context, _country);
                if (picked != null) setState(() => _country = picked);
              },
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                decoration: BoxDecoration(
                  color: Fz.glass,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: Fz.line),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(_country.flag, style: const TextStyle(fontSize: 17)),
                    const SizedBox(width: 6),
                    Text(_country.dial, style: Fz.mono(15, color: Colors.white, spacing: 0.2)),
                    const Icon(Icons.keyboard_arrow_down_rounded, color: Fz.muted, size: 18),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 14),
          FzBigField(
            label: 'EMAIL',
            controller: _email,
            hint: 'you@example.com',
            keyboardType: TextInputType.emailAddress,
            action: TextInputAction.done,
            autofillHints: const [AutofillHints.email],
            onSubmitted: (_) => _save(),
          ),
          const SizedBox(height: 14),
          const FzTip(
            Icons.mail_lock_outlined,
            "Use the email you read. If you hid your email from Apple, we'll "
            'send a code to confirm this one.',
          ),
        ],
      ),
    );
  }

  Widget _codeView() {
    return FzStepScaffold(
      step: 1,
      chapter: 'YOU',
      eyebrow: 'CONFIRM YOUR EMAIL',
      title: 'Enter the code',
      subtitle: 'We sent a 4-digit code to $_cleanEmail.',
      animationKey: 'code',
      bottom: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          FzNavBar(
            onBack: _back,
            onNext: _confirm,
            nextLabel: 'Confirm',
            nextEnabled: _code.text.length == 4,
            busy: _busy,
          ),
          const SizedBox(height: 6),
          TextButton(
            onPressed: _busy ? null : _resend,
            child: const Text(
              'Resend code',
              style: TextStyle(color: Colors.white70, fontSize: 15, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_error != null) ...[FzError(_error!), const SizedBox(height: 16)],
          FzBigField(
            label: 'CODE',
            controller: _code,
            hint: '••••',
            mono: true,
            autofocus: true,
            keyboardType: TextInputType.number,
            action: TextInputAction.done,
            autofillHints: const [AutofillHints.oneTimeCode],
            onSubmitted: (_) => _confirm(),
          ),
          const SizedBox(height: 14),
          FzTip(
            Icons.info_outline_rounded,
            _info ?? 'Wrong email? Tap Back to change it.',
          ),
        ],
      ),
    );
  }
}
