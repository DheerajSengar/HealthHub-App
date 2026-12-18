import assert from 'node:assert/strict';
import { EventEmitter } from 'node:events';
import test from 'node:test';
import { createLocalJWKSet, exportJWK, generateKeyPair, SignJWT } from 'jose';
import {
  AuthFailure,
  authConfigFromEnv,
  bodyErrorOf, clientErrorOf,
  corsOrigin,
  createLogger,
  createTokenVerifier,
  hardenExpress,
  installShutdown,
  ipFloodGuard,
  mountHealth,
  safeMessage,
  WindowLimiter,
} from '../src';

const ISSUER = 'https://identity.example';

async function fixture() {
  const { publicKey, privateKey } = await generateKeyPair('RS256');
  const other = await generateKeyPair('RS256');
  const jwk = { ...(await exportJWK(publicKey)), kid: 'k1', alg: 'RS256', use: 'sig' };
  const verifier = createTokenVerifier({ jwksUrl: 'http://unused', issuer: ISSUER, keys: createLocalJWKSet({ keys: [jwk] }) });
  const sign = (over: { aud?: string | null; iss?: string; exp?: number | string; sub?: string | null; roles?: unknown; key?: typeof privateKey } = {}) => {
    let t = new SignJWT({ realm_access: { roles: over.roles ?? ['patient'] } }).setProtectedHeader({ alg: 'RS256', kid: 'k1' }).setIssuedAt().setIssuer(over.iss ?? ISSUER);
    if (over.aud !== null) t = t.setAudience(over.aud ?? 'careconnect');
    if (over.sub !== null) t = t.setSubject(over.sub ?? 'user-1');
    t = t.setExpirationTime(over.exp ?? '5m');
    return t.sign(over.key ?? privateKey);
  };
  return { verifier, sign, other };
}

// ------------------------------------------------------------------ tokens
test('token verifier: a good token gives the user and only the roles we know', async () => {
  const { verifier, sign } = await fixture();
  const u = await verifier.verify(await sign({ roles: ['doctor', 'superuser', 7] }));
  assert.deepEqual(u, { id: 'user-1', roles: ['doctor'] });
  assert.equal((await verifier.fromHeader(`Bearer ${await sign()}`)).id, 'user-1');
});

test('token verifier: audience, issuer, expiry, subject, key and algorithm are ALL enforced', async () => {
  const { verifier, sign, other } = await fixture();
  const bad: [string, Promise<string>][] = [
    ['another audience', sign({ aud: 'some-other-app' })],
    ['no audience', sign({ aud: null })],
    ['another issuer', sign({ iss: 'https://evil.example' })],
    ['expired', sign({ exp: Math.floor(Date.now() / 1000) - 60 })],
    ['no subject', sign({ sub: null })],
    ['an empty subject', sign({ sub: '' })],
    ['a key we do not trust', sign({ key: other.privateKey })],
  ];
  for (const [label, token] of bad) await assert.rejects(verifier.verify(await token), AuthFailure, label);
  const unsigned = `${Buffer.from('{"alg":"none"}').toString('base64url')}.${Buffer.from(JSON.stringify({ sub: 'x', iss: ISSUER, aud: 'careconnect' })).toString('base64url')}.`;
  await assert.rejects(verifier.verify(unsigned), AuthFailure, 'alg none');
  await assert.rejects(verifier.verify('not.a.jwt'), AuthFailure);
});

test('token verifier: the header must be a Bearer header', async () => {
  const { verifier, sign } = await fixture();
  const t = await sign();
  for (const h of [undefined, '', 'Bearer', `Basic ${t}`, `bearer ${t}`]) await assert.rejects(verifier.fromHeader(h as string), AuthFailure, String(h));
});

test('a verifier cannot be built without an issuer', () => {
  assert.throws(() => createTokenVerifier({ jwksUrl: 'http://x', issuer: '' }));
});

test('auth settings: production insists on explicit values, development has local defaults', () => {
  assert.throws(() => authConfigFromEnv({ NODE_ENV: 'production' }), /required in production/);
  assert.throws(() => authConfigFromEnv({ NODE_ENV: 'production', JWT_ISSUER: 'https://i' }), /required in production/);
  assert.deepEqual(authConfigFromEnv({ NODE_ENV: 'production', JWT_ISSUER: 'https://i', JWKS_URL: 'https://i/jwks' }), { issuer: 'https://i', jwksUrl: 'https://i/jwks' });
  assert.equal(authConfigFromEnv({}).issuer, 'http://localhost:3002');
});

