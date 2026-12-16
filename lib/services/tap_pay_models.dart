/// Phone-to-phone tap to pay over NFC.
///
/// The merchant's Android phone answers as an NFC tag (TapHceService.kt)
/// holding one link with the one-time session code. The customer's phone
/// (iPhone or Android) reads that link with Tap to pay, shows who is asking
/// and how much, asks for the PIN and pays that session through the server.
///
/// iPhones can read NFC tags but cannot act as one for other apps, so only
/// Android phones take tap payments; any phone can pay.
///
/// (Until build 11 this used Bluetooth advertising. That made iPhones ask
/// for Bluetooth at launch, so it was replaced by NFC.)
const tapLinkHost = 'fareenn.com';

String tapLinkFor(String code) =>
    Uri.https(tapLinkHost, '/app/', {'tap': code.toUpperCase()}).toString();

/// The session code in a Fareenn tap link, or null for anything else.
String? tapCodeFrom(String? link) {
  final uri = Uri.tryParse((link ?? '').trim());
  if (uri == null) return null;
  final host = uri.host.toLowerCase();
  if (host != tapLinkHost && host != 'www.$tapLinkHost') return null;
  final code = (uri.queryParameters['tap'] ?? '').toUpperCase();
  return RegExp(r'^[0-9A-F]{12}$').hasMatch(code) ? code : null;
}

class TapPayException implements Exception {
  final String message;
  const TapPayException(this.message);
  @override
  String toString() => message;
}
