// The real-gateway flow (Razorpay) end to end over HTTP, against a stand-in for Razorpay's API (see fake-razorpay.ts).
import { after, before, beforeEach, test } from 'node:test';
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { createServer, Server } from 'node:http';
import { MongoMemoryServer } from 'mongodb-memory-server';
import { exportJWK, generateKeyPair, SignJWT } from 'jose';
import type { INestApplication } from '@nestjs/common';
import { FakeRazorpay } from './fake-razorpay';

let mongo: MongoMemoryServer;
let jwksServer: Server;
let app: INestApplication;
let base = '';
const gateway = new FakeRazorpay();
let infra: typeof import('../src/infra');
let repo: typeof import('../src/repository');
let providerMod: typeof import('../src/provider');
let wallet: typeof import('../src/wallet');
let sign: (sub: string, roles?: string[]) => Promise<string>;

before(async () => {
  await gateway.start();
  const { publicKey, privateKey } = await generateKeyPair('RS256');
  const jwk = { ...(await exportJWK(publicKey)), kid: 'k1', alg: 'RS256', use: 'sig' };
  jwksServer = createServer((_q, res) => res.setHeader('content-type', 'application/json').end(JSON.stringify({ keys: [jwk] })));
  await new Promise<void>((r) => jwksServer.listen(0, '127.0.0.1', r));
  mongo = await MongoMemoryServer.create();
  Object.assign(process.env, {
    MONGO_URL: mongo.getUri(),
    MONGO_DB: 'billing_razorpay_test',
    JWKS_URL: `http://127.0.0.1:${(jwksServer.address() as { port: number }).port}/jwks.json`,
    JWT_ISSUER: 'http://identity.test',
    RAZORPAY_KEY_ID: gateway.keyId,
    RAZORPAY_KEY_SECRET: gateway.keySecret,
    RAZORPAY_WEBHOOK_SECRET: gateway.webhookSecret,
    RAZORPAY_API_BASE: gateway.url,
  });
  delete process.env.PAYMENTS_SANDBOX;
  infra = await import('../src/infra');
  repo = await import('../src/repository');
  providerMod = await import('../src/provider');
  wallet = await import('../src/wallet');
  await infra.connectDb();
  const { NestFactory } = require('@nestjs/core');
  const { Module } = require('@nestjs/common');
  const { AccountController, PaymentsController, WalletController, WebhookController, PaymentErrorFilter } = await import('../src/payments.controller');
  class TestModule {}
  Module({ controllers: [PaymentsController, WalletController, AccountController, WebhookController] })(TestModule);
  app = await NestFactory.create(TestModule, { logger: ['error'], rawBody: true });
  app.useGlobalFilters(new PaymentErrorFilter());
  await app.listen(0);
  base = `http://127.0.0.1:${(app.getHttpServer().address() as { port: number }).port}`;
  sign = (sub, roles = ['patient']) =>
    new SignJWT({ realm_access: { roles } }).setProtectedHeader({ alg: 'RS256', kid: 'k1' }).setSubject(sub).setIssuer('http://identity.test').setAudience('careconnect').setIssuedAt().setExpirationTime('10m').sign(privateKey);
});
beforeEach(() => {
  gateway.failWith = null;
  providerMod.resetProvider();
});
after(async () => {
  await app?.close();
  await infra?.client.close();
  await mongo?.stop();
  await gateway.stop();
  await new Promise((r) => jwksServer?.close(r));
});

const call = (method: string, path: string, token?: string, body?: unknown) =>
  fetch(base + path, { method, headers: { 'content-type': 'application/json', ...(token ? { authorization: `Bearer ${token}` } : {}) }, body: body === undefined ? undefined : JSON.stringify(body) });
const webhook = (raw: string, signature?: string) =>
  fetch(base + '/v1/webhooks/razorpay', { method: 'POST', headers: { 'content-type': 'application/json', ...(signature ? { 'x-razorpay-signature': signature } : {}) }, body: raw });

