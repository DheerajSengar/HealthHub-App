// Billing against a real (in-memory, standalone) MongoDB. Covers the money rules: no double charge, no charge for a
// dead hold, refunds on cancellation, and compensation when events arrive late or out of order.
import { after, before, beforeEach, test } from 'node:test';
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { MongoMemoryServer } from 'mongodb-memory-server';
import { NonRetryableError } from '@careconnect/eventbus';
import type { Envelope } from '@careconnect/eventbus';
import type { ChargeRequest, ChargeResult, PaymentProvider } from '../src/provider';

let mongo: MongoMemoryServer;
let infra: typeof import('../src/infra');
let repo: typeof import('../src/repository');
let providerMod: typeof import('../src/provider');

before(async () => {
  mongo = await MongoMemoryServer.create();
  process.env.MONGO_URL = mongo.getUri();
  process.env.MONGO_DB = 'billing_test';
  process.env.PAYMENTS_SANDBOX = '1';
  infra = await import('../src/infra');
  repo = await import('../src/repository');
  providerMod = await import('../src/provider');
  await infra.connectDb();
});
after(async () => {
  await infra?.client.close();
  await mongo?.stop();
});
beforeEach(() => providerMod.resetProvider());

const evt = (type: string, payload: Record<string, unknown>, occurredAt = new Date()): Envelope => ({
  eventId: randomUUID(),
  type,
  version: 1,
  occurredAt: occurredAt.toISOString(),
  payload,
});

const heldEvent = (appointmentId: string, patientId: string, feeMinor = 80000, occurredAt = new Date()) =>
  evt('AppointmentHeld', { appointmentId, patientId, feeMinor, currency: 'INR', holdTtlMs: 600_000 }, occurredAt);

const closedEvent = (type: 'AppointmentCancelled' | 'AppointmentExpired', appointmentId: string, patientId: string, feeMinor = 80000) =>
  evt(type, { appointmentId, patientId, feeMinor, currency: 'INR' });

async function newPayment(patientId = 'pat-1', fee = 80000, occurredAt = new Date()) {
  const appointmentId = randomUUID();
  await repo.onAppointmentHeld(heldEvent(appointmentId, patientId, fee, occurredAt));
  return appointmentId;
}

const doc = (appointmentId: string) => infra.col.payments().findOne({ appointmentId });
const eventTypes = async (appointmentId: string) => (await doc(appointmentId))!.pendingEvents.map((e) => e.type);
const code = async (p: Promise<unknown>) => {
  try {
    await p;
  } catch (e) {
    if (e instanceof repo.PaymentError) return e.code;
    throw e;
  }
  return 'OK';
};

class CountingProvider implements PaymentProvider {
  readonly name = 'counting';
  charges: ChargeRequest[] = [];
  refunds: string[] = [];
  gate?: Promise<void>;
  failWith?: Error;
  async charge(req: ChargeRequest): Promise<ChargeResult> {
    this.charges.push(req);
    if (this.gate) await this.gate;
    if (this.failWith) throw this.failWith;
    return req.simulate === 'decline' ? { ok: false, code: 'card_declined' } : { ok: true, providerRef: `cnt_${req.paymentId}_${req.attempt}` };
  }
  async refund(_ref: string, _amount: number, key: string) {
    this.refunds.push(key);
    return { refundRef: `r_${key}` };
  }
}

test('a held appointment creates exactly one PENDING payment, even if the event is delivered twice', async () => {
  const appointmentId = randomUUID();
  const e = heldEvent(appointmentId, 'pat-1');
  await repo.onAppointmentHeld(e);
  await repo.onAppointmentHeld(e);
  await repo.onAppointmentHeld(heldEvent(appointmentId, 'pat-1')); // a different eventId for the same appointment
  assert.equal(await infra.col.payments().countDocuments({ appointmentId }), 1);
  const p = await repo.getForAppointment('pat-1', appointmentId);
  assert.equal(p.status, 'PENDING');
  assert.equal(p.amountMinor, 80000);
  assert.equal(p.maxAttempts, 3);
});

test('paying succeeds once and emits exactly one PaymentReceived; paying again is a harmless no-op', async () => {
  const id = await newPayment();
  const paid = await repo.pay('pat-1', id, 'success');
  assert.equal(paid.status, 'SUCCEEDED');
  const again = await repo.pay('pat-1', id, 'success');
  assert.equal(again.status, 'SUCCEEDED');
  assert.deepEqual(await eventTypes(id), ['PaymentReceived']);
  const received = (await doc(id))!.pendingEvents[0].payload;
  assert.equal(received.appointmentId, id);
  assert.equal(received.amountMinor, 80000);
  assert.ok(!JSON.stringify(received).match(/card|number|cvv/i), 'no card data in events');
});

