const crypto = require('crypto');
const express = require('express');
const { pool } = require('../db');
const { requireAuth } = require('../middleware/auth');
const config = require('../config');
const ledger = require('../services/ledger');
const notify = require('../services/notify');
const { topUpFee } = require('../services/pricing');
const { creditTopUpCommission, creditTopUpReferral } = require('../services/commission');
const compliance = require('../services/compliance');
const stablecoins = require('../services/stablecoins');
const stablecoinReserve = require('../services/stablecoinReserve');

const router = express.Router();

const GATEWAY_RAIL = {
  STRIPE: 'Card',
  PAYSTACK: 'M-Pesa',
  WAAFI: 'Waafi',
};

/**
 * Paystack posts charge.success independently of the customer app. This must
 * remain before requireAuth: authenticity comes from Paystack's HMAC
 * signature, not a user's JWT. It makes wallet crediting reliable when the
 * app is backgrounded or the last polling request misses the success state.
 */
router.post('/webhooks/paystack', async (req, res, next) => {
  try {
    if (!config.paystackSecretKey) {
      return res.status(503).json({ error: 'Paystack is not configured' });
    }

    const signature = String(req.headers['x-paystack-signature'] || '');
    const expected = crypto
      .createHmac('sha512', config.paystackSecretKey)
      .update(req.rawBody || Buffer.from(JSON.stringify(req.body || {})))
      .digest('hex');
    const signatureBuffer = Buffer.from(signature, 'hex');
    const expectedBuffer = Buffer.from(expected, 'hex');
    if (
      signatureBuffer.length !== expectedBuffer.length ||
      !crypto.timingSafeEqual(signatureBuffer, expectedBuffer)
    ) {
      return res.status(401).json({ error: 'Invalid Paystack signature' });
    }

    const event = req.body?.event;

    if (event === 'charge.success') {
      const reference = String(req.body?.data?.reference || '').trim();
      if (!reference) return res.sendStatus(200);

      const topUp = (
        await pool.query(
          `SELECT * FROM payment_topups
            WHERE gateway = 'PAYSTACK' AND provider_ref = $1`,
          [reference],
        )
      ).rows[0];
      if (!topUp) return res.sendStatus(200);

      const paidMinor = Number(req.body?.data?.amount);
      const expectedMinor = Math.round(chargedAmount(topUp) * 100);
      const paidCurrency = String(req.body?.data?.currency || '').toUpperCase();
      if (
        !Number.isFinite(paidMinor) ||
        paidMinor !== expectedMinor ||
        paidCurrency !== topUp.currency
      ) {
        return res.status(400).json({ error: 'Paystack amount or currency mismatch' });
      }

      await creditTopUp(topUp.id, 'success', {
        paystackWebhook: {
          eventId: req.body?.data?.id,
          reference,
          channel: req.body?.data?.channel,
        },
      });
      notify.notifyUser(topUp.user_id, {
        title: 'Deposit received',
        body: `${topUp.amount} ${topUp.currency} was added to your Fareenn wallet.`,
      });
      return res.sendStatus(200);
    }

    // Withdrawal payouts (money OUT via admin.js's complete-withdrawal ->
    // services/paystackTransfers.js) settle asynchronously — this is what
    // actually finalizes them from PROCESSING/PENDING_OTP to COMPLETED, or
    // releases the balance hold back to the customer on failure.
    if (['transfer.success', 'transfer.failed', 'transfer.reversed'].includes(event)) {
      const reference = String(req.body?.data?.reference || '').trim();
      if (!reference) return res.sendStatus(200);

      const movement = (
        await pool.query(
          `SELECT * FROM mobile_money_movements WHERE type = 'WITHDRAWAL' AND reference = $1`,
          [reference],
        )
      ).rows[0];
      if (!movement) return res.sendStatus(200);

      if (event === 'transfer.success') {
        await pool.query(
          `UPDATE mobile_money_movements SET status = 'COMPLETED', updated_at = now() WHERE id = $1`,
          [movement.id],
        );
        notify.notifyUser(movement.user_id, {
          title: 'Withdrawal complete',
          body: `Your ${movement.amount_kes} KES ${movement.rail} payout has arrived.`,
        });
        return res.sendStatus(200);
      }

      // transfer.failed / transfer.reversed — Paystack never delivered the
      // money, so release the hold instead of leaving the customer's KES
      // stuck in the clearing account indefinitely.
      const client = await pool.connect();
      try {
        await client.query('BEGIN');
        await client.query('UPDATE users SET kes_balance = kes_balance + $1 WHERE id = $2', [
          movement.amount_kes,
          movement.user_id,
        ]);
        const failedAmountUsd = Number((Number(movement.amount_kes) / config.kesPerUsd).toFixed(2));
        await ledger.postWithClient(
          client,
          movement.user_id,
          { title: `${movement.rail} withdrawal failed`, rail: movement.rail },
          [
            {
              accountName: 'Mobile money payout clearing',
              direction: 'debit',
              amountUsd: failedAmountUsd,
              memo: `Paystack ${event}`,
            },
            {
              accountName: 'Customer KES wallet',
              direction: 'credit',
              amountUsd: failedAmountUsd,
              memo: `${movement.amount_kes} KES released`,
            },
          ],
        );
        await client.query(
          `UPDATE mobile_money_movements SET status = 'FAILED', updated_at = now() WHERE id = $1`,
          [movement.id],
        );
        await client.query('COMMIT');
      } catch (err) {
        try { await client.query('ROLLBACK'); } catch (_) {/* ignore */}
        throw err;
      } finally {
        client.release();
      }
      notify.notifyUser(movement.user_id, {
        title: 'Withdrawal failed',
        body: `Your ${movement.amount_kes} KES ${movement.rail} withdrawal could not be delivered — the balance has been refunded to your wallet.`,
      });
      return res.sendStatus(200);
    }

    return res.sendStatus(200);
  } catch (err) {
    return next(err);
  }
});

