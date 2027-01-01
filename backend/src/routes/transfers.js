const express = require('express');
const { pool } = require('../db');
const { requireAuth } = require('../middleware/auth');
const ledger = require('../services/ledger');
const compliance = require('../services/compliance');
const notify = require('../services/notify');
const { resolveUserByIdentifier } = require('../services/users');
const merchantPay = require('../services/merchantPay');
const stablecoins = require('../services/stablecoins');

const router = express.Router();
router.use(requireAuth);

function cleanCurrency(value) {
  const currency = String(value || 'KES').toUpperCase();
  if (!['KES', 'USD'].includes(currency)) throw new Error('currency must be KES or USD');
  return currency;
}

function balanceColumn(currency) {
  return currency === 'KES' ? 'kes_balance' : 'usd_balance';
}

/**
 * GET /transfers/recipient?q= — who a Wallet ID (0001), email or phone
 * belongs to, so Send can show the name before the money goes. Name and
 * Wallet ID only; never the email, phone or balance.
 */
router.get('/recipient', async (req, res, next) => {
  try {
    const q = String(req.query.q || '').trim();
    if (!q) return res.status(400).json({ error: 'Enter a Wallet ID, email or phone' });
    const user = await resolveUserByIdentifier(pool, q, 'id, full_name, wallet_number, avatar_url, status');
    if (!user) {
      // A Merchant ID (001) or till number: paying a business.
      const merchant = await merchantPay.findActiveMerchantByTill(pool, q);
      if (merchant) {
        return res.json({
          fullName: merchant.name,
          merchantId: merchant.merchant_number,
          tillNumber: merchant.till_number,
          isMerchant: true,
        });
      }
    }
    if (!user || user.status !== 'ACTIVE') {
      return res.status(404).json({ error: 'No Fareenn account found' });
    }
    if (user.id === req.userId) return res.status(400).json({ error: "That's your own account" });
    res.json({
      fullName: user.full_name,
      walletId: user.wallet_number,
      avatarUrl: user.avatar_url || null,
    });
  } catch (err) {
    next(err);
  }
});

router.get('/', async (req, res, next) => {
  try {
    const rows = await pool.query(
      `SELECT t.*, s.full_name AS sender_name, r.full_name AS recipient_name
         FROM p2p_transfers t
         JOIN users s ON s.id = t.sender_user_id
         JOIN users r ON r.id = t.recipient_user_id
        WHERE t.sender_user_id = $1 OR t.recipient_user_id = $1
        ORDER BY t.created_at DESC
        LIMIT 100`,
      [req.userId],
    );
    res.json(rows.rows);
  } catch (err) {
    next(err);
  }
});

