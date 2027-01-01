// /digital-banking — opt-in banking area: spending plan, budgets, goals,
// planned loans. Staff routes live under /digital-banking/admin.
const express = require('express');
const { pool } = require('../db');
const { requireAuth, requireStaff } = require('../middleware/auth');
const bank = require('../services/digitalBanking');
const acc = require('../services/digitalBankingAccounts');
const notify = require('../services/notify');

const router = express.Router();
router.use(requireAuth);

const money = (n) => `$${Number(n).toFixed(2)}`;

/** Wraps a handler: BankError → its status; others → next(err). */
const h = (fn) => async (req, res, next) => {
  try {
    await fn(req, res);
  } catch (err) {
    if (err instanceof bank.BankError) return res.status(err.status).json({ error: err.message });
    next(err);
  }
};

async function inTx(fn) {
  const client = await pool.connect();
  try {
    await client.query('BEGIN');
    const out = await fn(client);
    await client.query('COMMIT');
    return out;
  } catch (err) {
    await client.query('ROLLBACK').catch(() => {});
    throw err;
  } finally {
    client.release();
  }
}

// ── Staff ─────────────────────────────────────────────────────────────────
const admin = express.Router();
admin.use(requireStaff);

admin.get('/loans', h(async (req, res) => {
  res.json({ loans: await bank.adminList(pool, req.query.status), settings: await bank.loanSettings(pool) });
}));
admin.get('/loans/:id', h(async (req, res) => {
  res.json({ loan: await bank.loanDetail(pool, req.params.id) });
}));
admin.post('/loans/:id/approve', h(async (req, res) => {
  const userId = await inTx((c) => bank.approve(c, req.userId, req.params.id, req.body?.note));
  const loan = await bank.loanDetail(pool, req.params.id);
  notify.notifyUser(userId, {
    title: 'Loan approved',
    body: `Your ${money(loan.amount)} loan is approved. We'll pay each item on the date you planned. First repayment ${loan.installments[0]?.dueDate}.`,
    kind: 'loan',
  });
  res.json({ loan });
}));
admin.post('/loans/:id/reject', h(async (req, res) => {
  const userId = await bank.reject(pool, req.userId, req.params.id, req.body?.reason);
  notify.notifyUser(userId, { title: 'Loan not approved', body: String(req.body?.reason || '').slice(0, 200), kind: 'loan' });
  res.json({ loan: await bank.loanDetail(pool, req.params.id) });
}));
admin.post('/loans/:id/items/:itemId/paid', h(async (req, res) => {
  const out = await inTx((c) => bank.payItem(c, req.userId, req.params.id, req.params.itemId, {
    proofImage: req.body?.proofImage,
    reference: req.body?.reference,
  }));
  const it = out.item;
  notify.notifyUser(out.userId, {
    title: `${it.title} paid`,
    body: it.method === 'FAREENN'
      ? `${money(it.amount)} from your loan is now in your USD wallet.`
      : `${money(it.amount)} paid${it.company ? ` to ${it.company}` : ''} by ${it.methodName}. See the proof in Digital banking.`,
    kind: 'loan',
  });
  res.json({ loan: await bank.loanDetail(pool, req.params.id) });
}));
admin.get('/loans/:id/items/:itemId/proof', h(async (req, res) => {
  res.json(await bank.itemProof(pool, req.params.id, req.params.itemId));
}));
admin.get('/settings', h(async (_req, res) => res.json({ settings: await bank.loanSettings(pool) })));
admin.post('/settings', h(async (req, res) => res.json({ settings: await bank.adminSettings(pool, req.body || {}) })));

