// Digital banking, part 2: setup progress, the payment calendar, sub-accounts
// (named pockets of the USD wallet), card orders for sub-accounts, and
// prepaid monthly bills.
//
// Money in a sub-account is still the customer's: moving it in and out is a
// transfer between "Customer USD wallet" and "Customer sub-accounts" in the
// ledger. A prepaid bill is paid up front (from the wallet or a sub-account)
// into "Prepaid bills held"; staff pay the biller each month and upload the
// proof, and cancelling refunds the months not yet paid.
//
// Card orders are requests: staff issue the card (or decline) from the
// admin console. No card is created automatically.

const ledger = require('./ledger');
const bank = require('./digitalBanking');

const { BankError, METHOD_NAMES } = bank;
const { round2, text, money, isoDate, today, addDays, addMonths, cleanMethod, publicPlanItem } = bank._util;

const MAX_SUBACCOUNTS = 10;
const MAX_BILLS = 30;
const SUB_COLORS = 6;
const BILL_METHODS = ['MPESA', 'EVC', 'CARD', 'CRYPTO', 'CASH'];

// ── Setup progress ────────────────────────────────────────────────────────

async function setup(db, userId) {
  const q = await db.query(
    `SELECT
       EXISTS (SELECT 1 FROM dbank_enrollments WHERE user_id = $1) AS access,
       EXISTS (SELECT 1 FROM dbank_plan_items WHERE user_id = $1) AS plan,
       EXISTS (SELECT 1 FROM dbank_budgets WHERE user_id = $1) AS budget,
       EXISTS (SELECT 1 FROM dbank_subaccounts WHERE user_id = $1) AS account,
       EXISTS (SELECT 1 FROM dbank_goals WHERE user_id = $1) AS goal`,
    [userId],
  );
  const r = q.rows[0];
  const steps = [
    { id: 'access', title: 'Allow access', subtitle: 'Turn on digital banking', done: r.access },
    { id: 'plan', title: 'Plan your first payment', subtitle: 'School fees, rent, a bill…', done: r.plan },
    { id: 'budget', title: 'Set a monthly budget', subtitle: 'A limit for one category', done: r.budget },
    { id: 'account', title: 'Open a sub-account', subtitle: 'A pocket for one purpose', done: r.account },
    { id: 'goal', title: 'Add a savings goal', subtitle: 'See when you get there', done: r.goal },
  ];
  const done = steps.filter((s) => s.done).length;
  return { steps, done, total: steps.length, complete: done === steps.length, next: steps.find((s) => !s.done)?.id || null };
}

// ── Calendar: every dated money event in one list ─────────────────────────

