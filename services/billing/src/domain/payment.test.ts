import { test } from 'node:test';
import assert from 'node:assert/strict';
import { MAX_ATTEMPTS, canTransition, checkPayable, onAppointmentClosed } from './payment';

const now = new Date('2030-01-01T10:00:00Z');
const base = { status: 'PENDING' as const, attempts: 0, maxAttempts: MAX_ATTEMPTS, expiresAt: new Date('2030-01-01T10:10:00Z') };

test('only PENDING can be paid, and only before the hold expires', () => {
  assert.deepEqual(checkPayable(base, now), { ok: true });
  assert.deepEqual(checkPayable({ ...base, expiresAt: now }, now), { ok: false, reason: 'HOLD_EXPIRED' }, 'expiry is exclusive');
  assert.deepEqual(checkPayable({ ...base, status: 'SUCCEEDED' }, now), { ok: false, reason: 'NOT_PENDING' });
  assert.deepEqual(checkPayable({ ...base, status: 'VOID' }, now), { ok: false, reason: 'NOT_PENDING' });
});

test('attempts are capped', () => {
  assert.equal(checkPayable({ ...base, attempts: MAX_ATTEMPTS - 1 }, now).ok, true);
  assert.deepEqual(checkPayable({ ...base, attempts: MAX_ATTEMPTS }, now), { ok: false, reason: 'ATTEMPTS_EXHAUSTED' });
});

test('state machine: paid money can only go back via a refund; dead payments stay dead', () => {
  assert.ok(canTransition('PENDING', 'SUCCEEDED'));
  assert.ok(canTransition('PENDING', 'VOID'));
  assert.ok(canTransition('SUCCEEDED', 'REFUNDED'));
  assert.ok(!canTransition('SUCCEEDED', 'VOID'));
  assert.ok(!canTransition('SUCCEEDED', 'FAILED'));
  assert.ok(!canTransition('VOID', 'SUCCEEDED'), 'a voided payment can never be charged later');
  assert.ok(!canTransition('FAILED', 'SUCCEEDED'));
  assert.ok(!canTransition('REFUNDED', 'SUCCEEDED'));
});

test('closing the appointment: void unpaid, refund paid, leave the rest alone', () => {
  assert.equal(onAppointmentClosed('PENDING'), 'VOID');
  assert.equal(onAppointmentClosed('SUCCEEDED'), 'REFUND');
  for (const s of ['FAILED', 'VOID', 'REFUNDED'] as const) assert.equal(onAppointmentClosed(s), 'NONE');
});
