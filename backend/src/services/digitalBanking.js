// Digital banking: an opt-in area with a yearly spending plan, budgets,
// savings / investment goals and planned loans.
//
// A loan is planned item by item ("$399 school fees to Hillside Academy by
// M-Pesa on 5 Sept"). Admin approves the loan, then pays each item on its
// date and uploads the payment proof; Fareenn-wallet items are credited
// straight to the customer's USD wallet. The customer repays in monthly
// instalments from their USD wallet, on dates they chose.
//
// Loan cost is a flat fee (10% by default). The APR that fee works out to
// is shown before applying, and terms whose APR would exceed the cap (36%,
// Apple's limit for personal-loan apps) are refused, as is any loan that
// must be repaid in full within 60 days.

const ledger = require('./ledger');

const CONSENT_VERSION = '2027-01';
const METHODS = ['FAREENN', 'MPESA', 'EVC', 'CARD', 'CRYPTO', 'CASH'];
const METHOD_NAMES = {
  FAREENN: 'Fareenn wallet',
  MPESA: 'M-Pesa',
  EVC: 'EVC Plus',
  CARD: 'Card',
  CRYPTO: 'Crypto',
  CASH: 'Cash',
};
const MAX_ITEMS = 20;

class BankError extends Error {
  constructor(status, message) {
    super(message);
    this.status = status;
  }
}

const round2 = (n) => Math.round(Number(n) * 100) / 100;
const text = (v, max = 120) => {
  const t = String(v ?? '').trim().replace(/\s+/g, ' ');
  return t ? t.slice(0, max) : null;
};
const money = (v) => {
  const n = Number(v);
  return Number.isFinite(n) ? round2(n) : NaN;
};
const isoDate = (d) => d.toISOString().slice(0, 10);
const today = () => {
  const d = new Date();
  return new Date(Date.UTC(d.getUTCFullYear(), d.getUTCMonth(), d.getUTCDate()));
};
function parseDate(v, label) {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(String(v || ''))) throw new BankError(400, `${label}: use a date like 2027-03-15`);
  const d = new Date(`${v}T00:00:00Z`);
  if (Number.isNaN(d.getTime())) throw new BankError(400, `${label}: not a real date`);
  return d;
}
const addDays = (d, n) => new Date(d.getTime() + n * 86400000);
function addMonths(d, n) {
  const x = new Date(d);
  const day = x.getUTCDate();
  x.setUTCDate(1);
  x.setUTCMonth(x.getUTCMonth() + n);
  const last = new Date(Date.UTC(x.getUTCFullYear(), x.getUTCMonth() + 1, 0)).getUTCDate();
  x.setUTCDate(Math.min(day, last));
  return x;
}

// ── Enrolment ─────────────────────────────────────────────────────────────

async function status(db, userId) {
  const e = (await db.query('SELECT * FROM dbank_enrollments WHERE user_id = $1', [userId])).rows[0];
  const s = await loanSettings(db);
  return {
    enrolled: Boolean(e),
    consentedAt: e?.consented_at || null,
    consentVersion: CONSENT_VERSION,
    loans: publicSettings(s),
    methods: METHODS.map((m) => ({ id: m, name: METHOD_NAMES[m] })),
  };
}

async function enroll(db, userId, accept) {
  if (accept !== true) throw new BankError(400, 'Please accept the digital banking terms to continue');
  await db.query(
    `INSERT INTO dbank_enrollments (user_id, consent_version) VALUES ($1,$2)
     ON CONFLICT (user_id) DO UPDATE SET consent_version = EXCLUDED.consent_version, consented_at = now()`,
    [userId, CONSENT_VERSION],
  );
  return status(db, userId);
}

async function requireEnrolled(db, userId) {
  const r = await db.query('SELECT 1 FROM dbank_enrollments WHERE user_id = $1', [userId]);
  if (!r.rows.length) throw new BankError(403, 'Turn on digital banking first');
}

// ── Spending plan ─────────────────────────────────────────────────────────

function cleanMethod(v) {
  const m = String(v || '').toUpperCase();
  if (!METHODS.includes(m)) throw new BankError(400, `Choose how it's paid: ${METHODS.map((x) => METHOD_NAMES[x]).join(', ')}`);
  return m;
}

function publicPlanItem(r) {
  return {
    id: r.id,
    title: r.title,
    category: r.category,
    amount: Number(r.amount_usd),
    date: isoDate(new Date(r.planned_date)),
    company: r.company,
    place: r.place,
    method: r.method,
    methodName: METHOD_NAMES[r.method],
    repeatMonthly: r.repeat_monthly,
    done: r.done,
  };
}

