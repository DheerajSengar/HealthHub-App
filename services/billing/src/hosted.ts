import { createHash } from 'node:crypto';
import { errorFields } from '@careconnect/platform';
import { checkPayable } from './domain/payment';
import { checkTopup, WALLET_CURRENCY } from './domain/wallet';
import { PaymentError } from './errors';
import { PaymentDoc, TopupDoc, col, newEvent } from './infra';
import { log } from './log';
import { GatewayPayment, HostedProvider, getProvider, isHosted } from './provider';
import { toGatewayPayment } from './razorpay';
import { Payment, toPayment } from './repository';
import { applyEntry, getWallet } from './wallet';

// Payments that go through a hosted gateway (Razorpay): the app opens the gateway's own checkout, and the result reaches
// us twice: from the app (confirm*) and from the gateway (the webhook). Both end in the same idempotent settle*().

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const GATEWAY_ID = /^[A-Za-z0-9_]{5,64}$/;

export interface Checkout {
  /** PUBLIC gateway key: what the app needs to open checkout. */
  keyId: string;
  orderId: string;
  amountMinor: number;
  currency: string;
}

function hosted(): HostedProvider {
  const p = getProvider();
  if (!isHosted(p)) throw new PaymentError(409, 'NO_CHECKOUT', 'Online checkout is not available.');
  return p;
}
const gatewayDown = (e: unknown): PaymentError => {
  log.error('payment gateway error', errorFields(e));
  return new PaymentError(502, 'PROVIDER_ERROR', 'The payment service is unavailable. You were not charged; please try again.');
};
const compact = (uuid: string) => createHash('sha256').update(uuid).digest('hex').slice(0, 30); // receipts: at most 40 characters

/** Which gateway is in use, so the app knows how to pay. */
export function gatewayName(): 'razorpay' | 'sandbox' | null {
  const p = getProvider();
  return p ? (p.name as 'razorpay' | 'sandbox') : null;
}

// ---------------------------------------------------------------- paying for a visit

/** Creates (once) the gateway order for this payment and returns what the app needs to open checkout. */
export async function startCheckout(patientId: string, appointmentId: string): Promise<Checkout> {
  const provider = hosted();
  const cur = await col.payments().findOne({ appointmentId, patientId });
  if (!cur) throw new PaymentError(404, 'PAYMENT_NOT_READY', 'Payment is being prepared. Try again in a moment.');
  if (cur.status === 'SUCCEEDED') throw new PaymentError(409, 'ALREADY_PAID', 'This visit is already paid.');
  const now = new Date();
  // Declined cards do not matter here: the gateway lets the person retry on the same order until the hold ends.
  const check = checkPayable({ ...cur, attempts: 0 }, now);
  if (!check.ok) {
    if (check.reason === 'HOLD_EXPIRED') throw new PaymentError(409, 'HOLD_EXPIRED', 'The held time has expired. Please book again.');
    throw new PaymentError(409, 'NOT_PAYABLE', `This payment can no longer be paid (${cur.status.toLowerCase()}).`);
  }
  const mine = (orderId: string): Checkout => ({ keyId: provider.keyId, orderId, amountMinor: cur.amountMinor, currency: cur.currency });
  if (cur.providerOrderId) return mine(cur.providerOrderId);

  // Claim the right to create the order, so a double tap cannot create two.
  const claimed = await col.payments().findOneAndUpdate(
    { _id: cur._id, status: 'PENDING', providerOrderId: { $exists: false }, $or: [{ chargeLockUntil: null }, { chargeLockUntil: { $lt: now } }] },
    { $set: { chargeLockUntil: new Date(now.getTime() + 30_000) } },
    { returnDocument: 'after' },
  );
  if (!claimed) {
    const again = await col.payments().findOne({ _id: cur._id });
    if (again?.providerOrderId) return mine(again.providerOrderId);
    throw new PaymentError(409, 'PAYMENT_IN_PROGRESS', 'A payment is already being set up. Try again in a moment.');
  }
  try {
    const { orderId } = await provider.createOrder({ receipt: `pay_${compact(claimed._id)}`, amountMinor: claimed.amountMinor, currency: claimed.currency });
    await col.payments().updateOne({ _id: claimed._id }, { $set: { providerOrderId: orderId, chargeLockUntil: null, updatedAt: new Date() } });
    return mine(orderId);
  } catch (e) {
    await col.payments().updateOne({ _id: claimed._id }, { $set: { chargeLockUntil: null } });
    throw gatewayDown(e);
  }
}

