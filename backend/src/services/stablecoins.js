/**
 * Fareenn stablecoins, phase 1: USDT and USDC held on Fareenn's own books.
 *
 * A customer buys coins with their USD or KES wallet and sells them back.
 * One coin is worth one US dollar; Fareenn keeps a spread (set by the admin)
 * on every trade. Nothing touches a blockchain yet: Fareenn buys the real
 * coins on its own exchange account to match what customers hold (the admin
 * holdings report says how much). Deposits / withdrawals to outside wallets
 * are phase 2.
 *
 * Every trade is one balanced ledger transaction (rail 'Stablecoin'):
 *   BUY : debit  Customer <fiat> wallet   (what they paid, in USD)
 *         credit Customer <coin> wallet   (coins received)
 *         credit Stablecoin spread revenue
 *   SELL: debit  Customer <coin> wallet   (coins given up)
 *         credit Customer <fiat> wallet   (what they got, in USD)
 *         credit Stablecoin spread revenue
 */
const config = require('../config');
const ledger = require('./ledger');
const reserve = require('./stablecoinReserve');

const ASSETS = ['USDT', 'USDC'];
const FIAT = ['USD', 'KES'];
const RAIL = 'Stablecoin';
const SPREAD_ACCOUNT = 'Stablecoin spread revenue';

class TradeError extends Error {
  constructor(status, message) {
    super(message);
    this.status = status;
  }
}

// Money is kept to the cent; round customer-facing results down so
// Fareenn never pays out a fraction of a cent it didn't receive.
const floor2 = (v) => Math.floor(Number(v) * 100 + 1e-6) / 100;
const round2 = (v) => Math.round(Number(v) * 100) / 100;
const rate = () => Number(config.kesPerUsd) || 129;

async function getSettings(db) {
  const row = (await db.query('SELECT * FROM stablecoin_settings WHERE id = 1')).rows[0] || {};
  return {
    enabled: row.enabled === true,
    spreadPercent: Number(row.spread_percent ?? 1),
    minUsd: Number(row.min_usd ?? 1),
    dailyLimitUsd: Number(row.daily_limit_usd ?? 1000),
    testersOnly: row.testers_only !== false,
    testerWallets: Array.isArray(row.tester_wallets) ? row.tester_wallets : [],
    withdrawalsNeedApproval: row.withdrawals_need_approval !== false,
    updatedAt: row.updated_at || null,
  };
}

/**
 * May this customer convert INTO coins? While testersOnly is on, only the
 * Wallet IDs on the admin's tester list may. Anyone already holding coins
 * can always convert them out or spend them.
 */
async function mayBuy(db, userId, settings) {
  if (!settings.enabled) return false;
  if (!settings.testersOnly) return true;
  const w = (await db.query('SELECT wallet_number FROM users WHERE id = $1', [userId])).rows[0]?.wallet_number;
  return Boolean(w) && settings.testerWallets.includes(w);
}

function normalise({ side, asset, currency, amount }) {
  const s = String(side || '').toUpperCase();
  const a = String(asset || '').toUpperCase();
  const c = String(currency || '').toUpperCase();
  const n = Number(amount);
  if (!['BUY', 'SELL'].includes(s)) throw new TradeError(400, 'side must be BUY or SELL');
  if (!ASSETS.includes(a)) throw new TradeError(400, 'asset must be USDT or USDC');
  if (!FIAT.includes(c)) throw new TradeError(400, 'currency must be USD or KES');
  if (!Number.isFinite(n) || n <= 0) throw new TradeError(400, 'A positive amount is required');
  return { side: s, asset: a, currency: c, amount: round2(n) };
}

/**
 * Price a trade. For BUY, `amount` is the fiat the customer pays; for SELL,
 * it is the number of coins they sell.
 */
