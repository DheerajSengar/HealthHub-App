/**
 * The payment gateway behind an interface, so the rest of Billing never knows which one is used.
 *
 * Only the SANDBOX provider exists today. It settles synchronously and is enabled only when PAYMENTS_SANDBOX=1
 * and NODE_ENV is not production, so a production deploy without a real gateway refuses to take payments (501)
 * instead of pretending. A real gateway (e.g. Razorpay) is different in shape: the app collects the card with
 * the gateway's SDK and the gateway calls a webhook (signature-verified) when the payment settles. That adapter
 * plugs in here and the pay endpoint becomes "create order" + webhook, without changing the events or Scheduling.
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
  /** Must be idempotent per (paymentId, attempt). */
  charge(req: ChargeRequest): Promise<ChargeResult>;
  /** Must be idempotent per idempotencyKey: asking twice refunds once. */
  refund(providerRef: string, amountMinor: number, idempotencyKey: string): Promise<{ refundRef: string }>;
}

export class SandboxProvider implements PaymentProvider {
  readonly name = 'sandbox';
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
export function getProvider(): PaymentProvider | null {
  if (provider) return provider; // only ever set by tests
  if (!sandboxEnabled()) return null;
  return (provider = new SandboxProvider());
}

/** Tests can inject a provider (for example one that throws). */
export function setProviderForTests(p: PaymentProvider | undefined) {
  provider = p;
}

/** Clears the cached provider so the next getProvider() re-reads the environment. */
export const resetProvider = () => setProviderForTests(undefined);
