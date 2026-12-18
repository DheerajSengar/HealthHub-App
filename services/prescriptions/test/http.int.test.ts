// The Prescriptions service over HTTP, on an in-memory MongoDB (no network, no cost).
// Visits arrive here as events from Scheduling; the tests feed the same handler the event bus calls.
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
let events: typeof import('../src/events');
let privateKey: CryptoKey;
const ISSUER = 'http://identity.test';

const mint = (sub: string, role: string, aud = 'careconnect') =>
  new SignJWT({ realm_access: { roles: [role] } }).setProtectedHeader({ alg: 'RS256', kid: 'k1' }).setIssuedAt().setIssuer(ISSUER).setAudience(aud).setSubject(sub).setExpirationTime('10m').sign(privateKey);

async function call(method: string, path: string, token?: string, body?: unknown) {
  const r = await fetch(`${base}/v1${path}`, { method, headers: { 'content-type': 'application/json', ...(token ? { authorization: `Bearer ${token}` } : {}) }, body: body === undefined ? undefined : JSON.stringify(body) });
  const text = await r.text();
  return { status: r.status, json: text ? JSON.parse(text) : null };
}

const med = (o: Record<string, unknown> = {}) => ({ name: 'Paracetamol', dose: '500 mg', timesOfDay: ['morning', 'night'], days: 5, instructions: 'After food', ...o });
const rx = (appointmentId: string, o: Record<string, unknown> = {}) => ({
  id: randomUUID(),
  appointmentId,
  diagnosis: 'Viral fever',
  items: [med()],
  advice: 'Rest and drink plenty of water.',
  followUpDays: 5,
  ...o,
});

type VisitType = 'AppointmentConfirmed' | 'AppointmentStarted' | 'AppointmentCompleted' | 'AppointmentCancelled' | 'AppointmentNoShow';
/** What Scheduling publishes for a visit (ids and times only, never a name). */
const visitEvent = (type: VisitType, id: string, doctorId: string, patientId: string, over: Record<string, unknown> = {}) =>
  events.handleEvent({
    eventId: randomUUID(),
    type,
    version: 1,
    occurredAt: new Date().toISOString(),
    payload: { appointmentId: id, doctorId, patientId, startAt: new Date(Date.now() - 600_000).toISOString(), endAt: new Date(Date.now() + 1_200_000).toISOString(), feeMinor: 50000, currency: 'INR', ...over },
  });
/** A visit that is under way: the doctor can write for it. */
async function liveVisit(doctorId: string, patientId: string) {
  const id = randomUUID();
  await visitEvent('AppointmentConfirmed', id, doctorId, patientId);
  await visitEvent('AppointmentStarted', id, doctorId, patientId);
  return id;
}

before(async () => {
  const pair = await generateKeyPair('RS256');
  privateKey = pair.privateKey;
  const jwk = { ...(await exportJWK(pair.publicKey)), kid: 'k1', alg: 'RS256', use: 'sig' };
  jwks = createServer((_q, res) => res.setHeader('content-type', 'application/json').end(JSON.stringify({ keys: [jwk] })));
  await new Promise<void>((r) => jwks.listen(0, '127.0.0.1', r));
  mongo = await MongoMemoryServer.create();
  Object.assign(process.env, { MONGO_URL: mongo.getUri(), MONGO_DB: 'prescriptions_test', JWT_ISSUER: ISSUER, JWKS_URL: `http://127.0.0.1:${(jwks.address() as { port: number }).port}/jwks.json` });
  infra = await import('../src/infra');
  events = await import('../src/events');
  await infra.connectDb();
  const { NestFactory } = require('@nestjs/core');
  const { Module } = require('@nestjs/common');
  const { DoctorPrescriptionsController, PatientPrescriptionsController, PrescriptionsErrorFilter } = await import('../src/prescriptions.controller');
  class TestModule {}
  Module({ controllers: [PatientPrescriptionsController, DoctorPrescriptionsController] })(TestModule);
  app = await NestFactory.create(TestModule, { logger: ['error'] });
  app.useGlobalFilters(new PrescriptionsErrorFilter());
  await app.listen(0);
  base = `http://127.0.0.1:${(app.getHttpServer().address() as { port: number }).port}`;
});
after(async () => {
  await app?.close();
  await infra?.client.close();
  await mongo?.stop();
  await new Promise((r) => jwks?.close(r));
});

