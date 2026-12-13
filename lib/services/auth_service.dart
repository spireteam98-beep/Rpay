import 'package:shared_preferences/shared_preferences.dart';
import 'firebase_auth_service.dart';
import 'push_service.dart';
import 'realtime_service.dart';

class AuthService {
  static const _signedInKey = 'auth_signed_in';
  static const _fullNameKey = 'auth_full_name';
  static const _emailKey = 'auth_email';
  static const _phoneKey = 'auth_phone';
  static const _biometricLockKey = 'auth_biometric_lock';

  /// Set once the user passes the biometric/PIN unlock screen; cleared on
  /// every cold start because it only lives in memory.
  static bool unlockedThisSession = false;

  static late SharedPreferences _prefs;

  static Future<void> init() async {
    _prefs = await SharedPreferences.getInstance();
  }

  /// Shared storage handle for other services (state persistence).
  static SharedPreferences get prefs => _prefs;

  // ── Demo account (sandbox) ─────────────────────────────────────
  // Demo helpers removed — app requires a real backend session or stored account.

  static bool get isSignedIn => _prefs.getBool(_signedInKey) ?? false;

  static String? get storedFullName => _prefs.getString(_fullNameKey);

  static String? get storedEmail => _prefs.getString(_emailKey);

  static String? get storedPhone => _prefs.getString(_phoneKey);

  static bool get hasAccount =>
      _prefs.containsKey(_emailKey) || _prefs.containsKey(_phoneKey);

  static Future<void> registerUser({
    required String fullName,
    required String email,
    required String phoneNumber,
  }) async {
    await _prefs.setString(_fullNameKey, fullName.trim());
    await _prefs.setString(_emailKey, email.trim().toLowerCase());
    await _prefs.setString(_phoneKey, phoneNumber.trim());
    await _prefs.setBool(_signedInKey, false);
  }

  static Future<bool> signInSavedUser() async {
    if (!hasAccount) return false;
    await _prefs.setBool(_signedInKey, true);
    return true;
  }

  static Future<void> signInBackendUser({required String email}) async {
    await _prefs.setString(_emailKey, email.trim().toLowerCase());
    await _prefs.setBool(_signedInKey, true);
  }

  /// Telegram Mini App sign-in has no email — the real name/phone get
  /// filled in right after by KashAppState.syncFromBackend() (GET /auth/me).
  static Future<void> signInTelegramUser() async {
    await _prefs.setBool(_signedInKey, true);
  }

  /// Whether the app asks for Face ID / fingerprint (or the PIN) on launch.
  static bool get biometricLock => _prefs.getBool(_biometricLockKey) ?? false;

  static Future<void> setBiometricLock(bool value) async {
    await _prefs.setBool(_biometricLockKey, value);
  }

  /// Marks onboarding finished after provider sign-in → profile → PIN.
  static Future<void> completeFirebaseSignIn({
    required String fullName,
    required String email,
    required String phoneNumber,
  }) async {
    await _prefs.setString(_fullNameKey, fullName.trim());
    await _prefs.setString(_emailKey, email.trim().toLowerCase());
    await _prefs.setString(_phoneKey, phoneNumber.trim());
    await _prefs.setBool(_signedInKey, true);
    unlockedThisSession = true;
  }

  static Future<void> signOut() async {
    // Unregister this phone from push + clear the icon badge while the
    // session is still valid, then close the live notification stream.
    await PushService.stop().timeout(const Duration(seconds: 5), onTimeout: () {});
    RealtimeService.instance.stop();
    await _prefs.setBool(_signedInKey, false);
    await _prefs.setBool(_biometricLockKey, false);
    unlockedThisSession = false;
    await FirebaseAuthService.signOut();
  }
}
