import 'tap_pay_models.dart';

/// Web build: phone-to-phone tap needs the native Bluetooth stack.
class TapPayService {
  static bool get supported => false;

  static Future<void> advertise(String code) async =>
      throw const TapPayException('Tap to pay needs the Fareenn phone app.');

  static Future<void> stopAdvertising() async {}

  static Future<String> findMerchant({
    Duration timeout = const Duration(seconds: 60),
  }) async =>
      throw const TapPayException('Tap to pay needs the Fareenn phone app.');

  static Future<void> stopScan() async {}
}
