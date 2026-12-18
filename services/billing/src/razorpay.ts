import { createHmac, timingSafeEqual } from 'node:crypto';
import type { ChargeRequest, ChargeResult, GatewayPayment, HostedProvider } from './provider';

/** The gateway refused or failed. `description` is Razorpay's own text: it is logged by code, never shown to the person. */
export class GatewayError extends Error {
  constructor(readonly status: number, readonly code: string, readonly description: string) {
    super(`gateway ${status} ${code}`);
  }
}

const hmacHex = (secret: string, data: string | Buffer) => createHmac('sha256', secret).update(data).digest('hex');
const SIGNATURE = /^[0-9a-f]{64}$/i;

function sameHex(expected: string, given: unknown): boolean {
  if (typeof given !== 'string' || !SIGNATURE.test(given)) return false;
  return timingSafeEqual(Buffer.from(expected, 'hex'), Buffer.from(given, 'hex'));
}
/** Ids go into URLs: only what Razorpay really uses (letters, digits, underscore). */
const SAFE_ID = /^[A-Za-z0-9_]{1,64}$/;
const safeId = (id: string) => {
  if (!SAFE_ID.test(id)) throw new Error('unsafe gateway id');
  return id;
};

export interface RazorpayOptions {
  keyId: string;
  keySecret: string;
  webhookSecret: string;
  baseUrl?: string;
  timeoutMs?: number;
}

export class RazorpayProvider implements HostedProvider {
  readonly name = 'razorpay';
  readonly mode = 'hosted' as const;
  readonly keyId: string;
  private readonly auth: string;
  private readonly base: string;

  constructor(private readonly o: RazorpayOptions) {
    this.keyId = o.keyId;
    this.auth = 'Basic ' + Buffer.from(`${o.keyId}:${o.keySecret}`).toString('base64');
    this.base = (o.baseUrl ?? 'https://api.razorpay.com').replace(/\/+$/, '');
  }

  private async api(method: 'GET' | 'POST', path: string, body?: unknown, headers: Record<string, string> = {}): Promise<Record<string, any>> {
    const res = await fetch(this.base + path, {
      method,
      headers: { authorization: this.auth, 'content-type': 'application/json', ...headers },
      body: body === undefined ? undefined : JSON.stringify(body),
      signal: AbortSignal.timeout(this.o.timeoutMs ?? 10_000),
    });
    const text = await res.text();
    let json: Record<string, any> = {};
    try {
      json = text ? JSON.parse(text) : {};
    } catch {
      /* not JSON: handled by the status below */
    }
    if (!res.ok) throw new GatewayError(res.status, String(json?.error?.code ?? 'UNKNOWN'), String(json?.error?.description ?? ''));
    return json;
  }

  async charge(_req: ChargeRequest): Promise<ChargeResult> {
    throw new Error('Razorpay payments are collected in the app (checkout); the server never charges directly');
  }

  async createOrder(req: { receipt: string; amountMinor: number; currency: string }): Promise<{ orderId: string }> {
    // Razorpay: amount is a whole number of paise (at least 100); receipt is at most 40 characters and unique.
    const j = await this.api('POST', '/v1/orders', { amount: req.amountMinor, currency: req.currency, receipt: req.receipt });
    if (typeof j.id !== 'string') throw new GatewayError(502, 'BAD_ANSWER', 'order without an id');
    return { orderId: j.id };
  }

  async fetchPayment(paymentId: string): Promise<GatewayPayment> {
    const j = await this.api('GET', `/v1/payments/${safeId(paymentId)}`);
    return toGatewayPayment(j);
  }

  async capture(paymentId: string, amountMinor: number, currency: string): Promise<void> {
    await this.api('POST', `/v1/payments/${safeId(paymentId)}/capture`, { amount: amountMinor, currency });
  }

  async refund(providerRef: string, amountMinor: number, idempotencyKey: string): Promise<{ refundRef: string }> {
    // The gateway's idempotency key: 10+ characters of letters, digits, _ and -.
    let key = idempotencyKey.replace(/[^A-Za-z0-9_-]/g, '_');
    if (key.length < 10) key = `ccrefund_${key}`;
    try {
      const j = await this.api('POST', `/v1/payments/${safeId(providerRef)}/refund`, { amount: amountMinor }, { 'x-refund-idempotency': key });
      return { refundRef: String(j.id ?? `rfnd_${providerRef}`) };
    } catch (e) {
      // Asked again after it already happened (a retry, or a refund started by hand in the dashboard): that is the goal reached.
      if (e instanceof GatewayError && e.status === 400 && /fully refunded already/i.test(e.description)) return { refundRef: `already_${providerRef}` };
      throw e;
    }
  }

  verifyCheckout(orderId: string, paymentId: string, signature: unknown): boolean {
    return sameHex(hmacHex(this.o.keySecret, `${orderId}|${paymentId}`), signature);
  }

  verifyWebhook(rawBody: Buffer, signature: unknown): boolean {
    return sameHex(hmacHex(this.o.webhookSecret, rawBody), signature);
  }
}

export function toGatewayPayment(j: Record<string, any>): GatewayPayment {
  const status = String(j.status);
  const known = ['created', 'authorized', 'captured', 'refunded', 'failed'];
  if (typeof j.id !== 'string' || !Number.isInteger(j.amount) || typeof j.currency !== 'string' || !known.includes(status)) {
    throw new GatewayError(502, 'BAD_ANSWER', 'unreadable payment');
  }
  return { id: j.id, orderId: typeof j.order_id === 'string' ? j.order_id : null, amountMinor: j.amount, currency: j.currency, status: status as GatewayPayment['status'] };
}

/**
 * RAZORPAY_KEY_ID + RAZORPAY_KEY_SECRET + RAZORPAY_WEBHOOK_SECRET switch the gateway on. All three, or the service stops
 * at start-up: a half-configured gateway would take orders it could never settle. Test keys (rzp_test_...) move no real
 * money. LIVE keys are accepted only when NODE_ENV=production, so a laptop can never spend real money by accident.
 */
export function razorpayFromEnv(env: NodeJS.ProcessEnv = process.env): RazorpayProvider | null {
  const keyId = env.RAZORPAY_KEY_ID?.trim();
  if (!keyId) return null;
  const keySecret = env.RAZORPAY_KEY_SECRET?.trim();
  const webhookSecret = env.RAZORPAY_WEBHOOK_SECRET?.trim();
  if (!keySecret || !webhookSecret) throw new Error('RAZORPAY_KEY_ID needs RAZORPAY_KEY_SECRET and RAZORPAY_WEBHOOK_SECRET too');
  if (!/^rzp_(test|live)_[A-Za-z0-9]+$/.test(keyId)) throw new Error('RAZORPAY_KEY_ID must look like rzp_test_... or rzp_live_...');
  const production = env.NODE_ENV === 'production';
  if (keyId.startsWith('rzp_live_') && !production) throw new Error('A live Razorpay key is only accepted when NODE_ENV=production. Use a rzp_test_ key here.');
  if (env.RAZORPAY_API_BASE && production) throw new Error('RAZORPAY_API_BASE is for tests only and is refused in production');
  return new RazorpayProvider({ keyId, keySecret, webhookSecret, baseUrl: env.RAZORPAY_API_BASE });
}
