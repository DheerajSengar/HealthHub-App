// The wallet against a real (in-memory, standalone) MongoDB. These are the money rules:
// never overdrawn, never credited twice, refunds go back where the money came from, and a debit that never
// completed is always given back.
import { after, before, beforeEach, test } from 'node:test';
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { MongoMemoryServer } from 'mongodb-memory-server';
import type { Envelope } from '@careconnect/eventbus';
import type { ChargeRequest, ChargeResult, PaymentProvider } from '../src/provider';

let mongo: MongoMemoryServer;
let infra: typeof import('../src/infra');
let repo: typeof import('../src/repository');
let wallet: typeof import('../src/wallet');
let providerMod: typeof import('../src/provider');

before(async () => {
  mongo = await MongoMemoryServer.create();
  process.env.MONGO_URL = mongo.getUri();
  process.env.MONGO_DB = 'billing_wallet_test';
  process.env.PAYMENTS_SANDBOX = '1';
  infra = await import('../src/infra');
  repo = await import('../src/repository');
  wallet = await import('../src/wallet');
  providerMod = await import('../src/provider');
  await infra.connectDb();
});
after(async () => {
  await infra?.client.close();
  await mongo?.stop();
});

class CountingProvider implements PaymentProvider {
  readonly name = 'counting';
  charges: ChargeRequest[] = [];
  refunds: string[] = [];
  failWith?: Error;
  async charge(req: ChargeRequest): Promise<ChargeResult> {
    this.charges.push(req);
    if (this.failWith) throw this.failWith;
    return req.simulate === 'decline' ? { ok: false, code: 'card_declined' } : { ok: true, providerRef: `cnt_${req.paymentId}_${req.attempt}` };
  }
  async refund(_ref: string, _amount: number, key: string) {
    this.refunds.push(key);
    return { refundRef: `r_${key}` };
  }
}

let provider: CountingProvider;
beforeEach(() => {
  provider = new CountingProvider();
  providerMod.setProviderForTests(provider);
});

const evt = (type: string, payload: Record<string, unknown>): Envelope => ({
  eventId: randomUUID(),
  type,
  version: 1,
  occurredAt: new Date().toISOString(),
  payload,
});
const held = (appointmentId: string, patientId: string, feeMinor: number) =>
  evt('AppointmentHeld', { appointmentId, patientId, feeMinor, currency: 'INR', holdTtlMs: 600_000 });
const closed = (type: 'AppointmentCancelled' | 'AppointmentExpired', appointmentId: string, patientId: string, feeMinor: number) =>
  evt(type, { appointmentId, patientId, feeMinor, currency: 'INR' });

const newUser = () => `user-${randomUUID()}`;
async function newPayment(patientId: string, fee = 80_000) {
  const appointmentId = randomUUID();
  await repo.onAppointmentHeld(held(appointmentId, patientId, fee));
  return appointmentId;
}
const fund = (userId: string, amountMinor: number, key = `seed:${randomUUID()}`) =>
  wallet.applyEntry(userId, { key, kind: 'REWARD', amountMinor });
const balance = async (userId: string) => (await wallet.getWallet(userId)).balanceMinor;
const walletDoc = (userId: string) => infra.col.wallets().findOne({ _id: userId });
const paymentDoc = (appointmentId: string) => infra.col.payments().findOne({ appointmentId });
const code = async (p: Promise<unknown>) => {
  try {
    await p;
  } catch (e) {
    if (e instanceof repo.PaymentError) return e.code;
    throw e;
  }
  return 'OK';
};

// ------------------------------------------------------------------ the ledger itself

test('a person who never used the wallet has an empty one, and reading does not create it', async () => {
  const u = newUser();
  const w = await wallet.getWallet(u);
  assert.equal(w.balanceMinor, 0);
  assert.deepEqual(w.entries, []);
  assert.equal(w.currency, 'INR');
  assert.equal(await walletDoc(u), null);
});

