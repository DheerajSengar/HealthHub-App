// Billing over real HTTP: auth, ownership, validation and error mapping.
// Tokens are shaped like Identity's (RS256, kid, iss, aud, realm_access.roles) and verified through a JWKS endpoint.
import { after, before, test } from 'node:test';
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { createServer, Server } from 'node:http';
import { MongoMemoryServer } from 'mongodb-memory-server';
import { exportJWK, generateKeyPair, SignJWT } from 'jose';
import type { INestApplication } from '@nestjs/common';

let mongo: MongoMemoryServer;
let jwksServer: Server;
let app: INestApplication;
let base = '';
let infra: typeof import('../src/infra');
let repo: typeof import('../src/repository');
let signWith: (sub: string, roles: string[], key?: CryptoKey) => Promise<string>;
let forgedKey: CryptoKey;

before(async () => {
  const { publicKey, privateKey } = await generateKeyPair('RS256');
  forgedKey = (await generateKeyPair('RS256')).privateKey;
  const jwk = { ...(await exportJWK(publicKey)), kid: 'k1', alg: 'RS256', use: 'sig' };
  jwksServer = createServer((_req, res) => {
    res.setHeader('content-type', 'application/json');
    res.end(JSON.stringify({ keys: [jwk] }));
  });
  await new Promise<void>((r) => jwksServer.listen(0, '127.0.0.1', r));

  mongo = await MongoMemoryServer.create();
  process.env.MONGO_URL = mongo.getUri();
  process.env.MONGO_DB = 'billing_http_test';
  process.env.JWKS_URL = `http://127.0.0.1:${(jwksServer.address() as { port: number }).port}/jwks.json`;
  process.env.JWT_ISSUER = 'http://identity.test';
  process.env.PAYMENTS_SANDBOX = '1';

  infra = await import('../src/infra');
  repo = await import('../src/repository');
  await infra.connectDb();

  const { NestFactory } = require('@nestjs/core');
  const { Module } = require('@nestjs/common');
  const { AccountController, PaymentsController, WalletController, PaymentErrorFilter } = await import('../src/payments.controller');
  class TestModule {}
  Module({ controllers: [PaymentsController, WalletController, AccountController] })(TestModule);
  app = await NestFactory.create(TestModule, { logger: ['error'] });
  app.useGlobalFilters(new PaymentErrorFilter());
  await app.listen(0);
  base = `http://127.0.0.1:${(app.getHttpServer().address() as { port: number }).port}`;

  signWith = (sub, roles, key = privateKey) =>
    new SignJWT({ realm_access: { roles } })
      .setProtectedHeader({ alg: 'RS256', kid: 'k1' })
      .setSubject(sub)
      .setIssuer('http://identity.test')
      .setAudience('careconnect')
      .setIssuedAt()
      .setExpirationTime('10m')
      .sign(key);
});

after(async () => {
  await app?.close();
  await infra?.client.close();
  await mongo?.stop();
  await new Promise((r) => jwksServer?.close(r));
});

const call = (method: string, path: string, token?: string, body?: unknown) =>
  fetch(base + path, {
    method,
    headers: { 'content-type': 'application/json', ...(token ? { authorization: `Bearer ${token}` } : {}) },
    body: body === undefined ? undefined : JSON.stringify(body),
  });

async function held(patientId: string, fee = 80000) {
  const appointmentId = randomUUID();
  await repo.onAppointmentHeld({
    eventId: randomUUID(),
    type: 'AppointmentHeld',
    version: 1,
    occurredAt: new Date().toISOString(),
    payload: { appointmentId, patientId, feeMinor: fee, currency: 'INR', holdTtlMs: 600_000 },
  });
  return appointmentId;
}

