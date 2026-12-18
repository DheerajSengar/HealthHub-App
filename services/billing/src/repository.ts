import { randomUUID } from 'node:crypto';
import { Envelope, NonRetryableError } from '@careconnect/eventbus';
import { MAX_ATTEMPTS, PaymentStatus, checkPayable, onAppointmentClosed } from './domain/payment';
import { PaymentDoc, col, newEvent } from './infra';
import { getProvider } from './provider';

/** Carries an HTTP status and a stable machine-readable code (the app switches on `code`, never on the message). */
export class PaymentError extends Error {
  constructor(
    readonly status: number,
    readonly code: string,
    message: string,
    readonly details: Record<string, unknown> = {},
  ) {
    super(message);
  }
}

export interface Payment {
  id: string;
  appointmentId: string;
  status: PaymentStatus;
  amountMinor: number;
  currency: string;
  attempts: number;
  maxAttempts: number;
  expiresAt: string;
}

const toPayment = (d: PaymentDoc): Payment => ({
  id: d._id,
  appointmentId: d.appointmentId,
  status: d.status,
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
    doc.paidAt = now;
    doc.pendingEvents = [newEvent('PaymentReceived', eventPayload(doc))];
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
      if (r.modifiedCount === 1) return;
      continue; // it changed under us (probably just paid): look again
    }
    await refund(cur);
    return;
  }
}

/** Full refund of a SUCCEEDED payment. Idempotent: the provider dedupes on the key and the status update is conditional. */
async function refund(cur: PaymentDoc): Promise<void> {
  const provider = getProvider();
  if (!provider) throw new Error('no payment provider configured: cannot refund'); // retried by the bus
  const { refundRef } = await provider.refund(cur.providerRef ?? '', cur.amountMinor, `refund:${cur._id}`);
  const now = new Date();
  await col.payments().updateOne(
    { _id: cur._id, status: 'SUCCEEDED' },
    {
      $set: { status: 'REFUNDED', refundRef, refundedAt: now, updatedAt: now, hasPending: true },
      $push: { pendingEvents: newEvent('PaymentRefunded', eventPayload(cur)) },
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
    console.error('payment provider error', e);
    throw new PaymentError(502, 'PROVIDER_ERROR', 'The payment service is unavailable. You were not charged; please try again.');
  }

  const at = new Date();
  if (result.ok) {
    const done = await col.payments().findOneAndUpdate(
      { _id: claimed._id, status: 'PENDING' },
      {
        $set: { status: 'SUCCEEDED', providerRef: result.providerRef, paidAt: at, chargeLockUntil: null, updatedAt: at, hasPending: true },
        $push: { attemptLog: { at, outcome: 'success' }, pendingEvents: newEvent('PaymentReceived', eventPayload(claimed)) },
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
