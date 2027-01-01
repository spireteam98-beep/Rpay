/**
 * Real-coin reserve check for Fareenn stablecoins.
 *
 * Fareenn's own Binance account holds the real USDT / USDC that back what
 * customers hold on Fareenn's books. Before a customer converts INTO a coin,
 * the server checks that the Binance account holds at least
 *   (all customers' holdings of that coin) + (the new amount).
 * If not, or if Binance can't be reached, the conversion is refused
 * ("fail closed"). Converting out of coins and paying with them never needs
 * the check: they only lower what Fareenn owes.
 *
 * STABLECOIN_RESERVE: binance (default) | none (local testing only).
 * Key settings: see binanceWallet.js. Separate from BINANCE_* (the old
 * testnet trading code) on purpose.
 */
const binance = require('./binanceWallet');

const CACHE_MS = 30 * 1000;
let cache = null; // { at, balances: { USDT, USDC } }

function mode() {
  return (process.env.STABLECOIN_RESERVE || 'binance').trim().toLowerCase() === 'none' ? 'none' : 'binance';
}

/** { ok, balances?, error? } — cached for 30 s. */
async function reserves({ fresh = false } = {}) {
  if (mode() === 'none') return { ok: true, mode: 'none', balances: null };
  if (!binance.configured()) return { ok: false, mode: 'binance', error: 'Binance key is not set' };
  if (!fresh && cache && Date.now() - cache.at < CACHE_MS) {
    return { ok: true, mode: 'binance', balances: cache.balances, checkedAt: new Date(cache.at) };
  }
  try {
    const balances = await binance.client().balances();
    cache = { at: Date.now(), balances };
    return { ok: true, mode: 'binance', balances, checkedAt: new Date(cache.at) };
  } catch (err) {
    return { ok: false, mode: 'binance', error: err.message };
  }
}

/**
 * Throws `makeError(503, …)` unless the reserve covers all customer holdings
 * of `asset` plus `extraCoins`. Always re-reads Binance (no cache) so two
 * quick conversions can't both pass on one stale balance.
 */
async function assertCovered(db, asset, extraCoins, makeError) {
  const r = await reserves({ fresh: true });
  if (r.mode === 'none') return;
  if (!r.ok) {
    console.warn('[stablecoins] reserve check failed:', r.error);
    throw makeError(503, `${asset} is temporarily unavailable. Please try again later.`);
  }
  const owed = Number(
    (await db.query('SELECT COALESCE(SUM(amount), 0) AS t FROM stablecoin_balances WHERE asset = $1', [asset]))
      .rows[0].t,
  );
  if (r.balances[asset] + 0.001 < owed + Number(extraCoins)) {
    console.warn(`[stablecoins] reserve short: ${asset} held ${r.balances[asset]}, needed ${owed + Number(extraCoins)}`);
    throw makeError(503, `${asset} is temporarily unavailable. Please try again later.`);
  }
}

module.exports = {
  reserves,
  assertCovered,
  mode,
  clearCache() { cache = null; },
};
