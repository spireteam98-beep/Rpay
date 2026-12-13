import 'dart:async';

import 'package:app_badge_plus/app_badge_plus.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';

import 'api_service.dart';
import 'firebase_auth_service.dart';
import 'realtime_service.dart';

/// Phone push notifications (Firebase Cloud Messaging) and the red unread
/// number on the Fareenn app icon.
///
/// * [start] (after sign-in): asks permission, registers this device's push
///   token with the backend (POST /social/push-token) and keeps it fresh.
/// * While the app is open the icon badge follows [RealtimeService]'s
///   unread notifications + messages; while it is closed, each push from the
///   backend carries the same count, so iOS updates the icon itself.
/// * [stop] (sign-out): unregisters the device and clears the badge.
class PushService {
  PushService._();

  static bool _started = false;
  static String? _token;
  static StreamSubscription<String>? _refreshSub;

  static bool get _supported =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.android);

  static String get _platform =>
      defaultTargetPlatform == TargetPlatform.iOS ? 'ios' : 'android';

  static Future<void> start() async {
    if (!_supported || _started) return;
    _started = true;
    RealtimeService.instance.addListener(_syncBadge);
    try {
      await FirebaseAuthService.ensureInitialized();
      if (!FirebaseAuthService.isConfigured) return;
      final messaging = FirebaseMessaging.instance;
      final settings = await messaging.requestPermission(
        alert: true,
        badge: true,
        sound: true,
      );
      if (settings.authorizationStatus == AuthorizationStatus.denied) return;

      // In the foreground the in-app inbox already shows new items live,
      // so only update the icon badge (no duplicate banner).
      await messaging.setForegroundNotificationPresentationOptions(
        alert: false,
        badge: true,
        sound: false,
      );

      // iOS hands out an FCM token only once the APNs token has arrived.
      if (defaultTargetPlatform == TargetPlatform.iOS) {
        for (var i = 0; i < 10; i++) {
          if (await messaging.getAPNSToken() != null) break;
          await Future.delayed(const Duration(seconds: 1));
        }
      }
      final token = await messaging.getToken();
      if (token != null) await _register(token);
      _refreshSub ??= messaging.onTokenRefresh.listen(_register);
    } catch (e) {
      debugPrint('[Push] setup failed: $e');
    }
  }

  static Future<void> _register(String token) async {
    _token = token;
    await ApiService.registerPushToken(token, _platform);
  }

  static void _syncBadge() {
    final rt = RealtimeService.instance;
    setBadge(rt.unreadNotifications + rt.unreadMessages);
  }

  /// Sets the number on the app icon (0 clears it).
  static Future<void> setBadge(int count) async {
    if (!_supported) return;
    try {
      if (await AppBadgePlus.isSupported()) {
        await AppBadgePlus.updateBadge(count < 0 ? 0 : count);
      }
    } catch (_) {/* launcher without badge support */}
  }

  /// Call on sign-out, while the session is still valid.
  static Future<void> stop() async {
    if (!_supported) return;
    RealtimeService.instance.removeListener(_syncBadge);
    _started = false;
    await _refreshSub?.cancel();
    _refreshSub = null;
    final token = _token;
    _token = null;
    if (token != null) await ApiService.unregisterPushToken(token);
    try {
      await FirebaseMessaging.instance.deleteToken();
    } catch (_) {}
    await setBadge(0);
  }
}