router.use(requireAuth);

function cleanGateway(value) {
  const gateway = String(value || '').toUpperCase();
  if (!GATEWAY_RAIL[gateway]) throw new Error('gateway must be STRIPE, PAYSTACK or WAAFI');
  return gateway;
}

function cleanCurrency(value, gateway) {
  const currency = String(value || (gateway === 'PAYSTACK' ? 'KES' : 'USD')).toUpperCase();
  if (!['KES', 'USD'].includes(currency)) throw new Error('currency must be KES or USD');
  if (gateway === 'PAYSTACK' && currency !== 'KES') {
    throw new Error('M-Pesa through Paystack must settle in KES');
  }
  return currency;
}

/** Paystack's mobile_money charge only accepts E.164 (+254...), not 07... or 254... */
function normalizeKenyaPhone(phone) {
  const digits = phone.replace(/\D/g, '');
  const national = digits.startsWith('254') ? digits.slice(3) : digits.replace(/^0/, '');
  return `+254${national}`;
}

function cleanAmount(value) {
  const amount = Number(value);
  if (!Number.isFinite(amount) || amount <= 0) throw new Error('A positive amount is required');
  return Number(amount.toFixed(2));
}

/** What the customer pays for a top-up: amount + fee. */
function chargedAmount(topUp) {
  return Number(topUp.total_charged ?? topUp.amount);
}

function balanceColumn(currency) {
  return currency === 'KES' ? 'kes_balance' : 'usd_balance';
}

function amountUsd(amount, currency) {
  return currency === 'KES'
    ? Number((amount / config.kesPerUsd).toFixed(2))
    : Number(amount.toFixed(2));
}

async function parseGatewayResponse(response) {
  const text = await response.text();
  try {
    return text ? JSON.parse(text) : {};
  } catch (_) {
    return { raw: text };
  }
}

async function providerFetch(url, options) {
  let response;
  try {
    response = await fetch(url, options);
  } catch (err) {
    throw new Error(`Could not reach payment provider at ${url}: ${err.message}`);
  }
  const data = await parseGatewayResponse(response);
  if (!response.ok) {
    const message = data.error?.message || data.message || `Gateway request failed with ${response.status}`;
    const err = new Error(message);
    err.gatewayData = data;
    throw err;
  }
  return data;
}