test('the same entry key applied twice changes the balance once', async () => {
  const u = newUser();
  const a = await wallet.applyEntry(u, { key: 'k1', kind: 'REWARD', amountMinor: 20_000 });
  const b = await wallet.applyEntry(u, { key: 'k1', kind: 'REWARD', amountMinor: 20_000 });
  assert.equal(a.result, 'APPLIED');
  assert.equal(b.result, 'DUPLICATE');
  assert.equal(await balance(u), 20_000);
  assert.equal((await walletDoc(u))!.entries.length, 1);
});

test('every entry records the balance after it, and queues one event with ids and amounts only', async () => {
  const u = newUser();
  await fund(u, 30_000);
  await wallet.applyEntry(u, { key: 'spend', kind: 'PAYMENT', amountMinor: 10_000, ref: { paymentId: 'p1' } });
  const w = await walletDoc(u);
  assert.deepEqual(w!.entries.map((e) => [e.deltaMinor, e.balanceAfterMinor]), [[30_000, 30_000], [-10_000, 20_000]]);
  assert.deepEqual(w!.pendingEvents.map((e) => e.type), ['WalletCredited', 'WalletDebited']);
  assert.equal(w!.pendingEvents[1].payload.balanceMinor, 20_000);
  assert.deepEqual(Object.keys(w!.pendingEvents[1].payload).sort(), ['amountMinor', 'balanceMinor', 'kind', 'userId']);
});

test('a key or reference that looks like a field path or operator is stored as plain text', async () => {
  const u = newUser();
  await wallet.applyEntry(u, { key: '$balanceMinor', kind: 'REWARD', amountMinor: 10_000, ref: { note: '$entries' } });
  const w = await walletDoc(u);
  assert.equal(w!.entries[0].key, '$balanceMinor');
  assert.deepEqual(w!.entries[0].ref, { note: '$entries' });
  assert.equal(w!.balanceMinor, 10_000);
});

test('a debit larger than the balance is refused and changes nothing', async () => {
  const u = newUser();
  await fund(u, 10_000);
  const r = await wallet.applyEntry(u, { key: 'big', kind: 'PAYMENT', amountMinor: 10_001 });
  assert.equal(r.result, 'INSUFFICIENT');
  assert.equal(await balance(u), 10_000);
  assert.equal((await walletDoc(u))!.entries.length, 1);
});

test('twenty simultaneous debits can never overdraw: exactly as many succeed as the money covers', async () => {
  const u = newUser();
  await fund(u, 50_000);
  const results = await Promise.all(Array.from({ length: 20 }, (_, i) => wallet.applyEntry(u, { key: `d${i}`, kind: 'PAYMENT', amountMinor: 15_000 })));
  assert.equal(results.filter((r) => r.result === 'APPLIED').length, 3);
  assert.equal(results.filter((r) => r.result === 'INSUFFICIENT').length, 17);
  assert.equal(await balance(u), 5_000);
  const w = await walletDoc(u);
  assert.ok(w!.entries.every((e) => e.balanceAfterMinor >= 0), 'the balance was never negative at any point');
});

test('the same debit sent twenty times at once takes the money once', async () => {
  const u = newUser();
  await fund(u, 50_000);
  const results = await Promise.all(Array.from({ length: 20 }, () => wallet.applyEntry(u, { key: 'same', kind: 'PAYMENT', amountMinor: 15_000 })));
  assert.equal(results.filter((r) => r.result === 'APPLIED').length, 1);
  assert.equal(await balance(u), 35_000);
});

test('history keeps the newest 200 entries but the balance counts every one', async () => {
  const u = newUser();
  for (let i = 1; i <= 205; i++) await fund(u, 100, `c${i}`);
  const w = await walletDoc(u);
  assert.equal(w!.balanceMinor, 20_500);
  assert.equal(w!.entries.length, 200);
  assert.equal(w!.entries[0].key, 'c6');
  const view = await wallet.getWallet(u, 3);
  assert.deepEqual(view.entries.map((e) => e.id), ['c205', 'c204', 'c203'], 'newest first');
});

