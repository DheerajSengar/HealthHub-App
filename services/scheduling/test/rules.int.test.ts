// Launch rules for Scheduling, over real HTTP: strict tokens, booking limits (holds, overlaps, horizon, fee cap),
// idempotency, the visit window, and the sweep that closes missed visits. In-memory MongoDB; no Docker needed.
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
let privateKey: CryptoKey;
let forgedKey: CryptoKey;

const ISSUER = 'http://identity.test';
const HALF_HOUR_RULES = [0, 1, 2, 3, 4, 5, 6].map((weekday) => ({ weekday, startMinute: 0, endMinute: 1440, slotMinutes: 30 }));
/** A slot start `days` ahead at hh:mm UTC (every :00 and :30 is offered by the test doctors). */
const at = (days: number, hhmm: string) => `${new Date(Date.now() + days * 86_400_000).toISOString().slice(0, 10)}T${hhmm}:00.000Z`;

interface MintOptions {
  sub?: string | null;
  roles?: string[];
  aud?: string | null;
  iss?: string;
  exp?: string | number;
  key?: CryptoKey;
}
const mint = async (o: MintOptions = {}) => {
  let t = new SignJWT({ realm_access: { roles: o.roles ?? ['patient'] } }).setProtectedHeader({ alg: 'RS256', kid: 'k1' }).setIssuedAt().setIssuer(o.iss ?? ISSUER);
  if (o.aud !== null) t = t.setAudience(o.aud ?? 'careconnect');
  if (o.sub !== null) t = t.setSubject(o.sub ?? 'someone');
  return t.setExpirationTime(o.exp ?? '10m').sign(o.key ?? privateKey);
};
const as = (sub: string, role: 'patient' | 'doctor' | 'admin' = 'patient') => mint({ sub, roles: [role] });

const call = (method: string, path: string, token?: string, body?: unknown, headers: Record<string, string> = {}, raw?: string) =>
  fetch(base + path, {
    method,
    headers: { 'content-type': 'application/json', ...(token ? { authorization: `Bearer ${token}` } : {}), ...headers },
    body: raw ?? (body === undefined ? undefined : JSON.stringify(body)),
  });
const book = async (patient: string, doctorId: string, startAt: string, key = randomUUID(), forMember?: unknown) =>
  call('POST', '/v1/appointments', await as(patient), { doctorId, startAt, ...(forMember ? { forMember } : {}) }, { 'idempotency-key': key });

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
  process.env.MONGO_DB = 'scheduling_rules_test';
  process.env.JWKS_URL = `http://127.0.0.1:${(jwksServer.address() as { port: number }).port}/jwks.json`;
  process.env.JWT_ISSUER = ISSUER;

  infra = await import('../src/infra');
  repo = await import('../src/repository');
  await infra.connectDb();

  const { NestFactory } = require('@nestjs/core');
  const { Module } = require('@nestjs/common');
  const { AppointmentsController, DomainErrorFilter } = await import('../src/appointments.controller');
  class TestModule {}
  Module({ controllers: [AppointmentsController] })(TestModule);
  app = await NestFactory.create(TestModule, { logger: ['error'] });
  app.useGlobalFilters(new DomainErrorFilter());
  await app.listen(0);
  base = `http://127.0.0.1:${(app.getHttpServer().address() as { port: number }).port}`;

  for (const d of ['docA', 'docB', 'docC', 'docW']) await repo.setAvailability(d, { displayName: `Dr ${d}`, specialty: 'General', }, 50000, 0, HALF_HOUR_RULES);
});

after(async () => {
  await app?.close();
  await infra?.client.close();
  await mongo?.stop();
  await new Promise((r) => jwksServer?.close(r));
});

