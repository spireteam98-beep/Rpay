const { Pool } = require('pg');
const config = require('./config');

const pool = new Pool({
  connectionString: config.databaseUrl,
  ssl: config.databaseUrl.includes('localhost') ? false : { rejectUnauthorized: false },
  max: 10,
});

/** Auto-migration: idempotent schema, runs at boot. */
async function migrate() {
  await pool.query(`
    CREATE EXTENSION IF NOT EXISTS pgcrypto;

    CREATE TABLE IF NOT EXISTS users (
      id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      full_name     TEXT NOT NULL,
      email         TEXT,
      phone         TEXT NOT NULL UNIQUE,
      password_hash TEXT NOT NULL,
      kyc_tier      INT  NOT NULL DEFAULT 1,
      phone_verified BOOLEAN NOT NULL DEFAULT FALSE,
      wallet_index  SERIAL,
      eth_address   TEXT,
      created_at    TIMESTAMPTZ NOT NULL DEFAULT now()
    );

    CREATE TABLE IF NOT EXISTS ledger_transactions (
      id        UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      user_id   UUID NOT NULL REFERENCES users(id),
      title     TEXT NOT NULL,
      rail      TEXT NOT NULL,
      status    TEXT NOT NULL DEFAULT 'Posted',
      posted_at TIMESTAMPTZ NOT NULL DEFAULT now()
    );

    CREATE TABLE IF NOT EXISTS ledger_entries (
      id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      transaction_id UUID NOT NULL REFERENCES ledger_transactions(id),
      account_name  TEXT NOT NULL,
      direction     TEXT NOT NULL CHECK (direction IN ('debit','credit')),
      amount_usd    NUMERIC(18,2) NOT NULL CHECK (amount_usd >= 0),
      memo          TEXT NOT NULL DEFAULT ''
    );

    CREATE TABLE IF NOT EXISTS withdrawals (
      id         UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      user_id    UUID NOT NULL REFERENCES users(id),
      chain      TEXT NOT NULL DEFAULT 'sepolia',
      to_address TEXT NOT NULL,
      amount_eth NUMERIC(28,18) NOT NULL,
      tx_hash    TEXT,
      status     TEXT NOT NULL DEFAULT 'Submitted',
      created_at TIMESTAMPTZ NOT NULL DEFAULT now()
    );

    CREATE TABLE IF NOT EXISTS aml_cases (
      id         UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      user_id    UUID REFERENCES users(id),
      kind       TEXT NOT NULL,
      subject    TEXT NOT NULL,
      details    TEXT NOT NULL,
      status     TEXT NOT NULL DEFAULT 'Open',
      created_at TIMESTAMPTZ NOT NULL DEFAULT now()
    );

    CREATE INDEX IF NOT EXISTS idx_ledger_tx_user ON ledger_transactions(user_id, posted_at DESC);
    CREATE INDEX IF NOT EXISTS idx_entries_tx ON ledger_entries(transaction_id);
    ALTER TABLE users ADD COLUMN IF NOT EXISTS email TEXT;
    CREATE UNIQUE INDEX IF NOT EXISTS idx_users_email_lower
      ON users (LOWER(email))
      WHERE email IS NOT NULL;

    -- Trading: USD funding + custody asset balances + order history.
    -- New users start at 0 — they fund the wallet for real via Card/M-Pesa/Waafi.
    ALTER TABLE users ADD COLUMN IF NOT EXISTS usd_balance NUMERIC(18,2) NOT NULL DEFAULT 10000;
    ALTER TABLE users ALTER COLUMN usd_balance SET DEFAULT 0;
    ALTER TABLE users ADD COLUMN IF NOT EXISTS kes_balance NUMERIC(18,2) NOT NULL DEFAULT 0;
    ALTER TABLE users ADD COLUMN IF NOT EXISTS role TEXT NOT NULL DEFAULT 'customer';
    ALTER TABLE users ADD COLUMN IF NOT EXISTS email_verified BOOLEAN NOT NULL DEFAULT FALSE;

    -- Sign-in is now email + one-time code, not a password — new accounts
    -- never set password_hash, so it can no longer be required.
    ALTER TABLE users ALTER COLUMN password_hash DROP NOT NULL;

    CREATE TABLE IF NOT EXISTS crypto_balances (
      user_id UUID NOT NULL REFERENCES users(id),
      asset   TEXT NOT NULL,
      amount  NUMERIC(28,10) NOT NULL DEFAULT 0 CHECK (amount >= 0),
      PRIMARY KEY (user_id, asset)
    );

    CREATE TABLE IF NOT EXISTS orders (
      id                UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      user_id           UUID NOT NULL REFERENCES users(id),
      side              TEXT NOT NULL CHECK (side IN ('BUY','SELL')),
      asset             TEXT NOT NULL,
      qty               NUMERIC(28,10) NOT NULL,
      price             NUMERIC(18,2) NOT NULL,
      quote_usd         NUMERIC(18,2) NOT NULL,
      mode              TEXT NOT NULL,
      exchange_order_id TEXT,
      status            TEXT NOT NULL DEFAULT 'Filled',
      created_at        TIMESTAMPTZ NOT NULL DEFAULT now()
    );
    CREATE INDEX IF NOT EXISTS idx_orders_user ON orders(user_id, created_at DESC);

    CREATE TABLE IF NOT EXISTS mobile_money_movements (
      id             UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      user_id        UUID NOT NULL REFERENCES users(id),
      type           TEXT NOT NULL CHECK (type IN ('DEPOSIT','WITHDRAWAL')),
      rail           TEXT NOT NULL,
      phone          TEXT,
      amount_kes     NUMERIC(18,2) NOT NULL CHECK (amount_kes > 0),
      reference      TEXT,
      status         TEXT NOT NULL DEFAULT 'PENDING_ADMIN',
      admin_note     TEXT,
      approved_by    UUID REFERENCES users(id),
      created_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
      updated_at     TIMESTAMPTZ NOT NULL DEFAULT now()
    );
    CREATE INDEX IF NOT EXISTS idx_mobile_money_user ON mobile_money_movements(user_id, created_at DESC);
    CREATE INDEX IF NOT EXISTS idx_mobile_money_status ON mobile_money_movements(status, created_at DESC);

    CREATE TABLE IF NOT EXISTS payment_topups (
      id               UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      user_id          UUID NOT NULL REFERENCES users(id),
      gateway          TEXT NOT NULL CHECK (gateway IN ('STRIPE','PAYSTACK','WAAFI')),
      currency         TEXT NOT NULL CHECK (currency IN ('KES','USD')),
      amount           NUMERIC(18,2) NOT NULL CHECK (amount > 0),
      provider_ref     TEXT,
      provider_status  TEXT,
      phone            TEXT,
      metadata         JSONB NOT NULL DEFAULT '{}'::jsonb,
      status           TEXT NOT NULL DEFAULT 'PENDING',
      credited_at      TIMESTAMPTZ,
      created_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
      updated_at       TIMESTAMPTZ NOT NULL DEFAULT now()
    );
    CREATE INDEX IF NOT EXISTS idx_payment_topups_user ON payment_topups(user_id, created_at DESC);
    CREATE UNIQUE INDEX IF NOT EXISTS idx_payment_topups_provider_ref
      ON payment_topups(gateway, provider_ref)
      WHERE provider_ref IS NOT NULL;
    -- Top-up fee: amount is what the wallet receives; the customer is charged
    -- total_charged = amount + fee (fee = TOPUP_FEE_PERCENT of amount).
    ALTER TABLE payment_topups ADD COLUMN IF NOT EXISTS fee NUMERIC(18,2) NOT NULL DEFAULT 0;
    ALTER TABLE payment_topups ADD COLUMN IF NOT EXISTS total_charged NUMERIC(18,2);

    CREATE TABLE IF NOT EXISTS virtual_accounts (
      id             UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      user_id        UUID NOT NULL REFERENCES users(id),
      account_name   TEXT NOT NULL,
      account_number TEXT NOT NULL UNIQUE,
      currency       TEXT NOT NULL DEFAULT 'USD',
      status         TEXT NOT NULL DEFAULT 'ACTIVE',
      created_at     TIMESTAMPTZ NOT NULL DEFAULT now()
    );
    CREATE INDEX IF NOT EXISTS idx_virtual_accounts_user ON virtual_accounts(user_id);

    CREATE TABLE IF NOT EXISTS p2p_transfers (
      id                UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      sender_user_id    UUID NOT NULL REFERENCES users(id),
      recipient_user_id UUID NOT NULL REFERENCES users(id),
      currency          TEXT NOT NULL CHECK (currency IN ('KES','USD')),
      amount            NUMERIC(18,2) NOT NULL CHECK (amount > 0),
      memo              TEXT,
      status            TEXT NOT NULL DEFAULT 'COMPLETED',
      created_at        TIMESTAMPTZ NOT NULL DEFAULT now()
    );
    CREATE INDEX IF NOT EXISTS idx_p2p_sender ON p2p_transfers(sender_user_id, created_at DESC);
    CREATE INDEX IF NOT EXISTS idx_p2p_recipient ON p2p_transfers(recipient_user_id, created_at DESC);

    CREATE TABLE IF NOT EXISTS merchants (
      id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      owner_id    UUID NOT NULL REFERENCES users(id),
      name        TEXT NOT NULL,
      till_number TEXT NOT NULL UNIQUE,
      status      TEXT NOT NULL DEFAULT 'ACTIVE',
      created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
    );
    CREATE INDEX IF NOT EXISTS idx_merchants_owner ON merchants(owner_id);

    CREATE TABLE IF NOT EXISTS payment_links (
      id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      merchant_id UUID NOT NULL REFERENCES merchants(id),
      currency    TEXT NOT NULL CHECK (currency IN ('KES','USD')),
      amount      NUMERIC(18,2) NOT NULL CHECK (amount > 0),
      description TEXT,
      status      TEXT NOT NULL DEFAULT 'OPEN',
      created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
    );
    CREATE INDEX IF NOT EXISTS idx_payment_links_merchant ON payment_links(merchant_id, created_at DESC);

    CREATE TABLE IF NOT EXISTS merchant_payments (
      id           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      merchant_id  UUID NOT NULL REFERENCES merchants(id),
      payer_id     UUID NOT NULL REFERENCES users(id),
      payment_link_id UUID REFERENCES payment_links(id),
      currency     TEXT NOT NULL CHECK (currency IN ('KES','USD')),
      amount       NUMERIC(18,2) NOT NULL CHECK (amount > 0),
      status       TEXT NOT NULL DEFAULT 'COMPLETED',
      created_at   TIMESTAMPTZ NOT NULL DEFAULT now()
    );
    CREATE INDEX IF NOT EXISTS idx_merchant_payments_merchant ON merchant_payments(merchant_id, created_at DESC);
    CREATE INDEX IF NOT EXISTS idx_merchant_payments_payer ON merchant_payments(payer_id, created_at DESC);

    CREATE TABLE IF NOT EXISTS remittances (
      id                  UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      sender_user_id       UUID NOT NULL REFERENCES users(id),
      recipient_user_id    UUID REFERENCES users(id),
      recipient_phone      TEXT NOT NULL,
      source_currency      TEXT NOT NULL DEFAULT 'USD',
      destination_currency TEXT NOT NULL CHECK (destination_currency IN ('KES','USD')),
      source_amount        NUMERIC(18,2) NOT NULL CHECK (source_amount > 0),
      destination_amount   NUMERIC(18,2) NOT NULL CHECK (destination_amount > 0),
      rate                 NUMERIC(18,6) NOT NULL,
      status               TEXT NOT NULL DEFAULT 'COMPLETED',
      created_at           TIMESTAMPTZ NOT NULL DEFAULT now()
    );
    CREATE INDEX IF NOT EXISTS idx_remittances_sender ON remittances(sender_user_id, created_at DESC);
    CREATE INDEX IF NOT EXISTS idx_remittances_recipient ON remittances(recipient_user_id, created_at DESC);

    CREATE TABLE IF NOT EXISTS email_otps (
      id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      user_id     UUID REFERENCES users(id),
      email       TEXT NOT NULL,
      code_hash   TEXT NOT NULL,
      purpose     TEXT NOT NULL DEFAULT 'email_verify',
      attempts    INT NOT NULL DEFAULT 0,
      consumed_at TIMESTAMPTZ,
      expires_at  TIMESTAMPTZ NOT NULL,
      created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
    );
    CREATE INDEX IF NOT EXISTS idx_email_otps_email ON email_otps(LOWER(email), purpose, created_at DESC);
    CREATE INDEX IF NOT EXISTS idx_email_otps_user ON email_otps(user_id, created_at DESC);

    -- Business onboarding fields on merchants (till_number already doubles
    -- as the "merchant number" / business account for receiving payments).
    ALTER TABLE merchants ADD COLUMN IF NOT EXISTS business_type TEXT;
    ALTER TABLE merchants ADD COLUMN IF NOT EXISTS phone TEXT;

    -- Agents: onboard customers (personal + business), earn commission on
    -- assisted deposits/withdrawals and referred signups.
    CREATE TABLE IF NOT EXISTS agents (
      id                 UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      user_id            UUID NOT NULL REFERENCES users(id),
      business_name      TEXT NOT NULL,
      agent_code         TEXT NOT NULL UNIQUE,
      phone              TEXT,
      status             TEXT NOT NULL DEFAULT 'ACTIVE',
      commission_balance NUMERIC(18,2) NOT NULL DEFAULT 0,
      created_at         TIMESTAMPTZ NOT NULL DEFAULT now()
    );
    CREATE INDEX IF NOT EXISTS idx_agents_user ON agents(user_id);

    CREATE TABLE IF NOT EXISTS agent_commissions (
      id               UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      agent_id         UUID NOT NULL REFERENCES agents(id),
      kind             TEXT NOT NULL CHECK (kind IN ('deposit','withdrawal','onboarding')),
      currency         TEXT NOT NULL CHECK (currency IN ('KES','USD')),
      amount           NUMERIC(18,2) NOT NULL CHECK (amount > 0),
      related_user_id  UUID REFERENCES users(id),
      created_at       TIMESTAMPTZ NOT NULL DEFAULT now()
    );
    CREATE INDEX IF NOT EXISTS idx_agent_commissions_agent ON agent_commissions(agent_id, created_at DESC);

    -- Which agent onboarded this customer, if any (drives onboarding commission).
    ALTER TABLE users ADD COLUMN IF NOT EXISTS referred_by_agent_id UUID REFERENCES agents(id);

    -- Admin approval workflow: who approved this partner and when.
    ALTER TABLE agents ADD COLUMN IF NOT EXISTS approved_by UUID REFERENCES users(id);
    ALTER TABLE agents ADD COLUMN IF NOT EXISTS approved_at TIMESTAMPTZ;
    ALTER TABLE merchants ADD COLUMN IF NOT EXISTS approved_by UUID REFERENCES users(id);
    ALTER TABLE merchants ADD COLUMN IF NOT EXISTS approved_at TIMESTAMPTZ;

    -- P2P: customer buys crypto from an agent's float using mobile money —
    -- Binance-P2P style: customer pays the agent directly (outside the app),
    -- uploads proof, agent confirms receipt and releases the crypto.
    CREATE TABLE IF NOT EXISTS p2p_orders (
      id                UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      customer_id       UUID NOT NULL REFERENCES users(id),
      agent_id          UUID NOT NULL REFERENCES agents(id),
      asset             TEXT NOT NULL,
      crypto_amount     NUMERIC(28,8) NOT NULL CHECK (crypto_amount > 0),
      fiat_currency     TEXT NOT NULL CHECK (fiat_currency IN ('KES','USD')),
      fiat_amount       NUMERIC(18,2) NOT NULL CHECK (fiat_amount > 0),
      rate_usd          NUMERIC(28,8) NOT NULL,
      status            TEXT NOT NULL DEFAULT 'PENDING_PAYMENT'
                         CHECK (status IN ('PENDING_PAYMENT','PROOF_SUBMITTED','RELEASED','REJECTED','CANCELLED')),
      payment_proof     TEXT,
      payment_reference TEXT,
      admin_note        TEXT,
      created_at        TIMESTAMPTZ NOT NULL DEFAULT now(),
      updated_at        TIMESTAMPTZ NOT NULL DEFAULT now()
    );
    CREATE INDEX IF NOT EXISTS idx_p2p_orders_customer ON p2p_orders(customer_id, created_at DESC);
    CREATE INDEX IF NOT EXISTS idx_p2p_orders_agent ON p2p_orders(agent_id, status, created_at DESC);
  `);

  // agent_commissions.kind — widened over time (p2p, override, then
  // merchant_onboarding/card_issuance below); kept as one canonical
  // definition here since re-narrowing it between migrate() runs would
  // break on whatever kind values already exist in the table.
  await pool.query(`
    ALTER TABLE agent_commissions DROP CONSTRAINT IF EXISTS agent_commissions_kind_check;
    ALTER TABLE agent_commissions
      ADD CONSTRAINT agent_commissions_kind_check
      CHECK (kind IN ('deposit','withdrawal','onboarding','merchant_onboarding','card_issuance','p2p','override'));
  `);

  // Agent tier hierarchy — mirrors Safaricom M-Pesa's Super Agent / Agent /
  // Sub-Agent model: a Super Agent (dealer/country/area lead) contracts and
  // manages a network of Agents, an Agent can recruit Sub-Agents under
  // itself, and every recruited tier's commission is split 80/20 with its
  // immediate parent on the same aggregated-line convention Safaricom uses.
  await pool.query(`
    ALTER TABLE agents ADD COLUMN IF NOT EXISTS tier TEXT NOT NULL DEFAULT 'AGENT';
    -- Kept as one canonical definition further below (widened to add
    -- COUNTRY_AGENT) since re-narrowing it between migrate() runs would
    -- break on whatever tier values already exist in the table.

    ALTER TABLE agents ADD COLUMN IF NOT EXISTS parent_agent_id UUID REFERENCES agents(id);
    ALTER TABLE agents ADD COLUMN IF NOT EXISTS override_rate NUMERIC(5,4) NOT NULL DEFAULT 0.20;
    ALTER TABLE agents DROP CONSTRAINT IF EXISTS agents_override_rate_check;
    ALTER TABLE agents ADD CONSTRAINT agents_override_rate_check
      CHECK (override_rate >= 0 AND override_rate < 1);

    CREATE INDEX IF NOT EXISTS idx_agents_parent ON agents(parent_agent_id);
  `);

  // Pay Bills: generic biller/account-number payment, debited from the
  // user's wallet like a merchant till payment but with no merchant record
  // on the other side — settles to a clearing account instead.
  await pool.query(`
    CREATE TABLE IF NOT EXISTS bill_payments (
      id             UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      user_id        UUID NOT NULL REFERENCES users(id),
      biller_name    TEXT NOT NULL,
      account_number TEXT NOT NULL,
      currency       TEXT NOT NULL CHECK (currency IN ('KES','USD')),
      amount         NUMERIC(18,2) NOT NULL CHECK (amount > 0),
      status         TEXT NOT NULL DEFAULT 'COMPLETED',
      created_at     TIMESTAMPTZ NOT NULL DEFAULT now()
    );
    CREATE INDEX IF NOT EXISTS idx_bill_payments_user ON bill_payments(user_id, created_at DESC);
  `);

  // Security: transaction PIN, checked for real before a transfer is
  // allowed to go through (see auth.js POST /auth/pin and /auth/pin/verify).
  await pool.query(`
    ALTER TABLE users ADD COLUMN IF NOT EXISTS pin_hash TEXT;
  `);

  // Account deletion (App Store Guideline 5.1.1(v)): marks the account for
  // deletion in-app; login is blocked from this timestamp on. Financial/KYC
  // records are retained for the compliance period described in the privacy
  // policy rather than hard-deleted immediately.
  await pool.query(`
    ALTER TABLE users ADD COLUMN IF NOT EXISTS deletion_requested_at TIMESTAMPTZ;
  `);

  // Admin moderation: suspend/reactivate a user account outright — distinct
  // from the App-Store-required self-service deletion above. A suspended
  // user is blocked at login and on every authenticated request (see
  // middleware/auth.js requireAuth and routes/auth.js login routes).
  await pool.query(`
    ALTER TABLE users ADD COLUMN IF NOT EXISTS status TEXT NOT NULL DEFAULT 'ACTIVE';
    ALTER TABLE users DROP CONSTRAINT IF EXISTS users_status_check;
    ALTER TABLE users ADD CONSTRAINT users_status_check CHECK (status IN ('ACTIVE','SUSPENDED'));
    ALTER TABLE users ADD COLUMN IF NOT EXISTS suspended_at TIMESTAMPTZ;
    ALTER TABLE users ADD COLUMN IF NOT EXISTS suspended_by UUID REFERENCES users(id);
    ALTER TABLE users ADD COLUMN IF NOT EXISTS suspension_reason TEXT;
  `);

  // Transaction revocation: an admin can reverse a completed P2P transfer or
  // merchant payment (dispute, fraud finding, wrong recipient). Reversal
  // moves the money back and posts a compensating ledger transaction — see
  // POST /admin/p2p-transfers/:id/reverse and /admin/merchant-payments/:id/reverse.
  await pool.query(`
    ALTER TABLE p2p_transfers ADD COLUMN IF NOT EXISTS reversed_at TIMESTAMPTZ;
    ALTER TABLE p2p_transfers ADD COLUMN IF NOT EXISTS reversed_by UUID REFERENCES users(id);
    ALTER TABLE p2p_transfers ADD COLUMN IF NOT EXISTS reversal_reason TEXT;

    ALTER TABLE merchant_payments ADD COLUMN IF NOT EXISTS reversed_at TIMESTAMPTZ;
    ALTER TABLE merchant_payments ADD COLUMN IF NOT EXISTS reversed_by UUID REFERENCES users(id);
    ALTER TABLE merchant_payments ADD COLUMN IF NOT EXISTS reversal_reason TEXT;
  `);

  // Agent revenue-sharing expansion: agents also earn for onboarding
  // merchants (not just customers) and — once the Fareenn Card ships — for
  // card issuance ('merchant_onboarding'/'card_issuance' added to the
  // canonical kind check above). 'merchant_onboarding' mirrors the existing
  // customer 'onboarding' flow (see merchants.js referredByAgent).
  await pool.query(`
    ALTER TABLE merchants ADD COLUMN IF NOT EXISTS referred_by_agent_id UUID REFERENCES agents(id);
  `);

  // Scoped staff: a merchant can have tellers who accept/request payments
  // on the till without ever seeing the owner's personal settlement wallet
  // balance (that balance isn't exposed through any merchant-scoped route
  // to begin with, so no extra restriction is needed there). An agent can
  // have cashiers scoped to deposit/withdraw only — no recruiting, no
  // override-commission visibility, no agent settings. Both are existing
  // Fareenn users added by the owner, same convention as agents.js recruit.
  await pool.query(`
    CREATE TABLE IF NOT EXISTS merchant_staff (
      id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      merchant_id UUID NOT NULL REFERENCES merchants(id),
      user_id     UUID NOT NULL REFERENCES users(id),
      role        TEXT NOT NULL DEFAULT 'TELLER' CHECK (role IN ('TELLER')),
      status      TEXT NOT NULL DEFAULT 'ACTIVE' CHECK (status IN ('ACTIVE','SUSPENDED')),
      added_by    UUID REFERENCES users(id),
      created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
      UNIQUE (merchant_id, user_id)
    );
    CREATE INDEX IF NOT EXISTS idx_merchant_staff_user ON merchant_staff(user_id, status);
    CREATE INDEX IF NOT EXISTS idx_merchant_staff_merchant ON merchant_staff(merchant_id, status);

    CREATE TABLE IF NOT EXISTS agent_staff (
      id         UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      agent_id   UUID NOT NULL REFERENCES agents(id),
      user_id    UUID NOT NULL REFERENCES users(id),
      role       TEXT NOT NULL DEFAULT 'CASHIER' CHECK (role IN ('CASHIER')),
      status     TEXT NOT NULL DEFAULT 'ACTIVE' CHECK (status IN ('ACTIVE','SUSPENDED')),
      added_by   UUID REFERENCES users(id),
      created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
      UNIQUE (agent_id, user_id)
    );
    CREATE INDEX IF NOT EXISTS idx_agent_staff_user ON agent_staff(user_id, status);
    CREATE INDEX IF NOT EXISTS idx_agent_staff_agent ON agent_staff(agent_id, status);
  `);

  // Location-scoped agent hierarchy: Country Agent (one per country) ->
  // Super Agent -> Agent -> Sub-Agent. Self-serve "become an agent"
  // applications (see agents.js POST /) are routed to the right sponsor by
  // country/region and sit in PENDING_REVIEW until that sponsor (or admin,
  // if no sponsor exists yet in that location) approves them — replacing
  // the old free-text status with a real state machine.
  await pool.query(`
    ALTER TABLE agents DROP CONSTRAINT IF EXISTS agents_tier_check;
    ALTER TABLE agents ADD CONSTRAINT agents_tier_check
      CHECK (tier IN ('COUNTRY_AGENT','SUPER_AGENT','AGENT','SUB_AGENT','TRUSTEE_AGENT'));

    ALTER TABLE agents ADD COLUMN IF NOT EXISTS country_code TEXT;
    ALTER TABLE agents ADD COLUMN IF NOT EXISTS region TEXT;
    ALTER TABLE agents ADD COLUMN IF NOT EXISTS city TEXT;

    UPDATE agents SET status = 'PENDING_REVIEW' WHERE status = 'PENDING';
    ALTER TABLE agents DROP CONSTRAINT IF EXISTS agents_status_check;
    ALTER TABLE agents ADD CONSTRAINT agents_status_check
      CHECK (status IN ('PENDING_REVIEW','ACTIVE','REJECTED','SUSPENDED'));

    ALTER TABLE agents ADD COLUMN IF NOT EXISTS min_float_usd NUMERIC(18,2);
    ALTER TABLE agents ADD COLUMN IF NOT EXISTS daily_limit_usd NUMERIC(18,2);

    CREATE UNIQUE INDEX IF NOT EXISTS idx_agents_one_country_agent
      ON agents (country_code) WHERE tier = 'COUNTRY_AGENT';
    CREATE INDEX IF NOT EXISTS idx_agents_location ON agents(country_code, region, tier, status);
  `);

  // Telegram Mini App sign-in (see routes/auth.js POST /auth/telegram):
  // identifies returning users without a password. phone stays NOT NULL, so
  // a Telegram-only signup gets a synthetic 'tg:<id>' placeholder there.
  await pool.query(`
    ALTER TABLE users ADD COLUMN IF NOT EXISTS telegram_id TEXT;
    ALTER TABLE users ADD COLUMN IF NOT EXISTS telegram_username TEXT;
    ALTER TABLE users ADD COLUMN IF NOT EXISTS telegram_photo_url TEXT;
    CREATE UNIQUE INDEX IF NOT EXISTS idx_users_telegram_id
      ON users (telegram_id)
      WHERE telegram_id IS NOT NULL;
  `);

  // Google sign-in via Firebase Authentication (routes/auth.js POST
  // /auth/firebase). Like Telegram, a fresh Google signup has no phone yet,
  // so phone holds a synthetic 'g:<firebase uid>' placeholder until the
  // profile step (POST /auth/profile/complete) replaces it.
  await pool.query(`
    ALTER TABLE users ADD COLUMN IF NOT EXISTS firebase_uid TEXT;
    ALTER TABLE users ADD COLUMN IF NOT EXISTS first_name TEXT;
    ALTER TABLE users ADD COLUMN IF NOT EXISTS last_name TEXT;
    ALTER TABLE users ADD COLUMN IF NOT EXISTS profile_completed_at TIMESTAMPTZ;
    CREATE UNIQUE INDEX IF NOT EXISTS idx_users_firebase_uid
      ON users (firebase_uid)
      WHERE firebase_uid IS NOT NULL;
  `);

  // Admin monitoring: login/logout events (auth here is stateless JWT, so
  // without this the backend has no record of who signed in, when, or from
  // where — see routes/auth.js's logLoginEvent and POST /auth/logout).
  // "Ongoing session" for the admin dashboard is inferred, not tracked
  // directly: a user's most recent event being 'login' with no later
  // 'logout'.
  await pool.query(`
    CREATE TABLE IF NOT EXISTS login_events (
      id         UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      user_id    UUID REFERENCES users(id),
      event_type TEXT NOT NULL CHECK (event_type IN ('login','logout')),
      method     TEXT,
      ip_address TEXT,
      user_agent TEXT,
      created_at TIMESTAMPTZ NOT NULL DEFAULT now()
    );
    CREATE INDEX IF NOT EXISTS idx_login_events_user ON login_events(user_id, created_at DESC);
    CREATE INDEX IF NOT EXISTS idx_login_events_created ON login_events(created_at DESC);
  `);

  // OTP delivery visibility: previously a failed Resend send left no
  // database row at all (createAndSendEmailOtp only inserted on success),
  // so "did this user ever actually receive their code" was unanswerable
  // after the fact. Now every attempt is recorded either way.
  await pool.query(`
    ALTER TABLE email_otps ADD COLUMN IF NOT EXISTS delivery_status TEXT NOT NULL DEFAULT 'sent';
    ALTER TABLE email_otps DROP CONSTRAINT IF EXISTS email_otps_delivery_status_check;
    ALTER TABLE email_otps ADD CONSTRAINT email_otps_delivery_status_check
      CHECK (delivery_status IN ('sent','failed'));
    ALTER TABLE email_otps ADD COLUMN IF NOT EXISTS failure_reason TEXT;
  `);

  // WhatsApp as an alternative OTP delivery channel (via WATI) — see
  // services/whatsapp.js and routes/auth.js POST /auth/login/request-otp.
  // `phone` is only populated for channel='whatsapp' rows; `email` only for
  // channel='email' rows, so existing email-channel queries/indexes are
  // untouched. Verifying a whatsapp-channel code proves phone ownership,
  // not email — callers must not set email_verified from it.
  await pool.query(`
    ALTER TABLE email_otps ADD COLUMN IF NOT EXISTS channel TEXT NOT NULL DEFAULT 'email';
    ALTER TABLE email_otps DROP CONSTRAINT IF EXISTS email_otps_channel_check;
    ALTER TABLE email_otps ADD CONSTRAINT email_otps_channel_check
      CHECK (channel IN ('email','whatsapp'));
    ALTER TABLE email_otps ADD COLUMN IF NOT EXISTS phone TEXT;
    ALTER TABLE email_otps ALTER COLUMN email DROP NOT NULL;
    CREATE INDEX IF NOT EXISTS idx_email_otps_phone
      ON email_otps(phone, purpose, created_at DESC)
      WHERE phone IS NOT NULL;
  `);

  // Profile photo — public GCS URL, see services/storage.js and
  // routes/auth.js POST /auth/avatar.
  await pool.query(`
    ALTER TABLE users ADD COLUMN IF NOT EXISTS avatar_url TEXT;
  `);

  // Server-side notification preferences — the Settings screen's toggles
  // used to be local-only (never synced), so real notifications had no way
  // to know whether a user actually wanted one. See services/notify.js and
  // routes/auth.js POST /auth/notification-prefs.
  await pool.query(`
    ALTER TABLE users ADD COLUMN IF NOT EXISTS notify_push BOOLEAN NOT NULL DEFAULT TRUE;
    ALTER TABLE users ADD COLUMN IF NOT EXISTS notify_email BOOLEAN NOT NULL DEFAULT FALSE;
  `);

  // Wallet ID: at signup a user picks which identifier (phone, email, or a
  // custom handle) they hand out to receive money — see routes/auth.js
  // POST /auth/wallet-id and the p2p transfer recipient lookup, which now
  // also matches on username alongside phone/email.
  await pool.query(`
    ALTER TABLE users ADD COLUMN IF NOT EXISTS username TEXT;
    ALTER TABLE users ADD COLUMN IF NOT EXISTS wallet_id_type TEXT NOT NULL DEFAULT 'phone';
    ALTER TABLE users DROP CONSTRAINT IF EXISTS users_wallet_id_type_check;
    ALTER TABLE users ADD CONSTRAINT users_wallet_id_type_check
      CHECK (wallet_id_type IN ('phone','email','username'));
    CREATE UNIQUE INDEX IF NOT EXISTS idx_users_username
      ON users (LOWER(username))
      WHERE username IS NOT NULL;
  `);

  // Frequent recipients: lets Send Money show a tappable list of people the
  // user has sent to before instead of retyping a phone/email/username
  // every time. One row per (owner, recipient) pair, refreshed on each
  // transfer rather than duplicated.
  await pool.query(`
    CREATE TABLE IF NOT EXISTS frequent_recipients (
      id             UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      user_id        UUID NOT NULL REFERENCES users(id),
      recipient_id   UUID REFERENCES users(id),
      label          TEXT NOT NULL,
      identifier     TEXT NOT NULL,
      last_used_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
      created_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
      UNIQUE (user_id, identifier)
    );
    CREATE INDEX IF NOT EXISTS idx_frequent_recipients_user
      ON frequent_recipients(user_id, last_used_at DESC);
  `);

  // Agent-fulfilled M-Pesa/Till payouts — for USD-sourced withdrawals,
  // where Paystack's own balance can't be trusted to cover the payout
  // (Stripe/Waafi money never reaches it). A real P2P FX marketplace, not
  // an anonymous queue: agents post their own live KES-per-USD rate
  // (agent_fx_offers below), the customer browses and picks one, and the
  // order is pre-assigned to that specific agent at creation — they accept
  // or decline, then send the real M-Pesa/Till payment themselves (their
  // own float) and mark it complete. Settlement is a direct swap: the
  // customer's paid USD credits the agent's own usd_balance once
  // completed — the agent's margin is baked into the rate they set, not a
  // separate fee. status flow: PENDING_AGENT (awaiting the assigned
  // agent's accept) -> AGENT_CLAIMED (accepted, fulfilling) -> COMPLETED,
  // or FAILED (declined/refunded).
  await pool.query(`
    ALTER TABLE mobile_money_movements ADD COLUMN IF NOT EXISTS source_currency TEXT;
    ALTER TABLE mobile_money_movements ADD COLUMN IF NOT EXISTS fee_usd NUMERIC(18,2);
    ALTER TABLE mobile_money_movements ADD COLUMN IF NOT EXISTS agent_commission_usd NUMERIC(18,2);
    ALTER TABLE mobile_money_movements ADD COLUMN IF NOT EXISTS agent_id UUID REFERENCES agents(id);
    ALTER TABLE mobile_money_movements ADD COLUMN IF NOT EXISTS claimed_at TIMESTAMPTZ;
    ALTER TABLE mobile_money_movements ADD COLUMN IF NOT EXISTS agent_reference TEXT;
    ALTER TABLE mobile_money_movements ADD COLUMN IF NOT EXISTS locked_rate_kes_per_usd NUMERIC(10,4);
    -- Manual Waafi / M-Pesa payouts (services/payouts.js): what left the
    -- wallet, what the recipient gets, and the admin's proof of payment.
    ALTER TABLE mobile_money_movements ADD COLUMN IF NOT EXISTS source_amount NUMERIC(18,2);
    ALTER TABLE mobile_money_movements ADD COLUMN IF NOT EXISTS payout_currency TEXT;
    ALTER TABLE mobile_money_movements ADD COLUMN IF NOT EXISTS payout_amount NUMERIC(18,2);
    ALTER TABLE mobile_money_movements ADD COLUMN IF NOT EXISTS proof_image BYTEA;
    ALTER TABLE mobile_money_movements ADD COLUMN IF NOT EXISTS proof_content_type TEXT;
    ALTER TABLE mobile_money_movements ADD COLUMN IF NOT EXISTS paid_at TIMESTAMPTZ;
    CREATE INDEX IF NOT EXISTS idx_mobile_money_pending_agent
      ON mobile_money_movements(status, created_at)
      WHERE status = 'PENDING_AGENT';
    ALTER TABLE agent_commissions DROP CONSTRAINT IF EXISTS agent_commissions_kind_check;
    ALTER TABLE agent_commissions
      ADD CONSTRAINT agent_commissions_kind_check
      CHECK (kind IN ('deposit','withdrawal','onboarding','merchant_onboarding','card_issuance','p2p','override','mobile_money_payout','topup'));
    -- A top-up pays its referring agent at most once.
    ALTER TABLE agent_commissions ADD COLUMN IF NOT EXISTS topup_id UUID REFERENCES payment_topups(id);
    CREATE INDEX IF NOT EXISTS idx_agent_commissions_topup ON agent_commissions(topup_id);
    -- When the app last asked this customer for their agent code ("Skip").
    ALTER TABLE users ADD COLUMN IF NOT EXISTS agent_prompt_skipped_at TIMESTAMPTZ;

    -- Friend referrals: an ordinary user who invited this one (by Wallet ID)
    -- earns the same share of each top-up as an agent would.
    ALTER TABLE users ADD COLUMN IF NOT EXISTS referred_by_user_id UUID REFERENCES users(id);
    CREATE TABLE IF NOT EXISTS referral_rewards (
      id               UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      referrer_user_id UUID NOT NULL REFERENCES users(id),
      referred_user_id UUID NOT NULL REFERENCES users(id),
      topup_id         UUID NOT NULL UNIQUE REFERENCES payment_topups(id),
      currency         TEXT NOT NULL,
      amount           NUMERIC(18,2) NOT NULL,
      created_at       TIMESTAMPTZ NOT NULL DEFAULT now()
    );
    CREATE INDEX IF NOT EXISTS idx_referral_rewards_referrer ON referral_rewards(referrer_user_id);

    -- Fareenn stablecoins (phase 1): USDT / USDC balances held on Fareenn's
    -- own books, bought and sold against the customer's USD / KES wallet.
    -- Off until an admin turns it on (enabled = FALSE by default).
    CREATE TABLE IF NOT EXISTS stablecoin_settings (
      id               INT PRIMARY KEY DEFAULT 1 CHECK (id = 1),
      enabled          BOOLEAN NOT NULL DEFAULT FALSE,
      spread_percent   NUMERIC(6,3) NOT NULL DEFAULT 1.0 CHECK (spread_percent >= 0 AND spread_percent < 20),
      min_usd          NUMERIC(18,2) NOT NULL DEFAULT 1 CHECK (min_usd > 0),
      daily_limit_usd  NUMERIC(18,2) NOT NULL DEFAULT 1000 CHECK (daily_limit_usd > 0),
      updated_by       UUID REFERENCES users(id),
      updated_at       TIMESTAMPTZ NOT NULL DEFAULT now()
    );
    INSERT INTO stablecoin_settings (id) VALUES (1) ON CONFLICT (id) DO NOTHING;
    -- Test phase: only these Wallet IDs may convert into USDT / USDC.
    ALTER TABLE stablecoin_settings ADD COLUMN IF NOT EXISTS testers_only BOOLEAN NOT NULL DEFAULT TRUE;
    ALTER TABLE stablecoin_settings ADD COLUMN IF NOT EXISTS tester_wallets TEXT[] NOT NULL DEFAULT '{}';
    ALTER TABLE stablecoin_settings ADD COLUMN IF NOT EXISTS withdrawals_need_approval BOOLEAN NOT NULL DEFAULT TRUE;
    -- Launch (once): USDT / USDC on for every customer. After this the admin
    -- screen's switches decide; this never runs again.
    ALTER TABLE stablecoin_settings ADD COLUMN IF NOT EXISTS launched BOOLEAN NOT NULL DEFAULT FALSE;
    UPDATE stablecoin_settings SET enabled = TRUE, testers_only = FALSE, launched = TRUE WHERE launched = FALSE;

    CREATE TABLE IF NOT EXISTS stablecoin_balances (
      user_id  UUID NOT NULL REFERENCES users(id),
      asset    TEXT NOT NULL CHECK (asset IN ('USDT','USDC')),
      amount   NUMERIC(18,2) NOT NULL DEFAULT 0 CHECK (amount >= 0),
      PRIMARY KEY (user_id, asset)
    );

    CREATE TABLE IF NOT EXISTS stablecoin_trades (
      id             UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      user_id        UUID NOT NULL REFERENCES users(id),
      side           TEXT NOT NULL CHECK (side IN ('BUY','SELL')),
      asset          TEXT NOT NULL CHECK (asset IN ('USDT','USDC')),
      fiat_currency  TEXT NOT NULL CHECK (fiat_currency IN ('USD','KES')),
      fiat_amount    NUMERIC(18,2) NOT NULL CHECK (fiat_amount > 0),
      coin_amount    NUMERIC(18,2) NOT NULL CHECK (coin_amount > 0),
      usd_value      NUMERIC(18,2) NOT NULL,
      spread_usd     NUMERIC(18,2) NOT NULL,
      spread_percent NUMERIC(6,3) NOT NULL,
      created_at     TIMESTAMPTZ NOT NULL DEFAULT now()
    );
    CREATE INDEX IF NOT EXISTS idx_stablecoin_trades_user ON stablecoin_trades(user_id, created_at DESC);
    -- TRUE when converted behind the scenes to cover a payment.
    ALTER TABLE stablecoin_trades ADD COLUMN IF NOT EXISTS auto BOOLEAN NOT NULL DEFAULT FALSE;

    -- Real USDT / USDC arriving on Fareenn's Binance account. One shared
    -- address per network, so each deposit is announced first ("intent")
    -- with an exact amount (unique cents) that identifies the customer.
    CREATE TABLE IF NOT EXISTS stablecoin_deposit_intents (
      id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      user_id     UUID NOT NULL REFERENCES users(id),
      asset       TEXT NOT NULL CHECK (asset IN ('USDT','USDC')),
      network     TEXT NOT NULL,
      amount      NUMERIC(18,2) NOT NULL CHECK (amount > 0),
      status      TEXT NOT NULL DEFAULT 'OPEN' CHECK (status IN ('OPEN','CREDITED','EXPIRED','CANCELLED')),
      expires_at  TIMESTAMPTZ NOT NULL,
      created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
    );
    CREATE INDEX IF NOT EXISTS idx_sc_intents_open ON stablecoin_deposit_intents(asset, network, amount) WHERE status = 'OPEN';
    CREATE INDEX IF NOT EXISTS idx_sc_intents_user ON stablecoin_deposit_intents(user_id, created_at DESC);

    CREATE TABLE IF NOT EXISTS stablecoin_deposits (
      id           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      binance_id   TEXT NOT NULL UNIQUE,
      user_id      UUID REFERENCES users(id),
      intent_id    UUID REFERENCES stablecoin_deposit_intents(id),
      asset        TEXT NOT NULL,
      network      TEXT NOT NULL,
      amount       NUMERIC(18,6) NOT NULL,
      tx_id        TEXT,
      status       TEXT NOT NULL CHECK (status IN ('CREDITED','UNMATCHED')),
      credited_by  UUID REFERENCES users(id),
      created_at   TIMESTAMPTZ NOT NULL DEFAULT now()
    );

    CREATE TABLE IF NOT EXISTS stablecoin_withdrawals (
      id           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      user_id      UUID NOT NULL REFERENCES users(id),
      asset        TEXT NOT NULL CHECK (asset IN ('USDT','USDC')),
      network      TEXT NOT NULL,
      address      TEXT NOT NULL,
      amount       NUMERIC(18,2) NOT NULL CHECK (amount > 0),
      network_fee  NUMERIC(18,6) NOT NULL DEFAULT 0,
      status       TEXT NOT NULL CHECK (status IN ('PENDING_APPROVAL','SENDING','SENT','FAILED','REJECTED')),
      binance_id   TEXT,
      tx_id        TEXT,
      error        TEXT,
      reviewed_by  UUID REFERENCES users(id),
      created_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
      updated_at   TIMESTAMPTZ NOT NULL DEFAULT now()
    );
    CREATE INDEX IF NOT EXISTS idx_sc_withdrawals_user ON stablecoin_withdrawals(user_id, created_at DESC);
    CREATE INDEX IF NOT EXISTS idx_sc_withdrawals_status ON stablecoin_withdrawals(status);

    CREATE TABLE IF NOT EXISTS agent_fx_offers (
      id                UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      agent_id          UUID NOT NULL UNIQUE REFERENCES agents(id),
      rate_kes_per_usd  NUMERIC(10,4) NOT NULL CHECK (rate_kes_per_usd > 0),
      min_usd           NUMERIC(18,2) NOT NULL DEFAULT 1,
      max_usd           NUMERIC(18,2) NOT NULL DEFAULT 1000,
      active            BOOLEAN NOT NULL DEFAULT TRUE,
      created_at        TIMESTAMPTZ NOT NULL DEFAULT now(),
      updated_at        TIMESTAMPTZ NOT NULL DEFAULT now()
    );
    CREATE INDEX IF NOT EXISTS idx_agent_fx_offers_active
      ON agent_fx_offers(active, rate_kes_per_usd DESC)
      WHERE active = TRUE;
    ALTER TABLE mobile_money_movements
      ADD COLUMN IF NOT EXISTS agent_fx_offer_id UUID REFERENCES agent_fx_offers(id);
  `);

  // Per-agent product controls: which direction(s) of the FX marketplace an
  // agent is allowed to operate. "wants_*" is what the applicant requested
  // at apply time (shown to whoever reviews the application); "can_*" is
  // what's actually been granted — defaults to FALSE even on approval, so
  // approving an agent is a deliberate product decision, not a blanket
  // unlock. can_provide_kes is nullable-then-backfilled rather than
  // defaulted straight to a value, so agents approved before this migration
  // (who could only ever operate the KES-out direction) keep working
  // without every restart re-granting a capability an admin later revoked.
  await pool.query(`
    ALTER TABLE agents ADD COLUMN IF NOT EXISTS wants_provide_kes BOOLEAN NOT NULL DEFAULT TRUE;
    ALTER TABLE agents ADD COLUMN IF NOT EXISTS wants_provide_usd BOOLEAN NOT NULL DEFAULT FALSE;
    ALTER TABLE agents ADD COLUMN IF NOT EXISTS can_provide_usd BOOLEAN NOT NULL DEFAULT FALSE;
    ALTER TABLE agents ADD COLUMN IF NOT EXISTS can_provide_kes BOOLEAN;
    UPDATE agents SET can_provide_kes = TRUE WHERE status = 'ACTIVE' AND can_provide_kes IS NULL;
    UPDATE agents SET can_provide_kes = FALSE WHERE can_provide_kes IS NULL;
    ALTER TABLE agents ALTER COLUMN can_provide_kes SET DEFAULT FALSE;
    ALTER TABLE agents ALTER COLUMN can_provide_kes SET NOT NULL;
  `);

  // agent_fx_offers becomes direction-aware: an agent can post up to two
  // live rates, one per direction they're allowed to operate (see can_*
  // above). Replaces the old one-offer-per-agent UNIQUE(agent_id) with
  // UNIQUE(agent_id, direction).
  await pool.query(`
    ALTER TABLE agent_fx_offers ADD COLUMN IF NOT EXISTS direction TEXT NOT NULL DEFAULT 'AGENT_PROVIDES_KES';
    ALTER TABLE agent_fx_offers DROP CONSTRAINT IF EXISTS agent_fx_offers_direction_check;
    ALTER TABLE agent_fx_offers ADD CONSTRAINT agent_fx_offers_direction_check
      CHECK (direction IN ('AGENT_PROVIDES_KES','AGENT_PROVIDES_USD'));
    ALTER TABLE agent_fx_offers DROP CONSTRAINT IF EXISTS agent_fx_offers_agent_id_key;
    ALTER TABLE agent_fx_offers DROP CONSTRAINT IF EXISTS agent_fx_offers_agent_direction_key;
    ALTER TABLE agent_fx_offers ADD CONSTRAINT agent_fx_offers_agent_direction_key UNIQUE (agent_id, direction);
  `);

  // Reverse-direction marketplace: agent provides USD (credits the
  // customer's Fareenn wallet), customer provides real KES. Real Binance-P2P
  // escrow semantics: the agent's USD is reserved (debited into escrow) the
  // moment the order is created — not just checked-and-debited at the end —
  // so a customer who starts paying is guaranteed the USD is actually
  // available, and an agent can't overcommit the same float across several
  // orders at once. status flow: PENDING_PAYMENT (escrowed, customer
  // hasn't paid yet) -> PROOF_SUBMITTED (customer sent KES, uploaded
  // proof) -> RELEASED (agent verified receipt, escrow pays out to the
  // customer) or REJECTED (bad/missing proof, escrow refunds the agent,
  // customer can resubmit) or CANCELLED (customer backed out, escrow
  // refunds the agent).
  await pool.query(`
    CREATE TABLE IF NOT EXISTS agent_usd_topup_orders (
      id                       UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      customer_id              UUID NOT NULL REFERENCES users(id),
      agent_id                 UUID NOT NULL REFERENCES agents(id),
      agent_fx_offer_id        UUID REFERENCES agent_fx_offers(id),
      rail                     TEXT NOT NULL DEFAULT 'M-Pesa',
      amount_usd               NUMERIC(18,2) NOT NULL CHECK (amount_usd > 0),
      amount_kes               NUMERIC(18,2) NOT NULL CHECK (amount_kes > 0),
      locked_rate_kes_per_usd  NUMERIC(10,4) NOT NULL,
      status                   TEXT NOT NULL DEFAULT 'PENDING_PAYMENT'
                                CHECK (status IN ('PENDING_PAYMENT','PROOF_SUBMITTED','RELEASED','REJECTED','CANCELLED')),
      payment_proof            TEXT,
      payment_reference        TEXT,
      admin_note               TEXT,
      created_at               TIMESTAMPTZ NOT NULL DEFAULT now(),
      updated_at               TIMESTAMPTZ NOT NULL DEFAULT now()
    );
    CREATE INDEX IF NOT EXISTS idx_agent_usd_topup_customer ON agent_usd_topup_orders(customer_id, created_at DESC);
    CREATE INDEX IF NOT EXISTS idx_agent_usd_topup_agent ON agent_usd_topup_orders(agent_id, status, created_at DESC);

    CREATE TABLE IF NOT EXISTS agent_usd_topup_order_messages (
      id         UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      order_id   UUID NOT NULL REFERENCES agent_usd_topup_orders(id),
      sender_id  UUID NOT NULL REFERENCES users(id),
      body       TEXT NOT NULL,
      created_at TIMESTAMPTZ NOT NULL DEFAULT now()
    );
    CREATE INDEX IF NOT EXISTS idx_agent_usd_topup_order_messages_order
      ON agent_usd_topup_order_messages(order_id, created_at);
  `);

  // Onboarding KYC: personal details captured right after Google sign-in,
  // plus the ID document kept privately in the database (never in a public
  // bucket) for compliance review. Also records when an agent was linked.
  await pool.query(`
    ALTER TABLE users ADD COLUMN IF NOT EXISTS gender TEXT;
    ALTER TABLE users ADD COLUMN IF NOT EXISTS address TEXT;
    ALTER TABLE users ADD COLUMN IF NOT EXISTS kyc_status TEXT;
    ALTER TABLE users ADD COLUMN IF NOT EXISTS kyc_submitted_at TIMESTAMPTZ;
    ALTER TABLE users ADD COLUMN IF NOT EXISTS agent_linked_at TIMESTAMPTZ;

    CREATE TABLE IF NOT EXISTS kyc_documents (
      id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      user_id       UUID NOT NULL REFERENCES users(id),
      doc_type      TEXT NOT NULL,
      doc_number    TEXT NOT NULL,
      image         BYTEA NOT NULL,
      content_type  TEXT NOT NULL,
      status        TEXT NOT NULL DEFAULT 'PENDING_REVIEW'
                     CHECK (status IN ('PENDING_REVIEW','APPROVED','REJECTED')),
      created_at    TIMESTAMPTZ NOT NULL DEFAULT now()
    );
    CREATE INDEX IF NOT EXISTS idx_kyc_documents_user ON kyc_documents(user_id, created_at DESC);

    -- Both sides of the document plus a photo of the customer.
    ALTER TABLE kyc_documents ADD COLUMN IF NOT EXISTS back_image BYTEA;
    ALTER TABLE kyc_documents ADD COLUMN IF NOT EXISTS back_content_type TEXT;
    ALTER TABLE kyc_documents ADD COLUMN IF NOT EXISTS selfie_image BYTEA;
    ALTER TABLE kyc_documents ADD COLUMN IF NOT EXISTS selfie_content_type TEXT;
    ALTER TABLE kyc_documents DROP CONSTRAINT IF EXISTS kyc_documents_doc_type_check;
    ALTER TABLE kyc_documents ADD CONSTRAINT kyc_documents_doc_type_check
      CHECK (doc_type IN ('nira_id','passport','national_id','driving_licence'));

    -- Short Fareenn account number (Wallet ID). Now a sequential number per
    -- user in sign-up order (0001, 0002, …), see next_wallet_id() below.
    ALTER TABLE users ADD COLUMN IF NOT EXISTS region_code TEXT;
    ALTER TABLE users ADD COLUMN IF NOT EXISTS wallet_number TEXT;
    ALTER TABLE users ADD COLUMN IF NOT EXISTS kyc_reviewed_by UUID REFERENCES users(id);
    ALTER TABLE users ADD COLUMN IF NOT EXISTS kyc_reviewed_at TIMESTAMPTZ;
    ALTER TABLE users ADD COLUMN IF NOT EXISTS kyc_reject_reason TEXT;
    -- Sign-up contact step: Apple's hidden relay address is kept here once the
    -- customer gives their real email, which becomes users.email.
    ALTER TABLE users ADD COLUMN IF NOT EXISTS apple_relay_email TEXT;
    ALTER TABLE users ADD COLUMN IF NOT EXISTS contact_completed_at TIMESTAMPTZ;
    CREATE UNIQUE INDEX IF NOT EXISTS idx_users_wallet_number ON users(wallet_number)
      WHERE wallet_number IS NOT NULL;
    CREATE TABLE IF NOT EXISTS wallet_number_counters (
      prefix      TEXT PRIMARY KEY,
      last_serial INT  NOT NULL DEFAULT 0
    );

    -- Fareenn closed-loop NFC tap cards. The card holds only its UID and a
    -- random token; money always stays in the wallet.
    CREATE TABLE IF NOT EXISTS nfc_cards (
      id               UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      uid              TEXT NOT NULL UNIQUE,
      token            TEXT NOT NULL UNIQUE,
      user_id          UUID REFERENCES users(id),
      label            TEXT,
      status           TEXT NOT NULL DEFAULT 'ACTIVE' CHECK (status IN ('ACTIVE','FROZEN','BLOCKED')),
      per_tx_limit_usd NUMERIC(18,2) NOT NULL DEFAULT 100,
      daily_limit_usd  NUMERIC(18,2) NOT NULL DEFAULT 300,
      pin_failures     INT NOT NULL DEFAULT 0,
      issued_by        UUID REFERENCES users(id),
      created_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
      last_used_at     TIMESTAMPTZ
    );
    CREATE INDEX IF NOT EXISTS idx_nfc_cards_user ON nfc_cards(user_id);
    ALTER TABLE nfc_cards ADD COLUMN IF NOT EXISTS card_number TEXT;
    ALTER TABLE nfc_cards ADD COLUMN IF NOT EXISTS expiry TEXT;
    ALTER TABLE nfc_cards ADD COLUMN IF NOT EXISTS cvc_enc TEXT;
    ALTER TABLE nfc_cards ADD COLUMN IF NOT EXISTS chip_type TEXT;
    -- Tap and pay has no PIN, so new cards get contactless-style limits.
    ALTER TABLE nfc_cards ALTER COLUMN per_tx_limit_usd SET DEFAULT 50;
    ALTER TABLE nfc_cards ALTER COLUMN daily_limit_usd SET DEFAULT 150;
    CREATE UNIQUE INDEX IF NOT EXISTS idx_nfc_cards_number ON nfc_cards(card_number) WHERE card_number IS NOT NULL;
    CREATE TABLE IF NOT EXISTS nfc_card_transactions (
      id           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      card_id      UUID NOT NULL REFERENCES nfc_cards(id),
      merchant_id  UUID REFERENCES merchants(id),
      payment_id   UUID REFERENCES merchant_payments(id),
      amount       NUMERIC(18,2) NOT NULL,
      currency     TEXT NOT NULL,
      amount_usd   NUMERIC(18,2),
      status       TEXT NOT NULL,
      reason       TEXT,
      created_at   TIMESTAMPTZ NOT NULL DEFAULT now()
    );
    CREATE INDEX IF NOT EXISTS idx_nfc_card_tx_card ON nfc_card_transactions(card_id, created_at DESC);
  `);

  // Failed sign-ins: recorded alongside login/logout so admin can see
  // brute-force attempts and users locked out. user_id stays NULL when the
  // identifier didn't match any account; `identifier` keeps what was typed.
  await pool.query(`
    ALTER TABLE login_events DROP CONSTRAINT IF EXISTS login_events_event_type_check;
    ALTER TABLE login_events ADD CONSTRAINT login_events_event_type_check
      CHECK (event_type IN ('login','logout','login_failed'));
    ALTER TABLE login_events ADD COLUMN IF NOT EXISTS identifier TEXT;
    ALTER TABLE login_events ADD COLUMN IF NOT EXISTS failure_reason TEXT;
    CREATE INDEX IF NOT EXISTS idx_login_events_failed
      ON login_events(created_at DESC) WHERE event_type = 'login_failed';
  `);

  // In-app notification inbox — every notifyUser() call lands here, so a
  // user reachable only through the app (no Telegram, no verified email)
  // still receives every notification.
  await pool.query(`
    CREATE TABLE IF NOT EXISTS notifications (
      id         UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      user_id    UUID NOT NULL REFERENCES users(id),
      kind       TEXT NOT NULL DEFAULT 'general',
      title      TEXT NOT NULL,
      body       TEXT NOT NULL DEFAULT '',
      data       JSONB,
      read_at    TIMESTAMPTZ,
      created_at TIMESTAMPTZ NOT NULL DEFAULT now()
    );
    CREATE INDEX IF NOT EXISTS idx_notifications_user ON notifications(user_id, created_at DESC);
    CREATE INDEX IF NOT EXISTS idx_notifications_unread ON notifications(user_id) WHERE read_at IS NULL;
  `);

  // Social: follow other Fareenn users and message them directly.
  await pool.query(`
    CREATE TABLE IF NOT EXISTS follows (
      follower_id UUID NOT NULL REFERENCES users(id),
      followee_id UUID NOT NULL REFERENCES users(id),
      created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
      PRIMARY KEY (follower_id, followee_id),
      CHECK (follower_id <> followee_id)
    );
    CREATE INDEX IF NOT EXISTS idx_follows_followee ON follows(followee_id);

    CREATE TABLE IF NOT EXISTS direct_messages (
      id           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      sender_id    UUID NOT NULL REFERENCES users(id),
      recipient_id UUID NOT NULL REFERENCES users(id),
      body         TEXT NOT NULL CHECK (length(body) BETWEEN 1 AND 2000),
      read_at      TIMESTAMPTZ,
      created_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
      CHECK (sender_id <> recipient_id)
    );
    CREATE INDEX IF NOT EXISTS idx_dm_pair ON direct_messages(
      LEAST(sender_id, recipient_id), GREATEST(sender_id, recipient_id), created_at DESC);
    CREATE INDEX IF NOT EXISTS idx_dm_recipient_unread ON direct_messages(recipient_id) WHERE read_at IS NULL;
  `);

  // Safety for user-to-user chat (App Store guideline 1.2): people can block
  // someone (no messages either way) and report them; every report also opens
  // a support ticket so staff see it in the Admin Portal.
  await pool.query(`
    CREATE TABLE IF NOT EXISTS user_blocks (
      blocker_id UUID NOT NULL REFERENCES users(id),
      blocked_id UUID NOT NULL REFERENCES users(id),
      created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
      PRIMARY KEY (blocker_id, blocked_id),
      CHECK (blocker_id <> blocked_id)
    );
    CREATE INDEX IF NOT EXISTS idx_user_blocks_blocked ON user_blocks(blocked_id);

    CREATE TABLE IF NOT EXISTS user_reports (
      id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      reporter_id UUID NOT NULL REFERENCES users(id),
      reported_id UUID NOT NULL REFERENCES users(id),
      message_id  UUID,
      reason      TEXT NOT NULL,
      details     TEXT,
      ticket_id   UUID,
      status      TEXT NOT NULL DEFAULT 'OPEN',
      created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
    );

    -- Firebase Cloud Messaging device tokens (iPhone / Android push).
    CREATE TABLE IF NOT EXISTS push_tokens (
      token      TEXT PRIMARY KEY,
      user_id    UUID NOT NULL REFERENCES users(id),
      platform   TEXT NOT NULL DEFAULT 'unknown',
      updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
    );
    CREATE INDEX IF NOT EXISTS idx_push_tokens_user ON push_tokens(user_id);
  `);

  // Messages to Fareenn and issue reports: one ticket per conversation,
  // answered by admin / support staff.
  await pool.query(`
    CREATE TABLE IF NOT EXISTS support_tickets (
      id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      user_id     UUID NOT NULL REFERENCES users(id),
      kind        TEXT NOT NULL DEFAULT 'message' CHECK (kind IN ('message','issue')),
      category    TEXT,
      subject     TEXT NOT NULL,
      status      TEXT NOT NULL DEFAULT 'OPEN' CHECK (status IN ('OPEN','ANSWERED','CLOSED')),
      assigned_to UUID REFERENCES users(id),
      created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
      updated_at  TIMESTAMPTZ NOT NULL DEFAULT now()
    );
    CREATE INDEX IF NOT EXISTS idx_support_tickets_user ON support_tickets(user_id, updated_at DESC);
    CREATE INDEX IF NOT EXISTS idx_support_tickets_status ON support_tickets(status, updated_at DESC);

    CREATE TABLE IF NOT EXISTS support_ticket_messages (
      id         UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      ticket_id  UUID NOT NULL REFERENCES support_tickets(id),
      sender_id  UUID NOT NULL REFERENCES users(id),
      from_staff BOOLEAN NOT NULL DEFAULT FALSE,
      body       TEXT NOT NULL CHECK (length(body) BETWEEN 1 AND 4000),
      created_at TIMESTAMPTZ NOT NULL DEFAULT now()
    );
    CREATE INDEX IF NOT EXISTS idx_support_msgs_ticket ON support_ticket_messages(ticket_id, created_at);
  `);

  // Separate accounts (services/accounts.js): a Business account per
  // merchant and an Agent float per agent, apart from the owner's wallet.
  // Both start at 0 — past sales stay where they already landed.
  await pool.query(`
    ALTER TABLE merchants ADD COLUMN IF NOT EXISTS balance_usd NUMERIC(18,2) NOT NULL DEFAULT 0;
    ALTER TABLE merchants ADD COLUMN IF NOT EXISTS balance_kes NUMERIC(18,2) NOT NULL DEFAULT 0;
    ALTER TABLE agents ADD COLUMN IF NOT EXISTS float_usd NUMERIC(18,2) NOT NULL DEFAULT 0;
    ALTER TABLE agents ADD COLUMN IF NOT EXISTS float_kes NUMERIC(18,2) NOT NULL DEFAULT 0;
    ALTER TABLE merchants DROP CONSTRAINT IF EXISTS merchants_balance_nonneg;
    ALTER TABLE merchants ADD CONSTRAINT merchants_balance_nonneg CHECK (balance_usd >= 0 AND balance_kes >= 0);
    ALTER TABLE agents DROP CONSTRAINT IF EXISTS agents_float_nonneg;
    ALTER TABLE agents ADD CONSTRAINT agents_float_nonneg CHECK (float_usd >= 0 AND float_kes >= 0);

    -- Moves between a person's wallet and their Business / Agent account.
    CREATE TABLE IF NOT EXISTS account_transfers (
      id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      user_id     UUID NOT NULL REFERENCES users(id),
      account     TEXT NOT NULL CHECK (account IN ('business','agent_float','agent_commission')),
      account_ref UUID NOT NULL,
      direction   TEXT NOT NULL CHECK (direction IN ('to_wallet','from_wallet','admin_fund')),
      currency    TEXT NOT NULL CHECK (currency IN ('USD','KES')),
      amount      NUMERIC(18,2) NOT NULL CHECK (amount > 0),
      note        TEXT,
      created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
    );
    CREATE INDEX IF NOT EXISTS idx_account_transfers_ref ON account_transfers(account_ref, created_at DESC);

    -- Phone-to-phone "tap to pay": the merchant's phone opens a session and
    -- broadcasts its code over Bluetooth; the customer's phone that touches
    -- it claims the code and pays from its virtual card.
    CREATE TABLE IF NOT EXISTS tap_sessions (
      id           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      code         TEXT NOT NULL,
      merchant_id  UUID NOT NULL REFERENCES merchants(id),
      cashier_id   UUID NOT NULL REFERENCES users(id),
      amount       NUMERIC(18,2) NOT NULL CHECK (amount > 0),
      currency     TEXT NOT NULL CHECK (currency IN ('USD','KES')),
      status       TEXT NOT NULL DEFAULT 'WAITING'
                   CHECK (status IN ('WAITING','PAID','CANCELLED','EXPIRED')),
      payer_id     UUID REFERENCES users(id),
      receipt      JSONB,
      created_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
      expires_at   TIMESTAMPTZ NOT NULL,
      paid_at      TIMESTAMPTZ
    );
    CREATE UNIQUE INDEX IF NOT EXISTS idx_tap_sessions_waiting_code
      ON tap_sessions(code) WHERE status = 'WAITING';
  `);

  // Every user has a default virtual Fareenn card tied to their wallet —
  // their phone acts as that card for tap-to-pay. Backfills anyone missing
  // one (new users get theirs from services/cards.ensureVirtualCard).
  await pool.query(`
    INSERT INTO nfc_cards (uid, token, user_id, label, chip_type)
    SELECT 'F0' || upper(substr(md5(random()::text || u.id::text), 1, 12)),
           md5(random()::text || u.id::text) || md5(u.id::text || random()::text),
           u.id, 'Fareenn virtual card', 'VIRTUAL'
      FROM users u
     WHERE NOT EXISTS (
       SELECT 1 FROM nfc_cards c WHERE c.user_id = u.id AND c.chip_type = 'VIRTUAL')
  `);

  // Wallet IDs: every user has a short sequential Wallet ID — 0001, 0002, …
  // (4 digits, growing past 9999) — in sign-up order. New users get the next
  // one from the column default, however they sign up. The one-time
  // renumbering below replaced the old approval-based IDs (e.g. 0201).
  await pool.query(`
    CREATE SEQUENCE IF NOT EXISTS wallet_id_seq;
    CREATE OR REPLACE FUNCTION next_wallet_id() RETURNS TEXT
      LANGUAGE plpgsql AS $fn$
      DECLARE n BIGINT;
      BEGIN
        n := nextval('wallet_id_seq');
        RETURN CASE WHEN n < 10000 THEN lpad(n::text, 4, '0') ELSE n::text END;
      END
      $fn$;
    CREATE TABLE IF NOT EXISTS app_migrations (
      name   TEXT PRIMARY KEY,
      ran_at TIMESTAMPTZ NOT NULL DEFAULT now()
    );
  `);
  {
    const client = await pool.connect();
    try {
      await client.query('BEGIN');
      await client.query("SELECT pg_advisory_xact_lock(hashtext('sequential_wallet_ids'))");
      const done = await client.query(
        "SELECT 1 FROM app_migrations WHERE name = 'sequential_wallet_ids'",
      );
      if (done.rows.length === 0) {
        await client.query('UPDATE users SET wallet_number = NULL');
        await client.query(`
          WITH ordered AS (
            SELECT id, row_number() OVER (ORDER BY created_at, id) AS n FROM users
          )
          UPDATE users u
             SET wallet_number = CASE WHEN o.n < 10000 THEN lpad(o.n::text, 4, '0') ELSE o.n::text END
            FROM ordered o
           WHERE u.id = o.id
        `);
        await client.query(`
          SELECT setval('wallet_id_seq', GREATEST((SELECT count(*) FROM users), 1),
                        (SELECT count(*) FROM users) > 0)
        `);
        await client.query("INSERT INTO app_migrations (name) VALUES ('sequential_wallet_ids')");
        console.log('[db] assigned sequential Wallet IDs to existing users');
      }
      await client.query('COMMIT');
    } catch (err) {
      await client.query('ROLLBACK').catch(() => {});
      throw err;
    } finally {
      client.release();
    }
  }
  await pool.query(`
    ALTER TABLE users ALTER COLUMN wallet_number SET DEFAULT next_wallet_id();
    UPDATE users SET wallet_number = next_wallet_id() WHERE wallet_number IS NULL;
  `);

  // Merchant IDs: every business has a short sequential Merchant ID — 001,
  // 002, … (3 digits, growing past 999) — in the order it was created.
  // Customers type it on Pay. Three digits tell it apart from a person's
  // 4-digit Wallet ID (0001) and the 6-digit till number, which still works.
  await pool.query(`
    CREATE SEQUENCE IF NOT EXISTS merchant_id_seq;
    CREATE OR REPLACE FUNCTION next_merchant_id() RETURNS TEXT
      LANGUAGE plpgsql AS $fn$
      DECLARE n BIGINT;
      BEGIN
        n := nextval('merchant_id_seq');
        RETURN CASE WHEN n < 1000 THEN lpad(n::text, 3, '0') ELSE n::text END;
      END
      $fn$;
    ALTER TABLE merchants ADD COLUMN IF NOT EXISTS merchant_number TEXT;
    CREATE UNIQUE INDEX IF NOT EXISTS idx_merchants_merchant_number ON merchants(merchant_number);
  `);
  {
    const client = await pool.connect();
    try {
      await client.query('BEGIN');
      await client.query("SELECT pg_advisory_xact_lock(hashtext('sequential_merchant_ids'))");
      const done = await client.query(
        "SELECT 1 FROM app_migrations WHERE name = 'sequential_merchant_ids'",
      );
      if (done.rows.length === 0) {
        await client.query(`
          WITH ordered AS (
            SELECT id, row_number() OVER (ORDER BY created_at, id) AS n FROM merchants
          )
          UPDATE merchants m
             SET merchant_number = CASE WHEN o.n < 1000 THEN lpad(o.n::text, 3, '0') ELSE o.n::text END
            FROM ordered o
           WHERE m.id = o.id
        `);
        await client.query(`
          SELECT setval('merchant_id_seq', GREATEST((SELECT count(*) FROM merchants), 1),
                        (SELECT count(*) FROM merchants) > 0)
        `);
        await client.query("INSERT INTO app_migrations (name) VALUES ('sequential_merchant_ids')");
        console.log('[db] assigned sequential Merchant IDs to existing merchants');
      }
      await client.query('COMMIT');
    } catch (err) {
      await client.query('ROLLBACK').catch(() => {});
      throw err;
    } finally {
      client.release();
    }
  }
  await pool.query(`
    ALTER TABLE merchants ALTER COLUMN merchant_number SET DEFAULT next_merchant_id();
    UPDATE merchants SET merchant_number = next_merchant_id() WHERE merchant_number IS NULL;
  `);

  // Sole super-admin: keep this the only account with role='admin'. Runs
  // every boot so it's self-healing across environments/DB resets.
  await pool.query(
    `UPDATE users SET role = 'admin' WHERE LOWER(email) = $1 AND role IS DISTINCT FROM 'admin'`,
    [config.adminEmail],
  );
  await pool.query(
    `UPDATE users SET role = 'customer' WHERE LOWER(email) IS DISTINCT FROM $1 AND role = 'admin'`,
    [config.adminEmail],
  );

  // Digital banking: opt-in area with a yearly spending plan, budgets,
  // savings / investment goals and planned loans (admin approves, pays each
  // planned item and uploads the proof).
  await pool.query(`
    CREATE TABLE IF NOT EXISTS dbank_enrollments (
      user_id        UUID PRIMARY KEY REFERENCES users(id),
      consent_version TEXT NOT NULL,
      consented_at   TIMESTAMPTZ NOT NULL DEFAULT now()
    );
    CREATE TABLE IF NOT EXISTS dbank_plan_items (
      id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      user_id       UUID NOT NULL REFERENCES users(id),
      title         TEXT NOT NULL,
      category      TEXT NOT NULL,
      amount_usd    NUMERIC(18,2) NOT NULL CHECK (amount_usd > 0),
      planned_date  DATE NOT NULL,
      company       TEXT,
      place         TEXT,
      method        TEXT NOT NULL,
      repeat_monthly BOOLEAN NOT NULL DEFAULT FALSE,
      done          BOOLEAN NOT NULL DEFAULT FALSE,
      created_at    TIMESTAMPTZ NOT NULL DEFAULT now()
    );
    CREATE INDEX IF NOT EXISTS idx_dbank_plan_user ON dbank_plan_items(user_id, planned_date);
    CREATE TABLE IF NOT EXISTS dbank_budgets (
      user_id       UUID NOT NULL REFERENCES users(id),
      category      TEXT NOT NULL,
      monthly_limit NUMERIC(18,2) NOT NULL CHECK (monthly_limit >= 0),
      PRIMARY KEY (user_id, category)
    );
    CREATE TABLE IF NOT EXISTS dbank_goals (
      id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      user_id       UUID NOT NULL REFERENCES users(id),
      name          TEXT NOT NULL,
      kind          TEXT NOT NULL CHECK (kind IN ('SAVINGS','INVESTMENT')),
      target_usd    NUMERIC(18,2) NOT NULL CHECK (target_usd > 0),
      monthly_usd   NUMERIC(18,2) NOT NULL DEFAULT 0,
      expected_return_percent NUMERIC(6,2) NOT NULL DEFAULT 0,
      saved_usd     NUMERIC(18,2) NOT NULL DEFAULT 0,
      target_date   DATE,
      created_at    TIMESTAMPTZ NOT NULL DEFAULT now()
    );
    CREATE TABLE IF NOT EXISTS dbank_loan_settings (
      id               INT PRIMARY KEY DEFAULT 1 CHECK (id = 1),
      enabled          BOOLEAN NOT NULL DEFAULT TRUE,
      fee_percent      NUMERIC(6,2) NOT NULL DEFAULT 10,
      min_amount_usd   NUMERIC(18,2) NOT NULL DEFAULT 50,
      max_amount_usd   NUMERIC(18,2) NOT NULL DEFAULT 2000,
      max_term_months  INT NOT NULL DEFAULT 24,
      max_apr_percent  NUMERIC(6,2) NOT NULL DEFAULT 36
    );
    INSERT INTO dbank_loan_settings (id) VALUES (1) ON CONFLICT (id) DO NOTHING;
    CREATE TABLE IF NOT EXISTS dbank_loans (
      id             UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      user_id        UUID NOT NULL REFERENCES users(id),
      amount_usd     NUMERIC(18,2) NOT NULL CHECK (amount_usd > 0),
      fee_percent    NUMERIC(6,2) NOT NULL,
      fee_usd        NUMERIC(18,2) NOT NULL,
      total_due_usd  NUMERIC(18,2) NOT NULL,
      repaid_usd     NUMERIC(18,2) NOT NULL DEFAULT 0,
      term_months    INT NOT NULL,
      first_due_date DATE NOT NULL,
      apr_percent    NUMERIC(8,2) NOT NULL,
      purpose        TEXT,
      status         TEXT NOT NULL DEFAULT 'PENDING'
                     CHECK (status IN ('PENDING','APPROVED','ACTIVE','REPAID','REJECTED','CANCELLED')),
      admin_note     TEXT,
      reviewed_by    UUID REFERENCES users(id),
      reviewed_at    TIMESTAMPTZ,
      created_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
      updated_at     TIMESTAMPTZ NOT NULL DEFAULT now()
    );
    CREATE INDEX IF NOT EXISTS idx_dbank_loans_user ON dbank_loans(user_id, created_at DESC);
    CREATE INDEX IF NOT EXISTS idx_dbank_loans_status ON dbank_loans(status, created_at);
    CREATE TABLE IF NOT EXISTS dbank_loan_items (
      id             UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      loan_id        UUID NOT NULL REFERENCES dbank_loans(id),
      position       INT NOT NULL,
      title          TEXT NOT NULL,
      amount_usd     NUMERIC(18,2) NOT NULL CHECK (amount_usd > 0),
      method         TEXT NOT NULL,
      company        TEXT,
      place          TEXT,
      payee          TEXT,
      due_date       DATE NOT NULL,
      status         TEXT NOT NULL DEFAULT 'PENDING' CHECK (status IN ('PENDING','PAID')),
      proof_image    TEXT,
      proof_reference TEXT,
      paid_at        TIMESTAMPTZ,
      paid_by        UUID REFERENCES users(id)
    );
    CREATE INDEX IF NOT EXISTS idx_dbank_items_loan ON dbank_loan_items(loan_id, position);
    CREATE TABLE IF NOT EXISTS dbank_loan_installments (
      loan_id        UUID NOT NULL REFERENCES dbank_loans(id),
      seq            INT NOT NULL,
      due_date       DATE NOT NULL,
      amount_usd     NUMERIC(18,2) NOT NULL,
      paid_usd       NUMERIC(18,2) NOT NULL DEFAULT 0,
      paid_at        TIMESTAMPTZ,
      PRIMARY KEY (loan_id, seq)
    );
  `);

  // Digital banking: sub-accounts, card orders for them, and prepaid monthly bills.
  await pool.query(`
    CREATE TABLE IF NOT EXISTS dbank_subaccounts (
      id           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      user_id      UUID NOT NULL REFERENCES users(id),
      name         TEXT NOT NULL,
      purpose      TEXT,
      color        INT NOT NULL DEFAULT 0,
      balance_usd  NUMERIC(18,2) NOT NULL DEFAULT 0 CHECK (balance_usd >= 0),
      closed_at    TIMESTAMPTZ,
      created_at   TIMESTAMPTZ NOT NULL DEFAULT now()
    );
    CREATE INDEX IF NOT EXISTS idx_dbank_sub_user ON dbank_subaccounts(user_id);
    CREATE TABLE IF NOT EXISTS dbank_subaccount_tx (
      id             UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      subaccount_id  UUID NOT NULL REFERENCES dbank_subaccounts(id),
      kind           TEXT NOT NULL,
      amount_usd     NUMERIC(18,2) NOT NULL,
      note           TEXT,
      created_at     TIMESTAMPTZ NOT NULL DEFAULT now()
    );
    CREATE INDEX IF NOT EXISTS idx_dbank_subtx ON dbank_subaccount_tx(subaccount_id, created_at);
    CREATE TABLE IF NOT EXISTS dbank_card_orders (
      id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      user_id         UUID NOT NULL REFERENCES users(id),
      subaccount_id   UUID NOT NULL REFERENCES dbank_subaccounts(id),
      card_type       TEXT NOT NULL CHECK (card_type IN ('VIRTUAL','PHYSICAL')),
      name_on_card    TEXT NOT NULL,
      phone           TEXT,
      address         TEXT,
      city            TEXT,
      status          TEXT NOT NULL DEFAULT 'REQUESTED' CHECK (status IN ('REQUESTED','ISSUED','REJECTED','CANCELLED')),
      last4           TEXT,
      admin_note      TEXT,
      reviewed_by     UUID REFERENCES users(id),
      reviewed_at     TIMESTAMPTZ,
      created_at      TIMESTAMPTZ NOT NULL DEFAULT now()
    );
    CREATE INDEX IF NOT EXISTS idx_dbank_cards_user ON dbank_card_orders(user_id);
    CREATE TABLE IF NOT EXISTS dbank_bills (
      id                  UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      user_id             UUID NOT NULL REFERENCES users(id),
      title               TEXT NOT NULL,
      category            TEXT NOT NULL DEFAULT 'Other',
      company             TEXT,
      account_ref         TEXT,
      method              TEXT NOT NULL,
      payee               TEXT,
      monthly_usd         NUMERIC(18,2) NOT NULL CHECK (monthly_usd > 0),
      months              INT NOT NULL CHECK (months BETWEEN 1 AND 12),
      day_of_month        INT NOT NULL CHECK (day_of_month BETWEEN 1 AND 28),
      first_due_date      DATE NOT NULL,
      total_usd           NUMERIC(18,2) NOT NULL,
      fund_subaccount_id  UUID REFERENCES dbank_subaccounts(id),
      status              TEXT NOT NULL DEFAULT 'ACTIVE' CHECK (status IN ('ACTIVE','DONE','CANCELLED')),
      created_at          TIMESTAMPTZ NOT NULL DEFAULT now()
    );
    CREATE INDEX IF NOT EXISTS idx_dbank_bills_user ON dbank_bills(user_id);
    CREATE TABLE IF NOT EXISTS dbank_bill_payments (
      id               UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      bill_id          UUID NOT NULL REFERENCES dbank_bills(id),
      seq              INT NOT NULL,
      due_date         DATE NOT NULL,
      amount_usd       NUMERIC(18,2) NOT NULL,
      status           TEXT NOT NULL DEFAULT 'PENDING' CHECK (status IN ('PENDING','PAID','REFUNDED')),
      proof_image      TEXT,
      proof_reference  TEXT,
      paid_at          TIMESTAMPTZ,
      paid_by          UUID REFERENCES users(id),
      UNIQUE (bill_id, seq)
    );
  `);

  console.log('[db] schema ready');
}

module.exports = { pool, migrate };
