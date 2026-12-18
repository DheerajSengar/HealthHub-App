// Launch hardening: the refresh grace window, per-address abuse limits, uniform 4xx for bad requests, health checks,
// default security headers. Real HTTP against an in-memory MongoDB; no Docker needed.
import { after, before, test } from 'node:test';
import assert from 'node:assert/strict';
import { MongoMemoryServer } from 'mongodb-memory-server';
import { MongoClient } from 'mongodb';
import { WindowLimiter } from '@careconnect/platform';
import { generateSigningKey } from '../src/keys';
import { TokenService } from '../src/tokens';
import { UserService } from '../src/users';
import { ProfileService } from '../src/profile';
import { AccountService } from '../src/account';
import { RateLimiter } from '../src/rate-limiter';
import { RateLimitError, NotFoundError } from '../src/errors';
import { createApp } from '../src/http';

let mongo: MongoMemoryServer;
let client: MongoClient;
let app: Awaited<ReturnType<typeof createApp>>;
let base: string;
let tokens: TokenService;
let users: UserService;
let dbReady = true;

const PW = 'a-long-test-password';
const post = (path: string, body: unknown, headers: Record<string, string> = {}, raw?: string) =>
  fetch(base + path, { method: 'POST', headers: { 'content-type': 'application/json', ...headers }, body: raw ?? JSON.stringify(body) });
const svc = (db: string, opts: ConstructorParameters<typeof UserService>[3]) => new UserService(client.db(db), tokens, new RateLimiter(50, 60_000), opts);

before(async () => {
  process.env.TRUST_PROXY = '1'; // the test plays "behind one proxy", like the dev launcher and a real deployment
  mongo = await MongoMemoryServer.create();
  client = new MongoClient(mongo.getUri());
  await client.connect();
  tokens = new TokenService(await generateSigningKey(), 'http://identity.test');
  // The service behind the HTTP server: tight limits so the tests stay quick.
  users = svc('hardening_test', {
    reuseGraceMs: 5000,
    ipFailureLimiter: new WindowLimiter(3, 60_000),
    registerLimiter: new WindowLimiter(2, 60_000),
  });
  await users.ensureIndexes();
  const profile = new ProfileService(client.db('hardening_test'));
  const account = new AccountService(client.db('hardening_test'), users, { mailer: null, closingChecks: async () => ({ openVisits: 0, walletMinor: 0, currency: 'INR' }) });
  await profile.ensureIndexes();
  app = await createApp({ users, tokens, profile, account }, { ready: async () => { if (!dbReady) throw new Error('db down'); } });
  await app.listen(0);
  base = `http://127.0.0.1:${(app.getHttpServer().address() as { port: number }).port}`;
});

after(async () => {
  delete process.env.TRUST_PROXY;
  await app?.close();
  await client?.close();
  await mongo?.stop();
});

// ------------------------------------------------------------------ refresh grace window
test('refresh: a retry right after first use (lost reply) keeps the person signed in', async () => {
  const s = await users.register('grace1@example.com', PW, 'Grace');
  const first = await users.refreshSession(s.refreshToken); // the server rotated, but the phone never saw this reply
  const retry = await users.refreshSession(s.refreshToken); // so the phone retries with the old token
  assert.ok(retry.accessToken);
  assert.notEqual(retry.refreshToken, first.refreshToken);
  // The session is still usable with the newest token, and rotation continues normally.
  const next = await users.refreshSession(retry.refreshToken);
  assert.ok(next.refreshToken);
});

test('refresh: reuse AFTER the grace window is theft: the whole session dies', async () => {
  const strictish = svc('hardening_test', { reuseGraceMs: 50 });
  const s = await strictish.register('grace2@example.com', PW, 'Grace');
  const rotated = await strictish.refreshSession(s.refreshToken);
  await new Promise((r) => setTimeout(r, 150));
  await assert.rejects(() => strictish.refreshSession(s.refreshToken)); // late replay of the old token
  await assert.rejects(() => strictish.refreshSession(rotated.refreshToken), 'the legitimate newest token died with its family');
});

test('refresh: a token that was LOGGED OUT inside the grace window is still dead', async () => {
  const s = await users.register('grace3@example.com', PW, 'Grace');
  const rotated = await users.refreshSession(s.refreshToken);
  await users.logout(rotated.refreshToken); // revokes the family
  await assert.rejects(() => users.refreshSession(s.refreshToken), 'a used token of a revoked family must not come back to life');
});

test('refresh: concurrent identical requests both succeed inside the grace window', async () => {
  const s = await users.register('grace4@example.com', PW, 'Grace');
  const results = await Promise.allSettled([users.refreshSession(s.refreshToken), users.refreshSession(s.refreshToken), users.refreshSession(s.refreshToken)]);
  assert.equal(results.filter((r) => r.status === 'fulfilled').length, 3);
});

