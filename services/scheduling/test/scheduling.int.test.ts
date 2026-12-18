// Integration test against a real (in-memory) MongoDB replica set: no Docker needed.
// First run downloads a mongod binary (cached afterwards).
import { after, before, test } from 'node:test';
import assert from 'node:assert/strict';
import { MongoMemoryServer } from 'mongodb-memory-server';

let rs: MongoMemoryServer; // standalone on purpose: proves no replica set / transactions are needed
let infra: typeof import('../src/infra');
let repo: typeof import('../src/repository');

// A date 3 days out; doctor works that weekday 09:00-10:00 UTC in 30 min slots.
const day = new Date(Date.now() + 3 * 86_400_000);
const dateStr = day.toISOString().slice(0, 10);
const slotStart = new Date(`${dateStr}T09:00:00.000Z`);

before(async () => {
  rs = await MongoMemoryServer.create();
  process.env.MONGO_URL = rs.getUri();
  process.env.MONGO_DB = 'scheduling_test';
  infra = await import('../src/infra');
  repo = await import('../src/repository');
  await infra.connectDb();
  await repo.setAvailability('doc1', { displayName: 'Dr One', specialty: 'General Medicine' }, 50000, 0, [
    { weekday: day.getUTCDay(), startMinute: 540, endMinute: 600, slotMinutes: 30 },
  ]);
});

after(async () => {
  await infra?.client.close();
  await rs?.stop();
});

test('slots are listed and a booked slot disappears', async () => {
  const before = await repo.listSlots('doc1', dateStr, 1);
  assert.equal(before.length, 2);
  const appt = await repo.book('patient-a', 'doc1', slotStart, 'key-aaaaaaaa');
  assert.equal(appt.status, 'HELD');
  assert.equal(appt.feeMinor, 50000);
  const after = await repo.listSlots('doc1', dateStr, 1);
  assert.equal(after.length, 1);
});

test('idempotent retry returns the same appointment', async () => {
  const first = await repo.book('patient-a', 'doc1', slotStart, 'key-aaaaaaaa');
  const again = await repo.book('patient-a', 'doc1', slotStart, 'key-aaaaaaaa');
  assert.equal(first.id, again.id);
});

test('race: many patients, one slot -> exactly one winner', async () => {
  const slot2 = new Date(slotStart.getTime() + 30 * 60_000);
  const results = await Promise.allSettled(
    Array.from({ length: 8 }, (_, i) => repo.book(`racer-${i}`, 'doc1', slot2, `race-key-${i}-xxxx`)),
  );
  const ok = results.filter((r) => r.status === 'fulfilled');
  const failed = results.filter((r) => r.status === 'rejected') as PromiseRejectedResult[];
  assert.equal(ok.length, 1, 'exactly one booking must succeed');
  assert.ok(failed.every((f) => f.reason instanceof repo.SlotUnavailableError));
  const active = await infra.col.appointments().countDocuments({ doctorId: 'doc1', startAt: slot2 });
  assert.equal(active, 1);
});

test('off-grid or unoffered time cannot be booked', async () => {
  const off = new Date(slotStart.getTime() + 7 * 60_000);
  await assert.rejects(() => repo.book('patient-b', 'doc1', off, 'key-bbbbbbbb'), repo.SlotUnavailableError);
});

test('state change and its event are recorded atomically on the same document', async () => {
  const appt = await infra.col.appointments().findOne({ patientId: 'patient-a' });
  assert.ok(appt);
  const confirmed = await repo.transition(appt._id, 'CONFIRMED', { actorRole: 'system' });
  assert.equal(confirmed.status, 'CONFIRMED');
  const doc = await infra.col.appointments().findOne({ _id: appt._id });
  assert.deepEqual(doc?.pendingEvents.map((e) => e.type), ['AppointmentHeld', 'AppointmentConfirmed']);
  assert.equal(doc?.hasPending, true);
});
test('illegal transitions and foreign access are rejected', async () => {
  const appt = await infra.col.appointments().findOne({ patientId: 'patient-a' });
  assert.ok(appt);
  await assert.rejects(() => repo.transition(appt._id, 'HELD' as never, { actorRole: 'system' }));
  await assert.rejects(
    () => repo.transition(appt._id, 'CANCELLED', { actorRole: 'patient', actorId: 'someone-else' }),
    repo.ForbiddenError,
  );
});

test('cancelling frees the slot for someone else', async () => {
  const appt = await infra.col.appointments().findOne({ patientId: 'patient-a' });
  assert.ok(appt);
  await repo.transition(appt._id, 'CANCELLED', { actorRole: 'doctor', actorId: 'doc1' });
  const rebook = await repo.book('patient-c', 'doc1', slotStart, 'key-cccccccc');
  assert.equal(rebook.status, 'HELD');
});

test('stale holds are expired', async () => {
  await infra.col
    .appointments()
    .updateOne({ patientId: 'patient-c' }, { $set: { heldAt: new Date(Date.now() - 11 * 60_000) } });
  const n = await repo.expireStaleHolds();
  assert.equal(n, 1);
  const doc = await infra.col.appointments().findOne({ patientId: 'patient-c' });
  assert.equal(doc?.status, 'EXPIRED');
});



test('relay publishes pending events in order per appointment, then clears them', async () => {
  const seen: { type: string; payload: Record<string, unknown> }[] = [];
  const n = await infra.relayOnce(async (e) => {
    assert.equal(e.version, 1);
    assert.ok(e.eventId.length > 10);
    assert.equal(JSON.stringify(e.payload).includes('note'), false); // events carry no free text
    seen.push(e);
  });
  assert.ok(n >= 4);
  const byAppt = new Map<string, string[]>();
  for (const e of seen) byAppt.set(e.payload.appointmentId as string, [...(byAppt.get(e.payload.appointmentId as string) ?? []), e.type]);
  for (const types of byAppt.values()) assert.equal(types[0], 'AppointmentHeld'); // Held always first
  assert.equal(await infra.col.appointments().countDocuments({ hasPending: true }), 0);
  assert.equal(await infra.relayOnce(async () => assert.fail('nothing should be left to publish')), 0);
});

