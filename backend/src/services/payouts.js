/**
 * Manual payouts to Waafi (EVC Plus, Zaad, Sahal — +252) and M-Pesa (Kenya).
 *
 * The customer sends from their USD or KES wallet. The amount leaves their
 * available balance at once and is held (status PENDING_PAYOUT) while
 * Fareenn pays the recipient by hand. The admin then either:
 *   - marks it paid, attaching the payment screenshot and/or reference:
 *     the hold becomes final and the customer is told it arrived; or
 *   - cancels it: the held amount goes back to the wallet it came from.
 *
 * Stored on mobile_money_movements (type WITHDRAWAL), next to the older
 * automatic M-Pesa and agent withdrawals, so existing admin lists see them.
 */
const config = require('../config');
const ledger = require('./ledger');
const compliance = require('./compliance');
const notify = require('./notify');
const stablecoins = require('./stablecoins');

const MANUAL_RAILS = {
  Waafi: { payoutCurrency: 'USD', label: 'Waafi' },
  'M-Pesa': { payoutCurrency: 'KES', label: 'M-Pesa' },
};

// Statuses where the customer's money is held but not yet paid out.
const HOLD_STATUSES = ['PENDING_PAYOUT', 'PENDING_AGENT', 'PROCESSING', 'PENDING_OTP'];

class PayoutError extends Error {
  constructor(status, message) {
    super(message);
    this.status = status;
  }
}

function round2(n) {
  return Number(Number(n).toFixed(2));
}

/** +252 and 9 digits, e.g. +252612345678. Accepts 061…, 61…, 252…, +252…. */
function normalizeSomaliPhone(input) {
  let d = String(input || '').replace(/\D/g, '').replace(/^00/, '');
  if (d.startsWith('252')) d = d.slice(3);
  d = d.replace(/^0/, '');
  if (!/^\d{9}$/.test(d)) return null;
  return `+252${d}`;
}

/** +254 and 9 digits starting 7 or 1, e.g. +254712345678. Accepts 07…, 7…, 254…. */
function normalizeKenyaPhone(input) {
  let d = String(input || '').replace(/\D/g, '').replace(/^00/, '');
  if (d.startsWith('254')) d = d.slice(3);
  d = d.replace(/^0/, '');
  if (!/^[17]\d{8}$/.test(d)) return null;
  return `+254${d}`;
}

/** What the recipient gets, in the rail's own currency. */
function payoutAmount(rail, sourceCurrency, amount) {
  const { payoutCurrency } = MANUAL_RAILS[rail];
  if (payoutCurrency === sourceCurrency) return round2(amount);
  return payoutCurrency === 'KES'
    ? round2(amount * config.kesPerUsd)
    : round2(amount / config.kesPerUsd);
}

function usdValue(amount, currency) {
  return currency === 'USD' ? round2(amount) : round2(amount / config.kesPerUsd);
}

/**
 * What goes back to the customer if a held withdrawal is cancelled: the
 * exact amount taken from their wallet, in that wallet's currency. Older
 * rows have no source_amount; derive it from the KES amount.
 */
function refundOf(movement) {
  const currency = movement.source_currency === 'USD' ? 'USD' : 'KES';
  if (movement.source_amount != null) {
    return { currency, amount: Number(movement.source_amount) };
  }
  if (currency === 'USD') {
    const rate = Number(movement.locked_rate_kes_per_usd) || config.kesPerUsd;
    return { currency, amount: round2(Number(movement.amount_kes) / rate) };
  }
  return { currency, amount: Number(movement.amount_kes) };
}

function money(amount, currency) {
  return `${currency} ${Number(amount).toLocaleString('en-US', {
    minimumFractionDigits: 2,
    maximumFractionDigits: 2,
  })}`;
}

