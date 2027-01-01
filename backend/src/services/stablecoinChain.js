/**
 * Real USDT / USDC in and out of Fareenn, through Fareenn's Binance account.
 *
 * DEPOSITS — Binance gives a personal account one address per network, so
 * customers share it. A customer first says how much they will send; we
 * answer with an exact amount with unique cents (e.g. 50.37 USDT) that no
 * other open deposit uses, valid 24 h. When Binance shows a completed
 * deposit of exactly that amount on that network, the customer is credited.
 * Anything that matches no open deposit is kept as UNMATCHED for the admin
 * to credit by hand.
 *
 * WITHDRAWALS — the customer's coin balance is taken at once and the request
 * waits for an admin (while withdrawals_need_approval is on). On approval
 * Binance sends it on-chain. Binance's network fee comes out of the amount
 * (the recipient gets amount − fee). If Binance refuses or the send fails,
 * the coins go back to the customer.
 *
 * Ledger (rail 'Stablecoin', amounts in USD, 1 coin = 1 USD):
 *   deposit : debit Binance <coin> reserve  / credit Customer <coin> wallet
 *   withdraw: debit Customer <coin> wallet   / credit Binance <coin> reserve
 *   refund  : the reverse of withdraw
 */
const crypto = require('crypto');
const ledger = require('./ledger');
const binance = require('./binanceWallet');
const reserve = require('./stablecoinReserve');
const { TradeError, getSettings, mayBuy, ASSETS, RAIL } = require('./stablecoins');

const INTENT_HOURS = 24;
const round2 = (v) => Math.round(Number(v) * 100) / 100;
const floor2 = (v) => Math.floor(Number(v) * 100 + 1e-6) / 100;

function cleanAsset(a) {
  const asset = String(a || '').toUpperCase();
  if (!ASSETS.includes(asset)) throw new TradeError(400, 'Choose USDT or USDC');
  return asset;
}

function cleanNetwork(asset, n) {
  const network = String(n || '').toUpperCase();
  if (!binance.networks()[asset].includes(network)) {
    throw new TradeError(400, `${asset} can't be sent on that network`);
  }
  return network;
}

function requireBinance() {
  if (!binance.configured()) throw new TradeError(503, 'USDT and USDC deposits are not set up yet');
}

// Network fees / minimums change rarely: keep them 10 minutes.
const configCache = {};
async function netConfig(asset) {
  const c = configCache[asset];
  if (c && Date.now() - c.at < 10 * 60 * 1000) return c.value;
  const value = await binance.client().networkConfig(asset);
  configCache[asset] = { at: Date.now(), value };
  return value;
}

async function wrapBinance(fn) {
  try {
    return await fn();
  } catch (err) {
    if (err instanceof TradeError) throw err;
    console.warn('[stablecoins] Binance call failed:', err.message);
    throw new TradeError(503, 'USDT and USDC are temporarily unavailable. Please try again later.');
  }
}

/** Networks, fees and minimums the app shows on Deposit / Withdraw. */
async function options(db, userId) {
  const settings = await getSettings(db);
  const canDeposit = await mayBuy(db, userId, settings);
  const nets = binance.networks();
  const assets = {};
  for (const asset of ASSETS) {
    let cfg = {};
    if (binance.configured()) cfg = await wrapBinance(() => netConfig(asset));
    assets[asset] = nets[asset].map((code) => ({
      network: code,
      name: binance.networkName(code),
      withdrawFee: cfg[code]?.withdrawFee ?? null,
      withdrawMin: cfg[code]?.withdrawMin ?? null,
      depositEnabled: cfg[code] ? cfg[code].depositEnable : false,
      withdrawEnabled: cfg[code] ? cfg[code].withdrawEnable : false,
    }));
  }
  return {
    ready: settings.enabled && binance.configured(),
    canDeposit,
    withdrawalsNeedApproval: settings.withdrawalsNeedApproval,
    assets,
  };
}

// ── Deposits ───────────────────────────────────────────────────────────

