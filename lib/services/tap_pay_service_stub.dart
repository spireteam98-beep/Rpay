import 'tap_pay_models.dart';

/// Web build: phone-to-phone tap needs the phone app's NFC.
class TapPayService {
  static bool get supported => false;

  static bool get canTakePayments => false;

  static Future<void> advertise(String code) async =>
      throw const TapPayException('Tap to pay needs the Fareenn phone app.');

  static Future<void> stopAdvertising() async {}

  static Future<String> findMerchant({
    Duration timeout = const Duration(seconds: 60),
  }) async =>
      throw const TapPayException('Tap to pay needs the Fareenn phone app.');

  static Future<void> stopScan() async {}
}