test('relay failure keeps unsent events, removes sent ones, and retries later', async () => {
  await repo.setAvailability('doc2', { displayName: 'Dr Two', specialty: 'Dermatology' }, 1000, 0, [
    { weekday: day.getUTCDay(), startMinute: 540, endMinute: 600, slotMinutes: 30 },
  ]);
  const appt = await repo.book('patient-r', 'doc2', slotStart, 'key-relay-aaaa');
  await repo.transition(appt.id, 'CONFIRMED', { actorRole: 'system' }); // now 2 pending events

  let calls = 0;
  await assert.rejects(() =>
    infra.relayOnce(async () => {
      calls++;
      if (calls === 2) throw new Error('broker down');
    }),
  );
  const doc = await infra.col.appointments().findOne({ _id: appt.id });
  assert.deepEqual(doc?.pendingEvents.map((e) => e.type), ['AppointmentConfirmed']); // Held was sent, Confirmed was not
  assert.equal(doc?.hasPending, true);
  assert.equal(doc?.relayLockUntil, null); // lease released so the next tick can retry

  const retried: string[] = [];
  await infra.relayOnce(async (e) => void retried.push(e.type));
  assert.deepEqual(retried, ['AppointmentConfirmed']);
});

test('a lease prevents two relays from publishing the same document at once', async () => {
  const appt = await infra.col.appointments().findOne({ patientId: 'patient-r' });
  assert.ok(appt);
  await repo.transition(appt._id, 'CANCELLED', { actorRole: 'doctor', actorId: 'doc2' });
  await infra.col.appointments().updateOne({ _id: appt._id }, { $set: { relayLockUntil: new Date(Date.now() + 60_000) } });
  assert.equal(await infra.relayOnce(async () => assert.fail('locked document must be skipped')), 0);
  await infra.col.appointments().updateOne({ _id: appt._id }, { $set: { relayLockUntil: null } });
  assert.equal(await infra.relayOnce(async () => {}), 1);
});

// ---- reactions to Billing's events (the bus itself is tested in libs/eventbus) ----
const payEvt = (type: string, appointmentId: unknown, eventId = `evt-${Math.random()}`) => ({
  eventId,
  type,
  version: 1,
  occurredAt: new Date().toISOString(),
  payload: { appointmentId },
});

async function heldAppointment(patient: string, minute: number) {
  const start = new Date(`${dateStr}T${String(10 + Math.floor(minute / 60)).padStart(2, '0')}:${String(minute % 60).padStart(2, '0')}:00.000Z`);
  return repo.book(patient, 'doc-pay', start, `key-${patient}-${minute}`);
}

test('PaymentReceived confirms the appointment once; a duplicate delivery changes nothing', async () => {
  const { handlePaymentEvent } = await import('../src/payment-events');
  await repo.setAvailability('doc-pay', { displayName: 'Dr Pay', specialty: 'General Medicine' }, 70000, 0, [
    { weekday: day.getUTCDay(), startMinute: 600, endMinute: 720, slotMinutes: 30 },
  ]);
  const a = await heldAppointment('pay-p1', 0);
  const e = payEvt('PaymentReceived', a.id, 'evt-fixed-1');
  await handlePaymentEvent(e);
  await handlePaymentEvent(e); // redelivery
  const [mine] = await repo.listForUser('pay-p1', 'patient');
  assert.equal(mine.status, 'CONFIRMED');
  const doc = await infra.col.appointments().findOne({ _id: a.id });
  assert.equal(doc!.pendingEvents.filter((x) => x.type === 'AppointmentConfirmed').length, 1, 'exactly one confirmation event');
});

test('PaymentFailed releases the hold so someone else can book the slot', async () => {
  const { handlePaymentEvent } = await import('../src/payment-events');
  const a = await heldAppointment('pay-p2', 30);
  await handlePaymentEvent(payEvt('PaymentFailed', a.id));
  assert.equal((await repo.listForUser('pay-p2', 'patient'))[0].status, 'EXPIRED');
  const again = await heldAppointment('pay-p3', 30);
  assert.equal(again.status, 'HELD');
});

test('a payment that arrives after the hold expired is ignored (Billing refunds it), not retried or dead-lettered', async () => {
  const { handlePaymentEvent } = await import('../src/payment-events');
  const a = await heldAppointment('pay-p4', 60);
  await repo.transition(a.id, 'EXPIRED', { actorRole: 'system', reason: 'HOLD_TIMEOUT' });
  await handlePaymentEvent(payEvt('PaymentReceived', a.id)); // must resolve, not throw
  assert.equal((await repo.listForUser('pay-p4', 'patient'))[0].status, 'EXPIRED');
});

test('unknown appointments and malformed events are non-retryable', async () => {
  const { handlePaymentEvent } = await import('../src/payment-events');
  const { NonRetryableError } = await import('@careconnect/eventbus');
  await assert.rejects(handlePaymentEvent(payEvt('PaymentReceived', 'does-not-exist', 'evt-unknown')), NonRetryableError);
  // The dedupe marker was removed, so a replay after the cause is fixed can run.
  assert.equal(await infra.col.processed().findOne({ _id: 'evt-unknown' }), null);
  await assert.rejects(handlePaymentEvent(payEvt('PaymentReceived', 42)), NonRetryableError);
});