async function createTopUp(client, userId, gateway, currency, amount, phone, metadata = {}) {
  const { fee, total } = topUpFee(amount);
  const inserted = await client.query(
    `INSERT INTO payment_topups (user_id, gateway, currency, amount, fee, total_charged, phone, metadata)
     VALUES ($1,$2,$3,$4,$5,$6,$7,$8)
     RETURNING *`,
    [userId, gateway, currency, amount, fee, total, phone || null, JSON.stringify(metadata)],
  );
  return inserted.rows[0];
}

async function markProviderRef(client, topUpId, providerRef, providerStatus, metadata = {}) {
  const updated = await client.query(
    `UPDATE payment_topups
        SET provider_ref = $1,
            provider_status = $2,
            metadata = metadata || $3::jsonb,
            updated_at = now()
      WHERE id = $4
      RETURNING *`,
    [providerRef || null, providerStatus || null, JSON.stringify(metadata), topUpId],
  );
  return updated.rows[0];
}

async function creditTopUpWithClient(client, topUpId, providerStatus, extraMetadata = {}) {
  const topUp = (
    await client.query('SELECT * FROM payment_topups WHERE id = $1 FOR UPDATE', [topUpId])
  ).rows[0];
  if (!topUp) throw new Error('Top-up not found');

  if (topUp.status === 'SUCCEEDED') {
    return { topUp, credited: false, alreadyCredited: true };
  }
  if (topUp.status !== 'PENDING') {
    throw new Error(`Top-up is ${topUp.status}`);
  }

  const column = balanceColumn(topUp.currency);
  await client.query(`UPDATE users SET ${column} = ${column} + $1 WHERE id = $2`, [
    topUp.amount,
    topUp.user_id,
  ]);
  let credited = (
    await client.query(
      `UPDATE payment_topups
          SET status = 'SUCCEEDED',
              provider_status = $1,
              metadata = metadata || $2::jsonb,
              credited_at = now(),
              updated_at = now()
        WHERE id = $3
        RETURNING *`,
      [providerStatus || 'success', JSON.stringify(extraMetadata), topUp.id],
    )
  ).rows[0];

  const usd = amountUsd(Number(topUp.amount), topUp.currency);
  const totalUsd = amountUsd(chargedAmount(topUp), topUp.currency);
  const feeUsd = Number((totalUsd - usd).toFixed(2));
  // The referring agent's share comes out of the fee (1.5% of 5%).
  const commission = await creditTopUpCommission(client, topUp, {
    percent: config.agentTopUpCommissionPercent,
    fee: Number(topUp.fee || 0),
  });
  const commissionUsd = commission
    ? Math.min(feeUsd, Number(compliance.toUsd(commission.amount, topUp.currency).toFixed(2)))
    : 0;
  // No agent? The friend who invited them gets the same share, in their wallet.
  const referral = commission
    ? null
    : await creditTopUpReferral(client, topUp, {
        percent: config.agentTopUpCommissionPercent,
        fee: Number(topUp.fee || 0),
      });
  const referralUsd = referral
    ? Math.min(feeUsd, Number(compliance.toUsd(referral.amount, topUp.currency).toFixed(2)))
    : 0;
  const entries = [
    { accountName: `${GATEWAY_RAIL[topUp.gateway]} settlement`, direction: 'debit', amountUsd: totalUsd, memo: topUp.provider_ref || topUp.id },
    { accountName: `Customer ${topUp.currency} wallet`, direction: 'credit', amountUsd: usd, memo: `${topUp.amount} ${topUp.currency} credited` },
  ];
  const revenueUsd = Number((feeUsd - commissionUsd - referralUsd).toFixed(2));
  if (revenueUsd > 0) {
    entries.push({ accountName: 'Top-up fee revenue', direction: 'credit', amountUsd: revenueUsd, memo: `${topUp.fee} ${topUp.currency} fee` });
  }
  if (referralUsd > 0) {
    entries.push({ accountName: 'Referral rewards', direction: 'credit', amountUsd: referralUsd, memo: `Referral reward ${referral.amount} ${topUp.currency}` });
  }
  if (commissionUsd > 0) {
    entries.push({ accountName: 'Agent commission', direction: 'credit', amountUsd: commissionUsd, memo: `Top-up commission ${commission.amount} ${topUp.currency}` });
  }
  await ledger.postWithClient(
    client,
    topUp.user_id,
    { title: `${GATEWAY_RAIL[topUp.gateway]} top-up`, rail: GATEWAY_RAIL[topUp.gateway] },
    entries,
  );
  if (referralUsd > 0) {
    // The inviter's side: shows as "Referral reward" in their activity.
    await ledger.postWithClient(
      client,
      referral.referrer.id,
      { title: 'Referral reward', rail: 'Referral' },
      [
        { accountName: 'Referral rewards', direction: 'debit', amountUsd: referralUsd, memo: topUp.id },
        { accountName: `Customer ${topUp.currency} wallet`, direction: 'credit', amountUsd: referralUsd, memo: `${referral.amount} ${topUp.currency} referral reward` },
      ],
    );
  }

  // Top-up "into USDT / USDC": convert what was just credited. If that
  // can't happen (switched off, Binance stock short), the money simply
  // stays in the USD / KES wallet — the customer is never left without it.
  let converted = null;
  const into = topUp.metadata && topUp.metadata.into;
  if (into) {
    await client.query('SAVEPOINT topup_into_coin');
    try {
      converted = await stablecoins.tradeInTx(
        client,
        topUp.user_id,
        { side: 'BUY', asset: into, currency: topUp.currency, amount: Number(topUp.amount) },
        { auto: true },
      );
      await client.query('RELEASE SAVEPOINT topup_into_coin');
    } catch (err) {
      await client.query('ROLLBACK TO SAVEPOINT topup_into_coin');
      console.warn(`[topup] could not convert ${topUp.id} into ${into}:`, err.message);
      credited = (
        await client.query(
          `UPDATE payment_topups SET metadata = metadata || $1::jsonb WHERE id = $2 RETURNING *`,
          [JSON.stringify({ intoFailed: err.message }), topUp.id],
        )
      ).rows[0];
    }
  }

  return { topUp: credited, credited: true, alreadyCredited: false, commission, referral, converted };
}

