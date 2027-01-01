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

module.exports = router;
