const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
require('dotenv').config();

const ENV_PATH = path.join(__dirname, '..', '.env');

function required(name) {
  const value = process.env[name];
  if (!value || value.trim() === '') {
    console.error(`\n[config] Missing required env var: ${name}`);
    console.error('         Copy backend/.env.example to backend/.env and fill it in.\n');
    process.exit(1);
  }
  return value.trim();
}

/** Persist a generated value into .env so it survives restarts. */
function saveToEnvFile(name, value) {
  let content = fs.existsSync(ENV_PATH) ? fs.readFileSync(ENV_PATH, 'utf8') : '';
  const line = name + '=' + value;
  const pattern = new RegExp('^' + name + '=.*$', 'm');
  content = pattern.test(content)
    ? content.replace(pattern, line)
    : content.trimEnd() + '\n' + line + '\n';
  fs.writeFileSync(ENV_PATH, content);
}

/** JWT secret: auto-generate on first boot if not provided. */
function jwtSecret() {
  const existing = (process.env.JWT_SECRET || '').trim();
  const placeholder = 'change-me-to-a-long-random-string';
  if (existing && existing !== placeholder) return existing;
  const generated = crypto.randomBytes(48).toString('hex');
  saveToEnvFile('JWT_SECRET', generated);
  console.log('[config] Generated JWT_SECRET and saved it to .env');
  return generated;
}

/**
 * Master seed: auto-generate a BIP39 mnemonic on first boot if missing.
 * TESTNET convenience only - production keys belong in an HSM/KMS.
 */
function masterMnemonic() {
  const existing = (process.env.MASTER_MNEMONIC || '').trim();
  if (existing) return existing;
  // Lazy-require so config never hard-depends on ethers being installed.
  const { Wallet } = require('ethers');
  const generated = Wallet.createRandom().mnemonic.phrase;
  saveToEnvFile('MASTER_MNEMONIC', generated);
  console.log('[config] Generated MASTER_MNEMONIC and saved it to .env');
  console.log('         Back it up - it derives every customer wallet.');
  return generated;
}