export interface CheckoutResult {
  razorpayOrderId?: unknown;
  razorpayPaymentId?: unknown;
  razorpaySignature?: unknown;
}

/** The checks every confirmation starts with: well-formed ids, and a signature that proves checkout really finished. */
function verifiedPaymentId(provider: HostedProvider, ourOrderId: string, body: CheckoutResult): string {
  const { razorpayOrderId: orderId, razorpayPaymentId: paymentId, razorpaySignature: signature } = body ?? {};
  if (typeof orderId !== 'string' || typeof paymentId !== 'string' || !GATEWAY_ID.test(orderId) || !GATEWAY_ID.test(paymentId)) {
    throw new PaymentError(400, 'VALIDATION', 'The payment result is incomplete.');
  }
  if (orderId !== ourOrderId || !provider.verifyCheckout(ourOrderId, paymentId, signature)) {
    log.warn('checkout signature refused');
    throw new PaymentError(400, 'BAD_SIGNATURE', 'The payment could not be verified. If money was taken it will be returned.');
  }
  return paymentId;
}

/** Asks the gateway what really happened (the app's word is not enough) and takes the payment if it is captured. */
async function confirmedAtGateway(provider: HostedProvider, paymentId: string, order: { orderId: string; amountMinor: number; currency: string }, mayCapture: boolean, allowRefunded = false): Promise<GatewayPayment> {
  let gw: GatewayPayment;
  try {
    gw = await provider.fetchPayment(paymentId);
    if (gw.status === 'authorized' && mayCapture) {
      await provider.capture(gw.id, gw.amountMinor, gw.currency);
      gw = { ...gw, status: 'captured' };
    }
  } catch (e) {
    throw gatewayDown(e);
  }
  if (gw.orderId !== order.orderId || gw.amountMinor !== order.amountMinor || gw.currency !== order.currency) {
    log.error('gateway payment does not match the order', { paymentId });
    throw new PaymentError(409, 'PAYMENT_MISMATCH', 'The payment does not match this order. If money was taken it will be returned.');
  }
  // Already given back (a late payment the webhook refunded first): not an error here, the caller reports the visit as released.
  if (gw.status === 'refunded' && allowRefunded) return gw;
  if (gw.status !== 'captured') throw new PaymentError(409, 'PAYMENT_NOT_COMPLETED', 'The payment has not gone through.');
  return gw;
}

/** The app reports that checkout finished. Safe to call again and again. */
export async function confirmCheckout(patientId: string, appointmentId: string, body: CheckoutResult): Promise<Payment> {
  const provider = hosted();
  const cur = await col.payments().findOne({ appointmentId, patientId });
  if (!cur) throw new PaymentError(404, 'PAYMENT_NOT_READY', 'Payment is being prepared. Try again in a moment.');
  if (!cur.providerOrderId) throw new PaymentError(409, 'NO_CHECKOUT', 'Start checkout first.');
  const paymentId = verifiedPaymentId(provider, cur.providerOrderId, body);
  if (cur.status === 'SUCCEEDED' && cur.providerRef === paymentId) return toPayment(cur);

  const gw = await confirmedAtGateway(provider, paymentId, { orderId: cur.providerOrderId, amountMinor: cur.amountMinor, currency: cur.currency }, cur.status === 'PENDING', cur.status !== 'PENDING' && cur.status !== 'SUCCEEDED');
  const result = await settlePayment(cur._id, gw, provider);
  if (result === 'LATE') throw new PaymentError(409, 'HOLD_EXPIRED', 'The held time expired while paying. Your money is being returned. Please book again.');
  return toPayment(result);
}

/**
 * A captured gateway payment has arrived for this payment. Exactly one thing happens, however many times and in whatever
 * order the app and the webhook report it:
 *   still unpaid          -> it is paid (and Scheduling is told)
 *   already paid by it    -> nothing
 *   already paid by ANOTHER gateway payment -> the extra one is refunded (the person paid twice)
 *   closed meanwhile (hold ran out, appointment cancelled) -> refunded in full
 */