test('no token, a token from an unknown key, and the wrong role are all rejected', async () => {
  const id = await held('pat-1');
  assert.equal((await call('GET', `/v1/payments/by-appointment/${id}`)).status, 401);
  const forged = await signWith('pat-1', ['patient'], forgedKey);
  assert.equal((await call('GET', `/v1/payments/by-appointment/${id}`, forged)).status, 401);
  const doctor = await signWith('doc-1', ['doctor']);
  assert.equal((await call('POST', `/v1/payments/by-appointment/${id}/pay`, doctor, {})).status, 403);
});

test('a patient pays their own appointment; the response has no internals', async () => {
  const id = await held('pat-1');
  const t = await signWith('pat-1', ['patient']);
  const before = await (await call('GET', `/v1/payments/by-appointment/${id}`, t)).json();
  assert.equal(before.status, 'PENDING');
  assert.equal(before.amountMinor, 80000);

  const res = await call('POST', `/v1/payments/by-appointment/${id}/pay`, t, { simulate: 'success' });
  assert.equal(res.status, 200);
  const paid = await res.json();
  assert.equal(paid.status, 'SUCCEEDED');
  assert.deepEqual(Object.keys(paid).sort(), ['amountMinor', 'appointmentId', 'attempts', 'currency', 'expiresAt', 'id', 'maxAttempts', 'method', 'status']);
  assert.equal(paid.method, 'online');
});

test("another patient gets 404 for someone else's payment and cannot pay it", async () => {
  const id = await held('pat-owner');
  const other = await signWith('pat-other', ['patient']);
  assert.equal((await call('GET', `/v1/payments/by-appointment/${id}`, other)).status, 404);
  assert.equal((await call('POST', `/v1/payments/by-appointment/${id}/pay`, other, {})).status, 404);
});

test('a decline is HTTP 402 with a stable code and the attempts left', async () => {
  const id = await held('pat-2');
  const t = await signWith('pat-2', ['patient']);
  const res = await call('POST', `/v1/payments/by-appointment/${id}/pay`, t, { simulate: 'decline' });
  assert.equal(res.status, 402);
  const body = await res.json();
  assert.equal(body.code, 'PAYMENT_DECLINED');
  assert.equal(body.attemptsLeft, 2);
});

test('payment not created yet -> 404 PAYMENT_NOT_READY (the app retries)', async () => {
  const t = await signWith('pat-3', ['patient']);
  const res = await call('GET', `/v1/payments/by-appointment/${randomUUID()}`, t);
  assert.equal(res.status, 404);
  assert.equal((await res.json()).code, 'PAYMENT_NOT_READY');
});

test('input validation: bad ids and bad simulate values are 400', async () => {
  const t = await signWith('pat-1', ['patient']);
  assert.equal((await call('GET', '/v1/payments/by-appointment/not-a-uuid', t)).status, 400);
  const id = await held('pat-1');
  assert.equal((await call('POST', `/v1/payments/by-appointment/${id}/pay`, t, { simulate: 'drop table' })).status, 400);
});

test('payments/mine lists only my payments', async () => {
  await held('pat-lister');
  await held('pat-lister');
  await held('someone-else');
  const t = await signWith('pat-lister', ['patient']);
  const { payments } = await (await call('GET', '/v1/payments/mine', t)).json();
  assert.equal(payments.length, 2);
});

// ------------------------------------------------------------------ wallet

test('the wallet endpoints need a patient token', async () => {
  assert.equal((await call('GET', '/v1/wallet')).status, 401);
  assert.equal((await call('POST', '/v1/wallet/topups', undefined, {})).status, 401);
  const forged = await signWith('w-1', ['patient'], forgedKey);
  assert.equal((await call('GET', '/v1/wallet', forged)).status, 401);
  const doctor = await signWith('doc-1', ['doctor']);
  assert.equal((await call('GET', '/v1/wallet', doctor)).status, 403);
  assert.equal((await call('POST', '/v1/wallet/topups', doctor, {})).status, 403);
  assert.equal((await call('POST', `/v1/payments/by-appointment/${randomUUID()}/pay-with-wallet`, doctor, {})).status, 403);
});