async function createDepositIntent(db, userId, body) {
  const settings = await getSettings(db);
  if (!settings.enabled) throw new TradeError(403, 'USDT and USDC are not available yet');
  if (!(await mayBuy(db, userId, settings))) {
    throw new TradeError(403, 'USDT and USDC are only open to testers for now');
  }
  requireBinance();
  const asset = cleanAsset(body.asset);
  const network = cleanNetwork(asset, body.network);
  const want = Number(body.amount);
  if (!Number.isFinite(want) || want < Math.max(1, settings.minUsd)) {
    throw new TradeError(400, `The smallest deposit is ${Math.max(1, settings.minUsd).toFixed(2)} ${asset}`);
  }
  if (want > settings.dailyLimitUsd) {
    throw new TradeError(400, `The largest deposit is ${settings.dailyLimitUsd.toFixed(2)} ${asset}`);
  }
  const cfg = await wrapBinance(() => netConfig(asset));
  if (cfg[network] && !cfg[network].depositEnable) {
    throw new TradeError(503, `Binance has paused ${asset} deposits on ${binance.networkName(network)}. Try another network.`);
  }
  const { address, tag } = await wrapBinance(() => binance.client().depositAddress(asset, network));

  await db.query(
    `UPDATE stablecoin_deposit_intents SET status = 'EXPIRED'
      WHERE status = 'OPEN' AND expires_at < now()`,
  );
  // One open deposit per customer per coin and network.
  await db.query(
    `UPDATE stablecoin_deposit_intents SET status = 'CANCELLED'
      WHERE user_id = $1 AND asset = $2 AND network = $3 AND status = 'OPEN'`,
    [userId, asset, network],
  );
  // Whole units the customer chose + unique cents (0.01 – 0.99).
  const whole = Math.floor(want);
  const taken = new Set(
    (
      await db.query(
        `SELECT amount FROM stablecoin_deposit_intents
          WHERE status = 'OPEN' AND asset = $1 AND network = $2 AND amount >= $3 AND amount < $4`,
        [asset, network, whole, whole + 1],
      )
    ).rows.map((r) => Math.round(Number(r.amount) * 100) % 100),
  );
  const free = [];
  for (let c = 1; c <= 99; c++) if (!taken.has(c)) free.push(c);
  if (!free.length) throw new TradeError(503, 'Too many deposits of that size right now. Try a slightly different amount.');
  const cents = free[crypto.randomInt(free.length)];
  const exact = round2(whole + cents / 100);

  const row = (
    await db.query(
      `INSERT INTO stablecoin_deposit_intents (user_id, asset, network, amount, expires_at)
       VALUES ($1,$2,$3,$4, now() + interval '${INTENT_HOURS} hours')
       RETURNING id, amount, expires_at, created_at`,
      [userId, asset, network, exact],
    )
  ).rows[0];
  return {
    id: row.id,
    asset,
    network,
    networkName: binance.networkName(network),
    address,
    tag,
    amount: Number(row.amount),
    expiresAt: row.expires_at,
  };
}

async function credit(client, { userId, asset, amount, title, memo }) {
  await client.query(
    `INSERT INTO stablecoin_balances (user_id, asset, amount) VALUES ($1,$2,$3)
     ON CONFLICT (user_id, asset) DO UPDATE SET amount = stablecoin_balances.amount + EXCLUDED.amount`,
    [userId, asset, amount],
  );
  await ledger.postWithClient(client, userId, { title, rail: RAIL }, [
    { accountName: `Binance ${asset} reserve`, direction: 'debit', amountUsd: amount, memo },
    { accountName: `Customer ${asset} wallet`, direction: 'credit', amountUsd: amount, memo },
  ]);
}

let lastDepositSync = 0;

/**
 * Read completed deposits from Binance and credit the customers they
 * belong to. Safe to run often and concurrently: each Binance deposit is
 * recorded once (unique binance_id).
 */