/** Events with from <= date <= to (ISO strings), sorted by date. */
async function events(db, userId, from, to) {
  const f = new Date(`${from}T00:00:00Z`);
  const t = new Date(`${to}T00:00:00Z`);
  const out = [];
  const todayIso = isoDate(today());

  const plan = (await db.query(
    `SELECT * FROM dbank_plan_items WHERE user_id = $1 AND planned_date <= $2 AND (repeat_monthly OR planned_date >= $3)`,
    [userId, to, from],
  )).rows;
  for (const r of plan) {
    const start = new Date(r.planned_date);
    const item = publicPlanItem(r);
    const push = (d) => out.push({
      date: isoDate(d), kind: 'PLAN', title: r.title, amount: Number(r.amount_usd),
      status: r.done && !r.repeat_monthly ? 'DONE' : 'PLANNED', category: r.category,
      method: r.method, methodName: METHOD_NAMES[r.method], company: r.company, ref: { type: 'plan', id: r.id }, item,
    });
    if (!r.repeat_monthly) { push(start); continue; }
    for (let k = 0; k < 400; k++) {
      const d = addMonths(start, k);
      if (d > t) break;
      if (d >= f) push(d);
    }
  }

  const inst = (await db.query(
    `SELECT i.*, l.id AS lid FROM dbank_loan_installments i JOIN dbank_loans l ON l.id = i.loan_id
      WHERE l.user_id = $1 AND l.status IN ('ACTIVE','REPAID') AND i.due_date BETWEEN $2 AND $3`,
    [userId, from, to],
  )).rows;
  for (const i of inst) {
    const left = round2(Number(i.amount_usd) - Number(i.paid_usd));
    const d = isoDate(new Date(i.due_date));
    out.push({
      date: d, kind: 'REPAYMENT', title: `Loan repayment ${i.seq}`, amount: Number(i.amount_usd), left,
      status: left <= 0 ? 'PAID' : d < todayIso ? 'LATE' : 'DUE', ref: { type: 'loan', id: i.lid },
    });
  }

  const items = (await db.query(
    `SELECT i.*, l.id AS lid FROM dbank_loan_items i JOIN dbank_loans l ON l.id = i.loan_id
      WHERE l.user_id = $1 AND l.status IN ('PENDING','ACTIVE','REPAID') AND i.due_date BETWEEN $2 AND $3`,
    [userId, from, to],
  )).rows;
  for (const i of items) {
    out.push({
      date: isoDate(new Date(i.due_date)), kind: 'PAYOUT', title: i.title, amount: Number(i.amount_usd),
      status: i.status === 'PAID' ? 'PAID' : 'PLANNED', method: i.method, methodName: METHOD_NAMES[i.method],
      company: i.company, ref: { type: 'loan', id: i.lid },
    });
  }

  const bills = (await db.query(
    `SELECT p.*, b.title, b.category, b.company, b.method, b.id AS bid FROM dbank_bill_payments p JOIN dbank_bills b ON b.id = p.bill_id
      WHERE b.user_id = $1 AND p.status <> 'REFUNDED' AND p.due_date BETWEEN $2 AND $3`,
    [userId, from, to],
  )).rows;
  for (const p of bills) {
    out.push({
      date: isoDate(new Date(p.due_date)), kind: 'BILL', title: p.title, amount: Number(p.amount_usd),
      status: p.status === 'PAID' ? 'PAID' : 'PREPAID', category: p.category, method: p.method,
      methodName: METHOD_NAMES[p.method], company: p.company, ref: { type: 'bill', id: p.bid },
    });
  }

  const order = { REPAYMENT: 0, BILL: 1, PAYOUT: 2, PLAN: 3 };
  return out.sort((a, b) => (a.date < b.date ? -1 : a.date > b.date ? 1 : order[a.kind] - order[b.kind]));
}

async function calendar(db, userId, monthIn) {
  const m = /^\d{4}-\d{2}$/.test(String(monthIn || '')) ? monthIn : isoDate(today()).slice(0, 7);
  const start = new Date(`${m}-01T00:00:00Z`);
  const end = addDays(addMonths(start, 1), -1);
  const list = await events(db, userId, isoDate(start), isoDate(end));
  const totals = { PLAN: 0, REPAYMENT: 0, PAYOUT: 0, BILL: 0 };
  for (const e of list) totals[e.kind] = round2(totals[e.kind] + e.amount);
  return { month: m, events: list, totals };
}

/** What the customer has to do or will see happen in the next [days] days. */
async function due(db, userId, days = 45) {
  const from = isoDate(addDays(today(), -31));
  const to = isoDate(addDays(today(), days));
  const todayIso = isoDate(today());
  return (await events(db, userId, from, to)).filter(
    (e) => (e.date >= todayIso && e.status !== 'DONE' && e.status !== 'PAID') || e.status === 'LATE',
  );
}

// ── Sub-accounts ──────────────────────────────────────────────────────────

function publicSub(r) {
  return {
    id: r.id,
    name: r.name,
    purpose: r.purpose,
    color: r.color,
    balance: Number(r.balance_usd),
    createdAt: r.created_at,
    card: r.card_status ? { status: r.card_status, type: r.card_type, last4: r.card_last4 } : null,
  };
}

const SUB_SELECT = `SELECT s.*, c.status AS card_status, c.card_type, c.last4 AS card_last4
  FROM dbank_subaccounts s
  LEFT JOIN LATERAL (SELECT status, card_type, last4 FROM dbank_card_orders o
                      WHERE o.subaccount_id = s.id AND o.status IN ('REQUESTED','ISSUED')
                      ORDER BY created_at DESC LIMIT 1) c ON TRUE`;

async function listSubs(db, userId) {
  const r = await db.query(`${SUB_SELECT} WHERE s.user_id = $1 AND s.closed_at IS NULL ORDER BY s.created_at`, [userId]);
  const subs = r.rows.map(publicSub);
  return { accounts: subs, total: round2(subs.reduce((s, a) => s + a.balance, 0)) };
}

async function getSub(db, userId, id, { lock = false } = {}) {
  const r = await db.query(
    `SELECT * FROM dbank_subaccounts WHERE id = $1 AND user_id = $2 AND closed_at IS NULL${lock ? ' FOR UPDATE' : ''}`,
    [id, userId],
  );
  if (!r.rows[0]) throw new BankError(404, 'Sub-account not found');
  return r.rows[0];
}

