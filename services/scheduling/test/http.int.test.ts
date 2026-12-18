// Scheduling over real HTTP: auth guard + validation + error mapping + booking race.
// Tokens are shaped exactly like the Identity service's (RS256, kid, iss, aud, realm_access.roles)
// and verified through a JWKS endpoint, which is how the two services meet in production.
import { after, before, test } from 'node:test';
import assert from 'node:assert/strict';
import { createServer, Server } from 'node:http';
import { MongoMemoryServer } from 'mongodb-memory-server';
import { exportJWK, generateKeyPair, SignJWT } from 'jose';
import type { INestApplication } from '@nestjs/common';

let rs: MongoMemoryServer; // standalone on purpose: proves no replica set / transactions are needed
let jwksServer: Server;
let app: INestApplication;
let base = '';
let infra: typeof import('../src/infra');
let signWith: (sub: string, roles: string[], key?: CryptoKey) => Promise<string>;
let forgedKey: CryptoKey;

const day = new Date(Date.now() + 3 * 86_400_000);
const dateStr = day.toISOString().slice(0, 10);
const slot = `${dateStr}T09:00:00.000Z`;

before(async () => {
  const { publicKey, privateKey } = await generateKeyPair('RS256');
  forgedKey = (await generateKeyPair('RS256')).privateKey;
  const jwk = { ...(await exportJWK(publicKey)), kid: 'k1', alg: 'RS256', use: 'sig' };
  jwksServer = createServer((_req, res) => {
    res.setHeader('content-type', 'application/json');
    res.end(JSON.stringify({ keys: [jwk] }));
  });
  await new Promise<void>((r) => jwksServer.listen(0, '127.0.0.1', r));
  const jwksPort = (jwksServer.address() as { port: number }).port;

  rs = await MongoMemoryServer.create();
  process.env.MONGO_URL = rs.getUri();
  process.env.MONGO_DB = 'scheduling_http_test';
  process.env.JWKS_URL = `http://127.0.0.1:${jwksPort}/jwks.json`;
  process.env.JWT_ISSUER = 'http://identity.test';

  infra = await import('../src/infra');
  await infra.connectDb();

  const { NestFactory } = await import('@nestjs/core');
  const { Module } = await import('@nestjs/common');
  const { AppointmentsController, DomainErrorFilter } = await import('../src/appointments.controller');
  class TestModule {}
  Module({ controllers: [AppointmentsController] })(TestModule);
  app = await NestFactory.create(TestModule, { logger: ['error'] });
  app.useGlobalFilters(new DomainErrorFilter());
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
  await rs?.stop();
  await new Promise((r) => jwksServer?.close(r));
});

const call = (method: string, path: string, token?: string, body?: unknown, headers: Record<string, string> = {}) =>
  fetch(base + path, {
    method,
    headers: { 'content-type': 'application/json', ...(token ? { authorization: `Bearer ${token}` } : {}), ...headers },
    body: body === undefined ? undefined : JSON.stringify(body),
  });

test('no token and a token signed by an unknown key are rejected with 401', async () => {
  assert.equal((await call('GET', `/v1/doctors/doc1/slots?from=${dateStr}`)).status, 401);
  const forged = await signWith('attacker', ['admin'], forgedKey);
  assert.equal((await call('GET', `/v1/doctors/doc1/slots?from=${dateStr}`, forged)).status, 401);
});

test('only doctors may set availability; input is validated', async () => {
  const patient = await signWith('pat-1', ['patient']);
  const doctor = await signWith('doc-http', ['doctor']);
  const rules = { displayName: 'Dr HTTP', specialty: 'Cardiology', feeMinor: 50000, tzOffsetMin: 0, rules: [{ weekday: day.getUTCDay(), startMinute: 540, endMinute: 600, slotMinutes: 30 }] };

  assert.equal((await call('PUT', '/v1/doctors/me/availability', patient, rules)).status, 403);
  assert.equal((await call('PUT', '/v1/doctors/me/availability', doctor, { ...rules, feeMinor: -5 })).status, 400);
  assert.equal((await call('PUT', '/v1/doctors/me/availability', doctor, { ...rules, rules: [{ weekday: 9 }] })).status, 400);
  assert.equal((await call('PUT', '/v1/doctors/me/availability', doctor, rules)).status, 200);
});

