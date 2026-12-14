import 'dart:ui' show ImageFilter;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../constants/brand.dart';
import '../../constants/features.dart';
import '../../services/api_service.dart';
import '../../services/apple_auth_service.dart';
import '../../services/firebase_auth_service.dart';
import '../../services/google_auth_service.dart';
import '../../widgets/bybit_wallet_ui.dart';
import '../../widgets/kash_widgets.dart';
import '../../widgets/touch_scale.dart';
import 'auth_flow.dart';
import 'email_auth_screen.dart';
import 'auth_ui.dart';
import '../../widgets/brand_logo.dart';
import '../../widgets/fareenn_card.dart';

/// The front door — Google confirms the account through Firebase, then the
/// backend exchanges that token for a session before [AuthFlow] continues.
class WelcomeScreen extends StatefulWidget {
  const WelcomeScreen({super.key});

  @override
  State<WelcomeScreen> createState() => _WelcomeScreenState();
}

class _WelcomeScreenState extends State<WelcomeScreen> {
  bool _busy = false;
  String? _error;
  final _scroll = ScrollController();
  final _offset = ValueNotifier<double>(0);

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() => _offset.value = _scroll.offset);
    if (!FirebaseAuthService.hasOptions) {
      _error = 'Google sign-in is not set up for this platform yet.';
    }
    // Picks up a sign-in that used the full-page redirect fallback.
    WidgetsBinding.instance.addPostFrameCallback((_) => _resumeRedirect());
  }

  /// The landing page at fareenn.com runs the Google popup itself, then
  /// opens the app with `?from=landing`. Handled once per page load so a
  /// later sign-out never signs the user straight back in.
  static bool _landingHandled = false;

  Future<void> _resumeRedirect() async {
    try {
      final token = await GoogleAuthService.completeRedirectSignIn();
      if (token != null && mounted) {
        await _finishWithToken(token);
        return;
      }
    } on GoogleAuthException catch (err) {
      if (mounted) setState(() => _error = err.message);
      return;
    }

    if (!kIsWeb ||
        _landingHandled ||
        Uri.base.queryParameters['from'] != 'landing') {
      return;
    }
    _landingHandled = true;
    if (mounted) setState(() => _busy = true);
    try {
      final token = await GoogleAuthService.currentUserToken();
      if (!mounted) return;
      if (token != null) {
        await _finishWithToken(token);
      } else {
        setState(() => _busy = false);
      }
    } catch (err) {
      debugPrint('[Welcome] Landing sign-in hand-off failed: $err');
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _continueWithGoogle() async {
    if (_busy) return;
    HapticFeedback.lightImpact();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final idToken = await GoogleAuthService.signIn();
      if (idToken == null) {
        // User closed the Google picker (or we switched to redirect).
        if (mounted) setState(() => _busy = false);
        return;
      }
      await _finishWithToken(idToken);
    } on GoogleAuthException catch (err) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = err.message;
        });
      }
    } catch (err) {
      debugPrint('[Welcome] Google sign-in failed: $err');
      if (mounted) {
        setState(() {
          _busy = false;
          _error = 'Google sign-in failed: $err';
        });
      }
    }
  }

  Future<void> _continueWithApple() async {
    if (_busy) return;
    HapticFeedback.lightImpact();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final idToken = await AppleAuthService.signIn();
      if (idToken == null) {
        // User closed the Apple sheet.
        if (mounted) setState(() => _busy = false);
        return;
      }
      await _finishWithToken(idToken);
    } on GoogleAuthException catch (err) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = err.message;
        });
      }
    } catch (err) {
      debugPrint('[Welcome] Apple sign-in failed: $err');
      if (mounted) {
        setState(() {
          _busy = false;
          _error = 'Sign in with Apple failed: $err';
        });
      }
    }
  }

  Future<void> _finishWithToken(String idToken) async {
    if (mounted) {
      setState(() {
        _busy = true;
        _error = null;
      });
    }
    try {
      final result = await ApiService.firebaseLogin(idToken: idToken);
      if (!mounted) return;
      await AuthFlow.afterFirebaseSignIn(
        context,
        result,
        providerDisplayName: FirebaseAuthService.displayName,
      );
      if (mounted) setState(() => _busy = false);
    } on ApiException catch (err) {
      await FirebaseAuthService.signOut();
      if (mounted) {
        setState(() {
          _busy = false;
          _error = err.message;
        });
      }
    } catch (err) {
      debugPrint('[Welcome] Backend sign-in failed: $err');
      await FirebaseAuthService.signOut();
      if (mounted) {
        setState(() {
          _busy = false;
          _error = 'Sign-in failed: $err';
        });
      }
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    _offset.dispose();
    super.dispose();
  }

  void _signIn() {
    if (_busy) return;
    _continueWithGoogle();
  }

  @override
  void setState(VoidCallback fn) {
    final before = _error;
    super.setState(fn);
    final msg = _error;
    if (msg != null && msg != before && mounted) {
      ScaffoldMessenger.maybeOf(context)
        ?..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(msg),
            behavior: SnackBarBehavior.floating,
            backgroundColor: const Color(0xFF2A2A2C),
            duration: const Duration(seconds: 6),
          ),
        );
    }
  }

  static const _tile = Color(0xFF222222);
  static const _soft = Color(0xFFFFE5E5);
  static const _bannerRed = Color(0xFFA30000);

  /// Centres content in a 1120px column with the page gutter.
  Widget _center(Widget child) => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 1160),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20),
        child: child,
      ),
    ),
  );

  /// Fades and lifts a section into place shortly after the page opens.
  Widget _reveal(int order, Widget child) => TweenAnimationBuilder<double>(
    tween: Tween(begin: 0, end: 1),
    duration: Duration(milliseconds: 650 + order * 140),
    curve: Curves.easeOutCubic,
    builder:
        (context, v, child) => Opacity(
          opacity: v,
          child: Transform.translate(
            offset: Offset(0, 46 * (1 - v)),
            child: child,
          ),
        ),
    child: child,
  );

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.of(context).padding.top;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: BybitPalette.bg,
        body: Stack(
          children: [
            SingleChildScrollView(
              controller: _scroll,
              physics: const BouncingScrollPhysics(
                parent: AlwaysScrollableScrollPhysics(),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _header(top),
                  Transform.translate(
                    offset: const Offset(0, -34),
                    child: _sheet(context),
                  ),
                ],
              ),
            ),
            Positioned(top: 0, left: 0, right: 0, child: _navBar(top)),
          ],
        ),
      ),
    );
  }

  Widget _roundButton(IconData icon, String label, {bool ring = false}) {
    return Semantics(
      button: true,
      label: label,
      child: TouchScale(
        onTap: _signIn,
        child: Container(
          width: 46,
          height: 46,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: ring ? Colors.transparent : const Color(0x33000000),
            border: ring ? Border.all(color: Colors.white, width: 2) : null,
          ),
          child: Icon(icon, color: Colors.white, size: 22),
        ),
      ),
    );
  }

  /// Pinned top bar: brand red at rest, frosted glass once scrolled.
  Widget _navBar(double top) {
    return ValueListenableBuilder<double>(
      valueListenable: _offset,
      builder: (context, y, _) {
        final scrolled = y > 8;
        return ClipRect(
          child: BackdropFilter(
            filter: ImageFilter.blur(
              sigmaX: scrolled ? 20 : 0,
              sigmaY: scrolled ? 20 : 0,
            ),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 250),
              padding: EdgeInsets.only(top: top),
              decoration: BoxDecoration(
                color:
                    scrolled
                        ? BybitPalette.accent.withAlpha(200)
                        : BybitPalette.accent,
                border: Border(
                  bottom: BorderSide(
                    color:
                        scrolled
                            ? const Color(0x1FFFFFFF)
                            : const Color(0x00FFFFFF),
                  ),
                ),
              ),
              child: _center(
                SizedBox(
                  height: 66,
                  child: Row(
                    children: [
                      const FareennLogo(height: 34),
                      const Spacer(),
                      _roundButton(
                        Icons.notifications_none_rounded,
                        'Notifications',
                      ),
                      const SizedBox(width: 10),
                      _roundButton(
                        Icons.person_outline_rounded,
                        'Sign in',
                        ring: true,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _header(double top) {
    final wide = MediaQuery.sizeOf(context).width > 700;
    return Container(
      color: BybitPalette.accent,
      child: CustomPaint(
        painter: const FareennDotGrid(),
        child: Padding(
          padding: EdgeInsets.only(top: top + 66 + 22, bottom: 100),
          child: _center(
            ValueListenableBuilder<double>(
              valueListenable: _offset,
              builder:
                  (context, y, child) => Opacity(
                    opacity: (1 - y / 420).clamp(0.0, 1.0).toDouble(),
                    child: Transform.translate(
                      offset: Offset(0, y * 0.28),
                      child: child,
                    ),
                  ),
              child: _reveal(
                0,
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Hello, friend',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: wide ? 64 : 40,
                        fontWeight: FontWeight.w800,
                        letterSpacing: wide ? -2 : -1.2,
                        height: 1.04,
                      ),
                    ),
                    const SizedBox(height: 10),
                    const Text(
                      'Total balance',
                      style: TextStyle(color: _soft, fontSize: 16),
                    ),
                    const SizedBox(height: 2),
                    Row(
                      children: [
                        Text(
                          r'$ ••••••',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: wide ? 54 : 40,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -1,
                          ),
                        ),
                        const SizedBox(width: 12),
                        _roundButton(
                          Icons.visibility_outlined,
                          'Sign in to see your balance',
                        ),
                      ],
                    ),
                    const SizedBox(height: 26),
                    Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 16,
                      runSpacing: 12,
                      children: [
                        TouchScale(
                          onTap: _signIn,
                          child: const SizedBox(
                            height: 48,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  'Log in to your wallet',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 17,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                SizedBox(width: 6),
                                Icon(
                                  Icons.chevron_right_rounded,
                                  color: Colors.white,
                                ),
                              ],
                            ),
                          ),
                        ),
                        TouchScale(
                          onTap: _signIn,
                          child: Container(
                            height: 52,
                            padding: const EdgeInsets.symmetric(horizontal: 26),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(
                                color: Colors.white,
                                width: 2.5,
                              ),
                            ),
                            child: const Center(
                              widthFactor: 1,
                              child: Text(
                                'Open free account',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 17,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _sheet(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        color: BybitPalette.bg,
        borderRadius: BorderRadius.vertical(top: Radius.circular(30)),
        boxShadow: [
          BoxShadow(
            color: Color(0x40000000),
            blurRadius: 30,
            offset: Offset(0, -12),
          ),
        ],
      ),
      padding: EdgeInsets.only(
        top: 30,
        bottom: 40 + MediaQuery.of(context).padding.bottom,
      ),
      child: _center(
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _reveal(1, _quickActions()),
            const SizedBox(height: 44),
            // The Fareenn card banner is Android-only.
            if (cardFeaturesEnabled) ...[
              _reveal(2, _forYou()),
              const SizedBox(height: 48),
            ],
            _reveal(3, _join()),
            const SizedBox(height: 36),
            Center(child: _legal()),
          ],
        ),
      ),
    );
  }

  Widget _quickActions() {
    Widget item(IconData icon, String label) => Expanded(
      child: TouchScale(
        onTap: _signIn,
        child: Column(
          children: [
            Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                color: _tile,
                borderRadius: BorderRadius.circular(20),
              ),
              child: Icon(icon, color: BybitPalette.accentIcon, size: 26),
            ),
            const SizedBox(height: 8),
            Text(
              label,
              style: const TextStyle(
                color: Color(0xFFE5E5E5),
                fontSize: 14,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 540),
      child: Row(
        children: [
          item(Icons.north_east_rounded, 'Send'),
          item(Icons.south_west_rounded, 'Request'),
          item(Icons.phone_iphone_rounded, 'Top up'),
          item(Icons.receipt_long_rounded, 'Pay bills'),
        ],
      ),
    );
  }

  Widget _forYou() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'For you',
          style: TextStyle(
            color: Colors.white,
            fontSize: 30,
            fontWeight: FontWeight.w800,
            letterSpacing: -0.6,
          ),
        ),
        const SizedBox(height: 16),
        LayoutBuilder(
          builder: (context, cons) {
            final w = cons.maxWidth;
            final wide = w > 760;
            final pitch = Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Globally Friend Digital Banking',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: wide ? 46 : 30,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.8,
                    height: 1.1,
                  ),
                ),
                const SizedBox(height: 14),
                const Text(
                  'Your Fareenn card, ready to spend wherever you are.',
                  style: TextStyle(color: _soft, fontSize: 16, height: 1.45),
                ),
                const SizedBox(height: 22),
                TouchScale(
                  onTap: _signIn,
                  child: Container(
                    height: 54,
                    width: wide ? null : double.infinity,
                    padding: const EdgeInsets.symmetric(horizontal: 28),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(14),
                      boxShadow: const [
                        BoxShadow(
                          color: Color(0x66000000),
                          blurRadius: 24,
                          spreadRadius: -10,
                          offset: Offset(0, 10),
                        ),
                      ],
                    ),
                    child: const Center(
                      widthFactor: 1,
                      child: Text(
                        'Get Your Card',
                        style: TextStyle(
                          color: _bannerRed,
                          fontSize: 17,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            );
            final card = Center(
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: wide ? 520 : 420),
                child: const TiltCard(child: FareennCard()),
              ),
            );
            final orb = wide ? 720.0 : w * 1.1;
            return ClipRRect(
              borderRadius: BorderRadius.circular(26),
              child: Container(
                color: _bannerRed,
                child: Stack(
                  children: [
                    Positioned(
                      right: -w * 0.16,
                      top: wide ? -orb * 0.3 : null,
                      bottom: wide ? null : -orb * 0.28,
                      width: orb,
                      height: orb,
                      child: const DecoratedBox(
                        decoration: BoxDecoration(
                          color: BybitPalette.accent,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                    Padding(
                      padding: EdgeInsets.all(wide ? 56 : 24),
                      child:
                          wide
                              ? Row(
                                children: [
                                  Expanded(child: pitch),
                                  const SizedBox(width: 32),
                                  Expanded(child: card),
                                ],
                              )
                              : Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  pitch,
                                  const SizedBox(height: 40),
                                  card,
                                  const SizedBox(height: 16),
                                ],
                              ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ],
    );
  }

  Widget _join() {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Column(
          children: [
            const Text(
              'Join Fareenn in seconds',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: Colors.white,
                fontSize: 26,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.4,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              AppleAuthService.isAvailable
                  ? 'Sign in or create your account with Apple, Google or '
                      "email. New here? We'll set up your profile, PIN and "
                      'Face ID next.'
                  : 'Sign in or create your account with Google or email. '
                      "New here? We'll set up your profile, PIN and Face ID "
                      'next.',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: BybitPalette.muted,
                fontSize: 14.5,
                height: 1.4,
              ),
            ),
            const SizedBox(height: 20),
            if (_error != null) ...[
              AuthErrorBanner(_error!),
              const SizedBox(height: 14),
            ],
            if (AppleAuthService.isAvailable) ...[
              _appleButton(),
              const SizedBox(height: 12),
            ],
            _googleButton(),
            const SizedBox(height: 12),
            _emailButton(),
            const SizedBox(height: 4),
            Center(
              child: TextButton(
                onPressed: _busy ? null : () => _openEmail(signUp: true),
                child: const Text.rich(
                  TextSpan(
                    text: 'New to Fareenn? ',
                    style: TextStyle(color: BybitPalette.muted, fontSize: 14),
                    children: [
                      TextSpan(
                        text: 'Create an account with email',
                        style: TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w700,
                          decoration: TextDecoration.underline,
                          decorationColor: Colors.white54,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _openEmail({bool signUp = false}) {
    HapticFeedback.lightImpact();
    Navigator.of(
      context,
    ).push(kashRoute(EmailAuthScreen(startWithSignUp: signUp)));
  }

  /// Outlined "Continue with email" — any address (Gmail, iCloud, ...).
  Widget _emailButton() {
    return TouchScale(
      onTap: _busy ? null : _openEmail,
      child: AnimatedOpacity(
        duration: const Duration(milliseconds: 150),
        opacity: _busy ? 0.7 : 1,
        child: Container(
          height: 56,
          decoration: BoxDecoration(
            color: BybitPalette.surface,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: Colors.white24),
          ),
          child: const Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.mail_outline_rounded, color: Colors.white, size: 22),
              SizedBox(width: 12),
              Text(
                'Continue with email',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 16.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Apple's standard black "Sign in with Apple" style button.
  Widget _appleButton() {
    return TouchScale(
      onTap: _busy ? null : _continueWithApple,
      child: AnimatedOpacity(
        duration: const Duration(milliseconds: 150),
        opacity: _busy ? 0.7 : 1,
        child: Container(
          height: 56,
          decoration: BoxDecoration(
            color: Colors.black,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: Colors.white24),
          ),
          child: const Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.apple, color: Colors.white, size: 26),
              SizedBox(width: 10),
              Text(
                'Sign in with Apple',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 16.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _googleButton() {
    return TouchScale(
      onTap: _busy ? null : _continueWithGoogle,
      child: AnimatedOpacity(
        duration: const Duration(milliseconds: 150),
        opacity: _busy ? 0.7 : 1,
        child: Container(
          height: 56,
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (_busy)
                const SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.6,
                    color: BybitPalette.accent,
                  ),
                )
              else
                const GoogleGLogo(size: 22),
              const SizedBox(width: 12),
              Text(
                _busy ? 'Signing in…' : 'Continue with Google',
                style: const TextStyle(
                  color: Color(0xFF1F1F1F),
                  fontSize: 16.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _legal() {
    const linkStyle = TextStyle(
      color: Color(0xFFC7C7CC),
      fontSize: 12.5,
      decoration: TextDecoration.underline,
      decorationColor: Color(0xFFC7C7CC),
    );
    return Column(
      children: [
        const Text(
          'By continuing you agree to our',
          textAlign: TextAlign.center,
          style: TextStyle(color: BybitPalette.muted, fontSize: 12.5),
        ),
        const SizedBox(height: 4),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 14,
          runSpacing: 6,
          children: [
            GestureDetector(
              onTap: () => _open('/terms'),
              child: const Text('Terms', style: linkStyle),
            ),
            GestureDetector(
              onTap: () => _open('/privacy'),
              child: const Text('Privacy Policy', style: linkStyle),
            ),
            GestureDetector(
              onTap: () => _open('/support'),
              child: const Text('Support', style: linkStyle),
            ),
          ],
        ),
      ],
    );
  }

  Future<void> _open(String path) async {
    final uri = Uri.parse(kIsWeb ? path : '$kBrandWebsiteUrl$path');
    await launchUrl(uri, webOnlyWindowName: '_blank');
  }
}
