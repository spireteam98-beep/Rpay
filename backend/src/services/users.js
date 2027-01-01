/**
 * One place that turns whatever a person typed to identify someone — email,
 * phone, @username or Wallet ID (wallet_number, e.g. 0001) — into a user row. Sending
 * money, messages, follows and admin lookups all go through this so every
 * identifier a user hands out works everywhere.
 */
async function resolveUserByIdentifier(db, identifier, columns = 'id, full_name, email, phone, username, wallet_number, avatar_url, status') {
  const raw = String(identifier || '').trim();
  if (!raw) return null;
  const value = raw.replace(/^@/, '');
  // Wallet IDs are 4 digits (0001); "1" or "#0001" find the same person.
  // Exactly 3 digits (001) is a Merchant ID, never a person.
  const digits = value.replace(/^#/, '');
  if (/^\d{3}$/.test(digits)) return null;
  const walletId = /^\d{1,4}$/.test(digits) ? digits.padStart(4, '0') : digits;
  const rows = await db.query(
    `SELECT ${columns} FROM users
      WHERE deletion_requested_at IS NULL
        AND (LOWER(email) = LOWER($1) OR phone = $1 OR LOWER(username) = LOWER($2)
             OR wallet_number = $3)
      ORDER BY (wallet_number = $3) DESC
      LIMIT 1`,
    [raw, value, walletId],
  );
  return rows.rows[0] || null;
}

/** Public-safe view of another user: no email, phone or balances. */
function publicProfile(row) {
  if (!row) return null;
  return {
    id: row.id,
    fullName: row.full_name,
    username: row.username || null,
    fareennId: row.wallet_number || null,
    avatarUrl: row.avatar_url || null,
    agentTier: row.agent_tier || null,
  };
}

module.exports = { resolveUserByIdentifier, publicProfile };
