const express = require('express');
const crypto = require('crypto');
const bcrypt = require('bcryptjs');
const { pool } = require('../db');
const { signToken, requireAuth } = require('../middleware/auth');
const custody = require('../services/custody');
const config = require('../config');
const email = require('../services/email');
const storage = require('../services/storage');
const firebaseAuth = require('../services/firebaseAuth');
const kycReview = require('../services/kycReview');

const router = express.Router();

function normalizeEmail(email) {
  return String(email || '').trim().toLowerCase();
}

function normalizePhone(phone) {
  return String(phone || '').trim();
}

function isEmail(value) {
  return /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(value);
}

function accountNumber(userId) {
  return `WY${String(userId).replace(/-/g, '').slice(0, 12).toUpperCase()}`;
}

/**
 * Records a login/logout event for the admin sessions dashboard. Best-effort
 * — never lets a logging failure block the actual sign-in/out it's
 * recording, so this always runs fire-and-forget from the caller's
 * perspective (no `await` needed, but callers do await it since the insert
 * itself is fast and this keeps errors from becoming unhandled rejections).
 */
async function logLoginEvent(userId, eventType, method, req) {
  try {
    await pool.query(
      `INSERT INTO login_events (user_id, event_type, method, ip_address, user_agent)
       VALUES ($1,$2,$3,$4,$5)`,
      [
        userId,
        eventType,
        method,
        req.headers['x-forwarded-for']?.split(',')[0]?.trim() || req.ip || null,
        req.headers['user-agent'] || null,
      ],
    );
  } catch (_) {
    // Never block a real login/logout over a logging failure.
  }
}

/** Records a failed sign-in for the admin "failed log in" report. Best-effort. */
async function logFailedLogin(userId, identifier, method, reason, req) {
  try {
    await pool.query(
      `INSERT INTO login_events (user_id, event_type, method, ip_address, user_agent, identifier, failure_reason)
       VALUES ($1,'login_failed',$2,$3,$4,$5,$6)`,
      [
        userId || null,
        method,
        req.headers['x-forwarded-for']?.split(',')[0]?.trim() || req.ip || null,
        req.headers['user-agent'] || null,
        identifier ? String(identifier).slice(0, 200) : null,
        reason,
      ],
    );
  } catch (_) {
    // Never block the response over a logging failure.
  }
}

/**
 * Verifies a Telegram Mini App `initData` payload per Telegram's documented
 * algorithm (https://core.telegram.org/bots/webapps#validating-data-received-via-the-mini-app):
 * HMAC-SHA256 the sorted "key=value" pairs (everything but `hash`) using a
 * secret derived from the bot token, and compare. Also rejects stale data
 * (a replayed initData string older than 24h) and returns the parsed
 * Telegram user object on success, or null on any failure.
 */
function verifyTelegramInitData(initData) {
  if (!config.telegramBotToken || !initData) return null;
  try {
    const params = new URLSearchParams(initData);
    const hash = params.get('hash');
    if (!hash) return null;
    params.delete('hash');

    const dataCheckString = Array.from(params.entries())
      .map(([key, value]) => `${key}=${value}`)
      .sort()
      .join('\n');

    const secretKey = crypto
      .createHmac('sha256', 'WebAppData')
      .update(config.telegramBotToken)
      .digest();
    const computedHash = crypto
      .createHmac('sha256', secretKey)
      .update(dataCheckString)
      .digest('hex');

    if (computedHash !== hash) return null;

    const authDate = Number(params.get('auth_date') || '0');
    const ONE_DAY_SECONDS = 24 * 60 * 60;
    if (!authDate || Date.now() / 1000 - authDate > ONE_DAY_SECONDS) return null;

    const userJson = params.get('user');
    if (!userJson) return null;
    const tgUser = JSON.parse(userJson);
    if (!tgUser?.id) return null;
    return tgUser;
  } catch (_) {
    return null;
  }
}

/**
 * Sends the email OTP. Never throws — a Resend/domain failure must not take
 * down signup or login, since the account (or the login attempt) is
 * otherwise valid; callers get back `sent: false` plus the reason and can
 * surface or retry it. Every attempt is persisted either way (delivery_status
 * 'sent' or 'failed') so admin/support can see "this user never actually got
 * a code" instead of it vanishing — previously a failed send left no row at
 * all.
 */
async function createAndSendEmailOtp(userId, cleanEmail, fullName, purpose = 'email_verify') {
  const expiresAt = new Date(Date.now() + config.emailOtpTtlMinutes * 60 * 1000);

  if (!config.resendApiKey) {
    const reason = 'RESEND_API_KEY not configured';
    await pool.query(
      `INSERT INTO email_otps (user_id, email, code_hash, purpose, expires_at, delivery_status, failure_reason)
       VALUES ($1,$2,$3,$4,$5,'failed',$6)`,
      [userId, cleanEmail, '', purpose, expiresAt, reason],
    );
    return { sent: false, warning: reason };
  }

  const code = email.generateOtp();
  try {
    await email.sendEmailOtp({ to: cleanEmail, code, name: fullName });
  } catch (err) {
    const reason = err.message || 'Email delivery failed';
    await pool.query(
      `INSERT INTO email_otps (user_id, email, code_hash, purpose, expires_at, delivery_status, failure_reason)
       VALUES ($1,$2,$3,$4,$5,'failed',$6)`,
      [userId, cleanEmail, email.hashCode(code), purpose, expiresAt, reason],
    );
    return { sent: false, warning: reason };
  }
  await pool.query(
    `INSERT INTO email_otps (user_id, email, code_hash, purpose, expires_at)
     VALUES ($1,$2,$3,$4,$5)`,
    [userId, cleanEmail, email.hashCode(code), purpose, expiresAt],
  );
  return { sent: true, expiresInMinutes: config.emailOtpTtlMinutes };
}

/**
 * POST /auth/signup { fullName, email, phone, password } — password is the
 * primary credential (Apple App Review rejected OTP-only signup/login as
 * the sole auth method); email OTP still runs right after to verify the
 * address, and email-code sign-in remains available as an alternative to
 * the password on /auth/login/request-otp.
 */
