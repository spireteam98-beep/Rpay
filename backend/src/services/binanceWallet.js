/**
 * Fareenn's Binance account, used as the custody for real USDT / USDC:
 * balances, the deposit address per network, deposit history, and on-chain
 * withdrawals. Every call is a signed Binance SAPI request.
 *
 * Railway variables (never in git, never in chat):
 *   STABLECOIN_RESERVE_API_KEY   Binance API key
 *   STABLECOIN_RESERVE_SECRET    its secret (HMAC)
 * Binance key permissions: "Enable Reading" and "Enable Withdrawals" only
 * (no Spot/Margin/Futures trading). Binance only allows withdrawals on a key
 * that is restricted to fixed IP addresses, so the Railway service needs a
 * static outbound IP. api.binance.com refuses US servers (HTTP 451): run the
 * service in a non-US Railway region.
 *
 * STABLECOIN_NETWORKS chooses the networks offered, default
 *   "USDT:TRX,BSC;USDC:BSC"  (Tron TRC-20 and BNB Smart Chain BEP-20)
 */
const crypto = require('crypto');

const BASE = 'https://api.binance.com';
let fake = null; // tests replace the whole client

function configured() {
  return Boolean(
    fake ||
      ((process.env.STABLECOIN_RESERVE_API_KEY || '').trim() &&
        (process.env.STABLECOIN_RESERVE_SECRET || '').trim()),
  );
}

const NETWORK_NAMES = {
  TRX: 'Tron (TRC-20)',
  BSC: 'BNB Smart Chain (BEP-20)',
  ETH: 'Ethereum (ERC-20)',
  MATIC: 'Polygon',
  ARBITRUM: 'Arbitrum One',
  SOL: 'Solana',
};

/** { USDT: ['TRX','BSC'], USDC: ['BSC'] } */
function networks() {
  const raw = (process.env.STABLECOIN_NETWORKS || 'USDT:TRX,BSC;USDC:BSC').trim();
  const out = { USDT: [], USDC: [] };
  for (const part of raw.split(';')) {
    const [asset, list] = part.split(':');
    const a = String(asset || '').trim().toUpperCase();
    if (!(a in out)) continue;
    out[a] = String(list || '').split(',').map((n) => n.trim().toUpperCase()).filter(Boolean);
  }
  return out;
}

function networkName(code) {
  return NETWORK_NAMES[code] || code;
}

async function signed(method, path, params = {}) {
  const key = (process.env.STABLECOIN_RESERVE_API_KEY || '').trim();
  const secret = (process.env.STABLECOIN_RESERVE_SECRET || '').trim();
  if (!key || !secret) throw new Error('Binance key is not set');
  const query = new URLSearchParams({
    ...Object.fromEntries(Object.entries(params).filter(([, v]) => v !== undefined && v !== null && v !== '')),
    timestamp: String(Date.now()),
    recvWindow: '10000',
  }).toString();
  const sig = crypto.createHmac('sha256', secret).update(query).digest('hex');
  const res = await fetch(`${BASE}${path}?${query}&signature=${sig}`, {
    method,
    headers: { 'X-MBX-APIKEY': key },
    signal: AbortSignal.timeout(10000),
  });
  const body = await res.json().catch(() => ({}));
  if (!res.ok) {
    const err = new Error(body.msg || `Binance answered ${res.status}`);
    err.binanceCode = body.code;
    throw err;
  }
  return body;
}

const real = {
  /** Free USDT / USDC: Spot wallet + Funding wallet. */
  async balances() {
    const out = { USDT: 0, USDC: 0 };
    const spot = await signed('GET', '/api/v3/account');
    for (const b of spot.balances || []) if (b.asset in out) out[b.asset] += Number(b.free || 0);
    const funding = await signed('POST', '/sapi/v1/asset/get-funding-asset');
    for (const b of Array.isArray(funding) ? funding : []) if (b.asset in out) out[b.asset] += Number(b.free || 0);
    return out;
  },

  /** { address, tag } for depositing `coin` on `network`. */
  async depositAddress(coin, network) {
    const r = await signed('GET', '/sapi/v1/capital/deposit/address', { coin, network });
    return { address: r.address, tag: r.tag || '' };
  },

  /**
   * Deposits since `startTime` (ms). Binance status: 0 pending,
   * 6 credited (cannot withdraw yet), 1 success, 7 wrong deposit,
   * 8 waiting user confirm.
   */
  async deposits(coin, startTime) {
    const rows = await signed('GET', '/sapi/v1/capital/deposit/hisrec', {
      coin, startTime: Math.floor(startTime), limit: 1000,
    });
    return (Array.isArray(rows) ? rows : []).map((d) => ({
      id: String(d.id || d.txId),
      coin: d.coin,
      network: d.network,
      amount: Number(d.amount),
      status: Number(d.status),
      address: d.address,
      txId: d.txId,
      at: Number(d.insertTime || Date.now()),
    }));
  },

  /** Network rules for a coin: fee, minimum, enabled flags, address pattern. */
  async networkConfig(coin) {
    const all = await signed('GET', '/sapi/v1/capital/config/getall');
    const c = (Array.isArray(all) ? all : []).find((x) => x.coin === coin);
    return Object.fromEntries(
      (c?.networkList || []).map((n) => [
        n.network,
        {
          withdrawFee: Number(n.withdrawFee),
          withdrawMin: Number(n.withdrawMin),
          withdrawEnable: n.withdrawEnable === true,
          depositEnable: n.depositEnable === true,
          addressRegex: n.addressRegex || '',
        },
      ]),
    );
  },

  /**
   * Send `amount` of `coin` on `network` to `address`. Binance takes its
   * network fee from this amount: the recipient gets amount − fee.
   * `orderId` is our own id, so a retry can't send twice.
   */
  async withdraw({ coin, network, address, tag, amount, orderId }) {
    const r = await signed('POST', '/sapi/v1/capital/withdraw/apply', {
      coin, network, address, addressTag: tag || undefined,
      amount: Number(amount).toFixed(6).replace(/\.?0+$/, ''),
      withdrawOrderId: orderId,
    });
    return { binanceId: String(r.id) };
  },

  /**
   * Status of our withdrawal by our own id. Binance status: 0 email sent,
   * 1 cancelled, 2 awaiting approval, 3 rejected, 4 processing, 5 failure,
   * 6 completed.
   */
  async withdrawal(coin, orderId) {
    const rows = await signed('GET', '/sapi/v1/capital/withdraw/history', {
      coin, withdrawOrderId: orderId, limit: 10,
    });
    const w = (Array.isArray(rows) ? rows : [])[0];
    if (!w) return null;
    return { binanceId: String(w.id), status: Number(w.status), txId: w.txId || null, fee: Number(w.transactionFee || 0) };
  },
};

function client() {
  return fake || real;
}

module.exports = {
  configured,
  networks,
  networkName,
  client,
  // Tests only.
  _setFake(f) { fake = f; },
};
