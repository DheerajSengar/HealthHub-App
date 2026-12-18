import { test } from 'node:test';
import assert from 'node:assert/strict';
import { ValidationError } from './errors';
import { validateAddress, validateBirthYear, validateId, validateMember, validateMobile, validateProfileUpdate } from './profile';

const NOW = new Date('2026-12-18T10:00:00Z');
const goodAddress = {
  label: 'home',
  contactName: 'Asha Rao',
  contactPhone: '98765 43210',
  line1: '12, Green Park',
  city: 'Noida',
  state: 'Uttar Pradesh',
  pincode: '201301',
};

test('mobile numbers: common Indian formats normalise to 10 digits; everything else is rejected', () => {
  assert.equal(validateMobile('9876543210'), '9876543210');
  assert.equal(validateMobile('98765 43210'), '9876543210');
  assert.equal(validateMobile('+91-98765-43210'), '9876543210');
  assert.equal(validateMobile('919876543210'), '9876543210');
  assert.equal(validateMobile('09876543210'), '9876543210');
  for (const bad of ['1234567890', '98765', '98765432100', 'abcdefghij', '', '+1 415 555 0100']) {
    assert.throws(() => validateMobile(bad), ValidationError, bad);
  }
  assert.throws(() => validateMobile(9876543210 as unknown), ValidationError);
});

test('birth year: whole years from 120 ago to this year only', () => {
  assert.equal(validateBirthYear(1990, NOW), 1990);
  assert.equal(validateBirthYear(2026, NOW), 2026);
  assert.equal(validateBirthYear(1906, NOW), 1906);
  for (const bad of [2027, 1905, 1990.5, '1990', null, NaN]) {
    assert.throws(() => validateBirthYear(bad, NOW), ValidationError, String(bad));
  }
});

test('member: trims, collapses whitespace and checks every field', () => {
  const m = validateMember({ name: '  Asha   Rao ', relation: 'parent', gender: 'female', birthYear: 1960 }, NOW);
  assert.deepEqual(m, { name: 'Asha Rao', relation: 'parent', gender: 'female', birthYear: 1960 });
  assert.throws(() => validateMember({ name: '', relation: 'parent', gender: 'female', birthYear: 1960 }, NOW), ValidationError);
  assert.throws(() => validateMember({ name: 'x'.repeat(101), relation: 'parent', gender: 'female', birthYear: 1960 }, NOW), ValidationError);
  assert.throws(() => validateMember({ name: 'A', relation: 'self', gender: 'female', birthYear: 1960 }, NOW), ValidationError);
  assert.throws(() => validateMember({ name: 'A', relation: 'parent', gender: 'x', birthYear: 1960 }, NOW), ValidationError);
  assert.throws(() => validateMember({ name: 'A\u0000B', relation: 'parent', gender: 'male', birthYear: 1960 }, NOW), ValidationError);
  assert.throws(() => validateMember(null, NOW), ValidationError);
  assert.throws(() => validateMember([] as unknown as Record<string, unknown>, NOW), ValidationError);
});

test('member: unknown fields (including userId) are ignored, never copied', () => {
  const m = validateMember({ name: 'A', relation: 'child', gender: 'male', birthYear: 2015, userId: 'someone-else', _id: 'x' }, NOW);
  assert.deepEqual(Object.keys(m).sort(), ['birthYear', 'gender', 'name', 'relation']);
});

test('address: valid input is normalised', () => {
  const a = validateAddress({ ...goodAddress, line2: '  Sector 5 ', location: { lat: 28.535516, lng: 77.391026 } });
  assert.equal(a.contactPhone, '9876543210');
  assert.equal(a.line2, 'Sector 5');
  assert.equal(a.landmark, '');
  assert.deepEqual(a.location, { lat: 28.53552, lng: 77.39103 });
  assert.equal(validateAddress(goodAddress).location, null);
});

test('address: bad pincode, label, phone and coordinates are rejected', () => {
  for (const pincode of ['012345', '20130', '2013011', 'abcdef', '']) {
    assert.throws(() => validateAddress({ ...goodAddress, pincode }), ValidationError, pincode);
  }
  assert.throws(() => validateAddress({ ...goodAddress, label: 'office' }), ValidationError);
  assert.throws(() => validateAddress({ ...goodAddress, contactPhone: '12345' }), ValidationError);
  assert.throws(() => validateAddress({ ...goodAddress, line1: '   ' }), ValidationError);
  assert.throws(() => validateAddress({ ...goodAddress, location: { lat: 91, lng: 0 } }), ValidationError);
  assert.throws(() => validateAddress({ ...goodAddress, location: { lat: 10, lng: 181 } }), ValidationError);
  assert.throws(() => validateAddress({ ...goodAddress, location: { lat: '10', lng: 20 } }), ValidationError);
  assert.throws(() => validateAddress({ ...goodAddress, location: { lat: 10 } }), ValidationError);
});

test('profile update: only present fields change; null clears; empty is an error', () => {
  assert.deepEqual(validateProfileUpdate({ phone: '9876543210' }, NOW), { phone: '9876543210' });
  assert.deepEqual(validateProfileUpdate({ phone: null, gender: null, birthYear: null }, NOW), { phone: null, gender: null, birthYear: null });
  assert.deepEqual(validateProfileUpdate({ name: ' Asha ' }, NOW), { name: 'Asha' });
  assert.throws(() => validateProfileUpdate({}, NOW), ValidationError);
  assert.throws(() => validateProfileUpdate({ email: 'a@b.co' }, NOW), ValidationError); // email cannot be changed here
  assert.throws(() => validateProfileUpdate({ gender: 'robot' }, NOW), ValidationError);
});

test('ids must be UUIDs', () => {
  assert.equal(validateId('3F2504E0-4F89-41D3-9A0C-0305E82C3301'), '3f2504e0-4f89-41d3-9a0c-0305e82c3301');
  for (const bad of ['', 'abc', '3f2504e0-4f89-41d3-9a0c-0305e82c330', 5, null, "x' OR '1'='1"]) {
    assert.throws(() => validateId(bad), ValidationError, String(bad));
  }
});
