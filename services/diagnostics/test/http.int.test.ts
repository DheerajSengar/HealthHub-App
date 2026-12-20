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

const patient = { name: 'Asha Rao', relation: 'self' };

async function person() {
  const id = `pat-${randomUUID()}`;
  const token = await mint(id);
  const slot = async (n = 0) => ((await call('GET', '/slots', token)).json.slots as { startAt: string; left: number }[]).filter((s) => s.left > 0)[n].startAt;
  const book = async (items: string[], over: Record<string, unknown> = {}) =>
    call('POST', '/orders', token, { orderId: randomUUID(), items, patient, slotStart: await slot(), ...over });
  return { id, token, slot, book };
}

/** A doctor at the lab desk. */
const doctor = async () => mint(`doc-${randomUUID()}`, 'doctor');

/** Finds the desk's id for a booking by the reference the patient shows. */
async function deskIdOf(doc: string, ref: string) {
  const list = (await call('GET', `/desk/orders?q=${ref}`, doc)).json.orders as { id: string; ref: string }[];
  return list.find((o) => o.ref === ref)!.id;
}

/** Values that fill every parameter of the order's form with something inside the typical range. */
function fullResults(form: { testId: string; params: { code: string; low: number; high: number; decimals: number }[] }[], over: Record<string, number> = {}) {
  return form.flatMap((t) =>
    t.params.map((p) => ({ testId: t.testId, code: p.code, value: over[`${t.testId}/${p.code}`] ?? (p.low > 0 ? (p.low + p.high) / 2 : p.high / 2) })),
  );
}