function planInput(body, partial = false) {
  const out = {};
  if (!partial || body.title !== undefined) {
    out.title = text(body.title, 80);
    if (!out.title) throw new BankError(400, 'What is it for? Add a title');
  }
  if (!partial || body.category !== undefined) out.category = text(body.category, 40) || 'Other';
  if (!partial || body.amount !== undefined) {
    out.amount = money(body.amount);
    if (!(out.amount > 0) || out.amount > 1e7) throw new BankError(400, 'Enter an amount above 0');
  }
  if (!partial || body.date !== undefined) out.date = isoDate(parseDate(body.date, 'Date'));
  if (!partial || body.method !== undefined) out.method = cleanMethod(body.method || 'FAREENN');
  if (!partial || body.company !== undefined) out.company = text(body.company, 80);
  if (!partial || body.place !== undefined) out.place = text(body.place, 80);
  if (!partial || body.repeatMonthly !== undefined) out.repeatMonthly = body.repeatMonthly === true;
  if (body.done !== undefined) out.done = body.done === true;
  return out;
}

async function listPlan(db, userId, year) {
  const y = Number(year) || today().getUTCFullYear();
  const rows = (
    await db.query(
      `SELECT * FROM dbank_plan_items
        WHERE user_id = $1 AND (EXTRACT(YEAR FROM planned_date) = $2 OR (repeat_monthly AND EXTRACT(YEAR FROM planned_date) <= $2))
        ORDER BY planned_date, created_at`,
      [userId, y],
    )
  ).rows;
  return { year: y, items: rows.map(publicPlanItem), months: monthTotals(rows, y) };
}

/** Planned spend per month of [year], monthly repeats included. */
function monthTotals(rows, year) {
  const months = Array.from({ length: 12 }, (_, i) => ({ month: i + 1, total: 0, done: 0 }));
  for (const r of rows) {
    const d = new Date(r.planned_date);
    const amt = Number(r.amount_usd);
    if (r.repeat_monthly) {
      const startMonth = d.getUTCFullYear() < year ? 0 : d.getUTCMonth();
      if (d.getUTCFullYear() > year) continue;
      for (let m = startMonth; m < 12; m++) months[m].total += amt;
    } else if (d.getUTCFullYear() === year) {
      months[d.getUTCMonth()].total += amt;
      if (r.done) months[d.getUTCMonth()].done += amt;
    }
  }
  return months.map((m) => ({ ...m, total: round2(m.total), done: round2(m.done) }));
}

async function addPlanItem(db, userId, body) {
  const c = (await db.query('SELECT COUNT(*)::int n FROM dbank_plan_items WHERE user_id = $1', [userId])).rows[0].n;
  if (c >= 300) throw new BankError(400, 'Your plan is full (300 items). Remove some old ones first.');
  const i = planInput(body);
  const r = (
    await db.query(
      `INSERT INTO dbank_plan_items (user_id, title, category, amount_usd, planned_date, company, place, method, repeat_monthly)
       VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9) RETURNING *`,
      [userId, i.title, i.category, i.amount, i.date, i.company, i.place, i.method, i.repeatMonthly],
    )
  ).rows[0];
  return publicPlanItem(r);
}

async function updatePlanItem(db, userId, id, body) {
  const i = planInput(body, true);
  const cols = { title: 'title', category: 'category', amount: 'amount_usd', date: 'planned_date', company: 'company', place: 'place', method: 'method', repeatMonthly: 'repeat_monthly', done: 'done' };
  const sets = [];
  const vals = [];
  for (const [k, col] of Object.entries(cols)) {
    if (i[k] !== undefined) {
      vals.push(i[k]);
      sets.push(`${col} = $${vals.length}`);
    }
  }
  if (!sets.length) throw new BankError(400, 'Nothing to change');
  vals.push(id, userId);
  const r = (
    await db.query(
      `UPDATE dbank_plan_items SET ${sets.join(', ')} WHERE id = $${vals.length - 1} AND user_id = $${vals.length} RETURNING *`,
      vals,
    )
  ).rows[0];
  if (!r) throw new BankError(404, 'Plan item not found');
  return publicPlanItem(r);
}

async function deletePlanItem(db, userId, id) {
  const r = await db.query('DELETE FROM dbank_plan_items WHERE id = $1 AND user_id = $2 RETURNING id', [id, userId]);
  if (!r.rows.length) throw new BankError(404, 'Plan item not found');
}

// ── Budgets ───────────────────────────────────────────────────────────────

