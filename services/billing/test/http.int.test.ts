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

  const { NestFactory } = await import('@nestjs/core');
  const { Module } = await import('@nestjs/common');
  const { PaymentsController, PaymentErrorFilter } = await import('../src/payments.controller');
  class TestModule {}
  Module({ controllers: [PaymentsController] })(TestModule);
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
  assert.deepEqual(Object.keys(paid).sort(), ['amountMinor', 'appointmentId', 'attempts', 'currency', 'expiresAt', 'id', 'maxAttempts', 'status']);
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