function price(input, settings) {
  const { side, asset, currency, amount } = normalise(input);
  const s = settings.spreadPercent / 100;
  const kes = rate();
  let fiatAmount;
  let coinAmount;
  let usdValue;
  let spreadUsd;
  if (side === 'BUY') {
    fiatAmount = amount;
    usdValue = currency === 'USD' ? amount : round2(amount / kes);
    coinAmount = floor2(usdValue * (1 - s));
    spreadUsd = round2(usdValue - coinAmount);
  } else {
    coinAmount = amount;
    usdValue = amount;
    const netUsd = floor2(amount * (1 - s));
    spreadUsd = round2(amount - netUsd);
    fiatAmount = currency === 'USD' ? netUsd : floor2(netUsd * kes);
  }
  if (coinAmount <= 0 || fiatAmount <= 0) throw new TradeError(400, 'Amount is too small');
  return {
    side, asset, currency, fiatAmount, coinAmount, usdValue, spreadUsd,
    spreadPercent: settings.spreadPercent,
    kesPerUsd: kes,
    // What one coin costs (BUY) or pays (SELL) in the chosen currency.
    pricePerCoin: round2(fiatAmount / coinAmount),
  };
}

async function usedTodayUsd(db, userId) {
  const r = await db.query(
    `SELECT COALESCE(SUM(usd_value), 0) AS used FROM stablecoin_trades
      WHERE user_id = $1 AND created_at > now() - interval '24 hours'`,
    [userId],
  );
  return Number(r.rows[0].used);
}

function checkLimits(quote, settings, used) {
  if (quote.usdValue < settings.minUsd) {
    throw new TradeError(400, `The smallest trade is USD ${settings.minUsd.toFixed(2)}`);
  }
  if (used + quote.usdValue > settings.dailyLimitUsd + 0.001) {
    const left = Math.max(0, settings.dailyLimitUsd - used);
    throw new TradeError(
      400,
      `Daily limit is USD ${settings.dailyLimitUsd.toFixed(2)}. You can trade USD ${left.toFixed(2)} more in the next 24 hours.`,
    );
  }
}

async function balances(db, userId) {
  const rows = (
    await db.query('SELECT asset, amount FROM stablecoin_balances WHERE user_id = $1', [userId])
  ).rows;
  const out = {};
  for (const a of ASSETS) out[a] = 0;
  for (const r of rows) out[r.asset] = Number(r.amount);
  return out;
}

async function overview(db, userId) {
  const [settings, bal, used, user] = await Promise.all([
    getSettings(db), balances(db, userId), usedTodayUsd(db, userId),
    db.query('SELECT usd_balance, kes_balance FROM users WHERE id = $1', [userId]),
  ]);
  const u = user.rows[0] || {};
  const canBuy = await mayBuy(db, userId, settings);
  const holds = ASSETS.some((a) => bal[a] > 0);
  return {
    // Shown in the app for testers, and for anyone who still holds coins.
    available: settings.enabled && (canBuy || holds),
    canBuy,
    assets: ASSETS.map((a) => ({ asset: a, balance: bal[a], usdValue: bal[a] })),
    fiat: { USD: Number(u.usd_balance || 0), KES: Number(u.kes_balance || 0) },
    spreadPercent: settings.spreadPercent,
    minUsd: settings.minUsd,
    dailyLimitUsd: settings.dailyLimitUsd,
    usedTodayUsd: round2(used),
    kesPerUsd: rate(),
  };
}

async function quote(db, userId, input) {
  const settings = await getSettings(db);
  if (!settings.enabled) throw new TradeError(403, 'USDT and USDC are not available yet');
  const q = price(input, settings);
  if (q.side === 'BUY' && !(await mayBuy(db, userId, settings))) {
    throw new TradeError(403, 'USDT and USDC are only open to testers for now');
  }
  checkLimits(q, settings, await usedTodayUsd(db, userId));
  return q;
}

/** Execute a conversion in its own database transaction. `client` must be a pool client. */
async function trade(client, userId, input) {
  await client.query('BEGIN');
  try {
    const result = await tradeInTx(client, userId, input);
    await client.query('COMMIT');
    return result;
  } catch (err) {
    await client.query('ROLLBACK').catch(() => {});
    throw err;
  }
}

/**
 * The conversion itself, inside a transaction the caller already opened
 * (so a payment can convert coins and spend them atomically).
 * opts.auto: converted behind the scenes to cover a payment — no minimum
 * or daily conversion limit (the payment has its own limits).
 */