async function budgets(db, userId, month) {
  const m = /^\d{4}-\d{2}$/.test(String(month || '')) ? month : isoDate(today()).slice(0, 7);
  const [y, mo] = m.split('-').map(Number);
  const [limits, items] = await Promise.all([
    db.query('SELECT category, monthly_limit FROM dbank_budgets WHERE user_id = $1 ORDER BY category', [userId]),
    db.query('SELECT * FROM dbank_plan_items WHERE user_id = $1', [userId]),
  ]);
  const planned = {};
  for (const r of items.rows) {
    const d = new Date(r.planned_date);
    const inMonth = r.repeat_monthly
      ? d.getUTCFullYear() * 12 + d.getUTCMonth() <= y * 12 + (mo - 1)
      : d.getUTCFullYear() === y && d.getUTCMonth() === mo - 1;
    if (inMonth) planned[r.category] = (planned[r.category] || 0) + Number(r.amount_usd);
  }
  const cats = new Set([...limits.rows.map((r) => r.category), ...Object.keys(planned)]);
  const limitOf = Object.fromEntries(limits.rows.map((r) => [r.category, Number(r.monthly_limit)]));
  const rows = [...cats].sort().map((c) => ({
    category: c,
    limit: limitOf[c] ?? null,
    planned: round2(planned[c] || 0),
    over: limitOf[c] != null && (planned[c] || 0) > limitOf[c],
  }));
  return {
    month: m,
    categories: rows,
    totalLimit: round2(rows.reduce((s, r) => s + (r.limit || 0), 0)),
    totalPlanned: round2(rows.reduce((s, r) => s + r.planned, 0)),
    // Planned spend in the categories that have a limit (what the limit covers).
    plannedInBudget: round2(rows.filter((r) => r.limit != null).reduce((s, r) => s + r.planned, 0)),
  };
}

async function setBudget(db, userId, body) {
  const category = text(body.category, 40);
  const limit = money(body.monthlyLimit);
  if (!category) throw new BankError(400, 'Choose a category');
  if (!(limit >= 0) || limit > 1e7) throw new BankError(400, 'Enter a monthly limit');
  if (limit === 0) {
    await db.query('DELETE FROM dbank_budgets WHERE user_id = $1 AND category = $2', [userId, category]);
  } else {
    await db.query(
      `INSERT INTO dbank_budgets (user_id, category, monthly_limit) VALUES ($1,$2,$3)
       ON CONFLICT (user_id, category) DO UPDATE SET monthly_limit = EXCLUDED.monthly_limit`,
      [userId, category, limit],
    );
  }
}

// ── Goals (planning only: no money is invested by Fareenn) ───────────────

function publicGoal(r) {
  const target = Number(r.target_usd);
  const saved = Number(r.saved_usd);
  const monthly = Number(r.monthly_usd);
  const rate = Number(r.expected_return_percent) / 100 / 12;
  // Months to reach the target with the monthly amount (and expected return).
  let months = null;
  if (saved >= target) months = 0;
  else if (monthly > 0) {
    let bal = saved;
    months = 0;
    while (bal < target && months < 600) {
      bal = bal * (1 + rate) + monthly;
      months++;
    }
    if (months >= 600) months = null;
  }
  return {
    id: r.id,
    name: r.name,
    kind: r.kind,
    target,
    saved,
    monthly,
    expectedReturnPercent: Number(r.expected_return_percent),
    targetDate: r.target_date ? isoDate(new Date(r.target_date)) : null,
    progress: target > 0 ? Math.min(1, saved / target) : 0,
    monthsToTarget: months,
    reachBy: months == null ? null : isoDate(addMonths(today(), months)),
  };
}

async function listGoals(db, userId) {
  const r = await db.query('SELECT * FROM dbank_goals WHERE user_id = $1 ORDER BY created_at', [userId]);
  return r.rows.map(publicGoal);
}

async function addGoal(db, userId, body) {
  const name = text(body.name, 60);
  const kind = String(body.kind || 'SAVINGS').toUpperCase();
  const target = money(body.target);
  const monthly = money(body.monthly ?? 0);
  const ret = money(body.expectedReturnPercent ?? 0);
  if (!name) throw new BankError(400, 'Give your goal a name');
  if (!['SAVINGS', 'INVESTMENT'].includes(kind)) throw new BankError(400, 'kind must be SAVINGS or INVESTMENT');
  if (!(target > 0)) throw new BankError(400, 'Enter a target amount');
  if (!(monthly >= 0)) throw new BankError(400, 'Enter a monthly amount');
  if (!(ret >= 0 && ret <= 30)) throw new BankError(400, 'Expected return must be between 0% and 30% a year');
  const targetDate = body.targetDate ? isoDate(parseDate(body.targetDate, 'Target date')) : null;
  const c = (await db.query('SELECT COUNT(*)::int n FROM dbank_goals WHERE user_id = $1', [userId])).rows[0].n;
  if (c >= 30) throw new BankError(400, 'You can have up to 30 goals');
  const r = (
    await db.query(
      `INSERT INTO dbank_goals (user_id, name, kind, target_usd, monthly_usd, expected_return_percent, target_date)
       VALUES ($1,$2,$3,$4,$5,$6,$7) RETURNING *`,
      [userId, name, kind, target, monthly, ret, targetDate],
    )
  ).rows[0];
  return publicGoal(r);
}

