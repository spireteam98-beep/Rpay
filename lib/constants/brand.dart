/// Brand identity — Fareenn.
library;

const String kBrandName = 'Fareenn';
const String kBrandSlogan = 'Friendly Banking';
const String kBrandWebsiteHost = 'www.fareenn.com';
const String kBrandWebsiteUrl = 'https://$kBrandWebsiteHost';
const String kSupportEmail = 'info@fareenn.com';

/// White 3D wordmark (with ®) cut from the master logo, transparent
/// background — sits on the brand red or on black.
const String kBrandWordmarkAsset = 'assets/images/fareenn_wordmark.png';

/// Transactions saved before the rename may still carry the former brand
/// name ('Wayaki') as the rail. Shown as Fareenn so users never see it.
const String _legacyBrand = 'Wayaki';

String displayRail(String rail) {
  for (final prefix in [_legacyBrand, 'Fareenn']) {
    if (rail == prefix || rail.startsWith('$prefix ')) {
      return rail.replaceFirst(prefix, kBrandName);
    }
  }
  return rail;
}