router.post('/signup', async (req, res, next) => {
  try {
    const { fullName, email, phone, password } = req.body || {};
    const cleanEmail = normalizeEmail(email);
    const cleanPhone = normalizePhone(phone);
    const cleanPassword = String(password || '');

    if (!fullName || !cleanEmail || !cleanPhone || !cleanPassword) {
      return res.status(400).json({
        error: 'fullName, email, phone and password are required',
      });
    }

    if (!isEmail(cleanEmail)) {
      return res.status(400).json({ error: 'Enter a valid email address' });
    }

    if (cleanPassword.length < 8) {
      return res.status(400).json({ error: 'Password must be at least 8 characters' });
    }

    const existing = await pool.query(
      'SELECT email, phone FROM users WHERE LOWER(email) = LOWER($1) OR phone = $2',
      [cleanEmail, cleanPhone],
    );
    if (existing.rows.length > 0) {
      const row = existing.rows[0];
      const field = row.email && row.email.toLowerCase() === cleanEmail ? 'email' : 'phone';
      return res.status(409).json({ error: `An account with this ${field} already exists` });
    }

    // Agent-assisted onboarding: a valid referral code links the new
    // customer to the agent and pays a flat onboarding commission.
    const agentCode = String(req.body?.agentCode || '').trim();
    let referringAgent = null;
    if (agentCode) {
      referringAgent = (
        await pool.query("SELECT * FROM agents WHERE agent_code = $1 AND status = 'ACTIVE'", [
          agentCode,
        ])
      ).rows[0];
    }

    const passwordHash = await bcrypt.hash(cleanPassword, 10);
    const inserted = await pool.query(
      `INSERT INTO users (full_name, email, phone, password_hash, referred_by_agent_id)
       VALUES ($1,$2,$3,$4,$5) RETURNING id, wallet_index`,
      [String(fullName).trim(), cleanEmail, cleanPhone, passwordHash, referringAgent?.id || null],
    );
    const user = inserted.rows[0];

    // Provision the custodial wallet at signup — the roadmap promise:
    // one signup ⇒ crypto wallet + domestic wallet + bank account.
    const ethAddress = custody.addressFor(user.wallet_index);
    await pool.query('UPDATE users SET eth_address = $1 WHERE id = $2', [ethAddress, user.id]);
    await pool.query(
      `INSERT INTO virtual_accounts (user_id, account_name, account_number, currency)
       VALUES ($1,$2,$3,'USD')
       ON CONFLICT (account_number) DO NOTHING`,
      [user.id, String(fullName).trim(), accountNumber(user.id)],
    );

    const emailVerification = await createAndSendEmailOtp(user.id, cleanEmail, fullName);
    await logLoginEvent(user.id, 'login', 'signup', req);

    res.status(201).json({
      token: signToken(user.id),
      ethAddress,
      emailVerification,
    });
  } catch (err) {
    next(err);
  }
});

/**
 * POST /auth/telegram { initData } — sign in (or silently create an
 * account for) the Telegram user opening this app as a Mini App inside
 * Telegram. `initData` is the raw string Telegram's WebApp JS SDK exposes
 * as `Telegram.WebApp.initData`; it's re-verified here server-side rather
 * than trusted from the client. New accounts get the same wallet + virtual
 * account provisioning as /auth/signup, minus email/phone (which Telegram
 * doesn't hand over) — phone gets a synthetic 'tg:<id>' placeholder since
 * the column is NOT NULL UNIQUE.
 */
router.post('/telegram', async (req, res, next) => {
  try {
    if (!config.telegramBotToken) {
      return res.status(503).json({ error: 'Telegram sign-in is not configured' });
    }

    const tgUser = verifyTelegramInitData(String(req.body?.initData || ''));
    if (!tgUser) {
      return res.status(401).json({ error: 'Invalid or expired Telegram sign-in data' });
    }

    const telegramId = String(tgUser.id);
    const existing = (
      await pool.query(
        'SELECT id, deletion_requested_at, status FROM users WHERE telegram_id = $1',
        [telegramId],
      )
    ).rows[0];

    if (existing) {
      if (existing.deletion_requested_at) {
        return res.status(403).json({ error: 'This account has been deleted' });
      }
      if (existing.status === 'SUSPENDED') {
        return res.status(403).json({ error: 'This account has been suspended. Contact support.' });
      }
      await pool.query(
        'UPDATE users SET telegram_username = $1, telegram_photo_url = $2 WHERE id = $3',
        [tgUser.username || null, tgUser.photo_url || null, existing.id],
      );
      await logLoginEvent(existing.id, 'login', 'telegram', req);
      return res.json({ token: signToken(existing.id), isNewUser: false });
    }

    const fullName =
      [tgUser.first_name, tgUser.last_name].filter(Boolean).join(' ').trim() ||
      `Telegram User ${telegramId}`;
    const syntheticPhone = `tg:${telegramId}`;

    const inserted = await pool.query(
      `INSERT INTO users (full_name, phone, telegram_id, telegram_username, telegram_photo_url)
       VALUES ($1,$2,$3,$4,$5) RETURNING id, wallet_index`,
      [fullName, syntheticPhone, telegramId, tgUser.username || null, tgUser.photo_url || null],
    );
    const user = inserted.rows[0];

    const ethAddress = custody.addressFor(user.wallet_index);
    await pool.query('UPDATE users SET eth_address = $1 WHERE id = $2', [ethAddress, user.id]);
    await pool.query(
      `INSERT INTO virtual_accounts (user_id, account_name, account_number, currency)
       VALUES ($1,$2,$3,'USD')
       ON CONFLICT (account_number) DO NOTHING`,
      [user.id, fullName, accountNumber(user.id)],
    );

    await logLoginEvent(user.id, 'login', 'telegram', req);
    res.status(201).json({ token: signToken(user.id), ethAddress, isNewUser: true });
  } catch (err) {
    next(err);
  }
});

function isPlaceholderPhone(phone) {
  return !phone || phone.startsWith('g:') || phone.startsWith('tg:');
}

/** The onboarding state the app needs after any Firebase provider sign-in. */
/** Apple's "Hide My Email" addresses, which customers don't know or read. */
function isAppleRelayEmail(value) {
  return /@privaterelay\.appleid\.com$/i.test(String(value || '').trim());
}

function onboardingState(row) {
  return {
    // A tester who skipped the identity step (testing mode) counts as done.
    // A phone given on the contact step alone doesn't complete identity.
    profileComplete:
      Boolean(row.profile_completed_at) ||
      (!isPlaceholderPhone(row.phone) && !row.contact_completed_at),
    // Name, mobile number and a real email, asked once after sign-up.
    needsContact: isPlaceholderPhone(row.phone) || isAppleRelayEmail(row.email),
    hasPin: Boolean(row.pin_hash),
    profile: {
      firstName: row.first_name || '',
      lastName: row.last_name || '',
      fullName: row.full_name || '',
      email: isAppleRelayEmail(row.email) ? '' : row.email || '',
      phone: isPlaceholderPhone(row.phone) ? '' : row.phone,
    },
  };
}

/**
 * POST /auth/firebase { idToken } — Apple, Google or email + password
 * sign-in through Firebase
 * Authentication. Serves as both signup and login:
 *   1. a user already linked to this Firebase UID signs straight in;
 *   2. otherwise an existing account with the same verified email
 *      is linked to the UID, so pre-Google users keep their wallet;
 *   3. otherwise a new account is created with a placeholder phone and the
 *      same wallet + virtual-account provisioning as /auth/signup.
 * The response tells the app which onboarding steps are still missing
 * (profile → PIN), so returning users with both done go straight home.
 */