async function updateGoal(db, userId, id, body) {
  const g = (await db.query('SELECT * FROM dbank_goals WHERE id = $1 AND user_id = $2', [id, userId])).rows[0];
  if (!g) throw new BankError(404, 'Goal not found');
  let saved = Number(g.saved_usd);
  if (body.addSaved !== undefined) {
    const add = money(body.addSaved);
    if (!Number.isFinite(add)) throw new BankError(400, 'Enter an amount');
    saved = Math.max(0, round2(saved + add));
  }
  const monthly = body.monthly !== undefined ? money(body.monthly) : Number(g.monthly_usd);
  const target = body.target !== undefined ? money(body.target) : Number(g.target_usd);
  if (!(monthly >= 0) || !(target > 0)) throw new BankError(400, 'Check the amounts');
  const r = (
    await db.query(
      'UPDATE dbank_goals SET saved_usd = $1, monthly_usd = $2, target_usd = $3 WHERE id = $4 RETURNING *',
      [saved, monthly, target, id],
    )
  ).rows[0];
  return publicGoal(r);
}

async function deleteGoal(db, userId, id) {
  const r = await db.query('DELETE FROM dbank_goals WHERE id = $1 AND user_id = $2 RETURNING id', [id, userId]);
  if (!r.rows.length) throw new BankError(404, 'Goal not found');
}

// ── Loans ─────────────────────────────────────────────────────────────────

async function loanSettings(db) {
  const r = (await db.query('SELECT * FROM dbank_loan_settings WHERE id = 1')).rows[0];
  return {
    enabled: r.enabled,
    feePercent: Number(r.fee_percent),
    minAmount: Number(r.min_amount_usd),
    maxAmount: Number(r.max_amount_usd),
    maxTermMonths: Number(r.max_term_months),
    maxAprPercent: Number(r.max_apr_percent),
  };
}

function publicSettings(s) {
  return { ...s, minTermMonths: minTermFor(s) };
}

/** Equal monthly instalments; the last one takes the rounding. */
function schedule(total, n, firstDue) {
  const each = Math.floor((total / n) * 100) / 100;
  return Array.from({ length: n }, (_, i) => ({
    seq: i + 1,
    dueDate: isoDate(addMonths(firstDue, i)),
    amount: i === n - 1 ? round2(total - each * (n - 1)) : each,
  }));
}

/** APR (nominal, monthly compounding) of borrowing [amount] and paying
 * [n] equal monthly instalments that add up to [total]. */
function aprPercent(amount, total, n) {
  const pay = total / n;
  const pv = (r) => (r === 0 ? pay * n : pay * (1 - (1 + r) ** -n) / r);
  if (total <= amount) return 0;
  let lo = 0;
  let hi = 1;
  for (let i = 0; i < 100; i++) {
    const mid = (lo + hi) / 2;
    if (pv(mid) > amount) lo = mid;
    else hi = mid;
  }
  return round2(((lo + hi) / 2) * 12 * 100);
}

/** Shortest term (months) whose APR stays within the cap. */
function minTermFor(s) {
  for (let n = 1; n <= s.maxTermMonths; n++) {
    if (n >= 3 && aprPercent(100, 100 * (1 + s.feePercent / 100), n) <= s.maxAprPercent) return n;
  }
  return null;
}

function quoteFor(s, amount, termMonths) {
  const a = money(amount);
  const n = Number(termMonths);
  if (!(a > 0)) throw new BankError(400, 'Enter how much you want to borrow');
  if (a < s.minAmount || a > s.maxAmount) {
    throw new BankError(400, `You can borrow from $${s.minAmount} to $${s.maxAmount}`);
  }
  const minTerm = minTermFor(s);
  if (!Number.isInteger(n) || minTerm == null || n < minTerm || n > s.maxTermMonths) {
    throw new BankError(400, `Choose ${minTerm} to ${s.maxTermMonths} months to repay`);
  }
  const fee = round2((a * s.feePercent) / 100);
  const total = round2(a + fee);
  return {
    amount: a,
    feePercent: s.feePercent,
    fee,
    total,
    termMonths: n,
    monthly: round2(total / n),
    aprPercent: aprPercent(a, total, n),
  };
}

async function quote(db, body) {
  const s = await loanSettings(db);
  return quoteFor(s, body.amount, body.termMonths);
}

function itemInput(it, idx) {
  const title = text(it.title, 80);
  const amount = money(it.amount);
  const method = cleanMethod(it.method);
  const payee = text(it.payee, 120);
  const company = text(it.company, 80);
  if (!title) throw new BankError(400, `Item ${idx + 1}: what is it for?`);
  if (!(amount > 0)) throw new BankError(400, `Item ${idx + 1}: enter an amount`);
  if (['MPESA', 'EVC', 'CRYPTO'].includes(method) && !payee) {
    throw new BankError(400, `Item ${idx + 1}: add the ${method === 'CRYPTO' ? 'wallet address' : 'phone number'} to pay`);
  }
  if (method === 'CARD' && payee && /\d[\d\s-]{11,}\d/.test(payee)) {
    throw new BankError(400, `Item ${idx + 1}: never type a full card number. Add the name on the card and last 4 digits only.`);
  }
  const due = parseDate(it.date, `Item ${idx + 1} date`);
  if (due < today() || due > addDays(today(), 366)) {
    throw new BankError(400, `Item ${idx + 1}: choose a date from today up to one year ahead`);
  }
  return { title, amount, method, payee, company, place: text(it.place, 80), dueDate: isoDate(due) };
}

