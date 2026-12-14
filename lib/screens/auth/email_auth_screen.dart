import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../services/api_service.dart';
import '../../services/auth_service.dart';
import '../../services/email_auth_service.dart';
import '../../services/firebase_auth_service.dart';
import '../../services/google_auth_service.dart' show GoogleAuthException;
import '../../widgets/bybit_wallet_ui.dart';
import '../../widgets/touch_scale.dart';
import 'auth_flow.dart';
import 'auth_ui.dart';

enum _Mode { signIn, signUp, verify }

/// Email + password sign-in and account creation, next to Apple and Google
/// on the welcome screen.
///
/// New accounts (and sign-ins) go through Firebase: once the email address
/// is verified, the Firebase token is exchanged at POST /auth/firebase and
/// the user continues the same onboarding as Apple/Google (profile → PIN →
/// Face ID). Accounts that only exist on the backend (older password
/// accounts, App Review demo accounts) still sign in via POST /auth/login.
class EmailAuthScreen extends StatefulWidget {
  final bool startWithSignUp;
  const EmailAuthScreen({super.key, this.startWithSignUp = false});

  @override
  State<EmailAuthScreen> createState() => _EmailAuthScreenState();
}

class _EmailAuthScreenState extends State<EmailAuthScreen> {
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  late _Mode _mode = widget.startWithSignUp ? _Mode.signUp : _Mode.signIn;
  bool _busy = false;
  bool _showPassword = false;
  String? _error;
  String? _info;