test('a wallet event reaches the bus once and is then cleared', async () => {
  const u = newUser();
  await fund(u, 10_000);
  const seen: Envelope[] = [];
  await infra.relayOnce(async (e) => void seen.push(e));
  const mine = seen.filter((e) => e.payload.userId === u);
  assert.equal(mine.length, 1);
  assert.equal(mine[0].type, 'WalletCredited');
  assert.equal((await walletDoc(u))!.hasPending, false);
  const again: Envelope[] = [];
  await infra.relayOnce(async (e) => void again.push(e));
  assert.equal(again.filter((e) => e.payload.userId === u).length, 0, 'not published twice');
});

// ------------------------------------------------------------------ adding money

test('adding money charges the gateway and credits the wallet', async () => {
  const u = newUser();
  const w = await wallet.topUp(u, { topupId: randomUUID(), amountMinor: 50_000 });
  assert.equal(w.balanceMinor, 50_000);
  assert.equal(w.entries[0].kind, 'TOPUP');
  assert.equal(w.entries[0].amountMinor, 50_000);
  assert.equal(provider.charges.length, 1);
  assert.equal(provider.charges[0].amountMinor, 50_000);
  assert.equal(w.canTopUp, true);
});

test('repeating a top-up with the same id (a retry after a lost connection) adds the money once and charges once', async () => {
  const u = newUser();
  const topupId = randomUUID();
  await wallet.topUp(u, { topupId, amountMinor: 50_000 });
  const again = await wallet.topUp(u, { topupId, amountMinor: 50_000 });
  assert.equal(again.balanceMinor, 50_000);
  assert.equal(provider.charges.length, 1);
  assert.equal(again.entries.length, 1);
});

test('a retry that arrives after the app died between charge and credit still credits exactly once', async () => {
  const u = newUser();
  const topupId = randomUUID();
  // The gateway took the money (idempotent per topup id) but the credit never happened...
  await provider.charge({ paymentId: `topup:${topupId}`, attempt: 1, amountMinor: 20_000, currency: 'INR' });
  assert.equal(await balance(u), 0);
  // ...so the app's retry with the same id finishes the job.
  const w = await wallet.topUp(u, { topupId, amountMinor: 20_000 });
  assert.equal(w.balanceMinor, 20_000);
  assert.equal(provider.charges[1].paymentId, provider.charges[0].paymentId, 'the gateway sees the same id both times and can dedupe');
});

test('bad top-ups are refused with a code and nothing is charged', async () => {
  const u = newUser();
  const id = () => randomUUID();
  assert.equal(await code(wallet.topUp(u, { topupId: id(), amountMinor: 9_999 })), 'BELOW_MINIMUM');
  assert.equal(await code(wallet.topUp(u, { topupId: id(), amountMinor: 500_001 })), 'ABOVE_MAXIMUM');
  assert.equal(await code(wallet.topUp(u, { topupId: id(), amountMinor: 20_000.5 })), 'INVALID_AMOUNT');
  assert.equal(await code(wallet.topUp(u, { topupId: id(), amountMinor: '20000' })), 'INVALID_AMOUNT');
  assert.equal(await code(wallet.topUp(u, { topupId: 'not-a-uuid', amountMinor: 20_000 })), 'VALIDATION');
  assert.equal(await code(wallet.topUp(u, { amountMinor: 20_000 })), 'VALIDATION');
  assert.equal(await code(wallet.topUp(u, { topupId: id(), amountMinor: 20_000, simulate: 'maybe' })), 'VALIDATION');
  assert.equal(provider.charges.length, 0);
  assert.equal(await balance(u), 0);
});

test('a declined card adds nothing, and the same top-up can be tried again with another card', async () => {
  const u = newUser();
  const topupId = randomUUID();
  assert.equal(await code(wallet.topUp(u, { topupId, amountMinor: 20_000, simulate: 'decline' })), 'PAYMENT_DECLINED');
  assert.equal(await balance(u), 0);
  const w = await wallet.topUp(u, { topupId, amountMinor: 20_000, simulate: 'success' });
  assert.equal(w.balanceMinor, 20_000);
});

