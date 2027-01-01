/**
 * Fareenn stablecoins (phase 1) — USDT / USDC on Fareenn's own books.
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

async function execute(side, req, res, next) {
  const client = await pool.connect();
  try {
    const result = await stablecoins.trade(client, req.userId, { ...(req.body || {}), side });
    res.json(result);
  } catch (err) {
    fail(res, next, err);
  } finally {
    client.release();
  }
}

/** POST /stablecoins/buy { asset, currency, amount } — amount is the fiat paid. */
router.post('/buy', (req, res, next) => execute('BUY', req, res, next));

/** POST /stablecoins/sell { asset, currency, amount } — amount is coins sold. */
router.post('/sell', (req, res, next) => execute('SELL', req, res, next));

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
