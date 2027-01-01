/**
 * A customer's own activity feed, in their terms: one row per real
 * transaction, in the currency it happened in, with a clear direction
 * (in / out / convert), who it was with, and its status.
 *
 * Built from the tables that own each kind of money movement (top-ups,
 * person-to-person, shop payments, mobile-money sends) so a received
 * transfer shows for the recipient, and a held Waafi/M-Pesa send is one
 * row whose status moves from "On hold" to "Paid" (or "Refunded"). Anything
 * else that touched the wallet (conversions, bills, agent cash-in/out,
 * reversals, business-to-wallet…) comes from the ledger.
 */
const config = require('../config');

// Ledger rails already covered by the tables above (don't list them twice).
const COVERED_RAILS = [
  'Card', 'M-Pesa', 'M-Pesa Till', 'Waafi', 'EVC Plus', 'Zaad', 'Sahal',
  'Fareenn P2P', 'Merchant QR', 'Referral', 'Stablecoin',
];

const PAYOUT_STATUS = {
  PENDING_PAYOUT: 'On hold',
  PENDING_AGENT: 'On hold',
  PENDING_ADMIN: 'Processing',
  PROCESSING: 'Processing',
  PENDING_OTP: 'Processing',
  PAID: 'Paid',
  COMPLETED: 'Paid',
  CANCELLED: 'Refunded',
  FAILED: 'Refunded',
  REJECTED: 'Refunded',
};

const round2 = (v) => Math.round(Number(v) * 100) / 100;

