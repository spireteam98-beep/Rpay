import 'package:firebase_auth/firebase_auth.dart';

import 'firebase_auth_service.dart';
import 'google_auth_service.dart' show GoogleAuthException;

/// What happened after an email + password attempt.
enum EmailAuthStatus {
  /// Email is verified: [EmailAuthResult.idToken] is ready for
  /// POST /auth/firebase.
  signedIn,

  /// The account exists but the address isn't confirmed yet; a
  /// verification link has been emailed.
  needsVerification,

  /// Firebase has no matching account (or the password didn't match) —
  /// the caller can try the backend's own password login, which older
  /// accounts and App Review's demo accounts still use.
  notFound,
}

class EmailAuthResult {
  final EmailAuthStatus status;
  final String? idToken;
  const EmailAuthResult(this.status, [this.idToken]);
}

/// Email + password accounts through Firebase Authentication.
///
/// Works like Apple and Google: once Firebase confirms the account (and
/// the email address is verified), its ID token goes to POST /auth/firebase
/// (provider `password`), which signs the user in or creates their wallet
/// account and returns the same onboarding state. Firebase sends the
/// verification and password-reset emails.
class EmailAuthService {
  static FirebaseAuth get _auth => FirebaseAuth.instance;

  static Future<void> _ready() async {
    if (!FirebaseAuthService.isConfigured) {
      await FirebaseAuthService.ensureInitialized();
    }
    if (!FirebaseAuthService.isConfigured) {
      throw const GoogleAuthException(
        'Email sign-in is not set up yet. Please try again later.',
      );
    }
  }

  /// Creates the account and emails a verification link.
  static Future<void> signUp({
    required String email,
    required String password,
  }) async {
    await _ready();
    try {
      final cred = await _auth.createUserWithEmailAndPassword(
        email: email,
        password: password,
      );
      await cred.user?.sendEmailVerification();
    } on FirebaseAuthException catch (err) {
      throw GoogleAuthException(_message(err));
    }
  }

  /// Signs in. Unverified accounts get a fresh verification email.
  static Future<EmailAuthResult> signIn({
    required String email,
    required String password,
  }) async {
    await _ready();
    try {
      final cred = await _auth.signInWithEmailAndPassword(
        email: email,
        password: password,
      );
      return _resultFor(cred.user, sendIfUnverified: true);
    } on FirebaseAuthException catch (err) {
      const notFound = {
        'user-not-found',
        'wrong-password',
        'invalid-credential',
        'invalid-login-credentials',
      };
      if (notFound.contains(err.code)) {
        return const EmailAuthResult(EmailAuthStatus.notFound);
      }
      throw GoogleAuthException(_message(err));
    }
  }

  /// After the user taps the link in their inbox: reloads the account and
  /// returns its token once the address shows as verified.
  static Future<EmailAuthResult> checkVerified() async {
    await _ready();
    final user = _auth.currentUser;
    if (user == null) {
      throw const GoogleAuthException(
        'Your session expired. Sign in again to continue.',
      );
    }
    await user.reload();
    return _resultFor(_auth.currentUser, sendIfUnverified: false);
  }

  static Future<void> resendVerification() async {
    await _ready();
    try {
      await _auth.currentUser?.sendEmailVerification();
    } on FirebaseAuthException catch (err) {
      throw GoogleAuthException(_message(err));
    }
  }

  static Future<void> sendPasswordReset(String email) async {
    await _ready();
    try {
      await _auth.sendPasswordResetEmail(email: email);
    } on FirebaseAuthException catch (err) {
      throw GoogleAuthException(_message(err));
    }
  }

  static Future<EmailAuthResult> _resultFor(
    User? user, {
    required bool sendIfUnverified,
  }) async {
    if (user == null) return const EmailAuthResult(EmailAuthStatus.notFound);
    if (!user.emailVerified) {
      if (sendIfUnverified) {
        try {
          await user.sendEmailVerification();
        } on FirebaseAuthException catch (_) {
          // Usually "too-many-requests" — an earlier link is still valid.
        }
      }
      return const EmailAuthResult(EmailAuthStatus.needsVerification);
    }
    final token = await user.getIdToken(true);
    if (token == null || token.isEmpty) {
      throw const GoogleAuthException('Sign-in failed. Please try again.');
    }
    return EmailAuthResult(EmailAuthStatus.signedIn, token);
  }

  static String _message(FirebaseAuthException err) {
    switch (err.code) {
      case 'email-already-in-use':
        return 'An account with this email already exists. Sign in instead '
            '(or use Continue with Google/Apple if you signed up that way).';
      case 'invalid-email':
        return 'Enter a valid email address.';
      case 'weak-password':
        return 'Choose a stronger password (at least 8 characters).';
      case 'too-many-requests':
        return 'Too many attempts. Wait a minute and try again.';
      case 'network-request-failed':
        return 'No connection. Check your internet and try again.';
      case 'user-disabled':
        return 'This account has been disabled. Contact support.';
      case 'operation-not-allowed':
        return 'Email sign-in is turned off for this Firebase project.';
      default:
        return '${err.message ?? 'Email sign-in failed.'} (${err.code})';
    }
  }
}
