const express = require('express');
const cors = require('cors');
const config = require('./config');
const { migrate } = require('./db');

const app = express();
app.use(cors());
// Raised from the 100kb default so a payment-proof screenshot (base64 JSON
// body, no multipart upload pipeline yet) fits in a single request.
app.use(
  express.json({
    limit: '6mb',
    verify: (req, _res, buffer) => {
      req.rawBody = buffer;
    },
  }),
);

// Visiting the bare domain (e.g. checking "is the backend up?" in a browser)
// otherwise hits Express's default 404 "Cannot GET /" — reads as a broken
// server even when everything is fine, since this is an API-only backend
// with no root page. /health remains the real status endpoint.
app.get('/', (_req, res) =>
  res.json({ ok: true, service: 'fareenn-api', health: '/health' }),
);

app.get('/health', (_req, res) =>
  res.json({ ok: true, network: config.network, service: 'fareenn-api' }),
);

// GET /app/version?platform=android&build=12 — the app's force-update
// check (see lib/services/update_service.dart). No auth: it has to work
// before the user has signed in, on the very first screen.
app.get('/app/version', (req, res) => {
  const build = parseInt(req.query.build, 10) || 0;
  res.json({
    minBuildNumber: config.minAndroidBuildNumber,
    latestVersion: config.latestAndroidVersion,
    updateUrl: config.androidUpdateUrl,
    forceUpdate: build > 0 && build < config.minAndroidBuildNumber,
  });
});

app.use('/auth', require('./routes/auth'));
app.use('/wallet', require('./routes/wallet'));
app.use('/ledger', require('./routes/ledger'));
app.use('/trade', require('./routes/trade'));
app.use('/mobile-money', require('./routes/mobileMoney'));
app.use('/payments', require('./routes/payments'));
app.use('/transfers', require('./routes/transfers'));
app.use('/merchants', require('./routes/merchants'));
app.use('/bills', require('./routes/bills'));
app.use('/agents', require('./routes/agents'));
app.use('/p2p', require('./routes/p2p'));
app.use('/usd-topup', require('./routes/usdTopup'));
app.use('/mobile-agent', require('./routes/mobileAgent'));
app.use('/remittance', require('./routes/remittance'));
app.use('/banking', require('./routes/banking'));
app.use('/admin', require('./routes/admin'));
app.use('/cards', require('./routes/nfcCards'));
app.use('/social', require('./routes/social'));
app.use('/stablecoins', require('./routes/stablecoins'));
app.use('/digital-banking', require('./routes/digitalBanking'));

// Central error handler — no stack traces to clients.
app.use((err, _req, res, _next) => {
  console.error('[error]', err.message);
  res.status(500).json({ error: err.message || 'Internal error' });
});

migrate()
  .then(() => {
    // Real USDT / USDC: follow Binance deposits and withdrawals every minute
    // (does nothing until the Binance key is set).
    require('./services/stablecoinChain').startSync(require('./db').pool);
    // One line in the logs saying whether Binance answers (no keys shown).
    require('./services/stablecoinReserve').reserves({ fresh: true }).then((r) => {
      if (r.mode === 'none') return;
      console.log(r.ok
        ? `[stablecoins] Binance connected: USDT ${r.balances.USDT}, USDC ${r.balances.USDC}`
        : `[stablecoins] Binance NOT connected: ${r.error}`);
    });
    app.listen(config.port, () => {
      console.log(`\nFareenn API listening on http://localhost:${config.port}`);
      console.log(`Network: ${config.network} — custody: HD wallet (BIP44)\n`);
    });
  })
  .catch((err) => {
    console.error('[db] migration failed:', err.message);
    process.exit(1);
  });