// ------------------------------------------------------------------ strict tokens
test('a token must be for THIS system: wrong audience, no audience, wrong issuer, expired, no subject, wrong key, alg none: all 401', async () => {
  const good = await call('GET', '/v1/doctors', await mint());
  assert.equal(good.status, 200);
  const bad: [string, string][] = [
    ['another audience', await mint({ aud: 'some-other-app' })],
    ['no audience', await mint({ aud: null })],
    ['another issuer', await mint({ iss: 'http://evil.test' })],
    ['expired', await mint({ exp: Math.floor(Date.now() / 1000) - 60 })],
    ['no subject', await mint({ sub: null })],
    ['an untrusted key', await mint({ key: forgedKey })],
    ['alg none', `${Buffer.from('{"alg":"none"}').toString('base64url')}.${Buffer.from(JSON.stringify({ sub: 'x', iss: ISSUER, aud: 'careconnect', realm_access: { roles: ['admin'] } })).toString('base64url')}.`],
  ];
  for (const [label, token] of bad) assert.equal((await call('GET', '/v1/doctors', token)).status, 401, label);
});

// ------------------------------------------------------------------ input limits
test('a doctor\u2019s fee has an upper limit, so a typo cannot charge a patient a fortune', async () => {
  const doc = await as('docFee', 'doctor');
  const body = (feeMinor: unknown) => ({ displayName: 'Dr Fee', specialty: 'General', feeMinor, tzOffsetMin: 0, rules: HALF_HOUR_RULES });
  assert.equal((await call('PUT', '/v1/doctors/me/availability', doc, body(5_000_001))).status, 400);
  assert.equal((await call('PUT', '/v1/doctors/me/availability', doc, body(99_999_999_999))).status, 400);
  assert.equal((await call('PUT', '/v1/doctors/me/availability', doc, body(1.5))).status, 400);
  assert.equal((await call('PUT', '/v1/doctors/me/availability', doc, body('500'))).status, 400);
  assert.equal((await call('PUT', '/v1/doctors/me/availability', doc, body(5_000_000))).status, 200);
});

test('bookings open 60 days ahead, no further', async () => {
  assert.equal((await book('hz-1', 'docA', at(61, '10:00'))).status, 400);
  assert.equal((await book('hz-1', 'docA', at(400, '10:00'))).status, 400);
  assert.equal((await book('hz-1', 'docA', at(59, '10:00'))).status, 201);
});

test('the same Idempotency-Key for a DIFFERENT booking is refused (422), an identical retry returns the original', async () => {
  const key = 'idem-' + randomUUID();
  const first = await book('idem-1', 'docA', at(5, '08:00'), key);
  assert.equal(first.status, 201);
  const id = (await first.json()).id;
  assert.equal((await (await book('idem-1', 'docA', at(5, '08:00'), key)).json()).id, id, 'identical retry');
  const otherSlot = await book('idem-1', 'docA', at(5, '08:30'), key);
  assert.equal(otherSlot.status, 422);
  assert.equal((await otherSlot.json()).code, 'IDEMPOTENCY_KEY_REUSED');
  assert.equal((await book('idem-1', 'docB', at(5, '08:00'), key)).status, 422, 'another doctor');
  // another patient may use the same key text: keys are per patient
  assert.equal((await book('idem-2', 'docB', at(5, '08:00'), key)).status, 201);
});

// ------------------------------------------------------------------ one patient cannot hoard the calendar
test('at most 3 unpaid holds at a time per account; paying or cancelling frees a place; others are unaffected', async () => {
  const slots = ['10:00', '10:30', '11:00'];
  const made: string[] = [];
  for (const s of slots) {
    const r = await book('cap-1', 'docA', at(6, s));
    assert.equal(r.status, 201, s);
    made.push((await r.json()).id);
  }
  const fourth = await book('cap-1', 'docA', at(6, '11:30'));
  assert.equal(fourth.status, 409);
  assert.equal((await fourth.json()).code, 'TOO_MANY_HOLDS');
  assert.equal(await infra.col.appointments().countDocuments({ patientId: 'cap-1', startAt: new Date(at(6, '11:30')) }), 0, 'the refused booking left nothing behind');
  assert.equal((await book('cap-2', 'docA', at(6, '11:30'))).status, 201, 'a different patient may take that slot');

  // A paid (confirmed) visit no longer counts as a hold...
  await repo.transition(made[0], 'CONFIRMED', { actorRole: 'system' });
  assert.equal((await book('cap-1', 'docA', at(6, '12:00'))).status, 201);
  // ...and so does a cancelled one.
  assert.equal((await call('POST', `/v1/appointments/${made[1]}/cancel`, await as('cap-1'))).status, 201);
  assert.equal((await book('cap-1', 'docA', at(6, '12:30'))).status, 201);
  assert.equal((await book('cap-1', 'docA', at(6, '13:00'))).status, 409, 'and the limit applies again');
});