test('a gateway outage adds nothing and says you were not charged', async () => {
  const u = newUser();
  provider.failWith = new Error('boom');
  try {
    await wallet.topUp(u, { topupId: randomUUID(), amountMinor: 20_000 });
    assert.fail('should have thrown');
  } catch (e) {
    assert.ok(e instanceof repo.PaymentError);
    assert.equal(e.code, 'PROVIDER_ERROR');
    assert.equal(e.status, 502);
    assert.ok(!e.message.includes('boom'), 'no internals in the message');
  }
  assert.equal(await balance(u), 0);
});

test('adding money is refused (501) when no gateway is configured, but the balance can still be read', async () => {
  providerMod.setProviderForTests(undefined);
  const saved = process.env.PAYMENTS_SANDBOX;
  process.env.PAYMENTS_SANDBOX = '0';
  try {
    const u = newUser();
    await fund(u, 10_000);
    assert.equal(await code(wallet.topUp(u, { topupId: randomUUID(), amountMinor: 20_000 })), 'PAYMENTS_NOT_CONFIGURED');
    const w = await wallet.getWallet(u);
    assert.equal(w.balanceMinor, 10_000);
    assert.equal(w.canTopUp, false);
  } finally {
    process.env.PAYMENTS_SANDBOX = saved;
  }
});

test('a wallet cannot be filled past its maximum', async () => {
  const u = newUser();
  await wallet.topUp(u, { topupId: randomUUID(), amountMinor: 500_000 });
  await wallet.topUp(u, { topupId: randomUUID(), amountMinor: 450_000 });
  assert.equal(await code(wallet.topUp(u, { topupId: randomUUID(), amountMinor: 100_000 })), 'WALLET_LIMIT');
  assert.equal(await balance(u), 950_000);
  assert.equal(provider.charges.length, 2, 'the refused one was never charged');
});

test('three simultaneous top-ups that cannot all fit: the wallet stops at the maximum and any extra charge is given back', async () => {
  const u = newUser();
  const results = await Promise.allSettled(Array.from({ length: 3 }, () => wallet.topUp(u, { topupId: randomUUID(), amountMinor: 500_000 })));
  assert.equal(await balance(u), 1_000_000);
  assert.equal(results.filter((r) => r.status === 'fulfilled').length, 2);
  const rejected = results.filter((r): r is PromiseRejectedResult => r.status === 'rejected');
  assert.equal(rejected.length, 1);
  assert.equal((rejected[0].reason as { code: string }).code, 'WALLET_LIMIT');
  assert.equal(provider.charges.length - provider.refunds.length, 2, 'every charge that did not become wallet money was refunded');
});

// ------------------------------------------------------------------ paying from the wallet

test('paying from the wallet takes the money, confirms the payment and emits one PaymentReceived (method wallet)', async () => {
  const u = newUser();
  await fund(u, 100_000);
  const id = await newPayment(u, 80_000);
  const p = await repo.payWithWallet(u, id);
  assert.equal(p.status, 'SUCCEEDED');
  assert.equal(p.method, 'wallet');
  assert.equal(await balance(u), 20_000);
  const doc = await paymentDoc(id);
  assert.deepEqual(doc!.pendingEvents.map((e) => e.type), ['PaymentReceived']);
  assert.equal(doc!.pendingEvents[0].payload.method, 'wallet');
  assert.equal(provider.charges.length, 0, 'the card gateway was not involved');
  const w = await wallet.getWallet(u);
  assert.equal(w.entries[0].kind, 'PAYMENT');
  assert.equal(w.entries[0].amountMinor, -80_000);
});