// ------------------------------------------------------------------ limits
test('window limiter: allows up to max, then refuses with a retry time, then recovers', () => {
  let now = 1_000_000;
  const l = new WindowLimiter(3, 60_000, () => now);
  assert.equal(l.hit('a').allowed && l.hit('a').allowed && l.hit('a').allowed, true);
  const refused = l.hit('a');
  assert.equal(refused.allowed, false);
  assert.ok(refused.retryAfterSec > 0 && refused.retryAfterSec <= 60);
  assert.equal(l.hit('b').allowed, true, 'other keys are unaffected');
  assert.equal(l.blocked('a').blocked, true);
  now += 60_001;
  assert.equal(l.hit('a').allowed, true, 'a new window starts');
  l.reset('a');
  assert.equal(l.blocked('a').blocked, false);
});

test('flood guard: 429 with Retry-After after the limit, health checks are never limited', () => {
  const guard = ipFloodGuard(2, 60_000);
  const res = () => {
    const r: any = { code: 0, headers: {} as Record<string, string>, body: null as unknown };
    r.status = (c: number) => ((r.code = c), r);
    r.set = (k: string, v: string) => (r.headers[k] = v);
    r.json = (b: unknown) => (r.body = b);
    return r;
  };
  let passed = 0;
  const next = () => passed++;
  for (let i = 0; i < 2; i++) guard({ ip: '1.2.3.4', path: '/v1/x' }, res(), next);
  const blocked = res();
  guard({ ip: '1.2.3.4', path: '/v1/x' }, blocked, next);
  assert.equal(passed, 2);
  assert.equal(blocked.code, 429);
  assert.ok(Number(blocked.headers['Retry-After']) > 0);
  guard({ ip: '1.2.3.4', path: '/healthz' }, res(), next);
  assert.equal(passed, 3);
});

// ------------------------------------------------------------------ http hardening
function fakeApp() {
  const settings: Record<string, unknown> = {};
  const middleware: ((req: any, res: any, next: () => void) => void)[] = [];
  const routes: Record<string, (req: any, res: any) => void> = {};
  return {
    settings,
    middleware,
    routes,
    disable: (s: string) => (settings[s] = false),
    set: (k: string, v: unknown) => (settings[k] = v),
    use: (h: (req: any, res: any, next: () => void) => void) => middleware.push(h),
    get: (p: string, h: (req: any, res: any) => void) => (routes[p] = h),
  };
}
function fakeRes() {
  const e = new EventEmitter() as any;
  e.headers = {} as Record<string, string>;
  e.statusCode = 200;
  e.setHeader = (k: string, v: string) => (e.headers[k] = v);
  return e;
}
function capture() {
  const lines: string[] = [];
  return { lines, log: createLogger('svc', { NODE_ENV: 'production' }, (l) => lines.push(l)) };
}

test('hardening: banner off, proxy hops from TRUST_PROXY (never "true"), safe headers, request id', () => {
  const { log } = capture();
  const app = fakeApp();
  hardenExpress(app, { service: 'svc', log, env: { TRUST_PROXY: '1' } });
  assert.equal(app.settings['x-powered-by'], false);
  assert.equal(app.settings['trust proxy'], 1);
  const bogus = fakeApp();
  hardenExpress(bogus, { service: 'svc', log, env: { TRUST_PROXY: 'true' } });
  assert.equal(bogus.settings['trust proxy'], 0, 'a non-number never turns on blind trust');

  const res = fakeRes();
  const req: any = { headers: {}, path: '/v1/me', method: 'GET' };
  app.middleware[0](req, res, () => {});
  assert.equal(res.headers['X-Content-Type-Options'], 'nosniff');
  assert.equal(res.headers['Cache-Control'], 'no-store');
  assert.equal(res.headers['X-Frame-Options'], 'DENY');
  assert.match(res.headers['X-Request-Id'], /^[0-9a-f-]{36}$/);
  assert.equal(res.headers['Strict-Transport-Security'], undefined, 'HSTS only in production');

  const withId = fakeRes();
  app.middleware[0]({ headers: { 'x-request-id': 'abc12345-trace' }, path: '/x', method: 'GET' }, withId, () => {});
  assert.equal(withId.headers['X-Request-Id'], 'abc12345-trace', 'a sane incoming id is kept');
  const evil = fakeRes();
  app.middleware[0]({ headers: { 'x-request-id': 'a\r\nSet-Cookie: x' }, path: '/x', method: 'GET' }, evil, () => {});
  assert.doesNotMatch(evil.headers['X-Request-Id'], /Set-Cookie/, 'an unsafe incoming id is replaced');
  const prod = fakeApp();
  hardenExpress(prod, { service: 'svc', log, env: { NODE_ENV: 'production' } });
  const pres = fakeRes();
  prod.middleware[0]({ headers: {}, path: '/healthz', method: 'GET' }, pres, () => {});
  assert.match(pres.headers['Strict-Transport-Security'], /max-age/);
});

