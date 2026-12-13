import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';

import 'firebase_auth_service.dart';
import 'google_auth_service.dart' show GoogleAuthException;

/// Sign in with Apple through Firebase Authentication (iOS only).
///
/// Works exactly like Google sign-in: Firebase confirms the Apple ID and
/// returns a Firebase ID token, which the backend verifies at
/// POST /auth/firebase (it already accepts the `apple.com` provider) and
/// swaps for the app's own session.
class AppleAuthService {
  /// Shown on iPhone and iPad builds only.
  static bool get isAvailable =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  /// Opens the Apple sign-in sheet. Returns a fresh Firebase ID token, or
  /// null if the user closed the sheet.
  static Future<String?> signIn() async {
    if (!FirebaseAuthService.isConfigured) {
      await FirebaseAuthService.ensureInitialized();
    }
    if (!FirebaseAuthService.isConfigured) {
      throw const GoogleAuthException(
        'Sign in with Apple is not set up yet. Please try again later.',
      );
    }

    final provider = AppleAuthProvider()
      ..addScope('email')
      ..addScope('name');

    try {
      final credential =
          await FirebaseAuth.instance.signInWithProvider(provider);
      final token = await credential.user?.getIdToken(true);
      if (token == null || token.isEmpty) {
        throw const GoogleAuthException(
          'Apple did not return an account. Please try again.',
        );
      }
      return token;
    } on FirebaseAuthException catch (err) {
      final code = err.code.toLowerCase();
      if (code.contains('cancel') || code == 'web-context-canceled') {
        return null;
      }
      if (code == 'operation-not-allowed') {
        throw const GoogleAuthException(
          'Sign in with Apple is turned off for this Firebase project. Enable '
          'it in Firebase console → Authentication → Sign-in method → Apple.',
        );
      }
      if (code == 'network-request-failed') {
        throw const GoogleAuthException(
          'No connection. Check your internet and try again.',
        );
      }
      if (code == 'account-exists-with-different-credential') {
        throw const GoogleAuthException(
          'This email is already used with another sign-in method.',
        );
      }
      throw GoogleAuthException(
        '${err.message ?? 'Sign in with Apple failed.'} (${err.code})',
      );
    }
  }
}