async function subDetail(db, userId, id) {
  await getSub(db, userId, id);
  const row = (await db.query(`${SUB_SELECT} WHERE s.id = $1`, [id])).rows[0];
  const tx = (await db.query(
    'SELECT * FROM dbank_subaccount_tx WHERE subaccount_id = $1 ORDER BY created_at DESC LIMIT 50',
    [id],
  )).rows.map((t) => ({ id: t.id, kind: t.kind, amount: Number(t.amount_usd), note: t.note, at: t.created_at }));
  const cards = (await db.query(
    'SELECT * FROM dbank_card_orders WHERE subaccount_id = $1 ORDER BY created_at DESC',
    [id],
  )).rows.map(publicCard);
  const bills = (await db.query(
    `SELECT * FROM dbank_bills WHERE fund_subaccount_id = $1 AND status = 'ACTIVE' ORDER BY created_at DESC`,
    [id],
  )).rows.map((b) => ({ id: b.id, title: b.title, monthly: Number(b.monthly_usd), months: b.months }));
  return { ...publicSub(row), transactions: tx, cards, bills };
}

async function openSub(db, userId, body) {
  const name = text(body.name, 40);
  if (!name) throw new BankError(400, 'Give the sub-account a name');
  const n = (await db.query(
    'SELECT COUNT(*)::int AS n FROM dbank_subaccounts WHERE user_id = $1 AND closed_at IS NULL',
    [userId],
  )).rows[0].n;
  if (n >= MAX_SUBACCOUNTS) throw new BankError(400, `You can have up to ${MAX_SUBACCOUNTS} sub-accounts`);
  const color = Number.isInteger(body.color) ? Math.abs(body.color) % SUB_COLORS : n % SUB_COLORS;
  const r = await db.query(
    'INSERT INTO dbank_subaccounts (user_id, name, purpose, color) VALUES ($1,$2,$3,$4) RETURNING *',
    [userId, name, text(body.purpose, 40), color],
  );
  return publicSub(r.rows[0]);
}

async function renameSub(db, userId, id, body) {
  const s = await getSub(db, userId, id);
  const name = body.name !== undefined ? text(body.name, 40) : s.name;
  if (!name) throw new BankError(400, 'Give the sub-account a name');
  const color = Number.isInteger(body.color) ? Math.abs(body.color) % SUB_COLORS : s.color;
  const purpose = body.purpose !== undefined ? text(body.purpose, 40) : s.purpose;
  await db.query('UPDATE dbank_subaccounts SET name = $1, color = $2, purpose = $3 WHERE id = $4', [name, color, purpose, id]);
  return subDetail(db, userId, id);
}

/** direction IN: wallet → sub-account; OUT: sub-account → wallet. */
async function moveMoney(client, userId, id, body) {
  const dir = String(body.direction || '').toUpperCase();
  if (dir !== 'IN' && dir !== 'OUT') throw new BankError(400, 'Choose to add money or take it out');
  const amount = money(body.amount);
  if (!(amount > 0)) throw new BankError(400, 'Enter an amount');
  const s = await getSub(client, userId, id, { lock: true });
  const u = (await client.query('SELECT usd_balance FROM users WHERE id = $1 FOR UPDATE', [userId])).rows[0];
  if (dir === 'IN' && Number(u.usd_balance) < amount) {
    throw new BankError(400, `Not enough in your USD wallet: you have $${Number(u.usd_balance).toFixed(2)}`);
  }
  if (dir === 'OUT' && Number(s.balance_usd) < amount) {
    throw new BankError(400, `${s.name} has $${Number(s.balance_usd).toFixed(2)}`);
  }
  const sign = dir === 'IN' ? 1 : -1;
  await client.query('UPDATE users SET usd_balance = usd_balance - $1 WHERE id = $2', [sign * amount, userId]);
  await client.query('UPDATE dbank_subaccounts SET balance_usd = balance_usd + $1 WHERE id = $2', [sign * amount, id]);
  await client.query(
    'INSERT INTO dbank_subaccount_tx (subaccount_id, kind, amount_usd, note) VALUES ($1,$2,$3,$4)',
    [id, dir, amount, dir === 'IN' ? 'From USD wallet' : 'To USD wallet'],
  );
  await ledger.postWithClient(
    client,
    userId,
    { title: dir === 'IN' ? `To ${s.name}` : `From ${s.name}`, rail: 'Sub-account' },
    [
      { accountName: dir === 'IN' ? 'Customer USD wallet' : 'Customer sub-accounts', direction: 'debit', amountUsd: amount, memo: s.name },
      { accountName: dir === 'IN' ? 'Customer sub-accounts' : 'Customer USD wallet', direction: 'credit', amountUsd: amount, memo: s.name },
    ],
  );
  return { balance: round2(Number(s.balance_usd) + sign * amount) };
}

