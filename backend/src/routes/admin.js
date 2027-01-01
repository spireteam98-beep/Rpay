const express = require('express');
const { pool } = require('../db');
const { requireAuth, requireStaff, STAFF_ROLES } = require('../middleware/auth');
const { resolveUserByIdentifier } = require('../services/users');
const accounts = require('../services/accounts');
const notify = require('../services/notify');
const config = require('../config');
const ledger = require('../services/ledger');
const exchange = require('../services/exchange');
const compliance = require('../services/compliance');
const { mountKycReview } = require('./kycReviewRoutes');
const { payoutToMpesa, payoutToTill } = require('../services/paystackTransfers');
const payouts = require('../services/payouts');

// Flat commissions for onboarding events that aren't sized by transaction
// amount — customer onboarding ($1) already existed in auth.js; merchant
// onboarding pays more since a merchant drives recurring transaction volume.
// card_issuance is plumbed in ahead of the Fareenn Card feature shipping.

const router = express.Router();

/**
 * What each staff role may reach. The super-admin ('admin') reaches
 * everything; staff are default-deny — anything not matched here (money
 * reversals, payouts, platform balance, commissions, exchange, role grants,
 * Trustee assignment) stays super-admin only.
 */
const STAFF_PERMISSIONS = [
  // Everyone on staff: dashboards and read-only views of people/activity.
  { methods: ['GET'], path: /^\/(overview|users|activity|sessions|otp-deliveries|me)$/, roles: STAFF_ROLES },
  { methods: ['GET'], path: /^\/reports\/(onboarding|failed-logins)$/, roles: STAFF_ROLES },
  // Operations: agents and businesses (approve, reject, tier, capabilities).
  { methods: ['GET', 'POST'], path: /^\/agents(\/|$)/, roles: ['operations'] },
  { methods: ['GET', 'POST'], path: /^\/merchants(\/[^/]+\/(approve|deactivate))?$/, roles: ['operations'] },
  // KYC review: operations + compliance.
  { methods: ['GET', 'POST'], path: /^\/kyc\//, roles: ['operations', 'compliance'] },
  // Compliance: AML, suspensions, every transaction.
  { methods: ['GET', 'POST'], path: /^\/aml-cases(\/|$)/, roles: ['compliance'] },
  { methods: ['POST'], path: /^\/users\/[^/]+\/(suspend|reactivate)$/, roles: ['compliance'] },
  {
    methods: ['GET'],
    path: /^\/(transactions|p2p-transfers|merchant-payments|remittances|virtual-accounts|mobile-money)$/,
    roles: ['compliance'],
  },
  // Support: messages to Fareenn and issue reports.
  { methods: ['GET', 'POST'], path: /^\/support\//, roles: ['support'] },
];

function staffAllowed(role, method, path) {
  if (role === 'admin') return true;
  return STAFF_PERMISSIONS.some(
    (p) => p.methods.includes(method) && p.path.test(path) && p.roles.includes(role),
  );
}

router.use(requireAuth, requireStaff, (req, res, next) => {
  if (!staffAllowed(req.userRole, req.method, req.path)) {
    return res.status(403).json({ error: 'Your staff role does not have access to this' });
  }
  next();
});

function adminOnly(req, res) {
  if (req.userRole === 'admin') return false;
  res.status(403).json({ error: 'Only the super-admin can do this' });
  return true;
}

/** GET /admin/me — the caller's staff role + what the portal should show them. */
router.get('/me', (req, res) => {
  const role = req.userRole;
  const can = (method, path) => staffAllowed(role, method, path);
  res.json({
    role,
    permissions: {
      approveAgents: can('POST', '/agents/x/approve'),
      approveBusinesses: can('POST', '/merchants/x/approve'),
      reviewKyc: can('POST', '/kyc/x/approve'),
      amlAndSuspensions: can('POST', '/users/x/suspend'),
      allTransactions: can('GET', '/transactions'),
      support: can('GET', '/support/tickets'),
      reports: can('GET', '/reports/onboarding'),
      manageStaff: role === 'admin',
      assignTrustees: role === 'admin',
      moneyActions: role === 'admin',
    },
  });
});

// Fareenn HQ reviews customers who joined without an agent.
mountKycReview(router, async () => null);

router.get('/exchange/status', async (_req, res, next) => {
  try {
    const [ping, account] = await Promise.all([
      exchange.publicPing(),
      exchange.accountSnapshot(),
    ]);
    res.json({
      publicApi: ping,
      account,
      supportedAssets: exchange.SUPPORTED,
    });
  } catch (err) {
    next(err);
  }
});

router.get('/overview', async (_req, res, next) => {
  try {
    const [users, pendingDeposits, pendingWithdrawals, amlCases, merchants] = await Promise.all([
      pool.query('SELECT COUNT(*)::int AS count FROM users'),
      pool.query(
        `SELECT COUNT(*)::int AS count
           FROM mobile_money_movements
          WHERE type = 'DEPOSIT' AND status = 'PENDING_ADMIN'`,
      ),
      pool.query(
        `SELECT COUNT(*)::int AS count
           FROM mobile_money_movements
          WHERE type = 'WITHDRAWAL' AND status = 'PENDING_PAYOUT'`,
      ),
      pool.query("SELECT COUNT(*)::int AS count FROM aml_cases WHERE status = 'Open'"),
      pool.query("SELECT COUNT(*)::int AS count FROM merchants WHERE status = 'ACTIVE'"),
    ]);

    res.json({
      users: users.rows[0].count,
      pendingDeposits: pendingDeposits.rows[0].count,
      pendingWithdrawals: pendingWithdrawals.rows[0].count,
      openAmlCases: amlCases.rows[0].count,
      activeMerchants: merchants.rows[0].count,
      kesPerUsd: config.kesPerUsd,
    });
  } catch (err) {
    next(err);
  }
});

/**
 * GET /admin/sessions — login/logout timeline plus which users currently
 * look "logged in". JWTs aren't revoked server-side, so "open" here just
 * means the user's most recent recorded event was a login with no later
 * logout — not a cryptographic guarantee their token is actually still in
 * use (they may have just closed the tab).
 */
router.get('/sessions', async (req, res, next) => {
  try {
    const [recentEvents, openSessions] = await Promise.all([
      pool.query(
        `SELECT e.id, e.user_id, e.event_type, e.method, e.ip_address, e.user_agent, e.created_at,
                u.full_name, u.email
           FROM login_events e
           LEFT JOIN users u ON u.id = e.user_id
          ORDER BY e.created_at DESC
          LIMIT 300`,
      ),
      pool.query(
        `WITH latest AS (
           SELECT DISTINCT ON (user_id) user_id, event_type, method, created_at
             FROM login_events
            WHERE event_type IN ('login','logout')
            ORDER BY user_id, created_at DESC
         )
         SELECT l.user_id, l.method, l.created_at AS since, u.full_name, u.email
           FROM latest l
           JOIN users u ON u.id = l.user_id
          WHERE l.event_type = 'login'
          ORDER BY l.created_at DESC`,
      ),
    ]);
    res.json({ recentEvents: recentEvents.rows, openSessions: openSessions.rows });
  } catch (err) {
    next(err);
  }
});

/** GET /admin/otp-deliveries — every OTP send attempt, success or failure,
 * so support can answer "did this user's code actually go out" without
 * digging through Resend's dashboard by hand. */
router.get('/otp-deliveries', async (req, res, next) => {
  try {
    const status = String(req.query.status || '').trim();
    const params = [];
    const where = status ? 'WHERE e.delivery_status = $1' : '';
    if (status) params.push(status);
    const rows = await pool.query(
      `SELECT e.id, e.email, e.purpose, e.delivery_status, e.failure_reason,
              e.attempts, e.consumed_at, e.expires_at, e.created_at, u.full_name
         FROM email_otps e
         LEFT JOIN users u ON u.id = e.user_id
         ${where}
        ORDER BY e.created_at DESC
        LIMIT 200`,
      params,
    );
    res.json(rows.rows);
  } catch (err) {
    next(err);
  }
});

/**
 * GET /admin/activity — unified feed across P2P transfers, merchant
 * payments, mobile-money movements and login events, for a single
 * "everything that just happened" view instead of admins checking four
 * separate lists. Read-only trace/audit surface; disputes and reversals
 * still go through the existing per-type endpoints below (each needs its
 * own reversal semantics — a P2P reversal isn't the same operation as a
 * mobile-money one).
 */
router.get('/activity', async (req, res, next) => {
  try {
    const rows = await pool.query(
      `SELECT f.*, u.full_name, u.email
         FROM (
           (SELECT id, created_at, 'p2p_transfer'::text AS type, sender_user_id AS user_id,
                   status, currency, amount, memo AS detail
              FROM p2p_transfers)
           UNION ALL
           (SELECT id, created_at, 'merchant_payment'::text AS type, payer_id AS user_id,
                   status, currency, amount, NULL::text AS detail
              FROM merchant_payments)
           UNION ALL
           (SELECT id, created_at, 'mobile_money_' || lower(type) AS type, user_id,
                   status, 'KES'::text AS currency, amount_kes AS amount, rail AS detail
              FROM mobile_money_movements)
           UNION ALL
           (SELECT id, created_at,
                   CASE WHEN event_type = 'login_failed' THEN 'login_failed' ELSE 'login_' || event_type END AS type,
                   user_id, event_type AS status, NULL::text AS currency, NULL::numeric AS amount,
                   COALESCE(failure_reason, method) AS detail
              FROM login_events)
         ) f
         LEFT JOIN users u ON u.id = f.user_id
        ORDER BY f.created_at DESC
        LIMIT 300`,
    );
    res.json(rows.rows);
  } catch (err) {
    next(err);
  }
});

router.get('/users', async (req, res, next) => {
  try {
    const q = String(req.query.q || '').trim().toLowerCase();
    const params = q ? [`%${q}%`] : [];
    const where = q
      ? `WHERE LOWER(full_name) LIKE $1 OR LOWER(email) LIKE $1 OR phone LIKE $1
            OR LOWER(username) LIKE $1 OR wallet_number LIKE $1`
      : '';
    const rows = await pool.query(
      `SELECT id, full_name, email, phone, kyc_tier, phone_verified, role,
              usd_balance, kes_balance, status, suspended_at, suspension_reason,
              username, wallet_number, kyc_status, created_at
         FROM users
         ${where}
        ORDER BY created_at DESC
        LIMIT 200`,
      params,
    );
    res.json(rows.rows);
  } catch (err) {
    next(err);
  }
});

/** POST /admin/users/:id/suspend { reason } — freezes login and blocks every
 * authenticated request for this user immediately (see middleware/auth.js).
 * The sole admin account can't suspend itself or another admin. */
router.post('/users/:id/suspend', async (req, res, next) => {
  try {
    const reason = String(req.body?.reason || '').trim();
    if (!reason) return res.status(400).json({ error: 'A suspension reason is required' });
    if (req.params.id === req.userId) {
      return res.status(400).json({ error: 'Cannot suspend your own admin account' });
    }

    const target = (
      await pool.query('SELECT role FROM users WHERE id = $1', [req.params.id])
    ).rows[0];
    if (!target) return res.status(404).json({ error: 'User not found' });
    if (target.role === 'admin') {
      return res.status(400).json({ error: 'Cannot suspend an admin account' });
    }
    if (STAFF_ROLES.includes(target.role) && req.userRole !== 'admin') {
      return res.status(403).json({ error: 'Only the super-admin can suspend staff' });
    }

    const rows = await pool.query(
      `UPDATE users
          SET status = 'SUSPENDED', suspended_at = now(), suspended_by = $1, suspension_reason = $2
        WHERE id = $3
        RETURNING id, full_name, email, phone, status, suspended_at, suspension_reason`,
      [req.userId, reason, req.params.id],
    );
    res.json({ user: rows.rows[0] });
  } catch (err) {
    next(err);
  }
});

/** POST /admin/users/:id/reactivate — lifts a suspension. */
router.post('/users/:id/reactivate', async (req, res, next) => {
  try {
    const rows = await pool.query(
      `UPDATE users
          SET status = 'ACTIVE', suspended_at = NULL, suspended_by = NULL, suspension_reason = NULL
        WHERE id = $1
        RETURNING id, full_name, email, phone, status`,
      [req.params.id],
    );
    if (rows.rows.length === 0) return res.status(404).json({ error: 'User not found' });
    res.json({ user: rows.rows[0] });
  } catch (err) {
    next(err);
  }
});

router.get('/aml-cases', async (_req, res, next) => {
  try {
    const rows = await pool.query(
      `SELECT c.*, u.full_name, u.email, u.phone
         FROM aml_cases c
         LEFT JOIN users u ON u.id = c.user_id
        ORDER BY c.created_at DESC
        LIMIT 200`,
    );
    res.json(rows.rows);
  } catch (err) {
    next(err);
  }
});

router.post('/aml-cases/:id/resolve', async (req, res, next) => {
  try {
    const rows = await pool.query(
      `UPDATE aml_cases SET status = 'Resolved'
        WHERE id = $1
        RETURNING *`,
      [req.params.id],
    );
    if (rows.rows.length === 0) return res.status(404).json({ error: 'AML case not found' });
    res.json({ case: rows.rows[0] });
  } catch (err) {
    next(err);
  }
});

router.get('/merchants', async (req, res, next) => {
  try {
    const status = String(req.query.status || '').trim().toUpperCase();
    const params = [];
    let where = '';
    if (status) {
      where = 'WHERE m.status = $1';
      params.push(status);
    }
    const rows = await pool.query(
      `SELECT m.*, u.full_name AS owner_name, u.email AS owner_email
         FROM merchants m
         JOIN users u ON u.id = m.owner_id
         ${where}
        ORDER BY m.created_at DESC
        LIMIT 200`,
      params,
    );
    res.json(rows.rows);
  } catch (err) {
    next(err);
  }
});

function generateAgentCode() {
  return `AG${Math.floor(100000 + Math.random() * 900000)}`;
}

// Plain 6-digit, like a real M-Pesa till number — matches routes/merchants.js.
function generateTillNumber() {
  return String(Math.floor(100000 + Math.random() * 900000));
}

async function uniqueTillNumber(client) {
  for (let attempt = 0; attempt < 10; attempt += 1) {
    const candidate = generateTillNumber();
    const exists = await client.query('SELECT 1 FROM merchants WHERE till_number = $1', [candidate]);
    if (exists.rows.length === 0) return candidate;
  }
  throw new Error('Could not generate a unique till number — try again');
}

// Email, phone, @username or Fareenn ID.
async function findUserByIdentifier(identifier) {
  return resolveUserByIdentifier(pool, identifier, 'id, full_name, email, phone, role');
}

const { TIER_ORDER: AGENT_TIERS, TIER_LIMITS_USD, isValidParentTier } = require('../services/agentTiers');

/** POST /admin/agents — admin directly onboards an existing user into the hierarchy,
 * pre-approved. tier defaults to 'AGENT'; countryCode is required for COUNTRY_AGENT and
 * SUPER_AGENT (one Country Agent per country is enforced at the DB level). parentAgentId
 * must reference a strictly higher tier when given. */
router.post('/agents', async (req, res, next) => {
  try {
    const businessName = String(req.body?.businessName || '').trim();
    const phone = String(req.body?.phone || '').trim() || null;
    const tier = String(req.body?.tier || 'AGENT').toUpperCase();
    const parentAgentId = String(req.body?.parentAgentId || '').trim() || null;
    const countryCode = String(req.body?.countryCode || '').trim().toUpperCase() || null;
    const region = String(req.body?.region || '').trim() || null;
    const city = String(req.body?.city || '').trim() || null;
    if (!businessName) return res.status(400).json({ error: 'Business name is required' });
    if (!['COUNTRY_AGENT', 'SUPER_AGENT', 'AGENT', 'TRUSTEE_AGENT'].includes(tier)) {
      return res.status(400).json({ error: 'tier must be COUNTRY_AGENT, SUPER_AGENT, AGENT or TRUSTEE_AGENT' });
    }
    // Trustees are appointed by the super-admin only, and sit outside the
    // recruit ladder (no parent, no recruits).
    if (tier === 'TRUSTEE_AGENT' && adminOnly(req, res)) return;
    if (['COUNTRY_AGENT', 'SUPER_AGENT'].includes(tier) && !/^[A-Z]{2}$/.test(countryCode || '')) {
      return res.status(400).json({ error: 'A valid 2-letter countryCode is required for this tier' });
    }

    let parent = null;
    if (parentAgentId) {
      if (tier === 'COUNTRY_AGENT' || tier === 'TRUSTEE_AGENT') {
        return res.status(400).json({ error: `A ${tier === 'COUNTRY_AGENT' ? 'Country Agent' : 'Trustee'} cannot have a parent` });
      }
      parent = (await pool.query('SELECT * FROM agents WHERE id = $1', [parentAgentId])).rows[0];
      if (!parent || !isValidParentTier(parent.tier, tier)) {
        return res.status(400).json({ error: `parentAgentId must reference a tier above ${tier}` });
      }
    }

    const user = await findUserByIdentifier(req.body?.identifier);
    if (!user) return res.status(404).json({ error: 'No user found with that email, phone, @username or Fareenn ID' });

    const existing = await pool.query('SELECT id FROM agents WHERE user_id = $1', [user.id]);
    if (existing.rows.length) {
      return res.status(409).json({ error: 'This user is already registered as an agent' });
    }

    // Admin-onboarded agents are pre-approved, so capabilities are granted
    // up front too — defaults to the KES-out product only, matching what
    // the self-serve apply form defaults to; admin can pass explicit
    // overrides or adjust later via POST /agents/:id/capabilities.
    const canProvideKes = req.body?.canProvideKes !== false;
    const canProvideUsd = req.body?.canProvideUsd === true;

    const limits = TIER_LIMITS_USD[tier] || {};
    try {
      const inserted = await pool.query(
        `INSERT INTO agents
          (user_id, business_name, agent_code, phone, status, tier, parent_agent_id,
           country_code, region, city, min_float_usd, daily_limit_usd, approved_by, approved_at,
           wants_provide_kes, wants_provide_usd, can_provide_kes, can_provide_usd)
         VALUES ($1,$2,$3,$4,'ACTIVE',$5,$6,$7,$8,$9,$10,$11,$12,now(),$13,$14,$13,$14)
         RETURNING *`,
        [
          user.id, businessName, generateAgentCode(), phone, tier, parent?.id || null,
          countryCode, region, city, limits.minFloatUsd || null, limits.dailyLimitUsd || null, req.userId,
          canProvideKes, canProvideUsd,
        ],
      );
      if (tier === 'TRUSTEE_AGENT') {
        notify.notifyUser(user.id, {
          kind: 'role',
          title: 'You are now a Fareenn Trustee',
          body: 'Fareenn has appointed you as a Trustee Agent. You can now review and approve customers.',
        });
      }
      res.status(201).json({ agent: inserted.rows[0] });
    } catch (err) {
      if (err.code === '23505') {
        return res.status(409).json({ error: `${countryCode} already has a Country Agent` });
      }
      throw err;
    }
  } catch (err) {
    next(err);
  }
});

router.get('/agents', async (req, res, next) => {
  try {
    const status = String(req.query.status || '').trim().toUpperCase();
    const tier = String(req.query.tier || '').trim().toUpperCase();
    const conditions = [];
    const params = [];
    if (status) {
      params.push(status);
      conditions.push(`a.status = $${params.length}`);
    }
    if (tier) {
      params.push(tier);
      conditions.push(`a.tier = $${params.length}`);
    }
    const where = conditions.length ? `WHERE ${conditions.join(' AND ')}` : '';
    const rows = await pool.query(
      `SELECT a.*, u.full_name AS owner_name, u.email AS owner_email, u.phone AS owner_phone,
              p.business_name AS parent_name, p.agent_code AS parent_code
         FROM agents a
         JOIN users u ON u.id = a.user_id
         LEFT JOIN agents p ON p.id = a.parent_agent_id
         ${where}
        ORDER BY a.created_at DESC
        LIMIT 200`,
      params,
    );
    res.json(rows.rows);
  } catch (err) {
    next(err);
  }
});

/** POST /admin/agents/:id/tier — re-tier or re-parent an existing agent (e.g. promote to Super Agent). */
router.post('/agents/:id/tier', async (req, res, next) => {
  try {
    const tier = String(req.body?.tier || '').toUpperCase();
    const parentAgentId = String(req.body?.parentAgentId || '').trim() || null;
    const allowedTiers = [...AGENT_TIERS, 'TRUSTEE_AGENT'];
    if (!allowedTiers.includes(tier)) {
      return res.status(400).json({ error: `tier must be one of ${allowedTiers.join(', ')}` });
    }
    const current = (await pool.query('SELECT tier, user_id FROM agents WHERE id = $1', [req.params.id])).rows[0];
    if (!current) return res.status(404).json({ error: 'Agent not found' });
    // Making — or unmaking — a Trustee is the super-admin's call only.
    if ((tier === 'TRUSTEE_AGENT' || current.tier === 'TRUSTEE_AGENT') && adminOnly(req, res)) return;
    if ((tier === 'COUNTRY_AGENT' || tier === 'TRUSTEE_AGENT') && parentAgentId) {
      return res.status(400).json({ error: 'A Country Agent or Trustee cannot have a parent' });
    }
    if (parentAgentId === req.params.id) {
      return res.status(400).json({ error: 'An agent cannot be its own parent' });
    }
    if (parentAgentId) {
      const parent = (await pool.query('SELECT tier FROM agents WHERE id = $1', [parentAgentId])).rows[0];
      if (!parent) return res.status(404).json({ error: 'parentAgentId not found' });
      if (!isValidParentTier(parent.tier, tier)) {
        return res.status(400).json({ error: `parentAgentId must reference a tier above ${tier}` });
      }
    }

    const rows = await pool.query(
      `UPDATE agents SET tier = $1, parent_agent_id = $2 WHERE id = $3 RETURNING *`,
      [tier, parentAgentId, req.params.id],
    );
    if (rows.rows.length === 0) return res.status(404).json({ error: 'Agent not found' });
    if (tier === 'TRUSTEE_AGENT' && current.tier !== 'TRUSTEE_AGENT') {
      notify.notifyUser(current.user_id, {
        kind: 'role',
        title: 'You are now a Fareenn Trustee',
        body: 'Fareenn has appointed you as a Trustee Agent. You can now review and approve customers.',
      });
    }
    res.json({ agent: rows.rows[0] });
  } catch (err) {
    next(err);
  }
});

/**
 * POST /admin/agents/:id/approve { canProvideKes?, canProvideUsd? } —
 * approving an agent without deciding what they're allowed to sell doesn't
 * make sense, so this always sets can_provide_kes/usd, not just status.
 * Omit either field to default to what the applicant requested
 * (wants_provide_kes/usd); pass it explicitly to override — e.g. approve
 * the agent but decline the USD-provision product they also asked for.
 */
router.post('/agents/:id/approve', async (req, res, next) => {
  try {
    const canProvideKes = req.body?.canProvideKes;
    const canProvideUsd = req.body?.canProvideUsd;
    const rows = await pool.query(
      `UPDATE agents
          SET status = 'ACTIVE', approved_by = $1, approved_at = now(),
              can_provide_kes = COALESCE($2::boolean, wants_provide_kes),
              can_provide_usd = COALESCE($3::boolean, wants_provide_usd)
        WHERE id = $4
        RETURNING *`,
      [req.userId, canProvideKes ?? null, canProvideUsd ?? null, req.params.id],
    );
    if (rows.rows.length === 0) return res.status(404).json({ error: 'Agent not found' });
    const approved = rows.rows[0];
    const owner = (
      await pool.query('SELECT wallet_number FROM users WHERE id = $1', [approved.user_id])
    ).rows[0];
    notify.notifyUser(approved.user_id, {
      title: "You're a Fareenn agent",
      body: `${approved.business_name} is approved. Your agent code is ${approved.agent_code}: share it so customers join with you and you earn commission on their top-ups. Get paid with your Wallet ID ${owner?.wallet_number || ''} and QR code in the Agent screen.`,
      kind: 'agent',
    });
    res.json({ agent: approved });
  } catch (err) {
    next(err);
  }
});

/**
 * POST /admin/agents/:id/capabilities { canProvideKes?, canProvideUsd? } —
 * ongoing product control independent of approval: grant or revoke a
 * specific product on an already-ACTIVE agent (or correct what a
 * one-tap approve granted) without re-running the whole approval flow.
 * Omitted fields are left unchanged.
 */
router.post('/agents/:id/capabilities', async (req, res, next) => {
  try {
    const canProvideKes = req.body?.canProvideKes;
    const canProvideUsd = req.body?.canProvideUsd;
    if (canProvideKes === undefined && canProvideUsd === undefined) {
      return res.status(400).json({ error: 'Pass canProvideKes and/or canProvideUsd' });
    }
    const rows = await pool.query(
      `UPDATE agents
          SET can_provide_kes = COALESCE($1::boolean, can_provide_kes),
              can_provide_usd = COALESCE($2::boolean, can_provide_usd)
        WHERE id = $3
        RETURNING *`,
      [canProvideKes ?? null, canProvideUsd ?? null, req.params.id],
    );
    if (rows.rows.length === 0) return res.status(404).json({ error: 'Agent not found' });
    res.json({ agent: rows.rows[0] });
  } catch (err) {
    next(err);
  }
});

/** Admin can reject any pending application directly — a fallback alongside the
 * sponsor-side POST /agents/applications/:id/reject, e.g. for the bootstrap case
 * where an application had no sponsor to route to. */
router.post('/agents/:id/reject', async (req, res, next) => {
  try {
    const rows = await pool.query(
      `UPDATE agents SET status = 'REJECTED' WHERE id = $1 AND status = 'PENDING_REVIEW' RETURNING *`,
      [req.params.id],
    );
    if (rows.rows.length === 0) {
      return res.status(404).json({ error: 'No matching pending agent found' });
    }
    res.json({ agent: rows.rows[0] });
  } catch (err) {
    next(err);
  }
});

/**
 * POST /admin/agents/:id/fund-float { amount, currency, note } — Fareenn
 * funds an agent's float directly (e.g. after the agent deposited cash at
 * HQ). Super-admin only: it puts new e-money on the platform.
 */
router.post('/agents/:id/fund-float', async (req, res, next) => {
  if (adminOnly(req, res)) return;
  const client = await pool.connect();
  try {
    const currency = String(req.body?.currency || '').toUpperCase();
    if (!accounts.CURRENCIES.includes(currency)) return res.status(400).json({ error: 'currency must be USD or KES' });
    const amount = accounts.cleanAmount(req.body?.amount);
    if (!amount) return res.status(400).json({ error: 'Enter an amount' });
    const note = String(req.body?.note || '').trim().slice(0, 200) || null;
    await client.query('BEGIN');
    const agent = (await client.query('SELECT id, user_id, business_name, agent_code FROM agents WHERE id = $1 FOR UPDATE', [req.params.id])).rows[0];
    if (!agent) {
      await client.query('ROLLBACK');
      return res.status(404).json({ error: 'Agent not found' });
    }
    await accounts.creditAgentFloat(client, agent.id, currency, amount);
    await client.query(
      `INSERT INTO account_transfers (user_id, account, account_ref, direction, currency, amount, note)
       VALUES ($1,'agent_float',$2,'admin_fund',$3,$4,$5)`,
      [req.userId, agent.id, currency, amount, note],
    );
    const amountUsd = compliance.toUsd(amount, currency);
    await ledger.postWithClient(client, agent.user_id, { title: 'Agent float funded by Fareenn', rail: 'Agent account' }, [
      { accountName: 'Fareenn float funding', direction: 'debit', amountUsd, memo: note || agent.agent_code },
      { accountName: 'Agent float', direction: 'credit', amountUsd, memo: agent.agent_code },
    ]);
    const fresh = (await client.query('SELECT float_usd, float_kes FROM agents WHERE id = $1', [agent.id])).rows[0];
    await client.query('COMMIT');
    notify.notifyUser(agent.user_id, {
      kind: 'account',
      title: 'Agent float funded',
      body: `Fareenn added ${currency} ${amount.toFixed(2)} to the float of ${agent.business_name}.`,
    });
    res.json({ float: { USD: Number(fresh.float_usd), KES: Number(fresh.float_kes) } });
  } catch (err) {
    try { await client.query('ROLLBACK'); } catch (_) {/* ignore */}
    next(err);
  } finally {
    client.release();
  }
});

router.post('/agents/:id/deactivate', async (req, res, next) => {
  try {
    const current = (await pool.query('SELECT tier FROM agents WHERE id = $1', [req.params.id])).rows[0];
    if (current?.tier === 'TRUSTEE_AGENT' && adminOnly(req, res)) return;
    const rows = await pool.query(
      `UPDATE agents SET status = 'SUSPENDED' WHERE id = $1 RETURNING *`,
      [req.params.id],
    );
    if (rows.rows.length === 0) return res.status(404).json({ error: 'Agent not found' });
    res.json({ agent: rows.rows[0] });
  } catch (err) {
    next(err);
  }
});

router.get('/agents/:id/commissions', async (req, res, next) => {
  try {
    const rows = await pool.query(
      `SELECT c.*, u.full_name AS related_user_name
         FROM agent_commissions c
         LEFT JOIN users u ON u.id = c.related_user_id
        WHERE c.agent_id = $1
        ORDER BY c.created_at DESC
        LIMIT 100`,
      [req.params.id],
    );
    res.json(rows.rows);
  } catch (err) {
    next(err);
  }
});

/** GET /admin/commissions/summary — commission liability across all agents. */
router.get('/commissions/summary', async (_req, res, next) => {
  try {
    const totals = await pool.query(
      `SELECT COALESCE(SUM(commission_balance), 0)::float AS total_liability_usd,
              COUNT(*) FILTER (WHERE status = 'ACTIVE')::int AS active_agent_count
         FROM agents`,
    );
    const byAgent = await pool.query(
      `SELECT a.id, a.business_name, a.agent_code, a.status, a.commission_balance, a.tier,
              u.full_name AS owner_name, u.email AS owner_email,
              COUNT(c.id)::int AS transaction_count
         FROM agents a
         JOIN users u ON u.id = a.user_id
         LEFT JOIN agent_commissions c ON c.agent_id = a.id
        GROUP BY a.id, u.full_name, u.email
        ORDER BY a.commission_balance DESC
        LIMIT 200`,
    );
    res.json({
      totalLiabilityUsd: totals.rows[0].total_liability_usd,
      activeAgentCount: totals.rows[0].active_agent_count,
      agents: byAgent.rows,
    });
  } catch (err) {
    next(err);
  }
});

/**
 * GET /admin/platform-balance — total custodial balance Fareenn is holding,
 * broken down by customers / agents / merchants. Every balance lives on
 * users.usd_balance/kes_balance regardless of role — agents and merchants
 * are users too, referenced by agents.user_id / merchants.owner_id — so
 * this categorizes by whether the user also owns an agent or merchant
 * profile. grandTotalUsd is computed directly over all users (plus the
 * separate agent commission pool), not by summing the three categories
 * below, since a user who is both an agent and a merchant owner would
 * otherwise be double-counted in a naive sum.
 */
router.get('/platform-balance', async (_req, res, next) => {
  try {
    const [customers, agents, merchants, allUsers, commissions] = await Promise.all([
      pool.query(`
        SELECT COALESCE(SUM(usd_balance),0)::float AS usd,
               COALESCE(SUM(kes_balance),0)::float AS kes,
               COUNT(*)::int AS count
          FROM users
         WHERE id NOT IN (SELECT user_id FROM agents)
           AND id NOT IN (SELECT owner_id FROM merchants)
      `),
      pool.query(`
        SELECT COALESCE(SUM(u.usd_balance),0)::float AS usd,
               COALESCE(SUM(u.kes_balance),0)::float AS kes,
               COALESCE(SUM(a.commission_balance),0)::float AS commission_usd,
               COUNT(DISTINCT u.id)::int AS count
          FROM users u
          JOIN agents a ON a.user_id = u.id
      `),
      pool.query(`
        SELECT COALESCE(SUM(u.usd_balance),0)::float AS usd,
               COALESCE(SUM(u.kes_balance),0)::float AS kes,
               COUNT(DISTINCT u.id)::int AS count
          FROM users u
          JOIN merchants m ON m.owner_id = u.id
      `),
      pool.query(`
        SELECT COALESCE(SUM(usd_balance),0)::float AS usd,
               COALESCE(SUM(kes_balance),0)::float AS kes
          FROM users
      `),
      pool.query(`SELECT COALESCE(SUM(commission_balance),0)::float AS usd FROM agents`),
    ]);
    const toUsd = (row) => row.usd + row.kes / config.kesPerUsd;
    const grandTotalUsd = toUsd(allUsers.rows[0]) + commissions.rows[0].usd;

    res.json({
      referenceRateKesPerUsd: config.kesPerUsd,
      customers: { ...customers.rows[0], totalUsd: toUsd(customers.rows[0]) },
      agents: {
        ...agents.rows[0],
        totalUsd: toUsd(agents.rows[0]) + agents.rows[0].commission_usd,
      },
      merchants: { ...merchants.rows[0], totalUsd: toUsd(merchants.rows[0]) },
      grandTotalUsd,
    });
  } catch (err) {
    next(err);
  }
});

/** POST /admin/merchants — admin directly onboards an existing user as a merchant, pre-approved.
 * Optional agentCode pays that agent the merchant-onboarding commission immediately, since the
 * merchant is created already ACTIVE (no separate approval step to gate it on). */
router.post('/merchants', async (req, res, next) => {
  const client = await pool.connect();
  try {
    const name = String(req.body?.name || '').trim();
    const businessType = String(req.body?.businessType || '').trim() || null;
    const phone = String(req.body?.phone || '').trim() || null;
    if (!name) return res.status(400).json({ error: 'Merchant name is required' });

    const user = await findUserByIdentifier(req.body?.identifier);
    if (!user) return res.status(404).json({ error: 'No user found with that email or phone' });

    const agentCode = String(req.body?.agentCode || '').trim();
    let referringAgent = null;
    if (agentCode) {
      referringAgent = (
        await client.query("SELECT * FROM agents WHERE agent_code = $1 AND status = 'ACTIVE'", [agentCode])
      ).rows[0];
    }

    await client.query('BEGIN');
    const inserted = await client.query(
      `INSERT INTO merchants (owner_id, name, till_number, business_type, phone, status, approved_by, approved_at, referred_by_agent_id)
       VALUES ($1,$2,$3,$4,$5,'ACTIVE',$6,now(),$7)
       RETURNING *`,
      [user.id, name, await uniqueTillNumber(client), businessType, phone, req.userId, referringAgent?.id || null],
    );
    await client.query('COMMIT');
    res.status(201).json({ merchant: inserted.rows[0] });
  } catch (err) {
    try { await client.query('ROLLBACK'); } catch (_) {/* ignore */}
    next(err);
  } finally {
    client.release();
  }
});

/** Approving a merchant pays its referring agent (if any) the merchant-onboarding
 * commission — guarded so a merchant can never pay it out twice on re-approval. */
router.post('/merchants/:id/approve', async (req, res, next) => {
  const client = await pool.connect();
  try {
    await client.query('BEGIN');
    const before = (
      await client.query('SELECT status, referred_by_agent_id FROM merchants WHERE id = $1 FOR UPDATE', [req.params.id])
    ).rows[0];
    if (!before) {
      await client.query('ROLLBACK');
      return res.status(404).json({ error: 'Merchant not found' });
    }

    const rows = await client.query(
      `UPDATE merchants SET status = 'ACTIVE', approved_by = $1, approved_at = now()
        WHERE id = $2
        RETURNING *`,
      [req.userId, req.params.id],
    );


    await client.query('COMMIT');
    const m = rows.rows[0];
    if (m && m.status === 'ACTIVE') {
      notify.notifyUser(m.owner_id, {
        title: 'Your business is approved',
        body: `${m.name} can now receive payments. Your Merchant ID is ${m.merchant_number || m.till_number}: customers scan your QR code or enter it on Pay.`,
        kind: 'merchant',
      });
    }
    res.json({ merchant: rows.rows[0] });
  } catch (err) {
    try { await client.query('ROLLBACK'); } catch (_) {/* ignore */}
    next(err);
  } finally {
    client.release();
  }
});

router.post('/merchants/:id/deactivate', async (req, res, next) => {
  try {
    const rows = await pool.query(
      `UPDATE merchants SET status = 'SUSPENDED' WHERE id = $1 RETURNING *`,
      [req.params.id],
    );
    if (rows.rows.length === 0) return res.status(404).json({ error: 'Merchant not found' });
    res.json({ merchant: rows.rows[0] });
  } catch (err) {
    next(err);
  }
});

/** GET /admin/p2p-transfers — browse wallet-to-wallet transfers, filterable by status. */
router.get('/p2p-transfers', async (req, res, next) => {
  try {
    const status = String(req.query.status || '').trim().toUpperCase();
    const params = [];
    let where = '';
    if (status) {
      where = 'WHERE t.status = $1';
      params.push(status);
    }
    const rows = await pool.query(
      `SELECT t.*, s.full_name AS sender_name, s.email AS sender_email,
              r.full_name AS recipient_name, r.email AS recipient_email
         FROM p2p_transfers t
         JOIN users s ON s.id = t.sender_user_id
         JOIN users r ON r.id = t.recipient_user_id
         ${where}
        ORDER BY t.created_at DESC
        LIMIT 200`,
      params,
    );
    res.json(rows.rows);
  } catch (err) {
    next(err);
  }
});

/**
 * POST /admin/p2p-transfers/:id/reverse { reason } — undoes a completed
 * wallet-to-wallet transfer: moves the money back from recipient to sender
 * and posts a compensating ledger transaction mirroring the original.
 * Blocked if the recipient no longer holds enough balance to reverse
 * cleanly — this never pushes a balance negative.
 */
router.post('/p2p-transfers/:id/reverse', async (req, res, next) => {
  const client = await pool.connect();
  try {
    const reason = String(req.body?.reason || '').trim();
    if (!reason) return res.status(400).json({ error: 'A reversal reason is required' });

    await client.query('BEGIN');
    const transfer = (
      await client.query(
        `SELECT t.*, s.full_name AS sender_name, r.full_name AS recipient_name
           FROM p2p_transfers t
           JOIN users s ON s.id = t.sender_user_id
           JOIN users r ON r.id = t.recipient_user_id
          WHERE t.id = $1
          FOR UPDATE OF t`,
        [req.params.id],
      )
    ).rows[0];
    if (!transfer) {
      await client.query('ROLLBACK');
      return res.status(404).json({ error: 'Transfer not found' });
    }
    if (transfer.status !== 'COMPLETED') {
      await client.query('ROLLBACK');
      return res.status(409).json({ error: `Transfer is already ${transfer.status}` });
    }

    const column = transfer.currency === 'KES' ? 'kes_balance' : 'usd_balance';
    const recipient = (
      await client.query(`SELECT ${column} AS balance FROM users WHERE id = $1 FOR UPDATE`, [
        transfer.recipient_user_id,
      ])
    ).rows[0];
    await client.query('SELECT id FROM users WHERE id = $1 FOR UPDATE', [transfer.sender_user_id]);
    if (Number(recipient.balance) < Number(transfer.amount)) {
      await client.query('ROLLBACK');
      return res.status(400).json({
        error: `Recipient only has ${recipient.balance} ${transfer.currency} left — not enough to reverse ${transfer.amount} ${transfer.currency}`,
      });
    }

    await client.query(`UPDATE users SET ${column} = ${column} - $1 WHERE id = $2`, [
      transfer.amount,
      transfer.recipient_user_id,
    ]);
    await client.query(`UPDATE users SET ${column} = ${column} + $1 WHERE id = $2`, [
      transfer.amount,
      transfer.sender_user_id,
    ]);

    const amountUsd = compliance.toUsd(Number(transfer.amount), transfer.currency);
    await ledger.postWithClient(
      client,
      transfer.sender_user_id,
      { title: `Reversal: refund from ${transfer.recipient_name}`, rail: 'Fareenn P2P reversal' },
      [
        { accountName: 'Wayaki transfer clearing', direction: 'debit', amountUsd, memo: `Reversal of ${transfer.id}` },
        { accountName: `Customer ${transfer.currency} wallet`, direction: 'credit', amountUsd, memo: reason },
      ],
    );
    await ledger.postWithClient(
      client,
      transfer.recipient_user_id,
      { title: 'Reversal: transfer clawed back', rail: 'Fareenn P2P reversal' },
      [
        { accountName: `Customer ${transfer.currency} wallet`, direction: 'debit', amountUsd, memo: reason },
        { accountName: 'Wayaki transfer clearing', direction: 'credit', amountUsd, memo: `Reversal of ${transfer.id}` },
      ],
    );

    const updated = await client.query(
      `UPDATE p2p_transfers
          SET status = 'REVERSED', reversed_at = now(), reversed_by = $1, reversal_reason = $2
        WHERE id = $3
        RETURNING *`,
      [req.userId, reason, transfer.id],
    );
    await client.query('COMMIT');
    res.json({ transfer: updated.rows[0] });
  } catch (err) {
    try { await client.query('ROLLBACK'); } catch (_) {/* ignore */}
    next(err);
  } finally {
    client.release();
  }
});

/** GET /admin/merchant-payments — browse merchant payments, filterable by status. */
router.get('/merchant-payments', async (req, res, next) => {
  try {
    const status = String(req.query.status || '').trim().toUpperCase();
    const params = [];
    let where = '';
    if (status) {
      where = 'WHERE p.status = $1';
      params.push(status);
    }
    const rows = await pool.query(
      `SELECT p.*, m.name AS merchant_name, m.till_number,
              u.full_name AS payer_name, u.email AS payer_email
         FROM merchant_payments p
         JOIN merchants m ON m.id = p.merchant_id
         JOIN users u ON u.id = p.payer_id
         ${where}
        ORDER BY p.created_at DESC
        LIMIT 200`,
      params,
    );
    res.json(rows.rows);
  } catch (err) {
    next(err);
  }
});

/**
 * POST /admin/merchant-payments/:id/reverse { reason } — refunds a
 * completed merchant payment back to the payer. Blocked if the merchant
 * owner no longer holds enough balance to reverse cleanly.
 */
router.post('/merchant-payments/:id/reverse', async (req, res, next) => {
  const client = await pool.connect();
  try {
    const reason = String(req.body?.reason || '').trim();
    if (!reason) return res.status(400).json({ error: 'A reversal reason is required' });

    await client.query('BEGIN');
    const payment = (
      await client.query(
        `SELECT p.*, m.name AS merchant_name, m.owner_id
           FROM merchant_payments p
           JOIN merchants m ON m.id = p.merchant_id
          WHERE p.id = $1
          FOR UPDATE OF p`,
        [req.params.id],
      )
    ).rows[0];
    if (!payment) {
      await client.query('ROLLBACK');
      return res.status(404).json({ error: 'Payment not found' });
    }
    if (payment.status !== 'COMPLETED') {
      await client.query('ROLLBACK');
      return res.status(409).json({ error: `Payment is already ${payment.status}` });
    }

    // Refunds come out of the Business account the sale was paid into.
    if (!(await accounts.debitMerchant(client, payment.merchant_id, payment.currency, Number(payment.amount)))) {
      const bal = (
        await client.query(`SELECT ${accounts.merchantCol(payment.currency)} AS b FROM merchants WHERE id = $1`, [payment.merchant_id])
      ).rows[0];
      await client.query('ROLLBACK');
      return res.status(400).json({
        error: `The business account only has ${bal?.b ?? 0} ${payment.currency} — not enough to reverse ${payment.amount} ${payment.currency}`,
      });
    }
    await accounts.creditWallet(client, payment.payer_id, payment.currency, Number(payment.amount));

    const amountUsd = compliance.toUsd(Number(payment.amount), payment.currency);
    await ledger.postWithClient(
      client,
      payment.owner_id,
      { title: 'Reversal: refund to payer', rail: 'Merchant QR reversal' },
      [
        { accountName: `Customer ${payment.currency} wallet`, direction: 'debit', amountUsd, memo: reason },
        { accountName: 'Merchant settlement clearing', direction: 'credit', amountUsd, memo: `Reversal of ${payment.id}` },
      ],
    );
    await ledger.postWithClient(
      client,
      payment.payer_id,
      { title: `Reversal: refund from ${payment.merchant_name}`, rail: 'Merchant QR reversal' },
      [
        { accountName: 'Merchant settlement clearing', direction: 'debit', amountUsd, memo: `Reversal of ${payment.id}` },
        { accountName: `Customer ${payment.currency} wallet`, direction: 'credit', amountUsd, memo: reason },
      ],
    );

    const updated = await client.query(
      `UPDATE merchant_payments
          SET status = 'REVERSED', reversed_at = now(), reversed_by = $1, reversal_reason = $2
        WHERE id = $3
        RETURNING *`,
      [req.userId, reason, payment.id],
    );
    await client.query('COMMIT');
    res.json({ payment: updated.rows[0] });
  } catch (err) {
    try { await client.query('ROLLBACK'); } catch (_) {/* ignore */}
    next(err);
  } finally {
    client.release();
  }
});

router.get('/remittances', async (_req, res, next) => {
  try {
    const rows = await pool.query(
      `SELECT r.*, s.full_name AS sender_name, s.email AS sender_email,
              rec.full_name AS recipient_name
         FROM remittances r
         JOIN users s ON s.id = r.sender_user_id
         LEFT JOIN users rec ON rec.id = r.recipient_user_id
        ORDER BY r.created_at DESC
        LIMIT 200`,
    );
    res.json(rows.rows);
  } catch (err) {
    next(err);
  }
});

router.get('/virtual-accounts', async (_req, res, next) => {
  try {
    const rows = await pool.query(
      `SELECT a.*, u.full_name, u.email, u.phone
         FROM virtual_accounts a
         JOIN users u ON u.id = a.user_id
        ORDER BY a.created_at DESC
        LIMIT 200`,
    );
    res.json(rows.rows);
  } catch (err) {
    next(err);
  }
});

router.get('/mobile-money', async (req, res, next) => {
  try {
    const status = String(req.query.status || '').trim();
    const params = [];
    const where = status ? 'WHERE m.status = $1' : '';
    if (status) params.push(status);
    const rows = await pool.query(
      `SELECT m.id, m.type, m.rail, m.phone, m.amount_kes, m.reference, m.status,
              m.admin_note, m.created_at, m.updated_at,
              u.full_name, u.email, u.phone AS user_phone
         FROM mobile_money_movements m
         JOIN users u ON u.id = m.user_id
         ${where}
        ORDER BY m.created_at DESC
        LIMIT 200`,
      params,
    );
    res.json(rows.rows);
  } catch (err) {
    next(err);
  }
});

router.post('/mobile-money/:id/approve-deposit', async (req, res, next) => {
  const client = await pool.connect();
  try {
    const note = String(req.body?.note || '').trim();
    await client.query('BEGIN');
    const movement = (
      await client.query(
        `SELECT * FROM mobile_money_movements
          WHERE id = $1 AND type = 'DEPOSIT'
          FOR UPDATE`,
        [req.params.id],
      )
    ).rows[0];
    if (!movement) {
      await client.query('ROLLBACK');
      return res.status(404).json({ error: 'Deposit request not found' });
    }
    if (movement.status !== 'PENDING_ADMIN') {
      await client.query('ROLLBACK');
      return res.status(409).json({ error: `Deposit is already ${movement.status}` });
    }

    await client.query('UPDATE users SET kes_balance = kes_balance + $1 WHERE id = $2', [
      movement.amount_kes,
      movement.user_id,
    ]);
    await client.query(
      `UPDATE mobile_money_movements
          SET status = 'APPROVED', admin_note = $1, approved_by = $2, updated_at = now()
        WHERE id = $3`,
      [note || null, req.userId, movement.id],
    );
    const amountUsd = Number((Number(movement.amount_kes) / config.kesPerUsd).toFixed(2));
    await ledger.postWithClient(
      client,
      movement.user_id,
      { title: `${movement.rail} deposit approved`, rail: movement.rail },
      [
        { accountName: 'Mobile money settlement', direction: 'debit', amountUsd, memo: movement.reference || '' },
        { accountName: 'Customer KES wallet', direction: 'credit', amountUsd, memo: `${movement.amount_kes} KES credited` },
      ],
    );
    await client.query('COMMIT');
    res.json({ approved: true, movementId: movement.id });
  } catch (err) {
    try { await client.query('ROLLBACK'); } catch (_) {/* ignore */}
    next(err);
  } finally {
    client.release();
  }
});

/**
 * Fires a real Paystack Transfer to the withdrawal's M-Pesa number/till
 * instead of the admin paying out manually off-app. Paystack settles
 * asynchronously — this only gets the payout moving (status PROCESSING or,
 * if Paystack's "Confirm transfers before sending" is still on,
 * PENDING_OTP); the transfer.success/failed webhook below moves it to its
 * final state.
 */
router.post('/mobile-money/:id/complete-withdrawal', async (req, res, next) => {
  try {
    const note = String(req.body?.note || '').trim();
    const movement = (
      await pool.query(
        `SELECT m.*, u.full_name
           FROM mobile_money_movements m
           JOIN users u ON u.id = m.user_id
          WHERE m.id = $1 AND m.type = 'WITHDRAWAL' AND m.status = 'PENDING_PAYOUT'`,
        [req.params.id],
      )
    ).rows[0];
    if (!movement) {
      return res.status(404).json({ error: 'Pending withdrawal request not found' });
    }
    const isTill = movement.rail === 'M-Pesa Till';
    if (movement.rail !== 'M-Pesa' && !isTill) {
      return res.status(400).json({
        error: `Automated payout only supports M-Pesa and M-Pesa Till via Paystack — this is a ${movement.rail} withdrawal. Complete it manually and use /cancel to release the hold if it can't be paid out.`,
      });
    }

    const reference = `wd_${String(movement.id).replace(/-/g, '')}_${Date.now()}`;
    let transfer;
    try {
      transfer = isTill
        ? await payoutToTill({
            name: movement.full_name,
            tillNumber: movement.phone,
            amountKes: Number(movement.amount_kes),
            reference,
            reason: `Fareenn ${movement.rail} withdrawal`,
          })
        : await payoutToMpesa({
            name: movement.full_name,
            phone: movement.phone,
            amountKes: Number(movement.amount_kes),
            reference,
            reason: `Fareenn ${movement.rail} withdrawal`,
          });
    } catch (err) {
      return res.status(502).json({ error: `Paystack transfer failed: ${err.message}` });
    }

    const status = transfer.status === 'otp' ? 'PENDING_OTP' : 'PROCESSING';
    await pool.query(
      `UPDATE mobile_money_movements
          SET status = $1, reference = $2, admin_note = $3, approved_by = $4, updated_at = now()
        WHERE id = $5`,
      [status, reference, note || null, req.userId, movement.id],
    );

    res.json({
      initiated: true,
      movementId: movement.id,
      status,
      transferCode: transfer.transfer_code,
      ...(status === 'PENDING_OTP' && {
        warning:
          'Paystack is asking for an OTP confirmation before it will send this. Disable "Confirm transfers before sending" in Paystack Settings > Preferences to automate payouts end-to-end.',
      }),
    });
  } catch (err) {
    next(err);
  }
});

router.post('/mobile-money/:id/cancel', async (req, res, next) => {
  const client = await pool.connect();
  try {
    const note = String(req.body?.note || '').trim();
    await client.query('BEGIN');
    // Refunds the wallet the money came from (USD or KES), not always KES.
    const { movement, refund } = await payouts.cancelHeld(client, req.params.id, req.userId, note);
    await client.query('COMMIT');
    if (movement.type === 'WITHDRAWAL') payouts.notifyCancelled(movement, refund);
    res.json({ cancelled: true, movementId: movement.id, refund });
  } catch (err) {
    try { await client.query('ROLLBACK'); } catch (_) {/* ignore */}
    if (err instanceof payouts.PayoutError) return res.status(err.status).json({ error: err.message });
    next(err);
  } finally {
    client.release();
  }
});

// ── Outstanding payouts (Waafi / M-Pesa sends paid by hand) ─────────────

/**
 * GET /admin/payouts?status=PENDING_PAYOUT|PAID|CANCELLED — customers' sends
 * waiting to be paid by hand (default), or the finished ones. Oldest first
 * while pending so nothing waits too long.
 */
router.get('/payouts', async (req, res, next) => {
  try {
    const status = ['PENDING_PAYOUT', 'PAID', 'CANCELLED'].includes(req.query.status)
      ? req.query.status
      : 'PENDING_PAYOUT';
    const rows = await pool.query(
      `SELECT m.id, m.rail, m.phone, m.status, m.amount_kes, m.source_currency, m.source_amount,
              m.payout_currency, m.payout_amount, m.admin_note, m.paid_at, m.created_at,
              (m.proof_image IS NOT NULL) AS has_proof,
              u.full_name, u.wallet_number, u.email, u.phone AS user_phone
         FROM mobile_money_movements m
         JOIN users u ON u.id = m.user_id
        WHERE m.type = 'WITHDRAWAL' AND m.status = $1
        ORDER BY m.created_at ${status === 'PENDING_PAYOUT' ? 'ASC' : 'DESC'}
        LIMIT 200`,
      [status],
    );
    const totals = await pool.query(
      `SELECT COALESCE(payout_currency, 'KES') AS currency,
              SUM(COALESCE(payout_amount, amount_kes))::float AS amount, COUNT(*)::int AS count
         FROM mobile_money_movements
        WHERE type = 'WITHDRAWAL' AND status = 'PENDING_PAYOUT'
        GROUP BY 1`,
    );
    res.json({ status, payouts: rows.rows, outstanding: totals.rows });
  } catch (err) {
    next(err);
  }
});

/**
 * POST /admin/payouts/:id/paid { note, proofBase64, proofContentType } —
 * after paying the recipient by hand: attach the Waafi/M-Pesa message or a
 * screenshot. The hold becomes final and the customer is notified.
 */
router.post('/payouts/:id/paid', async (req, res, next) => {
  const client = await pool.connect();
  try {
    const note = String(req.body?.note || '').trim().slice(0, 500);
    const proof = payouts.decodeProof(req.body?.proofBase64, req.body?.proofContentType);
    await client.query('BEGIN');
    const movement = await payouts.markPaid(client, req.params.id, req.userId, { note, proof });
    await client.query('COMMIT');
    payouts.notifyPaid(movement);
    res.json({ paid: true, movementId: movement.id });
  } catch (err) {
    try { await client.query('ROLLBACK'); } catch (_) {/* ignore */}
    if (err instanceof payouts.PayoutError) return res.status(err.status).json({ error: err.message });
    next(err);
  } finally {
    client.release();
  }
});

/** POST /admin/payouts/:id/cancel { note } — can't be paid: refund the customer. */
router.post('/payouts/:id/cancel', async (req, res, next) => {
  const client = await pool.connect();
  try {
    const note = String(req.body?.note || '').trim().slice(0, 500);
    await client.query('BEGIN');
    const { movement, refund } = await payouts.cancelHeld(client, req.params.id, req.userId, note);
    await client.query('COMMIT');
    payouts.notifyCancelled(movement, refund);
    res.json({ cancelled: true, movementId: movement.id, refund });
  } catch (err) {
    try { await client.query('ROLLBACK'); } catch (_) {/* ignore */}
    if (err instanceof payouts.PayoutError) return res.status(err.status).json({ error: err.message });
    next(err);
  } finally {
    client.release();
  }
});

/** GET /admin/payouts/:id/proof — the uploaded payment screenshot. */
router.get('/payouts/:id/proof', async (req, res, next) => {
  try {
    const row = (
      await pool.query(
        'SELECT proof_image, proof_content_type FROM mobile_money_movements WHERE id = $1',
        [req.params.id],
      )
    ).rows[0];
    if (!row || !row.proof_image) return res.status(404).json({ error: 'No screenshot' });
    res.set('Content-Type', row.proof_content_type || 'image/jpeg').send(Buffer.from(row.proof_image));
  } catch (err) {
    next(err);
  }
});

// ── Staff roles (super-admin only — not in STAFF_PERMISSIONS) ─────────────

/** GET /admin/staff — everyone holding the admin role or a staff role. */
router.get('/staff', async (_req, res, next) => {
  try {
    const rows = await pool.query(
      `SELECT id, full_name, email, phone, username, wallet_number, role, status, created_at
         FROM users
        WHERE role = 'admin' OR role = ANY($1)
        ORDER BY (role = 'admin') DESC, role, full_name`,
      [STAFF_ROLES],
    );
    res.json(rows.rows);
  } catch (err) {
    next(err);
  }
});

/**
 * POST /admin/users/:id/role { role } — grant or remove a staff role.
 * role: 'operations' | 'support' | 'compliance' | 'customer' (removes it).
 * 'admin' can't be granted here; it's pinned to config.adminEmail.
 */
router.post('/users/:id/role', async (req, res, next) => {
  try {
    if (adminOnly(req, res)) return;
    const role = String(req.body?.role || '').trim().toLowerCase();
    if (![...STAFF_ROLES, 'customer'].includes(role)) {
      return res.status(400).json({ error: `role must be one of ${[...STAFF_ROLES, 'customer'].join(', ')}` });
    }
    const target = (await pool.query('SELECT id, role FROM users WHERE id = $1', [req.params.id])).rows[0];
    if (!target) return res.status(404).json({ error: 'User not found' });
    if (target.role === 'admin') {
      return res.status(400).json({ error: "The super-admin's role can't be changed here" });
    }
    const rows = await pool.query(
      `UPDATE users SET role = $1 WHERE id = $2
        RETURNING id, full_name, email, username, wallet_number, role`,
      [role, req.params.id],
    );
    if (role !== 'customer' && target.role !== role) {
      notify.notifyUser(req.params.id, {
        kind: 'role',
        title: 'New Fareenn staff role',
        body: `You have been given the ${role} role. Open the Admin Portal from your profile.`,
      });
    }
    res.json({ user: rows.rows[0] });
  } catch (err) {
    next(err);
  }
});

// ── Reports ───────────────────────────────────────────────────────────────

function windowDays(value, fallback, max = 365) {
  const n = Number.parseInt(value, 10);
  return Number.isFinite(n) && n > 0 ? Math.min(n, max) : fallback;
}

/**
 * GET /admin/reports/onboarding?days=30 — signup funnel, daily signups and
 * the people who got stuck or failed: OTP never delivered, KYC rejected,
 * profile never completed (24h+), or KYC never submitted (72h+).
 */
router.get('/reports/onboarding', async (req, res, next) => {
  try {
    const days = windowDays(req.query.days, 30);
    const [funnel, daily, failures] = await Promise.all([
      pool.query(
        `SELECT COUNT(*)::int AS signed_up,
                COUNT(*) FILTER (WHERE email_verified)::int AS email_verified,
                COUNT(*) FILTER (WHERE phone_verified)::int AS phone_verified,
                COUNT(*) FILTER (WHERE profile_completed_at IS NOT NULL)::int AS profile_completed,
                COUNT(*) FILTER (WHERE kyc_submitted_at IS NOT NULL)::int AS kyc_submitted,
                COUNT(*) FILTER (WHERE kyc_status = 'PENDING_REVIEW')::int AS kyc_pending,
                COUNT(*) FILTER (WHERE kyc_status = 'APPROVED')::int AS kyc_approved,
                COUNT(*) FILTER (WHERE kyc_status = 'REJECTED')::int AS kyc_rejected
           FROM users
          WHERE created_at >= now() - make_interval(days => $1)`,
        [days],
      ),
      pool.query(
        `SELECT date_trunc('day', created_at)::date AS day,
                COUNT(*)::int AS signups,
                COUNT(*) FILTER (WHERE profile_completed_at IS NOT NULL)::int AS completed
           FROM users
          WHERE created_at >= now() - make_interval(days => $1)
          GROUP BY 1 ORDER BY 1`,
        [days],
      ),
      pool.query(
        `SELECT * FROM (
           (SELECT u.id AS user_id, u.full_name, COALESCE(u.email, o.email) AS email, u.phone,
                   'otp_delivery_failed'::text AS reason, o.failure_reason AS detail, o.created_at AS at
              FROM email_otps o
              LEFT JOIN users u ON u.id = o.user_id
             WHERE o.delivery_status = 'failed' AND o.created_at >= now() - make_interval(days => $1))
           UNION ALL
           (SELECT id, full_name, email, phone, 'kyc_rejected', kyc_reject_reason, COALESCE(kyc_reviewed_at, created_at)
              FROM users
             WHERE kyc_status = 'REJECTED' AND COALESCE(kyc_reviewed_at, created_at) >= now() - make_interval(days => $1))
           UNION ALL
           (SELECT id, full_name, email, phone, 'profile_incomplete', NULL, created_at
              FROM users
             WHERE profile_completed_at IS NULL AND deletion_requested_at IS NULL
               AND created_at < now() - interval '24 hours'
               AND created_at >= now() - make_interval(days => $1))
           UNION ALL
           (SELECT id, full_name, email, phone, 'kyc_not_submitted', NULL, profile_completed_at
              FROM users
             WHERE profile_completed_at IS NOT NULL AND kyc_submitted_at IS NULL
               AND deletion_requested_at IS NULL
               AND profile_completed_at < now() - interval '72 hours'
               AND created_at >= now() - make_interval(days => $1))
         ) f
         ORDER BY at DESC
         LIMIT 300`,
        [days],
      ),
    ]);
    const counts = {};
    for (const row of failures.rows) counts[row.reason] = (counts[row.reason] || 0) + 1;
    res.json({ days, funnel: funnel.rows[0], daily: daily.rows, failureCounts: counts, failures: failures.rows });
  } catch (err) {
    next(err);
  }
});

/** GET /admin/reports/failed-logins?days=7 — failed sign-ins, by reason and repeat offenders. */
router.get('/reports/failed-logins', async (req, res, next) => {
  try {
    const days = windowDays(req.query.days, 7, 90);
    const [events, byReason, repeated] = await Promise.all([
      pool.query(
        `SELECT e.id, e.user_id, e.identifier, e.method, e.failure_reason, e.ip_address,
                e.user_agent, e.created_at, u.full_name, u.email
           FROM login_events e
           LEFT JOIN users u ON u.id = e.user_id
          WHERE e.event_type = 'login_failed' AND e.created_at >= now() - make_interval(days => $1)
          ORDER BY e.created_at DESC
          LIMIT 300`,
        [days],
      ),
      pool.query(
        `SELECT COALESCE(failure_reason, 'unknown') AS reason, COUNT(*)::int AS count
           FROM login_events
          WHERE event_type = 'login_failed' AND created_at >= now() - make_interval(days => $1)
          GROUP BY 1 ORDER BY 2 DESC`,
        [days],
      ),
      pool.query(
        `SELECT COALESCE(identifier, ip_address, 'unknown') AS who, COUNT(*)::int AS count,
                MAX(created_at) AS last_at
           FROM login_events
          WHERE event_type = 'login_failed' AND created_at >= now() - make_interval(days => $1)
          GROUP BY 1 HAVING COUNT(*) >= 3
          ORDER BY 2 DESC
          LIMIT 50`,
        [days],
      ),
    ]);
    res.json({
      days,
      total: byReason.rows.reduce((sum, r) => sum + r.count, 0),
      byReason: byReason.rows,
      repeated: repeated.rows,
      events: events.rows,
    });
  } catch (err) {
    next(err);
  }
});

/**
 * GET /admin/transactions?q=&rail=&status=&days=30 — every posted money
 * movement on the platform (the double-entry ledger records them all),
 * newest first, with the customer and USD amount.
 */
router.get('/transactions', async (req, res, next) => {
  try {
    const days = windowDays(req.query.days, 30);
    const params = [days];
    const conditions = [`t.posted_at >= now() - make_interval(days => $1)`];
    const q = String(req.query.q || '').trim().toLowerCase();
    if (q) {
      params.push(`%${q}%`);
      const i = params.length;
      conditions.push(`(LOWER(u.full_name) LIKE $${i} OR LOWER(u.email) LIKE $${i}
                        OR u.wallet_number LIKE $${i} OR LOWER(t.title) LIKE $${i})`);
    }
    for (const field of ['rail', 'status']) {
      const value = String(req.query[field] || '').trim();
      if (value) {
        params.push(value);
        conditions.push(`t.${field} = $${params.length}`);
      }
    }
    const rows = await pool.query(
      `SELECT t.id, t.title, t.rail, t.status, t.posted_at, t.user_id,
              u.full_name, u.email, u.wallet_number,
              COALESCE(SUM(e.amount_usd) FILTER (WHERE e.direction = 'debit'), 0)::numeric(18,2) AS amount_usd
         FROM ledger_transactions t
         JOIN users u ON u.id = t.user_id
         LEFT JOIN ledger_entries e ON e.transaction_id = t.id
        WHERE ${conditions.join(' AND ')}
        GROUP BY t.id, u.id
        ORDER BY t.posted_at DESC
        LIMIT 300`,
      params,
    );
    const volumeUsd = rows.rows.reduce((sum, r) => sum + Number(r.amount_usd), 0);
    res.json({ days, count: rows.rows.length, volumeUsd: Number(volumeUsd.toFixed(2)), transactions: rows.rows });
  } catch (err) {
    next(err);
  }
});

// ── Support: messages to Fareenn and issue reports ────────────────────────

router.get('/support/tickets', async (req, res, next) => {
  try {
    const status = String(req.query.status || '').trim().toUpperCase();
    const params = [];
    let where = '';
    if (status) {
      params.push(status);
      where = 'WHERE t.status = $1';
    }
    const rows = await pool.query(
      `SELECT t.*, u.full_name, u.email, u.wallet_number,
              (SELECT body FROM support_ticket_messages m WHERE m.ticket_id = t.id
                ORDER BY created_at DESC LIMIT 1) AS last_message
         FROM support_tickets t
         JOIN users u ON u.id = t.user_id
         ${where}
        ORDER BY (t.status = 'OPEN') DESC, t.updated_at DESC
        LIMIT 200`,
      params,
    );
    res.json(rows.rows);
  } catch (err) {
    next(err);
  }
});

router.get('/support/tickets/:id', async (req, res, next) => {
  try {
    const ticket = (
      await pool.query(
        `SELECT t.*, u.full_name, u.email, u.phone, u.wallet_number
           FROM support_tickets t JOIN users u ON u.id = t.user_id
          WHERE t.id = $1`,
        [req.params.id],
      )
    ).rows[0];
    if (!ticket) return res.status(404).json({ error: 'Ticket not found' });
    const messages = await pool.query(
      `SELECT m.id, m.body, m.from_staff, m.created_at, s.full_name AS sender_name
         FROM support_ticket_messages m JOIN users s ON s.id = m.sender_id
        WHERE m.ticket_id = $1 ORDER BY m.created_at`,
      [req.params.id],
    );
    res.json({ ticket, messages: messages.rows });
  } catch (err) {
    next(err);
  }
});

/** POST /admin/support/tickets/:id/reply { body } — answers as "Fareenn". */
router.post('/support/tickets/:id/reply', async (req, res, next) => {
  const client = await pool.connect();
  try {
    const body = String(req.body?.body || '').trim();
    if (!body || body.length > 4000) return res.status(400).json({ error: 'Reply must be 1-4000 characters' });
    await client.query('BEGIN');
    const ticket = (
      await client.query(
        `UPDATE support_tickets SET status = 'ANSWERED', updated_at = now(),
                assigned_to = COALESCE(assigned_to, $2)
          WHERE id = $1 RETURNING *`,
        [req.params.id, req.userId],
      )
    ).rows[0];
    if (!ticket) {
      await client.query('ROLLBACK');
      return res.status(404).json({ error: 'Ticket not found' });
    }
    const message = (
      await client.query(
        `INSERT INTO support_ticket_messages (ticket_id, sender_id, from_staff, body)
         VALUES ($1,$2,TRUE,$3) RETURNING *`,
        [ticket.id, req.userId, body],
      )
    ).rows[0];
    await client.query('COMMIT');
    notify.notifyUser(ticket.user_id, {
      kind: 'support',
      title: 'Fareenn replied',
      body: body.length > 140 ? `${body.slice(0, 137)}...` : body,
      data: { ticketId: ticket.id },
    });
    res.status(201).json({ message });
  } catch (err) {
    try { await client.query('ROLLBACK'); } catch (_) {/* ignore */}
    next(err);
  } finally {
    client.release();
  }
});

router.post('/support/tickets/:id/status', async (req, res, next) => {
  try {
    const status = String(req.body?.status || '').trim().toUpperCase();
    if (!['OPEN', 'ANSWERED', 'CLOSED'].includes(status)) {
      return res.status(400).json({ error: 'status must be OPEN, ANSWERED or CLOSED' });
    }
    const rows = await pool.query(
      `UPDATE support_tickets SET status = $1, updated_at = now() WHERE id = $2 RETURNING *`,
      [status, req.params.id],
    );
    if (rows.rows.length === 0) return res.status(404).json({ error: 'Ticket not found' });
    res.json({ ticket: rows.rows[0] });
  } catch (err) {
    next(err);
  }
});

// ── Fareenn stablecoins (super-admin only: no staff role is listed) ──────
const stablecoins = require('../services/stablecoins');

/** GET /admin/stablecoins — switch, spread, limits, customer holdings. */
router.get('/stablecoins', async (_req, res, next) => {
  try {
    res.json(await stablecoins.adminReport(pool));
  } catch (err) {
    next(err);
  }
});

/**
 * POST /admin/stablecoins/settings { enabled?, spreadPercent?, minUsd?,
 *   dailyLimitUsd?, testersOnly?, testerWallets?: ['0001', …], withdrawalsNeedApproval? }
 */
router.post('/stablecoins/settings', async (req, res, next) => {
  try {
    const settings = await stablecoins.updateSettings(pool, req.userId, req.body || {});
    res.json({ settings });
  } catch (err) {
    if (err instanceof stablecoins.TradeError) return res.status(err.status).json({ error: err.message });
    next(err);
  }
});

const stablecoinChain = require('../services/stablecoinChain');

function stablecoinFail(res, next, err) {
  if (err instanceof stablecoins.TradeError) return res.status(err.status).json({ error: err.message });
  return next(err);
}

/**
 * GET /admin/stablecoins/holders — every customer's own USDT / USDC balance.
 * The real coins sit together on Fareenn's Binance account; this is how
 * much of them belongs to each customer.
 */
router.get('/stablecoins/holders', async (_req, res, next) => {
  try {
    const rows = (
      await pool.query(
        `SELECT u.id, u.full_name, u.wallet_number,
                COALESCE(SUM(b.amount) FILTER (WHERE b.asset = 'USDT'), 0) AS usdt,
                COALESCE(SUM(b.amount) FILTER (WHERE b.asset = 'USDC'), 0) AS usdc
           FROM stablecoin_balances b JOIN users u ON u.id = b.user_id
          GROUP BY u.id HAVING SUM(b.amount) > 0
          ORDER BY SUM(b.amount) DESC LIMIT 500`,
      )
    ).rows;
    res.json({
      holders: rows.map((r) => ({
        userId: r.id, name: r.full_name, walletId: r.wallet_number,
        USDT: Number(r.usdt), USDC: Number(r.usdc),
      })),
    });
  } catch (err) {
    next(err);
  }
});

/** GET /admin/stablecoins/queue — withdrawals to approve, unmatched deposits. */
router.get('/stablecoins/queue', async (_req, res, next) => {
  try {
    await stablecoinChain.syncDeposits(pool, { force: true }).catch((e) => console.warn('[stablecoins] sync:', e.message));
    await stablecoinChain.syncWithdrawals(pool).catch((e) => console.warn('[stablecoins] sync:', e.message));
    res.json(await stablecoinChain.adminQueue(pool));
  } catch (err) {
    stablecoinFail(res, next, err);
  }
});

/** POST /admin/stablecoins/withdrawals/:id/approve — send it through Binance. */
router.post('/stablecoins/withdrawals/:id/approve', async (req, res, next) => {
  try {
    const w = await stablecoinChain.send(pool, req.params.id, req.userId);
    res.json({ withdrawal: w });
  } catch (err) {
    stablecoinFail(res, next, err);
  }
});

/** POST /admin/stablecoins/withdrawals/:id/reject { reason } — coins go back. */
router.post('/stablecoins/withdrawals/:id/reject', async (req, res, next) => {
  try {
    const w = await stablecoinChain.rejectWithdrawal(pool, req.userId, req.params.id, req.body?.reason);
    res.json({ withdrawal: w });
  } catch (err) {
    stablecoinFail(res, next, err);
  }
});

/** POST /admin/stablecoins/deposits/:id/credit { walletId } — credit an unmatched deposit. */
router.post('/stablecoins/deposits/:id/credit', async (req, res, next) => {
  try {
    const r = await stablecoinChain.adminCreditDeposit(pool, req.userId, req.params.id, req.body?.walletId);
    res.json(r);
  } catch (err) {
    stablecoinFail(res, next, err);
  }
});

module.exports = router;