/** After the top-up is committed: tell the agent what they earned. */
function notifyAgentCommission(result) {
  const t = result?.topUp;
  const r = result?.referral;
  if (r) {
    notify.notifyUser(r.referrer.id, {
      title: 'Referral reward',
      body: `You earned ${t.currency} ${Number(r.amount).toFixed(2)} because a friend you invited topped up.`,
      kind: 'referral',
    });
  }
  const c = result?.commission;
  if (!c) return;
  notify.notifyUser(c.agent.user_id, {
    title: 'Commission earned',
    body: `You earned ${t.currency} ${c.own.toFixed(2)} from a customer's ${t.currency} ${Number(t.amount).toFixed(2)} top-up.`,
    kind: 'agent',
  });
}

async function creditTopUp(topUpId, providerStatus, extraMetadata = {}) {
  const client = await pool.connect();
  try {
    await client.query('BEGIN');
    const result = await creditTopUpWithClient(client, topUpId, providerStatus, extraMetadata);
    await client.query('COMMIT');
    notifyAgentCommission(result);
    return result;
  } catch (err) {
    try { await client.query('ROLLBACK'); } catch (_) {/* ignore */}
    throw err;
  } finally {
    client.release();
  }
}

function publicTopUp(topUp) {
  return {
    id: topUp.id,
    gateway: topUp.gateway,
    rail: GATEWAY_RAIL[topUp.gateway],
    currency: topUp.currency,
    amount: Number(topUp.amount),
    fee: Number(topUp.fee || 0),
    totalCharged: chargedAmount(topUp),
    amountUsd: amountUsd(Number(topUp.amount), topUp.currency),
    providerRef: topUp.provider_ref,
    providerStatus: topUp.provider_status,
    status: topUp.status,
    creditedAt: topUp.credited_at,
    createdAt: topUp.created_at,
    // Top-up straight into USDT / USDC.
    into: topUp.metadata?.into || null,
    intoFailed: Boolean(topUp.metadata?.intoFailed),
  };
}

router.get('/gateways', (_req, res) => {
  res.json({
    sandbox: config.paymentSandbox,
    feePercent: config.topUpFeePercent,
    gateways: [
      { gateway: 'STRIPE', rail: 'Card', currencies: ['USD', 'KES'] },
      { gateway: 'PAYSTACK', rail: 'M-Pesa', currencies: ['KES'] },
      { gateway: 'WAAFI', rail: 'Waafi', currencies: ['USD', 'KES'] },
    ],
  });
});

