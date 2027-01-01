import '../constants/brand.dart';

/// iPhone install link for invites (TestFlight public link for now).
/// Override at build time: --dart-define=INVITE_INSTALL_URL=https://...
const String kInviteInstallUrl = String.fromEnvironment(
  'INVITE_INSTALL_URL',
  defaultValue: 'https://testflight.apple.com/join/QcU9x1Rf',
);

/// Link (and QR content) to pay a person: opens Send with them filled in.
String personPayLink(String walletId) =>
    Uri.https(kBrandWebsiteHost, '/app/', {'to': walletId}).toString();

/// Link (and QR content) to pay a business by its Merchant ID or till.
String merchantPayLink(String merchantIdOrTill) =>
    Uri.https(kBrandWebsiteHost, '/app/', {'pay': merchantIdOrTill}).toString();

enum FareennQrKind { person, merchant }

class FareennQr {
  final FareennQrKind kind;
  final String value; // Wallet ID (0001) or Merchant ID / till (001, 351428)
  const FareennQr(this.kind, this.value);
}

final _walletId = RegExp(r'^\d{4,6}$');
final _merchant = RegExp(r'^(\d{3}|\d{6})$');

/// Reads a Fareenn QR code: a person's pay link (?to=0001) or a business's
/// (?pay=001 or a 6-digit till). A bare 3- or 6-digit number is a business.
FareennQr? parseFareennQr(String? raw) {
  final value = (raw ?? '').trim();
  if (value.isEmpty) return null;
  if (_merchant.hasMatch(value)) return FareennQr(FareennQrKind.merchant, value);
  final uri = Uri.tryParse(value);
  if (uri == null) return null;
  final to = uri.queryParameters['to']?.trim();
  if (to != null && _walletId.hasMatch(to)) {
    return FareennQr(FareennQrKind.person, to);
  }
  final pay = (uri.queryParameters['pay'] ?? uri.queryParameters['till'])?.trim();
  if (pay != null && _merchant.hasMatch(pay)) {
    return FareennQr(FareennQrKind.merchant, pay);
  }
  return null;
}
