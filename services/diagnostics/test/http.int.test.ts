// The Diagnostics (lab tests) service over HTTP, on an in-memory MongoDB. No network, no real lab.
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { Server, createServer } from 'node:http';
import { after, before, test } from 'node:test';
import type { INestApplication } from '@nestjs/common';
import { SignJWT, exportJWK, generateKeyPair } from 'jose';
import { MongoMemoryServer } from 'mongodb-memory-server';

let mongo: MongoMemoryServer;
let jwks: Server;
let app: INestApplication;
let base = '';
let infra: typeof import('../src/infra');
let orders: typeof import('../src/orders');
let privateKey: CryptoKey;
const ISSUER = 'http://identity.test';

const mint = (sub: string, role = 'patient') =>
  new SignJWT({ realm_access: { roles: [role] } }).setProtectedHeader({ alg: 'RS256', kid: 'k1' }).setIssuedAt().setIssuer(ISSUER).setAudience('careconnect').setSubject(sub).setExpirationTime('10m').sign(privateKey);

async function call(method: string, path: string, token?: string, body?: unknown) {
  const r = await fetch(`${base}/v1/labs${path}`, { method, headers: { 'content-type': 'application/json', ...(token ? { authorization: `Bearer ${token}` } : {}) }, body: body === undefined ? undefined : JSON.stringify(body) });
  const text = await r.text();
  return { status: r.status, json: text ? JSON.parse(text) : null };
}

const address = { contactName: 'Asha Rao', contactPhone: '9876543210', line1: '12 Lake Road', city: 'Pune', state: 'Maharashtra', pincode: '411001' };
const patient = { name: 'Asha Rao', relation: 'self' };

async function person() {
  const id = `pat-${randomUUID()}`;
  const token = await mint(id);
  const slot = async (n = 0) => ((await call('GET', '/slots', token)).json.slots as { startAt: string; left: number }[]).filter((s) => s.left > 0)[n].startAt;
  const book = async (items: string[], over: Record<string, unknown> = {}) =>
    call('POST', '/orders', token, { orderId: randomUUID(), items, patient, address, slotStart: await slot(), ...over });
  return { id, token, slot, book };
}

before(async () => {
  const pair = await generateKeyPair('RS256');
  privateKey = pair.privateKey;
  const jwk = { ...(await exportJWK(pair.publicKey)), kid: 'k1', alg: 'RS256', use: 'sig' };
  jwks = createServer((_q, res) => res.setHeader('content-type', 'application/json').end(JSON.stringify({ keys: [jwk] })));
  await new Promise<void>((r) => jwks.listen(0, '127.0.0.1', r));
  mongo = await MongoMemoryServer.create();
  Object.assign(process.env, {
    MONGO_URL: mongo.getUri(), MONGO_DB: 'diagnostics_test', JWT_ISSUER: ISSUER, LAB_DEMO: '1', NODE_ENV: 'test', LAB_STEP_SECONDS: '1',
    JWKS_URL: `http://127.0.0.1:${(jwks.address() as { port: number }).port}/jwks.json`,
  });
  infra = await import('../src/infra');
  orders = await import('../src/orders');
  await infra.connectDb();
  const { NestFactory } = require('@nestjs/core');
  const { Module } = require('@nestjs/common');
  const { DiagnosticsController, DiagnosticsErrorFilter } = await import('../src/diagnostics.controller');
  class TestModule {}
  Module({ controllers: [DiagnosticsController] })(TestModule);
  app = await NestFactory.create(TestModule, { logger: ['error'] });
  app.useGlobalFilters(new DiagnosticsErrorFilter());
  await app.listen(0);
  base = `http://127.0.0.1:${(app.getHttpServer().address() as { port: number }).port}`;
});
after(async () => {
  await app?.close();
  await infra?.client.close();
  await mongo?.stop();
  await new Promise((r) => jwks?.close(r));
});

test('no token, wrong role: refused', async () => {
  assert.equal((await call('GET', '/catalog')).status, 401);
  assert.equal((await call('GET', '/catalog', await mint('d1', 'doctor'))).status, 403);
});