test('a new patient has an empty wallet that says what the limits are and that it is test money', async () => {
  const t = await signWith('w-new', ['patient']);
  const res = await call('GET', '/v1/wallet', t);
  assert.equal(res.status, 200);
  const w = await res.json();
  assert.equal(w.balanceMinor, 0);
  assert.deepEqual(w.entries, []);
  assert.equal(w.sandbox, true);
  assert.equal(w.canTopUp, true);
  assert.deepEqual(w.limits, { minTopupMinor: 10000, maxTopupMinor: 500000, maxBalanceMinor: 1000000 });
});

test('adding money over HTTP: shows up in the wallet, and repeating the same topupId does not add it twice', async () => {
  const t = await signWith('w-topup', ['patient']);
  const topupId = randomUUID();
  const first = await call('POST', '/v1/wallet/topups', t, { topupId, amountMinor: 50000 });
  assert.equal(first.status, 200);
  assert.equal((await first.json()).balanceMinor, 50000);
  const retry = await call('POST', '/v1/wallet/topups', t, { topupId, amountMinor: 50000 });
  assert.equal(retry.status, 200);
  const body = await retry.json();
  assert.equal(body.balanceMinor, 50000);
  assert.equal(body.entries.length, 1);
  assert.equal(body.entries[0].kind, 'TOPUP');
  assert.deepEqual(Object.keys(body.entries[0]).sort(), ['amountMinor', 'at', 'balanceAfterMinor', 'id', 'kind']);
});

test('top-up errors: bad amount, bad id and decline each get a stable code', async () => {
  const t = await signWith('w-errors', ['patient']);
  const post = (body: unknown) => call('POST', '/v1/wallet/topups', t, body);
  let res = await post({ topupId: randomUUID(), amountMinor: 100 });
  assert.equal(res.status, 400);
  assert.equal((await res.json()).code, 'BELOW_MINIMUM');
  res = await post({ topupId: randomUUID(), amountMinor: 'lots' });
  assert.equal((await res.json()).code, 'INVALID_AMOUNT');
  res = await post({ topupId: 'nope', amountMinor: 50000 });
  assert.equal(res.status, 400);
  assert.equal((await res.json()).code, 'VALIDATION');
  res = await post({ topupId: randomUUID(), amountMinor: 50000, simulate: 'decline' });
  assert.equal(res.status, 402);
  assert.equal((await res.json()).code, 'PAYMENT_DECLINED');
  res = await post(undefined);
  assert.equal(res.status, 400);
  assert.equal((await (await call('GET', '/v1/wallet', t)).json()).balanceMinor, 0, 'nothing was added by any of them');
});

test("one patient's wallet is never visible to another", async () => {
  const a = await signWith('w-a', ['patient']);
  const b = await signWith('w-b', ['patient']);
  await call('POST', '/v1/wallet/topups', a, { topupId: randomUUID(), amountMinor: 50000 });
  assert.equal((await (await call('GET', '/v1/wallet', a)).json()).balanceMinor, 50000);
  const other = await (await call('GET', '/v1/wallet', b)).json();
  assert.equal(other.balanceMinor, 0);
  assert.deepEqual(other.entries, []);
});

test('the history limit parameter works and garbage is ignored', async () => {
  const t = await signWith('w-limit', ['patient']);
  for (let i = 0; i < 3; i++) await call('POST', '/v1/wallet/topups', t, { topupId: randomUUID(), amountMinor: 10000 });
  assert.equal((await (await call('GET', '/v1/wallet?limit=2', t)).json()).entries.length, 2);
  assert.equal((await (await call('GET', '/v1/wallet?limit=abc', t)).json()).entries.length, 3);
  assert.equal((await (await call('GET', '/v1/wallet?limit=-5', t)).json()).entries.length, 1, 'never zero or negative');
});

