import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/services.dart';

import 'nfc_service.dart';
import 'tap_pay_models.dart';

/// Phone-to-phone tap to pay over NFC (see tap_pay_models.dart).
class TapPayService {
  static const _hce = MethodChannel('fareenn/tap_hce');

  /// This phone can pay by tapping a merchant phone.
  static bool get supported => Platform.isIOS || Platform.isAndroid;

  /// This phone can take tap payments (act as the NFC tag): Android only.
  static bool get canTakePayments => Platform.isAndroid;

  // ── Merchant: this phone becomes the tag ─────────────────────────

  static Future<void> advertise(String code) async {
    if (!canTakePayments) {
      throw const TapPayException(
        'Taking tap payments needs an Android phone with NFC. '
        'Ask the customer to scan your QR code instead.',
      );
    }
    try {
      await _hce.invokeMethod<void>('start', {'url': tapLinkFor(code)});
    } on PlatformException catch (e) {
      throw TapPayException(
        e.message ?? 'Could not start the tap payment. Try again.',
      );
    } on MissingPluginException {
      throw const TapPayException('Update Fareenn to take tap payments.');
    }
  }

  static Future<void> stopAdvertising() async {
    if (!canTakePayments) return;
    try {
      await _hce.invokeMethod<void>('stop');
    } catch (_) {}
  }

  // ── Customer: read the merchant phone held against this one ──────

  /// The session code of the Fareenn merchant phone being touched.
  static Future<String> findMerchant({
    Duration timeout = const Duration(seconds: 60),
  }) async {
    final String link;
    try {
      link = await NfcService.readLink(
        prompt: Platform.isIOS
            ? "Hold the top of your iPhone against the merchant's phone."
            : "Hold your phone against the merchant's phone.",
        done: 'Merchant found',
        timeout: timeout,
      );
    } on NfcException catch (e) {
      throw TapPayException(
        e.message == 'No card detected. Try again.'
            ? "No merchant phone found. Hold the phones back to back and try again."
            : e.message == 'Card reading was cancelled.'
            ? 'Cancelled.'
            : e.message,
      );
    }
    final code = tapCodeFrom(link);
    if (code == null) {
      throw const TapPayException(
        "That isn't a Fareenn merchant phone. Ask the merchant to start the "
        'payment on their phone, then tap again.',
      );
    }
    return code;
  }

  static Future<void> stopScan() async => NfcService.stop();
}