async function applyLoan(db, userId, body) {
  const s = await loanSettings(db);
  if (!s.enabled) throw new BankError(403, 'Loans are not available right now');
  const user = (await db.query('SELECT kyc_tier, suspended_at FROM users WHERE id = $1', [userId])).rows[0];
  if (!user) throw new BankError(404, 'User not found');
  if (user.suspended_at) throw new BankError(403, 'Your account is suspended');
  if (Number(user.kyc_tier) < 2) throw new BankError(403, 'Verify your identity before applying for a loan');
  const open = await db.query(
    `SELECT 1 FROM dbank_loans WHERE user_id = $1 AND status IN ('PENDING','APPROVED','ACTIVE')`,
    [userId],
  );
  if (open.rows.length) throw new BankError(409, 'You already have a loan in progress');

  const q = quoteFor(s, body.amount, body.termMonths);
  const items = Array.isArray(body.items) ? body.items : [];
  if (!items.length) throw new BankError(400, 'Plan how the money will be spent: add at least one item');
  if (items.length > MAX_ITEMS) throw new BankError(400, `Up to ${MAX_ITEMS} items`);
  const clean = items.map(itemInput);
  const sum = round2(clean.reduce((t, i) => t + i.amount, 0));
  if (sum !== q.amount) {
    throw new BankError(400, `Your items add up to $${sum.toFixed(2)}, but the loan is $${q.amount.toFixed(2)}. They must match.`);
  }
  const firstDue = parseDate(body.firstRepaymentDate, 'First repayment date');
  if (firstDue < addDays(today(), 7) || firstDue > addDays(today(), 62)) {
    throw new BankError(400, 'First repayment must be between 7 days and 2 months from today');
  }
  const lastDue = addMonths(firstDue, q.termMonths - 1);
  if (lastDue <= addDays(today(), 60)) throw new BankError(400, 'Repayment must run for more than 60 days');

  const loan = (
    await db.query(
      `INSERT INTO dbank_loans (user_id, amount_usd, fee_percent, fee_usd, total_due_usd, term_months, first_due_date, apr_percent, purpose)
       VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9) RETURNING *`,
      [userId, q.amount, q.feePercent, q.fee, q.total, q.termMonths, isoDate(firstDue), q.aprPercent, text(body.purpose, 200)],
    )
  ).rows[0];
  for (const [idx, it] of clean.entries()) {
    await db.query(
      `INSERT INTO dbank_loan_items (loan_id, position, title, amount_usd, method, company, place, payee, due_date)
       VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9)`,
      [loan.id, idx + 1, it.title, it.amount, it.method, it.company, it.place, it.payee, it.dueDate],
    );
  }
  return loanDetail(db, loan.id, { userId });
}

function publicLoan(l) {
  const total = Number(l.total_due_usd);
  const repaid = Number(l.repaid_usd);
  return {
    id: l.id,
    amount: Number(l.amount_usd),
    feePercent: Number(l.fee_percent),
    fee: Number(l.fee_usd),
    total,
    repaid,
    outstanding: round2(Math.max(0, total - repaid)),
    termMonths: l.term_months,
    firstRepaymentDate: isoDate(new Date(l.first_due_date)),
    aprPercent: Number(l.apr_percent),
    purpose: l.purpose,
    status: l.status,
    adminNote: l.admin_note,
    reviewedAt: l.reviewed_at,
    createdAt: l.created_at,
  };
}

function publicItem(i) {
  return {
    id: i.id,
    position: i.position,
    title: i.title,
    amount: Number(i.amount_usd),
    method: i.method,
    methodName: METHOD_NAMES[i.method],
    company: i.company,
    place: i.place,
    payee: i.payee,
    date: isoDate(new Date(i.due_date)),
    status: i.status,
    hasProof: Boolean(i.proof_image),
    proofReference: i.proof_reference,
    paidAt: i.paid_at,
  };
}