test('paying twice, even five at once, takes the money once', async () => {
  const u = newUser();
  await fund(u, 100_000);
  const id = await newPayment(u, 80_000);
  const results = await Promise.allSettled(Array.from({ length: 5 }, () => repo.payWithWallet(u, id)));
  assert.ok(results.some((r) => r.status === 'fulfilled'));
  assert.equal(await balance(u), 20_000);
  const again = await repo.payWithWallet(u, id);
  assert.equal(again.status, 'SUCCEEDED');
  assert.equal(await balance(u), 20_000);
  assert.deepEqual((await paymentDoc(id))!.pendingEvents.map((e) => e.type), ['PaymentReceived']);
});

test('not enough money: a clear 402 that changes nothing, uses no card attempt, and the payment can still be paid', async () => {
  const u = newUser();
  await fund(u, 30_000);
  const id = await newPayment(u, 80_000);
  try {
    await repo.payWithWallet(u, id);
    assert.fail('should have thrown');
  } catch (e) {
    assert.ok(e instanceof repo.PaymentError);
    assert.equal(e.status, 402);
    assert.equal(e.code, 'INSUFFICIENT_BALANCE');
    assert.equal(e.details.balanceMinor, 30_000);
    assert.equal(e.details.shortfallMinor, 50_000);
  }
  const doc = await paymentDoc(id);
  assert.equal(doc!.status, 'PENDING');
  assert.equal(doc!.attempts, 0);
  assert.equal(doc!.chargeLockUntil, null, 'the payment is not left locked');
  assert.equal(await balance(u), 30_000);

  await fund(u, 50_000);
  assert.equal((await repo.payWithWallet(u, id)).status, 'SUCCEEDED');
  assert.equal(await balance(u), 0);
});

test("someone else's appointment cannot be paid from your wallet", async () => {
  const owner = newUser();
  const other = newUser();
  await fund(other, 100_000);
  const id = await newPayment(owner, 80_000);
  assert.equal(await code(repo.payWithWallet(other, id)), 'PAYMENT_NOT_READY', 'looks like it does not exist');
  assert.equal(await balance(other), 100_000);
});

test('a payment whose hold has ended cannot be paid from the wallet', async () => {
  const u = newUser();
  await fund(u, 100_000);
  const id = await newPayment(u, 80_000);
  await infra.col.payments().updateOne({ appointmentId: id }, { $set: { expiresAt: new Date(Date.now() - 1000) } });
  assert.equal(await code(repo.payWithWallet(u, id)), 'HOLD_EXPIRED');
  assert.equal(await balance(u), 100_000);
});

test('once the card has been declined three times the payment is failed for good: the wallet cannot revive it and nothing is taken', async () => {
  const u = newUser();
  await fund(u, 100_000);
  const id = await newPayment(u, 80_000);
  for (let i = 0; i < 3; i++) await code(repo.pay(u, id, 'decline'));
  assert.equal(await code(repo.payWithWallet(u, id)), 'NOT_PAYABLE');
  assert.equal(await balance(u), 100_000);
});

test('a free appointment needs no payment at all and reports method free', async () => {
  const u = newUser();
  const id = await newPayment(u, 0);
  const p = await repo.getForAppointment(u, id);
  assert.equal(p.status, 'SUCCEEDED');
  assert.equal(p.method, 'free');
});

// ------------------------------------------------------------------ refunds go back where the money came from

test('cancelling a visit paid from the wallet returns the money to the wallet, not to a card', async () => {
  const u = newUser();
  await fund(u, 100_000);
  const id = await newPayment(u, 80_000);
  await repo.payWithWallet(u, id);
  assert.equal(await balance(u), 20_000);

  await repo.onAppointmentClosedEvent(closed('AppointmentCancelled', id, u, 80_000));
  assert.equal(await balance(u), 100_000);
  assert.equal(provider.refunds.length, 0, 'the card gateway was not asked to refund anything');
  const doc = await paymentDoc(id);
  assert.equal(doc!.status, 'REFUNDED');
  const refundedEvent = doc!.pendingEvents.find((e) => e.type === 'PaymentRefunded');
  assert.equal(refundedEvent!.payload.refundedTo, 'wallet');
  const w = await wallet.getWallet(u);
  assert.deepEqual(w.entries.map((e) => e.kind), ['REFUND', 'PAYMENT', 'REWARD']);
});