test('access log: one line per request, route not URL, no query, ip only for security events', () => {
  const { lines, log } = capture();
  const app = fakeApp();
  hardenExpress(app, { service: 'svc', log, env: {} });
  const run = (status: number, extra: Record<string, unknown> = {}) => {
    const res = fakeRes();
    res.statusCode = status;
    const req: any = { headers: {}, path: '/v1/appointments/abc', originalUrl: '/v1/appointments/abc?token=SECRET', method: 'POST', ip: '9.9.9.9', baseUrl: '/v1', route: { path: '/appointments/:id' }, ...extra };
    app.middleware[0](req, res, () => {});
    res.emit('finish');
  };
  run(201);
  run(401);
  run(500);
  const [ok, unauthorized, boom] = lines.map((l) => JSON.parse(l));
  assert.equal(ok.route, '/v1/appointments/:id');
  assert.equal(ok.ip, undefined);
  assert.equal(unauthorized.ip, '9.9.9.9');
  assert.equal(boom.level, 'error');
  assert.ok(!lines.join('\n').includes('SECRET'), 'the query string never reaches the log');
  run(404, { route: undefined });
  assert.equal(JSON.parse(lines[3]).route, '(unmatched)');
});

test('client errors from the HTTP layer are 4xx with fixed messages; anything else is not claimed', () => {
  assert.deepEqual(clientErrorOf(Object.assign(new Error('request entity too large'), { status: 413, expose: true })), { status: 413, code: 'PAYLOAD_TOO_LARGE', message: 'The request is too large' });
  const syntax = clientErrorOf(Object.assign(new SyntaxError('Unexpected token } in JSON at position 5 near "password":"hunter2"'), { status: 400, statusCode: 400, expose: true }));
  assert.equal(syntax?.status, 400);
  assert.doesNotMatch(syntax!.message, /hunter2/, 'a parser message that quotes the request is never echoed');
  assert.equal(clientErrorOf(Object.assign(new Error('x'), { status: 415 }))?.code, 'UNSUPPORTED_MEDIA_TYPE');
  assert.equal(clientErrorOf(new Error('boom')), null);
  assert.equal(clientErrorOf(Object.assign(new Error('x'), { status: 500 })), null);
  assert.equal(clientErrorOf(Object.assign(new Error('x'), { status: 400, expose: false })), null);
  assert.equal(clientErrorOf(null), null);
});

test('a parser message that quotes the request never reaches the client; our own 400 messages do', () => {
  assert.equal(safeMessage(400, `Unexpected token '}', "{"password":"hunter2"" is not valid JSON`), 'The request body is not valid JSON');
  assert.equal(safeMessage(400, 'Unexpected end of JSON input'), 'The request body is not valid JSON');
  assert.equal(safeMessage(400, 'Idempotency-Key header required (8-100 chars)'), 'Idempotency-Key header required (8-100 chars)');
  assert.equal(safeMessage(409, 'JSON appears here but this is not a 400'), 'JSON appears here but this is not a 400');
});

test('CORS: production allows only the listed origins; development also any localhost port', () => {
  const ask = (env: NodeJS.ProcessEnv, origin?: string) => {
    let out: boolean | undefined;
    corsOrigin(env)(origin, (_e, ok) => (out = ok));
    return out;
  };
  assert.equal(ask({ NODE_ENV: 'production', CORS_ORIGINS: 'https://app.example' }, 'https://app.example'), true);
  assert.equal(ask({ NODE_ENV: 'production', CORS_ORIGINS: 'https://app.example' }, 'https://evil.example'), false);
  assert.equal(ask({ NODE_ENV: 'production' }, 'http://localhost:5000'), false);
  assert.equal(ask({ NODE_ENV: 'production' }, undefined), true, 'a phone app sends no Origin');
  assert.equal(ask({}, 'http://localhost:5000'), true);
  assert.equal(ask({}, 'http://evil.example'), false);
});

