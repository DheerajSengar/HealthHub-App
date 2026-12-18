import { randomUUID } from 'node:crypto';
import { Envelope, NonRetryableError } from '@careconnect/eventbus';
import { errorFields } from '@careconnect/platform';
import { log } from './log';
import { MAX_ATTEMPTS, PaymentStatus, checkPayable, onAppointmentClosed } from './domain/payment';
import { PaymentError } from './errors';
import { PaymentDoc, col, newEvent } from './infra';
import { getProvider, isHosted } from './provider';
import { creditRefund, releaseDebit, debitForPayment } from './wallet';

export { PaymentError };

export interface Payment {
  id: string;
  appointmentId: string;
  status: PaymentStatus;
  /** How it was paid (null until it is paid). */
  method: 'online' | 'wallet' | 'free' | null;
  amountMinor: number;
  currency: string;
  attempts: number;
  maxAttempts: number;
  expiresAt: string;
}

export const toPayment = (d: PaymentDoc): Payment => ({
  id: d._id,
  appointmentId: d.appointmentId,
  status: d.status,
  // Payments made before wallets existed carry no `paidVia`: a provider reference means online, 'free' means free.
  method: d.paidVia ?? (d.providerRef === 'free' ? 'free' : d.providerRef ? 'online' : null),
  amountMinor: d.amountMinor,
  currency: d.currency,
  attempts: d.attempts,
  maxAttempts: d.maxAttempts,
  expiresAt: d.expiresAt.toISOString(),
});

const eventPayload = (d: PaymentDoc, extra: Record<string, unknown> = {}) => ({
  paymentId: d._id,
  appointmentId: d.appointmentId,
  patientId: d.patientId,
  amountMinor: d.amountMinor,
  currency: d.currency,
  ...extra,
});

// ---------------------------------------------------------------- reacting to Scheduling's events

/**
 * AppointmentHeld -> create the payment for it. Idempotent: the unique appointmentId index plus an upsert mean a
 * redelivered event (or one that raced with a cancellation) never creates a second payment.
 */
export async function onAppointmentHeld(evt: Envelope): Promise<void> {
  const p = evt.payload as Record<string, unknown>;
  const { appointmentId, patientId, feeMinor, currency } = p;
  if (
    typeof appointmentId !== 'string' ||
    typeof patientId !== 'string' ||
    typeof currency !== 'string' ||
    !Number.isInteger(feeMinor) ||
    (feeMinor as number) < 0
  ) {
    throw new NonRetryableError('malformed AppointmentHeld event');
  }
  const occurred = Date.parse(evt.occurredAt);
  const holdMs = typeof p.holdTtlMs === 'number' ? p.holdTtlMs : 10 * 60_000;
  const now = new Date();
  const free = feeMinor === 0;

  const doc: PaymentDoc = {
    _id: randomUUID(),
    appointmentId,
    patientId,
    amountMinor: feeMinor as number,
    currency,
    status: free ? 'SUCCEEDED' : 'PENDING',
    attempts: 0,
    maxAttempts: MAX_ATTEMPTS,
    chargeLockUntil: null,
    expiresAt: new Date((Number.isNaN(occurred) ? now.getTime() : occurred) + holdMs),
    attemptLog: [],
    createdAt: now,
    updatedAt: now,
    pendingEvents: [],
    hasPending: false,
    relayLockUntil: null,
  };
  if (free) {
    // Nothing to charge: the appointment can be confirmed straight away.
    doc.providerRef = 'free';
    doc.paidVia = 'free';
    doc.paidAt = now;
    doc.pendingEvents = [newEvent('PaymentReceived', eventPayload(doc, { method: 'free' }))];
    doc.hasPending = true;
  }
  const { appointmentId: _key, ...rest } = doc;
  await col.payments().updateOne({ appointmentId }, { $setOnInsert: rest }, { upsert: true });
}

/**
 * AppointmentCancelled / AppointmentExpired -> void an unpaid payment, refund a paid one.
 * This is the compensation half of the booking saga: it also repays a card charged just as the hold ran out.
 */