test('slot listing validates query and returns the offered slots', async () => {
  const patient = await signWith('pat-1', ['patient']);
  assert.equal((await call('GET', '/v1/doctors/doc-http/slots?from=bad', patient)).status, 400);
  assert.equal((await call('GET', `/v1/doctors/doc-http/slots?from=${dateStr}&days=99`, patient)).status, 400);
  assert.equal((await call('GET', `/v1/doctors/ghost/slots?from=${dateStr}`, patient)).status, 404);
  const res = await call('GET', `/v1/doctors/doc-http/slots?from=${dateStr}&days=1`, patient);
  assert.equal(res.status, 200);
  assert.equal((await res.json()).slots.length, 2);
});

test('booking needs an Idempotency-Key, is idempotent, and only patients can book', async () => {
  const patient = await signWith('pat-1', ['patient']);
  const doctor = await signWith('doc-http', ['doctor']);
  const body = { doctorId: 'doc-http', startAt: slot };

  assert.equal((await call('POST', '/v1/appointments', patient, body)).status, 400); // no key
  assert.equal((await call('POST', '/v1/appointments', doctor, body, { 'idempotency-key': 'key-doctor-1' })).status, 403);

  const a = await call('POST', '/v1/appointments', patient, body, { 'idempotency-key': 'key-pat1-aaaa' });
  assert.equal(a.status, 201);
  const first = await a.json();
  assert.equal(first.status, 'HELD');
  assert.equal(first.patientId, 'pat-1'); // taken from the token, not the body
  const again = await (await call('POST', '/v1/appointments', patient, body, { 'idempotency-key': 'key-pat1-aaaa' })).json();
  assert.equal(again.id, first.id);
});

test('a patient cannot spoof another patient via the body', async () => {
  const p2 = await signWith('pat-2', ['patient']);
  const res = await call('POST', '/v1/appointments', p2, { doctorId: 'doc-http', startAt: `${dateStr}T09:30:00.000Z`, patientId: 'pat-1' }, { 'idempotency-key': 'key-pat2-aaaa' });
  assert.equal(res.status, 201);
  assert.equal((await res.json()).patientId, 'pat-2');
});

test('taken slot returns 409 SLOT_UNAVAILABLE', async () => {
  const p3 = await signWith('pat-3', ['patient']);
  const res = await call('POST', '/v1/appointments', p3, { doctorId: 'doc-http', startAt: slot }, { 'idempotency-key': 'key-pat3-aaaa' });
  assert.equal(res.status, 409);
  assert.equal((await res.json()).code, 'SLOT_UNAVAILABLE');
});

test('ownership: patients cannot cancel others; the owner can; illegal transitions give 409', async () => {
  const p1 = await signWith('pat-1', ['patient']);
  const p2 = await signWith('pat-2', ['patient']);
  const mine = (await (await call('GET', '/v1/appointments/mine', p1)).json()).appointments;
  assert.equal(mine.length, 1);
  const id = mine[0].id;

  assert.equal((await call('POST', `/v1/appointments/${id}/cancel`, p2)).status, 403);
  assert.equal((await call('POST', '/v1/appointments/not-a-uuid/cancel', p1)).status, 400);
  const doctor = await signWith('doc-http', ['doctor']);
  assert.equal((await call('POST', `/v1/appointments/${id}/complete`, doctor)).status, 409); // HELD -> COMPLETED is illegal
  assert.equal((await call('POST', `/v1/appointments/${id}/cancel`, p1)).status, 201);
  assert.equal((await call('POST', `/v1/appointments/${id}/cancel`, p1)).status, 409); // already cancelled
});

test('unknown server errors never leak internals', async () => {
  const p1 = await signWith('pat-1', ['patient']);
  const res = await call('POST', '/v1/appointments', p1, { doctorId: 'ghost', startAt: slot }, { 'idempotency-key': 'key-ghost-aaa' });
  assert.equal(res.status, 404);
  assert.ok(!(await res.text()).includes('node_modules'));
});



test('doctor directory lists doctors with a profile; availability requires name and specialty', async () => {
  const patient = await signWith('pat-1', ['patient']);
  const doctor = await signWith('doc-http', ['doctor']);
  const res = await call('GET', '/v1/doctors', patient);
  assert.equal(res.status, 200);
  const list = (await res.json()).doctors;
  assert.equal(list.length, 1);
  assert.equal(list[0].displayName, 'Dr HTTP');
  assert.equal(list[0].specialty, 'Cardiology');
  assert.equal(list[0].doctorId, 'doc-http');

  assert.equal((await (await call('GET', '/v1/doctors?specialty=Cardiology', patient)).json()).doctors.length, 1);
  assert.equal((await (await call('GET', '/v1/doctors?specialty=Dermatology', patient)).json()).doctors.length, 0);
  assert.equal((await call('GET', '/v1/doctors')).status, 401);

  const noName = { feeMinor: 100, tzOffsetMin: 0, rules: [{ weekday: 1, startMinute: 540, endMinute: 600, slotMinutes: 30 }] };
  assert.equal((await call('PUT', '/v1/doctors/me/availability', doctor, noName)).status, 400);
});