/** Creates the held payout. Runs inside the caller's transaction. */
async function createManualPayout(client, userId, { rail, sourceCurrency, amount, phone }) {
  if (!MANUAL_RAILS[rail]) throw new PayoutError(400, 'Choose Waafi or M-Pesa');
  if (!['USD', 'KES'].includes(sourceCurrency)) {
    throw new PayoutError(400, 'Choose USD or KES to send from');
  }
  const value = Number(amount);
  if (!Number.isFinite(value) || value <= 0) throw new PayoutError(400, 'Enter an amount greater than 0');
  const sent = round2(value);

  const destination =
    rail === 'Waafi' ? normalizeSomaliPhone(phone) : normalizeKenyaPhone(phone);
  if (!destination) {
    throw new PayoutError(
      400,
      rail === 'Waafi'
        ? 'Enter a Somali mobile number: +252 and 9 digits'
        : 'Enter a Kenyan M-Pesa number, e.g. 0712 345 678',
    );
  }

  const payoutCurrency = MANUAL_RAILS[rail].payoutCurrency;
  const toRecipient = payoutAmount(rail, sourceCurrency, sent);
  const amountKes = payoutCurrency === 'KES' ? toRecipient : round2(usdValue(sent, sourceCurrency) * config.kesPerUsd);
  const amountUsd = usdValue(sent, sourceCurrency);
  const column = sourceCurrency === 'USD' ? 'usd_balance' : 'kes_balance';

  // Short in this currency? Cover the gap from USDT / USDC behind the scenes.
  await stablecoins.coverShortfall(client, userId, sourceCurrency, sent);
  const user = (
    await client.query(`SELECT ${column} AS balance FROM users WHERE id = $1 FOR UPDATE`, [userId])
  ).rows[0];
  if (!user) throw new PayoutError(404, 'User not found');
  if (Number(user.balance) < sent) {
    throw new PayoutError(400, `Not enough ${sourceCurrency} balance`);
  }

  const limit = await compliance.checkUserLimit(client, userId, amountUsd, `${rail} send`);
  if (!limit.allowed) throw new PayoutError(403, 'This send needs a compliance review first');

  await client.query(`UPDATE users SET ${column} = ${column} - $1 WHERE id = $2`, [sent, userId]);
  const movement = (
    await client.query(
      `INSERT INTO mobile_money_movements
         (user_id, type, rail, phone, amount_kes, status, source_currency,
          source_amount, payout_currency, payout_amount)
       VALUES ($1,'WITHDRAWAL',$2,$3,$4,'PENDING_PAYOUT',$5,$6,$7,$8)
       RETURNING *`,
      [userId, rail, destination, amountKes, sourceCurrency, sent, payoutCurrency, toRecipient],
    )
  ).rows[0];

  await ledger.postWithClient(
    client,
    userId,
    { title: `${rail} send on hold`, rail, status: 'Pending' },
    [
      { accountName: `Customer ${sourceCurrency} wallet`, direction: 'debit', amountUsd, memo: `${sent} ${sourceCurrency} held` },
      { accountName: 'Mobile money payout clearing', direction: 'credit', amountUsd, memo: `${toRecipient} ${payoutCurrency} to ${destination}` },
    ],
  );
  return movement;
}

/** Marks a held payout paid, with optional proof. Caller's transaction. */
async function markPaid(client, movementId, adminId, { note, proof }) {
  const m = (
    await client.query('SELECT * FROM mobile_money_movements WHERE id = $1 FOR UPDATE', [movementId])
  ).rows[0];
  if (!m || m.type !== 'WITHDRAWAL') throw new PayoutError(404, 'Payout not found');
  if (m.status !== 'PENDING_PAYOUT') throw new PayoutError(409, `This payout is already ${m.status}`);
  if (!note && !proof) throw new PayoutError(400, 'Add the payment reference or a screenshot');

  const updated = (
    await client.query(
      `UPDATE mobile_money_movements
          SET status = 'PAID', admin_note = $1, approved_by = $2, paid_at = now(),
              proof_image = $3, proof_content_type = $4, updated_at = now()
        WHERE id = $5
        RETURNING *`,
      [note || null, adminId, proof ? proof.buf : null, proof ? proof.type : null, m.id],
    )
  ).rows[0];

  const amountUsd = usdValue(Number(m.amount_kes), 'KES');
  await ledger.postWithClient(
    client,
    m.user_id,
    { title: `${m.rail} send paid`, rail: m.rail },
    [
      { accountName: 'Mobile money payout clearing', direction: 'debit', amountUsd, memo: note || 'paid' },
      { accountName: `${m.rail} payout settlement`, direction: 'credit', amountUsd, memo: m.phone },
    ],
  );
  return updated;
}

