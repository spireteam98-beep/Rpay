const crypto = require('crypto');
const config = require('../config');
const { pool } = require('../db');

/**
 * Phone push notifications through Firebase Cloud Messaging (HTTP v1 API).
 *
 * Needs one environment variable on the server:
 *   FIREBASE_SERVICE_ACCOUNT — the Firebase service-account key JSON (the
 *   whole file's contents, or the same JSON base64-encoded).
 * The project id is taken from that JSON (or FIREBASE_PROJECT_ID).
 *
 * iPhone pushes also carry the app-icon badge: the user's unread
 * notifications + unread messages, so the red number on the Fareenn icon
 * always matches what is waiting in the app.
 *
 * Without the key this is a no-op, so nothing else breaks.
 */

function loadServiceAccount() {
  const raw = (process.env.FIREBASE_SERVICE_ACCOUNT || '').trim();
  if (!raw) return null;
  try {
    const text = raw.startsWith('{') ? raw : Buffer.from(raw, 'base64').toString('utf8');
    const json = JSON.parse(text);
    if (!json.client_email || !json.private_key) return null;
    return json;
  } catch (_) {
    console.warn('[push] FIREBASE_SERVICE_ACCOUNT is not valid JSON — push disabled');
    return null;
  }
}

const account = loadServiceAccount();
const projectId = account?.project_id || config.firebaseProjectId;

function isConfigured() {
  return Boolean(account && projectId);
}

let cachedToken = null;
let cachedUntil = 0;

const b64url = (buf) => Buffer.from(buf).toString('base64url');

async function accessToken() {
  if (cachedToken && Date.now() < cachedUntil - 60_000) return cachedToken;
  const now = Math.floor(Date.now() / 1000);
  const header = b64url(JSON.stringify({ alg: 'RS256', typ: 'JWT' }));
  const claims = b64url(
    JSON.stringify({
      iss: account.client_email,
      scope: 'https://www.googleapis.com/auth/firebase.messaging',
      aud: 'https://oauth2.googleapis.com/token',
      iat: now,
      exp: now + 3600,
    }),
  );
  const signature = crypto.createSign('RSA-SHA256').update(`${header}.${claims}`).sign(account.private_key);
  const assertion = `${header}.${claims}.${b64url(signature)}`;
  const res = await fetch('https://oauth2.googleapis.com/token', {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({ grant_type: 'urn:ietf:params:oauth:grant-type:jwt-bearer', assertion }),
  });
  const body = await res.json();
  if (!res.ok || !body.access_token) throw new Error(`token exchange failed: ${res.status}`);
  cachedToken = body.access_token;
  cachedUntil = Date.now() + (body.expires_in || 3600) * 1000;
  return cachedToken;
}

async function unreadTotal(userId) {
  const row = (
    await pool.query(
      `SELECT
         (SELECT COUNT(*)::int FROM notifications WHERE user_id = $1 AND read_at IS NULL) +
         (SELECT COUNT(*)::int FROM direct_messages WHERE recipient_id = $1 AND read_at IS NULL) AS total`,
      [userId],
    )
  ).rows[0];
  return row?.total || 0;
}

/** Sends one push to every registered device of the user. Never throws. */
async function sendPush(userId, { title, body, kind = 'general', data = null }) {
  if (!isConfigured()) return;
  try {
    const tokens = (await pool.query('SELECT token FROM push_tokens WHERE user_id = $1', [userId])).rows;
    if (!tokens.length) return;
    const badge = await unreadTotal(userId);
    const bearer = await accessToken();
    // FCM data values must all be strings.
    const payloadData = { kind: String(kind), badge: String(badge) };
    if (data && typeof data === 'object') {
      for (const [k, v] of Object.entries(data)) payloadData[k] = typeof v === 'string' ? v : JSON.stringify(v);
    }
    await Promise.allSettled(
      tokens.map(async ({ token }) => {
        const res = await fetch(`https://fcm.googleapis.com/v1/projects/${projectId}/messages:send`, {
          method: 'POST',
          headers: { Authorization: `Bearer ${bearer}`, 'Content-Type': 'application/json' },
          body: JSON.stringify({
            message: {
              token,
              notification: { title: String(title || 'Fareenn'), body: String(body || '') },
              data: payloadData,
              apns: { payload: { aps: { badge, sound: 'default' } } },
              android: { notification: { sound: 'default', notification_count: badge } },
            },
          }),
        });
        if (res.status === 404 || res.status === 400) {
          // UNREGISTERED / invalid token: the app was deleted or the token rotated.
          const err = await res.json().catch(() => ({}));
          const code = JSON.stringify(err);
          if (code.includes('UNREGISTERED') || code.includes('INVALID_ARGUMENT')) {
            await pool.query('DELETE FROM push_tokens WHERE token = $1', [token]);
          }
        }
      }),
    );
  } catch (err) {
    console.warn('[push] send failed:', err.message);
  }
}

module.exports = { sendPush, isConfigured };