test('bookings carry the doctor name and specialty for list screens', async () => {
  const p = await signWith('pat-9', ['patient']);
  const res = await call('POST', '/v1/appointments', p, { doctorId: 'doc-http', startAt: `${dateStr}T09:30:00.000Z` }, { 'idempotency-key': 'key-pat9-aaaa' });
  // 09:30 was booked by pat-2 earlier, so use the freed 09:00 slot (pat-1 cancelled it).
  const ok = res.status === 201 ? res : await call('POST', '/v1/appointments', p, { doctorId: 'doc-http', startAt: slot }, { 'idempotency-key': 'key-pat9-bbbb' });
  assert.equal(ok.status, 201);
  const appt = await ok.json();
  assert.equal(appt.doctorName, 'Dr HTTP');
  assert.equal(appt.specialty, 'Cardiology');
});

test('the old dev confirm endpoint is gone: payment confirmation only arrives as a Billing event', async () => {
  const p9 = await signWith('pat-9', ['patient']);
  const mine = (await (await call('GET', '/v1/appointments/mine', p9)).json()).appointments;
  process.env.DEV_ENDPOINTS = '1';
  try {
    assert.equal((await call('POST', `/v1/dev/appointments/${mine[0].id}/confirm`, p9)).status, 404);
  } finally {
    delete process.env.DEV_ENDPOINTS;
  }
  assert.equal((await (await call('GET', '/v1/appointments/mine', p9)).json()).appointments[0].status, 'HELD');
});


test('booking for a family member stores a snapshot, validates it, and keeps names out of events', async () => {
  const p9 = await signWith('pat-9', ['patient']);
  const mine = (await (await call('GET', '/v1/appointments/mine', p9)).json()).appointments;
  assert.equal(mine[0].forMember, null, 'by default a visit is for the account holder');
  assert.equal((await call('POST', `/v1/appointments/${mine[0].id}/cancel`, p9)).status, 201); // frees the 09:00 slot

  const m = { id: '3f2504e0-4f89-41d3-9a0c-0305e82c3301', name: '  Meera   Rao ', relation: 'parent' };
  const body = { doctorId: 'doc-http', startAt: slot };
  const badOnes: unknown[] = [{ ...m, id: 'nope' }, { ...m, relation: 'self' }, { ...m, name: '' }, { ...m, name: 'x'.repeat(101) }, 'Meera', ['x']];
  for (const bad of badOnes) {
    const r = await call('POST', '/v1/appointments', p9, { ...body, forMember: bad }, { 'idempotency-key': 'key-bad-member-1' });
    assert.equal(r.status, 400, JSON.stringify(bad));
  }

  const res = await call('POST', '/v1/appointments', p9, { ...body, forMember: m }, { 'idempotency-key': 'key-pat9-member' });
  assert.equal(res.status, 201);
  const appt = await res.json();
  assert.deepEqual(appt.forMember, { id: m.id, name: 'Meera Rao', relation: 'parent' });

  // An identical retry (a lost reply) returns the original booking...
  const again = await (await call('POST', '/v1/appointments', p9, { ...body, forMember: m }, { 'idempotency-key': 'key-pat9-member' })).json();
  assert.equal(again.id, appt.id);
  assert.equal(again.forMember.name, 'Meera Rao');
  // ...but the same key for a DIFFERENT booking is a client mistake, not something to answer with the old booking.
  const differs = await call('POST', '/v1/appointments', p9, body, { 'idempotency-key': 'key-pat9-member' });
  assert.equal(differs.status, 422);
  assert.equal((await differs.json()).code, 'IDEMPOTENCY_KEY_REUSED');

  const listed = (await (await call('GET', '/v1/appointments/mine', p9)).json()).appointments.find((a: { id: string }) => a.id === appt.id);
  assert.equal(listed.forMember.relation, 'parent');

  // Events travel on the bus to other services: the family member's name must never be in them.
  const doc = await infra.col.appointments().findOne({ _id: appt.id });
  assert.ok(doc && doc.pendingEvents.length > 0);
  for (const e of doc.pendingEvents) assert.ok(!JSON.stringify(e.payload).includes('Meera'), `${e.type} leaks the name`);
});
