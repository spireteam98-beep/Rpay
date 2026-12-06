/// Phone-to-phone tap to pay over Bluetooth.
///
/// The merchant's phone advertises a one-time session code inside a
/// Bluetooth service UUID (iPhones only allow service UUIDs and a name in an
/// advertisement). The customer's phone, with Tap to pay open, picks the
/// strongest nearby Fareenn advertisement (phones held together) and pays
/// that session through the server.
const tapUuidPrefix = 'fa2e7a90-0000-4000-8000-';

String tapUuidFor(String code) => '$tapUuidPrefix${code.toLowerCase()}';

/// The session code in a Fareenn tap UUID, or null for any other UUID.
String? tapCodeFrom(String uuid) {
  final u = uuid.toLowerCase();
  if (!u.startsWith(tapUuidPrefix)) return null;
  final code = u.substring(tapUuidPrefix.length).toUpperCase();
  return RegExp(r'^[0-9A-F]{12}$').hasMatch(code) ? code : null;
}

class TapPayException implements Exception {
  final String message;
  const TapPayException(this.message);
  @override
  String toString() => message;
}