async function tradeInTx(client, userId, input, opts = {}) {
  {
    const settings = await getSettings(client);
    if (!settings.enabled) throw new TradeError(403, 'USDT and USDC are not available yet');
    const q = price(input, settings);

    // Lock the customer so two trades can't spend the same balance.
    const user = (
      await client.query(
        'SELECT usd_balance, kes_balance, suspended_at FROM users WHERE id = $1 FOR UPDATE',
        [userId],
      )
    ).rows[0];
    if (!user) throw new TradeError(404, 'User not found');
    if (user.suspended_at) throw new TradeError(403, 'This account has been suspended');
    if (!opts.auto) checkLimits(q, settings, await usedTodayUsd(client, userId));
    if (q.side === 'BUY') {
      if (!(await mayBuy(client, userId, settings))) {
        throw new TradeError(403, 'USDT and USDC are only open to testers for now');
      }
      // Real coins on Fareenn's Binance account must cover everything owed.
      await reserve.assertCovered(client, q.asset, q.coinAmount, (st, msg) => new TradeError(st, msg));
    }

    const fiatCol = q.currency === 'USD' ? 'usd_balance' : 'kes_balance';
    await client.query(
      `INSERT INTO stablecoin_balances (user_id, asset, amount) VALUES ($1, $2, 0)
       ON CONFLICT (user_id, asset) DO NOTHING`,
      [userId, q.asset],
    );
    const coinBal = Number(
      (
        await client.query(
          'SELECT amount FROM stablecoin_balances WHERE user_id = $1 AND asset = $2 FOR UPDATE',
          [userId, q.asset],
        )
      ).rows[0].amount,
    );

    let fiatUsd; // the fiat leg in USD, for the ledger
    if (q.side === 'BUY') {
      if (Number(user[fiatCol]) + 0.001 < q.fiatAmount) {
        throw new TradeError(400, `Not enough ${q.currency} balance`);
      }
      await client.query(`UPDATE users SET ${fiatCol} = ${fiatCol} - $1 WHERE id = $2`, [q.fiatAmount, userId]);
      await client.query(
        'UPDATE stablecoin_balances SET amount = amount + $1 WHERE user_id = $2 AND asset = $3',
        [q.coinAmount, userId, q.asset],
      );
      fiatUsd = q.usdValue;
    } else {
      if (coinBal + 0.001 < q.coinAmount) throw new TradeError(400, `Not enough ${q.asset}`);
      await client.query(
        'UPDATE stablecoin_balances SET amount = amount - $1 WHERE user_id = $2 AND asset = $3',
        [q.coinAmount, userId, q.asset],
      );
      await client.query(`UPDATE users SET ${fiatCol} = ${fiatCol} + $1 WHERE id = $2`, [q.fiatAmount, userId]);
      fiatUsd = round2(q.usdValue - q.spreadUsd);
    }

    const fiatMemo = `${q.currency} ${q.fiatAmount.toFixed(2)}`;
    const coinMemo = `${q.coinAmount.toFixed(2)} ${q.asset}`;
    const entries = q.side === 'BUY'
      ? [
        { accountName: `Customer ${q.currency} wallet`, direction: 'debit', amountUsd: fiatUsd, memo: fiatMemo },
        { accountName: `Customer ${q.asset} wallet`, direction: 'credit', amountUsd: q.coinAmount, memo: coinMemo },
      ]
      : [
        { accountName: `Customer ${q.asset} wallet`, direction: 'debit', amountUsd: q.coinAmount, memo: coinMemo },
        { accountName: `Customer ${q.currency} wallet`, direction: 'credit', amountUsd: fiatUsd, memo: fiatMemo },
      ];
    // Any rounding difference from KES conversion lands in the spread line
    // so the transaction always balances to the cent.
    const debit = entries[0].amountUsd;
    const credit = entries[1].amountUsd;
    const spreadLine = round2(debit - credit);
    if (spreadLine > 0) {
      entries.push({ accountName: SPREAD_ACCOUNT, direction: 'credit', amountUsd: spreadLine, memo: `${settings.spreadPercent}% spread` });
    } else if (spreadLine < 0) {
      entries.push({ accountName: SPREAD_ACCOUNT, direction: 'debit', amountUsd: -spreadLine, memo: 'rounding' });
    }

    await ledger.postWithClient(
      client,
      userId,
      {
        title: q.side === 'BUY' ? `Convert ${q.currency} to ${q.asset}` : `Convert ${q.asset} to ${q.currency}`,
        rail: RAIL,
      },
      entries,
    );
    const row = (
      await client.query(
        `INSERT INTO stablecoin_trades
           (user_id, side, asset, fiat_currency, fiat_amount, coin_amount, usd_value, spread_usd, spread_percent, auto)
         VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10) RETURNING id, created_at`,
        [userId, q.side, q.asset, q.currency, q.fiatAmount, q.coinAmount, q.usdValue, spreadLine, settings.spreadPercent, opts.auto === true],
      )
    ).rows[0];
    return { id: row.id, createdAt: row.created_at, ...q, spreadUsd: spreadLine };
  }
}