router.get('/topups', async (req, res, next) => {
  try {
    const rows = await pool.query(
      `SELECT * FROM payment_topups
        WHERE user_id = $1
        ORDER BY created_at DESC
        LIMIT 100`,
      [req.userId],
    );
    res.json(rows.rows.map(publicTopUp));
  } catch (err) {
    next(err);
  }
});

router.post('/topups', async (req, res, next) => {
  const client = await pool.connect();
  try {
    const gateway = cleanGateway(req.body?.gateway);
    const currency = cleanCurrency(req.body?.currency, gateway);
    const amount = cleanAmount(req.body?.amount);
    const phone = String(req.body?.phone || '').trim();
    // Optional: put the money straight into USDT / USDC instead of the
    // USD / KES wallet (converted on credit, from Fareenn's Binance stock).
    const into = req.body?.into ? String(req.body.into).toUpperCase() : null;
    if (into) {
      if (!stablecoins.ASSETS.includes(into)) return res.status(400).json({ error: 'into must be USDT or USDC' });
      const settings = await stablecoins.getSettings(pool);
      if (!(await stablecoins.mayBuy(pool, req.userId, settings))) {
        return res.status(403).json({ error: 'USDT and USDC are not available on your account yet' });
      }
      const usd = amountUsd(amount, currency);
      const coins = Math.floor(usd * (1 - settings.spreadPercent / 100) * 100) / 100;
      try {
        await stablecoinReserve.assertCovered(pool, into, coins, (st, msg) => Object.assign(new Error(msg), { status: st }));
      } catch (err) {
        if (err.status) return res.status(err.status).json({ error: err.message });
        throw err;
      }
    }
    if (gateway === 'WAAFI' && !phone) {
      return res.status(400).json({ error: 'phone is required for Waafi top-ups' });
    }
    if (gateway === 'PAYSTACK' && !phone) {
      return res.status(400).json({ error: 'phone is required for M-Pesa top-ups' });
    }

    await client.query('BEGIN');
    let topUp = await createTopUp(client, req.userId, gateway, currency, amount, phone, {
      returnUrl: req.body?.returnUrl || config.appPaymentReturnUrl,
      ...(into ? { into } : {}),
    });

    if (config.paymentSandbox) {
      topUp = await markProviderRef(
        client,
        topUp.id,
        `SANDBOX-${gateway}-${crypto.randomUUID()}`,
        'sandbox_success',
        { sandbox: true },
      );
      const credited = await creditTopUpWithClient(client, topUp.id, 'sandbox_success', { sandbox: true });
      await client.query('COMMIT');
      notifyAgentCommission(credited);
      return res.status(201).json({
        topUp: publicTopUp(credited.topUp),
        amountUsd: amountUsd(amount, currency),
        credited: true,
        sandbox: true,
        message: `${amount} ${currency} credited through ${GATEWAY_RAIL[gateway]} sandbox.`,
      });
    }

    let responsePayload = {};
    let waafiCredit = null;
    if (gateway === 'STRIPE') {
      if (!config.stripeSecretKey) throw new Error('STRIPE_SECRET_KEY is not configured');
      // PaymentIntent (not Checkout Session) so the app can collect card details
      // inline with Stripe's CardField instead of redirecting to a hosted page.
      const intent = await providerFetch('https://api.stripe.com/v1/payment_intents', {
        method: 'POST',
        headers: {
          Authorization: `Bearer ${config.stripeSecretKey}`,
          'Content-Type': 'application/x-www-form-urlencoded',
        },
        body: new URLSearchParams({
          amount: String(Math.round(chargedAmount(topUp) * 100)),
          currency: currency.toLowerCase(),
          'payment_method_types[0]': 'card',
          'metadata[topUpId]': topUp.id,
          'metadata[userId]': req.userId,
        }),
      });
      topUp = await markProviderRef(client, topUp.id, intent.id, intent.status, {
        stripe: { paymentIntentId: intent.id },
      });
      responsePayload = {
        clientSecret: intent.client_secret,
        providerRef: intent.id,
      };
    }

    if (gateway === 'PAYSTACK') {
      if (!config.paystackSecretKey) throw new Error('PAYSTACK_SECRET_KEY is not configured');
      // Direct mobile money charge (STK push to the phone) instead of a hosted
      // checkout redirect, so the app never has to open a browser tab.
      const charge = await providerFetch('https://api.paystack.co/charge', {
        method: 'POST',
        headers: {
          Authorization: `Bearer ${config.paystackSecretKey}`,
          'Content-Type': 'application/json',
        },
        body: JSON.stringify({
          email: req.body?.email || undefined,
          amount: Math.round(chargedAmount(topUp) * 100),
          currency: 'KES',
          mobile_money: {
            phone: normalizeKenyaPhone(phone),
            provider: 'mpesa',
          },
          metadata: {
            topUpId: topUp.id,
            userId: req.userId,
            currency,
            amount,
            fee: Number(topUp.fee),
            totalCharged: chargedAmount(topUp),
            wallet: 'KES',
          },
        }),
      });
      topUp = await markProviderRef(client, topUp.id, charge.data?.reference, charge.data?.status, {
        paystack: { chargeStatus: charge.data?.status },
      });
      responsePayload = {
        providerRef: charge.data?.reference,
        message: charge.data?.display_text || 'Check your phone to approve the M-Pesa payment.',
      };
    }

    if (gateway === 'WAAFI') {
      if (!config.waafiBackendUrl || !config.waafiMerchantUid || !config.waafiApiUserId || !config.waafiApiKey) {
        throw new Error('Waafi gateway is not configured');
      }
      const requestId = `KF-${Date.now()}-${crypto.randomBytes(4).toString('hex')}`;
      const referenceId = `KF-${topUp.id}`;
      const payload = {
        schemaVersion: '1.0',
        requestId,
        timestamp: String(Math.floor(Date.now() / 1000)),
        channelName: 'WEB',
        serviceName: 'API_PURCHASE',
        serviceParams: {
          merchantUid: config.waafiMerchantUid,
          apiUserId: config.waafiApiUserId,
          apiKey: config.waafiApiKey,
          paymentMethod: 'MWALLET_ACCOUNT',
          payerInfo: { accountNo: phone.replace(/\D/g, '') },
          transactionInfo: {
            referenceId,
            invoiceId: requestId,
            amount: String(chargedAmount(topUp)),
            currency,
            description: `Fareenn ${currency} wallet top-up (incl. fee)`,
          },
        },
        customMetadata: { topUpId: topUp.id, userId: req.userId },
      };
      // Relayed through the Render backend (same path wiilo's app uses), not called
      // directly, since Waafi is set up to accept requests from that service.
      const waafi = await providerFetch(`${config.waafiBackendUrl}/api/waafi/initiate`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(payload),
      });
      if (waafi.responseCode !== '2001') {
        throw new Error(waafi.responseMsg || 'Waafi payment was declined');
      }
      topUp = await markProviderRef(client, topUp.id, referenceId, waafi.responseMsg || 'initiated', { waafi });
      // Waafi's 2001 response is the successful completion response from
      // API_PURCHASE (the request waits while the customer approves the
      // mobile prompt). Credit in the same transaction so the client never
      // has to assert a provider status that it cannot independently know.
      const credited = await creditTopUpWithClient(
        client,
        topUp.id,
        waafi.responseMsg || 'success',
        { waafi },
      );
      topUp = credited.topUp;
      waafiCredit = credited;
      responsePayload = {
        providerRef: referenceId,
        waafi,
        credited: credited.credited || credited.alreadyCredited,
      };
    }

    await client.query('COMMIT');
    notifyAgentCommission(waafiCredit);
    res.status(201).json({
      topUp: publicTopUp(topUp),
      amountUsd: amountUsd(amount, currency),
      credited: responsePayload.credited === true,
      sandbox: false,
      ...responsePayload,
    });
  } catch (err) {
    try { await client.query('ROLLBACK'); } catch (_) {/* ignore */}
    next(err);
  } finally {
    client.release();
  }
});