test('an expired unpaid hold no longer counts against the limit', async () => {
  for (const s of ['14:00', '14:30', '15:00']) assert.equal((await book('cap-3', 'docB', at(6, s))).status, 201);
  await infra.col.appointments().updateMany({ patientId: 'cap-3' }, { $set: { heldAt: new Date(Date.now() - 11 * 60_000) } }); // past the 10-minute hold
  assert.equal((await book('cap-3', 'docB', at(6, '15:30'))).status, 201);
});

test('the same person cannot be booked twice at the same time, but a parent can book two family members together', async () => {
  // same person, same time, other doctor: refused. Adjacent time: fine.
  assert.equal((await book('ov-1', 'docA', at(7, '10:00'))).status, 201);
  const clash = await book('ov-1', 'docB', at(7, '10:00'));
  assert.equal(clash.status, 409);
  assert.equal((await clash.json()).code, 'OVERLAPPING_APPOINTMENT');
  assert.equal((await book('ov-1', 'docB', at(7, '10:30'))).status, 201, 'back to back is not an overlap');

  // a family: self + two members, same time, three doctors
  const m1 = { id: randomUUID(), name: 'Meera Rao', relation: 'parent' };
  const m2 = { id: randomUUID(), name: 'Kabir Rao', relation: 'child' };
  assert.equal((await book('ov-2', 'docA', at(7, '12:00'), randomUUID(), m1)).status, 201);
  assert.equal((await book('ov-2', 'docB', at(7, '12:00'))).status, 201, 'the account holder, same time');
  assert.equal((await book('ov-2', 'docC', at(7, '12:00'), randomUUID(), m2)).status, 201, 'another family member, same time');
  // ... and each of them is still protected from a double booking
  await infra.col.appointments().deleteMany({ patientId: 'ov-2', 'forMember.id': m2.id }); // make room under the hold limit for this check
  const again = await book('ov-2', 'docC', at(7, '12:00'), randomUUID(), m1);
  assert.equal(again.status, 409);
  assert.equal((await again.json()).code, 'OVERLAPPING_APPOINTMENT');
});

test('parallel requests from one person cannot beat the limits (decided by who asked first)', async () => {
  // six different slots at once: exactly three win
  const six = await Promise.all(['09:00', '09:30', '10:00', '10:30', '11:00', '11:30'].map((s) => book('race-1', 'docA', at(9, s))));
  const codes = await Promise.all(six.map(async (r) => (r.status === 201 ? 201 : (await r.json()).code)));
  assert.equal(codes.filter((c) => c === 201).length, 3, JSON.stringify(codes));
  assert.equal(codes.filter((c) => c === 'TOO_MANY_HOLDS').length, 3, JSON.stringify(codes));
  assert.equal(await infra.col.appointments().countDocuments({ patientId: 'race-1', status: 'HELD' }), 3);
  // A loser is refused either before its booking is written or straight after (then released): both leave only three live.
  assert.equal(await infra.col.appointments().countDocuments({ patientId: 'race-1', status: { $nin: ['HELD', 'CANCELLED'] } }), 0, 'the losers were released, not left holding slots');

  // one person, same time, three doctors at once: exactly one wins
  const three = await Promise.all(['docA', 'docB', 'docC'].map((d) => book('race-2', d, at(10, '09:00'))));
  assert.equal(three.filter((r) => r.status === 201).length, 1, JSON.stringify(three.map((r) => r.status)));
  assert.equal(await infra.col.appointments().countDocuments({ patientId: 'race-2', status: 'HELD' }), 1);
});

