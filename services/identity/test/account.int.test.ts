// Password change and reset, signing out everywhere, deleting an account. Real HTTP against an in-memory MongoDB.
import { after, before, test } from 'node:test';
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { MongoMemoryServer } from 'mongodb-memory-server';
import { MongoClient } from 'mongodb';
import { WindowLimiter } from '@careconnect/platform';
import type { Envelope } from '@careconnect/eventbus';
import { AccountService } from '../src/account';
import type { ClosingState } from '../src/closing-checks';
import { CodedError } from '../src/errors';
import { createApp } from '../src/http';
import { generateSigningKey } from '../src/keys';
import type { Mail, Mailer } from '../src/mailer';
import { ProfileService } from '../src/profile';
import { RateLimiter } from '../src/rate-limiter';
import { TokenService } from '../src/tokens';
import { UserService } from '../src/users';

let mongo: MongoMemoryServer;
let client: MongoClient;
let app: Awaited<ReturnType<typeof createApp>>;
let base: string;
let users: UserService;
let account: AccountService;
let profile: ProfileService;
let closing: ClosingState = { openVisits: 0, walletMinor: 0, currency: 'INR' };
let closingFails = false;
const sent: Mail[] = [];
const mailer: Mailer = { name: 'test', send: async (m) => void sent.push(m) };
const dbName = 'account_test';
const PW = 'a-long-test-password';
const NEW_PW = 'another-long-password';