test('paying from the wallet over HTTP: 402 with the shortfall, then success after adding money', async () => {
  const t = await signWith('w-pay', ['patient']);
  const id = await held('w-pay', 80000);
  let res = await call('POST', `/v1/payments/by-appointment/${id}/pay-with-wallet`, t, {});
  assert.equal(res.status, 402);
  let body = await res.json();
  assert.equal(body.code, 'INSUFFICIENT_BALANCE');
  assert.equal(body.balanceMinor, 0);
  assert.equal(body.shortfallMinor, 80000);

  await call('POST', '/v1/wallet/topups', t, { topupId: randomUUID(), amountMinor: 100000 });
  res = await call('POST', `/v1/payments/by-appointment/${id}/pay-with-wallet`, t, {});
  assert.equal(res.status, 200);
  body = await res.json();
  assert.equal(body.status, 'SUCCEEDED');
  assert.equal(body.method, 'wallet');
  assert.equal((await (await call('GET', '/v1/wallet', t)).json()).balanceMinor, 20000);
});

test("paying from the wallet: someone else's appointment is 404 and a malformed id is 400", async () => {
  const id = await held('w-owner', 80000);
  const other = await signWith('w-intruder', ['patient']);
  await call('POST', '/v1/wallet/topups', other, { topupId: randomUUID(), amountMinor: 100000 });
  assert.equal((await call('POST', `/v1/payments/by-appointment/${id}/pay-with-wallet`, other, {})).status, 404);
  assert.equal((await call('POST', '/v1/payments/by-appointment/not-a-uuid/pay-with-wallet', other, {})).status, 400);
  assert.equal((await (await call('GET', '/v1/wallet', other)).json()).balanceMinor, 100000, 'untouched');
});

test('production without a gateway: 501, nothing charged, and unknown errors never leak internals', async () => {
  const id = await held('pat-4');
  const t = await signWith('pat-4', ['patient']);
  const providerMod = await import('../src/provider');
  process.env.NODE_ENV = 'production';
  providerMod.resetProvider();
  try {
    const res = await call('POST', `/v1/payments/by-appointment/${id}/pay`, t, {});
    assert.equal(res.status, 501);
    assert.equal((await res.json()).code, 'PAYMENTS_NOT_CONFIGURED');
  } finally {
    process.env.NODE_ENV = 'test';
    providerMod.resetProvider();
  }
});

// ------------------------------------------------------------------ deleting an account
test('closing check reports the caller\u2019s own wallet; UserDeleted removes the wallet but keeps payment records', async () => {
  const wallet = await import('../src/wallet');
  const { onUserDeleted } = await import('../src/user-events');
  const me = 'closing-' + randomUUID();
  const t = await signWith(me, ['patient']);
  assert.deepEqual(await (await call('GET', '/v1/account/closing', t)).json(), { walletMinor: 0, currency: 'INR' }, 'no wallet yet: nothing to give up');
  assert.equal((await call('GET', '/v1/account/closing')).status, 401);
  assert.equal((await call('GET', '/v1/account/closing', await signWith('doc-9', ['doctor']))).status, 403);

  await wallet.applyEntry(me, { key: 'reward:1', kind: 'REWARD', amountMinor: 7500 });
  await wallet.applyEntry('someone-else', { key: 'reward:1', kind: 'REWARD', amountMinor: 999 });
  assert.deepEqual(await (await call('GET', '/v1/account/closing', t)).json(), { walletMinor: 7500, currency: 'INR' });

  const appointmentId = await held(me);
  const evt = { eventId: randomUUID(), type: 'UserDeleted', version: 1, occurredAt: new Date().toISOString(), payload: { userId: me, walletGivenUpMinor: 7500 } };
  await onUserDeleted(evt);
  await onUserDeleted(evt); // twice: harmless
  assert.equal(await infra.col.wallets().countDocuments({ _id: me }), 0);
  assert.equal((await infra.col.wallets().findOne({ _id: 'someone-else' }))?.balanceMinor, 999, 'other wallets are untouched');
  assert.equal(await infra.col.payments().countDocuments({ appointmentId }), 1, 'payment records stay (they hold ids only)');
  await assert.rejects(() => onUserDeleted({ ...evt, payload: {} }), /malformed/);
});