before(async () => {
  const pair = await generateKeyPair('RS256');
  privateKey = pair.privateKey;
  const jwk = { ...(await exportJWK(pair.publicKey)), kid: 'k1', alg: 'RS256', use: 'sig' };
  jwks = createServer((_q, res) => res.setHeader('content-type', 'application/json').end(JSON.stringify({ keys: [jwk] })));
  await new Promise<void>((r) => jwks.listen(0, '127.0.0.1', r));
  mongo = await MongoMemoryServer.create();
  Object.assign(process.env, {
    MONGO_URL: mongo.getUri(), MONGO_DB: 'diagnostics_test', JWT_ISSUER: ISSUER, LAB_ENABLED: '1', NODE_ENV: 'test',
    LAB_CENTRE_NAME: 'Test Lab', LAB_CENTRE_ADDRESS: '1 Test Road',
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

test('no token: refused; the desk is for doctors and admins, patients are not let in; patients cannot use the doctor routes', async () => {
  assert.equal((await call('GET', '/catalog')).status, 401);
  assert.equal((await call('GET', '/catalog', await mint('d1', 'doctor'))).status, 403, 'a doctor does not browse as a patient');
  const p = await person();
  assert.equal((await call('GET', '/desk/orders', p.token)).status, 403);
  assert.equal((await call('GET', '/desk/orders')).status, 401);
  assert.equal((await call('GET', '/desk/orders', await mint('a1', 'admin'))).status, 200);
});

test('the lab says where to go and that payment is at the centre', async () => {
  const info = (await call('GET', '', await mint('pat-info'))).json;
  assert.equal(info.available, true);
  assert.equal(info.payment, 'pay_at_centre');
  assert.deepEqual([info.centre.name, info.centre.address], ['Test Lab', '1 Test Road']);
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

test('visit times are 30 minutes apart within opening hours, start after the lead time; the price is worked out here, with no fee', async () => {
  const p = await person();
  const slots = (await call('GET', '/slots', p.token)).json.slots as { startAt: string; endAt: string }[];
  assert.ok(slots.length > 20);
  assert.ok(new Date(slots[0].startAt).getTime() >= Date.now() + 3500_000, 'at least about an hour of notice');
  for (const s of slots) {
    assert.equal(new Date(s.endAt).getTime() - new Date(s.startAt).getTime(), 30 * 60_000);
    const istMinutes = (((new Date(s.startAt).getTime() + 330 * 60_000) % 86_400_000) / 60_000);
    assert.ok(istMinutes >= 8 * 60 && istMinutes <= 17 * 60 + 30, `${s.startAt} is inside 08:00 to 17:30`);
  }
  const r = await p.book(['cbc', 'fbs'], { totalMinor: 1, priceMinor: 1 });
  assert.equal(r.status, 201);
  assert.equal(r.json.totalMinor, 35000 + 9000);
  assert.equal(r.json.status, 'BOOKED');
  assert.equal(r.json.payment.method, 'pay_at_centre');
  assert.equal(r.json.payment.status, 'due');
  assert.equal(r.json.centre.address, '1 Test Road');
  assert.match(r.json.ref, /^[0-9A-F]{8}$/);
  assert.equal(r.json.address, undefined, 'nobody comes to the house, so no address is kept');
});

test('booking twice with the same order id returns the same order; a different request on that id is refused', async () => {
  const p = await person();
  const body = { orderId: randomUUID(), items: ['cbc'], patient, slotStart: await p.slot() };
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
  assert.equal((await p.book(['cbc'], { orderId: 'not-a-uuid' })).status, 400);
  assert.equal((await p.book(['cbc'], { slotStart: new Date(Date.now() + 600_000).toISOString() })).json.code, 'SLOT_INVALID');
  assert.equal((await p.book(['cbc'], { patient: { name: 'A' } })).status, 400);
  assert.equal((await p.book(['cbc'], { slotStart: 'soon' })).status, 400);
});

test('a time holds at most its capacity, even when many people book at once', async () => {
  const slotStart = await (await person()).slot(1);
  const people = await Promise.all(Array.from({ length: orders.SLOT_CAPACITY + 3 }, () => person()));
  const rs = await Promise.all(people.map((p) => call('POST', '/orders', p.token, { orderId: randomUUID(), items: ['fbs'], patient, slotStart })));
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

test('the whole visit: booked, the doctor marks the sample taken, enters the results, the patient reads the report', async () => {
  const p = await person();
  const doc = await doctor();
  const r = await p.book(['cbc', 'lipid']);
  assert.equal((await call('GET', `/orders/${r.json.id}/report`, p.token)).json.code, 'REPORT_NOT_READY');

  // The desk sees it, by the reference the patient shows, and by name.
  const found = (await call('GET', `/desk/orders?q=${r.json.ref.toLowerCase()}`, doc)).json.orders;
  assert.equal(found.length, 1);
  assert.equal(found[0].patient.name, 'Asha Rao');
  assert.notEqual(found[0].id, r.json.id, 'the desk uses its own id, not the one the patient app chose');
  assert.equal((await call('GET', '/desk/orders?q=asha%20rao', doc)).json.orders.some((o: any) => o.ref === r.json.ref), true);
  const deskId = found[0].id;

  // A report cannot be entered before the sample is taken.
  const detail = (await call('GET', `/desk/orders/${deskId}`, doc)).json;
  assert.equal(detail.form.length, 2);
  assert.equal(detail.form.flatMap((t: any) => t.params).length, 8); // cbc 4 + lipid 4
  const early = await call('POST', `/desk/orders/${deskId}/report`, doc, { doctorName: 'Dr. Meera Iyer', results: fullResults(detail.form) });
  assert.equal(early.json.code, 'SAMPLE_NOT_COLLECTED');

  // The person arrives: the sample is taken and payment is settled at the centre.
  const collected = await call('POST', `/desk/orders/${deskId}/collect`, doc);
  assert.equal(collected.status, 200);
  assert.equal(collected.json.status, 'SAMPLE_COLLECTED');
  assert.equal(collected.json.payment.status, 'paid');
  assert.equal((await call('POST', `/desk/orders/${deskId}/collect`, doc)).json.status, 'SAMPLE_COLLECTED', 'asking twice is harmless');
  assert.equal((await call('POST', `/orders/${r.json.id}/cancel`, p.token)).json.code, 'NOT_CANCELLABLE');
  assert.equal((await call('GET', `/orders/${r.json.id}`, p.token)).json.status, 'SAMPLE_COLLECTED');

  // The doctor enters the results; the server works out low / normal / high itself.
  const low = detail.form[0].params[0];
  const high = detail.form[0].params[1];
  const values = { [`${detail.form[0].testId}/${low.code}`]: low.low - 1, [`${detail.form[0].testId}/${high.code}`]: high.high + 1 };
  const done = await call('POST', `/desk/orders/${deskId}/report`, doc, { doctorName: 'Dr. Meera Iyer', note: 'Please repeat the count in a month.', results: fullResults(detail.form, values) });
  assert.equal(done.status, 200);
  assert.equal(done.json.status, 'REPORT_READY');

  const o = (await call('GET', `/orders/${r.json.id}`, p.token)).json;
  assert.deepEqual(o.timeline.map((t: any) => t.status), ['BOOKED', 'SAMPLE_COLLECTED', 'REPORT_READY']);
  assert.equal(o.reportReady, true);
  const rep = (await call('GET', `/orders/${r.json.id}/report`, p.token)).json;
  assert.equal(rep.demo, false);
  assert.equal(rep.reviewedBy, 'Dr. Meera Iyer');
  assert.equal(rep.note, 'Please repeat the count in a month.');
  assert.equal(rep.results.length, 8);
  for (const row of rep.results) assert.equal(row.flag, orders.flagOf(row.value, row.low, row.high));
  assert.equal(rep.results.find((x: any) => x.name === low.name).flag, 'low');
  assert.equal(rep.results.find((x: any) => x.name === high.name).flag, 'high');

  // A report is entered once and never changes.
  const again = await call('POST', `/desk/orders/${deskId}/report`, doc, { doctorName: 'Dr. Someone Else', results: fullResults(detail.form) });
  assert.equal(again.json.code, 'REPORT_EXISTS');
  assert.deepEqual((await call('GET', `/orders/${r.json.id}/report`, p.token)).json.results, rep.results);
  assert.equal((await call('GET', '/desk/orders?status=ready', doc)).json.orders.some((x: any) => x.id === deskId), true);
});

test('the doctor\'s results are checked: every value once, numbers only, nothing from another order', async () => {
  const p = await person();
  const doc = await doctor();
  const r = await p.book(['fbs']);
  const deskId = await deskIdOf(doc, r.json.ref);
  await call('POST', `/desk/orders/${deskId}/collect`, doc);
  const form = (await call('GET', `/desk/orders/${deskId}`, doc)).json.form;
  const ok = fullResults(form);
  const send = (results: unknown, extra: Record<string, unknown> = {}) => call('POST', `/desk/orders/${deskId}/report`, doc, { doctorName: 'Dr. Meera Iyer', results, ...extra });
  assert.equal((await send([])).json.code, 'VALIDATION', 'a missing value');
  assert.equal((await send([{ ...ok[0], value: 'ninety' }])).status, 400);
  assert.equal((await send([{ ...ok[0], value: -3 }])).status, 400);
  assert.equal((await send([...ok, ok[0]])).status, 400, 'the same value twice');
  assert.equal((await send([...ok, { testId: 'cbc', code: 'hb', value: 14 }])).status, 400, 'a test that is not in this order');
  assert.equal((await send('nope')).status, 400);
  assert.equal((await send(ok, { doctorName: '' })).status, 400, 'a report says who entered it');
  assert.equal((await call('GET', `/orders/${r.json.id}`, p.token)).json.status, 'SAMPLE_COLLECTED', 'nothing was saved by the refused attempts');
  assert.equal((await send(ok)).status, 200);
});

test('a cancelled booking cannot be collected or reported; unknown desk ids are not found', async () => {
  const p = await person();
  const doc = await doctor();
  const r = await p.book(['cbc']);
  const deskId = await deskIdOf(doc, r.json.ref);
  await call('POST', `/orders/${r.json.id}/cancel`, p.token);
  assert.equal((await call('POST', `/desk/orders/${deskId}/collect`, doc)).json.code, 'CANCELLED');
  assert.equal((await call('POST', `/desk/orders/${deskId}/report`, doc, { doctorName: 'Dr. A B', results: [] })).status, 400);
  assert.equal((await call('GET', `/desk/orders/${randomUUID()}`, doc)).status, 404);
  assert.equal((await call('GET', '/desk/orders/not-an-id', doc)).status, 404);
  assert.equal((await call('GET', '/desk/orders', doc)).json.orders.some((o: any) => o.id === deskId), false, 'a cancelled booking leaves the queue');
});

test('orders made under the old home-collection design still work and show as the nearest step', async () => {
  const p = await person();
  const r = await p.book(['cbc']);
  await infra.col.orders().updateOne({ id: r.json.id }, { $set: { status: 'COLLECTOR_ASSIGNED' }, $unset: { deskId: '' }, $push: { history: { status: 'COLLECTOR_ASSIGNED', at: new Date() } } });
  assert.equal((await call('GET', `/orders/${r.json.id}`, p.token)).json.status, 'BOOKED');
  assert.deepEqual((await call('GET', `/orders/${r.json.id}`, p.token)).json.timeline.map((t: any) => t.status), ['BOOKED'], 'the old step is not shown');
  const doc = await doctor();
  const deskId = await deskIdOf(doc, r.json.ref); // gets its desk id the first time the desk lists it
  assert.equal((await call('POST', `/desk/orders/${deskId}/collect`, doc)).json.status, 'SAMPLE_COLLECTED');
});

test('without LAB_ENABLED nothing can be booked', async () => {
  const p = await person();
  process.env.LAB_ENABLED = '0';
  try {
    assert.equal((await p.book(['cbc'])).json.code, 'LAB_NOT_CONFIGURED');
    assert.equal((await call('GET', '', p.token)).json.available, false);
  } finally {
    process.env.LAB_ENABLED = '1';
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
