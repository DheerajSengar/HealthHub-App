// Profile, family members and addresses over real HTTP against an in-memory MongoDB.
import { after, before, test } from 'node:test';
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { MongoMemoryServer } from 'mongodb-memory-server';
import { MongoClient } from 'mongodb';
import { generateSigningKey } from '../src/keys';
import { TokenService } from '../src/tokens';
import { UserService } from '../src/users';
import { ProfileService } from '../src/profile';
import { AccountService } from '../src/account';
import { RateLimiter } from '../src/rate-limiter';
import { createApp } from '../src/http';

let mongo: MongoMemoryServer;
let client: MongoClient;
let app: Awaited<ReturnType<typeof createApp>>;
let base: string;
let asha: string; // access tokens
let ravi: string;

const PW = 'a-long-test-password';
const call = (method: string, path: string, token?: string, body?: unknown) =>
  fetch(base + path, {
    method,
    headers: { 'content-type': 'application/json', ...(token ? { authorization: `Bearer ${token}` } : {}) },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
const register = async (email: string, name: string): Promise<string> => {
  const r = await call('POST', '/v1/auth/register', undefined, { email, password: PW, name });
  return (await r.json()).accessToken;
};

const member = (over: Record<string, unknown> = {}) => ({
  id: randomUUID(),
  name: 'Meera Rao',
  relation: 'parent',
  gender: 'female',
  birthYear: 1962,
  ...over,
});
const address = (over: Record<string, unknown> = {}) => ({
  id: randomUUID(),
  label: 'home',
  contactName: 'Asha Rao',
  contactPhone: '9876543210',
  line1: '12 Green Park',
  city: 'Noida',
  state: 'Uttar Pradesh',
  pincode: '201301',
  ...over,
});

before(async () => {
  mongo = await MongoMemoryServer.create();
  client = new MongoClient(mongo.getUri());
  await client.connect();
  const db = client.db('profile_test');
  const tokens = new TokenService(await generateSigningKey(), 'http://identity.test');
  const users = new UserService(db, tokens, new RateLimiter(50, 60_000));
  await users.ensureIndexes();
  const profile = new ProfileService(db);
  const account = new AccountService(db, users, { mailer: null, closingChecks: async () => ({ openVisits: 0, walletMinor: 0, currency: 'INR' }) });
  await profile.ensureIndexes();
  app = await createApp({ users, tokens, profile, account });
  await app.listen(0);
  base = `http://127.0.0.1:${(app.getHttpServer().address() as { port: number }).port}`;
  asha = await register('asha@example.com', 'Asha Rao');
  ravi = await register('ravi@example.com', 'Ravi Kumar');
});

after(async () => {
  await app?.close();
  await client?.close();
  await mongo?.stop();
});

test('every profile route needs a signed-in user', async () => {
  for (const [m, p] of [
    ['GET', '/v1/me/profile'],
    ['PUT', '/v1/me/profile'],
    ['GET', '/v1/me/members'],
    ['POST', '/v1/me/members'],
    ['GET', '/v1/me/addresses'],
    ['POST', '/v1/me/addresses'],
    ['DELETE', `/v1/me/members/${randomUUID()}`],
    ['DELETE', `/v1/me/addresses/${randomUUID()}`],
  ] as const) {
    assert.equal((await call(m, p)).status, 401, `${m} ${p}`);
  }
});

test('profile: read, update some fields, clear one, reject bad input; email cannot change', async () => {
  const first = await (await call('GET', '/v1/me/profile', asha)).json();
  assert.equal(first.email, 'asha@example.com');
  assert.equal(first.phone, null);
  assert.equal(first.passwordHash, undefined);

  const upd = await call('PUT', '/v1/me/profile', asha, { phone: '+91 98765 43210', gender: 'female', birthYear: 1990 });
  assert.equal(upd.status, 200);
  const p = await upd.json();
  assert.equal(p.phone, '9876543210');
  assert.equal(p.gender, 'female');
  assert.equal(p.birthYear, 1990);
  assert.equal(p.name, 'Asha Rao', 'untouched fields stay');

  const cleared = await (await call('PUT', '/v1/me/profile', asha, { phone: null })).json();
  assert.equal(cleared.phone, null);
  assert.equal(cleared.gender, 'female');

  assert.equal((await call('PUT', '/v1/me/profile', asha, { phone: '12345' })).status, 400);
  assert.equal((await call('PUT', '/v1/me/profile', asha, {})).status, 400);
  assert.equal((await call('PUT', '/v1/me/profile', asha, { email: 'evil@example.com' })).status, 400);
  assert.equal((await call('PUT', '/v1/me/profile', asha, { name: 'Asha K Rao' })).status, 200);
  assert.equal((await (await call('GET', '/v1/me', asha)).json()).name, 'Asha K Rao', 'rename shows up in /v1/me too');
});

test('members: create, retry with the same id is safe, list, edit, delete', async () => {
  const m = member();
  const created = await call('POST', '/v1/me/members', asha, m);
  assert.equal(created.status, 201);
  const body = await created.json();
  assert.equal(body.id, m.id);
  assert.equal(body.userId, undefined, 'internal owner id is never returned');

  const retry = await call('POST', '/v1/me/members', asha, m);
  assert.equal(retry.status, 200, 'same id again returns the existing member');
  assert.equal((await retry.json()).id, m.id);

  const list = (await (await call('GET', '/v1/me/members', asha)).json()).members;
  assert.equal(list.filter((x: { id: string }) => x.id === m.id).length, 1);

  const edit = await call('PUT', `/v1/me/members/${m.id}`, asha, { ...m, name: 'Meera K Rao', birthYear: 1961 });
  assert.equal(edit.status, 200);
  assert.equal((await edit.json()).name, 'Meera K Rao');

  assert.equal((await call('DELETE', `/v1/me/members/${m.id}`, asha)).status, 204);
  assert.equal((await call('DELETE', `/v1/me/members/${m.id}`, asha)).status, 404);
  assert.equal((await call('PUT', `/v1/me/members/${m.id}`, asha, m)).status, 404);
});

test('members: one user can never see, change or delete another user’s members', async () => {
  const m = member();
  assert.equal((await call('POST', '/v1/me/members', asha, m)).status, 201);

  const ravisList = (await (await call('GET', '/v1/me/members', ravi)).json()).members;
  assert.ok(!ravisList.some((x: { id: string }) => x.id === m.id));
  assert.equal((await call('PUT', `/v1/me/members/${m.id}`, ravi, member({ name: 'Hijacked' }))).status, 404);
  assert.equal((await call('DELETE', `/v1/me/members/${m.id}`, ravi)).status, 404);
  // Re-using someone else's id must not reveal or overwrite it.
  assert.equal((await call('POST', '/v1/me/members', ravi, { ...m, name: 'Stolen' })).status, 409);

  const still = (await (await call('GET', '/v1/me/members', asha)).json()).members.find((x: { id: string }) => x.id === m.id);
  assert.equal(still.name, 'Meera Rao');
});

test('members: a userId in the body is ignored; bad input is a 400; the cap is enforced', async () => {
  const m = member({ userId: 'someone-else' });
  assert.equal((await call('POST', '/v1/me/members', ravi, m)).status, 201);
  const doc = await client.db('profile_test').collection('profile_members').findOne({ _id: m.id as never });
  assert.ok(doc);
  assert.notEqual(doc.userId, 'someone-else');

  for (const bad of [member({ relation: 'self' }), member({ gender: 'x' }), member({ name: '' }), member({ birthYear: 2999 }), member({ id: 'nope' })]) {
    assert.equal((await call('POST', '/v1/me/members', ravi, bad)).status, 400, JSON.stringify(bad));
  }

  const tok = await register('many@example.com', 'Many');
  for (let i = 0; i < 10; i++) assert.equal((await call('POST', '/v1/me/members', tok, member({ name: `M${i}` }))).status, 201);
  assert.equal((await call('POST', '/v1/me/members', tok, member())).status, 400, 'the 11th is refused');
});

test('addresses: first one is the default, later ones are not, and "make default" moves it', async () => {
  const tok = await register('addr1@example.com', 'Addr One');
  const a1 = address({ label: 'home' });
  const a2 = address({ label: 'work', line1: 'Tower B, Sector 62' });
  const a3 = address({ label: 'other', line1: 'Farmhouse 3' });

  assert.equal((await (await call('POST', '/v1/me/addresses', tok, a1)).json()).isDefault, true);
  assert.equal((await (await call('POST', '/v1/me/addresses', tok, a2)).json()).isDefault, false);
  const created3 = await (await call('POST', '/v1/me/addresses', tok, { ...a3, makeDefault: true })).json();
  assert.equal(created3.isDefault, true);

  let list = (await (await call('GET', '/v1/me/addresses', tok)).json()).addresses;
  assert.deepEqual(list.filter((a: { isDefault: boolean }) => a.isDefault).map((a: { id: string }) => a.id), [a3.id]);

  const moved = await call('POST', `/v1/me/addresses/${a2.id}/default`, tok);
  assert.equal(moved.status, 200);
  list = (await (await call('GET', '/v1/me/addresses', tok)).json()).addresses;
  assert.deepEqual(list.filter((a: { isDefault: boolean }) => a.isDefault).map((a: { id: string }) => a.id), [a2.id]);
  assert.equal(list.length, 3);
});

test('addresses: deleting the default promotes another; deleting the last leaves none', async () => {
  const tok = await register('addr2@example.com', 'Addr Two');
  const a1 = address();
  const a2 = address({ label: 'work' });
  await call('POST', '/v1/me/addresses', tok, a1);
  await call('POST', '/v1/me/addresses', tok, a2);

  assert.equal((await call('DELETE', `/v1/me/addresses/${a1.id}`, tok)).status, 204);
  let list = (await (await call('GET', '/v1/me/addresses', tok)).json()).addresses;
  assert.equal(list.length, 1);
  assert.equal(list[0].id, a2.id);
  assert.equal(list[0].isDefault, true);

  assert.equal((await call('DELETE', `/v1/me/addresses/${a2.id}`, tok)).status, 204);
  list = (await (await call('GET', '/v1/me/addresses', tok)).json()).addresses;
  assert.deepEqual(list, []);
});

test('addresses: the database itself refuses a second default for one user', async () => {
  const tok = await register('addr3@example.com', 'Addr Three');
  const a1 = address();
  await call('POST', '/v1/me/addresses', tok, a1);
  const col = client.db('profile_test').collection('profile_addresses');
  const first = await col.findOne({ _id: a1.id as never });
  assert.ok(first);
  await assert.rejects(col.insertOne({ ...first, _id: randomUUID() as never, isDefault: true }), /E11000/);
});

test('addresses: edit, reject bad input, retry-safe create, isolation between users', async () => {
  const tok = await register('addr4@example.com', 'Addr Four');
  const a = address({ location: { lat: 28.535516, lng: 77.391026 } });
  const created = await call('POST', '/v1/me/addresses', tok, a);
  assert.equal(created.status, 201);
  assert.deepEqual((await created.json()).location, { lat: 28.53552, lng: 77.39103 });
  assert.equal((await call('POST', '/v1/me/addresses', tok, a)).status, 200, 'retry returns the same address');
  assert.equal((await (await call('GET', '/v1/me/addresses', tok)).json()).addresses.length, 1);

  const edit = await call('PUT', `/v1/me/addresses/${a.id}`, tok, { ...a, line1: '99 New Street', landmark: 'Near the park' });
  assert.equal(edit.status, 200);
  const edited = await edit.json();
  assert.equal(edited.line1, '99 New Street');
  assert.equal(edited.isDefault, true, 'editing does not change which address is the default');

  for (const bad of [address({ pincode: '12' }), address({ contactPhone: '123' }), address({ label: 'office' }), address({ city: '' })]) {
    assert.equal((await call('POST', '/v1/me/addresses', tok, bad)).status, 400, JSON.stringify(bad));
  }

  assert.equal((await call('PUT', `/v1/me/addresses/${a.id}`, ravi, a)).status, 404);
  assert.equal((await call('DELETE', `/v1/me/addresses/${a.id}`, ravi)).status, 404);
  assert.equal((await call('POST', `/v1/me/addresses/${a.id}/default`, ravi)).status, 404);
  assert.equal((await call('POST', '/v1/me/addresses', ravi, a)).status, 409, "someone else's id is refused, not overwritten");
  assert.equal((await call('DELETE', '/v1/me/addresses/not-a-uuid', tok)).status, 404);
});

test('addresses: at most 10 per user', async () => {
  const tok = await register('addr5@example.com', 'Addr Five');
  for (let i = 0; i < 10; i++) assert.equal((await call('POST', '/v1/me/addresses', tok, address({ line1: `${i} Road` }))).status, 201);
  assert.equal((await call('POST', '/v1/me/addresses', tok, address())).status, 400);
});