router.post('/', async (req, res, next) => {
  const client = await pool.connect();
  try {
    const recipient = String(req.body?.recipient || '').trim().toLowerCase();
    const currency = cleanCurrency(req.body?.currency);
    const amount = Number(req.body?.amount);
    const memo = String(req.body?.memo || '').trim();
    if (!recipient || !Number.isFinite(amount) || amount <= 0) {
      return res.status(400).json({ error: 'recipient and positive amount are required' });
    }

    await client.query('BEGIN');
    // Email, phone, @username or Fareenn ID — same lookup as messages/follows.
    const receiver = await resolveUserByIdentifier(client, req.body?.recipient, 'id, full_name');
    if (!receiver) {
      // Not a person — maybe a merchant till number typed into Send / Pay
      // (the Pay button opens the Send screen). Pay the business instead of
      // failing with "Recipient not found".
      const till = await merchantPay.findActiveMerchantByTill(client, recipient);
      if (till) {
        const paid = await merchantPay.payMerchantTill(client, {
          payerId: req.userId,
          tillNumber: recipient,
          currency,
          amount,
        });
        if (paid.error) {
          await client.query('ROLLBACK');
          return res.status(paid.status).json({ error: paid.error });
        }
        await client.query('COMMIT');
        merchantPay.notifyMerchantSale(paid.merchant, { amount, currency });
        return res.status(201).json({
          transfer: { id: paid.payment.id, kind: 'merchant_payment' },
          payment: paid.payment,
          merchant: {
            name: paid.merchant.name,
            tillNumber: paid.merchant.till_number,
            merchantId: paid.merchant.merchant_number,
          },
        });
      }
      await client.query('ROLLBACK');
      return res.status(404).json({
        error:
          'No Fareenn account or business matches that. Check the email, phone, ' +
          'Wallet ID (0001), Merchant ID (001) or till number.',
      });
    }
    if (receiver.id === req.userId) {
      await client.query('ROLLBACK');
      return res.status(400).json({ error: 'Cannot transfer to yourself' });
    }

    const amountUsd = compliance.toUsd(amount, currency);
    const limit = await compliance.checkUserLimit(
      client,
      req.userId,
      amountUsd,
      `P2P ${currency} transfer`,
    );
    const screen = await compliance.screenText(client, req.userId, 'P2P transfer memo', memo);
    if (!limit.allowed || !screen.clear) {
      await client.query('ROLLBACK');
      return res.status(403).json({ error: 'Transfer requires compliance review' });
    }

    // Short in this currency? Cover the gap from USDT / USDC behind the scenes.
    await stablecoins.coverShortfall(client, req.userId, currency, amount);
    const column = balanceColumn(currency);
    const sender = (
      await client.query(
        `SELECT ${column} AS balance, full_name FROM users WHERE id = $1 FOR UPDATE`,
        [req.userId],
      )
    ).rows[0];
    await client.query('SELECT id FROM users WHERE id = $1 FOR UPDATE', [receiver.id]);
    if (Number(sender.balance) < amount) {
      await client.query('ROLLBACK');
      return res.status(400).json({ error: `Not enough ${currency} balance` });
    }

    await client.query(`UPDATE users SET ${column} = ${column} - $1 WHERE id = $2`, [
      amount,
      req.userId,
    ]);
    await client.query(`UPDATE users SET ${column} = ${column} + $1 WHERE id = $2`, [
      amount,
      receiver.id,
    ]);
    const transfer = await client.query(
      `INSERT INTO p2p_transfers
        (sender_user_id, recipient_user_id, currency, amount, memo)
       VALUES ($1,$2,$3,$4,$5)
       RETURNING *`,
      [req.userId, receiver.id, currency, amount, memo || null],
    );

    await ledger.postWithClient(
      client,
      req.userId,
      { title: `Sent ${currency} to ${receiver.full_name}`, rail: 'Fareenn P2P' },
      [
        { accountName: `Customer ${currency} wallet`, direction: 'debit', amountUsd, memo },
        // Ledger account name kept from before the rename: existing ledger
        // rows use it, so changing it would split the account's history.
        { accountName: 'Wayaki transfer clearing', direction: 'credit', amountUsd, memo: transfer.rows[0].id },
      ],
    );
    await ledger.postWithClient(
      client,
      receiver.id,
      { title: `Received ${currency}`, rail: 'Fareenn P2P' },
      [
        { accountName: 'Wayaki transfer clearing', direction: 'debit', amountUsd, memo: transfer.rows[0].id },
        { accountName: `Customer ${currency} wallet`, direction: 'credit', amountUsd, memo },
      ],
    );
    await client.query('COMMIT');

    // Best-effort: remember this recipient so Send Money can offer it as a
    // one-tap pick next time, instead of the user retyping it. Never lets a
    // logging failure affect the transfer that already committed.
    try {
      await client.query(
        `INSERT INTO frequent_recipients (user_id, recipient_id, label, identifier, last_used_at)
         VALUES ($1,$2,$3,$4, now())
         ON CONFLICT (user_id, identifier)
           DO UPDATE SET last_used_at = now(), label = EXCLUDED.label`,
        [req.userId, receiver.id, receiver.full_name, req.body?.recipient],
      );
    } catch (_) {
      // ignore
    }

    notify.notifyUser(receiver.id, {
      title: 'Money received',
      body: `You received ${amount} ${currency} from ${sender.full_name} on Fareenn.`,
    });

    res.status(201).json({ transfer: transfer.rows[0] });
  } catch (err) {
    try { await client.query('ROLLBACK'); } catch (_) {/* ignore */}
    next(err);
  } finally {
    client.release();
  }
});

router.get('/frequent-recipients', async (req, res, next) => {
  try {
    const rows = await pool.query(
      `SELECT id, label, identifier, last_used_at
         FROM frequent_recipients
        WHERE user_id = $1
        ORDER BY last_used_at DESC
        LIMIT 12`,
      [req.userId],
    );
    res.json(rows.rows);
  } catch (err) {
    next(err);
  }
});

router.delete('/frequent-recipients/:id', async (req, res, next) => {
  try {
    await pool.query('DELETE FROM frequent_recipients WHERE id = $1 AND user_id = $2', [
      req.params.id,
      req.userId,
    ]);
    res.json({ ok: true });
  } catch (err) {
    next(err);
  }
});

module.exports = router;