async function listActivity(db, userId, limit = 50) {
  const rate = Number(config.kesPerUsd) || 129;
  const [topups, p2p, shop, mobile, ledgerRows, referrals, coins, coinIn, coinOut] = await Promise.all([
    db.query(
      `SELECT id, gateway, currency, amount, fee, COALESCE(credited_at, created_at) AS at
         FROM payment_topups WHERE user_id = $1 AND status = 'SUCCEEDED'
        ORDER BY at DESC LIMIT $2`,
      [userId, limit],
    ),
    db.query(
      `SELECT t.id, t.currency, t.amount, t.memo, t.status, t.created_at AS at,
              (t.sender_user_id = $1) AS outgoing,
              s.full_name AS sender_name, s.wallet_number AS sender_wallet,
              r.full_name AS recipient_name, r.wallet_number AS recipient_wallet
         FROM p2p_transfers t
         JOIN users s ON s.id = t.sender_user_id
         JOIN users r ON r.id = t.recipient_user_id
        WHERE t.sender_user_id = $1 OR t.recipient_user_id = $1
        ORDER BY t.created_at DESC LIMIT $2`,
      [userId, limit],
    ),
    db.query(
      `SELECT p.id, p.currency, p.amount, p.status, p.created_at AS at,
              m.name AS merchant_name, m.merchant_number
         FROM merchant_payments p JOIN merchants m ON m.id = p.merchant_id
        WHERE p.payer_id = $1
        ORDER BY p.created_at DESC LIMIT $2`,
      [userId, limit],
    ),
    db.query(
      `SELECT id, type, rail, phone, status, amount_kes, source_amount, source_currency,
              payout_amount, payout_currency, admin_note, created_at AS at, paid_at
         FROM mobile_money_movements WHERE user_id = $1
        ORDER BY created_at DESC LIMIT $2`,
      [userId, limit],
    ),
    db.query(
      `SELECT t.id, t.title, t.rail, t.status, t.posted_at AS at,
              e.account_name, e.direction, e.amount_usd
         FROM (SELECT * FROM ledger_transactions
                WHERE user_id = $1 AND NOT (rail = ANY($2::text[]))
                ORDER BY posted_at DESC LIMIT $3) t
         JOIN ledger_entries e ON e.transaction_id = t.id
        WHERE e.account_name LIKE 'Customer % wallet'`,
      [userId, COVERED_RAILS, limit],
    ),
    db.query(
      `SELECT rr.id, rr.currency, rr.amount, rr.created_at AS at, u.full_name AS friend_name
         FROM referral_rewards rr JOIN users u ON u.id = rr.referred_user_id
        WHERE rr.referrer_user_id = $1
        ORDER BY rr.created_at DESC LIMIT $2`,
      [userId, limit],
    ),
    db.query(
      `SELECT id, side, asset, fiat_currency, fiat_amount, coin_amount, auto, created_at AS at
         FROM stablecoin_trades WHERE user_id = $1
        ORDER BY created_at DESC LIMIT $2`,
      [userId, limit],
    ),
    db.query(
      `SELECT id, asset, network, amount, created_at AS at FROM stablecoin_deposits
        WHERE user_id = $1 AND status = 'CREDITED' ORDER BY created_at DESC LIMIT $2`,
      [userId, limit],
    ),
    db.query(
      `SELECT id, asset, network, amount, network_fee, status, created_at AS at FROM stablecoin_withdrawals
        WHERE user_id = $1 ORDER BY created_at DESC LIMIT $2`,
      [userId, limit],
    ),
  ]);

  const items = [];

  for (const t of topups.rows) {
    const via = { STRIPE: 'Card', PAYSTACK: 'M-Pesa', WAAFI: 'Waafi' }[t.gateway] || t.gateway;
    items.push({
      id: `topup:${t.id}`, kind: 'topup', direction: 'in',
      title: 'Top-up', subtitle: `Added with ${via}`,
      amount: round2(t.amount), currency: t.currency,
      fee: Number(t.fee) > 0 ? round2(t.fee) : null,
      status: 'Completed', at: t.at,
    });
  }

  for (const r of referrals.rows) {
    items.push({
      id: `referral:${r.id}`, kind: 'referral', direction: 'in',
      title: 'Referral reward', subtitle: `${r.friend_name} topped up`,
      amount: round2(r.amount), currency: r.currency,
      fee: null, status: 'Completed', at: r.at,
    });
  }

  for (const d of coinIn.rows) {
    items.push({
      id: `stablecoin-in:${d.id}`, kind: 'topup', direction: 'in',
      title: `Deposit ${d.asset}`, subtitle: `From an outside wallet (${d.network})`,
      amount: round2(d.amount), currency: d.asset, status: 'Completed', at: d.at,
    });
  }
  for (const w of coinOut.rows) {
    const status = {
      PENDING_APPROVAL: 'Pending', SENDING: 'Processing', SENT: 'Completed', FAILED: 'Failed', REJECTED: 'Rejected',
    }[w.status] || w.status;
    items.push({
      id: `stablecoin-out:${w.id}`, kind: 'transfer', direction: 'out',
      title: `Withdraw ${w.asset}`,
      subtitle: ['FAILED', 'REJECTED'].includes(w.status)
        ? 'Returned to your balance'
        : `To an outside wallet (${w.network})`,
      amount: round2(w.amount), currency: w.asset, status, at: w.at,
    });
  }

  for (const c of coins.rows) {
    const toCoin = c.side === 'BUY';
    const from = toCoin ? c.fiat_currency : c.asset;
    const to = toCoin ? c.asset : c.fiat_currency;
    const got = toCoin
      ? `${Number(c.coin_amount).toFixed(2)} ${c.asset}`
      : `${c.fiat_currency} ${Number(c.fiat_amount).toFixed(2)}`;
    items.push({
      id: `stablecoin:${c.id}`, kind: 'convert', direction: 'convert',
      title: `Convert ${from} to ${to}`,
      subtitle: c.auto ? `Used for a payment · got ${got}` : `You got ${got}`,
      // What was given up, in its own currency.
      amount: round2(toCoin ? c.fiat_amount : c.coin_amount),
      currency: from,
      status: 'Completed', at: c.at,
    });
  }

  for (const t of p2p.rows) {
    const other = t.outgoing
      ? { name: t.recipient_name, wallet: t.recipient_wallet }
      : { name: t.sender_name, wallet: t.sender_wallet };
    const reversed = t.status === 'REVERSED';
    items.push({
      id: `p2p:${t.id}`, kind: 'transfer', direction: t.outgoing ? 'out' : 'in',
      title: t.outgoing ? `To ${other.name}` : `From ${other.name}`,
      subtitle: [other.wallet ? `Wallet ID ${other.wallet}` : null, t.memo || null]
        .filter(Boolean).join(' · ') || 'Fareenn transfer',
      counterparty: other.name,
      amount: round2(t.amount), currency: t.currency,
      status: reversed ? 'Reversed' : 'Completed', at: t.at,
    });
  }

  for (const p of shop.rows) {
    items.push({
      id: `shop:${p.id}`, kind: 'payment', direction: 'out',
      title: p.merchant_name,
      subtitle: p.merchant_number ? `Shop payment · Merchant ID ${p.merchant_number}` : 'Shop payment',
      counterparty: p.merchant_name,
      amount: round2(p.amount), currency: p.currency,
      status: p.status === 'REVERSED' ? 'Refunded' : 'Completed', at: p.at,
    });
  }

  for (const m of mobile.rows) {
    const deposit = m.type === 'DEPOSIT';
    const amount = m.source_amount != null ? m.source_amount : m.amount_kes;
    const currency = m.source_amount != null ? m.source_currency : 'KES';
    const status = deposit
      ? (m.status === 'APPROVED' || m.status === 'COMPLETED' ? 'Completed' : PAYOUT_STATUS[m.status] || 'Processing')
      : PAYOUT_STATUS[m.status] || 'Processing';
    if (deposit && status === 'Refunded') continue; // a rejected deposit never moved money
    const gets = m.payout_amount != null && m.payout_currency && m.payout_currency !== currency
      ? ` · they get ${m.payout_currency} ${Number(m.payout_amount).toFixed(2)}`
      : '';
    items.push({
      id: `mobile:${m.id}`, kind: deposit ? 'mobile_deposit' : 'mobile_send',
      direction: deposit ? 'in' : 'out',
      title: deposit ? `${m.rail} deposit` : `To ${m.phone}`,
      subtitle: deposit ? 'Mobile money' : `${m.rail} send${gets}`,
      amount: round2(amount), currency,
      status, note: m.admin_note || null, at: m.at, paidAt: m.paid_at || null,
    });
  }

  // Ledger: net effect on the customer's own wallets per transaction.
  const byTx = new Map();
  for (const r of ledgerRows.rows) {
    const tx = byTx.get(r.id) || { ...r, USD: 0, KES: 0 };
    const currency = r.account_name.includes('KES') ? 'KES' : 'USD';
    // A credit to the customer wallet is money in for the customer.
    tx[currency] += (r.direction === 'credit' ? 1 : -1) * Number(r.amount_usd);
    byTx.set(r.id, tx);
  }
  for (const tx of byTx.values()) {
    const native = (c) => (c === 'KES' ? tx.KES * rate : tx.USD);
    const isConvert = /^convert /i.test(tx.title);
    let currency = Math.abs(tx.KES) > Math.abs(tx.USD) ? 'KES' : 'USD';
    if (isConvert) currency = tx.USD < 0 ? 'USD' : 'KES'; // what was given up
    const value = native(currency);
    if (Math.abs(value) < 0.005) continue;
    items.push({
      id: `ledger:${tx.id}`, kind: isConvert ? 'convert' : 'other',
      direction: isConvert ? 'convert' : value > 0 ? 'in' : 'out',
      title: tx.title, subtitle: tx.rail,
      amount: round2(Math.abs(value)), currency,
      status: tx.status && tx.status !== 'Posted' ? tx.status : 'Completed', at: tx.at,
    });
  }

  items.sort((a, b) => new Date(b.at) - new Date(a.at));
  return items.slice(0, limit);
}

module.exports = { listActivity };