// Prepaid bills: pay each month and upload the proof.
admin.get('/bills', h(async (req, res) => res.json({ bills: await acc.adminBills(pool, req.query.status) })));
admin.get('/bills/:id', h(async (req, res) => res.json({ bill: await acc.billDetail(pool, req.params.id) })));
admin.post('/bills/:id/payments/:paymentId/paid', h(async (req, res) => {
  const out = await inTx((c) => acc.payBillMonth(c, req.userId, req.params.id, req.params.paymentId, {
    proofImage: req.body?.proofImage,
    reference: req.body?.reference,
  }));
  notify.notifyUser(out.userId, {
    title: `${out.title} paid`,
    body: `${money(out.amount)}${out.company ? ` to ${out.company}` : ''} (month ${out.seq} of ${out.months}). See the proof in Digital banking.`,
    kind: 'bill',
  });
  res.json({ bill: await acc.billDetail(pool, req.params.id) });
}));
admin.get('/bills/:id/payments/:paymentId/proof', h(async (req, res) => {
  res.json(await acc.billProof(pool, req.params.id, req.params.paymentId));
}));

// Card orders for sub-accounts.
admin.get('/cards', h(async (req, res) => res.json({ cards: await acc.adminCards(pool, req.query.status) })));
admin.post('/cards/:id/issue', h(async (req, res) => {
  const out = await acc.adminDecideCard(pool, req.userId, req.params.id, { issue: true, last4: req.body?.last4, note: req.body?.note });
  notify.notifyUser(out.userId, {
    title: out.card.type === 'PHYSICAL' ? 'Your card is on its way' : 'Your virtual card is ready',
    body: out.card.last4 ? `Card ending ${out.card.last4}.` : 'See it in Digital banking.',
    kind: 'card',
  });
  res.json({ card: out.card });
}));
admin.post('/cards/:id/reject', h(async (req, res) => {
  const out = await acc.adminDecideCard(pool, req.userId, req.params.id, { issue: false, note: req.body?.reason });
  notify.notifyUser(out.userId, { title: 'Card request declined', body: String(req.body?.reason || '').slice(0, 200), kind: 'card' });
  res.json({ card: out.card });
}));

router.use('/admin', admin);

// ── Customer ──────────────────────────────────────────────────────────────
router.get('/status', h(async (req, res) => res.json({ ...(await bank.status(pool, req.userId)), setup: await acc.setup(pool, req.userId) })));
router.post('/enroll', h(async (req, res) => res.json({ ...(await bank.enroll(pool, req.userId, req.body?.accept)), setup: await acc.setup(pool, req.userId) })));

// Everything below needs the customer to have turned digital banking on.
router.use(async (req, res, next) => {
  try {
    await bank.requireEnrolled(pool, req.userId);
    next();
  } catch (err) {
    if (err instanceof bank.BankError) return res.status(err.status).json({ error: err.message });
    next(err);
  }
});

router.get('/dashboard', h(async (req, res) => {
  const [d, o] = await Promise.all([bank.dashboard(pool, req.userId), acc.overview(pool, req.userId)]);
  res.json({ ...d, ...o });
}));
router.get('/setup', h(async (req, res) => res.json(await acc.setup(pool, req.userId))));
router.get('/calendar', h(async (req, res) => res.json(await acc.calendar(pool, req.userId, req.query.month))));
router.get('/due', h(async (req, res) => res.json({ events: await acc.due(pool, req.userId, Math.min(366, Number(req.query.days) || 60)) })));

router.get('/subaccounts', h(async (req, res) => res.json(await acc.listSubs(pool, req.userId))));
router.post('/subaccounts', h(async (req, res) => res.status(201).json({ account: await acc.openSub(pool, req.userId, req.body || {}) })));
router.get('/subaccounts/:id', h(async (req, res) => res.json({ account: await acc.subDetail(pool, req.userId, req.params.id) })));
router.patch('/subaccounts/:id', h(async (req, res) => res.json({ account: await acc.renameSub(pool, req.userId, req.params.id, req.body || {}) })));
router.post('/subaccounts/:id/move', h(async (req, res) => {
  await inTx((c) => acc.moveMoney(c, req.userId, req.params.id, req.body || {}));
  res.json({ account: await acc.subDetail(pool, req.userId, req.params.id) });
}));
router.post('/subaccounts/:id/close', h(async (req, res) => res.json(await inTx((c) => acc.closeSub(c, req.userId, req.params.id)))));
router.post('/subaccounts/:id/cards', h(async (req, res) => res.status(201).json({ card: await acc.orderCard(pool, req.userId, req.params.id, req.body || {}) })));
router.get('/cards', h(async (req, res) => res.json({ cards: await acc.listCards(pool, req.userId) })));
router.post('/cards/:id/cancel', h(async (req, res) => res.json({ card: await acc.cancelCard(pool, req.userId, req.params.id) })));