test('the same cancellation delivered twice refunds the wallet once', async () => {
  const u = newUser();
  await fund(u, 100_000);
  const id = await newPayment(u, 80_000);
  await repo.payWithWallet(u, id);
  const e = closed('AppointmentCancelled', id, u, 80_000);
  await repo.onAppointmentClosedEvent(e);
  await repo.onAppointmentClosedEvent(e);
  await repo.onAppointmentClosedEvent(closed('AppointmentExpired', id, u, 80_000));
  assert.equal(await balance(u), 100_000);
});

test('a refund repairs itself: if it was credited but the payment was not yet marked refunded, redelivery finishes without paying twice', async () => {
  const u = newUser();
  await fund(u, 100_000);
  const id = await newPayment(u, 80_000);
  const paid = await repo.payWithWallet(u, id);
  // The refund credit happened, then the process died before the payment was marked REFUNDED:
  await wallet.creditRefund(u, { _id: paid.id, appointmentId: id, amountMinor: 80_000 });
  assert.equal(await balance(u), 100_000);
  await repo.onAppointmentClosedEvent(closed('AppointmentCancelled', id, u, 80_000));
  assert.equal(await balance(u), 100_000, 'not credited a second time');
  assert.equal((await paymentDoc(id))!.status, 'REFUNDED');
});

test('cancelling a visit paid by card still refunds through the gateway and leaves the wallet alone', async () => {
  const u = newUser();
  const id = await newPayment(u, 80_000);
  const paid = await repo.pay(u, id, 'success');
  assert.equal(paid.method, 'online');
  await repo.onAppointmentClosedEvent(closed('AppointmentCancelled', id, u, 80_000));
  assert.equal(provider.refunds.length, 1);
  assert.equal(await balance(u), 0);
  assert.equal(await walletDoc(u), null, 'no wallet was even created');
  const refundedEvent = (await paymentDoc(id))!.pendingEvents.find((e) => e.type === 'PaymentRefunded');
  assert.equal(refundedEvent!.payload.refundedTo, 'original');
});

test('money taken by a wallet payment that never completed is given back when the hold expires', async () => {
  const u = newUser();
  await fund(u, 100_000);
  const id = await newPayment(u, 80_000);
  const doc = (await paymentDoc(id))!;
  // The process died right after taking the money, before marking the payment paid:
  assert.equal(await wallet.debitForPayment(u, doc), 'APPLIED');
  assert.equal(await balance(u), 20_000);
  assert.equal((await paymentDoc(id))!.status, 'PENDING');

  await repo.onAppointmentClosedEvent(closed('AppointmentExpired', id, u, 80_000));
  assert.equal((await paymentDoc(id))!.status, 'VOID');
  assert.equal(await balance(u), 100_000, 'the money is back');
  await repo.onAppointmentClosedEvent(closed('AppointmentExpired', id, u, 80_000));
  assert.equal(await balance(u), 100_000, 'and only once');
});

test('the person can simply tap Pay again after that crash: the money was already taken, so it is not taken twice', async () => {
  const u = newUser();
  await fund(u, 100_000);
  const id = await newPayment(u, 80_000);
  await wallet.debitForPayment(u, (await paymentDoc(id))!);
  const p = await repo.payWithWallet(u, id);
  assert.equal(p.status, 'SUCCEEDED');
  assert.equal(await balance(u), 20_000, 'charged once, not twice');
});

test('releasing a debit that never happened, or one already returned, does nothing', async () => {
  const u = newUser();
  await fund(u, 10_000);
  assert.equal(await wallet.releaseDebit(u, randomUUID()), false);
  assert.equal(await wallet.releaseDebit(newUser(), randomUUID()), false, 'a wallet that does not exist');
  assert.equal(await balance(u), 10_000);
});