test('five simultaneous pay calls charge the gateway exactly once', async () => {
  const provider = new CountingProvider();
  providerMod.setProviderForTests(provider);
  const id = await newPayment();
  const results = await Promise.allSettled(Array.from({ length: 5 }, () => repo.pay('pat-1', id, 'success')));
  assert.equal(provider.charges.length, 1, 'one charge');
  assert.ok(results.some((r) => r.status === 'fulfilled'));
  assert.equal((await doc(id))!.status, 'SUCCEEDED');
  assert.deepEqual(await eventTypes(id), ['PaymentReceived']);
});

test('declines keep the hold open; success on a later attempt works', async () => {
  const id = await newPayment();
  const d1 = await repo.pay('pat-1', id, 'decline').catch((e) => e);
  assert.equal(d1.code, 'PAYMENT_DECLINED');
  assert.equal(d1.details.attemptsLeft, 2);
  assert.equal((await doc(id))!.status, 'PENDING');
  const ok = await repo.pay('pat-1', id, 'success');
  assert.equal(ok.status, 'SUCCEEDED');
  assert.equal(ok.attempts, 2);
  assert.deepEqual((await doc(id))!.attemptLog.map((a) => a.outcome), ['decline', 'success']);
});

test('the third decline fails the payment, tells Scheduling (PaymentFailed), and it can never be paid afterwards', async () => {
  const id = await newPayment();
  assert.equal(await code(repo.pay('pat-1', id, 'decline')), 'PAYMENT_DECLINED');
  assert.equal(await code(repo.pay('pat-1', id, 'decline')), 'PAYMENT_DECLINED');
  assert.equal(await code(repo.pay('pat-1', id, 'decline')), 'PAYMENT_FAILED');
  assert.equal((await doc(id))!.status, 'FAILED');
  assert.deepEqual(await eventTypes(id), ['PaymentFailed']);
  assert.equal(await code(repo.pay('pat-1', id, 'success')), 'NOT_PAYABLE');
});

test("a patient cannot see or pay someone else's payment", async () => {
  const id = await newPayment('pat-owner');
  assert.equal(await code(repo.getForAppointment('pat-other', id)), 'PAYMENT_NOT_READY');
  assert.equal(await code(repo.pay('pat-other', id, 'success')), 'PAYMENT_NOT_READY');
  assert.equal((await doc(id))!.status, 'PENDING');
});

test('before the AppointmentHeld event is processed there is no payment yet, and the app is told to retry', async () => {
  assert.equal(await code(repo.getForAppointment('pat-1', randomUUID())), 'PAYMENT_NOT_READY');
});

test('an expired hold cannot be paid (even before the expiry event arrives)', async () => {
  const id = await newPayment('pat-1', 80000, new Date(Date.now() - 20 * 60_000));
  assert.equal(await code(repo.pay('pat-1', id, 'success')), 'HOLD_EXPIRED');
  assert.equal((await doc(id))!.attempts, 0, 'no attempt was taken');
});

test('cancelling after payment refunds in full, once, even if the event is redelivered', async () => {
  const provider = new CountingProvider();
  providerMod.setProviderForTests(provider);
  const id = await newPayment();
  await repo.pay('pat-1', id, 'success');
  const cancel = closedEvent('AppointmentCancelled', id, 'pat-1');
  await repo.onAppointmentClosedEvent(cancel);
  await repo.onAppointmentClosedEvent(cancel);
  const d = (await doc(id))!;
  assert.equal(d.status, 'REFUNDED');
  assert.deepEqual(d.pendingEvents.map((e) => e.type), ['PaymentReceived', 'PaymentRefunded']);
  assert.equal(provider.refunds.length, 1, 'the gateway was asked to refund exactly once');
});

test('an unpaid payment is voided when the appointment expires or is cancelled, and can no longer be paid', async () => {
  const id = await newPayment();
  await repo.onAppointmentClosedEvent(closedEvent('AppointmentExpired', id, 'pat-1'));
  assert.equal((await doc(id))!.status, 'VOID');
  assert.equal(await code(repo.pay('pat-1', id, 'success')), 'NOT_PAYABLE');
  assert.deepEqual(await eventTypes(id), [], 'nothing to refund, no events');
});

test('a late payment on an expired hold is refunded (the saga compensation)', async () => {
  const provider = new CountingProvider();
  providerMod.setProviderForTests(provider);
  const id = await newPayment();
  await repo.pay('pat-1', id, 'success'); // paid just before the hold ran out...
  await repo.onAppointmentClosedEvent(closedEvent('AppointmentExpired', id, 'pat-1')); // ...Scheduling had already expired it
  assert.equal((await doc(id))!.status, 'REFUNDED');
  assert.equal(provider.refunds.length, 1);
});