/** Closing moves what is left back to the USD wallet and cancels card requests. */
async function closeSub(client, userId, id) {
  const s = await getSub(client, userId, id, { lock: true });
  const open = (await client.query(
    `SELECT 1 FROM dbank_bills WHERE fund_subaccount_id = $1 AND status = 'ACTIVE'`,
    [id],
  )).rows.length;
  if (open) throw new BankError(409, 'A prepaid bill is paid from this sub-account. Cancel it first.');
  const bal = Number(s.balance_usd);
  if (bal > 0) await moveMoney(client, userId, id, { direction: 'OUT', amount: bal });
  await client.query(`UPDATE dbank_card_orders SET status = 'CANCELLED' WHERE subaccount_id = $1 AND status = 'REQUESTED'`, [id]);
  await client.query('UPDATE dbank_subaccounts SET closed_at = now() WHERE id = $1', [id]);
  return { returned: bal };
}

// ── Card orders ───────────────────────────────────────────────────────────

function publicCard(c) {
  return {
    id: c.id,
    subaccountId: c.subaccount_id,
    type: c.card_type,
    nameOnCard: c.name_on_card,
    phone: c.phone,
    address: c.address,
    city: c.city,
    status: c.status,
    last4: c.last4,
    note: c.admin_note,
    createdAt: c.created_at,
    reviewedAt: c.reviewed_at,
  };
}

async function orderCard(db, userId, subId, body) {
  await getSub(db, userId, subId);
  const type = String(body.type || '').toUpperCase();
  if (type !== 'VIRTUAL' && type !== 'PHYSICAL') throw new BankError(400, 'Choose a virtual or a physical card');
  const name = text(body.nameOnCard, 26);
  if (!name) throw new BankError(400, 'Add the name to print on the card');
  const phone = text(body.phone, 20);
  const address = text(body.address, 160);
  const city = text(body.city, 60);
  if (type === 'PHYSICAL' && (!phone || !address || !city)) {
    throw new BankError(400, 'Add a phone number, address and city for delivery');
  }
  const openOrder = (await db.query(
    `SELECT 1 FROM dbank_card_orders WHERE subaccount_id = $1 AND card_type = $2 AND status IN ('REQUESTED','ISSUED')`,
    [subId, type],
  )).rows.length;
  if (openOrder) throw new BankError(409, `This sub-account already has a ${type.toLowerCase()} card or request`);
  const r = await db.query(
    `INSERT INTO dbank_card_orders (user_id, subaccount_id, card_type, name_on_card, phone, address, city)
     VALUES ($1,$2,$3,$4,$5,$6,$7) RETURNING *`,
    [userId, subId, type, name, phone, type === 'PHYSICAL' ? address : null, type === 'PHYSICAL' ? city : null],
  );
  return publicCard(r.rows[0]);
}

async function cancelCard(db, userId, orderId) {
  const r = await db.query(
    `UPDATE dbank_card_orders SET status = 'CANCELLED' WHERE id = $1 AND user_id = $2 AND status = 'REQUESTED' RETURNING *`,
    [orderId, userId],
  );
  if (!r.rows[0]) throw new BankError(409, 'Only a card request not yet handled can be cancelled');
  return publicCard(r.rows[0]);
}

async function listCards(db, userId) {
  const r = await db.query(
    `SELECT o.*, s.name AS sub_name, s.color AS sub_color FROM dbank_card_orders o JOIN dbank_subaccounts s ON s.id = o.subaccount_id
      WHERE o.user_id = $1 ORDER BY o.created_at DESC`,
    [userId],
  );
  return r.rows.map((c) => ({ ...publicCard(c), subaccount: { name: c.sub_name, color: c.sub_color } }));
}

// ── Prepaid monthly bills ─────────────────────────────────────────────────