router.post('/firebase', async (req, res, next) => {
  try {
    if (!firebaseAuth.isConfigured()) {
      return res.status(503).json({ error: 'Firebase sign-in is not configured' });
    }

    let claims;
    try {
      claims = await firebaseAuth.verifyIdToken(String(req.body?.idToken || ''));
    } catch (err) {
      if (err instanceof firebaseAuth.FirebaseAuthError) {
        await logFailedLogin(null, null, 'firebase', `invalid_token: ${err.message}`.slice(0, 200), req);
        return res.status(401).json({ error: err.message });
      }
      throw err;
    }

    const signInProvider = claims.firebase?.sign_in_provider;
    const authMethod =
      signInProvider === 'apple.com'
        ? 'apple'
        : signInProvider === 'google.com'
          ? 'google'
          : signInProvider === 'password'
            ? 'email'
            : null;
    if (!authMethod) {
      return res.status(401).json({ error: 'Unsupported sign-in provider' });
    }

    const firebaseUid = claims.sub;
    const cleanEmail = normalizeEmail(claims.email);
    if (!cleanEmail || claims.email_verified !== true) {
      return res.status(400).json({
        error:
          authMethod === 'email'
            ? 'Verify your email address first — open the link we emailed you'
            : 'Your Apple or Google account needs a verified email address',
      });
    }

    const userColumns = `id, full_name, first_name, last_name, email, phone, pin_hash,
                         firebase_uid, deletion_requested_at, status,
                         profile_completed_at, kyc_status, contact_completed_at`;

    let user = (
      await pool.query(`SELECT ${userColumns} FROM users WHERE firebase_uid = $1`, [firebaseUid])
    ).rows[0];

    let isNewUser = false;

    if (!user) {
      const byEmail = (
        await pool.query(
          `SELECT ${userColumns} FROM users WHERE LOWER(email) = LOWER($1)
            ORDER BY created_at ASC LIMIT 1`,
          [cleanEmail],
        )
      ).rows[0];
      if (byEmail && byEmail.firebase_uid && byEmail.firebase_uid !== firebaseUid) {
        return res
          .status(409)
          .json({ error: 'This email is already linked to a different sign-in account' });
      }
      if (byEmail) {
        await pool.query(
          'UPDATE users SET firebase_uid = $1, email_verified = TRUE WHERE id = $2',
          [firebaseUid, byEmail.id],
        );
        user = { ...byEmail, firebase_uid: firebaseUid };
      }
    }

    if (user) {
      if (user.deletion_requested_at) {
        await logFailedLogin(user.id, cleanEmail, authMethod, 'account_deleted', req);
        return res.status(403).json({ error: 'This account has been deleted' });
      }
      if (user.status === 'SUSPENDED') {
        await logFailedLogin(user.id, cleanEmail, authMethod, 'account_suspended', req);
        return res.status(403).json({ error: 'This account has been suspended. Contact support.' });
      }
    } else {
      isNewUser = true;
      const displayName = String(claims.name || '').trim();
      const fullName = displayName || cleanEmail.split('@')[0];
      const [firstName, ...rest] = displayName.split(/\s+/).filter(Boolean);
      const lastName = rest.join(' ');
      const placeholderPhone = `g:${firebaseUid}`;

      const inserted = await pool.query(
        `INSERT INTO users (full_name, first_name, last_name, email, phone, firebase_uid,
                            email_verified, avatar_url)
         VALUES ($1,$2,$3,$4,$5,$6,TRUE,$7)
         RETURNING id, wallet_index`,
        [
          fullName,
          firstName || null,
          lastName || null,
          cleanEmail,
          placeholderPhone,
          firebaseUid,
          claims.picture || null,
        ],
      );
      const created = inserted.rows[0];

      const ethAddress = custody.addressFor(created.wallet_index);
      await pool.query('UPDATE users SET eth_address = $1 WHERE id = $2', [ethAddress, created.id]);
      await pool.query(
        `INSERT INTO virtual_accounts (user_id, account_name, account_number, currency)
         VALUES ($1,$2,$3,'USD')
         ON CONFLICT (account_number) DO NOTHING`,
        [created.id, fullName, accountNumber(created.id)],
      );

      user = {
        id: created.id,
        full_name: fullName,
        first_name: firstName || null,
        last_name: lastName || null,
        email: cleanEmail,
        phone: placeholderPhone,
        pin_hash: null,
      };
    }

    // Auto-approve mode (AUTO_APPROVE_KYC=true): nobody is asked for identity
    // details. New sign-ups, people who never finished the identity step and
    // people still waiting for review are all approved now, and their profile
    // counts as done, so the app goes straight to PIN setup. REJECTED
    // customers stay rejected.
    if (
      config.autoApproveKyc &&
      user.kyc_status !== 'APPROVED' &&
      user.kyc_status !== 'REJECTED'
    ) {
      const client = await pool.connect();
      try {
        await client.query('BEGIN');
        await client.query(
          'UPDATE users SET profile_completed_at = COALESCE(profile_completed_at, now()) WHERE id = $1',
          [user.id],
        );
        await kycReview.autoApprove(client, user.id);
        await client.query('COMMIT');
        user.profile_completed_at = user.profile_completed_at || new Date();
        user.kyc_status = 'APPROVED';
      } catch (err) {
        await client.query('ROLLBACK').catch(() => {});
        console.error('[auth] auto-approve on sign-in failed:', err.message);
      } finally {
        client.release();
      }
    }

    await logLoginEvent(user.id, 'login', authMethod, req);
    res.status(isNewUser ? 201 : 200).json({
      token: signToken(user.id),
      isNewUser,
      ...onboardingState(user),
    });
  } catch (err) {
    next(err);
  }
});

/**
 * POST /auth/profile/skip — testing mode only (config.autoApproveKyc): lets a
 * new customer skip the identity step. Marks the profile done and approves
 * the account so they land straight in the app; they can still add their
 * details later from Profile.
 */
router.post('/profile/skip', requireAuth, async (req, res, next) => {
  if (!config.autoApproveKyc) {
    return res.status(403).json({ error: 'Please complete your identity details to continue' });
  }
  const client = await pool.connect();
  try {
    await client.query('BEGIN');
    await client.query(
      'UPDATE users SET profile_completed_at = COALESCE(profile_completed_at, now()) WHERE id = $1',
      [req.userId],
    );
    await kycReview.autoApprove(client, req.userId);
    await client.query('COMMIT');
    res.json({ skipped: true, kycStatus: 'APPROVED' });
  } catch (err) {
    await client.query('ROLLBACK').catch(() => {});
    next(err);
  } finally {
    client.release();
  }
});

/**
 * POST /auth/contact { firstName, lastName, phone, email } — the step right
 * after a new Apple, Google or email sign-up. Saves the name and mobile
 * number. A different email is not switched over straight away: a code goes
 * to it (the same 'email_change' flow as Profile), and
 * POST /auth/email/change/confirm makes it the account email. Apple's
 * generated relay address is kept aside in apple_relay_email.
 */