async function held(patientId: string, fee = 80000) {
  const appointmentId = randomUUID();
  await repo.onAppointmentHeld({
    eventId: randomUUID(), type: 'AppointmentHeld', version: 1, occurredAt: new Date().toISOString(),
    payload: { appointmentId, patientId, feeMinor: fee, currency: 'INR', holdTtlMs: 600_000 },
  });
  return appointmentId;
}
const close = (type: string, appointmentId: string, patientId: string, feeMinor = 80000) =>
  repo.onAppointmentClosedEvent({ eventId: randomUUID(), type, version: 1, occurredAt: new Date().toISOString(), payload: { appointmentId, patientId, feeMinor, currency: 'INR' } });
const received = async (appointmentId: string) =>
  ((await infra.col.payments().findOne({ appointmentId }))?.pendingEvents ?? []).filter((e) => e.type === 'PaymentReceived').length;
const checkout = async (patient: string, appointmentId: string) => (await call('POST', `/v1/payments/by-appointment/${appointmentId}/checkout`, await sign(patient))).json();
const confirm = async (patient: string, appointmentId: string, order: string, payment: { id: string }, signature?: string) =>
  call('POST', `/v1/payments/by-appointment/${appointmentId}/confirm`, await sign(patient), {
    razorpayOrderId: order, razorpayPaymentId: payment.id, razorpaySignature: signature ?? gateway.checkoutSignature(order, payment.id),
  });

// ------------------------------------------------------------------ configuration
test('the app is told to use Razorpay; the direct pay and direct top-up endpoints refuse (USE_CHECKOUT)', async () => {
  const t = await sign('rz-1');
  assert.deepEqual(await (await call('GET', '/v1/payments/config', t)).json(), { gateway: 'razorpay' });
  const id = await held('rz-1');
  const pay = await call('POST', `/v1/payments/by-appointment/${id}/pay`, t, { simulate: 'success' });
  assert.equal(pay.status, 409);
  assert.equal((await pay.json()).code, 'USE_CHECKOUT');
  const top = await call('POST', '/v1/wallet/topups', t, { topupId: randomUUID(), amountMinor: 10000 });
  assert.equal((await top.json()).code, 'USE_CHECKOUT');
  const w = await (await call('GET', '/v1/wallet', t)).json();
  assert.equal(w.gateway, 'razorpay');
  assert.equal(w.sandbox, false);
  assert.equal(w.canTopUp, true);
});

test('the gateway settings are checked at start-up: incomplete, a live key on a laptop, a test override in production', async () => {
  const { razorpayFromEnv } = await import('../src/razorpay');
  assert.equal(razorpayFromEnv({}), null);
  assert.throws(() => razorpayFromEnv({ RAZORPAY_KEY_ID: 'rzp_test_abc' }), /RAZORPAY_KEY_SECRET/);
  assert.throws(() => razorpayFromEnv({ RAZORPAY_KEY_ID: 'abc', RAZORPAY_KEY_SECRET: 's', RAZORPAY_WEBHOOK_SECRET: 'w' }), /rzp_test_/);
  assert.throws(() => razorpayFromEnv({ RAZORPAY_KEY_ID: 'rzp_live_abc', RAZORPAY_KEY_SECRET: 's', RAZORPAY_WEBHOOK_SECRET: 'w', NODE_ENV: 'development' }), /only accepted when NODE_ENV=production/);
  assert.ok(razorpayFromEnv({ RAZORPAY_KEY_ID: 'rzp_live_abc', RAZORPAY_KEY_SECRET: 's', RAZORPAY_WEBHOOK_SECRET: 'w', NODE_ENV: 'production' }));
  assert.throws(() => razorpayFromEnv({ RAZORPAY_KEY_ID: 'rzp_live_abc', RAZORPAY_KEY_SECRET: 's', RAZORPAY_WEBHOOK_SECRET: 'w', NODE_ENV: 'production', RAZORPAY_API_BASE: 'http://x' }), /tests only/);
});