test('only a doctor writes and only a patient reads: roles are enforced on every route', async () => {
  const doctor = await mint('doc-roles', 'doctor');
  const patient = await mint('pat-roles', 'patient');
  const admin = await mint('adm-roles', 'admin');
  const id = randomUUID();
  const cases = [
    ['GET', '/prescriptions', 'patient', undefined],
    ['GET', `/prescriptions/${id}`, 'patient', undefined],
    ['GET', '/doctor/prescriptions', 'doctor', undefined],
    ['POST', '/doctor/prescriptions', 'doctor', rx(randomUUID())],
    ['GET', `/doctor/prescriptions/${id}`, 'doctor', undefined],
    ['PUT', `/doctor/prescriptions/${id}`, 'doctor', rx(randomUUID())],
    ['POST', `/doctor/prescriptions/${id}/withdraw`, 'doctor', undefined],
  ] as const;
  for (const [method, path, role, body] of cases) {
    assert.equal((await call(method, path, undefined, body)).status, 401, `${method} ${path} with no token`);
    assert.equal((await call(method, path, admin, body)).status, 403, `${method} ${path} as an admin`);
    const wrong = role === 'patient' ? doctor : patient;
    assert.equal((await call(method, path, wrong, body)).status, 403, `${method} ${path} as the other role`);
  }
  assert.equal((await call('GET', '/prescriptions', await mint('p', 'patient', 'someone-else'))).status, 401, 'wrong audience');
});

test('a doctor can write once the consultation has started, for their own visit only', async () => {
  const doctor = await mint('doc-gate', 'doctor');
  const otherDoctor = await mint('doc-gate-2', 'doctor');
  const visit = randomUUID();

  const unknown = await call('POST', '/doctor/prescriptions', doctor, rx(visit));
  assert.equal(unknown.status, 404);
  assert.equal(unknown.json.code, 'VISIT_NOT_FOUND');

  await visitEvent('AppointmentConfirmed', visit, 'doc-gate', 'pat-gate');
  const early = await call('POST', '/doctor/prescriptions', doctor, rx(visit));
  assert.equal(early.status, 409);
  assert.equal(early.json.code, 'VISIT_NOT_STARTED');

  await visitEvent('AppointmentStarted', visit, 'doc-gate', 'pat-gate');
  const stranger = await call('POST', '/doctor/prescriptions', otherDoctor, rx(visit));
  assert.equal(stranger.status, 404, "another doctor's visit looks like one that does not exist");
  assert.equal(stranger.json.code, 'VISIT_NOT_FOUND');

  const body = rx(visit);
  const first = await call('POST', '/doctor/prescriptions', doctor, body);
  assert.equal(first.status, 201);
  assert.equal(first.json.status, 'ISSUED');
  assert.equal(first.json.revision, 1);
  assert.equal(first.json.items[0].name, 'Paracetamol');

  // the same request again (a retry after a dropped connection) is the same prescription, not a second one
  const again = await call('POST', '/doctor/prescriptions', doctor, body);
  assert.equal(again.status, 200);
  assert.equal(again.json.id, first.json.id);
  assert.equal(await infra.col.prescriptions().countDocuments({ appointmentId: visit }), 1);

  // a different id for the same visit is refused: change the first one instead
  const second = await call('POST', '/doctor/prescriptions', doctor, rx(visit));
  assert.equal(second.status, 409);
  assert.equal(second.json.code, 'ALREADY_WRITTEN');

  // one doctor cannot take over another doctor's id
  const hijack = await call('POST', '/doctor/prescriptions', otherDoctor, { ...body, appointmentId: randomUUID() });
  assert.equal(hijack.status, 409);
  assert.equal(hijack.json.code, 'ID_TAKEN');

  // still allowed once the visit is completed (writing it up afterwards)
  const done = randomUUID();
  await visitEvent('AppointmentStarted', done, 'doc-gate', 'pat-gate');
  await visitEvent('AppointmentCompleted', done, 'doc-gate', 'pat-gate');
  assert.equal((await call('POST', '/doctor/prescriptions', doctor, rx(done))).status, 201);
});

test('a cancelled or missed visit cannot have a prescription', async () => {
  const doctor = await mint('doc-closed', 'doctor');
  for (const closing of ['AppointmentCancelled', 'AppointmentNoShow'] as const) {
    const visit = randomUUID();
    await visitEvent('AppointmentConfirmed', visit, 'doc-closed', 'pat-closed');
    await visitEvent(closing, visit, 'doc-closed', 'pat-closed');
    const r = await call('POST', '/doctor/prescriptions', doctor, rx(visit));
    assert.equal(r.status, 409, closing);
    assert.equal(r.json.code, 'VISIT_CLOSED');
  }
});