async function syncDeposits(pool, { force = false } = {}) {
  if (!binance.configured()) return { credited: 0, unmatched: 0 };
  if (!force && Date.now() - lastDepositSync < 20 * 1000) return { credited: 0, unmatched: 0, skipped: true };
  lastDepositSync = Date.now();
  await pool.query(
    `UPDATE stablecoin_deposit_intents SET status = 'EXPIRED' WHERE status = 'OPEN' AND expires_at < now()`,
  );
  const since = Date.now() - 3 * 24 * 3600 * 1000;
  let credited = 0;
  let unmatched = 0;
  for (const asset of ASSETS) {
    const rows = await binance.client().deposits(asset, since);
    for (const d of rows) {
      if (d.status !== 1) continue; // only fully completed deposits
      const known = await pool.query('SELECT 1 FROM stablecoin_deposits WHERE binance_id = $1', [d.id]);
      if (known.rows.length) continue;
      const client = await pool.connect();
      try {
        await client.query('BEGIN');
        const intent = (
          await client.query(
            `SELECT id, user_id, amount FROM stablecoin_deposit_intents
              WHERE status = 'OPEN' AND asset = $1 AND network = $2
                AND amount = $3 AND created_at <= to_timestamp($4 / 1000.0) + interval '5 minutes'
              ORDER BY created_at LIMIT 1 FOR UPDATE`,
            [asset, d.network, round2(d.amount), d.at],
          )
        ).rows[0];
        const exact = Math.abs(round2(d.amount) - d.amount) < 0.000001;
        const ins = await client.query(
          `INSERT INTO stablecoin_deposits (binance_id, user_id, intent_id, asset, network, amount, tx_id, status)
           VALUES ($1,$2,$3,$4,$5,$6,$7,$8) ON CONFLICT (binance_id) DO NOTHING RETURNING id`,
          [d.id, intent && exact ? intent.user_id : null, intent && exact ? intent.id : null,
            asset, d.network, d.amount, d.txId, intent && exact ? 'CREDITED' : 'UNMATCHED'],
        );
        if (!ins.rows.length) {
          await client.query('ROLLBACK');
          continue;
        }
        if (intent && exact) {
          await client.query(`UPDATE stablecoin_deposit_intents SET status = 'CREDITED' WHERE id = $1`, [intent.id]);
          await credit(client, {
            userId: intent.user_id, asset, amount: round2(d.amount),
            title: `Deposit ${asset}`, memo: d.txId || d.id,
          });
          credited++;
        } else {
          unmatched++;
        }
        await client.query('COMMIT');
      } catch (err) {
        await client.query('ROLLBACK').catch(() => {});
        throw err;
      } finally {
        client.release();
      }
    }
  }
  if (credited) reserve.clearCache();
  return { credited, unmatched };
}

async function listDeposits(db, userId) {
  const rows = (
    await db.query(
      `SELECT i.id, i.asset, i.network, i.amount, i.status, i.expires_at, i.created_at, d.tx_id
         FROM stablecoin_deposit_intents i
         LEFT JOIN stablecoin_deposits d ON d.intent_id = i.id
        WHERE i.user_id = $1 AND i.status <> 'CANCELLED'
        ORDER BY i.created_at DESC LIMIT 30`,
      [userId],
    )
  ).rows;
  return rows.map((r) => ({
    id: r.id, asset: r.asset, network: r.network, networkName: binance.networkName(r.network),
    amount: Number(r.amount), status: r.status, expiresAt: r.expires_at, createdAt: r.created_at, txId: r.tx_id,
  }));
}

/** Admin: credit an UNMATCHED deposit to a customer by Wallet ID. */
async function adminCreditDeposit(pool, adminId, depositId, walletNumber) {
  const client = await pool.connect();
  try {
    await client.query('BEGIN');
    const d = (
      await client.query(`SELECT * FROM stablecoin_deposits WHERE id = $1 FOR UPDATE`, [depositId])
    ).rows[0];
    if (!d) throw new TradeError(404, 'Deposit not found');
    if (d.status !== 'UNMATCHED') throw new TradeError(409, 'This deposit is already credited');
    const user = (
      await client.query('SELECT id FROM users WHERE wallet_number = $1', [String(walletNumber || '').trim()])
    ).rows[0];
    if (!user) throw new TradeError(404, 'No customer with that Wallet ID');
    const amount = floor2(d.amount);
    await client.query(
      `UPDATE stablecoin_deposits SET status = 'CREDITED', user_id = $1, credited_by = $2 WHERE id = $3`,
      [user.id, adminId, d.id],
    );
    await credit(client, { userId: user.id, asset: d.asset, amount, title: `Deposit ${d.asset}`, memo: d.tx_id || d.binance_id });
    await client.query('COMMIT');
    reserve.clearCache();
    return { id: d.id, userId: user.id, amount };
  } catch (err) {
    await client.query('ROLLBACK').catch(() => {});
    throw err;
  } finally {
    client.release();
  }
}