router.get('/bills', h(async (req, res) => res.json({ bills: await acc.listBills(pool, req.userId) })));
router.post('/bills', h(async (req, res) => res.status(201).json({ bill: await inTx((c) => acc.prepayBill(c, req.userId, req.body || {})) })));
router.get('/bills/:id', h(async (req, res) => res.json({ bill: await acc.billDetail(pool, req.params.id, { userId: req.userId }) })));
router.post('/bills/:id/cancel', h(async (req, res) => {
  const out = await inTx((c) => acc.cancelBill(c, req.userId, req.params.id));
  res.json({ ...out, bill: await acc.billDetail(pool, req.params.id, { userId: req.userId }) });
}));
router.get('/bills/:id/payments/:paymentId/proof', h(async (req, res) => {
  res.json(await acc.billProof(pool, req.params.id, req.params.paymentId, { userId: req.userId }));
}));

router.get('/plan', h(async (req, res) => res.json(await bank.listPlan(pool, req.userId, req.query.year))));
router.post('/plan', h(async (req, res) => res.status(201).json({ item: await bank.addPlanItem(pool, req.userId, req.body || {}) })));
router.patch('/plan/:id', h(async (req, res) => res.json({ item: await bank.updatePlanItem(pool, req.userId, req.params.id, req.body || {}) })));
router.delete('/plan/:id', h(async (req, res) => {
  await bank.deletePlanItem(pool, req.userId, req.params.id);
  res.json({ ok: true });
}));

router.get('/budgets', h(async (req, res) => res.json(await bank.budgets(pool, req.userId, req.query.month))));
router.put('/budgets', h(async (req, res) => {
  await bank.setBudget(pool, req.userId, req.body || {});
  res.json(await bank.budgets(pool, req.userId, req.body?.month));
}));

router.get('/goals', h(async (req, res) => res.json({ goals: await bank.listGoals(pool, req.userId) })));
router.post('/goals', h(async (req, res) => res.status(201).json({ goal: await bank.addGoal(pool, req.userId, req.body || {}) })));
router.patch('/goals/:id', h(async (req, res) => res.json({ goal: await bank.updateGoal(pool, req.userId, req.params.id, req.body || {}) })));
router.delete('/goals/:id', h(async (req, res) => {
  await bank.deleteGoal(pool, req.userId, req.params.id);
  res.json({ ok: true });
}));

router.post('/loans/quote', h(async (req, res) => res.json({ quote: await bank.quote(pool, req.body || {}) })));
router.get('/loans', h(async (req, res) => res.json({ loans: await bank.listLoans(pool, req.userId) })));
router.post('/loans', h(async (req, res) => {
  const loan = await inTx((c) => bank.applyLoan(c, req.userId, req.body || {}));
  res.status(201).json({ loan });
}));
router.get('/loans/:id', h(async (req, res) => res.json({ loan: await bank.loanDetail(pool, req.params.id, { userId: req.userId }) })));
router.post('/loans/:id/cancel', h(async (req, res) => {
  await bank.cancelLoan(pool, req.userId, req.params.id);
  res.json({ loan: await bank.loanDetail(pool, req.params.id, { userId: req.userId }) });
}));
router.post('/loans/:id/repay', h(async (req, res) => {
  const result = await inTx((c) => bank.repay(c, req.userId, req.params.id, req.body?.amount));
  res.json({ ...result, loan: await bank.loanDetail(pool, req.params.id, { userId: req.userId }) });
}));
router.get('/loans/:id/items/:itemId/proof', h(async (req, res) => {
  res.json(await bank.itemProof(pool, req.params.id, req.params.itemId, { userId: req.userId }));
}));

module.exports = router;
