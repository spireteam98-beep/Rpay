import 'package:flutter/foundation.dart';

/// Everything to do with Fareenn cards: the Cards tab (virtual card), the
/// "Get your card" promos, physical NFC tap cards, merchant "charge a card"
/// and phone-to-phone tap to pay.
///
/// Shown on Android only. The code stays in the app for every platform; it
/// is just not offered on iOS or the web. Override at build time with
/// `--dart-define=CARD_FEATURES=true` or `=false`.
bool get cardFeaturesEnabled {
  const forced = String.fromEnvironment('CARD_FEATURES');
  if (forced.isNotEmpty) return forced == 'true';
  return !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
}

/// Crypto: the Markets and Trade tabs, Convert/Swap, P2P crypto trading,
/// the ETH deposit address and the market panels on Hub.
///
/// Off by default on every platform so the app is a plain wallet. The code
/// stays in place; build with `--dart-define=CRYPTO_FEATURES=true` to bring
/// it back.
bool get cryptoFeaturesEnabled =>
    const bool.fromEnvironment('CRYPTO_FEATURES');

/// User-to-user chat (Messages, chat from notifications, reviewer chat in
/// KYC review). Hidden for now; the code, Report/Block included, stays in
/// place. Build with `--dart-define=CHAT_FEATURES=true` to bring it back.
bool get chatFeaturesEnabled => const bool.fromEnvironment('CHAT_FEATURES');

/// Paying by tapping a merchant's phone (NFC; the merchant's Android phone
/// acts as the tag). Shown on the Pay screen on iPhone and Android, even
/// where the other card features are hidden. Override at build time with
/// `--dart-define=TAP_TO_PAY=true` or `=false`.
bool get tapToPayEnabled {
  const forced = String.fromEnvironment('TAP_TO_PAY');
  if (forced.isNotEmpty) return forced == 'true';
  return !kIsWeb;
}

/// Fareenn stablecoins (phase 1): USDT / USDC balances on Fareenn's own
/// books, bought and sold with the USD / KES wallet. Off in every normal
/// build; build with `--dart-define=STABLECOIN_FEATURES=true` for team test
/// builds. The server also has its own admin switch, off by default, so
/// turning this on alone shows "not available yet".
bool get stablecoinFeaturesEnabled =>
    const bool.fromEnvironment('STABLECOIN_FEATURES');
