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

/// Legacy transaction records may still contain the former brand as a prefix.
String displayRail(String rail) =>
    rail == 'Wayaki' || rail.startsWith('Wayaki ')
        ? rail.replaceFirst('Wayaki', kBrandName)
        : rail;
