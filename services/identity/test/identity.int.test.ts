// End-to-end over real HTTP against an in-memory MongoDB. No Docker needed.
import { after, before, test } from 'node:test';
import assert from 'node:assert/strict';
import { MongoMemoryServer } from 'mongodb-memory-server';
import { MongoClient } from 'mongodb';
import { createRemoteJWKSet, jwtVerify, SignJWT } from 'jose';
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
let tokens: TokenService;
let users: UserService;

const PW = 'a-long-test-password';
const post = (path: string, body: unknown, token?: string) =>
  fetch(base + path, {
    method: 'POST',
    headers: { 'content-type': 'application/json', ...(token ? { authorization: `Bearer ${token}` } : {}) },
    body: JSON.stringify(body),
  });
const get = (path: string, token?: string) => fetch(base + path, { headers: token ? { authorization: `Bearer ${token}` } : {} });

before(async () => {
  mongo = await MongoMemoryServer.create();
  client = new MongoClient(mongo.getUri());
  await client.connect();
  tokens = new TokenService(await generateSigningKey(), 'http://identity.test');
  users = new UserService(client.db('identity_test'), tokens, new RateLimiter(5, 60_000));
  await users.ensureIndexes();
  const profile = new ProfileService(client.db('identity_test'));
  const account = new AccountService(client.db('identity_test'), users, { mailer: null, closingChecks: async () => ({ openVisits: 0, walletMinor: 0, currency: 'INR' }) });
  await profile.ensureIndexes();
  app = await createApp({ users, tokens, profile, account });
  await app.listen(0);
  base = `http://127.0.0.1:${(app.getHttpServer().address() as { port: number }).port}`;
});

after(async () => {
  await app?.close();
  await client?.close();
  await mongo?.stop();
});

test('register returns a session; token verifies via the published JWKS (how Scheduling does it)', async () => {
  const res = await post('/v1/auth/register', { email: 'Asha@Example.com', password: PW, name: 'Asha' });
  assert.equal(res.status, 201);
  assert.equal(res.headers.get('cache-control'), 'no-store');
  const s = await res.json();
  assert.deepEqual(s.user.roles, ['patient']);
  assert.equal(s.user.email, 'asha@example.com');
  assert.equal(s.passwordHash, undefined);

  const jwks = createRemoteJWKSet(new URL(`${base}/.well-known/jwks.json`));
  const { payload } = await jwtVerify(s.accessToken, jwks, { issuer: 'http://identity.test', audience: 'careconnect' });
  assert.equal(payload.sub, s.user.id);
  assert.deepEqual((payload.realm_access as { roles: string[] }).roles, ['patient']);
});

test('cannot self-register as doctor or admin (role in body is ignored)', async () => {
  const res = await post('/v1/auth/register', { email: 'sneaky@example.com', password: PW, name: 'S', role: 'admin', roles: ['admin'] });
  assert.equal(res.status, 201);
  assert.deepEqual((await res.json()).user.roles, ['patient']);
});

test('duplicate email -> 409; invalid input -> 400', async () => {
  assert.equal((await post('/v1/auth/register', { email: 'asha@example.com', password: PW, name: 'A' })).status, 409);
  assert.equal((await post('/v1/auth/register', { email: 'bad', password: PW, name: 'A' })).status, 400);
  assert.equal((await post('/v1/auth/register', { email: 'x@example.com', password: 'short', name: 'A' })).status, 400);
});

test('passwords are stored hashed, never in plaintext', async () => {
  const doc = await client.db('identity_test').collection('users').findOne({ email: 'asha@example.com' });
  assert.ok(String(doc?.passwordHash).startsWith('scrypt$'));
  assert.ok(!JSON.stringify(doc).includes(PW));
});

test('login: wrong password and unknown email give the same response', async () => {
  const wrong = await post('/v1/auth/login', { email: 'asha@example.com', password: 'wrong-password-1' });
  const unknown = await post('/v1/auth/login', { email: 'nobody@example.com', password: 'wrong-password-1' });
  assert.equal(wrong.status, 401);
  assert.equal(unknown.status, 401);
  assert.deepEqual(await wrong.json(), await unknown.json());
  const ok = await post('/v1/auth/login', { email: 'ASHA@example.com', password: PW });
  assert.equal(ok.status, 200);
});

test('repeated failures are throttled with 429 and Retry-After', async () => {
  let last: Response | undefined;
  for (let i = 0; i < 7; i++) last = await post('/v1/auth/login', { email: 'victim@example.com', password: 'guess-number-' + i });
  assert.equal(last?.status, 429);
  assert.ok(Number(last?.headers.get('retry-after')) > 0);
});

test('refresh rotates; reusing an old refresh token revokes the whole session', async () => {
  const s1 = await (await post('/v1/auth/login', { email: 'asha@example.com', password: PW })).json();
  const r2 = await post('/v1/auth/refresh', { refreshToken: s1.refreshToken });
  assert.equal(r2.status, 200);
  const s2 = await r2.json();
  assert.notEqual(s2.refreshToken, s1.refreshToken);

  // Attacker (or buggy client) replays the first token:
  assert.equal((await post('/v1/auth/refresh', { refreshToken: s1.refreshToken })).status, 401);
  // ...which also kills the legitimate newest token (family revoked):
  assert.equal((await post('/v1/auth/refresh', { refreshToken: s2.refreshToken })).status, 401);
});

