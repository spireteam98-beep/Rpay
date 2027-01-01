/**
 * Fareenn stablecoins (phase 1) — USDT / USDC on Fareenn's own books.
 * Customers move money in and out with POST /wallet/convert, and payments
 * in USD / KES draw on these balances automatically when short.
 * See services/stablecoins.js. Every route needs a signed-in customer; the
 * admin switch (stablecoin_settings.enabled) gates quotes and trades.
 */
const express = require('express');
const { pool } = require('../db');
const { requireAuth } = require('../middleware/auth');
const stablecoins = require('../services/stablecoins');
const chain = require('../services/stablecoinChain');

const router = express.Router();
router.use(requireAuth);

function fail(res, next, err) {
  if (err instanceof stablecoins.TradeError) return res.status(err.status).json({ error: err.message });
  return next(err);
}

/** GET /stablecoins — balances, spread, limits, and whether trading is on. */
router.get('/', async (req, res, next) => {
  try {
    res.json(await stablecoins.overview(pool, req.userId));
  } catch (err) {
    fail(res, next, err);
  }
});

/** POST /stablecoins/quote { side, asset, currency, amount } — no money moves. */
router.post('/quote', async (req, res, next) => {
  try {
    res.json(await stablecoins.quote(pool, req.userId, req.body || {}));
  } catch (err) {
    fail(res, next, err);
  }
});

/** GET /stablecoins/trades — the customer's own trades, newest first. */
router.get('/trades', async (req, res, next) => {
  try {
    const limit = Math.min(Math.max(Number(req.query.limit) || 50, 1), 200);
    res.json({ trades: await stablecoins.listTrades(pool, req.userId, limit) });
  } catch (err) {
    fail(res, next, err);
  }
});

// ── Real USDT / USDC in and out (through Fareenn's Binance account) ──

/** GET /stablecoins/chain — networks, fees, minimums for Deposit / Withdraw. */
router.get('/chain', async (req, res, next) => {
  try {
    res.json(await chain.options(pool, req.userId));
  } catch (err) {
    fail(res, next, err);
  }
});

/**
 * POST /stablecoins/deposits { asset, network, amount } — start a deposit.
 * Returns the address and the EXACT amount to send (unique cents).
 */
router.post('/deposits', async (req, res, next) => {
  try {
    res.status(201).json({ deposit: await chain.createDepositIntent(pool, req.userId, req.body || {}) });
  } catch (err) {
    fail(res, next, err);
  }
});

/** GET /stablecoins/deposits — the customer's deposits (checks Binance first). */
router.get('/deposits', async (req, res, next) => {
  try {
    await chain.syncDeposits(pool).catch((e) => console.warn('[stablecoins] sync:', e.message));
    res.json({ deposits: await chain.listDeposits(pool, req.userId) });
  } catch (err) {
    fail(res, next, err);
  }
});

/** POST /stablecoins/withdrawals { asset, network, address, amount } */
router.post('/withdrawals', async (req, res, next) => {
  try {
    res.status(201).json({ withdrawal: await chain.requestWithdrawal(pool, req.userId, req.body || {}) });
  } catch (err) {
    fail(res, next, err);
  }
});

/** GET /stablecoins/withdrawals — the customer's withdrawals. */
router.get('/withdrawals', async (req, res, next) => {
  try {
    res.json({ withdrawals: await chain.listWithdrawals(pool, req.userId) });
  } catch (err) {
    fail(res, next, err);
  }
});

module.exports = router;