router.post('/contact', requireAuth, async (req, res, next) => {
  try {
    const firstName = String(req.body?.firstName || '').trim();
    const lastName = String(req.body?.lastName || '').trim();
    const phone = String(req.body?.phone || '').replace(/[\s\-()]/g, '');
    const newEmail = normalizeEmail(req.body?.email);

    if (!firstName || !lastName) {
      return res.status(400).json({ error: 'Enter your first and last name' });
    }
    if (firstName.length > 50 || lastName.length > 50) {
      return res.status(400).json({ error: 'Names must be 50 characters or fewer' });
    }
    if (!/^\+[1-9]\d{7,14}$/.test(phone)) {
      return res.status(400).json({ error: 'Enter a valid mobile number' });
    }
    if (!isEmail(newEmail)) {
      return res.status(400).json({ error: 'Enter a valid email address' });
    }
    if (isAppleRelayEmail(newEmail)) {
      return res
        .status(400)
        .json({ error: 'Enter your own email, not the one Apple made for you' });
    }

    const user = (
      await pool.query('SELECT email FROM users WHERE id = $1', [req.userId])
    ).rows[0];
    if (!user) return res.status(404).json({ error: 'Account not found' });

    const phoneTaken = await pool.query(
      'SELECT 1 FROM users WHERE phone = $1 AND id != $2',
      [phone, req.userId],
    );
    if (phoneTaken.rows.length > 0) {
      return res.status(409).json({ error: 'An account with this mobile number already exists' });
    }
    const sameEmail = normalizeEmail(user.email) === newEmail;
    if (!sameEmail) {
      const emailTaken = await pool.query(
        'SELECT 1 FROM users WHERE LOWER(email) = $1 AND id != $2',
        [newEmail, req.userId],
      );
      if (emailTaken.rows.length > 0) {
        return res.status(409).json({ error: 'An account with this email already exists' });
      }
    }

    const fullName = `${firstName} ${lastName}`;
    await pool.query(
      `UPDATE users
          SET first_name = $1, last_name = $2, full_name = $3, phone = $4,
              apple_relay_email = CASE WHEN email ~* '@privaterelay\\.appleid\\.com$'
                                       THEN email ELSE apple_relay_email END,
              contact_completed_at = now()
        WHERE id = $5`,
      [firstName, lastName, fullName, phone, req.userId],
    );

    const body = { firstName, lastName, fullName, phone, email: newEmail };
    if (sameEmail) return res.json({ ...body, emailConfirmed: true });

    const sent = await createAndSendEmailOtp(req.userId, newEmail, fullName, 'email_change');
    res.json({
      ...body,
      emailConfirmed: false,
      emailCodeSent: sent.sent,
      ...(sent.sent ? {} : { warning: "We couldn't send the code. Tap Resend." }),
    });
  } catch (err) {
    next(err);
  }
});

/**
 * POST /auth/profile/complete { firstName, lastName, phone } — the profile
 * step right after provider sign-in. Replaces the placeholder phone with the
 * real one (E.164, e.g. +254712345678) and records the name split.
 */
router.post('/profile/complete', requireAuth, async (req, res, next) => {
  const client = await pool.connect();
  try {
    const firstName = String(req.body?.firstName || '').trim();
    const lastName = String(req.body?.lastName || '').trim();
    const phone = String(req.body?.phone || '').replace(/[\s\-()]/g, '');
    const gender = String(req.body?.gender || '').trim().toLowerCase();
    const address = String(req.body?.address || '').trim();
    const idType = String(req.body?.idType || '').trim();
    const idNumber = String(req.body?.idNumber || '').trim();
    const regionCode = String(req.body?.regionCode || '').trim();
    const images = {
      front: { b64: req.body?.idFrontBase64, type: req.body?.idFrontContentType, label: 'the front of your ID' },
      back: { b64: req.body?.idBackBase64, type: req.body?.idBackContentType, label: 'the back of your ID' },
      selfie: { b64: req.body?.selfieBase64, type: req.body?.selfieContentType, label: 'your photo' },
    };

    if (!firstName || !lastName) {
      return res.status(400).json({ error: 'First and last name are required' });
    }
    if (firstName.length > 50 || lastName.length > 50) {
      return res.status(400).json({ error: 'Names must be 50 characters or fewer' });
    }
    if (!/^\+[1-9]\d{7,14}$/.test(phone)) {
      return res
        .status(400)
        .json({ error: 'Enter a valid phone number with country code, e.g. +254712345678' });
    }
    if (!['male', 'female'].includes(gender)) {
      return res.status(400).json({ error: 'Choose your gender' });
    }
    if (address.length < 5 || address.length > 200) {
      return res.status(400).json({ error: 'Enter your home address' });
    }
    if (!['2', '3', '4', '5', '6', '7', '8', '9'].includes(regionCode)) {
      return res.status(400).json({ error: 'Choose your region' });
    }
    if (!['nira_id', 'passport'].includes(idType)) {
      return res.status(400).json({ error: 'Choose NIRA ID or Passport' });
    }
    // The document number is optional: reviewers read it from the photos.
    if (idNumber.length > 40) {
      return res.status(400).json({ error: 'The document number is too long' });
    }
    const decoded = {};
    for (const [key, img] of Object.entries(images)) {
      const type = String(img.type || '').trim();
      if (!['image/jpeg', 'image/png', 'image/webp'].includes(type)) {
        return res.status(400).json({ error: `Add a clear photo of ${img.label}` });
      }
      const buf = Buffer.from(String(img.b64 || ''), 'base64');
      if (buf.length < 1024) {
        return res.status(400).json({ error: `Add a clear photo of ${img.label}` });
      }
      if (buf.length > 1.8 * 1024 * 1024) {
        return res.status(400).json({ error: `The photo of ${img.label} is too large` });
      }
      decoded[key] = { buf, type };
    }

    const taken = await client.query('SELECT id FROM users WHERE phone = $1 AND id != $2', [
      phone,
      req.userId,
    ]);
    if (taken.rows.length > 0) {
      return res.status(409).json({ error: 'An account with this phone number already exists' });
    }

    const fullName = `${firstName} ${lastName}`;
    await client.query('BEGIN');
    await client.query(
      `UPDATE users
          SET first_name = $1, last_name = $2, full_name = $3, phone = $4,
              gender = $5, address = $6, region_code = $7,
              kyc_status = 'PENDING_REVIEW', kyc_submitted_at = now(),
              kyc_reject_reason = NULL, profile_completed_at = now()
        WHERE id = $8`,
      [firstName, lastName, fullName, phone, gender, address, regionCode, req.userId],
    );
    await client.query(
      `INSERT INTO kyc_documents
         (user_id, doc_type, doc_number, image, content_type,
          back_image, back_content_type, selfie_image, selfie_content_type)
       VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9)`,
      [
        req.userId, idType, idNumber,
        decoded.front.buf, decoded.front.type,
        decoded.back.buf, decoded.back.type,
        decoded.selfie.buf, decoded.selfie.type,
      ],
    );
    let kycStatus = 'PENDING_REVIEW';
    if (config.autoApproveKyc) {
      await kycReview.autoApprove(client, req.userId);
      kycStatus = 'APPROVED';
    }
    await client.query('COMMIT');
    res.json({ fullName, firstName, lastName, phone, kycStatus });
  } catch (err) {
    try { await client.query('ROLLBACK'); } catch (_) {/* ignore */}
    next(err);
  } finally {
    client.release();
  }
});