export async function settlePayment(paymentDocId: string, gw: GatewayPayment, provider: HostedProvider): Promise<PaymentDoc | 'LATE'> {
  const at = new Date();
  for (let i = 0; i < 3; i++) {
    const cur = await col.payments().findOne({ _id: paymentDocId });
    if (!cur) return 'LATE';
    if (cur.status === 'SUCCEEDED') {
      if (cur.providerRef !== gw.id) await refundExtra(provider, gw, `dup_${gw.id}`);
      return cur;
    }
    if (cur.status !== 'PENDING') {
      await refundExtra(provider, gw, `late_${gw.id}`);
      return 'LATE';
    }
    const done = await col.payments().findOneAndUpdate(
      { _id: cur._id, status: 'PENDING' },
      {
        $set: { status: 'SUCCEEDED', providerRef: gw.id, paidVia: 'online', paidAt: at, chargeLockUntil: null, updatedAt: at, hasPending: true },
        $push: {
          attemptLog: { at, outcome: 'success' },
          pendingEvents: newEvent('PaymentReceived', { paymentId: cur._id, appointmentId: cur.appointmentId, patientId: cur.patientId, amountMinor: cur.amountMinor, currency: cur.currency, method: 'online' }),
        },
      },
      { returnDocument: 'after' },
    );
    if (done) return done;
  }
  return 'LATE';
}

async function refundExtra(provider: HostedProvider, gw: GatewayPayment, key: string): Promise<void> {
  if (gw.status !== 'captured') return; // not captured: the gateway returns it by itself
  try {
    await provider.refund(gw.id, gw.amountMinor, key);
    log.warn('extra gateway payment refunded', { paymentId: gw.id });
  } catch (e) {
    log.error('could not refund an extra gateway payment: needs a person', { paymentId: gw.id, ...errorFields(e) });
    throw e; // the webhook is then retried by the gateway, and the app sees a clear error
  }
}

// ---------------------------------------------------------------- adding money to the wallet

async function topupOf(userId: string, topupId: unknown): Promise<TopupDoc> {
  if (typeof topupId !== 'string' || !UUID.test(topupId)) throw new PaymentError(400, 'VALIDATION', 'topupId must be a UUID');
  const doc = await col.topups().findOne({ _id: topupId.toLowerCase() });
  if (!doc || doc.userId !== userId) throw new PaymentError(404, 'NOT_FOUND', 'This top-up was not found.');
  return doc;
}

export async function startTopup(userId: string, body: { topupId?: unknown; amountMinor?: unknown }) {
  const provider = hosted();
  const { topupId, amountMinor } = body ?? {};
  if (typeof topupId !== 'string' || !UUID.test(topupId)) throw new PaymentError(400, 'VALIDATION', 'topupId must be a UUID');
  const id = topupId.toLowerCase();
  const wallet = await getWallet(userId, 1);
  const check = checkTopup(amountMinor, wallet.balanceMinor);
  if (!check.ok) throw new PaymentError(check.status, check.code, check.message);

  const now = new Date();
  try {
    await col.topups().insertOne({ _id: id, userId, amountMinor: check.amountMinor, status: 'CREATED', createdAt: now, lockUntil: null });
  } catch (e) {
    if ((e as { code?: number }).code !== 11000) throw e; // already started: a retry of the same top-up
  }
  const doc = (await col.topups().findOne({ _id: id }))!;
  if (doc.userId !== userId || doc.amountMinor !== check.amountMinor) throw new PaymentError(409, 'CONFLICT', 'That top-up id was used for something else.');
  if (doc.status !== 'CREATED') throw new PaymentError(409, 'ALREADY_DONE', 'This top-up is already complete.');
  const mine = (orderId: string): Checkout => ({ keyId: provider.keyId, orderId, amountMinor: doc.amountMinor, currency: WALLET_CURRENCY });
  if (doc.orderId) return mine(doc.orderId);

  const claimed = await col.topups().findOneAndUpdate(
    { _id: id, orderId: { $exists: false }, $or: [{ lockUntil: null }, { lockUntil: { $lt: now } }] },
    { $set: { lockUntil: new Date(now.getTime() + 30_000) } },
    { returnDocument: 'after' },
  );
  if (!claimed) {
    const again = await col.topups().findOne({ _id: id });
    if (again?.orderId) return mine(again.orderId);
    throw new PaymentError(409, 'PAYMENT_IN_PROGRESS', 'This top-up is already being set up. Try again in a moment.');
  }
  try {
    const { orderId } = await provider.createOrder({ receipt: `top_${compact(id)}`, amountMinor: doc.amountMinor, currency: WALLET_CURRENCY });
    await col.topups().updateOne({ _id: id }, { $set: { orderId, lockUntil: null } });
    return mine(orderId);
  } catch (e) {
    await col.topups().updateOne({ _id: id }, { $set: { lockUntil: null } });
    throw gatewayDown(e);
  }
}

