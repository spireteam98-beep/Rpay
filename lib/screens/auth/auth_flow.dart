import 'package:material_ui/material_ui.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../services/api_service.dart';
import '../../services/auth_service.dart';
import '../../services/biometric_service.dart';
import '../../state/kash_app_state.dart';
import '../../widgets/kash_widgets.dart';
import 'agent_code_screen.dart';
import 'biometric_setup_screen.dart';
import 'contact_details_screen.dart';
import 'pin_setup_screen.dart';
import 'profile_setup_screen.dart';

/// What's known about the user while they move through onboarding.
class OnboardingData {
  String firstName;
  String lastName;
  String email;
  String phone;

  OnboardingData({
    required this.firstName,
    required this.lastName,
    required this.email,
    required this.phone,
  });

  String get fullName => '$firstName $lastName'.trim();
}

/// The provider sign-in onboarding sequence:
///   1. Continue with Apple on iOS or Google elsewhere (WelcomeScreen)
///   1b. Name, mobile number and real email      (new sign-ups only)
///   2. Identity (KYC) — name, phone, gender, address, ID document
///                                                (new users only)
///   3. Agent short code — optional, skippable    (new users only)
///   4. 4-digit PIN                               (if none set yet)
///   5. Face ID / fingerprint                     (if the device has it)
/// Each step calls back here to decide what comes next, so returning users
/// skip anything they've already done.
class AuthFlow {
  static const totalSteps = 12;

  /// Called right after the backend accepted a Firebase provider sign-in.
  static Future<void> afterFirebaseSignIn(
    BuildContext context,
    FirebaseSignInResult result, {
    String? providerDisplayName,
  }) async {
    var first = result.firstName;
    var last = result.lastName;
    if (first.isEmpty && last.isEmpty) {
      final source =
          (providerDisplayName?.trim().isNotEmpty ?? false)
              ? providerDisplayName!.trim()
              : result.fullName;
      final parts = source.split(RegExp(r'\s+')).where((p) => p.isNotEmpty);
      first = parts.isNotEmpty ? parts.first : '';
      last = parts.length > 1 ? parts.skip(1).join(' ') : '';
    }

    final data = OnboardingData(
      firstName: first,
      lastName: last,
      email: result.email,
      phone: result.phone,
    );

    if (result.needsContact) {
      Navigator.of(context).push(
        kashRoute(
          ContactDetailsScreen(
            data: data,
            profileComplete: result.profileComplete,
            hasPin: result.hasPin,
          ),
        ),
      );
      return;
    }
    await afterContact(context, data, result.profileComplete, result.hasPin);
  }

  /// After the contact step (or straight away when it was done before):
  /// identity check if still due, then PIN, then Face ID.
  static Future<void> afterContact(
    BuildContext context,
    OnboardingData data,
    bool profileComplete,
    bool hasPin,
  ) async {
    if (!profileComplete) {
      Navigator.of(context).push(kashRoute(ProfileSetupScreen(data: data)));
      return;
    }
    if (!hasPin) {
      Navigator.of(context).push(kashRoute(PinSetupScreen(data: data)));
      return;
    }
    context.read<KashAppState>().markPinSet();
    await afterPin(context, data);
  }

  /// Called once the identity details are saved: offer the optional
  /// agent-code step.
  static void afterProfile(BuildContext context, OnboardingData data) {
    Navigator.of(context).push(kashRoute(AgentCodeScreen(data: data)));
  }

  /// Called after the agent code is linked or skipped.
  static void afterAgent(BuildContext context, OnboardingData data) {
    Navigator.of(context).push(kashRoute(PinSetupScreen(data: data)));
  }

  /// Called once a PIN exists. Offers biometrics when the device has them
  /// and they aren't already on; otherwise finishes.
  static Future<void> afterPin(
    BuildContext context,
    OnboardingData data,
  ) async {
    final support = await BiometricService.check();
    if (!context.mounted) return;
    if (support.available && !AuthService.biometricLock) {
      Navigator.of(
        context,
      ).push(kashRoute(BiometricSetupScreen(data: data, support: support)));
      return;
    }
    await finish(context, data);
  }

  /// Marks the user signed in and lands them on the wallet.
  static Future<void> finish(BuildContext context, OnboardingData data) async {
    final appState = context.read<KashAppState>();
    appState.completeSignup(
      fullName: data.fullName,
      phoneNumber: data.phone,
      email: data.email,
    );
    await AuthService.completeFirebaseSignIn(
      fullName: data.fullName,
      email: data.email,
      phoneNumber: data.phone,
    );
    // MainNavigation syncs balances as soon as it mounts — no second call.
    if (!context.mounted) return;
    GoRouter.of(context).go('/home');
  }
}