// ── Withdrawals ────────────────────────────────────────────────────────

async function requestWithdrawal(pool, userId, body) {
  const settings = await getSettings(pool);
  if (!settings.enabled) throw new TradeError(403, 'USDT and USDC are not available yet');
  requireBinance();
  const asset = cleanAsset(body.asset);
  const network = cleanNetwork(asset, body.network);
  const address = String(body.address || '').trim();
  const amount = round2(body.amount);
  if (!address || address.length > 128 || /\s/.test(address)) throw new TradeError(400, 'Enter the wallet address');
  if (!Number.isFinite(amount) || amount <= 0) throw new TradeError(400, 'Enter an amount greater than 0');

  const cfg = (await wrapBinance(() => netConfig(asset)))[network];
  if (!cfg || !cfg.withdrawEnable) {
    throw new TradeError(503, `${asset} withdrawals on ${binance.networkName(network)} are paused. Try another network.`);
  }
  if (cfg.addressRegex && !new RegExp(cfg.addressRegex).test(address)) {
    throw new TradeError(400, `That isn't a valid ${binance.networkName(network)} address`);
  }
  const min = Math.max(cfg.withdrawMin || 0, round2((cfg.withdrawFee || 0) + 1));
  if (amount < min) throw new TradeError(400, `The smallest withdrawal is ${min.toFixed(2)} ${asset}`);

  const client = await pool.connect();
  try {
    await client.query('BEGIN');
    const user = (
      await client.query('SELECT suspended_at FROM users WHERE id = $1 FOR UPDATE', [userId])
    ).rows[0];
    if (!user) throw new TradeError(404, 'User not found');
    if (user.suspended_at) throw new TradeError(403, 'This account has been suspended');
    const used = Number(
      (
        await client.query(
          `SELECT COALESCE(SUM(amount), 0) AS t FROM stablecoin_withdrawals
            WHERE user_id = $1 AND status NOT IN ('FAILED','REJECTED') AND created_at > now() - interval '24 hours'`,
          [userId],
        )
      ).rows[0].t,
    );
    if (used + amount > settings.dailyLimitUsd + 0.001) {
      throw new TradeError(400, `Daily withdrawal limit is ${settings.dailyLimitUsd.toFixed(2)} ${asset}. You can withdraw ${Math.max(0, settings.dailyLimitUsd - used).toFixed(2)} more today.`);
    }
    const bal = Number(
      (
        await client.query(
          'SELECT amount FROM stablecoin_balances WHERE user_id = $1 AND asset = $2 FOR UPDATE',
          [userId, asset],
        )
      ).rows[0]?.amount || 0,
    );
    if (bal + 0.001 < amount) throw new TradeError(400, `Not enough ${asset}`);
    await client.query(
      'UPDATE stablecoin_balances SET amount = amount - $1 WHERE user_id = $2 AND asset = $3',
      [amount, userId, asset],
    );
    const w = (
      await client.query(
        `INSERT INTO stablecoin_withdrawals (user_id, asset, network, address, amount, network_fee, status)
         VALUES ($1,$2,$3,$4,$5,$6,'PENDING_APPROVAL') RETURNING *`,
        [userId, asset, network, address, amount, cfg.withdrawFee || 0],
      )
    ).rows[0];
    await ledger.postWithClient(client, userId, { title: `Withdraw ${asset}`, rail: RAIL }, [
      { accountName: `Customer ${asset} wallet`, direction: 'debit', amountUsd: amount, memo: w.id },
      { accountName: `Binance ${asset} reserve`, direction: 'credit', amountUsd: amount, memo: address },
    ]);
    await client.query('COMMIT');
    if (!settings.withdrawalsNeedApproval) return publicWithdrawal(await send(pool, w.id, null));
    return publicWithdrawal(w);
  } catch (err) {
    await client.query('ROLLBACK').catch(() => {});
    throw err;
  } finally {
    client.release();
  }
}