test('the catalogue can be searched, filtered and opened', async () => {
  const t = await mint('pat-cat');
  const all = (await call('GET', '/catalog', t)).json.items;
  assert.ok(all.length >= 12);
  const sugar = (await call('GET', '/catalog?q=sugar', t)).json.items;
  assert.ok(sugar.length > 0 && sugar.every((i: any) => /sugar/i.test(`${i.name} ${i.about}`)));
  assert.ok((await call('GET', '/catalog?category=Packages', t)).json.items.every((i: any) => i.kind === 'package'));
  const pkg = (await call('GET', '/catalog/pkg-basic', t)).json;
  assert.ok(pkg.includes.length >= 3);
  assert.ok(pkg.fastingHours >= 8, 'a package inherits the longest fast of its tests');
  assert.equal((await call('GET', '/catalog/nope', t)).status, 404);
});

test('slots start after the lead time, and the price is worked out here, not by the app', async () => {
  const p = await person();
  const slots = (await call('GET', '/slots', p.token)).json.slots;
  assert.ok(slots.length > 10);
  assert.ok(new Date(slots[0].startAt).getTime() > Date.now() + 2.9 * 3600_000);
  const r = await p.book(['cbc', 'fbs'], { totalMinor: 1, priceMinor: 1 });
  assert.equal(r.status, 201);
  assert.equal(r.json.subtotalMinor, 35000 + 9000);
  assert.equal(r.json.collectionFeeMinor, 5000, 'under ₹500 pays the collection fee');
  assert.equal(r.json.totalMinor, 49000);
  assert.equal(r.json.status, 'BOOKED');
  assert.equal(r.json.payment.method, 'pay_at_collection');
  const big = await p.book(['pkg-full']);
  assert.equal(big.json.collectionFeeMinor, 0, 'a large order has free collection');
});

test('booking twice with the same order id returns the same order; a different request on that id is refused', async () => {
  const p = await person();
  const body = { orderId: randomUUID(), items: ['cbc'], patient, address, slotStart: await p.slot() };
  const [a, b] = await Promise.all([call('POST', '/orders', p.token, body), call('POST', '/orders', p.token, body)]);
  assert.deepEqual([a.status, b.status].sort(), [200, 201]);
  assert.equal(a.json.id, b.json.id);
  assert.equal((await call('GET', '/orders', p.token)).json.orders.length, 1);
  assert.equal((await call('POST', '/orders', p.token, { ...body, items: ['fbs'] })).status, 422);
});

test('bad bookings are refused with clear codes', async () => {
  const p = await person();
  assert.equal((await p.book([])).status, 400);
  assert.equal((await p.book(['nope'])).json.code, 'UNKNOWN_ITEM');
  assert.equal((await p.book(['cbc', 'pkg-basic'])).json.code, 'DUPLICATE_TEST', 'CBC is already inside the basic package');
  assert.equal((await p.book(['cbc'], { address: { ...address, pincode: '12' } })).status, 400);
  assert.equal((await p.book(['cbc'], { address: { ...address, contactPhone: '12345' } })).status, 400);
  assert.equal((await p.book(['cbc'], { orderId: 'not-a-uuid' })).status, 400);
  assert.equal((await p.book(['cbc'], { slotStart: new Date(Date.now() + 3600_000).toISOString() })).json.code, 'SLOT_INVALID');
  assert.equal((await p.book(['cbc'], { patient: { name: 'A' } })).status, 400);
});

test('a window holds at most its capacity, even when many people book at once', async () => {
  const slotStart = await (await person()).slot(1);
  const people = await Promise.all(Array.from({ length: orders.SLOT_CAPACITY + 3 }, () => person()));
  const rs = await Promise.all(people.map((p) => call('POST', '/orders', p.token, { orderId: randomUUID(), items: ['fbs'], patient, address, slotStart })));
  assert.equal(rs.filter((r) => r.status === 201).length, orders.SLOT_CAPACITY);
  assert.ok(rs.filter((r) => r.status !== 201).every((r) => r.json.code === 'SLOT_FULL'));
  const left = (await call('GET', '/slots', people[0].token)).json.slots.find((s: any) => s.startAt === slotStart).left;
  assert.equal(left, 0);
});

test('cancelling gives the place back, and asking twice is harmless', async () => {
  const p = await person();
  const slotStart = await p.slot(2);
  const r = await p.book(['cbc'], { slotStart });
  const before = (await call('GET', '/slots', p.token)).json.slots.find((s: any) => s.startAt === slotStart).left;
  const c = await call('POST', `/orders/${r.json.id}/cancel`, p.token);
  assert.equal(c.json.status, 'CANCELLED');
  assert.equal(c.json.payment.status, 'void');
  assert.equal((await call('POST', `/orders/${r.json.id}/cancel`, p.token)).status, 200);
  const after = (await call('GET', '/slots', p.token)).json.slots.find((s: any) => s.startAt === slotStart).left;
  assert.equal(after, before + 1, 'given back once, not twice');
});