test('if the close event arrives BEFORE the hold event, the late hold cannot create a payable payment', async () => {
  const appointmentId = randomUUID();
  await repo.onAppointmentClosedEvent(closedEvent('AppointmentCancelled', appointmentId, 'pat-1'));
  await repo.onAppointmentHeld(heldEvent(appointmentId, 'pat-1'));
  assert.equal(await infra.col.payments().countDocuments({ appointmentId }), 1);
  assert.equal((await doc(appointmentId))!.status, 'VOID');
  assert.equal(await code(repo.pay('pat-1', appointmentId, 'success')), 'NOT_PAYABLE');
});

test('the hold ending WHILE the card is being charged refunds the charge and reports it', async () => {
  const provider = new CountingProvider();
  let release!: () => void;
  provider.gate = new Promise<void>((r) => (release = r));
  providerMod.setProviderForTests(provider);
  const id = await newPayment();

  const paying = repo.pay('pat-1', id, 'success');
  while (provider.charges.length === 0) await new Promise((r) => setTimeout(r, 5)); // the charge is in flight
  await repo.onAppointmentClosedEvent(closedEvent('AppointmentExpired', id, 'pat-1')); // slot released meanwhile
  release();

  assert.equal(await code(paying), 'HOLD_EXPIRED');
  assert.equal((await doc(id))!.status, 'VOID');
  assert.equal(provider.refunds.length, 1, 'the money taken during the race went straight back');
  assert.deepEqual(await eventTypes(id), [], 'no PaymentReceived was ever emitted');
});

test('a gateway outage returns a retryable error, releases the lock, and the next attempt works', async () => {
  const provider = new CountingProvider();
  provider.failWith = new Error('gateway down');
  providerMod.setProviderForTests(provider);
  const id = await newPayment();
  const originalError = console.error;
  console.error = () => {};
  try {
    assert.equal(await code(repo.pay('pat-1', id, 'success')), 'PROVIDER_ERROR');
  } finally {
    console.error = originalError;
  }
  provider.failWith = undefined;
  assert.equal((await repo.pay('pat-1', id, 'success')).status, 'SUCCEEDED');
});

test('a free consultation is paid immediately and confirms without a charge', async () => {
  const id = await newPayment('pat-1', 0);
  const d = (await doc(id))!;
  assert.equal(d.status, 'SUCCEEDED');
  assert.deepEqual(await eventTypes(id), ['PaymentReceived']);
});

test('the outbox relay publishes payment events in order, once, and leaves nothing behind', async () => {
  const provider = new CountingProvider();
  providerMod.setProviderForTests(provider);
  const id = await newPayment();
  await repo.pay('pat-1', id, 'success');
  await repo.onAppointmentClosedEvent(closedEvent('AppointmentCancelled', id, 'pat-1'));

  const seen: string[] = [];
  // Drain anything other tests left, then check ours.
  await infra.relayOnce(async (e) => void (e.payload.appointmentId === id && seen.push(e.type)));
  assert.deepEqual(seen, ['PaymentReceived', 'PaymentRefunded']);
  assert.equal((await doc(id))!.hasPending, false);
  assert.equal(await infra.relayOnce(async () => assert.fail('nothing should be left')), 0);
});

test('without the sandbox flag (production default) there is no provider: paying returns 501, nothing is charged', async () => {
  const id = await newPayment();
  delete process.env.PAYMENTS_SANDBOX;
  providerMod.resetProvider();
  try {
    assert.equal(await code(repo.pay('pat-1', id, 'success')), 'PAYMENTS_NOT_CONFIGURED');
    process.env.PAYMENTS_SANDBOX = '1';
    process.env.NODE_ENV = 'production';
    providerMod.resetProvider();
    assert.equal(await code(repo.pay('pat-1', id, 'success')), 'PAYMENTS_NOT_CONFIGURED', 'the flag is ignored in production');
  } finally {
    process.env.PAYMENTS_SANDBOX = '1';
    process.env.NODE_ENV = 'test';
    providerMod.resetProvider();
  }
  assert.equal((await doc(id))!.status, 'PENDING');
});

test('malformed events are non-retryable', async () => {
  await assert.rejects(repo.onAppointmentHeld(evt('AppointmentHeld', { appointmentId: 'x' })), NonRetryableError);
  await assert.rejects(repo.onAppointmentHeld(heldEvent(randomUUID(), 'p', -5)), NonRetryableError);
  await assert.rejects(repo.onAppointmentClosedEvent(evt('AppointmentCancelled', {})), NonRetryableError);
});