// ------------------------------------------------------------------ the visit itself
test('a doctor can open the consultation from 10 minutes before the slot, not days ahead and not long after', async () => {
  const doc = await as('docW', 'doctor');
  const created = await (await book('visit-1', 'docW', at(3, '10:00'))).json();
  await repo.transition(created.id, 'CONFIRMED', { actorRole: 'system' });

  const early = await call('POST', `/v1/appointments/${created.id}/start`, doc);
  assert.equal(early.status, 409);
  assert.equal((await early.json()).code, 'TOO_EARLY');

  // time passes: the slot is now 5 minutes away
  const soon = Date.now() + 5 * 60_000;
  await infra.col.appointments().updateOne({ _id: created.id }, { $set: { startAt: new Date(soon), endAt: new Date(soon + 30 * 60_000) } });
  const started = await call('POST', `/v1/appointments/${created.id}/start`, doc);
  assert.equal(started.status, 201);
  assert.equal((await started.json()).status, 'IN_CONSULT');
  assert.equal((await call('POST', `/v1/appointments/${created.id}/complete`, doc)).status, 201);

  // Prescriptions learns from these two that a consultation began and ended (ids and times only, never a name).
  const events = (await infra.col.appointments().findOne({ _id: created.id }))!.pendingEvents;
  assert.deepEqual(events.map((e) => e.type).filter((t) => t === 'AppointmentStarted' || t === 'AppointmentCompleted'), ['AppointmentStarted', 'AppointmentCompleted']);
  const startedEvent = events.find((e) => e.type === 'AppointmentStarted')!;
  assert.deepEqual(Object.keys(startedEvent.payload as object).sort(), ['appointmentId', 'currency', 'doctorId', 'endAt', 'feeMinor', 'patientId', 'startAt']);

  // a visit whose time is long gone cannot be opened any more
  const late = await (await book('visit-2', 'docW', at(3, '11:00'))).json();
  await repo.transition(late.id, 'CONFIRMED', { actorRole: 'system' });
  const ended = Date.now() - 20 * 60_000;
  await infra.col.appointments().updateOne({ _id: late.id }, { $set: { startAt: new Date(ended - 30 * 60_000), endAt: new Date(ended) } });
  const tooLate = await call('POST', `/v1/appointments/${late.id}/start`, doc);
  assert.equal(tooLate.status, 409);
  assert.equal((await tooLate.json()).code, 'TOO_LATE');
});

test('the sweep: a paid visit nobody opened becomes a no-show (and says so on the bus); a forgotten open consultation is closed', async () => {
  const mk = async (patient: string, hhmm: string, status: 'CONFIRMED' | 'IN_CONSULT', endedMinutesAgo: number) => {
    const a = await (await book(patient, 'docW', at(4, hhmm))).json();
    await repo.transition(a.id, 'CONFIRMED', { actorRole: 'system' });
    const end = Date.now() - endedMinutesAgo * 60_000;
    await infra.col.appointments().updateOne({ _id: a.id }, { $set: { startAt: new Date(end - 30 * 60_000), endAt: new Date(end), ...(status === 'IN_CONSULT' ? { status } : {}) } });
    return a.id as string;
  };
  const missed = await mk('sweep-1', '08:00', 'CONFIRMED', 20); // ended 20 minutes ago, never opened
  const justEnded = await mk('sweep-2', '08:30', 'CONFIRMED', 5); // still within the grace period
  const forgotten = await mk('sweep-3', '09:00', 'IN_CONSULT', 7 * 60); // doctor never pressed "complete"
  const running = await mk('sweep-4', '09:30', 'IN_CONSULT', 60); // plausibly still in progress

  const result = await repo.closeStaleVisits();
  assert.ok(result.missed >= 1 && result.completed >= 1, JSON.stringify(result));
  const status = async (id: string) => (await infra.col.appointments().findOne({ _id: id }))!.status;
  assert.equal(await status(missed), 'NO_SHOW');
  assert.equal(await status(justEnded), 'CONFIRMED');
  assert.equal(await status(forgotten), 'COMPLETED');
  assert.equal(await status(running), 'IN_CONSULT');

  const doc = (await infra.col.appointments().findOne({ _id: missed }))!;
  const evt = doc.pendingEvents.find((e) => e.type === 'AppointmentNoShow');
  assert.ok(evt, 'Billing learns about it so it can refund');
  assert.equal(evt.payload.reason, 'NOT_STARTED');
  assert.equal(evt.payload.appointmentId, missed);
  assert.ok(Number.isInteger(evt.payload.feeMinor));

  const again = await repo.closeStaleVisits(); // nothing left to do for those: no second event
  assert.equal((await infra.col.appointments().findOne({ _id: missed }))!.pendingEvents.filter((e) => e.type === 'AppointmentNoShow').length, 1);
  assert.ok(typeof again.missed === 'number');
});