function publicBill(b, payments) {
  const paid = payments ? payments.filter((p) => p.status === 'PAID').length : undefined;
  return {
    id: b.id,
    title: b.title,
    category: b.category,
    company: b.company,
    accountRef: b.account_ref,
    method: b.method,
    methodName: METHOD_NAMES[b.method],
    payee: b.payee,
    monthly: Number(b.monthly_usd),
    months: b.months,
    dayOfMonth: b.day_of_month,
    firstDueDate: isoDate(new Date(b.first_due_date)),
    total: Number(b.total_usd),
    status: b.status,
    fundedFrom: b.fund_subaccount_id ? { subaccountId: b.fund_subaccount_id, name: b.sub_name || null } : 'WALLET',
    createdAt: b.created_at,
    ...(payments
      ? {
          payments,
          paidMonths: paid,
          nextPayment: payments.find((p) => p.status === 'PENDING') || null,
        }
      : {}),
  };
}

function publicBillPayment(p) {
  return {
    id: p.id,
    seq: p.seq,
    dueDate: isoDate(new Date(p.due_date)),
    amount: Number(p.amount_usd),
    status: p.status,
    hasProof: Boolean(p.proof_image),
    proofReference: p.proof_reference,
    paidAt: p.paid_at,
  };
}

function billInput(body) {
  const title = text(body.title, 60);
  if (!title) throw new BankError(400, 'What bill is it? Add a name');
  const method = cleanMethod(body.method);
  if (!BILL_METHODS.includes(method)) throw new BankError(400, 'Choose how the biller is paid: M-Pesa, EVC Plus, card, crypto or cash');
  const payee = text(body.payee, 120);
  if (['MPESA', 'EVC', 'CRYPTO'].includes(method) && !payee) {
    throw new BankError(400, method === 'CRYPTO' ? 'Add the wallet address to pay' : 'Add the phone or till number to pay');
  }
  if (payee && /\d[\d\s-]{11,}\d/.test(payee) && method === 'CARD') {
    throw new BankError(400, 'Never type a full card number. Add the name on the card and last 4 digits only.');
  }
  const monthly = money(body.monthly);
  if (!(monthly > 0) || monthly > 10000) throw new BankError(400, 'Enter the monthly amount');
  const months = Number(body.months);
  if (!Number.isInteger(months) || months < 1 || months > 12) throw new BankError(400, 'Prepay 1 to 12 months');
  const day = Number(body.dayOfMonth);
  if (!Number.isInteger(day) || day < 1 || day > 28) throw new BankError(400, 'Choose a day from 1 to 28');
  // First payment: that day this month if it's at least 2 days away, else next month.
  const t = today();
  let first = new Date(Date.UTC(t.getUTCFullYear(), t.getUTCMonth(), day));
  if (first < addDays(t, 2)) first = addMonths(first, 1);
  if (body.startMonth && /^\d{4}-\d{2}$/.test(body.startMonth)) {
    const s = new Date(`${body.startMonth}-${String(day).padStart(2, '0')}T00:00:00Z`);
    if (s > addDays(t, 366)) throw new BankError(400, 'Start within the next year');
    if (s > first) first = s;
  }
  return {
    title,
    category: text(body.category, 40) || 'Other',
    company: text(body.company, 80),
    accountRef: text(body.accountRef, 60),
    method,
    payee,
    monthly,
    months,
    day,
    first,
  };
}

async function listBills(db, userId) {
  const r = await db.query(
    `SELECT b.*, s.name AS sub_name FROM dbank_bills b LEFT JOIN dbank_subaccounts s ON s.id = b.fund_subaccount_id
      WHERE b.user_id = $1 ORDER BY (b.status = 'ACTIVE') DESC, b.created_at DESC`,
    [userId],
  );
  const out = [];
  for (const b of r.rows) {
    const p = (await db.query('SELECT * FROM dbank_bill_payments WHERE bill_id = $1 ORDER BY seq', [b.id])).rows.map(publicBillPayment);
    out.push(publicBill(b, p));
  }
  return out;
}

async function billDetail(db, billId, { userId = null } = {}) {
  const b = (await db.query(
    `SELECT b.*, s.name AS sub_name, u.full_name, u.wallet_number FROM dbank_bills b
       JOIN users u ON u.id = b.user_id
       LEFT JOIN dbank_subaccounts s ON s.id = b.fund_subaccount_id WHERE b.id = $1`,
    [billId],
  )).rows[0];
  if (!b || (userId && b.user_id !== userId)) throw new BankError(404, 'Bill not found');
  const p = (await db.query('SELECT * FROM dbank_bill_payments WHERE bill_id = $1 ORDER BY seq', [billId])).rows.map(publicBillPayment);
  const out = publicBill(b, p);
  if (!userId) out.customer = { name: b.full_name, walletId: b.wallet_number };
  return out;
}