// ------------------------------------------------------------------ paying for a visit
test('checkout creates ONE order however often it is asked, exposes only the public key, and only for your own visit', async () => {
  const id = await held('rz-2');
  const before = gateway.calls.filter((c) => c === 'POST /v1/orders').length;
  const [a, b] = await Promise.all([checkout('rz-2', id), checkout('rz-2', id)].map((p) => p.catch(() => null)));
  const c = await checkout('rz-2', id);
  const orders = [a, b, c].filter((x) => x?.orderId);
  assert.ok(orders.length >= 1);
  for (const o of orders) assert.equal(o.orderId, c.orderId);
  assert.equal(gateway.calls.filter((x) => x === 'POST /v1/orders').length - before, 1, 'one order at the gateway');
  assert.deepEqual(Object.keys(c).sort(), ['amountMinor', 'currency', 'keyId', 'orderId']);
  assert.equal(c.keyId, gateway.keyId);
  assert.equal(c.amountMinor, 80000);
  assert.doesNotMatch(JSON.stringify(c), new RegExp(gateway.keySecret));
  assert.equal((await call('POST', `/v1/payments/by-appointment/${id}/checkout`, await sign('someone-else'))).status, 404);
  assert.equal((await call('POST', `/v1/payments/by-appointment/${id}/checkout`, await sign('doc-1', ['doctor']))).status, 403);
});

test('a paid checkout confirms the visit once, and confirming again (or the webhook) changes nothing', async () => {
  const id = await held('rz-3');
  const { orderId } = await checkout('rz-3', id);
  const paid = gateway.pay(orderId, 'captured');
  const res = await confirm('rz-3', id, orderId, paid);
  assert.equal(res.status, 200);
  const p = await res.json();
  assert.equal(p.status, 'SUCCEEDED');
  assert.equal(p.method, 'online');
  assert.equal(await received(id), 1);

  assert.equal((await confirm('rz-3', id, orderId, paid)).status, 200, 'the app can ask again');
  const hook = gateway.webhook('payment.captured', paid);
  assert.equal((await webhook(hook.raw, hook.signature)).status, 200);
  assert.equal(await received(id), 1, 'exactly one PaymentReceived');
  assert.equal((await infra.col.payments().findOne({ appointmentId: id }))?.providerRef, paid.id);
  assert.equal((await call('POST', `/v1/payments/by-appointment/${id}/checkout`, await sign('rz-3'))).status, 409, 'nothing more to pay');
});

test('a result the server cannot verify is refused and changes nothing', async () => {
  const id = await held('rz-4');
  const { orderId } = await checkout('rz-4', id);
  const paid = gateway.pay(orderId, 'captured');
  const forged = await confirm('rz-4', id, orderId, paid, 'f'.repeat(64));
  assert.equal(forged.status, 400);
  assert.equal((await forged.json()).code, 'BAD_SIGNATURE');
  assert.equal((await confirm('rz-4', id, orderId, paid, 'not-hex')).status, 400);
  assert.equal((await confirm('rz-4', id, 'order_Other0001', paid)).status, 400, 'a different order id');
  assert.equal((await call('POST', `/v1/payments/by-appointment/${id}/confirm`, await sign('rz-4'), {})).status, 400);
  assert.equal((await infra.col.payments().findOne({ appointmentId: id }))?.status, 'PENDING');

  // a genuinely signed payment, but for a DIFFERENT (cheaper) order: the amount check catches it
  const cheap = await held('rz-4', 10000);
  const cheapOrder = (await checkout('rz-4', cheap)).orderId;
  const cheapPayment = gateway.pay(cheapOrder, 'captured');
  gateway.payments.set(cheapPayment.id, { ...cheapPayment, order_id: orderId }); // it claims to belong to the dearer order
  const mismatch = await confirm('rz-4', id, orderId, cheapPayment);
  assert.equal(mismatch.status, 409);
  assert.equal((await mismatch.json()).code, 'PAYMENT_MISMATCH');
  assert.equal((await infra.col.payments().findOne({ appointmentId: id }))?.status, 'PENDING');
});

