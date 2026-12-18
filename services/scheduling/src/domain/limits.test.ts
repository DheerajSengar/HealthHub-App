import test from 'node:test';
import assert from 'node:assert/strict';
import {
  BOOKING_HORIZON_MS,
  MAX_FEE_MINOR,
  MAX_HELD_PER_PATIENT,
  NO_SHOW_GRACE_MS,
  START_EARLY_MS,
  startWindow,
  withinBookingHorizon,
} from './appointment';

const at = (iso: string) => new Date(iso);

test('a doctor can start from 10 minutes before the slot until 15 minutes after it ended, not before and not after', () => {
  const start = at('2030-01-10T10:00:00Z');
  const end = at('2030-01-10T10:30:00Z');
  assert.equal(startWindow(start, end, new Date(start.getTime() - START_EARLY_MS - 1)), 'TOO_EARLY');
  assert.equal(startWindow(start, end, new Date(start.getTime() - START_EARLY_MS)), 'OK');
  assert.equal(startWindow(start, end, start), 'OK');
  assert.equal(startWindow(start, end, new Date(end.getTime() + NO_SHOW_GRACE_MS - 1)), 'OK');
  assert.equal(startWindow(start, end, new Date(end.getTime() + NO_SHOW_GRACE_MS)), 'TOO_LATE');
  assert.equal(startWindow(start, end, at('2030-01-09T10:00:00Z')), 'TOO_EARLY', 'a visit tomorrow cannot be opened today');
});

test('bookings open 60 days ahead, no further', () => {
  const now = at('2030-01-01T00:00:00Z');
  assert.equal(withinBookingHorizon(new Date(now.getTime() + BOOKING_HORIZON_MS), now), true);
  assert.equal(withinBookingHorizon(new Date(now.getTime() + BOOKING_HORIZON_MS + 1), now), false);
  assert.equal(withinBookingHorizon(new Date(now.getTime() - 1000), now), true, 'the past is the slot check\u2019s business, not the horizon\u2019s');
});

test('limits have sensible values', () => {
  assert.equal(MAX_HELD_PER_PATIENT, 3);
  assert.equal(MAX_FEE_MINOR, 5_000_000, '50,000 rupees in paise');
});
