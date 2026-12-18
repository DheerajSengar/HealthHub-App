// Launch hardening for Billing: a missed visit is refunded, tokens must be for THIS system, bad requests are 4xx.
import { after, before, test } from 'node:test';
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { createServer, Server } from 'node:http';
import { MongoMemoryServer } from 'mongodb-memory-server';
import { exportJWK, generateKeyPair, SignJWT } from 'jose';
import type { Envelope } from '@careconnect/eventbus';
import type { INestApplication } from '@nestjs/common';

let mongo: MongoMemoryServer;
let jwksServer: Server;
let app: INestApplication;
let base = '';
let infra: typeof import('../src/infra');
let repo: typeof import('../src/repository');
let events: typeof import('../src/events');
let providerMod: typeof import('../src/provider');
let privateKey: CryptoKey;
let forgedKey: CryptoKey;
const ISSUER = 'http://identity.test';

const mint = (o: { sub?: string; aud?: string | null; iss?: string; key?: CryptoKey; exp?: string | number } = {}) => {
  let t = new SignJWT({ realm_access: { roles: ['patient'] } }).setProtectedHeader({ alg: 'RS256', kid: 'k1' }).setIssuedAt().setIssuer(o.iss ?? ISSUER).setSubject(o.sub ?? 'pat-1');
  if (o.aud !== null) t = t.setAudience(o.aud ?? 'careconnect');
  return t.setExpirationTime(o.exp ?? '10m').sign(o.key ?? privateKey);
};
const call = (method: string, path: string, token?: string, raw?: string) =>
  fetch(base + path, { method, headers: { 'content-type': 'application/json', ...(token ? { authorization: `Bearer ${token}` } : {}) }, body: raw });
const evt = (type: string, payload: Record<string, unknown>): Envelope => ({ eventId: randomUUID(), type, version: 1, occurredAt: new Date().toISOString(), payload });

before(async () => {
  const pair = await generateKeyPair('RS256');
  privateKey = pair.privateKey;
  forgedKey = (await generateKeyPair('RS256')).privateKey;
  const jwk = { ...(await exportJWK(pair.publicKey)), kid: 'k1', alg: 'RS256', use: 'sig' };
  jwksServer = createServer((_req, res) => {
    res.setHeader('content-type', 'application/json');
    res.end(JSON.stringify({ keys: [jwk] }));
  });
  await new Promise<void>((r) => jwksServer.listen(0, '127.0.0.1', r));

  mongo = await MongoMemoryServer.create();
  process.env.MONGO_URL = mongo.getUri();
  process.env.MONGO_DB = 'billing_hardening_test';
  process.env.PAYMENTS_SANDBOX = '1';
  process.env.JWKS_URL = `http://127.0.0.1:${(jwksServer.address() as { port: number }).port}/jwks.json`;
  process.env.JWT_ISSUER = ISSUER;
  infra = await import('../src/infra');
  repo = await import('../src/repository');
  events = await import('../src/events');
  providerMod = await import('../src/provider');
  await infra.connectDb();

  const { NestFactory } = await import('@nestjs/core');
  const { Module } = await import('@nestjs/common');
  const { PaymentErrorFilter, PaymentsController, WalletController } = await import('../src/payments.controller');
  class TestModule {}
  Module({ controllers: [PaymentsController, WalletController] })(TestModule);
  app = await NestFactory.create(TestModule, { logger: ['error'] });
  app.useGlobalFilters(new PaymentErrorFilter());
  await app.listen(0);
  base = `http://127.0.0.1:${(app.getHttpServer().address() as { port: number }).port}`;
});

after(async () => {
  await app?.close();
  await infra?.client.close();
  await mongo?.stop();
  await new Promise((r) => jwksServer?.close(r));
});

test('Billing listens for missed visits, and a paid visit that never happened is refunded in full, once', async () => {
  assert.ok(events.BILLING_EVENT_TYPES.includes('AppointmentNoShow'));
  const refunds: string[] = [];
  providerMod.setProviderForTests({
    name: 'counting',
    charge: async (r) => ({ ok: true, providerRef: `cnt_${r.paymentId}` }),
    refund: async (_providerRef, _amountMinor, idempotencyKey) => {
      refunds.push(idempotencyKey);
      return { refundRef: `ref_${idempotencyKey}` };
    },
  });

  const appointmentId = randomUUID();
  await events.handleAppointmentEvent(evt('AppointmentHeld', { appointmentId, patientId: 'pat-ns', feeMinor: 80000, currency: 'INR', holdTtlMs: 600_000 }));
  await repo.pay('pat-ns', appointmentId, 'success');
  const missed = evt('AppointmentNoShow', { appointmentId, patientId: 'pat-ns', feeMinor: 80000, currency: 'INR', reason: 'NOT_STARTED' });
  await events.handleAppointmentEvent(missed);
  await events.handleAppointmentEvent(missed); // redelivered
  const d = (await infra.col.payments().findOne({ appointmentId }))!;
  assert.equal(d.status, 'REFUNDED');
  assert.equal(d.pendingEvents.filter((e) => e.type === 'PaymentRefunded').length, 1, 'refunded exactly once');
  assert.equal(refunds.length, 1);
  providerMod.resetProvider();
});

test('a token must be for THIS system: wrong audience, no audience, wrong issuer, expired, untrusted key: all 401', async () => {
  assert.equal((await call('GET', '/v1/payments/mine', await mint())).status, 200);
  const bad: [string, string][] = [
    ['another audience', await mint({ aud: 'some-other-app' })],
    ['no audience', await mint({ aud: null })],
    ['another issuer', await mint({ iss: 'http://evil.test' })],
    ['expired', await mint({ exp: Math.floor(Date.now() / 1000) - 60 })],
    ['an untrusted key', await mint({ key: forgedKey })],
  ];
  for (const [label, token] of bad) assert.equal((await call('GET', '/v1/payments/mine', token)).status, 401, label);
  assert.equal((await call('GET', '/v1/wallet', await mint({ aud: 'some-other-app' }))).status, 401, 'the wallet too');
});

test('an oversized body is 413 and malformed JSON is 400 with a fixed message (never an echo, never a 500)', async () => {
  const token = await mint();
  const big = await call('POST', '/v1/wallet/topups', token, JSON.stringify({ amountMinor: 1000, junk: 'x'.repeat(300_000) }));
  assert.equal(big.status, 413);
  const broken = await call('POST', '/v1/wallet/topups', token, '{"amountMinor": 1000, "note": "do-not-echo"');
  assert.equal(broken.status, 400);
  const text = await broken.text();
  assert.doesNotMatch(text, /do-not-echo|SyntaxError|node_modules/);
  assert.equal(JSON.parse(text).message, 'The request body is not valid JSON');
});
