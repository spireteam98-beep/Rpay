/**
 * Creates (or refreshes) the two demo accounts used to test the app:
 *   testuser@fareenn.com      — customer, full KYC, $20.00 USD balance
 *   testmerchant@fareenn.com  — customer + ACTIVE merchant till (QR pay)
 *
 * Both get full KYC (APPROVED, tier 2, Wallet ID issued), a verified email
 * and a completed profile, and sign in with email + password (backend
 * /auth/login). Safe to re-run: existing accounts are updated, the test
 * user's balance is reset to $20 and the merchant keeps its till number.
 *
 * The password is never stored here. Run with Railway's environment:
 *   DEMO_PASSWORD='...' railway run node scripts/seed_demo_users.js
 */
const bcrypt = require('bcryptjs');
const { pool } = require('../src/db');
const custody = require('../src/services/custody');
const kycReview = require('../src/services/kycReview');

const DEMO_USERS = [
  {
    email: 'testuser@fareenn.com',
    firstName: 'Test',
    lastName: 'User',
    usdBalance: 20,
  },
  {
    email: 'testmerchant@fareenn.com',
    firstName: 'Test',
    lastName: 'Merchant',
    usdBalance: 0,
    merchant: { name: 'Fareenn Test Merchant', businessType: 'Retail' },
  },
];

const REGION_CODE = '2'; // Banadir

function accountNumber(userId) {
  return `WY${String(userId).replace(/-/g, '').slice(0, 12).toUpperCase()}`;
}

async function uniqueTill(client) {
  for (let i = 0; i < 20; i += 1) {
    const till = String(Math.floor(100000 + Math.random() * 900000));
    const taken = await client.query('SELECT 1 FROM merchants WHERE till_number = $1', [till]);
    if (!taken.rows.length) return till;
  }
  throw new Error('Could not find a free till number');
}

async function upsertUser(client, spec, passwordHash) {
  const fullName = `${spec.firstName} ${spec.lastName}`;
  let user = (
    await client.query('SELECT id, wallet_index FROM users WHERE LOWER(email) = LOWER($1)', [
      spec.email,
    ])
  ).rows[0];

  if (user) {
    await client.query(
      `UPDATE users SET password_hash = $1, full_name = $2, first_name = $3, last_name = $4,
              email_verified = TRUE, status = 'ACTIVE', deletion_requested_at = NULL
        WHERE id = $5`,
      [passwordHash, fullName, spec.firstName, spec.lastName, user.id],
    );
  } else {
    user = (
      await client.query(
        `INSERT INTO users (full_name, first_name, last_name, email, phone, password_hash,
                            email_verified)
         VALUES ($1,$2,$3,$4,$5,$6,TRUE)
         RETURNING id, wallet_index`,
        [fullName, spec.firstName, spec.lastName, spec.email, `demo:${spec.email}`, passwordHash],
      )
    ).rows[0];
  }

  const ethAddress = custody.addressFor(user.wallet_index);
  await client.query(
    `UPDATE users
        SET eth_address = COALESCE(eth_address, $1),
            region_code = COALESCE(region_code, $2),
            profile_completed_at = COALESCE(profile_completed_at, now()),
            kyc_status = COALESCE(kyc_status, 'PENDING_REVIEW'),
            usd_balance = $3,
            kes_balance = 0
      WHERE id = $4`,
    [ethAddress, REGION_CODE, spec.usdBalance, user.id],
  );
  await client.query(
    `INSERT INTO virtual_accounts (user_id, account_name, account_number, currency)
     VALUES ($1,$2,$3,'USD')
     ON CONFLICT (account_number) DO NOTHING`,
    [user.id, fullName, accountNumber(user.id)],
  );

  // Full KYC: approved, tier 2, Wallet ID issued (as if Fareenn HQ approved).
  await kycReview.autoApprove(client, user.id);
  await client.query('UPDATE users SET kyc_tier = GREATEST(kyc_tier, 2) WHERE id = $1', [user.id]);
  return user.id;
}

async function ensureMerchant(client, ownerId, spec) {
  const existing = (
    await client.query('SELECT id FROM merchants WHERE owner_id = $1 ORDER BY created_at LIMIT 1', [
      ownerId,
    ])
  ).rows[0];
  if (existing) {
    await client.query(
      `UPDATE merchants SET name = $1, business_type = $2, status = 'ACTIVE',
              approved_at = COALESCE(approved_at, now())
        WHERE id = $3`,
      [spec.name, spec.businessType, existing.id],
    );
  } else {
    await client.query(
      `INSERT INTO merchants (owner_id, name, till_number, business_type, status, approved_at)
       VALUES ($1,$2,$3,$4,'ACTIVE',now())`,
      [ownerId, spec.name, await uniqueTill(client), spec.businessType],
    );
  }
}

async function main() {
  const password = process.env.DEMO_PASSWORD || '';
  if (password.length < 8) {
    throw new Error('Set DEMO_PASSWORD (at least 8 characters) to run this script');
  }
  const passwordHash = await bcrypt.hash(password, 10);

  const client = await pool.connect();
  try {
    await client.query('BEGIN');
    for (const spec of DEMO_USERS) {
      const userId = await upsertUser(client, spec, passwordHash);
      if (spec.merchant) await ensureMerchant(client, userId, spec.merchant);
    }
    await client.query('COMMIT');
  } catch (err) {
    await client.query('ROLLBACK');
    throw err;
  } finally {
    client.release();
  }

  const summary = await pool.query(
    `SELECT u.email, u.kyc_status, u.kyc_tier, u.wallet_number, u.usd_balance,
            m.name AS merchant, m.till_number, m.status AS merchant_status
       FROM users u LEFT JOIN merchants m ON m.owner_id = u.id
      WHERE u.email = ANY($1) ORDER BY u.email`,
    [DEMO_USERS.map((u) => u.email)],
  );
  console.table(summary.rows);
}

main()
  .then(() => pool.end())
  .catch(async (err) => {
    console.error(err.message);
    await pool.end().catch(() => {});
    process.exit(1);
  });
