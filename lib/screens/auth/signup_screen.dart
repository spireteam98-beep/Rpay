import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import '../../services/api_service.dart';
import '../../constants/app_theme.dart';
import '../../widgets/ui/fareenn_glow_button.dart';
import '../../widgets/ui/fareenn_glass_input.dart';
import '../../widgets/ui/fareenn_glass_card.dart';
import '../../widgets/ui/fareenn_background_glow.dart';
import '../../widgets/touch_scale.dart';

/// Frictionless onboarding: Collects only the email address, then sends a code
/// and routes to the verification screen.
class SignupScreen extends StatefulWidget {
  const SignupScreen({super.key});

  @override
  State<SignupScreen> createState() => _SignupScreenState();
}

class _SignupScreenState extends State<SignupScreen> {
  final TextEditingController _emailController = TextEditingController();
  bool _submitting = false;

  @override
  void dispose() {
    _emailController.dispose();
    super.dispose();
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _handleSubmit() async {
    final email = _emailController.text.trim().toLowerCase();
    if (!RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$').hasMatch(email)) {
      _showMessage('Enter a valid email address.');
      return;
    }

    setState(() => _submitting = true);

    try {
      await ApiService.requestLoginOtp(email: email);
      if (!mounted) return;
      context.push('/email_verify?email=${Uri.encodeComponent(email)}');
    } catch (err) {
      if (!mounted) return;
      _showMessage(err.toString());
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        leading: IconButton(
          icon: Icon(Icons.adaptive.arrow_back, color: Colors.white),
          onPressed: () => Navigator.of(context).maybePop(),
        ),
      ),
      extendBodyBehindAppBar: true,
      body: FareennBackgroundGlow(
        child: SafeArea(
          child: SingleChildScrollView(
            physics: const BouncingScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(24, 24, 24, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _questionHeading(
                  "What's your email?",
                  'Enter your email to get started. You can complete your profile later in the app.',
                ),
                FareennGlassCard(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('Email address', style: TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w600)),
                      const SizedBox(height: 8),
                      FareennGlassInput(
                        hintText: 'you@example.com',
                        prefixIcon: Icons.alternate_email_rounded,
                        keyboardType: TextInputType.emailAddress,
                        controller: _emailController,
                      ),
                      const SizedBox(height: 28),
                      FareennGlowButton(
                        label: _submitting ? 'Sending code…' : 'Get Code',
                        isLoading: _submitting,
                        onPressed: _submitting ? null : _handleSubmit,
                        icon: Icons.arrow_forward_rounded,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                Center(
                  child: TouchScale(
                    onTap: () => context.push('/login'),
                    child: RichText(
                      text: TextSpan(
                        style: TextStyle(fontSize: 14, color: AppTheme.textGrey),
                        children: [
                          const TextSpan(text: 'Already have an account? '),
                          TextSpan(
                            text: 'Log in',
                            style: TextStyle(
                              color: AppTheme.primaryColor,
                              fontWeight: FontWeight.w800,
                              decoration: TextDecoration.underline,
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
        ),
      ),
    );
  }

  Widget _questionHeading(String question, String subtitle) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            question,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 36,
              fontWeight: FontWeight.w900,
              fontFamily: 'Space Grotesk',
              letterSpacing: -1.0,
              height: 1.1,
            ),
          ),
          const SizedBox(height: 12),
          Text(
            subtitle,
            style: TextStyle(color: AppTheme.textGrey, fontSize: 16),
          ),
        ],
      ),
    );
  }
}