/** Give the coins back after a refused or failed withdrawal. */
async function refund(pool, id, status, error, reviewerId) {
  const client = await pool.connect();
  try {
    await client.query('BEGIN');
    const w = (
      await client.query(
        `UPDATE stablecoin_withdrawals SET status = $2, error = $3, reviewed_by = COALESCE($4, reviewed_by), updated_at = now()
          WHERE id = $1 AND status IN ('PENDING_APPROVAL','SENDING') RETURNING *`,
        [id, status, error, reviewerId],
      )
    ).rows[0];
    if (!w) {
      await client.query('ROLLBACK');
      return (await pool.query('SELECT * FROM stablecoin_withdrawals WHERE id = $1', [id])).rows[0];
    }
    await client.query(
      'UPDATE stablecoin_balances SET amount = amount + $1 WHERE user_id = $2 AND asset = $3',
      [w.amount, w.user_id, w.asset],
    );
    await ledger.postWithClient(client, w.user_id, { title: `Withdraw ${w.asset} returned`, rail: RAIL }, [
      { accountName: `Binance ${w.asset} reserve`, direction: 'debit', amountUsd: Number(w.amount), memo: w.id },
      { accountName: `Customer ${w.asset} wallet`, direction: 'credit', amountUsd: Number(w.amount), memo: error || status },
    ]);
    await client.query('COMMIT');
    return w;
  } catch (err) {
    await client.query('ROLLBACK').catch(() => {});
    throw err;
  } finally {
    client.release();
  }
}

/** Hand a withdrawal to Binance. Only one caller can move it to SENDING. */
async function send(pool, id, adminId) {
  const w = (
    await pool.query(
      `UPDATE stablecoin_withdrawals SET status = 'SENDING', reviewed_by = COALESCE($2, reviewed_by), updated_at = now()
        WHERE id = $1 AND status = 'PENDING_APPROVAL' RETURNING *`,
      [id, adminId],
    )
  ).rows[0];
  if (!w) {
    const cur = (await pool.query('SELECT * FROM stablecoin_withdrawals WHERE id = $1', [id])).rows[0];
    if (!cur) throw new TradeError(404, 'Withdrawal not found');
    throw new TradeError(409, `This withdrawal is already ${cur.status}`);
  }
  try {
    const r = await binance.client().withdraw({
      coin: w.asset, network: w.network, address: w.address, amount: Number(w.amount),
      orderId: w.id.replace(/-/g, ''),
    });
    const upd = (
      await pool.query(
        `UPDATE stablecoin_withdrawals SET binance_id = $2, updated_at = now() WHERE id = $1 RETURNING *`,
        [w.id, r.binanceId],
      )
    ).rows[0];
    reserve.clearCache();
    return upd;
  } catch (err) {
    if (err.binanceCode !== undefined || err instanceof TradeError) {
      // Binance answered and refused: nothing was sent.
      return refund(pool, w.id, 'FAILED', `Binance refused: ${err.message}`, null);
    }
    // No answer (timeout, network): it may or may not have been sent. Leave
    // it SENDING; syncWithdrawals looks it up by our own order id.
    await pool.query(`UPDATE stablecoin_withdrawals SET error = $2, updated_at = now() WHERE id = $1`, [w.id, err.message]);
    return (await pool.query('SELECT * FROM stablecoin_withdrawals WHERE id = $1', [w.id])).rows[0];
  }
}

async function rejectWithdrawal(pool, adminId, id, reason) {
  const w = await refund(pool, id, 'REJECTED', String(reason || 'Rejected by Fareenn').slice(0, 300), adminId);
  if (!w) throw new TradeError(404, 'Withdrawal not found');
  return w;
}

