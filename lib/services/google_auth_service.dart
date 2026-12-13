import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';

import 'firebase_auth_service.dart';

class GoogleAuthException implements Exception {
  final String message;
  const GoogleAuthException(this.message);

  @override
  String toString() => message;
}

/// Google sign-in through Firebase Authentication.
///
/// Firebase only proves *who* the user is; the app's real session is still
/// the backend JWT. After Google confirms the account, [signIn] returns a
/// Firebase ID token that the backend verifies (POST /auth/firebase) and
/// swaps for that JWT.
class GoogleAuthService {
  /// True once Firebase initialised with real (non-placeholder) options.
  static bool get isConfigured => FirebaseAuthService.isConfigured;

  /// True when this platform has real Firebase options (even if the
  /// background init hasn't finished yet).
  static bool get hasOptions => FirebaseAuthService.hasOptions;

  /// Starts Firebase in the background without delaying the first frame.
  /// [signIn] waits for it only when the user actually taps Google.
  static void warmUp() {
    unawaited(FirebaseAuthService.warmUp());
  }

  static Future<void> init() => FirebaseAuthService.init();

  /// Opens the Google account picker. Returns a fresh Firebase ID token,
  /// or null if the user closed the picker.
  static Future<String?> signIn() => _signInWith(
    GoogleAuthProvider()
      ..addScope('email')
      ..addScope('profile')
      ..setCustomParameters({'prompt': 'select_account'}),
    'Google',
  );

  /// Sign in with Apple. On iOS firebase_auth uses Apple's native
  /// sheet (needs the "Sign in with Apple" entitlement); on web it opens
  /// Apple's popup (needs the Services ID configured in Firebase).
  static Future<String?> signInWithApple() => _signInWith(
    AppleAuthProvider()
      ..addScope('email')
      ..addScope('name'),
    'Apple',
  );

  /// True where the Apple button should show: iOS always, the
  /// web build only when built with --dart-define=APPLE_SIGN_IN_WEB=true
  /// (after the Apple Services ID + key are set in Firebase).
  static bool get appleAvailable {
    if (kIsWeb) return const bool.fromEnvironment('APPLE_SIGN_IN_WEB');
    return defaultTargetPlatform == TargetPlatform.iOS;
  }

  static Future<String?> _signInWith(AuthProvider provider, String label) async {
    // Only wait for Firebase when it isn't up yet. Any await before the
    // popup opens can cost the browser's "user tapped" permission, and
    // Safari/iOS then blocks the sign-in window outright.
    if (!isConfigured) await FirebaseAuthService.ensureInitialized();
    if (!isConfigured) {
      throw GoogleAuthException(
        '$label sign-in is not set up yet. Please try again later.',
      );
    }

    try {
      final UserCredential credential =
          kIsWeb
              ? await FirebaseAuth.instance.signInWithPopup(provider)
              : await FirebaseAuth.instance.signInWithProvider(provider);
      final token = await credential.user?.getIdToken(true);
      if (token == null || token.isEmpty) {
        throw GoogleAuthException(
          '$label did not return an account. Please try again.',
        );
      }
      return token;
    } on FirebaseAuthException catch (err) {
      const cancelled = {
        'popup-closed-by-user',
        'cancelled-popup-request',
        'web-context-canceled',
        'web-context-cancelled',
        'canceled',
        'cancelled',
        'user-cancelled',
      };
      if (cancelled.contains(err.code)) {
        throw GoogleAuthException(
          'The $label window closed before sign-in finished. '
          'Try again (${err.code}).',
        );
      }
      if (kIsWeb &&
          (err.code == 'popup-blocked' ||
              err.code == 'operation-not-supported-in-this-environment')) {
        // Fall back to a full-page redirect; the result is picked up by
        // [completeRedirectSignIn] when the app reloads.
        await FirebaseAuth.instance.signInWithRedirect(provider);
        return null;
      }
      if (err.code == 'unauthorized-domain') {
        throw GoogleAuthException(
          'This web address is not allowed for $label sign-in. Add '
          '"${Uri.base.host}" in Firebase console → Authentication → '
          'Settings → Authorized domains.',
        );
      }
      if (err.code == 'operation-not-allowed') {
        throw GoogleAuthException(
          '$label sign-in is turned off for this Firebase project. Enable it '
          'in Firebase console → Authentication → Sign-in method → $label.',
        );
      }
      if (err.code == 'network-request-failed') {
        throw const GoogleAuthException(
          'No connection. Check your internet and try again.',
        );
      }
      if (err.code == 'account-exists-with-different-credential') {
        throw const GoogleAuthException(
          'This email is already used with another sign-in method.',
        );
      }
      throw GoogleAuthException(
        '${err.message ?? '$label sign-in failed.'} (${err.code})',
      );
    }
  }

  /// Web only: finishes a sign-in that went through the redirect fallback.
  /// Returns a Firebase ID token, or null if there was no pending redirect.
  static Future<String?> completeRedirectSignIn() async {
    if (!kIsWeb) return null;
    await FirebaseAuthService.ensureInitialized();
    if (!isConfigured) return null;
    try {
      final result = await FirebaseAuth.instance.getRedirectResult();
      return await result.user?.getIdToken(true);
    } on FirebaseAuthException catch (err) {
      throw GoogleAuthException(
        '${err.message ?? 'Google sign-in failed.'} (${err.code})',
      );
    }
  }

  /// Web: ID token for a Google account already signed in to Firebase on
  /// this site (for example by the landing page's own Google button).
  /// Returns null when nobody is signed in.
  static Future<String?> currentUserToken() async {
    await FirebaseAuthService.ensureInitialized();
    if (!isConfigured) return null;
    final auth = FirebaseAuth.instance;
    final user = auth.currentUser ?? await auth.authStateChanges().first;
    return user?.getIdToken(true);
  }

  /// Google display name of the signed-in Firebase user, if any — used to
  /// prefill first/last name on the profile step.
  static String? get displayName => FirebaseAuthService.displayName;

  static Future<void> signOut() async {
    await FirebaseAuthService.signOut();
  }
}