async function loanDetail(db, loanId, { userId = null } = {}) {
  const l = (
    await db.query(
      `SELECT l.*, u.full_name, u.wallet_number, u.kyc_tier FROM dbank_loans l JOIN users u ON u.id = l.user_id
        WHERE l.id = $1 ${userId ? 'AND l.user_id = $2' : ''}`,
      userId ? [loanId, userId] : [loanId],
    )
  ).rows[0];
  if (!l) throw new BankError(404, 'Loan not found');
  const [items, inst] = await Promise.all([
    db.query('SELECT * FROM dbank_loan_items WHERE loan_id = $1 ORDER BY position', [loanId]),
    db.query('SELECT * FROM dbank_loan_installments WHERE loan_id = $1 ORDER BY seq', [loanId]),
  ]);
  const installments = inst.rows.length
    ? inst.rows.map((r) => ({
        seq: r.seq,
        dueDate: isoDate(new Date(r.due_date)),
        amount: Number(r.amount_usd),
        paid: Number(r.paid_usd),
        status: Number(r.paid_usd) >= Number(r.amount_usd) ? 'PAID' : new Date(r.due_date) < today() ? 'LATE' : 'DUE',
      }))
    : schedule(Number(l.total_due_usd), l.term_months, new Date(l.first_due_date)).map((x) => ({ ...x, paid: 0, status: 'PLANNED' }));
  return {
    ...publicLoan(l),
    customer: { name: l.full_name, walletId: l.wallet_number, kycTier: l.kyc_tier },
    items: items.rows.map(publicItem),
    installments,
    nextInstallment: installments.find((i) => i.status !== 'PAID') || null,
  };
}

async function listLoans(db, userId) {
  const r = await db.query('SELECT * FROM dbank_loans WHERE user_id = $1 ORDER BY created_at DESC', [userId]);
  return r.rows.map(publicLoan);
}

async function cancelLoan(db, userId, id) {
  const r = await db.query(
    `UPDATE dbank_loans SET status = 'CANCELLED', updated_at = now() WHERE id = $1 AND user_id = $2 AND status = 'PENDING' RETURNING id`,
    [id, userId],
  );
  if (!r.rows.length) throw new BankError(409, 'Only a loan still waiting for approval can be cancelled');
}

/** Item proof image, for the customer (own loan) or staff. */
async function itemProof(db, loanId, itemId, { userId = null } = {}) {
  const r = (
    await db.query(
      `SELECT i.proof_image, i.proof_reference FROM dbank_loan_items i JOIN dbank_loans l ON l.id = i.loan_id
        WHERE i.id = $1 AND i.loan_id = $2 ${userId ? 'AND l.user_id = $3' : ''}`,
      userId ? [itemId, loanId, userId] : [itemId, loanId],
    )
  ).rows[0];
  if (!r || !r.proof_image) throw new BankError(404, 'No payment proof yet');
  return { proofImage: r.proof_image, reference: r.proof_reference };
}

/** Pay [amount] off the loan from the customer's USD wallet. */
async function repay(client, userId, loanId, amountIn) {
  const l = (await client.query('SELECT * FROM dbank_loans WHERE id = $1 AND user_id = $2 FOR UPDATE', [loanId, userId])).rows[0];
  if (!l) throw new BankError(404, 'Loan not found');
  if (l.status !== 'ACTIVE') throw new BankError(409, 'This loan has nothing to repay');
  const outstanding = round2(Number(l.total_due_usd) - Number(l.repaid_usd));
  const amount = amountIn == null ? null : money(amountIn);
  if (amount != null && !(amount > 0)) throw new BankError(400, 'Enter an amount');
  const pay = round2(Math.min(amount ?? outstanding, outstanding));
  const u = (await client.query('SELECT usd_balance FROM users WHERE id = $1 FOR UPDATE', [userId])).rows[0];
  if (Number(u.usd_balance) < pay) {
    throw new BankError(400, `Not enough in your USD wallet: you have $${Number(u.usd_balance).toFixed(2)}`);
  }
  await client.query('UPDATE users SET usd_balance = usd_balance - $1 WHERE id = $2', [pay, userId]);

  // Fill instalments in order.
  let left = pay;
  const inst = (await client.query('SELECT * FROM dbank_loan_installments WHERE loan_id = $1 ORDER BY seq FOR UPDATE', [loanId])).rows;
  for (const i of inst) {
    if (left <= 0) break;
    const need = round2(Number(i.amount_usd) - Number(i.paid_usd));
    if (need <= 0) continue;
    const put = round2(Math.min(need, left));
    left = round2(left - put);
    await client.query(
      `UPDATE dbank_loan_installments SET paid_usd = paid_usd + $1, paid_at = CASE WHEN paid_usd + $1 >= amount_usd THEN now() ELSE paid_at END
        WHERE loan_id = $2 AND seq = $3`,
      [put, loanId, i.seq],
    );
  }
  const repaid = round2(Number(l.repaid_usd) + pay);
  const done = repaid >= Number(l.total_due_usd);
  await client.query(
    `UPDATE dbank_loans SET repaid_usd = $1, status = $2, updated_at = now() WHERE id = $3`,
    [repaid, done ? 'REPAID' : 'ACTIVE', loanId],
  );
  // The fee is earned in proportion to what is repaid.
  const feeShare = round2((pay * Number(l.fee_usd)) / Number(l.total_due_usd));
  const principal = round2(pay - feeShare);
  const entries = [
    { accountName: 'Customer USD wallet', direction: 'debit', amountUsd: pay, memo: `Loan repayment ${loanId}` },
    { accountName: 'Loans receivable', direction: 'credit', amountUsd: principal, memo: 'Principal repaid' },
  ];
  if (feeShare > 0) entries.push({ accountName: 'Loan fee revenue', direction: 'credit', amountUsd: feeShare, memo: 'Loan fee' });
  await ledger.postWithClient(client, userId, { title: 'Loan repayment', rail: 'Loan' }, entries);
  return { paid: pay, repaid, outstanding: round2(Number(l.total_due_usd) - repaid), status: done ? 'REPAID' : 'ACTIVE' };
}