// ------------------------------------------------------------------ bad requests are 4xx, never 500
test('an oversized body is 413 and malformed JSON is 400 with a fixed message (the request is never echoed)', async () => {
  const token = await as('anyone');
  const big = await call('POST', '/v1/appointments', token, undefined, { 'idempotency-key': 'big-body-1234' }, JSON.stringify({ doctorId: 'x'.repeat(300_000) }));
  assert.equal(big.status, 413);
  const broken = await call('POST', '/v1/appointments', token, undefined, { 'idempotency-key': 'broken-json-1' }, '{"doctorId": "docA", "secret": "do-not-echo"');
  assert.equal(broken.status, 400);
  const text = await broken.text();
  assert.doesNotMatch(text, /do-not-echo|SyntaxError|node_modules/);
  assert.equal(JSON.parse(text).message, 'The request body is not valid JSON');
});

// ------------------------------------------------------------------ deleting an account (Identity asks; the event follows)
test('closing check counts upcoming and unpaid-but-held visits, only the caller\u2019s own; UserDeleted anonymises the rest', async () => {
  const me = 'closing-1';
  const member = { id: randomUUID(), name: 'Little Meera', relation: 'child' };
  const first = await book(me, 'docC', at(13, '16:30'), randomUUID(), member);
  assert.equal(first.status, 201);
  const mine = await first.json();
  assert.equal((await book('closing-other', 'docB', at(13, '16:30'))).status, 201); // someone else's visit must not count
  const closing = async (who: string) => (await call('GET', '/v1/account/closing', await as(who))).json();
  assert.deepEqual(await closing(me), { openVisits: 1 }, 'a held visit counts');
  assert.equal((await call('GET', '/v1/account/closing', await as('docA', 'doctor'))).status, 403, 'patients only');
  assert.equal((await call('GET', '/v1/account/closing')).status, 401);

  await repo.transition(mine.id, 'CONFIRMED', { actorRole: 'system' });
  assert.deepEqual(await closing(me), { openVisits: 1 }, 'a confirmed visit counts');
  await repo.transition(mine.id, 'CANCELLED', { actorRole: 'patient', actorId: me });
  assert.deepEqual(await closing(me), { openVisits: 0 }, 'a cancelled one does not');

  const { onUserDeleted } = await import('../src/user-events');
  const evt = { eventId: randomUUID(), type: 'UserDeleted', version: 1, occurredAt: new Date().toISOString(), payload: { userId: me } };
  await onUserDeleted(evt);
  await onUserDeleted(evt); // delivered twice: harmless
  const doc = await infra.col.appointments().findOne({ _id: mine.id });
  assert.equal(doc?.forMember, null, 'the family member\u2019s name is gone');
  assert.equal(doc?.status, 'CANCELLED', 'the clinic\u2019s record of what happened stays');
  await assert.rejects(() => onUserDeleted({ ...evt, payload: {} }), /malformed/);
});