test('a failed or unfinished payment is not accepted, and the person can try again on the same order', async () => {
  const id = await held('rz-5');
  const { orderId } = await checkout('rz-5', id);
  const failed = gateway.pay(orderId, 'failed');
  const r = await confirm('rz-5', id, orderId, failed);
  assert.equal(r.status, 409);
  assert.equal((await r.json()).code, 'PAYMENT_NOT_COMPLETED');
  const hook = gateway.webhook('payment.failed', failed);
  assert.equal((await webhook(hook.raw, hook.signature)).status, 200);
  const doc = await infra.col.payments().findOne({ appointmentId: id });
  assert.equal(doc?.status, 'PENDING');
  assert.equal(doc?.attemptLog.at(-1)?.outcome, 'decline');

  assert.equal((await checkout('rz-5', id)).orderId, orderId, 'same order, second attempt');
  const second = gateway.pay(orderId, 'captured');
  assert.equal((await (await confirm('rz-5', id, orderId, second)).json()).status, 'SUCCEEDED');
});

test('a payment the gateway only authorised is captured by the server', async () => {
  const id = await held('rz-6');
  const { orderId } = await checkout('rz-6', id);
  const authorised = gateway.pay(orderId, 'authorized');
  assert.equal((await (await confirm('rz-6', id, orderId, authorised)).json()).status, 'SUCCEEDED');
  assert.equal(gateway.payments.get(authorised.id)?.status, 'captured');
});

// ------------------------------------------------------------------ the webhook alone (the app died after paying)
test('the webhook settles a payment by itself; it needs a valid signature over the exact bytes and no token', async () => {
  const id = await held('rz-7');
  const { orderId } = await checkout('rz-7', id);
  const paid = gateway.pay(orderId, 'captured');
  const hook = gateway.webhook('payment.captured', paid);

  assert.equal((await webhook(hook.raw)).status, 400, 'no signature');
  assert.equal((await webhook(hook.raw, 'a'.repeat(64))).status, 400, 'wrong signature');
  assert.equal((await webhook(hook.raw + ' ', hook.signature)).status, 400, 'a body changed by one byte');
  assert.equal((await infra.col.payments().findOne({ appointmentId: id }))?.status, 'PENDING');

  assert.equal((await webhook(hook.raw, hook.signature)).status, 200);
  assert.equal((await infra.col.payments().findOne({ appointmentId: id }))?.status, 'SUCCEEDED');
  assert.equal((await webhook(hook.raw, hook.signature)).status, 200, 'delivered again');
  assert.equal(await received(id), 1);

  const other = gateway.pay(orderId, 'captured');
  const unknown = gateway.webhook('payment.captured', { ...other, order_id: 'order_NeverHeard01' });
  assert.equal((await webhook(unknown.raw, unknown.signature)).status, 200, 'an order we do not know is ignored, not retried forever');
  const noise = gateway.webhook('refund.processed', other);
  assert.equal((await webhook(noise.raw, noise.signature)).status, 200);
});

test('webhooks and checkout stay dormant when no gateway is configured', async () => {
  const saved = { ...process.env };
  for (const k of ['RAZORPAY_KEY_ID', 'RAZORPAY_KEY_SECRET', 'RAZORPAY_WEBHOOK_SECRET', 'RAZORPAY_API_BASE']) delete process.env[k];
  providerMod.resetProvider();
  try {
    assert.equal((await webhook('{}', 'a'.repeat(64))).status, 404);
    const id = await held('rz-8');
    assert.equal((await call('POST', `/v1/payments/by-appointment/${id}/checkout`, await sign('rz-8'))).status, 409);
    assert.deepEqual(await (await call('GET', '/v1/payments/config', await sign('rz-8'))).json(), { gateway: null });
  } finally {
    Object.assign(process.env, saved);
    providerMod.resetProvider();
  }
});

