const ledger = require('./ledger');
const compliance = require('./compliance');
const accounts = require('./accounts');
const notify = require('./notify');
const stablecoins = require('./stablecoins');

function balanceColumn(currency) {
  return currency === 'KES' ? 'kes_balance' : 'usd_balance';
}

/**
 * "001" / "#001" is a Merchant ID; 6 digits is a till number. Returns the
 * column to match and the normalised value, or null if it's neither.
 */
function merchantKey(input) {
  const v = String(input || '').trim().replace(/^#/, '');
  if (/^\d{3}$/.test(v)) return { column: 'merchant_number', value: v };
  if (/^\d{4,10}$/.test(v)) return { column: 'till_number', value: v };
  return null;
}

/** Active merchant for a Merchant ID (001) or till number, or null. */
async function findActiveMerchantByTill(db, tillNumber) {
  const key = merchantKey(tillNumber);
  if (!key) return null;
  const row = (
    await db.query(
      `SELECT id, owner_id, name, till_number, merchant_number FROM merchants
        WHERE ${key.column} = $1 AND status = 'ACTIVE'`,
      [key.value],
    )
  ).rows[0];
  return row || null;
}

/**
 * Pays a merchant till from the payer's wallet. Runs inside the caller's
 * open transaction (`client` after BEGIN); the caller commits or rolls back.
 * Returns { payment, merchant } on success, or { status, error } when the
 * payment must not go through (the caller then rolls back and replies).
 * Shared by POST /merchants/pay/:till and POST /transfers (a till number
 * typed into Send / Pay).
 */
async function payMerchantTill(client, { payerId, tillNumber, currency, amount }) {
  const merchant = await findActiveMerchantByTill(client, tillNumber);
  if (!merchant) return { status: 404, error: 'Merchant not found' };
  if (merchant.owner_id === payerId) return { status: 400, error: 'Cannot pay your own till' };

  const amountUsd = compliance.toUsd(amount, currency);
  const limit = await compliance.checkUserLimit(
    client,
    payerId,
    amountUsd,
    `Merchant payment to ${merchant.name}`,
  );
  if (!limit.allowed) return { status: 403, error: 'Payment requires compliance review' };

  // Short in this currency? Cover the gap from USDT / USDC behind the scenes.
  await stablecoins.coverShortfall(client, payerId, currency, amount);
  const column = balanceColumn(currency);
  const payer = (
    await client.query(`SELECT ${column} AS balance FROM users WHERE id = $1 FOR UPDATE`, [payerId])
  ).rows[0];
  if (Number(payer.balance) < amount) {
    return { status: 400, error: `Not enough ${currency} balance` };
  }

  await client.query(`UPDATE users SET ${column} = ${column} - $1 WHERE id = $2`, [amount, payerId]);
  // Sales land in the Business account, not the owner's wallet.
  await accounts.creditMerchant(client, merchant.id, currency, amount);
  const payment = await client.query(
    `INSERT INTO merchant_payments (merchant_id, payer_id, currency, amount)
     VALUES ($1,$2,$3,$4)
     RETURNING *`,
    [merchant.id, payerId, currency, amount],
  );

  await ledger.postWithClient(
    client,
    payerId,
    { title: `Paid ${merchant.name}`, rail: 'Merchant QR' },
    [
      { accountName: `Customer ${currency} wallet`, direction: 'debit', amountUsd, memo: merchant.id },
      { accountName: 'Merchant settlement clearing', direction: 'credit', amountUsd, memo: payment.rows[0].id },
    ],
  );
  await ledger.postWithClient(
    client,
    merchant.owner_id,
    { title: `Merchant sale: ${merchant.name}`, rail: 'Merchant QR' },
    [
      { accountName: 'Merchant settlement clearing', direction: 'debit', amountUsd, memo: payment.rows[0].id },
      { accountName: `Customer ${currency} wallet`, direction: 'credit', amountUsd, memo: merchant.id },
    ],
  );

  return { payment: payment.rows[0], merchant };
}

/** Call after COMMIT: tells the merchant owner about the sale (in-app + push). */
function notifyMerchantSale(merchant, { amount, currency }) {
  notify.notifyUser(merchant.owner_id, {
    title: 'Payment received',
    body: `${merchant.name} received ${amount} ${currency} on Fareenn.`,
  });
}

module.exports = { merchantKey, findActiveMerchantByTill, payMerchantTill, notifyMerchantSale };