test('events can arrive twice or in the wrong order and a visit never moves backwards', async () => {
  const visit = randomUUID();
  await visitEvent('AppointmentCompleted', visit, 'doc-order', 'pat-order'); // the late one first
  await visitEvent('AppointmentConfirmed', visit, 'doc-order', 'pat-order');
  await visitEvent('AppointmentStarted', visit, 'doc-order', 'pat-order');
  await visitEvent('AppointmentCompleted', visit, 'doc-order', 'pat-order'); // delivered twice
  const v = await infra.col.visits().findOne({ _id: visit });
  assert.equal(v?.status, 'COMPLETED');
  assert.equal(await infra.col.visits().countDocuments({ _id: visit }), 1);

  // a visit cancelled stays cancelled even if a stale "started" turns up afterwards
  const gone = randomUUID();
  await visitEvent('AppointmentConfirmed', gone, 'doc-order', 'pat-order');
  await visitEvent('AppointmentCancelled', gone, 'doc-order', 'pat-order');
  await visitEvent('AppointmentStarted', gone, 'doc-order', 'pat-order');
  assert.equal((await infra.col.visits().findOne({ _id: gone }))?.status, 'CANCELLED');

  // the people on a visit are fixed by the first event: a later event cannot swap the patient
  await visitEvent('AppointmentStarted', visit, 'doc-order', 'someone-else');
  assert.equal((await infra.col.visits().findOne({ _id: visit }))?.patientId, 'pat-order');
});

test('a malformed or unrelated event is dealt with, never stored half-way', async () => {
  const base = { eventId: randomUUID(), version: 1, occurredAt: new Date().toISOString() };
  await assert.rejects(events.handleEvent({ ...base, type: 'AppointmentStarted', payload: { appointmentId: randomUUID() } }), /malformed/);
  await assert.rejects(events.handleEvent({ ...base, type: 'AppointmentStarted', payload: { appointmentId: randomUUID(), doctorId: 'd', patientId: 'p', startAt: 'never', endAt: 'never' } }), /malformed/);
  await assert.rejects(events.handleEvent({ ...base, type: 'UserDeleted', payload: {} }), /malformed/);
  await events.handleEvent({ ...base, type: 'SomethingElse', payload: {} }); // ignored
  // the bus can hand over a Date as well as an ISO string
  const id = randomUUID();
  await events.handleEvent({ ...base, type: 'AppointmentStarted', payload: { appointmentId: id, doctorId: 'd', patientId: 'p', startAt: new Date(), endAt: new Date() } });
  assert.equal((await infra.col.visits().findOne({ _id: id }))?.rank, 2);
});

test('a patient reads their own prescriptions and nobody else’s', async () => {
  const doctor = await mint('doc-read', 'doctor');
  const mine = await mint('pat-read-1', 'patient');
  const theirs = await mint('pat-read-2', 'patient');
  const a = await liveVisit('doc-read', 'pat-read-1');
  const b = await liveVisit('doc-read', 'pat-read-2');
  const ra = (await call('POST', '/doctor/prescriptions', doctor, rx(a, { diagnosis: 'Common cold' }))).json;
  const rb = (await call('POST', '/doctor/prescriptions', doctor, rx(b))).json;

  const list = await call('GET', '/prescriptions', mine);
  assert.equal(list.status, 200);
  assert.deepEqual(list.json.prescriptions.map((p: { id: string }) => p.id), [ra.id]);
  const one = await call('GET', `/prescriptions/${ra.id}`, mine);
  assert.equal(one.status, 200);
  assert.equal(one.json.diagnosis, 'Common cold');
  assert.equal(one.json.appointmentId, a);
  // the patient's view never says who wrote it (the app joins it with the visit it already knows)
  assert.equal(JSON.stringify(one.json).includes('doc-read'), false);
  assert.equal(JSON.stringify(one.json).includes('pat-read'), false);

  // someone else's id is indistinguishable from one that does not exist
  const other = await call('GET', `/prescriptions/${rb.id}`, mine);
  const nothing = await call('GET', `/prescriptions/${randomUUID()}`, mine);
  assert.equal(other.status, 404);
  assert.deepEqual(other.json, nothing.json);
  assert.equal((await call('GET', '/prescriptions/not-an-id', mine)).status, 404);
  assert.equal((await call('GET', `/prescriptions/${rb.id}`, theirs)).status, 200);
});