test('logout revokes the refresh token', async () => {
  const s = await (await post('/v1/auth/login', { email: 'asha@example.com', password: PW })).json();
  assert.equal((await post('/v1/auth/logout', { refreshToken: s.refreshToken })).status, 204);
  assert.equal((await post('/v1/auth/refresh', { refreshToken: s.refreshToken })).status, 401);
});

test('refresh tokens are stored as hashes only', async () => {
  const s = await (await post('/v1/auth/login', { email: 'asha@example.com', password: PW })).json();
  const raw = await client.db('identity_test').collection('refresh_tokens').findOne({ _id: s.refreshToken as never });
  assert.equal(raw, null);
});

test('/v1/me: requires a valid token; rejects expired, tampered, foreign-key and wrong-audience tokens', async () => {
  const s = await (await post('/v1/auth/login', { email: 'asha@example.com', password: PW })).json();
  assert.equal((await get('/v1/me')).status, 401);
  const me = await get('/v1/me', s.accessToken);
  assert.equal(me.status, 200);
  assert.equal((await me.json()).email, 'asha@example.com');

  const expired = await tokens.signAccess(s.user.id, ['patient'], -60);
  assert.equal((await get('/v1/me', expired)).status, 401);

  const tampered = s.accessToken.slice(0, -4) + 'AAAA';
  assert.equal((await get('/v1/me', tampered)).status, 401);

  const attackerKey = await generateSigningKey();
  const forged = await new SignJWT({ realm_access: { roles: ['admin'] } })
    .setProtectedHeader({ alg: 'RS256', kid: attackerKey.kid })
    .setSubject(s.user.id).setIssuer('http://identity.test').setAudience('careconnect')
    .setExpirationTime('5m').sign(attackerKey.privateKey);
  assert.equal((await get('/v1/me', forged)).status, 401);

  const wrongAud = await new SignJWT({ realm_access: { roles: ['patient'] } })
    .setProtectedHeader({ alg: 'RS256' }).setSubject(s.user.id).setIssuer('http://identity.test')
    .setAudience('someone-else').setExpirationTime('5m').sign((tokens as unknown as { key: { privateKey: never } }).key.privateKey);
  assert.equal((await get('/v1/me', wrongAud)).status, 401);

  const alg = 'eyJhbGciOiJub25lIn0.' + Buffer.from(JSON.stringify({ sub: s.user.id, realm_access: { roles: ['admin'] } })).toString('base64url') + '.';
  assert.equal((await get('/v1/me', alg)).status, 401); // alg=none attack
});

test('admin-only endpoints: patients get 403, admin can create a doctor who then gets the doctor role', async () => {
  const patient = await (await post('/v1/auth/login', { email: 'asha@example.com', password: PW })).json();
  const body = { email: 'dr.rao@example.com', password: PW, name: 'Dr Rao', roles: ['doctor'] };
  assert.equal((await post('/v1/admin/users', body, patient.accessToken)).status, 403);
  assert.equal((await post('/v1/admin/users', body)).status, 401);

  await users.adminCreate('admin@example.com', PW, 'Admin', ['admin']);
  const admin = await (await post('/v1/auth/login', { email: 'admin@example.com', password: PW })).json();
  const created = await post('/v1/admin/users', body, admin.accessToken);
  assert.equal(created.status, 201);
  assert.deepEqual((await created.json()).roles, ['doctor']);

  const doc = await (await post('/v1/auth/login', { email: 'dr.rao@example.com', password: PW })).json();
  const { payload } = await jwtVerify(doc.accessToken, createRemoteJWKSet(new URL(`${base}/.well-known/jwks.json`)));
  assert.deepEqual((payload.realm_access as { roles: string[] }).roles, ['doctor']);

  assert.equal((await post('/v1/admin/users', { ...body, email: 'x@example.com', roles: ['superuser'] }, admin.accessToken)).status, 400);
});

test('disabling an account blocks login and kills its sessions', async () => {
  const admin = await (await post('/v1/auth/login', { email: 'admin@example.com', password: PW })).json();
  const victim = await (await post('/v1/auth/register', { email: 'leaver@example.com', password: PW, name: 'L' })).json();
  const res = await fetch(`${base}/v1/admin/users/${victim.user.id}/status`, {
    method: 'PUT',
    headers: { 'content-type': 'application/json', authorization: `Bearer ${admin.accessToken}` },
    body: JSON.stringify({ status: 'disabled' }),
  });
  assert.equal(res.status, 204);
  assert.equal((await post('/v1/auth/login', { email: 'leaver@example.com', password: PW })).status, 401);
  assert.equal((await post('/v1/auth/refresh', { refreshToken: victim.refreshToken })).status, 401);
  assert.equal((await get('/v1/me', victim.accessToken)).status, 403);
});

test('responses never leak stack traces or internals', async () => {
  const res = await post('/v1/auth/login', 'not json at all');
  assert.ok(res.status >= 400 && res.status < 500);
  assert.ok(!(await res.text()).includes('node_modules'));
});