router.post('/topups/verify', async (req, res, next) => {
  try {
    const gateway = cleanGateway(req.body?.gateway);
    const reference = String(req.body?.reference || req.body?.paymentIntentId || '').trim();
    if (!reference) return res.status(400).json({ error: 'reference is required' });

    const topUp = (
      await pool.query(
        `SELECT * FROM payment_topups
          WHERE gateway = $1 AND provider_ref = $2 AND user_id = $3`,
        [gateway, reference, req.userId],
      )
    ).rows[0];
    if (!topUp) return res.status(404).json({ error: 'Top-up not found' });

    // The signed provider webhook may win the race and credit this top-up
    // before the app's next fallback status request. In that case the local
    // transaction record is already authoritative: do not ask the provider
    // again and accidentally turn a completed payment back into "pending".
    if (topUp.status === 'SUCCEEDED') {
      return res.json({
        verified: true,
        credited: false,
        alreadyCredited: true,
        amountUsd: amountUsd(Number(topUp.amount), topUp.currency),
        topUp: publicTopUp(topUp),
      });
    }

    let verified = false;
    let providerStatus = 'verified';
    let metadata = {};

    if (gateway === 'STRIPE') {
      if (!config.stripeSecretKey) throw new Error('STRIPE_SECRET_KEY is not configured');
      if (reference.startsWith('cs_')) {
        const session = await providerFetch(`https://api.stripe.com/v1/checkout/sessions/${reference}`, {
          headers: { Authorization: `Bearer ${config.stripeSecretKey}` },
        });
        verified = session.payment_status === 'paid';
        providerStatus = session.payment_status || session.status;
        metadata = { stripeVerify: { checkoutSessionId: session.id, paymentStatus: session.payment_status } };
      } else {
        const intent = await providerFetch(`https://api.stripe.com/v1/payment_intents/${reference}`, {
          headers: { Authorization: `Bearer ${config.stripeSecretKey}` },
        });
        verified = intent.status === 'succeeded';
        providerStatus = intent.status;
        metadata = { stripeVerify: { id: intent.id, status: intent.status } };
      }
    } else if (gateway === 'PAYSTACK') {
      if (!config.paystackSecretKey) throw new Error('PAYSTACK_SECRET_KEY is not configured');
      // Direct mobile-money charges are asynchronous. The charge endpoint is
      // authoritative while the STK prompt is pending; transaction/verify can
      // return "not found" until Paystack has completed the charge.
      const paystackResponse = await fetch(
        `https://api.paystack.co/charge/${encodeURIComponent(reference)}`,
        { headers: { Authorization: `Bearer ${config.paystackSecretKey}` } },
      );
      const paystack = await parseGatewayResponse(paystackResponse);
      if (!paystackResponse.ok && ![400, 404].includes(paystackResponse.status)) {
        const message =
          paystack.error?.message ||
          paystack.message ||
          `Gateway request failed with ${paystackResponse.status}`;
        throw new Error(message);
      }
      verified = paystack.status === true && paystack.data?.status === 'success';
      providerStatus =
        paystack.data?.status ||
        (paystackResponse.ok ? paystack.message : 'pending') ||
        'pending';
      metadata = { paystackVerify: { status: providerStatus, channel: paystack.data?.channel } };
    } else if (gateway === 'WAAFI') {
      const accepted = ['success', 'approved', 'completed', 'paid'];
      providerStatus = String(req.body?.status || '').toLowerCase();
      verified = accepted.includes(providerStatus);
      metadata = { waafiVerify: { status: providerStatus, source: 'manual_or_callback' } };
    }

    if (!verified) {
      const failedStatuses = [
        'failed',
        'abandoned',
        'declined',
        'cancelled',
        'reversed',
      ];
      const failed = failedStatuses.includes(String(providerStatus).toLowerCase());
      // A mobile-money payment commonly remains pending for several seconds
      // after the phone prompt is approved. Pending is a valid polling state,
      // not a failed HTTP request.
      return res.json({
        verified: false,
        pending: !failed,
        failed,
        providerStatus,
        topUp: publicTopUp(topUp),
      });
    }

    const credited = await creditTopUp(topUp.id, providerStatus, metadata);
    res.json({
      verified: true,
      credited: credited.credited,
      alreadyCredited: credited.alreadyCredited,
      amountUsd: amountUsd(Number(credited.topUp.amount), credited.topUp.currency),
      topUp: publicTopUp(credited.topUp),
    });
  } catch (err) {
    next(err);
  }
});

module.exports = router;