const ceil2 = (v) => Math.ceil(Number(v) * 100 - 1e-6) / 100;

/**
 * Before a payment in USD / KES: if that wallet is short, convert just the
 * missing amount from the customer's USDT, then USDC, inside the payment's
 * own transaction. Does nothing when the wallet already has enough, when
 * stablecoins are switched off, or when the customer holds no coins (the
 * payment then fails with its usual "not enough balance").
 * Returns the conversions made (empty when none).
 */
async function coverShortfall(client, userId, currency, amount) {
  const cur = String(currency || '').toUpperCase();
  if (!FIAT.includes(cur) || !(Number(amount) > 0)) return [];
  const settings = await getSettings(client);
  if (!settings.enabled) return [];
  const fiatCol = cur === 'USD' ? 'usd_balance' : 'kes_balance';
  const s = settings.spreadPercent / 100;
  const done = [];
  for (const asset of ASSETS) {
    const have = Number(
      (await client.query(`SELECT ${fiatCol} AS b FROM users WHERE id = $1 FOR UPDATE`, [userId])).rows[0]?.b || 0,
    );
    const shortfall = round2(Number(amount) - have);
    if (shortfall <= 0) break;
    const held = Number(
      (
        await client.query(
          'SELECT amount FROM stablecoin_balances WHERE user_id = $1 AND asset = $2',
          [userId, asset],
        )
      ).rows[0]?.amount || 0,
    );
    if (held <= 0) continue;
    const netUsd = cur === 'USD' ? shortfall : ceil2(shortfall / rate());
    const coins = Math.min(held, ceil2(netUsd / (1 - s)));
    if (coins <= 0) continue;
    try {
      done.push(await tradeInTx(client, userId, { side: 'SELL', asset, currency: cur, amount: coins }, { auto: true }));
    } catch (err) {
      // Too small to convert, etc.: leave it; the payment then reports
      // "not enough balance" as usual.
      if (!(err instanceof TradeError)) throw err;
    }
  }
  return done;
}

async function listTrades(db, userId, limit = 50) {
  const rows = (
    await db.query(
      `SELECT id, side, asset, fiat_currency, fiat_amount, coin_amount, spread_usd, created_at
         FROM stablecoin_trades WHERE user_id = $1 ORDER BY created_at DESC LIMIT $2`,
      [userId, limit],
    )
  ).rows;
  return rows.map((r) => ({
    id: r.id, side: r.side, asset: r.asset, currency: r.fiat_currency,
    fiatAmount: Number(r.fiat_amount), coinAmount: Number(r.coin_amount),
    spreadUsd: Number(r.spread_usd), createdAt: r.created_at,
  }));
}

