import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';

import '../firebase_options.dart';

/// Shared Firebase setup and user-session helpers for identity providers.
class FirebaseAuthService {
  static bool _ready = false;
  static Future<void>? _initFuture;

  static bool get isConfigured => _ready;

  static bool get hasOptions =>
      !DefaultFirebaseOptions.currentPlatform.apiKey.startsWith('REPLACE_');

  static Future<void> warmUp() {
    return _initFuture ??= init();
  }

  static Future<void> ensureInitialized() {
    return _initFuture ??= init();
  }

  static Future<void> init() async {
    final options = DefaultFirebaseOptions.currentPlatform;
    if (options.apiKey.startsWith('REPLACE_')) {
      debugPrint(
        '[FirebaseAuth] firebase_options.dart contains placeholder values.',
      );
      return;
    }

    try {
      if (Firebase.apps.isEmpty) {
        await Firebase.initializeApp(options: options);
      }
      _ready = true;
    } catch (error) {
      debugPrint('[FirebaseAuth] Initialization failed: $error');
    }
  }

  static String? get displayName =>
      _ready ? FirebaseAuth.instance.currentUser?.displayName : null;

  static Future<void> signOut() async {
    if (_initFuture != null) await _initFuture;
    if (!_ready) return;
    try {
      await FirebaseAuth.instance.signOut();
    } catch (_) {
      // The Firebase session may already be signed out.
    }
  }
}