export async function onAppointmentClosedEvent(evt: Envelope): Promise<void> {
  const p = evt.payload as Record<string, unknown>;
  const { appointmentId, patientId, feeMinor, currency } = p;
  if (typeof appointmentId !== 'string') throw new NonRetryableError('malformed appointment event');

  for (let i = 0; i < 3; i++) {
    const cur = await col.payments().findOne({ appointmentId });
    if (!cur) {
      // The close arrived before the AppointmentHeld was processed. Leave a VOID tombstone so that the late
      // AppointmentHeld (an upsert on the same key) cannot create a payable payment for a dead appointment.
      if (typeof patientId !== 'string' || typeof currency !== 'string' || !Number.isInteger(feeMinor)) {
        throw new NonRetryableError('malformed appointment event');
      }
      const now = new Date();
      await col.payments().updateOne(
        { appointmentId },
        {
          $setOnInsert: {
            _id: randomUUID(),
            patientId,
            amountMinor: feeMinor as number,
            currency,
            status: 'VOID',
            attempts: 0,
            maxAttempts: MAX_ATTEMPTS,
            chargeLockUntil: null,
            expiresAt: now,
            attemptLog: [],
            createdAt: now,
            updatedAt: now,
            pendingEvents: [],
            hasPending: false,
            relayLockUntil: null,
          },
        },
        { upsert: true },
      );
      return;
    }

    const action = onAppointmentClosed(cur.status);
    if (action === 'NONE') return;
    if (action === 'VOID') {
      const r = await col.payments().updateOne({ _id: cur._id, status: 'PENDING' }, { $set: { status: 'VOID', updatedAt: new Date() } });
      if (r.modifiedCount === 1) {
        // A wallet payment that crashed after taking the money but before being marked paid would otherwise keep it.
        await releaseDebit(cur.patientId, cur._id);
        return;
      }
      continue; // it changed under us (probably just paid): look again
    }
    await refund(cur);
    return;
  }
}

/**
 * Full refund of a SUCCEEDED payment, back the way it came: a wallet payment returns to the wallet, anything else goes
 * through the gateway. Idempotent: the wallet credit and the gateway both dedupe on a key and the status update is conditional.
 */
async function refund(cur: PaymentDoc): Promise<void> {
  let refundRef: string;
  let refundedTo: 'wallet' | 'original';
  if (cur.paidVia === 'wallet') {
    await creditRefund(cur.patientId, cur);
    refundRef = `wallet_refund_${cur._id}`;
    refundedTo = 'wallet';
  } else {
    const provider = getProvider();
    if (!provider) throw new Error('no payment provider configured: cannot refund'); // retried by the bus
    ({ refundRef } = await provider.refund(cur.providerRef ?? '', cur.amountMinor, `refund:${cur._id}`));
    refundedTo = 'original';
  }
  const now = new Date();
  await col.payments().updateOne(
    { _id: cur._id, status: 'SUCCEEDED' },
    {
      $set: { status: 'REFUNDED', refundRef, refundedAt: now, updatedAt: now, hasPending: true },
      $push: { pendingEvents: newEvent('PaymentRefunded', eventPayload(cur, { refundedTo })) },
    },
  );
}

// ---------------------------------------------------------------- what the app calls

export async function getForAppointment(patientId: string, appointmentId: string): Promise<Payment> {
  const d = await col.payments().findOne({ appointmentId, patientId });
  // Billing learns about a booking from an event, so for a moment after booking there is no payment yet.
  if (!d) throw new PaymentError(404, 'PAYMENT_NOT_READY', 'Payment is being prepared. Try again in a moment.');
  return toPayment(d);
}

export async function listMine(patientId: string): Promise<Payment[]> {
  const docs = await col.payments().find({ patientId }).sort({ createdAt: -1 }).limit(100).toArray();
  return docs.map(toPayment);
}

/**
 * Takes one payment attempt for the patient's own appointment.
 *  - safe to call twice: an already-paid payment returns as-is, and two simultaneous calls cannot both charge
 *    (the attempt is claimed atomically with a short lock)
 *  - a decline keeps the hold and the payment open until MAX_ATTEMPTS, then the payment fails and the slot is released
 */