// ------------------------------------------------------------------ health
test('/readyz is 200 when the database answers, 503 when it fails or is too slow; /healthz never asks it', async () => {
  const run = async (ready: () => Promise<unknown>, path: string, timeout = 50) => {
    const app = fakeApp();
    mountHealth(app, ready, timeout);
    const out: any = { code: 200, body: null };
    const res: any = { status: (c: number) => ((out.code = c), res), json: (b: unknown) => (out.body = b) };
    await app.routes[path]({}, res);
    return out;
  };
  assert.deepEqual(await run(async () => 1, '/readyz'), { code: 200, body: { ok: true } });
  assert.deepEqual(await run(async () => { throw new Error('db down'); }, '/readyz'), { code: 503, body: { ok: false } });
  assert.deepEqual(await run(() => new Promise(() => {}), '/readyz'), { code: 503, body: { ok: false } });
  assert.deepEqual(await run(async () => { throw new Error('db down'); }, '/healthz'), { code: 200, body: { ok: true } });
});

// ------------------------------------------------------------------ logging and shutdown
test('logs: JSON in production, secrets redacted, never a thrown-in body', () => {
  const { lines, log } = capture();
  log.info('login', { userId: 'u1', password: 'hunter2', refreshToken: 'abc', authorization: 'Bearer x', idempotencyKey: 'k' });
  const o = JSON.parse(lines[0]);
  assert.equal(o.service, 'svc');
  assert.equal(o.userId, 'u1');
  for (const k of ['password', 'refreshToken', 'authorization', 'idempotencyKey']) assert.equal(o[k], '[redacted]', k);
  assert.ok(!lines[0].includes('hunter2'));
  const dev: string[] = [];
  createLogger('svc', {}, (l) => dev.push(l)).warn('slow', { ms: 5 });
  assert.equal(dev[0], '[svc] warn slow ms=5');
});

test('shutdown: closes in order, keeps going when one closer fails, exits once, and a crash is reported', async () => {
  const proc = new EventEmitter() as any;
  const { lines, log } = capture();
  const order: string[] = [];
  const exits: number[] = [];
  const s = installShutdown(
    [
      { name: 'http', close: () => void order.push('http') },
      { name: 'bus', close: () => { order.push('bus'); throw new Error('bus broke'); } },
      { name: 'db', close: async () => void order.push('db') },
    ],
    log,
    { exit: (c) => exits.push(c), process: proc },
  );
  proc.emit('SIGTERM');
  proc.emit('SIGINT'); // a second signal must not run everything twice
  await new Promise((r) => setTimeout(r, 30));
  assert.deepEqual(order, ['http', 'bus', 'db']);
  assert.deepEqual(exits, [0]);
  assert.ok(lines.some((l) => JSON.parse(l).msg === 'close failed'));
  await s.shutdown();
  assert.deepEqual(order, ['http', 'bus', 'db'], 'already closing: nothing runs again');

  const proc2 = new EventEmitter() as any;
  const exits2: number[] = [];
  const c2 = capture();
  installShutdown([], c2.log, { exit: (c) => exits2.push(c), process: proc2 });
  proc2.emit('unhandledRejection', new Error('nobody caught me'));
  await new Promise((r) => setTimeout(r, 20));
  assert.deepEqual(exits2, [1]);
  assert.ok(c2.lines.some((l) => JSON.parse(l).msg === 'unhandled rejection'));
});

test('an unreadable body gets the same answer bare or wrapped in a framework exception, and never echoes the request', () => {
  const parse = Object.assign(new SyntaxError('Unexpected token in JSON: {"password":"secret"'), { status: 400, type: 'entity.parse.failed' });
  const large = Object.assign(new Error('request entity too large'), { status: 413, type: 'entity.too.large' });
  for (const e of [parse, Object.assign(new Error(parse.message), { status: 400, cause: parse })]) {
    assert.deepEqual(bodyErrorOf(e), { status: 400, code: 'HTTP_400', message: 'The request body is not valid JSON' });
  }
  for (const e of [large, Object.assign(new Error('x'), { status: 413, cause: large })]) assert.equal(bodyErrorOf(e)?.code, 'PAYLOAD_TOO_LARGE');
  assert.equal(bodyErrorOf(Object.assign(new Error('a deliberate message'), { status: 400 })), null);
  assert.equal(bodyErrorOf(undefined), null);
});
