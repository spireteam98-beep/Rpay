const compliance = require('./compliance');

/**
 * Credits an agent's commission, splitting it with their parent (Super
 * Agent or principal Agent) if one is set. Mirrors Safaricom M-Pesa's
 * aggregated-line model: the transacting party keeps (1 - override_rate)
 * of the pool [default 80%] and their immediate parent gets the rest
 * [default 20%] — a single-level split, not a multi-tier cascade, same as
 * how Safaricom pays the sub-agent directly and the principal agent's cut
 * separately, with no further skim further up the chain.
 */
async function creditAgentCommission(client, agent, kind, currency, amount, relatedUserId) {
  const parent = agent.parent_agent_id
    ? (await client.query('SELECT * FROM agents WHERE id = $1', [agent.parent_agent_id])).rows[0]
    : null;

  const overrideRate = parent ? Number(agent.override_rate) : 0;
  const ownAmount = amount * (1 - overrideRate);
  const overrideAmount = amount - ownAmount;

  await creditOne(client, agent.id, kind, currency, ownAmount, relatedUserId);
  if (parent && overrideAmount > 0) {
    await creditOne(client, parent.id, 'override', currency, overrideAmount, agent.user_id);
  }
}

async function creditOne(client, agentId, kind, currency, amount, relatedUserId, topUpId = null) {
  const amountUsd = compliance.toUsd(amount, currency);
  await client.query(
    `UPDATE agents SET commission_balance = commission_balance + $1 WHERE id = $2`,
    [amountUsd, agentId],
  );
  await client.query(
    `INSERT INTO agent_commissions (agent_id, kind, currency, amount, related_user_id, topup_id)
     VALUES ($1,$2,$3,$4,$5,$6)`,
    [agentId, kind, currency, amount, relatedUserId, topUpId],
  );
}

/**
 * Pays the customer's referring agent its share of a top-up: a % of the
 * amount the wallet received, never more than the fee the customer paid.
 * Runs inside the top-up's transaction. Returns { agent, amount } or null
 * when there is no active referring agent (or nothing to pay).
 */
async function creditTopUpCommission(client, topUp, { percent, fee }) {
  if (!(percent > 0) || !(fee > 0)) return null;
  const agent = (
    await client.query(
      `SELECT a.* FROM users u JOIN agents a ON a.id = u.referred_by_agent_id
        WHERE u.id = $1 AND a.status = 'ACTIVE'`,
      [topUp.user_id],
    )
  ).rows[0];
  if (!agent || agent.user_id === topUp.user_id) return null;
  const paid = await client.query('SELECT 1 FROM agent_commissions WHERE topup_id = $1 LIMIT 1', [topUp.id]);
  if (paid.rows.length) return null;
  const amount = Math.min(
    Math.round(Number(topUp.amount) * percent) / 100,
    Number(fee),
  );
  if (!(amount > 0)) return null;
  const parent = agent.parent_agent_id
    ? (await client.query('SELECT * FROM agents WHERE id = $1', [agent.parent_agent_id])).rows[0]
    : null;
  const overrideRate = parent ? Number(agent.override_rate) : 0;
  const own = Math.round(amount * (1 - overrideRate) * 100) / 100;
  await creditOne(client, agent.id, 'topup', topUp.currency, own, topUp.user_id, topUp.id);
  if (parent && amount - own > 0) {
    await creditOne(client, parent.id, 'override', topUp.currency, Number((amount - own).toFixed(2)), agent.user_id, topUp.id);
  }
  return { agent, amount, own };
}

/**
 * Pays the friend who invited this customer (by Wallet ID) the same share
 * of a top-up an agent gets, straight into their wallet in the top-up's
 * currency. Once per top-up. Returns { referrer, amount } or null.
 */
async function creditTopUpReferral(client, topUp, { percent, fee }) {
  if (!(percent > 0) || !(fee > 0)) return null;
  const referrer = (
    await client.query(
      `SELECT r.id, r.full_name FROM users u JOIN users r ON r.id = u.referred_by_user_id
        WHERE u.id = $1 AND u.referred_by_agent_id IS NULL AND r.id <> u.id`,
      [topUp.user_id],
    )
  ).rows[0];
  if (!referrer) return null;
  const amount = Math.min(Math.round(Number(topUp.amount) * percent) / 100, Number(fee));
  if (!(amount > 0)) return null;
  const inserted = await client.query(
    `INSERT INTO referral_rewards (referrer_user_id, referred_user_id, topup_id, currency, amount)
     VALUES ($1,$2,$3,$4,$5) ON CONFLICT (topup_id) DO NOTHING RETURNING id`,
    [referrer.id, topUp.user_id, topUp.id, topUp.currency, amount],
  );
  if (!inserted.rows.length) return null;
  const column = topUp.currency === 'KES' ? 'kes_balance' : 'usd_balance';
  await client.query(`UPDATE users SET ${column} = ${column} + $1 WHERE id = $2`, [amount, referrer.id]);
  return { referrer, amount };
}

module.exports = { creditAgentCommission, creditTopUpCommission, creditTopUpReferral };