// ── Admin ─────────────────────────────────────────────────────────────────

async function adminList(db, status) {
  const st = status ? String(status).toUpperCase() : null;
  const r = await db.query(
    `SELECT l.*, u.full_name, u.wallet_number,
            (SELECT COUNT(*)::int FROM dbank_loan_items i WHERE i.loan_id = l.id) AS items,
            (SELECT COUNT(*)::int FROM dbank_loan_items i WHERE i.loan_id = l.id AND i.status = 'PAID') AS items_paid
       FROM dbank_loans l JOIN users u ON u.id = l.user_id
      ${st ? 'WHERE l.status = $1' : ''}
      ORDER BY (l.status = 'PENDING') DESC, l.created_at DESC LIMIT 200`,
    st ? [st] : [],
  );
  return r.rows.map((l) => ({
    ...publicLoan(l),
    customer: { name: l.full_name, walletId: l.wallet_number },
    items: l.items,
    itemsPaid: l.items_paid,
  }));
}

async function approve(client, adminId, loanId, note) {
  const l = (await client.query('SELECT * FROM dbank_loans WHERE id = $1 FOR UPDATE', [loanId])).rows[0];
  if (!l) throw new BankError(404, 'Loan not found');
  if (l.status !== 'PENDING') throw new BankError(409, `Loan is ${l.status}`);
  // Keep the customer's dates unless approval came too late for them.
  let first = new Date(l.first_due_date);
  if (first < addDays(today(), 7)) first = addDays(today(), 30);
  for (const x of schedule(Number(l.total_due_usd), l.term_months, first)) {
    await client.query(
      'INSERT INTO dbank_loan_installments (loan_id, seq, due_date, amount_usd) VALUES ($1,$2,$3,$4)',
      [loanId, x.seq, x.dueDate, x.amount],
    );
  }
  await client.query(
    `UPDATE dbank_loans SET status = 'ACTIVE', first_due_date = $1, admin_note = $2, reviewed_by = $3, reviewed_at = now(), updated_at = now()
      WHERE id = $4`,
    [isoDate(first), text(note, 300), adminId, loanId],
  );
  return l.user_id;
}

async function reject(db, adminId, loanId, reason) {
  const why = text(reason, 300);
  if (!why) throw new BankError(400, 'Give a reason');
  const r = (
    await db.query(
      `UPDATE dbank_loans SET status = 'REJECTED', admin_note = $1, reviewed_by = $2, reviewed_at = now(), updated_at = now()
        WHERE id = $3 AND status = 'PENDING' RETURNING user_id`,
      [why, adminId, loanId],
    )
  ).rows[0];
  if (!r) throw new BankError(409, 'Only a loan waiting for approval can be rejected');
  return r.user_id;
}

/** Admin paid one planned item: record the proof; a Fareenn-wallet item is
 * credited to the customer's USD wallet here. */
async function payItem(client, adminId, loanId, itemId, { proofImage, reference }) {
  const l = (await client.query('SELECT * FROM dbank_loans WHERE id = $1 FOR UPDATE', [loanId])).rows[0];
  if (!l) throw new BankError(404, 'Loan not found');
  if (l.status !== 'ACTIVE' && l.status !== 'REPAID') throw new BankError(409, 'Approve the loan first');
  const i = (await client.query('SELECT * FROM dbank_loan_items WHERE id = $1 AND loan_id = $2 FOR UPDATE', [itemId, loanId])).rows[0];
  if (!i) throw new BankError(404, 'Item not found');
  if (i.status === 'PAID') throw new BankError(409, 'Already paid');
  const proof = String(proofImage || '').trim();
  if (i.method !== 'FAREENN' && !proof) throw new BankError(400, 'Upload the payment proof');
  if (proof && !/^data:image\/(png|jpe?g|webp|heic);base64,/.test(proof) && !/^[A-Za-z0-9+/=\s]+$/.test(proof)) {
    throw new BankError(400, 'Proof must be an image');
  }
  const amount = Number(i.amount_usd);
  if (i.method === 'FAREENN') {
    await client.query('UPDATE users SET usd_balance = usd_balance + $1 WHERE id = $2', [amount, l.user_id]);
  }
  await client.query(
    `UPDATE dbank_loan_items SET status = 'PAID', proof_image = $1, proof_reference = $2, paid_at = now(), paid_by = $3 WHERE id = $4`,
    [proof || null, text(reference, 120), adminId, itemId],
  );
  await ledger.postWithClient(
    client,
    l.user_id,
    { title: `Loan: ${i.title}`, rail: 'Loan' },
    [
      { accountName: 'Loans receivable', direction: 'debit', amountUsd: amount, memo: `${i.title} (${METHOD_NAMES[i.method]})` },
      {
        accountName: i.method === 'FAREENN' ? 'Customer USD wallet' : 'Loan payouts sent by Fareenn',
        direction: 'credit',
        amountUsd: amount,
        memo: i.company || i.payee || '',
      },
    ],
  );
  return { userId: l.user_id, item: { ...publicItem({ ...i, status: 'PAID', proof_image: proof || null }) } };
}