test('what a doctor types is checked and never echoed back', async () => {
  const doctor = await mint('doc-valid', 'doctor');
  const visit = await liveVisit('doc-valid', 'pat-valid');
  const bads: [string, Record<string, unknown>][] = [
    ['an id that is not a UUID', { id: 'x' }],
    ['a visit id that is not a UUID', { appointmentId: 'x' }],
    ['no medicines', { items: [] }],
    ['medicines as text', { items: 'Paracetamol' }],
    ['thirteen medicines', { items: Array.from({ length: 13 }, () => med()) }],
    ['a medicine that is not an object', { items: ['Paracetamol'] }],
    ['a medicine with no name', { items: [med({ name: '  ' })] }],
    ['an 81 character name', { items: [med({ name: 'x'.repeat(81) })] }],
    ['a name that is an object', { items: [med({ name: { $ne: 1 } })] }],
    ['a 41 character dose', { items: [med({ dose: 'x'.repeat(41) })] }],
    ['an unknown time of day', { items: [med({ timesOfDay: ['midnight'] })] }],
    ['the same time of day twice', { items: [med({ timesOfDay: ['morning', 'morning'] })] }],
    ['times of day as text', { items: [med({ timesOfDay: 'morning' })] }],
    ['zero days', { items: [med({ days: 0 })] }],
    ['a fraction of a day', { items: [med({ days: 1.5 })] }],
    ['400 days', { items: [med({ days: 400 })] }],
    ['days as text', { items: [med({ days: '5' })] }],
    ['121 characters of instructions', { items: [med({ instructions: 'x'.repeat(121) })] }],
    ['a 201 character diagnosis', { diagnosis: 'x'.repeat(201) }],
    ['advice as a number', { advice: 7 }],
    ['601 characters of advice', { advice: 'x'.repeat(601) }],
    ['a follow-up in 0 days', { followUpDays: 0 }],
  ];
  for (const [what, over] of bads) {
    const r = await call('POST', '/doctor/prescriptions', doctor, rx(visit, over));
    assert.equal(r.status, 400, what);
    assert.equal(r.json.code, 'VALIDATION', what);
  }
  assert.equal(await infra.col.prescriptions().countDocuments({ appointmentId: visit }), 0, 'nothing was stored');

  // a rejected value is never repeated in the answer (it is medical information)
  const secret = 'SECRETDIAGNOSIS' + 'x'.repeat(300);
  const echoed = await call('POST', '/doctor/prescriptions', doctor, rx(visit, { diagnosis: secret }));
  assert.equal(echoed.status, 400);
  assert.equal(JSON.stringify(echoed.json).includes('SECRETDIAGNOSIS'), false);

  // control characters are removed and spaces tidied; a day-part list is put in the order of the day
  const ok = await call('POST', '/doctor/prescriptions', doctor, rx(visit, { diagnosis: '  Viral\u0000   fever ', items: [med({ name: 'Dolo\u0007 650', timesOfDay: ['night', 'morning', 'afternoon'] })], advice: 'Rest.\n\n\n\nDrink water.' }));
  assert.equal(ok.status, 201);
  assert.equal(ok.json.diagnosis, 'Viral fever');
  assert.equal(ok.json.items[0].name, 'Dolo 650');
  assert.deepEqual(ok.json.items[0].timesOfDay, ['morning', 'afternoon', 'night']);
  assert.equal(ok.json.advice, 'Rest.\n\nDrink water.');

  // "only when needed" is allowed: no time of day, no number of days, no dose
  const visit2 = await liveVisit('doc-valid', 'pat-valid');
  const prn = await call('POST', '/doctor/prescriptions', doctor, rx(visit2, { items: [{ name: 'Cetirizine' }], followUpDays: null }));
  assert.equal(prn.status, 201);
  assert.deepEqual(prn.json.items[0], { name: 'Cetirizine', dose: '', timesOfDay: [], days: null, instructions: '' });
});