const call = (method: string, path: string, body?: unknown, token?: string) =>
  fetch(base + path, {
    method,
    headers: { 'content-type': 'application/json', ...(token ? { authorization: `Bearer ${token}` } : {}) },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
const login = (email: string, password: string) => call('POST', '/v1/auth/login', { email, password });
const refresh = (token: string) => call('POST', '/v1/auth/refresh', { refreshToken: token });

let n = 0;
async function person(): Promise<{ email: string; id: string; access: string; refreshToken: string }> {
  const email = `acct${++n}-${randomUUID().slice(0, 6)}@example.com`;
  const s = await users.register(email, PW, 'Asha Test');
  return { email, id: s.user.id, access: s.accessToken, refreshToken: s.refreshToken };
}
/** The six-digit code from the newest email to this address. */
const codeFor = (email: string) => {
  const mail = [...sent].reverse().find((m) => m.to === email);
  assert.ok(mail, `no email was sent to ${email}`);
  return /\b(\d{6})\b/.exec(mail.text)![1];
};
async function ask(email: string, ip = '10.0.0.1') {
  const r = await call('POST', '/v1/auth/password/forgot', { email });
  await account.idle();
  void ip;
  return r;
}

before(async () => {
  mongo = await MongoMemoryServer.create();
  client = new MongoClient(mongo.getUri());
  await client.connect();
  const tokens = new TokenService(await generateSigningKey(), 'http://identity.test');
  users = new UserService(client.db(dbName), tokens, new RateLimiter(50, 60_000));
  await users.ensureIndexes();
  profile = new ProfileService(client.db(dbName));
  await profile.ensureIndexes();
  account = new AccountService(client.db(dbName), users, {
    mailer,
    closingChecks: async () => {
      if (closingFails) throw new CodedError(503, 'TRY_AGAIN_LATER', 'try later');
      return closing;
    },
    forgotPerIp: new WindowLimiter(1000, 60_000),
    resetFailuresPerIp: new WindowLimiter(1000, 60_000),
  });
  await account.ensureIndexes();
  app = await createApp({ users, tokens, profile, account });
  await app.listen(0);
  base = `http://127.0.0.1:${(app.getHttpServer().address() as { port: number }).port}`;
});

after(async () => {
  await app?.close();
  await client?.close();
  await mongo?.stop();
});

// ------------------------------------------------------------------ forgotten password
test('forgot: the same answer whether or not the address has an account, and a code only goes to a real one', async () => {
  const p = await person();
  const stranger = `nobody-${randomUUID().slice(0, 6)}@example.com`;
  const before = sent.length;
  const a = await ask(p.email);
  const b = await ask(stranger);
  assert.equal(a.status, 202);
  assert.equal(b.status, 202);
  assert.deepEqual(await a.json(), await b.json());
  assert.equal(sent.length, before + 1, 'only the real account got an email');
  assert.equal(sent.at(-1)!.to, p.email);
  assert.match(sent.at(-1)!.text, /\b\d{6}\b/);
  assert.equal((await call('POST', '/v1/auth/password/forgot', { email: 'not-an-email' })).status, 400);
});

test('reset: the code works once, replaces the password, and signs every device out', async () => {
  const p = await person();
  await ask(p.email);
  const code = codeFor(p.email);

  assert.equal((await call('POST', '/v1/auth/password/reset', { email: p.email, code, newPassword: NEW_PW })).status, 204);
  assert.equal((await login(p.email, PW)).status, 401, 'the old password is gone');
  assert.equal((await login(p.email, NEW_PW)).status, 200);
  assert.equal((await refresh(p.refreshToken)).status, 401, 'sessions from before the reset are dead');

  const again = await call('POST', '/v1/auth/password/reset', { email: p.email, code, newPassword: 'yet-another-password' });
  assert.equal(again.status, 400);
  assert.equal((await again.json()).code, 'RESET_CODE_INVALID', 'a used code is refused');
  assert.match(sent.at(-1)!.text, /was just changed/, 'the owner is told');
});

test('reset: wrong, expired and guessed codes all get one identical answer; five wrong tries burn the code', async () => {
  const p = await person();
  await ask(p.email);
  const code = codeFor(p.email);
  const wrong = code === '000000' ? '111111' : '000000';

  const replies = [];
  for (let i = 0; i < 5; i++) replies.push(await call('POST', '/v1/auth/password/reset', { email: p.email, code: wrong, newPassword: NEW_PW }));
  const unknown = await call('POST', '/v1/auth/password/reset', { email: `ghost-${randomUUID().slice(0, 6)}@example.com`, code: wrong, newPassword: NEW_PW });
  const bodies = await Promise.all([...replies, unknown].map(async (r) => [r.status, await r.json()]));
  for (const b of bodies) assert.deepEqual(b, [400, { code: 'RESET_CODE_INVALID', message: bodies[0][1].message }], 'no reply tells the cases apart');

  const late = await call('POST', '/v1/auth/password/reset', { email: p.email, code, newPassword: NEW_PW });
  assert.equal(late.status, 400, 'after five wrong tries even the right code is refused');
  assert.equal((await login(p.email, PW)).status, 200, 'and nothing changed');

  await ask(p.email); // a fresh code replaces the burnt one
  const fresh = codeFor(p.email);
  await client.db(dbName).collection('password_resets').updateOne({ _id: p.id as never }, { $set: { expiresAt: new Date(Date.now() - 1000) } });
  assert.equal((await call('POST', '/v1/auth/password/reset', { email: p.email, code: fresh, newPassword: NEW_PW })).status, 400, 'an expired code is refused');
});

test('reset: a too-short password is a plain validation error and does not use up a try', async () => {
  const p = await person();
  await ask(p.email);
  const code = codeFor(p.email);
  assert.equal((await call('POST', '/v1/auth/password/reset', { email: p.email, code, newPassword: 'short' })).status, 400);
  assert.equal((await call('POST', '/v1/auth/password/reset', { email: p.email, code, newPassword: NEW_PW })).status, 204);
});

test('reset codes are stored hashed, never in the clear', async () => {
  const p = await person();
  await ask(p.email);
  const code = codeFor(p.email);
  const doc = await client.db(dbName).collection('password_resets').findOne({ _id: p.id as never });
  assert.ok(doc);
  assert.doesNotMatch(JSON.stringify(doc), new RegExp(code));
  assert.match(String(doc.codeHash), /^scrypt\$/);
});

test('forgot: more than three emails to one address in an hour are dropped silently (the reply never changes)', async () => {
  const p = await person();
  const before = sent.length;
  for (let i = 0; i < 5; i++) assert.equal((await ask(p.email)).status, 202);
  assert.equal(sent.length - before, 3);
});

test('forgot: with no email provider the service says so instead of pretending', async () => {
  const quiet = new AccountService(client.db(dbName), users, { mailer: null, closingChecks: async () => closing });
  await assert.rejects(() => quiet.forgotPassword('someone@example.com', '1.1.1.1'), (e: CodedError) => e.status === 503 && e.code === 'RESET_UNAVAILABLE');
});

// ------------------------------------------------------------------ change password, sign out everywhere
test('change password: wrong current password is 403 (not 401); success keeps this device signed in and ends the others', async () => {
  const p = await person();
  const other = await users.login(p.email, PW, '9.9.9.9'); // a second device

  const bad = await call('POST', '/v1/me/password', { currentPassword: 'not-my-password', newPassword: NEW_PW }, p.access);
  assert.equal(bad.status, 403);
  assert.equal((await bad.json()).code, 'WRONG_PASSWORD');

  const same = await call('POST', '/v1/me/password', { currentPassword: PW, newPassword: PW }, p.access);
  assert.equal(same.status, 400);

  const ok = await call('POST', '/v1/me/password', { currentPassword: PW, newPassword: NEW_PW }, p.access);
  assert.equal(ok.status, 200);
  const session = await ok.json();
  assert.equal((await refresh(session.refreshToken)).status, 200, 'this device got a new session');
  assert.equal((await refresh(p.refreshToken)).status, 401);
  assert.equal((await refresh(other.refreshToken)).status, 401, 'the other device was signed out');
  assert.equal((await login(p.email, NEW_PW)).status, 200);
  assert.equal((await call('POST', '/v1/me/password', { currentPassword: PW, newPassword: NEW_PW })).status, 401, 'needs a sign-in');
});

test('change password: repeated wrong current passwords are rate limited', async () => {
  const p = await person();
  let last = 0;
  for (let i = 0; i < 7; i++) last = (await call('POST', '/v1/me/password', { currentPassword: 'wrong-wrong-wrong', newPassword: NEW_PW }, p.access)).status;
  assert.equal(last, 429);
});

test('sign out everywhere ends every refresh token', async () => {
  const p = await person();
  const second = await users.login(p.email, PW, '8.8.8.8');
  assert.equal((await call('POST', '/v1/me/sign-out-everywhere', undefined, p.access)).status, 204);
  assert.equal((await refresh(p.refreshToken)).status, 401);
  assert.equal((await refresh(second.refreshToken)).status, 401);
  assert.equal((await login(p.email, PW)).status, 200, 'signing in again works');
});

// ------------------------------------------------------------------ deleting the account
test('delete: needs the right password, no upcoming visits, and the exact wallet amount agreed to', async () => {
  const p = await person();
  const del = (body: unknown) => call('POST', '/v1/me/delete', body, p.access);

  const wrong = await del({ password: 'not-my-password' });
  assert.equal(wrong.status, 403);
  assert.equal((await wrong.json()).code, 'WRONG_PASSWORD');

  closing = { openVisits: 2, walletMinor: 0, currency: 'INR' };
  const visits = await del({ password: PW });
  assert.equal(visits.status, 409);
  assert.deepEqual(await visits.json(), { code: 'UPCOMING_VISITS', message: (await (await del({ password: PW })).json()).message, openVisits: 2 });

  closing = { openVisits: 0, walletMinor: 25000, currency: 'INR' };
  const money = await del({ password: PW });
  assert.equal(money.status, 409);
  const moneyBody = await money.json();
  assert.equal(moneyBody.code, 'WALLET_NOT_EMPTY');
  assert.equal(moneyBody.walletMinor, 25000);
  assert.equal((await del({ password: PW, giveUpWalletMinor: 100 })).status, 409, 'agreeing to a different amount does not count');

  closingFails = true;
  const down = await del({ password: PW });
  assert.equal(down.status, 503, 'if the other services cannot answer, nothing is deleted');
  closingFails = false;
  assert.equal((await login(p.email, PW)).status, 200, 'the account is untouched after every refusal');
  closing = { openVisits: 0, walletMinor: 0, currency: 'INR' };
});

test('delete: everything personal goes, the id stays, the event is published once, and the email can be used again', async () => {
  const p = await person();
  await profile.updateProfile(p.id, { phone: '9876543210', gender: 'female', birthYear: 1990 });
  await profile.createMember(p.id, { id: randomUUID(), name: 'Meera', relation: 'child', gender: 'female', birthYear: 2015 });
  await profile.createAddress(p.id, { id: randomUUID(), label: 'home', contactName: 'Asha', contactPhone: '9876543210', line1: '12 Lake Road', city: 'Pune', state: 'MH', pincode: '411001' });
  const second = await users.login(p.email, PW, '7.7.7.7');
  closing = { openVisits: 0, walletMinor: 4200, currency: 'INR' };

  const r = await call('POST', '/v1/me/delete', { password: PW, giveUpWalletMinor: 4200 }, p.access);
  assert.equal(r.status, 204);
  closing = { openVisits: 0, walletMinor: 0, currency: 'INR' };

  const db = client.db(dbName);
  const doc = await db.collection('users').findOne({ _id: p.id as never });
  assert.ok(doc);
  assert.equal(doc.status, 'deleted');
  const text = JSON.stringify(doc);
  for (const secret of [p.email, 'Asha', '9876543210', '1990', 'scrypt']) assert.ok(!text.includes(secret), `${secret} must not remain on the user record`);
  assert.equal(await db.collection('profile_members').countDocuments({ userId: p.id }), 0);
  assert.equal(await db.collection('profile_addresses').countDocuments({ userId: p.id }), 0);
  assert.equal(await db.collection('refresh_tokens').countDocuments({ userId: p.id }), 0);

  assert.equal((await login(p.email, PW)).status, 401);
  assert.equal((await refresh(p.refreshToken)).status, 401);
  assert.equal((await refresh(second.refreshToken)).status, 401);
  assert.equal((await call('GET', '/v1/me', undefined, p.access)).status, 403, 'a token that is still valid cannot use the account');
  assert.equal((await call('POST', '/v1/me/delete', { password: PW }, p.access)).status, 403, 'and cannot delete it twice');

  const published: Envelope[] = [];
  await account.relayOnce(async (e) => void published.push(e));
  await account.relayOnce(async (e) => void published.push(e));
  const mine = published.filter((e) => e.payload.userId === p.id);
  assert.equal(mine.length, 1, 'published exactly once');
  assert.equal(mine[0].type, 'UserDeleted');
  assert.deepEqual(Object.keys(mine[0].payload).sort(), ['userId', 'walletGivenUpMinor'], 'ids and amounts only');
  assert.equal(mine[0].payload.walletGivenUpMinor, 4200);

  const back = await call('POST', '/v1/auth/register', { email: p.email, password: PW, name: 'Someone New' });
  assert.equal(back.status, 201, 'the address is free again');
});

test('delete: a clean-up that was interrupted is finished by the sweep, and a late session is cleaned too', async () => {
  const p = await person();
  await call('POST', '/v1/me/delete', { password: PW }, p.access);
  const db = client.db(dbName);
  // simulate a crash and a session created by a token that was still valid
  await profile.createMember(p.id, { id: randomUUID(), name: 'Late', relation: 'other', gender: 'male', birthYear: 1980 }).catch(() => undefined);
  await db.collection('profile_members').insertOne({ _id: randomUUID() as never, userId: p.id, name: 'Late' });
  await account.sweepDeleted();
  assert.equal(await db.collection('profile_members').countDocuments({ userId: p.id }), 0);
});

test('a staff account cannot delete itself through the app', async () => {
  const email = `doctor-${randomUUID().slice(0, 6)}@example.com`;
  await users.adminCreate(email, PW, 'Dr Test', ['doctor']);
  const s = await users.login(email, PW, '6.6.6.6');
  const r = await call('POST', '/v1/me/delete', { password: PW }, s.accessToken);
  assert.equal(r.status, 403);
  assert.equal((await r.json()).code, 'STAFF_ACCOUNT');
});

// ------------------------------------------------------------------ refer & earn
test('referral: a code is made once, never changes, and counts friends who join with it', async () => {
  const a = await person();
  const r1 = await (await call('GET', '/v1/me/referral', undefined, a.access)).json();
  assert.match(r1.code, /^[A-HJKMNP-Z2-9]{8}$/);
  assert.equal(r1.friendsJoined, 0);
  assert.equal(r1.rewardsEnabled, false, 'no reward is promised until one is set');
  assert.equal((await (await call('GET', '/v1/me/referral', undefined, a.access)).json()).code, r1.code);

  const email = `friend-${randomUUID().slice(0, 6)}@example.com`;
  const joined = await call('POST', '/v1/auth/register', { email, password: PW, name: 'Friend', referralCode: ` ${r1.code.toLowerCase().slice(0, 4)}-${r1.code.slice(4)} ` });
  assert.equal(joined.status, 201, 'lower case, spaces and a dash are forgiven');
  assert.equal((await (await call('GET', '/v1/me/referral', undefined, a.access)).json()).friendsJoined, 1);

  const bad = await call('POST', '/v1/auth/register', { email: `x-${randomUUID().slice(0, 6)}@example.com`, password: PW, name: 'X', referralCode: 'ZZZZZZZZ' });
  assert.equal(bad.status, 400);
  assert.match((await bad.json()).message, /referral code/);
  assert.equal((await call('POST', '/v1/auth/register', { email: `y-${randomUUID().slice(0, 6)}@example.com`, password: PW, name: 'Y', referralCode: { $ne: 1 } })).status, 400);
  const none = await call('POST', '/v1/auth/register', { email: `z-${randomUUID().slice(0, 6)}@example.com`, password: PW, name: 'Z', referralCode: '' });
  assert.equal(none.status, 201, 'an empty code is the same as none');
});

test('referral: needs sign-in, and each person gets a different code', async () => {
  assert.equal((await call('GET', '/v1/me/referral')).status, 401);
  const [a, b] = [await person(), await person()];
  const ca = (await (await call('GET', '/v1/me/referral', undefined, a.access)).json()).code;
  const cb = (await (await call('GET', '/v1/me/referral', undefined, b.access)).json()).code;
  assert.notEqual(ca, cb);
});

test('referral: a deleted account takes its code with it, so the code stops working', async () => {
  const a = await person();
  const code = (await (await call('GET', '/v1/me/referral', undefined, a.access)).json()).code;
  assert.equal((await call('POST', '/v1/me/delete', { password: PW }, a.access)).status, 204);
  const r = await call('POST', '/v1/auth/register', { email: `late-${randomUUID().slice(0, 6)}@example.com`, password: PW, name: 'Late', referralCode: code });
  assert.equal(r.status, 400);
});