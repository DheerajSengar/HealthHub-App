import { test } from 'node:test';
import assert from 'node:assert/strict';
import { parseForMember } from './for-member';

const ID = '3f2504e0-4f89-41d3-9a0c-0305e82c3301';

test('no member means the visit is for the account holder', () => {
  assert.equal(parseForMember(undefined), null);
  assert.equal(parseForMember(null), null);
});

test('a valid snapshot is normalised', () => {
  assert.deepEqual(parseForMember({ id: ID.toUpperCase(), name: '  Meera   Rao ', relation: 'parent' }), { id: ID, name: 'Meera Rao', relation: 'parent' });
});

test('anything malformed is rejected', () => {
  const ok = { id: ID, name: 'A', relation: 'child' };
  const bad: unknown[] = [
    'text', 5, true, [], { ...ok, id: 'x' }, { ...ok, id: undefined }, { ...ok, name: '' }, { ...ok, name: '   ' }, { ...ok, name: 7 },
    { ...ok, name: 'a'.repeat(101) }, { ...ok, name: 'a\u0007b' }, { ...ok, relation: 'self' }, { ...ok, relation: 'CHILD' }, { ...ok, relation: undefined },
  ];
  for (const b of bad) assert.throws(() => parseForMember(b), Error, JSON.stringify(b));
});

test('extra fields are dropped', () => {
  const m = parseForMember({ id: ID, name: 'A', relation: 'other', patientId: 'evil', role: 'admin' });
  assert.deepEqual(Object.keys(m!).sort(), ['id', 'name', 'relation']);
});