// ------------------------------------------------------------------ money that arrives when it should not
test('money that arrives after the hold ended is refunded once, and the visit stays released', async () => {
  const id = await held('rz-9');
  const { orderId } = await checkout('rz-9', id);
  await close('AppointmentExpired', id, 'rz-9'); // the hold ran out
  const late = gateway.pay(orderId, 'captured');
  const hook = gateway.webhook('payment.captured', late);
  assert.equal((await webhook(hook.raw, hook.signature)).status, 200);
  assert.equal((await webhook(hook.raw, hook.signature)).status, 200, 'delivered twice');
  assert.equal(gateway.refunds.filter((r) => r.paymentId === late.id).length, 1, 'refunded once');
  assert.equal((await infra.col.payments().findOne({ appointmentId: id }))?.status, 'VOID');
  assert.equal(await received(id), 0);

  const viaApp = await confirm('rz-9', id, orderId, late);
  assert.equal(viaApp.status, 409);
  assert.equal((await viaApp.json()).code, 'HOLD_EXPIRED');
});

test('paying twice for one visit: the second payment is given back', async () => {
  const id = await held('rz-10');
  const { orderId } = await checkout('rz-10', id);
  const first = gateway.pay(orderId, 'captured');
  const second = gateway.pay(orderId, 'captured');
  assert.equal((await confirm('rz-10', id, orderId, first)).status, 200);
  const again = gateway.webhook('payment.captured', second);
  assert.equal((await webhook(again.raw, again.signature)).status, 200);
  assert.equal(gateway.refunds.filter((r) => r.paymentId === second.id).length, 1);
  assert.equal(gateway.refunds.filter((r) => r.paymentId === first.id).length, 0);
  assert.equal((await infra.col.payments().findOne({ appointmentId: id }))?.providerRef, first.id);
});

test('cancelling a visit paid through the gateway refunds it through the gateway, once', async () => {
  const id = await held('rz-11');
  const { orderId } = await checkout('rz-11', id);
  const paid = gateway.pay(orderId, 'captured');
  await confirm('rz-11', id, orderId, paid);
  await close('AppointmentCancelled', id, 'rz-11');
  await close('AppointmentCancelled', id, 'rz-11'); // delivered twice
  assert.equal(gateway.refunds.filter((r) => r.paymentId === paid.id).length, 1);
  const doc = await infra.col.payments().findOne({ appointmentId: id });
  assert.equal(doc?.status, 'REFUNDED');
  assert.match(doc?.refundRef ?? '', /^rfnd_/);
});

test('a refund the gateway says already happened counts as done', async () => {
  const id = await held('rz-12');
  const { orderId } = await checkout('rz-12', id);
  const paid = gateway.pay(orderId, 'captured');
  await confirm('rz-12', id, orderId, paid);
  gateway.payments.get(paid.id)!.status = 'refunded'; // refunded by hand in the dashboard
  await close('AppointmentCancelled', id, 'rz-12');
  assert.equal((await infra.col.payments().findOne({ appointmentId: id }))?.status, 'REFUNDED');
});

test('a gateway outage when starting checkout is a clear 502, leaves nothing stuck, and the next try works', async () => {
  const id = await held('rz-13');
  gateway.failWith = 500;
  const down = await call('POST', `/v1/payments/by-appointment/${id}/checkout`, await sign('rz-13'));
  assert.equal(down.status, 502);
  assert.equal((await down.json()).code, 'PROVIDER_ERROR');
  gateway.failWith = null;
  assert.ok((await checkout('rz-13', id)).orderId, 'no lock left behind');
});

