import { test } from 'node:test';
import assert from 'node:assert/strict';
import {
  canTransition,
  assertTransition,
  IllegalTransitionError,
  isHoldExpired,
  patientCanCancel,
  HOLD_TTL_MS,
} from './appointment';
import { generateSlots, isOfferedSlot, SlotQuery } from './slots';

test('happy path transitions are allowed', () => {
  assert.ok(canTransition('HELD', 'CONFIRMED'));
  assert.ok(canTransition('CONFIRMED', 'IN_CONSULT'));
  assert.ok(canTransition('IN_CONSULT', 'COMPLETED'));
});

test('terminal states cannot move', () => {
  for (const s of ['COMPLETED', 'CANCELLED', 'NO_SHOW', 'EXPIRED'] as const) {
    assert.equal(canTransition(s, 'CONFIRMED'), false);
  }
});

test('cannot skip confirmation or complete without a consult', () => {
  assert.equal(canTransition('HELD', 'IN_CONSULT'), false);
  assert.equal(canTransition('CONFIRMED', 'COMPLETED'), false);
  assert.throws(() => assertTransition('HELD', 'COMPLETED'), IllegalTransitionError);
});

test('hold expires exactly at the TTL', () => {
  const held = new Date('2026-01-01T10:00:00Z');
  assert.equal(isHoldExpired(held, new Date(held.getTime() + HOLD_TTL_MS - 1)), false);
  assert.equal(isHoldExpired(held, new Date(held.getTime() + HOLD_TTL_MS)), true);
});

test('patient cancel cutoff is 2 hours', () => {
  const start = new Date('2026-01-01T10:00:00Z');
  assert.equal(patientCanCancel(start, new Date('2026-01-01T08:00:00Z')), true);
  assert.equal(patientCanCancel(start, new Date('2026-01-01T08:00:01Z')), false);
});

// 2026-01-05 is a Monday. Doctor in IST (+330): works Mon 09:00-11:00, 30 minute slots.
const baseQuery = (over: Partial<SlotQuery> = {}): SlotQuery => ({
  rules: [{ weekday: 1, startMinute: 9 * 60, endMinute: 11 * 60, slotMinutes: 30 }],
  tzOffsetMin: 330,
  fromLocalDate: '2026-01-05',
  days: 7,
  bookedStartsIso: new Set(),
  now: new Date('2026-01-01T00:00:00Z'),
  ...over,
});

test('generates 4 slots for a 2h window of 30 min, converted to UTC', () => {
  const slots = generateSlots(baseQuery());
  assert.equal(slots.length, 4);
  // 09:00 IST == 03:30 UTC
  assert.equal(slots[0].startAt.toISOString(), '2026-01-05T03:30:00.000Z');
  assert.equal(slots[3].endAt.toISOString(), '2026-01-05T05:30:00.000Z');
});

test('booked slots are excluded', () => {
  const booked = new Set(['2026-01-05T03:30:00.000Z']);
  const slots = generateSlots(baseQuery({ bookedStartsIso: booked }));
  assert.equal(slots.length, 3);
  assert.ok(!slots.some((s) => s.startAt.toISOString() === '2026-01-05T03:30:00.000Z'));
});

test('past slots are excluded', () => {
  const slots = generateSlots(baseQuery({ now: new Date('2026-01-05T04:00:00Z') }));
  assert.equal(slots.length, 2); // 04:00 and 04:30 UTC remain? 04:00 is not > now, so 04:30 and 05:00
  assert.equal(slots[0].startAt.toISOString(), '2026-01-05T04:30:00.000Z');
});

test('a 7 day window with one weekly rule yields one day of slots', () => {
  assert.equal(generateSlots(baseQuery({ days: 14 })).length, 8); // two Mondays
});

test('only offered slots are bookable', () => {
  const q = baseQuery();
  assert.equal(isOfferedSlot(q, new Date('2026-01-05T03:30:00Z')), true);
  assert.equal(isOfferedSlot(q, new Date('2026-01-05T03:45:00Z')), false); // off-grid
  assert.equal(isOfferedSlot(q, new Date('2026-01-06T03:30:00Z')), false); // Tuesday
});

test('invalid date string is rejected', () => {
  assert.throws(() => generateSlots(baseQuery({ fromLocalDate: '05-01-2026' })));
});
