import { test } from 'node:test';
import assert from 'node:assert/strict';
import { MAX_BALANCE_MINOR, MAX_TOPUP_MINOR, MIN_TOPUP_MINOR, checkTopup, isCredit } from './wallet';

test('a top-up inside the limits is accepted', () => {
  assert.deepEqual(checkTopup(50_000, 0), { ok: true, amountMinor: 50_000 });
  assert.equal(checkTopup(MIN_TOPUP_MINOR, 0).ok, true);
  assert.equal(checkTopup(MAX_TOPUP_MINOR, 0).ok, true);
});

test('anything that is not a whole number of paise is rejected as INVALID_AMOUNT', () => {
  for (const bad of [undefined, null, '50000', 500.5, NaN, Infinity, {}, [], true]) {
    const r = checkTopup(bad, 0);
    assert.equal(r.ok, false, String(bad));
    if (!r.ok) {
      assert.equal(r.code, 'INVALID_AMOUNT');
      assert.equal(r.status, 400);
    }
  }
});

test('too small, too large, zero and negative amounts are rejected with their own codes', () => {
  const code = (n: number) => {
    const r = checkTopup(n, 0);
    return r.ok ? 'OK' : r.code;
  };
  assert.equal(code(MIN_TOPUP_MINOR - 1), 'BELOW_MINIMUM');
  assert.equal(code(0), 'BELOW_MINIMUM');
  assert.equal(code(-10_000), 'BELOW_MINIMUM');
  assert.equal(code(MAX_TOPUP_MINOR + 1), 'ABOVE_MAXIMUM');
});

test('the wallet cannot be filled past its maximum, and the message says how much room is left', () => {
  assert.equal(checkTopup(100_000, MAX_BALANCE_MINOR - 100_000).ok, true, 'exactly full is fine');
  const r = checkTopup(100_001, MAX_BALANCE_MINOR - 100_000);
  assert.equal(r.ok, false);
  if (!r.ok) {
    assert.equal(r.code, 'WALLET_LIMIT');
    assert.equal(r.status, 409);
    assert.match(r.message, /Rs 1000\b/);
  }
});

test('only a payment takes money out', () => {
  assert.equal(isCredit('PAYMENT'), false);
  for (const k of ['TOPUP', 'REFUND', 'REWARD'] as const) assert.equal(isCredit(k), true);
});