async function prepayBill(client, userId, body) {
  const x = billInput(body);
  const n = (await client.query(`SELECT COUNT(*)::int AS n FROM dbank_bills WHERE user_id = $1 AND status = 'ACTIVE'`, [userId])).rows[0].n;
  if (n >= MAX_BILLS) throw new BankError(400, `You can have up to ${MAX_BILLS} prepaid bills`);
  const total = round2(x.monthly * x.months);
  const fundFrom = body.fundFrom && body.fundFrom !== 'WALLET' ? String(body.fundFrom) : null;
  let sub = null;
  if (fundFrom) {
    sub = await getSub(client, userId, fundFrom, { lock: true });
    if (Number(sub.balance_usd) < total) throw new BankError(400, `${sub.name} has $${Number(sub.balance_usd).toFixed(2)}; this needs $${total.toFixed(2)}`);
    await client.query('UPDATE dbank_subaccounts SET balance_usd = balance_usd - $1 WHERE id = $2', [total, sub.id]);
  } else {
    const u = (await client.query('SELECT usd_balance FROM users WHERE id = $1 FOR UPDATE', [userId])).rows[0];
    if (Number(u.usd_balance) < total) {
      throw new BankError(400, `Not enough in your USD wallet: you have $${Number(u.usd_balance).toFixed(2)}, this needs $${total.toFixed(2)}`);
    }
    await client.query('UPDATE users SET usd_balance = usd_balance - $1 WHERE id = $2', [total, userId]);
  }
  const b = (await client.query(
    `INSERT INTO dbank_bills (user_id, title, category, company, account_ref, method, payee, monthly_usd, months, day_of_month,
                              first_due_date, total_usd, fund_subaccount_id)
     VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13) RETURNING *`,
    [userId, x.title, x.category, x.company, x.accountRef, x.method, x.payee, x.monthly, x.months, x.day, isoDate(x.first), total, sub?.id || null],
  )).rows[0];
  for (let i = 0; i < x.months; i++) {
    await client.query(
      'INSERT INTO dbank_bill_payments (bill_id, seq, due_date, amount_usd) VALUES ($1,$2,$3,$4)',
      [b.id, i + 1, isoDate(addMonths(x.first, i)), x.monthly],
    );
  }
  if (sub) {
    await client.query(
      'INSERT INTO dbank_subaccount_tx (subaccount_id, kind, amount_usd, note) VALUES ($1,$2,$3,$4)',
      [sub.id, 'BILL', total, `Prepaid ${x.months} × ${x.title}`],
    );
  }
  await ledger.postWithClient(client, userId, { title: `Prepaid: ${x.title}`, rail: 'Bills' }, [
    { accountName: sub ? 'Customer sub-accounts' : 'Customer USD wallet', direction: 'debit', amountUsd: total, memo: `${x.months} months` },
    { accountName: 'Prepaid bills held', direction: 'credit', amountUsd: total, memo: x.title },
  ]);
  return billDetail(client, b.id, { userId });
}

/** Refunds every month not yet paid, to where the money came from. */
async function cancelBill(client, userId, billId) {
  const b = (await client.query('SELECT * FROM dbank_bills WHERE id = $1 AND user_id = $2 FOR UPDATE', [billId, userId])).rows[0];
  if (!b) throw new BankError(404, 'Bill not found');
  if (b.status !== 'ACTIVE') throw new BankError(409, 'This bill is not active');
  const pending = (await client.query(
    `UPDATE dbank_bill_payments SET status = 'REFUNDED' WHERE bill_id = $1 AND status = 'PENDING' RETURNING amount_usd`,
    [billId],
  )).rows;
  const refund = round2(pending.reduce((s, p) => s + Number(p.amount_usd), 0));
  let toSub = null;
  if (b.fund_subaccount_id) {
    toSub = (await client.query(
      'SELECT * FROM dbank_subaccounts WHERE id = $1 AND closed_at IS NULL FOR UPDATE',
      [b.fund_subaccount_id],
    )).rows[0] || null;
  }
  if (refund > 0) {
    if (toSub) {
      await client.query('UPDATE dbank_subaccounts SET balance_usd = balance_usd + $1 WHERE id = $2', [refund, toSub.id]);
      await client.query(
        'INSERT INTO dbank_subaccount_tx (subaccount_id, kind, amount_usd, note) VALUES ($1,$2,$3,$4)',
        [toSub.id, 'REFUND', refund, `Refund: ${b.title}`],
      );
    } else {
      await client.query('UPDATE users SET usd_balance = usd_balance + $1 WHERE id = $2', [refund, userId]);
    }
    await ledger.postWithClient(client, userId, { title: `Refund: ${b.title}`, rail: 'Bills' }, [
      { accountName: 'Prepaid bills held', direction: 'debit', amountUsd: refund, memo: `${pending.length} months not paid` },
      { accountName: toSub ? 'Customer sub-accounts' : 'Customer USD wallet', direction: 'credit', amountUsd: refund, memo: b.title },
    ]);
  }
  await client.query(`UPDATE dbank_bills SET status = 'CANCELLED' WHERE id = $1`, [billId]);
  return { refunded: refund, to: toSub ? toSub.name : 'USD wallet' };
}