// ------------------------------------------------------------------ wallet top-ups
test('a wallet top-up through checkout credits the wallet once, however the result arrives', async () => {
  const user = 'rz-top-1';
  const t = await sign(user);
  const topupId = randomUUID();
  const start = await call('POST', '/v1/wallet/topups/checkout', t, { topupId, amountMinor: 50000 });
  assert.equal(start.status, 200);
  const { orderId, amountMinor, keyId } = await start.json();
  assert.equal(amountMinor, 50000);
  assert.equal(keyId, gateway.keyId);
  assert.equal((await (await call('POST', '/v1/wallet/topups/checkout', t, { topupId, amountMinor: 50000 })).json()).orderId, orderId, 'a retry finds the same order');
  assert.equal((await call('POST', '/v1/wallet/topups/checkout', t, { topupId, amountMinor: 60000 })).status, 409, 'same id, different amount');
  assert.equal((await call('POST', '/v1/wallet/topups/checkout', t, { topupId: randomUUID(), amountMinor: 50 })).status, 400, 'below the minimum');

  const paid = gateway.pay(orderId, 'captured');
  const body = { topupId, razorpayOrderId: orderId, razorpayPaymentId: paid.id, razorpaySignature: gateway.checkoutSignature(orderId, paid.id) };
  assert.equal((await call('POST', '/v1/wallet/topups/confirm', await sign('intruder'), body)).status, 404, 'not yours');
  assert.equal((await call('POST', '/v1/wallet/topups/confirm', t, { ...body, razorpaySignature: '0'.repeat(64) })).status, 400);
  assert.equal((await wallet.getWallet(user)).balanceMinor, 0);

  const done = await call('POST', '/v1/wallet/topups/confirm', t, body);
  assert.equal(done.status, 200);
  assert.equal((await done.json()).balanceMinor, 50000);
  assert.equal((await call('POST', '/v1/wallet/topups/confirm', t, body)).status, 200, 'asked again');
  const hook = gateway.webhook('payment.captured', paid);
  assert.equal((await webhook(hook.raw, hook.signature)).status, 200);
  assert.equal((await wallet.getWallet(user)).balanceMinor, 50000, 'credited exactly once');
  assert.equal((await wallet.getWallet(user)).entries.filter((e) => e.kind === 'TOPUP').length, 1);
});

test('a top-up whose app died is still credited by the webhook', async () => {
  const user = 'rz-top-2';
  const t = await sign(user);
  const topupId = randomUUID();
  const { orderId } = await (await call('POST', '/v1/wallet/topups/checkout', t, { topupId, amountMinor: 20000 })).json();
  const hook = gateway.webhook('payment.captured', gateway.pay(orderId, 'captured'));
  assert.equal((await webhook(hook.raw, hook.signature)).status, 200);
  assert.equal((await wallet.getWallet(user)).balanceMinor, 20000);
});

test('a top-up that would overfill the wallet is given back', async () => {
  const user = 'rz-top-3';
  const t = await sign(user);
  await wallet.applyEntry(user, { key: 'reward:fill', kind: 'REWARD', amountMinor: 950_000 });
  const topupId = randomUUID();
  const start = await call('POST', '/v1/wallet/topups/checkout', t, { topupId, amountMinor: 30000 });
  assert.equal(start.status, 200, 'it fit when it was started: 9,500 + 300 = 9,800');
  const { orderId } = await start.json();
  await wallet.applyEntry(user, { key: 'reward:more', kind: 'REWARD', amountMinor: 50_000 }); // meanwhile another credit arrives
  const paid = gateway.pay(orderId, 'captured');
  const hook = gateway.webhook('payment.captured', paid);
  assert.equal((await webhook(hook.raw, hook.signature)).status, 200);
  assert.equal((await wallet.getWallet(user)).balanceMinor, 1_000_000, 'unchanged');
  assert.equal(gateway.refunds.filter((r) => r.paymentId === paid.id).length, 1);
});