/**
 * POST /auth/agent-code { agentCode } — optional onboarding step: links the
 * customer to the Agent or Trustee Agent who onboarded them, by the agent's
 * short code. Once linked it can't be changed, and the agent earns the
 * onboarding commission once. The link is what later entitles the agent
 * to a share of this customer's fees on banking products and wallet use.
 */
router.post('/agent-code', requireAuth, async (req, res, next) => {
  const client = await pool.connect();
  try {
    const code = String(req.body?.agentCode || '').trim().replace(/^#/, '');
    if (!code) return res.status(400).json({ error: "Enter the agent code or your friend's Wallet ID" });

    await client.query('BEGIN');
    const me = (
      await client.query('SELECT id, referred_by_agent_id, referred_by_user_id FROM users WHERE id = $1 FOR UPDATE', [
        req.userId,
      ])
    ).rows[0];
    if (!me) {
      await client.query('ROLLBACK');
      return res.status(404).json({ error: 'User not found' });
    }
    if (me.referred_by_agent_id || me.referred_by_user_id) {
      await client.query('ROLLBACK');
      return res.status(409).json({ error: 'You have already told us who introduced you' });
    }
    // A friend's Wallet ID (0001) instead of an agent code.
    if (/^\d{1,6}$/.test(code)) {
      const walletNumber = code.length < 4 ? code.padStart(4, '0') : code;
      const friend = (
        await client.query('SELECT id, full_name, wallet_number FROM users WHERE wallet_number = $1', [walletNumber])
      ).rows[0];
      if (!friend) {
        await client.query('ROLLBACK');
        return res.status(404).json({ error: 'No Fareenn user has that Wallet ID' });
      }
      if (friend.id === req.userId) {
        await client.query('ROLLBACK');
        return res.status(400).json({ error: "You can't use your own Wallet ID" });
      }
      // If the friend is an active agent, link the agent so it counts there.
      const friendAgent = (
        await client.query("SELECT * FROM agents WHERE user_id = $1 AND status = 'ACTIVE'", [friend.id])
      ).rows[0];
      if (friendAgent) {
        await client.query(
          'UPDATE users SET referred_by_agent_id = $1, agent_linked_at = now() WHERE id = $2',
          [friendAgent.id, req.userId],
        );
      } else {
        await client.query(
          'UPDATE users SET referred_by_user_id = $1, agent_linked_at = now() WHERE id = $2',
          [friend.id, req.userId],
        );
      }
      await client.query('COMMIT');
      return res.json({
        agentName: friendAgent ? friendAgent.business_name : friend.full_name,
        agentCode: friendAgent ? friendAgent.agent_code : null,
        walletId: friend.wallet_number,
        isFriend: !friendAgent,
      });
    }
    const agent = (
      await client.query(
        "SELECT * FROM agents WHERE UPPER(agent_code) = UPPER($1) AND status = 'ACTIVE'",
        [code],
      )
    ).rows[0];
    if (!agent) {
      await client.query('ROLLBACK');
      return res.status(404).json({ error: "We couldn't find an active agent with that code" });
    }
    if (agent.user_id === req.userId) {
      await client.query('ROLLBACK');
      return res.status(400).json({ error: "You can't use your own agent code" });
    }
    await client.query(
      'UPDATE users SET referred_by_agent_id = $1, agent_linked_at = now() WHERE id = $2',
      [agent.id, req.userId],
    );
    // Agents earn 1.5% of their customers' top-ups (see commission.js);
    // there is no sign-up bonus.
    await client.query('COMMIT');
    res.json({ agentName: agent.business_name, agentCode: agent.agent_code, tier: agent.tier });
  } catch (err) {
    try { await client.query('ROLLBACK'); } catch (_) {/* ignore */}
    next(err);
  } finally {
    client.release();
  }
});

/**
 * POST /auth/agent-code/skip — "Skip for now" on the agent-code prompt.
 * The app asks again after a day (see agent_prompt_skipped_at in /auth/me).
 */
router.post('/agent-code/skip', requireAuth, async (req, res, next) => {
  try {
    await pool.query('UPDATE users SET agent_prompt_skipped_at = now() WHERE id = $1', [req.userId]);
    res.json({ skipped: true });
  } catch (err) {
    next(err);
  }
});

/**
 * POST /auth/login { email, password } — primary sign-in method now that
 * every new account sets a password at signup. Accounts created before
 * password signup existed have no password_hash and always reject here;
 * /auth/login/request-otp remains available as an alternative for them
 * (and for anyone who prefers a one-time code).
 */
router.post('/login', async (req, res, next) => {
  try {
    const { email, password } = req.body || {};
    const cleanEmail = normalizeEmail(email);
    const result = await pool.query(
      'SELECT id, password_hash, deletion_requested_at, status FROM users WHERE LOWER(email) = LOWER($1)',
      [cleanEmail],
    );
    const found = result.rows[0];
    if (!found || !found.password_hash) {
      await logFailedLogin(found?.id, cleanEmail, 'password', found ? 'no_password_set' : 'unknown_account', req);
      return res.status(401).json({ error: 'Incorrect email or password' });
    }
    if (found.deletion_requested_at) {
      await logFailedLogin(found.id, cleanEmail, 'password', 'account_deleted', req);
      return res.status(403).json({ error: 'This account has been deleted' });
    }
    if (found.status === 'SUSPENDED') {
      await logFailedLogin(found.id, cleanEmail, 'password', 'account_suspended', req);
      return res.status(403).json({ error: 'This account has been suspended. Contact support.' });
    }
    const ok = await bcrypt.compare(String(password || ''), found.password_hash);
    if (!ok) {
      await logFailedLogin(found.id, cleanEmail, 'password', 'wrong_password', req);
      return res.status(401).json({ error: 'Incorrect email or password' });
    }
    await logLoginEvent(result.rows[0].id, 'login', 'password', req);
    res.json({ token: signToken(result.rows[0].id) });
  } catch (err) {
    next(err);
  }
});

/** POST /auth/login/request-otp { email } — sends a 4-digit sign-in code. */
router.post('/login/request-otp', async (req, res, next) => {
  try {
    const cleanEmail = normalizeEmail(req.body?.email);
    if (!isEmail(cleanEmail)) {
      return res.status(400).json({ error: 'Enter a valid email address' });
    }

    const user = (
      await pool.query(
        'SELECT id, full_name, deletion_requested_at, status FROM users WHERE LOWER(email) = LOWER($1)',
        [cleanEmail],
      )
    ).rows[0];
    if (!user) {
      return res.status(404).json({ error: 'No account found with this email' });
    }
    if (user.deletion_requested_at) {
      return res.status(403).json({ error: 'This account has been deleted' });
    }
    if (user.status === 'SUSPENDED') {
      return res.status(403).json({ error: 'This account has been suspended. Contact support.' });
    }

    const result = await createAndSendEmailOtp(user.id, cleanEmail, user.full_name, 'login');
    if (!result.sent) return res.status(503).json(result);
    res.json(result);
  } catch (err) {
    next(err);
  }
});

/** POST /auth/login/verify-otp { email, code } — exchanges a sign-in code for a session. */
router.post('/login/verify-otp', async (req, res, next) => {
  const client = await pool.connect();
  try {
    const cleanEmail = normalizeEmail(req.body?.email);
    const code = String(req.body?.code || '').trim();
    if (!isEmail(cleanEmail) || !/^\d{4}$/.test(code)) {
      return res.status(400).json({ error: 'Enter the email and 4-digit code' });
    }

    await client.query('BEGIN');
    const user = (
      await client.query(
        'SELECT id, deletion_requested_at, status FROM users WHERE LOWER(email) = LOWER($1) FOR UPDATE',
        [cleanEmail],
      )
    ).rows[0];
    if (!user) {
      await client.query('ROLLBACK');
      await logFailedLogin(null, cleanEmail, 'otp', 'unknown_account', req);
      return res.status(404).json({ error: 'No account found with this email' });
    }
    if (user.deletion_requested_at) {
      await client.query('ROLLBACK');
      await logFailedLogin(user.id, cleanEmail, 'otp', 'account_deleted', req);
      return res.status(403).json({ error: 'This account has been deleted' });
    }
    if (user.status === 'SUSPENDED') {
      await client.query('ROLLBACK');
      await logFailedLogin(user.id, cleanEmail, 'otp', 'account_suspended', req);
      return res.status(403).json({ error: 'This account has been suspended. Contact support.' });
    }

    const otp = (
      await client.query(
        `SELECT id, code_hash, attempts, expires_at
           FROM email_otps
          WHERE user_id = $1
            AND LOWER(email) = LOWER($2)
            AND purpose = 'login'
            AND consumed_at IS NULL
            AND delivery_status = 'sent'
          ORDER BY created_at DESC
          LIMIT 1
          FOR UPDATE`,
        [user.id, cleanEmail],
      )
    ).rows[0];
    if (!otp) {
      await client.query('ROLLBACK');
      await logFailedLogin(user.id, cleanEmail, 'otp', 'no_active_code', req);
      return res.status(404).json({ error: 'No active code. Request a new one.' });
    }
    if (new Date(otp.expires_at).getTime() < Date.now()) {
      await client.query('ROLLBACK');
      await logFailedLogin(user.id, cleanEmail, 'otp', 'code_expired', req);
      return res.status(410).json({ error: 'Code has expired. Request a new one.' });
    }
    if (Number(otp.attempts) >= 5) {
      await client.query('ROLLBACK');
      await logFailedLogin(user.id, cleanEmail, 'otp', 'too_many_attempts', req);
      return res.status(429).json({ error: 'Too many attempts. Request a new code.' });
    }

    const ok = email.hashCode(code) === otp.code_hash;
    if (!ok) {
      await client.query('UPDATE email_otps SET attempts = attempts + 1 WHERE id = $1', [otp.id]);
      await client.query('COMMIT');
      await logFailedLogin(user.id, cleanEmail, 'otp', 'wrong_code', req);
      return res.status(400).json({ error: 'Incorrect code' });
    }

    await client.query('UPDATE email_otps SET consumed_at = now() WHERE id = $1', [otp.id]);
    await client.query('UPDATE users SET email_verified = TRUE WHERE id = $1', [user.id]);
    await client.query('COMMIT');
    await logLoginEvent(user.id, 'login', 'otp', req);
    res.json({ token: signToken(user.id) });
  } catch (err) {
    try { await client.query('ROLLBACK'); } catch (_) {/* ignore */}
    next(err);
  } finally {
    client.release();
  }
});

/** POST /auth/verify-phone { code } — sandbox: any 4 digits pass. */
router.post('/verify-phone', requireAuth, async (req, res, next) => {
  try {
    const { code } = req.body || {};
    if (!/^\d{4}$/.test(String(code || ''))) {
      return res.status(400).json({ error: 'Enter the 4-digit code' });
    }
    await pool.query('UPDATE users SET phone_verified = TRUE WHERE id = $1', [req.userId]);
    res.json({ verified: true });
  } catch (err) {
    next(err);
  }
});

/** POST /auth/request-email-otp - sends a 4-digit email verification code. */
router.post('/request-email-otp', requireAuth, async (req, res, next) => {
  try {
    const user = (
      await pool.query('SELECT id, full_name, email, email_verified FROM users WHERE id = $1', [
        req.userId,
      ])
    ).rows[0];
    if (!user) return res.status(404).json({ error: 'User not found' });
    if (user.email_verified) return res.json({ sent: false, verified: true });

    const result = await createAndSendEmailOtp(user.id, user.email, user.full_name);
    if (!result.sent) return res.status(503).json(result);
    res.json(result);
  } catch (err) {
    next(err);
  }
});

/** POST /auth/verify-email { code } - verifies the latest unconsumed email OTP. */
router.post('/verify-email', requireAuth, async (req, res, next) => {
  const client = await pool.connect();
  try {
    const code = String(req.body?.code || '').trim();
    if (!/^\d{4}$/.test(code)) {
      return res.status(400).json({ error: 'Enter the 4-digit email code' });
    }

    await client.query('BEGIN');
    const user = (
      await client.query('SELECT id, email FROM users WHERE id = $1 FOR UPDATE', [req.userId])
    ).rows[0];
    if (!user) {
      await client.query('ROLLBACK');
      return res.status(404).json({ error: 'User not found' });
    }

    const otp = (
      await client.query(
        `SELECT id, code_hash, attempts, expires_at
           FROM email_otps
          WHERE user_id = $1
            AND LOWER(email) = LOWER($2)
            AND purpose = 'email_verify'
            AND consumed_at IS NULL
            AND delivery_status = 'sent'
          ORDER BY created_at DESC
          LIMIT 1
          FOR UPDATE`,
        [req.userId, user.email],
      )
    ).rows[0];
    if (!otp) {
      await client.query('ROLLBACK');
      return res.status(404).json({ error: 'No active email code. Request a new one.' });
    }
    if (new Date(otp.expires_at).getTime() < Date.now()) {
      await client.query('ROLLBACK');
      return res.status(410).json({ error: 'Email code has expired' });
    }
    if (Number(otp.attempts) >= 5) {
      await client.query('ROLLBACK');
      return res.status(429).json({ error: 'Too many attempts. Request a new code.' });
    }

    const ok = email.hashCode(code) === otp.code_hash;
    if (!ok) {
      await client.query('UPDATE email_otps SET attempts = attempts + 1 WHERE id = $1', [otp.id]);
      await client.query('COMMIT');
      return res.status(400).json({ error: 'Incorrect email code' });
    }

    await client.query('UPDATE email_otps SET consumed_at = now() WHERE id = $1', [otp.id]);
    await client.query('UPDATE users SET email_verified = TRUE WHERE id = $1', [req.userId]);
    await client.query('COMMIT');
    res.json({ verified: true });
  } catch (err) {
    try { await client.query('ROLLBACK'); } catch (_) {/* ignore */}
    next(err);
  } finally {
    client.release();
  }
});

/** POST /auth/kyc — sandbox approval; raises tier immediately. */
router.post('/kyc', requireAuth, async (req, res, next) => {
  try {
    await pool.query('UPDATE users SET kyc_tier = 2 WHERE id = $1', [req.userId]);
    res.json({ kycTier: 2 });
  } catch (err) {
    next(err);
  }
});

/**
 * POST /auth/logout — records a logout event for the admin sessions
 * dashboard. JWTs aren't revoked server-side (this app has no token
 * blocklist), so this is purely an audit signal, not what actually ends the
 * session — the client discarding its token (AuthService.signOut()) is what
 * does that.
 */
router.post('/logout', requireAuth, async (req, res, next) => {
  try {
    await logLoginEvent(req.userId, 'logout', 'app', req);
    res.json({ loggedOut: true });
  } catch (err) {
    next(err);
  }
});

/** GET /auth/me */
router.get('/me', requireAuth, async (req, res, next) => {
  try {
    const result = await pool.query(
      `SELECT id, full_name, email, phone, kyc_tier, phone_verified, eth_address,
              usd_balance, kes_balance, role, email_verified, created_at,
              username, wallet_id_type, avatar_url, notify_push, notify_email,
              wallet_number, kyc_status, kyc_reject_reason, region_code,
              (pin_hash IS NOT NULL) AS has_pin,
              (password_hash IS NOT NULL) AS has_password,
              (referred_by_agent_id IS NOT NULL OR referred_by_user_id IS NOT NULL) AS has_agent,
              COALESCE(
                (SELECT business_name FROM agents WHERE id = users.referred_by_agent_id),
                (SELECT full_name FROM users r WHERE r.id = users.referred_by_user_id)
              ) AS agent_name,
              (SELECT agent_code FROM agents WHERE id = users.referred_by_agent_id) AS agent_code,
              (SELECT status FROM agents WHERE user_id = users.id) AS my_agent_status,
              (SELECT agent_code FROM agents WHERE user_id = users.id) AS my_agent_code,
              agent_prompt_skipped_at
         FROM users WHERE id = $1`,
      [req.userId],
    );
    if (result.rows.length === 0) return res.status(404).json({ error: 'User not found' });
    res.json(result.rows[0]);
  } catch (err) {
    next(err);
  }
});

/**
 * PATCH /auth/profile { fullName } — updates the display name only. No
 * re-verification needed since it isn't a login credential or lookup key.
 */
router.patch('/profile', requireAuth, async (req, res, next) => {
  try {
    const fullName = String(req.body?.fullName || '').trim();
    if (!fullName) {
      return res.status(400).json({ error: 'Full name is required' });
    }
    await pool.query('UPDATE users SET full_name = $1 WHERE id = $2', [fullName, req.userId]);
    res.json({ fullName });
  } catch (err) {
    next(err);
  }
});

/**
 * POST /auth/notification-prefs { push, email } — syncs which channels
 * services/notify.js is allowed to actually use for this user. Previously
 * these were local-only toggles the backend never saw, so a real
 * notification had no way to respect a user turning one off.
 */
router.post('/notification-prefs', requireAuth, async (req, res, next) => {
  try {
    const push = req.body?.push !== false;
    const emailEnabled = req.body?.email === true;
    await pool.query(
      'UPDATE users SET notify_push = $1, notify_email = $2 WHERE id = $3',
      [push, emailEnabled, req.userId],
    );
    res.json({ push, email: emailEnabled });
  } catch (err) {
    next(err);
  }
});

/**
 * POST /auth/avatar { imageBase64, contentType } — uploads a profile photo
 * to GCS (services/storage.js validates size/type) and stores its public
 * URL. `imageBase64` is the raw base64 payload — callers must strip any
 * `data:image/...;base64,` prefix before sending.
 */
router.post('/avatar', requireAuth, async (req, res, next) => {
  try {
    const imageBase64 = String(req.body?.imageBase64 || '');
    const contentType = String(req.body?.contentType || '');
    if (!imageBase64 || !contentType) {
      return res.status(400).json({ error: 'imageBase64 and contentType are required' });
    }
    const url = await storage.uploadAvatar(req.userId, imageBase64, contentType);
    await pool.query('UPDATE users SET avatar_url = $1 WHERE id = $2', [url, req.userId]);
    res.json({ avatarUrl: url });
  } catch (err) {
    if (err.message?.includes('must be') || err.message?.includes('Empty')) {
      return res.status(400).json({ error: err.message });
    }
    next(err);
  }
});

/**
 * POST /auth/email/change { newEmail } — starts an email change: sends a
 * code to the *new* address (purpose 'email_change') rather than switching
 * immediately, so the account can't be pointed at an email the user
 * doesn't actually control. The old email keeps working until confirmed.
 */
router.post('/email/change', requireAuth, async (req, res, next) => {
  try {
    const newEmail = normalizeEmail(req.body?.newEmail);
    if (!isEmail(newEmail)) {
      return res.status(400).json({ error: 'Enter a valid email address' });
    }
    const existing = await pool.query(
      'SELECT id FROM users WHERE LOWER(email) = $1 AND id != $2',
      [newEmail, req.userId],
    );
    if (existing.rows.length > 0) {
      return res.status(409).json({ error: 'An account with this email already exists' });
    }
    const user = (
      await pool.query('SELECT full_name FROM users WHERE id = $1', [req.userId])
    ).rows[0];
    const result = await createAndSendEmailOtp(req.userId, newEmail, user.full_name, 'email_change');
    if (!result.sent) return res.status(503).json(result);
    res.json(result);
  } catch (err) {
    next(err);
  }
});

/**
 * POST /auth/email/change/confirm { code } — verifies the code sent to the
 * pending new email (matched by purpose='email_change', not by the old
 * email still on the account) and, on success, switches users.email over.
 */
router.post('/email/change/confirm', requireAuth, async (req, res, next) => {
  try {
    const code = String(req.body?.code || '').trim();
    const otp = (
      await pool.query(
        `SELECT id, email, code_hash, attempts, expires_at
           FROM email_otps
          WHERE user_id = $1
            AND purpose = 'email_change'
            AND consumed_at IS NULL
            AND delivery_status = 'sent'
          ORDER BY created_at DESC
          LIMIT 1`,
        [req.userId],
      )
    ).rows[0];
    if (!otp) return res.status(404).json({ error: 'No pending email change. Start again.' });
    if (new Date(otp.expires_at).getTime() < Date.now()) {
      return res.status(410).json({ error: 'Code has expired. Start again.' });
    }
    if (Number(otp.attempts) >= 5) {
      return res.status(429).json({ error: 'Too many attempts. Start again.' });
    }
    if (email.hashCode(code) !== otp.code_hash) {
      await pool.query('UPDATE email_otps SET attempts = attempts + 1 WHERE id = $1', [otp.id]);
      return res.status(400).json({ error: 'Incorrect code' });
    }

    await pool.query('UPDATE email_otps SET consumed_at = now() WHERE id = $1', [otp.id]);
    await pool.query(
      'UPDATE users SET email = $1, email_verified = TRUE WHERE id = $2',
      [otp.email, req.userId],
    );
    res.json({ email: otp.email });
  } catch (err) {
    next(err);
  }
});

/**
 * POST /auth/password/change { currentPassword?, newPassword } — sets or
 * changes the login password. `currentPassword` is required only when one
 * is already set (accounts created via Telegram/OTP-only may have none).
 */
router.post('/password/change', requireAuth, async (req, res, next) => {
  try {
    const newPassword = String(req.body?.newPassword || '');
    const currentPassword = String(req.body?.currentPassword || '');
    if (newPassword.length < 8) {
      return res.status(400).json({ error: 'Password must be at least 8 characters' });
    }

    const existing = (
      await pool.query('SELECT password_hash FROM users WHERE id = $1', [req.userId])
    ).rows[0];
    if (existing?.password_hash) {
      const ok = currentPassword && (await bcrypt.compare(currentPassword, existing.password_hash));
      if (!ok) return res.status(401).json({ error: 'Current password is incorrect' });
    }

    const hash = await bcrypt.hash(newPassword, 10);
    await pool.query('UPDATE users SET password_hash = $1 WHERE id = $2', [hash, req.userId]);
    res.json({ set: true });
  } catch (err) {
    next(err);
  }
});

/**
 * POST /auth/delete-account — user-initiated deletion (App Store Guideline
 * 5.1.1(v): must be reachable in-app, not only via emailing support). Blocks
 * the account from signing in again immediately; financial/KYC records are
 * retained for the compliance period described in the privacy policy rather
 * than hard-deleted on the spot.
 */
router.post('/delete-account', requireAuth, async (req, res, next) => {
  try {
    await pool.query('UPDATE users SET deletion_requested_at = now() WHERE id = $1', [
      req.userId,
    ]);
    res.json({ requested: true });
  } catch (err) {
    next(err);
  }
});

/**
 * POST /auth/pin — set the 4-digit transaction PIN checked before a
 * transfer goes through. If a PIN already exists, the caller must supply
 * the current one to change it; first-time set needs no `currentPin`.
 */
router.post('/pin', requireAuth, async (req, res, next) => {
  try {
    const pin = String(req.body?.pin || '').trim();
    const currentPin = String(req.body?.currentPin || '').trim();
    if (!/^\d{4}$/.test(pin)) {
      return res.status(400).json({ error: 'PIN must be exactly 4 digits' });
    }

    const existing = (
      await pool.query('SELECT pin_hash FROM users WHERE id = $1', [req.userId])
    ).rows[0];
    if (existing?.pin_hash) {
      const ok = currentPin && (await bcrypt.compare(currentPin, existing.pin_hash));
      if (!ok) return res.status(401).json({ error: 'Current PIN is incorrect' });
    }

    const hash = await bcrypt.hash(pin, 10);
    await pool.query('UPDATE users SET pin_hash = $1 WHERE id = $2', [hash, req.userId]);
    res.json({ set: true });
  } catch (err) {
    next(err);
  }
});

/** POST /auth/pin/verify — check a PIN against the stored hash. */
router.post('/pin/verify', requireAuth, async (req, res, next) => {
  try {
    const pin = String(req.body?.pin || '').trim();
    const user = (
      await pool.query('SELECT pin_hash FROM users WHERE id = $1', [req.userId])
    ).rows[0];
    if (!user?.pin_hash) return res.json({ verified: false, hasPin: false });

    const verified = await bcrypt.compare(pin, user.pin_hash);
    res.json({ verified, hasPin: true });
  } catch (err) {
    next(err);
  }
});

const USERNAME_PATTERN = /^[a-z0-9_]{3,20}$/;

/**
 * GET /auth/wallet-id/check-username?value=foo — live availability check
 * used by the Wallet ID setup screen while the user is typing.
 */
router.get('/wallet-id/check-username', requireAuth, async (req, res, next) => {
  try {
    const value = String(req.query?.value || '').trim().toLowerCase();
    if (!USERNAME_PATTERN.test(value)) {
      return res.json({ available: false, reason: '3-20 characters: letters, numbers, underscore' });
    }
    const existing = await pool.query(
      'SELECT id FROM users WHERE LOWER(username) = $1 AND id != $2',
      [value, req.userId],
    );
    res.json({ available: existing.rows.length === 0 });
  } catch (err) {
    next(err);
  }
});

/**
 * POST /auth/wallet-id { type, username? } — sets which identifier (phone,
 * email, or a custom handle) this user hands out to receive money. `type`
 * 'username' requires `username` and claims it (case-insensitive unique).
 */
router.post('/wallet-id', requireAuth, async (req, res, next) => {
  try {
    const type = String(req.body?.type || '').trim().toLowerCase();
    if (!['phone', 'email', 'username'].includes(type)) {
      return res.status(400).json({ error: 'type must be phone, email or username' });
    }

    if (type === 'username') {
      const username = String(req.body?.username || '').trim().toLowerCase();
      if (!USERNAME_PATTERN.test(username)) {
        return res.status(400).json({
          error: 'Username must be 3-20 characters: letters, numbers, underscore',
        });
      }
      const existing = await pool.query(
        'SELECT id FROM users WHERE LOWER(username) = $1 AND id != $2',
        [username, req.userId],
      );
      if (existing.rows.length > 0) {
        return res.status(409).json({ error: 'That username is taken' });
      }
      await pool.query(
        'UPDATE users SET username = $1, wallet_id_type = $2 WHERE id = $3',
        [username, type, req.userId],
      );
    } else {
      await pool.query('UPDATE users SET wallet_id_type = $1 WHERE id = $2', [type, req.userId]);
    }

    res.json({ set: true, type });
  } catch (err) {
    next(err);
  }
});

module.exports = router;