async function billProof(db, billId, paymentId, { userId = null } = {}) {
  const r = (await db.query(
    `SELECT p.proof_image, p.proof_reference, b.user_id FROM dbank_bill_payments p JOIN dbank_bills b ON b.id = p.bill_id
      WHERE p.id = $1 AND p.bill_id = $2`,
    [paymentId, billId],
  )).rows[0];
  if (!r || (userId && r.user_id !== userId)) throw new BankError(404, 'Payment not found');
  if (!r.proof_image) throw new BankError(404, 'No proof uploaded yet');
  return { image: r.proof_image, reference: r.proof_reference };
}

// ── Admin: bills and card orders ──────────────────────────────────────────

async function adminBills(db, status) {
  // "DUE": active bills with a month not yet paid that falls due within a week (or is overdue).
  const st = String(status || 'DUE').toUpperCase();
  const r = await db.query(
    `SELECT b.*, u.full_name, u.wallet_number,
            (SELECT MIN(due_date) FROM dbank_bill_payments p WHERE p.bill_id = b.id AND p.status = 'PENDING') AS next_due,
            (SELECT COUNT(*)::int FROM dbank_bill_payments p WHERE p.bill_id = b.id AND p.status = 'PAID') AS paid_months
       FROM dbank_bills b JOIN users u ON u.id = b.user_id
      ${st === 'ALL' ? '' : st === 'DUE' ? `WHERE b.status = 'ACTIVE'` : 'WHERE b.status = $1'}
      ORDER BY b.created_at DESC LIMIT 300`,
    st === 'ALL' || st === 'DUE' ? [] : [st],
  );
  let rows = r.rows;
  if (st === 'DUE') {
    const limit = isoDate(addDays(today(), 7));
    rows = rows.filter((b) => b.next_due && isoDate(new Date(b.next_due)) <= limit);
  }
  return rows
    .map((b) => ({
      ...publicBill(b),
      customer: { name: b.full_name, walletId: b.wallet_number },
      nextDue: b.next_due ? isoDate(new Date(b.next_due)) : null,
      paidMonths: b.paid_months,
    }))
    .sort((a, b) => String(a.nextDue || '9999').localeCompare(String(b.nextDue || '9999')));
}

async function payBillMonth(client, adminId, billId, paymentId, { proofImage, reference }) {
  const b = (await client.query('SELECT * FROM dbank_bills WHERE id = $1 FOR UPDATE', [billId])).rows[0];
  if (!b) throw new BankError(404, 'Bill not found');
  if (b.status !== 'ACTIVE') throw new BankError(409, 'This bill is not active');
  const p = (await client.query('SELECT * FROM dbank_bill_payments WHERE id = $1 AND bill_id = $2 FOR UPDATE', [paymentId, billId])).rows[0];
  if (!p) throw new BankError(404, 'Payment not found');
  if (p.status !== 'PENDING') throw new BankError(409, 'Already handled');
  const proof = String(proofImage || '').trim();
  if (!proof) throw new BankError(400, 'Upload the payment proof');
  if (!/^data:image\/(png|jpe?g|webp|heic);base64,/.test(proof) && !/^[A-Za-z0-9+/=\s]+$/.test(proof)) {
    throw new BankError(400, 'Proof must be an image');
  }
  await client.query(
    `UPDATE dbank_bill_payments SET status = 'PAID', proof_image = $1, proof_reference = $2, paid_at = now(), paid_by = $3 WHERE id = $4`,
    [proof, text(reference, 120), adminId, paymentId],
  );
  await ledger.postWithClient(client, b.user_id, { title: `Bill paid: ${b.title}`, rail: 'Bills' }, [
    { accountName: 'Prepaid bills held', direction: 'debit', amountUsd: Number(p.amount_usd), memo: `${b.title} month ${p.seq}` },
    { accountName: 'Bill payouts sent by Fareenn', direction: 'credit', amountUsd: Number(p.amount_usd), memo: b.company || b.payee || '' },
  ]);
  const left = (await client.query(`SELECT 1 FROM dbank_bill_payments WHERE bill_id = $1 AND status = 'PENDING'`, [billId])).rows.length;
  if (!left) await client.query(`UPDATE dbank_bills SET status = 'DONE' WHERE id = $1`, [billId]);
  return { userId: b.user_id, title: b.title, amount: Number(p.amount_usd), company: b.company, seq: p.seq, months: b.months };
}