/** Cancels a held payout and refunds the wallet it came from. */
async function cancelHeld(client, movementId, adminId, note) {
  const m = (
    await client.query('SELECT * FROM mobile_money_movements WHERE id = $1 FOR UPDATE', [movementId])
  ).rows[0];
  if (!m) throw new PayoutError(404, 'Payout not found');
  if (!['PENDING_ADMIN', 'PENDING_PAYOUT'].includes(m.status)) {
    throw new PayoutError(409, `This is already ${m.status}`);
  }
  let refund = null;
  if (m.type === 'WITHDRAWAL') {
    refund = refundOf(m);
    const column = refund.currency === 'USD' ? 'usd_balance' : 'kes_balance';
    await client.query(`UPDATE users SET ${column} = ${column} + $1 WHERE id = $2`, [refund.amount, m.user_id]);
    const amountUsd = usdValue(refund.amount, refund.currency);
    await ledger.postWithClient(
      client,
      m.user_id,
      { title: `${m.rail} send cancelled`, rail: m.rail },
      [
        { accountName: 'Mobile money payout clearing', direction: 'debit', amountUsd, memo: note || 'cancelled' },
        { accountName: `Customer ${refund.currency} wallet`, direction: 'credit', amountUsd, memo: `${refund.amount} ${refund.currency} released` },
      ],
    );
  }
  const updated = (
    await client.query(
      `UPDATE mobile_money_movements
          SET status = 'CANCELLED', admin_note = $1, approved_by = $2, updated_at = now()
        WHERE id = $3
        RETURNING *`,
      [note || null, adminId, m.id],
    )
  ).rows[0];
  return { movement: updated, refund };
}

function notifyPaid(m) {
  const amount = m.payout_amount != null ? money(m.payout_amount, m.payout_currency) : money(m.amount_kes, 'KES');
  notify.notifyUser(m.user_id, {
    title: 'Money delivered',
    body: `${amount} was sent to ${m.phone} by ${m.rail}.${m.admin_note ? ` Ref: ${m.admin_note}` : ''}`,
    kind: 'payout',
    data: { movementId: m.id, status: 'PAID' },
  });
}

function notifyCancelled(m, refund) {
  notify.notifyUser(m.user_id, {
    title: 'Send cancelled',
    body: `Your ${m.rail} send to ${m.phone} was cancelled${refund ? ` and ${money(refund.amount, refund.currency)} is back in your wallet` : ''}.${m.admin_note ? ` ${m.admin_note}` : ''}`,
    kind: 'payout',
    data: { movementId: m.id, status: 'CANCELLED' },
  });
}

/** Decodes an uploaded screenshot (base64, optional data: prefix). */
function decodeProof(base64, contentType) {
  if (!base64) return null;
  const raw = String(base64).replace(/^data:[^;]+;base64,/, '');
  const buf = Buffer.from(raw, 'base64');
  if (!buf.length) throw new PayoutError(400, 'The screenshot could not be read');
  if (buf.length > 4 * 1024 * 1024) throw new PayoutError(400, 'The screenshot is too large (max 4 MB)');
  const type = String(contentType || 'image/jpeg').toLowerCase();
  if (!/^image\/(jpeg|png|webp|heic)$/.test(type)) throw new PayoutError(400, 'Upload a JPG, PNG or WEBP image');
  return { buf, type };
}

/** Money each of the user's wallets has on hold for unpaid withdrawals. */
async function onHold(db, userId) {
  const rows = (
    await db.query(
      `SELECT COALESCE(source_currency, 'KES') AS currency,
              SUM(COALESCE(source_amount,
                CASE WHEN source_currency = 'USD'
                     THEN amount_kes / COALESCE(NULLIF(locked_rate_kes_per_usd, 0), $2)
                     ELSE amount_kes END))::float AS amount
         FROM mobile_money_movements
        WHERE user_id = $1 AND type = 'WITHDRAWAL' AND status = ANY($3)
        GROUP BY 1`,
      [userId, config.kesPerUsd, HOLD_STATUSES],
    )
  ).rows;
  const held = { USD: 0, KES: 0 };
  for (const r of rows) held[r.currency] = round2(r.amount || 0);
  return held;
}

module.exports = {
  MANUAL_RAILS,
  HOLD_STATUSES,
  PayoutError,
  normalizeSomaliPhone,
  normalizeKenyaPhone,
  payoutAmount,
  refundOf,
  createManualPayout,
  markPaid,
  cancelHeld,
  notifyPaid,
  notifyCancelled,
  decodeProof,
  onHold,
};