export async function confirmTopup(userId: string, body: CheckoutResult & { topupId?: unknown }) {
  const provider = hosted();
  const doc = await topupOf(userId, body?.topupId);
  if (!doc.orderId) throw new PaymentError(409, 'NO_CHECKOUT', 'Start checkout first.');
  const paymentId = verifiedPaymentId(provider, doc.orderId, body);
  if (doc.status === 'CREDITED') return getWallet(userId);
  const gw = await confirmedAtGateway(provider, paymentId, { orderId: doc.orderId, amountMinor: doc.amountMinor, currency: WALLET_CURRENCY }, true);
  if ((await creditTopup(doc, gw, provider)) === 'LIMIT') throw new PaymentError(409, 'WALLET_LIMIT', 'Your wallet is full. The money is being returned to you.');
  return getWallet(userId);
}

/** The money for a top-up has been captured: credit the wallet once (the entry key makes a repeat harmless). */
export async function creditTopup(doc: TopupDoc, gw: GatewayPayment, provider: HostedProvider): Promise<'CREDITED' | 'LIMIT'> {
  const r = await applyEntry(doc.userId, { key: `topup:${doc._id}`, kind: 'TOPUP', amountMinor: doc.amountMinor, ref: { providerRef: gw.id }, enforceLimit: true });
  if (r.result === 'LIMIT') {
    // Another top-up filled the wallet meanwhile: give the money straight back.
    await refundExtra(provider, gw, `topup-limit_${doc._id}`);
    await col.topups().updateOne({ _id: doc._id }, { $set: { status: 'REFUNDED' } });
    return 'LIMIT';
  }
  await col.topups().updateOne({ _id: doc._id }, { $set: { status: 'CREDITED' } });
  return 'CREDITED';
}

// ---------------------------------------------------------------- the gateway's webhook

/**
 * Called with the RAW body and the signature header. Returns normally for anything handled or deliberately ignored (the
 * gateway then stops retrying) and throws only for a bad signature or a failure worth retrying.
 */
export async function handleWebhook(rawBody: Buffer | undefined, signature: unknown): Promise<void> {
  const provider = getProvider();
  if (!isHosted(provider)) throw new PaymentError(404, 'NOT_FOUND', 'Not found');
  if (!rawBody || !provider.verifyWebhook(rawBody, signature)) {
    log.warn('webhook signature refused');
    throw new PaymentError(400, 'BAD_SIGNATURE', 'Bad signature');
  }
  let evt: { event?: unknown; payload?: { payment?: { entity?: Record<string, unknown> } } };
  try {
    evt = JSON.parse(rawBody.toString('utf8'));
  } catch {
    throw new PaymentError(400, 'VALIDATION', 'Not JSON');
  }
  const entity = evt?.payload?.payment?.entity;
  if (!entity || typeof evt.event !== 'string') return; // not about a payment: nothing to do
  let gw: GatewayPayment;
  try {
    gw = toGatewayPayment(entity);
  } catch {
    return;
  }
  const orderId = gw.orderId;
  if (!orderId) return;

  if (evt.event === 'payment.failed') return noteFailure(orderId, String(entity.error_code ?? 'failed'));
  if (evt.event !== 'payment.captured' && evt.event !== 'order.paid' && evt.event !== 'payment.authorized') return;
  if (gw.status === 'authorized') {
    try {
      await provider.capture(gw.id, gw.amountMinor, gw.currency);
      gw = { ...gw, status: 'captured' };
    } catch (e) {
      gw = await provider.fetchPayment(gw.id); // somebody captured it first: carry on if it is captured now
      if (gw.status !== 'captured') throw e;
    }
  }
  if (gw.status !== 'captured') return;

  const payment = await col.payments().findOne({ providerOrderId: orderId });
  if (payment) {
    if (payment.amountMinor !== gw.amountMinor || payment.currency !== gw.currency) return void log.error('webhook amount does not match the order', { paymentId: gw.id });
    await settlePayment(payment._id, gw, provider);
    return;
  }
  const topup = await col.topups().findOne({ orderId });
  if (topup) {
    if (topup.amountMinor !== gw.amountMinor) return void log.error('webhook amount does not match the top-up', { paymentId: gw.id });
    await creditTopup(topup, gw, provider);
    return;
  }
  log.warn('webhook for an order we do not know', { paymentId: gw.id });
}

async function noteFailure(orderId: string, code: string): Promise<void> {
  await col.payments().updateOne(
    { providerOrderId: orderId, status: 'PENDING' },
    { $push: { attemptLog: { at: new Date(), outcome: 'decline', code: code.slice(0, 60) } }, $set: { updatedAt: new Date() } },
  );
}
