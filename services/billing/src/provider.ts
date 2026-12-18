import { razorpayFromEnv } from './razorpay';

/**
 * The payment gateway behind an interface, so the rest of Billing never knows which one is used.
 *
 * Two shapes exist:
 *  - DIRECT (the sandbox): charge() settles at once. Enabled only when PAYMENTS_SANDBOX=1 and NODE_ENV is not
 *    production, so a production deploy without a real gateway refuses to take payments (501) instead of pretending.
 *  - HOSTED (Razorpay): the server creates an ORDER, the app collects the payment with the gateway's own checkout (card
 *    details never touch this system), and the payment is then confirmed twice over: the app presents the signed result,
 *    and the gateway calls a signature-verified webhook. Whichever arrives first settles it; the other is a no-op.
 */
export interface ChargeRequest {
  paymentId: string;
  attempt: number;
  amountMinor: number;
  currency: string;
  simulate?: 'success' | 'decline';
}

export type ChargeResult = { ok: true; providerRef: string } | { ok: false; code: string };

export interface PaymentProvider {
  readonly name: string;
  readonly mode: 'direct' | 'hosted';
  /** Must be idempotent per (paymentId, attempt). Hosted providers do not charge from the server: they throw. */
  charge(req: ChargeRequest): Promise<ChargeResult>;
  /** Must be idempotent per idempotencyKey: asking twice refunds once. */
  refund(providerRef: string, amountMinor: number, idempotencyKey: string): Promise<{ refundRef: string }>;
}

/** What the gateway says about one payment. Amounts in minor units (paise). */
export interface GatewayPayment {
  id: string;
  orderId: string | null;
  amountMinor: number;
  currency: string;
  status: 'created' | 'authorized' | 'captured' | 'refunded' | 'failed';
}

export interface HostedProvider extends PaymentProvider {
  readonly mode: 'hosted';
  /** The PUBLIC key id the app needs to open checkout (the secret never leaves the server). */
  readonly keyId: string;
  createOrder(req: { receipt: string; amountMinor: number; currency: string }): Promise<{ orderId: string }>;
  fetchPayment(paymentId: string): Promise<GatewayPayment>;
  capture(paymentId: string, amountMinor: number, currency: string): Promise<void>;
  /** The result the app hands over after checkout: HMAC of "orderId|paymentId" with the key secret. */
  verifyCheckout(orderId: string, paymentId: string, signature: unknown): boolean;
  /** The gateway's webhook: HMAC of the RAW request body with the webhook secret. */
  verifyWebhook(rawBody: Buffer, signature: unknown): boolean;
}

export const isHosted = (p: PaymentProvider | null): p is HostedProvider => p?.mode === 'hosted';

export class SandboxProvider implements PaymentProvider {
  readonly name = 'sandbox';
  readonly mode = 'direct' as const;
  async charge(req: ChargeRequest): Promise<ChargeResult> {
    if (req.simulate === 'decline') return { ok: false, code: 'card_declined' };
    return { ok: true, providerRef: `sbx_${req.paymentId}_${req.attempt}` };
  }
  async refund(providerRef: string, _amountMinor: number, idempotencyKey: string) {
    return { refundRef: `sbx_refund_${providerRef}_${idempotencyKey}` };
  }
}

export const sandboxEnabled = () => process.env.PAYMENTS_SANDBOX === '1' && process.env.NODE_ENV !== 'production';

let provider: PaymentProvider | undefined;
/** Razorpay when its keys are set, otherwise the sandbox when it is allowed, otherwise nothing (payments answer 501). */
export function getProvider(): PaymentProvider | null {
  if (provider) return provider;
  const razorpay = razorpayFromEnv();
  if (razorpay) return (provider = razorpay);
  if (!sandboxEnabled()) return null;
  return (provider = new SandboxProvider());
}

/** Tests can inject a provider (for example one that throws). */
export function setProviderForTests(p: PaymentProvider | undefined) {
  provider = p;
}

/** Clears the cached provider so the next getProvider() re-reads the environment. */
export const resetProvider = () => setProviderForTests(undefined);