/** Admin: settings plus what Fareenn owes customers in coins. */
async function adminReport(db) {
  const [settings, holdings, volume] = await Promise.all([
    getSettings(db),
    db.query(
      `SELECT asset, COALESCE(SUM(amount), 0) AS total, COUNT(*) FILTER (WHERE amount > 0) AS holders
         FROM stablecoin_balances GROUP BY asset`,
    ),
    db.query(
      `SELECT asset, side,
              COALESCE(SUM(coin_amount) FILTER (WHERE created_at > now() - interval '24 hours'), 0) AS coins_24h,
              COALESCE(SUM(spread_usd), 0) AS spread_all,
              COUNT(*) AS trades
         FROM stablecoin_trades GROUP BY asset, side`,
    ),
  ]);
  const assets = ASSETS.map((asset) => {
    const h = holdings.rows.find((r) => r.asset === asset);
    const buys = volume.rows.find((r) => r.asset === asset && r.side === 'BUY');
    const sells = volume.rows.find((r) => r.asset === asset && r.side === 'SELL');
    return {
      asset,
      customerHoldings: round2(h ? h.total : 0),
      holders: Number(h ? h.holders : 0),
      bought24h: round2(buys ? buys.coins_24h : 0),
      sold24h: round2(sells ? sells.coins_24h : 0),
      trades: Number(buys ? buys.trades : 0) + Number(sells ? sells.trades : 0),
      spreadEarnedUsd: round2(Number(buys ? buys.spread_all : 0) + Number(sells ? sells.spread_all : 0)),
    };
  });
  const r = await reserve.reserves({ fresh: true });
  return {
    settings,
    assets,
    // Fareenn must hold at least this many real coins on its exchange account.
    mustHold: Object.fromEntries(assets.map((a) => [a.asset, a.customerHoldings])),
    // What the Binance account actually holds right now.
    reserve: {
      mode: r.mode,
      ok: r.ok,
      error: r.error || null,
      held: r.balances,
      covered: r.balances
        ? Object.fromEntries(assets.map((a) => [a.asset, r.balances[a.asset] + 0.001 >= a.customerHoldings]))
        : null,
    },
  };
}

async function updateSettings(db, adminId, body) {
  const current = await getSettings(db);
  const next = {
    enabled: body.enabled === undefined ? current.enabled : body.enabled === true,
    spreadPercent: body.spreadPercent === undefined ? current.spreadPercent : Number(body.spreadPercent),
    minUsd: body.minUsd === undefined ? current.minUsd : Number(body.minUsd),
    dailyLimitUsd: body.dailyLimitUsd === undefined ? current.dailyLimitUsd : Number(body.dailyLimitUsd),
    testersOnly: body.testersOnly === undefined ? current.testersOnly : body.testersOnly !== false,
    testerWallets: body.testerWallets === undefined
      ? current.testerWallets
      : [...new Set((Array.isArray(body.testerWallets) ? body.testerWallets : []).map((w) => String(w).trim()).filter(Boolean))],
    withdrawalsNeedApproval: body.withdrawalsNeedApproval === undefined
      ? current.withdrawalsNeedApproval
      : body.withdrawalsNeedApproval !== false,
  };
  if (next.testerWallets.length > 200 || next.testerWallets.some((w) => !/^\d{1,12}$/.test(w))) {
    throw new TradeError(400, 'testerWallets must be a list of Wallet IDs (digits)');
  }
  if (!Number.isFinite(next.spreadPercent) || next.spreadPercent < 0 || next.spreadPercent >= 20) {
    throw new TradeError(400, 'spreadPercent must be between 0 and 20');
  }
  if (!Number.isFinite(next.minUsd) || next.minUsd <= 0) throw new TradeError(400, 'minUsd must be positive');
  if (!Number.isFinite(next.dailyLimitUsd) || next.dailyLimitUsd < next.minUsd) {
    throw new TradeError(400, 'dailyLimitUsd must be at least minUsd');
  }
  await db.query(
    `UPDATE stablecoin_settings SET enabled = $1, spread_percent = $2, min_usd = $3,
            daily_limit_usd = $4, testers_only = $6, tester_wallets = $7, withdrawals_need_approval = $8,
            updated_by = $5, updated_at = now() WHERE id = 1`,
    [next.enabled, next.spreadPercent, next.minUsd, next.dailyLimitUsd, adminId, next.testersOnly, next.testerWallets, next.withdrawalsNeedApproval],
  );
  return getSettings(db);
}

module.exports = {
  ASSETS, RAIL, TradeError,
  getSettings, mayBuy, price, overview, quote, trade, tradeInTx, coverShortfall, listTrades, adminReport, updateSettings,
};