const config = {
  databaseUrl: required('DATABASE_URL'),
  jwtSecret: jwtSecret(),
  masterMnemonic: masterMnemonic(),
  ethRpcUrl: (process.env.ETH_RPC_URL || 'https://ethereum-sepolia-rpc.publicnode.com').trim(),
  network: (process.env.NETWORK || 'testnet').trim(),
  port: parseInt(process.env.PORT || '8080', 10),
  kesPerUsd: Number(process.env.KES_PER_USD || '129'),
  // Fee added on top of every gateway top-up (card, M-Pesa, Waafi), as a
  // percentage of the amount the wallet receives: top up $100, pay $105.
  topUpFeePercent: Math.max(0, Number(process.env.TOPUP_FEE_PERCENT ?? '5') || 0),
  // The customer's referring agent earns this % of every top-up amount,
  // paid out of the top-up fee above (5% fee → 1.5% agent, 3.5% Fareenn).
  agentTopUpCommissionPercent: Math.max(
    0,
    Number(process.env.AGENT_TOPUP_COMMISSION_PERCENT ?? '1.5') || 0,
  ),
  // Test phase: agent applications skip the email/phone/KYC gate so testers
  // can apply freely. Set REQUIRE_VERIFIED_AGENT_APPLY=true once ready to
  // enforce it again for real applicants — see routes/agents.js POST /.
  requireVerifiedAgentApply:
    (process.env.REQUIRE_VERIFIED_AGENT_APPLY || 'false').trim().toLowerCase() === 'true',
  emailProvider: (process.env.EMAIL_PROVIDER || 'resend').trim(),
  resendApiUrl: (process.env.RESEND_API_URL || 'https://api.resend.com/emails').trim(),
  resendApiKey: (process.env.RESEND_API_KEY || '').trim(),
  emailFrom: (process.env.EMAIL_FROM || 'Fareenn <noreply@royallpay.com>').trim(),
  emailOtpTtlMinutes: Number(process.env.EMAIL_OTP_TTL_MINUTES || '10'),
  paymentSandbox: (process.env.PAYMENT_SANDBOX || 'false').toLowerCase() === 'true',
  appPaymentReturnUrl: (
    process.env.APP_PAYMENT_RETURN_URL ||
    'https://www.fareenn.com/app/'
  ).trim(),
  stripeSecretKey: (process.env.STRIPE_SECRET_KEY || '').trim(),
  paystackSecretKey: (process.env.PAYSTACK_SECRET_KEY || '').trim(),
  paymentBackendUrl: (
    process.env.PAYMENT_BACKEND_URL ||
    process.env.NEXT_PUBLIC_PAYMENT_BACKEND_URL ||
    'https://kashflip-api.onrender.com'
  ).trim(),
  waafiBackendUrl: (
    process.env.WAAFI_BACKEND_URL ||
    process.env.NEXT_PUBLIC_WAAFI_BACKEND_URL ||
    'https://kashflip-api.onrender.com'
  ).trim(),
  stripePublishableKey: (process.env.NEXT_PUBLIC_STRIPE_PUBLISHABLE_KEY || '').trim(),
  waafiEndpoint: (process.env.WAAFI_ENDPOINT || 'https://api.waafipay.net/asm').trim(),
  waafiMerchantUid: (
    process.env.WAAFI_MERCHANT_UID ||
    process.env.NEXT_PUBLIC_WAAFI_MERCHANT_UID ||
    ''
  ).trim(),
  waafiApiUserId: (
    process.env.WAAFI_API_USER_ID ||
    process.env.NEXT_PUBLIC_WAAFI_API_USER_ID ||
    ''
  ).trim(),
  waafiApiKey: (
    process.env.WAAFI_API_KEY ||
    process.env.NEXT_PUBLIC_WAAFI_API_KEY ||
    ''
  ).trim(),
  // Sole super-admin account — auto-promoted to role='admin' on every boot
  // (see db.js migrate()) so the Admin Portal is only ever visible to them.
  adminEmail: (process.env.ADMIN_EMAIL || 'wirenext8@gmail.com').trim().toLowerCase(),
  // Test accounts that get an ACTIVE business automatically (POS testing).
  // Set TEST_MERCHANT_EMAILS="" in production to switch this off.
  // Fareenn card taps below this USD amount need no PIN when the card is
  // recognised by serial only (like contactless bank cards). The card's own
  // per-payment and daily limits still apply on top.
  cardNoPinLimitUsd: Number(process.env.CARD_NO_PIN_LIMIT_USD || '100'),
  testMerchantEmails: (process.env.TEST_MERCHANT_EMAILS ?? 'wirenext8@gmail.com')
    .split(',').map((e) => e.trim().toLowerCase()).filter(Boolean),

  // Fareenn Mobile Agent — the "brain" behind the dedicated-phone
  // automation app in ../RQ. Not required for the wallet API to run; the
  // /mobile-agent routes just error clearly if this is unset.
  anthropicApiKey: (process.env.ANTHROPIC_API_KEY || '').trim(),
  anthropicModel: (process.env.ANTHROPIC_MODEL || 'claude-sonnet-4-5').trim(),
  // Shared secret the phone app sends as X-Agent-Key — this endpoint isn't
  // tied to a wallet user login, so this is what stops a stranger who finds
  // the URL from burning through the Anthropic quota.
  mobileAgentSharedSecret: (process.env.MOBILE_AGENT_SHARED_SECRET || '').trim(),

  // Telegram Mini App sign-in (POST /auth/telegram) — verifies the WebApp
  // initData HMAC against this token. Unset means Telegram sign-in is
  // disabled rather than a hard boot failure, since the rest of the API
  // works fine without it.
  telegramBotToken: (process.env.TELEGRAM_BOT_TOKEN || '').trim(),

  // Firebase Authentication (POST /auth/firebase — Google sign-in). Only the
  // project ID is needed: ID tokens are verified against Google's public
  // signing certs, no service-account key. The .env.example placeholder is
  // treated as unset so a half-configured env fails clearly.
  firebaseProjectId: (() => {
    const v = (process.env.FIREBASE_PROJECT_ID || '').trim();
    return v && v !== 'your-firebase-project-id' ? v : '';
  })(),

  // Public GCS bucket for profile avatars (see services/storage.js). Uses
  // Application Default Credentials — Cloud Run's runtime service account
  // already has Editor on this project, so no separate key file is needed
  // in production; local dev needs `gcloud auth application-default login`.
  // Existing storage bucket name; renaming it would lose stored avatars.
  avatarBucket: (process.env.AVATAR_BUCKET || 'wayaki-avatars').trim(),

  // TESTING MODE: approve every new customer's KYC automatically (and let
  // them skip the identity step) so testers get straight into the app
  // without an admin. OFF unless AUTO_APPROVE_KYC=true — production keeps
  // manual admin review; only set it on a test deployment.
  autoApproveKyc: (process.env.AUTO_APPROVE_KYC || 'false').trim().toLowerCase() === 'true',

  // Force-update gate (GET /app/version) — the app refuses to proceed past
  // its splash screen when its own build number is below
  // MIN_ANDROID_BUILD_NUMBER. Bump that env var on Railway (no redeploy of
  // the app itself needed) whenever a release ships that older clients
  // must not keep using (e.g. a breaking API change or a critical fix).
  // Left at 1 (every build qualifies) until a real minimum is set.
  minAndroidBuildNumber: parseInt(process.env.MIN_ANDROID_BUILD_NUMBER || '1', 10),
  latestAndroidVersion: (process.env.LATEST_ANDROID_VERSION || '').trim(),
  androidUpdateUrl: (
    process.env.ANDROID_UPDATE_URL ||
    'https://play.google.com/store/apps/details?id=com.wayaki.app'
  ).trim(),
};

if (config.network !== 'testnet' && config.network !== 'mainnet') {
  console.error('[config] NETWORK must be "testnet" or "mainnet".');
  process.exit(1);
}

if (config.network === 'mainnet') {
  console.warn('\n[config] MAINNET MODE - real funds. Ensure licensing, audit and');
  console.warn('         KMS/HSM key storage are in place before onboarding customers.\n');
}

module.exports = config;