export async function pay(patientId: string, appointmentId: string, simulate?: 'success' | 'decline'): Promise<Payment> {
  const provider = getProvider();
  if (!provider) throw new PaymentError(501, 'PAYMENTS_NOT_CONFIGURED', 'Online payments are not available yet.');
  if (isHosted(provider)) throw new PaymentError(409, 'USE_CHECKOUT', 'Pay through checkout.');

  const cur = await col.payments().findOne({ appointmentId, patientId });
  if (!cur) throw new PaymentError(404, 'PAYMENT_NOT_READY', 'Payment is being prepared. Try again in a moment.');
  if (cur.status === 'SUCCEEDED') return toPayment(cur);

  const now = new Date();
  const check = checkPayable(cur, now);
  if (!check.ok) {
    if (check.reason === 'HOLD_EXPIRED') throw new PaymentError(409, 'HOLD_EXPIRED', 'The held time has expired. Please book again.');
    if (check.reason === 'ATTEMPTS_EXHAUSTED') throw new PaymentError(409, 'NOT_PAYABLE', 'Too many failed attempts.');
    throw new PaymentError(409, 'NOT_PAYABLE', `This payment can no longer be paid (${cur.status.toLowerCase()}).`);
  }

  // Claim the attempt. Only one caller can hold the lock, so a double tap never charges twice.
  const claimed = await col.payments().findOneAndUpdate(
    {
      _id: cur._id,
      status: 'PENDING',
      attempts: { $lt: cur.maxAttempts },
      expiresAt: { $gt: now },
      $or: [{ chargeLockUntil: null }, { chargeLockUntil: { $lt: now } }],
    },
    { $inc: { attempts: 1 }, $set: { chargeLockUntil: new Date(now.getTime() + 30_000) } },
    { returnDocument: 'after' },
  );
  if (!claimed) throw new PaymentError(409, 'PAYMENT_IN_PROGRESS', 'A payment is already being processed.');

  let result;
  try {
    result = await provider.charge({
      paymentId: claimed._id,
      attempt: claimed.attempts,
      amountMinor: claimed.amountMinor,
      currency: claimed.currency,
      simulate,
    });
  } catch (e) {
    await col.payments().updateOne({ _id: claimed._id }, { $set: { chargeLockUntil: null } });
    log.error('payment provider error', errorFields(e));
    throw new PaymentError(502, 'PROVIDER_ERROR', 'The payment service is unavailable. You were not charged; please try again.');
  }

  const at = new Date();
  if (result.ok) {
    const done = await col.payments().findOneAndUpdate(
      { _id: claimed._id, status: 'PENDING' },
      {
        $set: { status: 'SUCCEEDED', providerRef: result.providerRef, paidVia: 'online', paidAt: at, chargeLockUntil: null, updatedAt: at, hasPending: true },
        $push: { attemptLog: { at, outcome: 'success' }, pendingEvents: newEvent('PaymentReceived', eventPayload(claimed, { method: 'online' })) },
      },
      { returnDocument: 'after' },
    );
    if (done) return toPayment(done);

    // The hold ended (payment voided) while the charge was in flight: give the money straight back.
    await provider.refund(result.providerRef, claimed.amountMinor, `late:${claimed._id}`);
    throw new PaymentError(409, 'HOLD_EXPIRED', 'The held time expired while paying. You were not charged. Please book again.');
  }

  const attemptsLeft = claimed.maxAttempts - claimed.attempts;
  if (attemptsLeft > 0) {
    await col.payments().updateOne(
      { _id: claimed._id },
      { $set: { chargeLockUntil: null, updatedAt: at }, $push: { attemptLog: { at, outcome: 'decline', code: result.code } } },
    );
    throw new PaymentError(402, 'PAYMENT_DECLINED', `Payment declined. ${attemptsLeft} ${attemptsLeft === 1 ? 'attempt' : 'attempts'} left.`, { attemptsLeft });
  }

  // Last attempt declined: give up. PaymentFailed makes Scheduling release the slot.
  await col.payments().updateOne(
    { _id: claimed._id, status: 'PENDING' },
    {
      $set: { status: 'FAILED', chargeLockUntil: null, updatedAt: at, hasPending: true },
      $push: { attemptLog: { at, outcome: 'decline', code: result.code }, pendingEvents: newEvent('PaymentFailed', eventPayload(claimed, { reason: 'DECLINED' })) },
    },
  );
  throw new PaymentError(402, 'PAYMENT_FAILED', 'Payment failed. The held time has been released.', { attemptsLeft: 0 });
}