test('another person can neither see, cancel nor read the report of my order', async () => {
  const [a, b] = [await person(), await person()];
  const r = await a.book(['cbc']);
  assert.equal((await call('GET', `/orders/${r.json.id}`, b.token)).status, 404);
  assert.equal((await call('POST', `/orders/${r.json.id}/cancel`, b.token)).status, 404);
  assert.equal((await call('GET', `/orders/${r.json.id}/report`, b.token)).status, 404);
  assert.equal((await call('GET', '/orders', b.token)).json.orders.length, 0);
});

test('the simulated lab walks an order to a DEMO report, and cancelling stops after collection', async () => {
  const p = await person();
  const r = await p.book(['cbc', 'lipid']);
  assert.equal((await call('GET', `/orders/${r.json.id}/report`, p.token)).json.code, 'REPORT_NOT_READY');
  const expected = ['COLLECTOR_ASSIGNED', 'SAMPLE_COLLECTED', 'PROCESSING', 'REPORT_READY'];
  for (let i = 0; i < expected.length; i++) {
    await infra.col.orders().updateOne({ id: r.json.id }, { $set: { nextStepAt: new Date(Date.now() - 1000) } });
    assert.equal(await orders.advanceDue(), 1);
    const o = (await call('GET', `/orders/${r.json.id}`, p.token)).json;
    assert.equal(o.status, expected[i]);
    if (o.status === 'COLLECTOR_ASSIGNED') assert.ok(o.collector.firstName);
    if (o.status === 'SAMPLE_COLLECTED') {
      assert.equal(o.payment.status, 'paid');
      assert.equal((await call('POST', `/orders/${r.json.id}/cancel`, p.token)).json.code, 'NOT_CANCELLABLE');
    }
  }
  const o = (await call('GET', `/orders/${r.json.id}`, p.token)).json;
  assert.deepEqual(o.timeline.map((t: any) => t.status), ['BOOKED', ...expected]);
  assert.equal(o.reportReady, true);
  const rep = (await call('GET', `/orders/${r.json.id}/report`, p.token)).json;
  assert.equal(rep.demo, true);
  assert.match(rep.notice, /DEMO REPORT/);
  assert.equal(rep.results.length, 8); // cbc 4 + lipid 4
  for (const row of rep.results) {
    assert.ok(['low', 'normal', 'high'].includes(row.flag));
    assert.equal(row.flag, orders.flagOf(row.value, row.low, row.high));
  }
  const again = (await call('GET', `/orders/${r.json.id}/report`, p.token)).json;
  assert.deepEqual(again.results, rep.results, 'a report never changes');
});

test('demo values are deterministic per order and mostly normal', () => {
  const id = randomUUID();
  assert.deepEqual(orders.demoResults(id, ['pkg-full']), orders.demoResults(id, ['pkg-full']));
  const rows = orders.demoResults(randomUUID(), ['pkg-full']);
  assert.ok(rows.length > 20);
  assert.ok(rows.every((r) => r.value >= 0));
});

test('without LAB_DEMO nothing can be booked and nothing is invented', async () => {
  const p = await person();
  process.env.LAB_DEMO = '0';
  try {
    assert.equal((await p.book(['cbc'])).json.code, 'LAB_NOT_CONFIGURED');
    assert.equal(await orders.advanceDue(), 0);
  } finally {
    process.env.LAB_DEMO = '1';
  }
});

test('deleting an account removes its orders and frees its open places', async () => {
  const p = await person();
  const slotStart = await p.slot(3);
  const before = (await call('GET', '/slots', p.token)).json.slots.find((s: any) => s.startAt === slotStart).left;
  await p.book(['cbc'], { slotStart });
  await orders.forgetPerson(p.id);
  assert.equal(await infra.col.orders().countDocuments({ userId: p.id }), 0);
  const after = (await call('GET', '/slots', p.token)).json.slots.find((s: any) => s.startAt === slotStart).left;
  assert.equal(after, before);
});

test('open bookings are limited per person', async () => {
  const p = await person();
  process.env.OPEN_ORDERS_PER_PERSON = '2';
  try {
    assert.equal((await p.book(['cbc'])).status, 201);
    assert.equal((await p.book(['fbs'])).status, 201);
    assert.equal((await p.book(['tsh'])).json.code, 'TOO_MANY_OPEN');
  } finally {
    delete process.env.OPEN_ORDERS_PER_PERSON;
  }
});