async function adminCards(db, status) {
  const st = String(status || 'REQUESTED').toUpperCase();
  const r = await db.query(
    `SELECT o.*, s.name AS sub_name, s.color AS sub_color, s.balance_usd, u.full_name, u.wallet_number
       FROM dbank_card_orders o JOIN dbank_subaccounts s ON s.id = o.subaccount_id JOIN users u ON u.id = o.user_id
      ${st === 'ALL' ? '' : 'WHERE o.status = $1'} ORDER BY o.created_at DESC LIMIT 300`,
    st === 'ALL' ? [] : [st],
  );
  return r.rows.map((c) => ({
    ...publicCard(c),
    subaccount: { name: c.sub_name, color: c.sub_color, balance: Number(c.balance_usd) },
    customer: { name: c.full_name, walletId: c.wallet_number },
  }));
}

async function adminDecideCard(db, adminId, orderId, { issue, last4, note }) {
  if (issue) {
    const l4 = String(last4 || '').trim();
    if (l4 && !/^\d{4}$/.test(l4)) throw new BankError(400, 'Last 4 digits only');
  } else if (!text(note, 300)) {
    throw new BankError(400, 'Give a reason');
  }
  const r = (await db.query(
    `UPDATE dbank_card_orders SET status = $1, last4 = $2, admin_note = $3, reviewed_by = $4, reviewed_at = now()
      WHERE id = $5 AND status = 'REQUESTED' RETURNING *`,
    [issue ? 'ISSUED' : 'REJECTED', issue ? String(last4 || '').trim() || null : null, text(note, 300), adminId, orderId],
  )).rows[0];
  if (!r) throw new BankError(409, 'Only a new card request can be handled');
  return { userId: r.user_id, card: publicCard(r) };
}

// ── Dashboard extras ──────────────────────────────────────────────────────

/** Planned spend this month by category (monthly repeats included). */
function byCategory(monthEvents) {
  const m = new Map();
  for (const e of monthEvents) {
    if (e.kind !== 'PLAN' && e.kind !== 'BILL') continue;
    const c = e.category || 'Other';
    m.set(c, round2((m.get(c) || 0) + e.amount));
  }
  return [...m.entries()].map(([category, amount]) => ({ category, amount })).sort((a, b) => b.amount - a.amount);
}

async function overview(db, userId) {
  const month = isoDate(today()).slice(0, 7);
  const [st, subs, cal, dueList, bills] = await Promise.all([
    setup(db, userId),
    listSubs(db, userId),
    calendar(db, userId, month),
    due(db, userId, 45),
    db.query(`SELECT COUNT(*)::int AS n FROM dbank_bills WHERE user_id = $1 AND status = 'ACTIVE'`, [userId]),
  ]);
  const held = (await db.query(
    `SELECT COALESCE(SUM(p.amount_usd),0) AS s FROM dbank_bill_payments p JOIN dbank_bills b ON b.id = p.bill_id
      WHERE b.user_id = $1 AND p.status = 'PENDING'`,
    [userId],
  )).rows[0].s;
  return {
    setup: st,
    subaccounts: subs,
    due: dueList.slice(0, 8),
    dueTotal30: round2(dueList.filter((e) => e.date <= isoDate(addDays(today(), 30)) && (e.kind === 'PLAN' || e.kind === 'REPAYMENT')).reduce((s, e) => s + (e.left ?? e.amount), 0)),
    spendingByCategory: byCategory(cal.events),
    monthTotals: cal.totals,
    bills: { active: bills.rows[0].n, prepaidHeld: round2(Number(held)) },
  };
}

module.exports = {
  setup,
  events,
  calendar,
  due,
  overview,
  listSubs,
  subDetail,
  openSub,
  renameSub,
  moveMoney,
  closeSub,
  orderCard,
  cancelCard,
  listCards,
  listBills,
  billDetail,
  prepayBill,
  cancelBill,
  billProof,
  adminBills,
  payBillMonth,
  adminCards,
  adminDecideCard,
  BILL_METHODS,
};