/**
 * Pays the whole amount from the person's wallet. Same guarantees as a card payment:
 *  - safe to call twice (an already-paid payment returns as-is; two simultaneous calls cannot both take the money)
 *  - never overdraws: not enough money is a plain 402 that changes nothing and does not use up a card attempt
 *  - if the hold ends while paying, or this call crashes after taking the money, the money is put back
 *    (here, or by the AppointmentExpired/Cancelled handler, which releases a debit that never completed)
 */
export async function payWithWallet(patientId: string, appointmentId: string): Promise<Payment> {
  const cur = await col.payments().findOne({ appointmentId, patientId });
  if (!cur) throw new PaymentError(404, 'PAYMENT_NOT_READY', 'Payment is being prepared. Try again in a moment.');
  if (cur.status === 'SUCCEEDED') return toPayment(cur);

  const now = new Date();
  // Card declines do not count against a wallet payment, so attempts are left out of this check.
  const check = checkPayable({ ...cur, attempts: 0 }, now);
  if (!check.ok) {
    if (check.reason === 'HOLD_EXPIRED') throw new PaymentError(409, 'HOLD_EXPIRED', 'The held time has expired. Please book again.');
    throw new PaymentError(409, 'NOT_PAYABLE', `This payment can no longer be paid (${cur.status.toLowerCase()}).`);
  }
  if (cur.amountMinor <= 0) throw new PaymentError(409, 'NOT_PAYABLE', 'There is nothing to pay.');

  const claimed = await col.payments().findOneAndUpdate(
    {
      _id: cur._id,
      status: 'PENDING',
      expiresAt: { $gt: now },
      $or: [{ chargeLockUntil: null }, { chargeLockUntil: { $lt: now } }],
    },
    { $set: { chargeLockUntil: new Date(now.getTime() + 30_000) } },
    { returnDocument: 'after' },
  );
  if (!claimed) throw new PaymentError(409, 'PAYMENT_IN_PROGRESS', 'A payment is already being processed.');

  const unlock = () => col.payments().updateOne({ _id: claimed._id }, { $set: { chargeLockUntil: null } });
  let debit: 'APPLIED' | 'DUPLICATE' | 'INSUFFICIENT';
  try {
    debit = await debitForPayment(patientId, claimed);
  } catch (e) {
    await unlock();
    throw e;
  }
  if (debit === 'INSUFFICIENT') {
    await unlock();
    const balanceMinor = (await col.wallets().findOne({ _id: patientId }))?.balanceMinor ?? 0;
    throw new PaymentError(402, 'INSUFFICIENT_BALANCE', 'Your wallet does not have enough money for this payment.', {
      balanceMinor,
      shortfallMinor: Math.max(0, claimed.amountMinor - balanceMinor),
    });
  }

  const at = new Date();
  const done = await col.payments().findOneAndUpdate(
    { _id: claimed._id, status: 'PENDING' },
    {
      $set: { status: 'SUCCEEDED', providerRef: `wallet_${claimed._id}`, paidVia: 'wallet', paidAt: at, chargeLockUntil: null, updatedAt: at, hasPending: true },
      $push: { attemptLog: { at, outcome: 'success' }, pendingEvents: newEvent('PaymentReceived', eventPayload(claimed, { method: 'wallet' })) },
    },
    { returnDocument: 'after' },
  );
  if (done) return toPayment(done);

  // The hold ended (payment voided) while paying: give the money straight back.
  await creditRefund(patientId, claimed);
  throw new PaymentError(409, 'HOLD_EXPIRED', 'The held time expired while paying. Nothing was taken from your wallet. Please book again.');
}