/** Follow SENDING withdrawals on Binance until sent or failed. */
async function syncWithdrawals(pool) {
  if (!binance.configured()) return { sent: 0, failed: 0 };
  const rows = (await pool.query(`SELECT * FROM stablecoin_withdrawals WHERE status = 'SENDING'`)).rows;
  let sent = 0;
  let failed = 0;
  for (const w of rows) {
    let r;
    try {
      r = await binance.client().withdrawal(w.asset, w.id.replace(/-/g, ''));
    } catch (err) {
      console.warn('[stablecoins] withdrawal status check failed:', err.message);
      continue;
    }
    if (!r) {
      // Binance has no record: never sent. Give it back after 30 minutes.
      if (Date.now() - new Date(w.updated_at).getTime() > 30 * 60 * 1000) {
        await refund(pool, w.id, 'FAILED', 'Binance has no record of this withdrawal', null);
        failed++;
      }
      continue;
    }
    if (r.status === 6) {
      await pool.query(
        `UPDATE stablecoin_withdrawals SET status = 'SENT', tx_id = $2, binance_id = $3, network_fee = $4, updated_at = now()
          WHERE id = $1 AND status = 'SENDING'`,
        [w.id, r.txId, r.binanceId, r.fee || w.network_fee],
      );
      sent++;
    } else if ([1, 3, 5].includes(r.status)) {
      await refund(pool, w.id, 'FAILED', `Binance status ${r.status}`, null);
      failed++;
    }
  }
  return { sent, failed };
}

function publicWithdrawal(w) {
  return {
    id: w.id,
    asset: w.asset,
    network: w.network,
    networkName: binance.networkName(w.network),
    address: w.address,
    amount: Number(w.amount),
    networkFee: Number(w.network_fee),
    receives: round2(Number(w.amount) - Number(w.network_fee)),
    status: w.status,
    txId: w.tx_id || null,
    error: w.status === 'FAILED' || w.status === 'REJECTED' ? w.error : null,
    createdAt: w.created_at,
  };
}

async function listWithdrawals(db, userId) {
  const rows = (
    await db.query(
      `SELECT * FROM stablecoin_withdrawals WHERE user_id = $1 ORDER BY created_at DESC LIMIT 30`,
      [userId],
    )
  ).rows;
  return rows.map(publicWithdrawal);
}

async function adminQueue(db) {
  const [w, d] = await Promise.all([
    db.query(
      `SELECT w.*, u.full_name, u.wallet_number FROM stablecoin_withdrawals w JOIN users u ON u.id = w.user_id
        ORDER BY (w.status IN ('PENDING_APPROVAL','SENDING')) DESC, w.created_at DESC LIMIT 100`,
    ),
    db.query(
      `SELECT d.*, u.full_name, u.wallet_number FROM stablecoin_deposits d LEFT JOIN users u ON u.id = d.user_id
        ORDER BY (d.status = 'UNMATCHED') DESC, d.created_at DESC LIMIT 100`,
    ),
  ]);
  return {
    withdrawals: w.rows.map((r) => ({ ...publicWithdrawal(r), customer: r.full_name, walletId: r.wallet_number, error: r.error })),
    deposits: d.rows.map((r) => ({
      id: r.id, asset: r.asset, network: r.network, amount: Number(r.amount), txId: r.tx_id,
      status: r.status, customer: r.full_name, walletId: r.wallet_number, createdAt: r.created_at,
    })),
  };
}

let timer = null;
/** Background sync every minute while a Binance key is set. */
function startSync(pool) {
  if (timer || !binance.configured()) return;
  const tick = async () => {
    try {
      await syncDeposits(pool, { force: true });
      await syncWithdrawals(pool);
    } catch (err) {
      console.warn('[stablecoins] sync failed:', err.message);
    }
  };
  timer = setInterval(tick, 60 * 1000);
  timer.unref?.();
  tick();
}

module.exports = {
  options,
  createDepositIntent,
  syncDeposits,
  listDeposits,
  adminCreditDeposit,
  requestWithdrawal,
  send,
  rejectWithdrawal,
  syncWithdrawals,
  listWithdrawals,
  adminQueue,
  startSync,
};