async function adminSettings(db, body) {
  const s = await loanSettings(db);
  const next = {
    enabled: body.enabled !== undefined ? body.enabled === true : s.enabled,
    feePercent: body.feePercent !== undefined ? money(body.feePercent) : s.feePercent,
    minAmount: body.minAmount !== undefined ? money(body.minAmount) : s.minAmount,
    maxAmount: body.maxAmount !== undefined ? money(body.maxAmount) : s.maxAmount,
    maxTermMonths: body.maxTermMonths !== undefined ? Number(body.maxTermMonths) : s.maxTermMonths,
  };
  if (!(next.feePercent >= 0 && next.feePercent <= 50)) throw new BankError(400, 'Fee must be 0–50%');
  if (!(next.minAmount > 0 && next.maxAmount >= next.minAmount)) throw new BankError(400, 'Check the amounts');
  if (!Number.isInteger(next.maxTermMonths) || next.maxTermMonths < 3 || next.maxTermMonths > 60) {
    throw new BankError(400, 'Longest term must be 3–60 months');
  }
  if (minTermFor({ ...next, maxAprPercent: s.maxAprPercent }) == null) {
    throw new BankError(400, `With a ${next.feePercent}% fee no term up to ${next.maxTermMonths} months stays within ${s.maxAprPercent}% APR`);
  }
  await db.query(
    `UPDATE dbank_loan_settings SET enabled = $1, fee_percent = $2, min_amount_usd = $3, max_amount_usd = $4, max_term_months = $5 WHERE id = 1`,
    [next.enabled, next.feePercent, next.minAmount, next.maxAmount, next.maxTermMonths],
  );
  return publicSettings(await loanSettings(db));
}

// ── Dashboard ─────────────────────────────────────────────────────────────

async function dashboard(db, userId) {
  const now = today();
  const year = now.getUTCFullYear();
  const month = isoDate(now).slice(0, 7);
  const [user, plan, bud, goals, loans] = await Promise.all([
    db.query('SELECT full_name, usd_balance, kes_balance FROM users WHERE id = $1', [userId]),
    listPlan(db, userId, year),
    budgets(db, userId, month),
    listGoals(db, userId),
    db.query(`SELECT id FROM dbank_loans WHERE user_id = $1 AND status IN ('PENDING','ACTIVE') ORDER BY created_at DESC LIMIT 1`, [userId]),
  ]);
  const u = user.rows[0];
  const loan = loans.rows[0] ? await loanDetail(db, loans.rows[0].id) : null;
  const upcoming = plan.items
    .filter((i) => !i.done && i.date >= isoDate(now))
    .slice(0, 5);
  return {
    name: u.full_name,
    balances: { USD: Number(u.usd_balance), KES: Number(u.kes_balance) },
    year,
    yearPlanned: round2(plan.months.reduce((s, m) => s + m.total, 0)),
    months: plan.months,
    thisMonth: { month, planned: bud.totalPlanned, plannedInBudget: bud.plannedInBudget, limit: bud.totalLimit, categories: bud.categories },
    upcoming,
    goals,
    goalsSaved: round2(goals.reduce((s, g) => s + g.saved, 0)),
    goalsTarget: round2(goals.reduce((s, g) => s + g.target, 0)),
    loan,
    loanSettings: publicSettings(await loanSettings(db)),
  };
}

module.exports = {
  BankError,
  METHODS,
  METHOD_NAMES,
  CONSENT_VERSION,
  status,
  enroll,
  requireEnrolled,
  dashboard,
  listPlan,
  addPlanItem,
  updatePlanItem,
  deletePlanItem,
  budgets,
  setBudget,
  listGoals,
  addGoal,
  updateGoal,
  deleteGoal,
  loanSettings,
  quote,
  applyLoan,
  listLoans,
  loanDetail,
  cancelLoan,
  itemProof,
  repay,
  adminList,
  approve,
  reject,
  payItem,
  adminSettings,
  _aprPercent: aprPercent,
  // Shared with services/digitalBankingAccounts.js
  _util: { round2, text, money, isoDate, today, parseDate, addDays, addMonths, cleanMethod, publicPlanItem },
};