// ------------------------------------------------------------------ abuse limits per address
test('login: one address guessing across many accounts is stopped, other addresses are unaffected', async () => {
  await users.register('real@example.com', PW, 'Real');
  for (let i = 0; i < 3; i++) await assert.rejects(() => users.login(`nobody${i}@example.com`, 'wrong-guess-123', '198.51.100.7'), { message: 'Invalid credentials' });
  await assert.rejects(() => users.login('nobody9@example.com', 'wrong-guess-123', '198.51.100.7'), RateLimitError);
  await assert.rejects(() => users.login('real@example.com', PW, '198.51.100.7'), RateLimitError, 'even the right password waits');
  assert.ok((await users.login('real@example.com', PW, '198.51.100.99')).accessToken, 'a different address is fine');
});

test('register: one address creating many accounts is stopped (429 with Retry-After over HTTP)', async () => {
  const ip = { 'x-forwarded-for': '203.0.113.50' };
  const a = await post('/v1/auth/register', { email: 'bulk1@example.com', password: PW, name: 'B' }, ip);
  const b = await post('/v1/auth/register', { email: 'bulk2@example.com', password: PW, name: 'B' }, ip);
  const c = await post('/v1/auth/register', { email: 'bulk3@example.com', password: PW, name: 'B' }, ip);
  assert.deepEqual([a.status, b.status, c.status], [201, 201, 429]);
  assert.ok(Number(c.headers.get('retry-after')) > 0);
  const other = await post('/v1/auth/register', { email: 'bulk4@example.com', password: PW, name: 'B' }, { 'x-forwarded-for': '203.0.113.51' });
  assert.equal(other.status, 201, 'another address is not affected');
});

test('the client address comes from the proxy header only because TRUST_PROXY says one proxy is in front', async () => {
  // Same forged header, but a request that names a DIFFERENT address each time must not dodge the limit when the
  // service is NOT behind a proxy: covered in the platform library tests (trust proxy is a hop count, never "true").
  const r = await post('/v1/auth/login', { email: 'x@example.com', password: 'wrong-guess-123' }, { 'x-forwarded-for': '203.0.113.60' });
  assert.equal(r.status, 401);
});

// ------------------------------------------------------------------ admin
test('admin: changing the status of a user that does not exist is a 404, not a silent success', async () => {
  await assert.rejects(() => users.setStatus('00000000-0000-4000-8000-000000000000', 'disabled'), NotFoundError);
  const who = await users.register('status@example.com', PW, 'S');
  await users.setStatus(who.user.id, 'disabled');
  await assert.rejects(() => users.login('status@example.com', PW, '198.51.100.1'));
});

// ------------------------------------------------------------------ bad requests are 4xx, never 500
test('an oversized body is 413, malformed JSON is 400, a non-JSON body is not a 500; no internals in any of them', async () => {
  const big = await post('/v1/auth/login', {}, {}, JSON.stringify({ email: 'x@example.com', password: 'p'.repeat(300_000) }));
  assert.equal(big.status, 413);
  assert.equal((await big.json()).code, 'PAYLOAD_TOO_LARGE');

  const broken = await post('/v1/auth/login', {}, {}, '{"email": "x@example.com", "password": "secret-in-the-body"');
  assert.equal(broken.status, 400);
  const text = await broken.text();
  assert.doesNotMatch(text, /secret-in-the-body|\n\s+at |node_modules|SyntaxError/i, 'the parser message must not echo the request or leak a stack');
  assert.equal(JSON.parse(text).message, 'The request body is not valid JSON');

  const plain = await fetch(base + '/v1/auth/login', { method: 'POST', headers: { 'content-type': 'text/plain' }, body: 'hello' });
  assert.ok(plain.status >= 400 && plain.status < 500, `text/plain gave ${plain.status}`);
});

// ------------------------------------------------------------------ health and default headers
test('/healthz is always ok; /readyz follows the database', async () => {
  assert.equal((await fetch(base + '/healthz')).status, 200);
  assert.equal((await fetch(base + '/readyz')).status, 200);
  dbReady = false;
  assert.equal((await fetch(base + '/readyz')).status, 503);
  assert.equal((await fetch(base + '/healthz')).status, 200, 'the process is still alive');
  dbReady = true;
  assert.equal((await fetch(base + '/readyz')).status, 200);
});

test('every response carries safe default headers and a request id; the framework banner is gone', async () => {
  const r = await fetch(base + '/v1/me');
  assert.equal(r.status, 401);
  assert.equal(r.headers.get('x-content-type-options'), 'nosniff');
  assert.equal(r.headers.get('cache-control'), 'no-store');
  assert.equal(r.headers.get('x-powered-by'), null);
  assert.match(r.headers.get('x-request-id') ?? '', /^[0-9a-f-]{36}$/);
  const jwks = await fetch(base + '/.well-known/jwks.json');
  assert.match(jwks.headers.get('cache-control') ?? '', /public/, 'the public keys stay cacheable');
});