test('a doctor can change a prescription, and withdraw it so the patient can no longer follow it', async () => {
  const doctor = await mint('doc-change', 'doctor');
  const otherDoctor = await mint('doc-change-2', 'doctor');
  const patient = await mint('pat-change', 'patient');
  const visit = await liveVisit('doc-change', 'pat-change');
  const made = (await call('POST', '/doctor/prescriptions', doctor, rx(visit))).json;

  const edited = await call('PUT', `/doctor/prescriptions/${made.id}`, doctor, rx(visit, { items: [med({ name: 'Ibuprofen', dose: '200 mg' })], followUpDays: null }));
  assert.equal(edited.status, 200);
  assert.equal(edited.json.revision, 2);
  assert.equal(edited.json.items[0].name, 'Ibuprofen');
  const seen = await call('GET', `/prescriptions/${made.id}`, patient);
  assert.equal(seen.json.revision, 2, 'the patient can tell it was changed');
  assert.equal(seen.json.items[0].name, 'Ibuprofen');

  assert.equal((await call('PUT', `/doctor/prescriptions/${made.id}`, otherDoctor, rx(visit))).status, 404, "not another doctor's");
  assert.equal((await call('POST', `/doctor/prescriptions/${made.id}/withdraw`, otherDoctor)).status, 404);
  assert.equal((await call('GET', `/doctor/prescriptions/${made.id}`, otherDoctor)).status, 404);
  assert.equal((await call('PUT', `/doctor/prescriptions/${made.id}`, doctor, rx(visit, { items: [] }))).status, 400);

  const withdrawn = await call('POST', `/doctor/prescriptions/${made.id}/withdraw`, doctor);
  assert.equal(withdrawn.status, 201);
  assert.equal(withdrawn.json.status, 'WITHDRAWN');
  assert.equal(withdrawn.json.items.length, 1, 'the doctor still sees what was withdrawn');
  const gone = (await call('GET', `/prescriptions/${made.id}`, patient)).json;
  assert.equal(gone.status, 'WITHDRAWN');
  assert.deepEqual([gone.items, gone.diagnosis, gone.advice, gone.followUpDays], [[], '', '', null], 'the patient is told it was withdrawn and sees nothing to follow');
  assert.equal((await call('GET', '/prescriptions', patient)).json.prescriptions[0].status, 'WITHDRAWN');
  const twice = await call('POST', `/doctor/prescriptions/${made.id}/withdraw`, doctor);
  assert.equal(twice.json.revision, withdrawn.json.revision, 'withdrawing twice changes nothing');

  // correcting it brings it back, with a higher revision
  const back = await call('PUT', `/doctor/prescriptions/${made.id}`, doctor, rx(visit));
  assert.equal(back.json.status, 'ISSUED');
  assert.equal(back.json.revision, withdrawn.json.revision + 1);
  assert.equal((await call('GET', '/doctor/prescriptions', doctor)).json.prescriptions.length, 1);
});

test('when a person deletes their account their prescriptions stay as the doctor’s record but point at nobody', async () => {
  const doctor = await mint('doc-gone', 'doctor');
  const patient = await mint('pat-gone', 'patient');
  const visit = await liveVisit('doc-gone', 'pat-gone');
  const made = (await call('POST', '/doctor/prescriptions', doctor, rx(visit))).json;
  const deleted = { eventId: randomUUID(), type: 'UserDeleted', version: 1, occurredAt: new Date().toISOString(), payload: { userId: 'pat-gone' } };
  await events.handleEvent(deleted);
  await events.handleEvent(deleted); // delivered twice: harmless

  assert.equal((await call('GET', '/prescriptions', patient)).json.prescriptions.length, 0);
  assert.equal((await call('GET', `/prescriptions/${made.id}`, patient)).status, 404);
  const kept = await call('GET', `/doctor/prescriptions/${made.id}`, doctor);
  assert.equal(kept.status, 200, "the doctor's record stays");
  const doc = await infra.col.prescriptions().findOne({ _id: made.id });
  assert.equal(doc?.patientId, null);
  assert.equal(JSON.stringify(doc).includes('pat-gone'), false, 'nothing left that names the person');

  // and a closed account can no longer be written for
  const again = await call('POST', '/doctor/prescriptions', doctor, rx(visit));
  assert.equal(again.status, 409);
  assert.equal(again.json.code, 'PATIENT_GONE');
  await events.handleEvent({ eventId: randomUUID(), type: 'AppointmentStarted', version: 1, occurredAt: new Date().toISOString(), payload: { appointmentId: visit, doctorId: 'doc-gone', patientId: 'pat-gone', startAt: new Date(), endAt: new Date() } });
  assert.equal((await infra.col.visits().findOne({ _id: visit }))?.patientId, null, 'a late event does not bring the person back');
});

test('a doctor cannot write more than the daily limit (a stolen login cannot flood patients)', async () => {
  const doctor = await mint('doc-limit', 'doctor');
  const before = infra.config.perDoctorPerDay;
  infra.config.perDoctorPerDay = 2;
  try {
    const bodies = [] as ReturnType<typeof rx>[];
    for (let i = 0; i < 3; i++) bodies.push(rx(await liveVisit('doc-limit', `pat-limit-${i}`)));
    const statuses: number[] = [];
    for (const b of bodies) statuses.push((await call('POST', '/doctor/prescriptions', doctor, b)).status);
    assert.deepEqual(statuses, [201, 201, 429]);
    // a retry of one already written is not a new prescription, so the limit does not refuse it
    assert.equal((await call('POST', '/doctor/prescriptions', doctor, bodies[0])).status, 200);
  } finally {
    infra.config.perDoctorPerDay = before;
  }
});