  static final _emailPattern = RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$');

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    _confirm.dispose();
    super.dispose();
  }

  String get _cleanEmail => _email.text.trim().toLowerCase();

  void _switchMode(_Mode mode) {
    if (_busy) return;
    setState(() {
      _mode = mode;
      _error = null;
      _info = null;
    });
  }

  bool _validate() {
    final email = _cleanEmail;
    String? problem;
    if (email.isEmpty) {
      problem = 'Enter your email address.';
    } else if (!_emailPattern.hasMatch(email)) {
      problem = 'Enter a valid email address.';
    } else if (_password.text.isEmpty) {
      problem = 'Enter your password.';
    } else if (_mode == _Mode.signUp) {
      if (_password.text.length < 8) {
        problem = 'Use at least 8 characters for your password.';
      } else if (_password.text != _confirm.text) {
        problem = "The passwords don't match.";
      }
    }
    setState(() {
      _error = problem;
      _info = null;
    });
    return problem == null;
  }

  Future<void> _run(Future<void> Function() task) async {
    if (_busy) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
      _info = null;
    });
    try {
      await task();
    } on GoogleAuthException catch (err) {
      if (mounted) setState(() => _error = err.message);
    } on ApiException catch (err) {
      await FirebaseAuthService.signOut();
      if (mounted) setState(() => _error = err.message);
    } catch (err) {
      debugPrint('[EmailAuth] failed: $err');
      if (mounted) setState(() => _error = 'Something went wrong: $err');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _submit() async {
    if (!_validate()) return;
    HapticFeedback.lightImpact();
    if (_mode == _Mode.signUp) {
      await _run(() async {
        await EmailAuthService.signUp(
          email: _cleanEmail,
          password: _password.text,
        );
        if (mounted) setState(() => _mode = _Mode.verify);
      });
    } else {
      await _run(_signIn);
    }
  }

  Future<void> _signIn() async {
    final result = await EmailAuthService.signIn(
      email: _cleanEmail,
      password: _password.text,
    );
    switch (result.status) {
      case EmailAuthStatus.signedIn:
        await _finish(result.idToken!);
      case EmailAuthStatus.needsVerification:
        if (mounted) setState(() => _mode = _Mode.verify);
      case EmailAuthStatus.notFound:
        await _backendSignIn();
    }
  }

  /// Older accounts that only exist on the Fareenn backend.
  Future<void> _backendSignIn() async {
    final ok = await ApiService.login(
      email: _cleanEmail,
      password: _password.text,
    );
    if (ok == null) {
      throw const GoogleAuthException(
        "Can't reach Fareenn right now. Check your connection and try again.",
      );
    }
    await AuthService.signInBackendUser(email: _cleanEmail);
    if (mounted) context.go('/home');
  }

  Future<void> _checkVerified() => _run(() async {
    final result = await EmailAuthService.checkVerified();
    if (result.status == EmailAuthStatus.signedIn) {
      await _finish(result.idToken!);
    } else if (mounted) {
      setState(
        () =>
            _error =
                "Your email isn't verified yet. Open the link we sent, "
                'then tap Continue.',
      );
    }
  });

  Future<void> _resend() => _run(() async {
    await EmailAuthService.resendVerification();
    if (mounted) setState(() => _info = 'We sent a new link to $_cleanEmail.');
  });

  Future<void> _forgotPassword() async {
    final email = _cleanEmail;
    if (!_emailPattern.hasMatch(email)) {
      setState(() {
        _error = 'Enter your email above, then tap "Forgot password?".';
        _info = null;
      });
      return;
    }
    await _run(() async {
      await EmailAuthService.sendPasswordReset(email);
      if (mounted) {
        setState(
          () =>
              _info =
                  'If an account exists for $email, a password reset link '
                  'is on its way.',
        );
      }
    });
  }

  Future<void> _finish(String idToken) async {
    final result = await ApiService.firebaseLogin(idToken: idToken);
    if (!mounted) return;
    await AuthFlow.afterFirebaseSignIn(
      context,
      result,
      providerDisplayName: FirebaseAuthService.displayName,
    );
  }

  // ── UI ──────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final verify = _mode == _Mode.verify;
    final signUp = _mode == _Mode.signUp;
    return AuthStepScaffold(
      step: 1,
      totalSteps: AuthFlow.totalSteps,
      title:
          verify
              ? 'Check your inbox'
              : signUp
              ? 'Create your account'
              : 'Sign in with email',
      subtitle:
          verify
              ? 'We sent a verification link to $_cleanEmail. Open it, then '
                  'come back and tap Continue.'
              : signUp
              ? 'Use any email — Gmail, iCloud, Outlook or your own. '
                  "We'll send a link to confirm it's yours."
              : 'Enter the email and password for your Fareenn account.',
      bottom: _primaryButton(
        verify
            ? "I've verified — Continue"
            : signUp
            ? 'Create account'
            : 'Sign in',
        verify ? _checkVerified : _submit,
      ),
      child: verify ? _verifyBody() : _formBody(signUp),
    );
  }

  Widget _formBody(bool signUp) {
    return AutofillGroup(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _modeToggle(),
          const SizedBox(height: 22),
          ..._messages(),
          AuthField(
            label: 'Email',
            controller: _email,
            hint: 'you@example.com',
            keyboardType: TextInputType.emailAddress,
            action: TextInputAction.next,
            autofillHints: const [AutofillHints.email],
          ),
          const SizedBox(height: 16),
          AuthField(
            label: 'Password',
            controller: _password,
            hint: signUp ? 'At least 8 characters' : 'Your password',
            obscureText: !_showPassword,
            action: signUp ? TextInputAction.next : TextInputAction.done,
            autofillHints: [
              signUp ? AutofillHints.newPassword : AutofillHints.password,
            ],
            onSubmitted: signUp ? null : (_) => _submit(),
            suffix: IconButton(
              tooltip: _showPassword ? 'Hide password' : 'Show password',
              icon: Icon(
                _showPassword
                    ? Icons.visibility_off_outlined
                    : Icons.visibility_outlined,
                color: BybitPalette.muted,
              ),
              onPressed: () => setState(() => _showPassword = !_showPassword),
            ),
          ),
          if (signUp) ...[
            const SizedBox(height: 16),
            AuthField(
              label: 'Confirm password',
              controller: _confirm,
              hint: 'Type it again',
              obscureText: !_showPassword,
              action: TextInputAction.done,
              autofillHints: const [AutofillHints.newPassword],
              onSubmitted: (_) => _submit(),
            ),
          ] else
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: _busy ? null : _forgotPassword,
                child: const Text(
                  'Forgot password?',
                  style: TextStyle(
                    color: BybitPalette.accentSoft,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _verifyBody() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: BybitPalette.surface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: BybitPalette.hairline),
          ),
          child: const Row(
            children: [
              Icon(
                Icons.mark_email_unread_outlined,
                color: BybitPalette.accentIcon,
                size: 30,
              ),
              SizedBox(width: 14),
              Expanded(
                child: Text(
                  "Can't find it? Check your spam or promotions folder. "
                  'The link expires after a while — you can send a new one.',
                  style: TextStyle(
                    color: Color(0xFFC7C7CC),
                    fontSize: 14,
                    height: 1.4,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 18),
        ..._messages(),
        TextButton(
          onPressed: _busy ? null : _resend,
          child: const Text(
            'Resend verification email',
            style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
          ),
        ),
        TextButton(
          onPressed:
              _busy
                  ? null
                  : () async {
                    await FirebaseAuthService.signOut();
                    _switchMode(_Mode.signIn);
                  },
          child: const Text(
            'Use a different email',
            style: TextStyle(color: BybitPalette.muted),
          ),
        ),
      ],
    );
  }

  List<Widget> _messages() => [
    if (_error != null) ...[
      AuthErrorBanner(_error!),
      const SizedBox(height: 16),
    ],
    if (_info != null) ...[
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: BybitPalette.green.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: BybitPalette.green.withValues(alpha: 0.35),
          ),
        ),
        child: Text(
          _info!,
          style: const TextStyle(color: Colors.white, fontSize: 13.5),
        ),
      ),
      const SizedBox(height: 16),
    ],
  ];

  Widget _modeToggle() {
    Widget tab(String label, _Mode mode) {
      final selected = _mode == mode;
      return Expanded(
        child: GestureDetector(
          onTap: () => _switchMode(mode),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            height: 42,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: selected ? BybitPalette.selected : Colors.transparent,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(
              label,
              style: TextStyle(
                color: selected ? Colors.white : BybitPalette.muted,
                fontWeight: FontWeight.w700,
                fontSize: 14.5,
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: BybitPalette.segment,
        borderRadius: BorderRadius.circular(13),
      ),
      child: Row(
        children: [
          tab('Sign in', _Mode.signIn),
          tab('Create account', _Mode.signUp),
        ],
      ),
    );
  }

  Widget _primaryButton(String label, VoidCallback onTap) {
    return TouchScale(
      onTap: _busy ? null : onTap,
      child: AnimatedOpacity(
        duration: const Duration(milliseconds: 150),
        opacity: _busy ? 0.7 : 1,
        child: Container(
          height: 56,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: BybitPalette.accent,
            borderRadius: BorderRadius.circular(14),
          ),
          child:
              _busy
                  ? const SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.6,
                      color: Colors.white,
                    ),
                  )
                  : Text(
                    label,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 16.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
        ),
      ),
    );
  }
}
