// Black-box API check against the RUNNING dev stack (start it first: `npm start`; run with `npm run api:check`).
// Calls every public endpoint of Identity, Scheduling, Billing, Assistant, Diagnostics, Content and Prescriptions over HTTP, exactly as the app does, and asserts
// the behaviour a real launch needs: happy paths, bad input (never a 500), who may do what, abuse limits, and the
// booking -> payment -> visit lifecycle across the services and the event bus.
//
// It only creates throwaway users (`apicheck-*@careconnect.test`) and doctors, and cleans up the holds it makes.
// Dev only: it logs in as the seeded admin with the public dev password, so it refuses non-local hosts.
import { createPrivateKey, createSign, randomUUID } from 'node:crypto';
import { existsSync, readFileSync, readdirSync } from 'node:fs';
import { join } from 'node:path';
import { ADMIN_EMAIL, DEV_PASSWORD } from './seed';

const IDENTITY = process.env.IDENTITY_URL ?? 'http://127.0.0.1:3002';
const SCHEDULING = process.env.SCHEDULING_URL ?? 'http://127.0.0.1:3001';
const BILLING = process.env.BILLING_URL ?? 'http://127.0.0.1:3003';
const ASSISTANT = process.env.ASSISTANT_URL ?? 'http://127.0.0.1:3004';
const DIAGNOSTICS = process.env.DIAGNOSTICS_URL ?? 'http://127.0.0.1:3005';
const CONTENT = process.env.CONTENT_URL ?? 'http://127.0.0.1:3006';
const PRESCRIPTIONS = process.env.PRESCRIPTIONS_URL ?? 'http://127.0.0.1:3007';
for (const u of [IDENTITY, SCHEDULING, BILLING, ASSISTANT, DIAGNOSTICS, CONTENT, PRESCRIPTIONS]) {
  if (!['127.0.0.1', 'localhost', '::1'].includes(new URL(u).hostname)) throw new Error(`Refusing to run against a non-local host: ${u}`);
}

// ------------------------------------------------------------------ tiny test harness
let failures = 0;
let passes = 0;
const failed: string[] = [];
let currentSection = '';
const section = (name: string) => {
  currentSection = name;
  console.log(`\n== ${name}`);
};
const check = (name: string, ok: boolean, detail = '') => {
  if (ok) passes++;
  else {
    failures++;
    failed.push(`[${currentSection}] ${name}${detail ? ' ' + detail : ''}`);
  }
  console.log(`${ok ? 'PASS' : 'FAIL'}  ${name}${detail && !ok ? '   <- ' + detail : ''}`);
};

interface Res {
  status: number;
  json: any;
  text: string;
  headers: Headers;
}
// Every run plays a different, made-up client address (the dev launcher trusts one proxy hop), so the abuse limits this
// suite provokes on purpose never pile up against 127.0.0.1, which is also where the phone's own requests come from.
const OWN_IP = `10.${1 + Math.floor(Math.random() * 250)}.${1 + Math.floor(Math.random() * 250)}.${1 + Math.floor(Math.random() * 250)}`;
async function api(method: string, url: string, opts: { token?: string; body?: unknown; headers?: Record<string, string>; raw?: string } = {}): Promise<Res> {
  const res = await fetch(url, {
    method,
    headers: {
      'x-forwarded-for': OWN_IP,
      ...(opts.raw === undefined && opts.body === undefined ? {} : { 'content-type': 'application/json' }),
      ...(opts.token ? { authorization: `Bearer ${opts.token}` } : {}),
      ...opts.headers,
    },
    body: opts.raw !== undefined ? opts.raw : opts.body === undefined ? undefined : JSON.stringify(opts.body),
  });
  const text = await res.text();
  let json: any = null;
  try {
    json = text ? JSON.parse(text) : null;
  } catch {
    /* not json */
  }
  return { status: res.status, json, text, headers: res.headers };
}
const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));
async function until<T>(fn: () => Promise<T | undefined>, ms = 15_000): Promise<T | undefined> {
  const start = Date.now();
  while (Date.now() - start < ms) {
    const v = await fn();
    if (v !== undefined) return v;
    await sleep(200);
  }
  return undefined;
}
async function guarded(name: string, fn: () => Promise<void>) {
  try {
    await fn();
  } catch (e) {
    failures++;
    failed.push(`[${name}] crashed: ${(e as Error).message}`);
    console.log(`FAIL  section "${name}" crashed: ${(e as Error).stack ?? e}`);
  }
}
const noLeak = (r: Res) => !/\n\s+at |node_modules|stack|MongoServerError|E11000/i.test(r.text);

// ------------------------------------------------------------------ fixtures
const RUN = randomUUID().slice(0, 8);
const STRONG = `Str0ng!Check-${RUN}`;
const newEmail = (label: string) => `apicheck-${label}-${RUN}@careconnect.test`;

interface Acct {
  id: string;
  email: string;
  token: string;
  refresh: string;
}
async function register(label: string): Promise<Acct> {
  const email = newEmail(label);
  const r = await api('POST', `${IDENTITY}/v1/auth/register`, { body: { email, password: STRONG, name: `Check ${label}` } });
  if (r.status !== 201) throw new Error(`register ${label} failed: ${r.status} ${r.text}`);
  return { id: r.json.user.id, email, token: r.json.accessToken, refresh: r.json.refreshToken };
}
async function loginAs(email: string, password: string): Promise<Acct> {
  const r = await api('POST', `${IDENTITY}/v1/auth/login`, { body: { email, password } });
  if (r.status !== 200) throw new Error(`login ${email} failed: ${r.status} ${r.text}`);
  return { id: r.json.user.id, email, token: r.json.accessToken, refresh: r.json.refreshToken };
}
const rules5min = () =>
  [0, 1, 2, 3, 4, 5, 6].map((weekday) => ({ weekday, startMinute: 0, endMinute: 1440, slotMinutes: 5 }));

async function makeDoctor(admin: Acct, label: string, feeMinor: number): Promise<Acct & { specialty: string }> {
  const email = newEmail(`dr-${label}`);
  const c = await api('POST', `${IDENTITY}/v1/admin/users`, { token: admin.token, body: { email, password: STRONG, name: `Dr. Check ${label}`, roles: ['doctor'] } });
  if (c.status !== 201) throw new Error(`admin create doctor failed: ${c.status} ${c.text}`);
  const doc = await loginAs(email, STRONG);
  const specialty = `ApiCheck-${RUN}`;
  const a = await api('PUT', `${SCHEDULING}/v1/doctors/me/availability`, {
    token: doc.token,
    body: { displayName: `Dr. Check ${label}`, specialty, feeMinor, tzOffsetMin: 0, rules: rules5min() },
  });
  if (a.status !== 200) throw new Error(`set availability failed: ${a.status} ${a.text}`);
  return { ...doc, specialty };
}
const today = () => new Date().toISOString().slice(0, 10);
async function slotsOf(token: string, doctorId: string, from = today(), days = 3): Promise<string[]> {
  const r = await api('GET', `${SCHEDULING}/v1/doctors/${doctorId}/slots?from=${from}&days=${days}`, { token });
  if (r.status !== 200) throw new Error(`slots failed: ${r.status} ${r.text}`);
  return r.json.slots.map((s: any) => s.startAt as string);
}
const book = (token: string, doctorId: string, startAt: string, key: string = randomUUID(), extra: Record<string, unknown> = {}) =>
  api('POST', `${SCHEDULING}/v1/appointments`, { token, body: { doctorId, startAt, ...extra }, headers: { 'idempotency-key': key } });
const mineOf = async (token: string) => (await api('GET', `${SCHEDULING}/v1/appointments/mine`, { token })).json?.appointments ?? [];
const apptStatus = async (token: string, id: string) => (await mineOf(token)).find((a: any) => a.id === id)?.status as string | undefined;
const waitStatus = (token: string, id: string, want: string, ms = 15_000) => until(async () => ((await apptStatus(token, id)) === want ? want : undefined), ms);
const paymentOf = async (token: string, apptId: string) => {
  const r = await api('GET', `${BILLING}/v1/payments/by-appointment/${apptId}`, { token });
  return r.status === 200 ? r.json : undefined;
};
const waitPayment = (token: string, apptId: string, status?: string, ms = 15_000) =>
  until(async () => {
    const p = await paymentOf(token, apptId);
    return p && (!status || p.status === status) ? p : undefined;
  }, ms);
const payOnline = (token: string, apptId: string, body: Record<string, unknown> = {}) => api('POST', `${BILLING}/v1/payments/by-appointment/${apptId}/pay`, { token, body });

/** Minimal RS256 signer, used only to forge "valid signature, wrong claims" tokens with the DEV key. */
function forgeToken(claims: Record<string, unknown>, kid: string): string | null {
  const pem = join(__dirname, '..', 'services', 'identity', '.dev-keys', 'private.pem');
  if (!existsSync(pem)) return null;
  const b64 = (o: unknown) => Buffer.from(JSON.stringify(o)).toString('base64url');
  const head = b64({ alg: 'RS256', kid, typ: 'JWT' });
  const body = b64(claims);
  const sig = createSign('RSA-SHA256').update(`${head}.${body}`).sign(createPrivateKey(readFileSync(pem))).toString('base64url');
  return `${head}.${body}.${sig}`;
}
const decodePayload = (jwt: string) => JSON.parse(Buffer.from(jwt.split('.')[1], 'base64url').toString());

// ------------------------------------------------------------------ sections
let admin!: Acct;
let patientA!: Acct;
let patientB!: Acct;
let doctor1!: Acct & { specialty: string };
let doctor2!: Acct & { specialty: string };
/** The visit the lifecycle section ran start to finish (patientA with doctor1); the prescriptions section writes for it. */
let finishedVisitId = '';

async function health() {
  section('Health, headers and malformed requests');
  for (const [name, url] of [['identity', IDENTITY], ['scheduling', SCHEDULING], ['billing', BILLING], ['assistant', ASSISTANT], ['diagnostics', DIAGNOSTICS], ['content', CONTENT], ['prescriptions', PRESCRIPTIONS]] as const) {
    const r = await api('GET', `${url}/healthz`);
    check(`${name} /healthz is 200`, r.status === 200 && r.json?.ok === true);
    check(`${name} does not advertise its framework (no x-powered-by)`, !r.headers.get('x-powered-by'));
  }
  for (const [name, url] of [['identity', IDENTITY], ['scheduling', SCHEDULING], ['billing', BILLING], ['assistant', ASSISTANT], ['diagnostics', DIAGNOSTICS], ['content', CONTENT], ['prescriptions', PRESCRIPTIONS]] as const) {
    const r = await api('GET', `${url}/readyz`);
    check(`${name} /readyz checks its database and answers 200`, r.status === 200 && r.json?.ok === true, `(${r.status})`);
  }
  const mj = await api('POST', `${IDENTITY}/v1/auth/login`, { raw: '{"email": "a@b.co", ' });
  check('malformed JSON is a 400, not a 500', mj.status === 400, `(${mj.status})`);
  check('malformed JSON does not leak a stack trace or internals', noLeak(mj), mj.text.slice(0, 120));
  const big = await api('POST', `${IDENTITY}/v1/auth/login`, { raw: JSON.stringify({ email: 'a@b.co', password: 'x'.repeat(300_000) }) });
  check('an oversized body is refused with 413', big.status === 413, `(${big.status})`);
  const txt = await api('POST', `${IDENTITY}/v1/auth/login`, { raw: 'email=a@b.co', headers: { 'content-type': 'text/plain' } });
  check('a non-JSON content type is a 4xx, never a 500', txt.status >= 400 && txt.status < 500, `(${txt.status})`);
  const nf = await api('GET', `${SCHEDULING}/v1/nothing-here`, { token: patientA.token });
  check('unknown route is 404 and clean', nf.status === 404 && noLeak(nf), `(${nf.status})`);
  const sec = await api('GET', `${IDENTITY}/v1/me`, { token: patientA.token });
  check('API responses carry nosniff', sec.headers.get('x-content-type-options') === 'nosniff', `(${sec.headers.get('x-content-type-options')})`);
  check('personal data responses are not cacheable', (sec.headers.get('cache-control') ?? '').includes('no-store'));
}

async function identityAuth() {
  section('Identity: sign-up, sign-in, sessions');
  const email = newEmail('auth');
  const ok = await api('POST', `${IDENTITY}/v1/auth/register`, { body: { email, password: STRONG, name: '  Asha  ', roles: ['admin'], role: 'admin' } });
  check('register returns 201 with a session', ok.status === 201 && !!ok.json?.accessToken && !!ok.json?.refreshToken);
  check('self-registration is always a patient, whatever the body says', JSON.stringify(ok.json?.user?.roles) === '["patient"]');
  check('the name is trimmed', ok.json?.user?.name === 'Asha');
  check('no password hash is ever returned', !/hash|scrypt|password/i.test(ok.text));
  const dup = await api('POST', `${IDENTITY}/v1/auth/register`, { body: { email: email.toUpperCase(), password: STRONG, name: 'X' } });
  check('the same email in other letter case is a 409', dup.status === 409, `(${dup.status})`);
  const bads: [string, unknown][] = [
    ['missing email', { password: STRONG, name: 'N' }],
    ['email without @', { email: 'nope', password: STRONG, name: 'N' }],
    ['email as a number', { email: 12345, password: STRONG, name: 'N' }],
    ['9 character password', { email: newEmail('x1'), password: '123456789', name: 'N' }],
    ['129 character password', { email: newEmail('x2'), password: 'a'.repeat(129), name: 'N' }],
    ['missing name', { email: newEmail('x3'), password: STRONG }],
    ['101 character name', { email: newEmail('x4'), password: STRONG, name: 'n'.repeat(101) }],
    ['an array instead of an object', [1, 2, 3]],
    ['null body', null],
  ];
  for (const [label, body] of bads) {
    const r = await api('POST', `${IDENTITY}/v1/auth/register`, { raw: JSON.stringify(body) });
    check(`register rejects ${label} with 400`, r.status === 400 && noLeak(r), `(${r.status})`);
  }

  const l1 = await api('POST', `${IDENTITY}/v1/auth/login`, { body: { email: `  ${email.toUpperCase()}  `, password: STRONG } });
  check('login ignores letter case and surrounding spaces in the email', l1.status === 200, `(${l1.status})`);
  const wrong = await api('POST', `${IDENTITY}/v1/auth/login`, { body: { email, password: 'wrong-password-123' } });
  const unknown = await api('POST', `${IDENTITY}/v1/auth/login`, { body: { email: newEmail('ghost'), password: 'wrong-password-123' } });
  check('wrong password and unknown email look identical', wrong.status === 401 && unknown.status === 401 && wrong.text === unknown.text);
  for (const body of [{}, { email, password: 12345 }, { email: ['a'], password: STRONG }, { email, password: 'x'.repeat(5000) }]) {
    const r = await api('POST', `${IDENTITY}/v1/auth/login`, { body });
    check(`login with odd input ${JSON.stringify(body).slice(0, 40)} is 401, never 500`, r.status === 401, `(${r.status})`);
  }

  // sessions
  const first = l1.json;
  const r1 = await api('POST', `${IDENTITY}/v1/auth/refresh`, { body: { refreshToken: first.refreshToken } });
  check('refresh returns a new pair', r1.status === 200 && r1.json.refreshToken !== first.refreshToken && r1.json.accessToken !== first.accessToken);
  const again = await api('POST', `${IDENTITY}/v1/auth/refresh`, { body: { refreshToken: first.refreshToken } });
  check('the same refresh token a second later still works (a lost reply must not log the person out)', again.status === 200, `(${again.status})`);
  for (const t of [undefined, 'short', 'x'.repeat(300), 12345]) {
    const r = await api('POST', `${IDENTITY}/v1/auth/refresh`, { body: { refreshToken: t } });
    check(`refresh with ${JSON.stringify(t)?.slice(0, 20)} is 401`, r.status === 401, `(${r.status})`);
  }
  const lo = await api('POST', `${IDENTITY}/v1/auth/logout`, { body: { refreshToken: r1.json.refreshToken } });
  check('logout is 204', lo.status === 204);
  const after = await api('POST', `${IDENTITY}/v1/auth/refresh`, { body: { refreshToken: r1.json.refreshToken } });
  check('a refresh token is dead after logout', after.status === 401, `(${after.status})`);
  const lo2 = await api('POST', `${IDENTITY}/v1/auth/logout`, { body: { refreshToken: 'not-a-real-token-at-all-0123456789' } });
  check('logout with garbage is a quiet 204', lo2.status === 204, `(${lo2.status})`);

  // access tokens
  const me = await api('GET', `${IDENTITY}/v1/me`, { token: first.accessToken });
  check('/v1/me returns the account', me.status === 200 && me.json.email === email.toLowerCase());
  const tampered = first.accessToken.slice(0, -4) + (first.accessToken.endsWith('AAAA') ? 'BBBB' : 'AAAA');
  for (const [label, headers] of [
    ['no header', {}],
    ['an empty bearer', { authorization: 'Bearer ' }],
    ['the Basic scheme', { authorization: 'Basic abc' }],
    ['junk', { authorization: 'Bearer not.a.jwt' }],
    ['a tampered signature', { authorization: `Bearer ${tampered}` }],
  ] as [string, Record<string, string>][]) {
    const r = await api('GET', `${IDENTITY}/v1/me`, { headers });
    check(`/v1/me with ${label} is 401`, r.status === 401, `(${r.status})`);
  }
}

async function identityAdmin() {
  section('Identity: admin and account status');
  const p = await api('POST', `${IDENTITY}/v1/admin/users`, { token: patientA.token, body: { email: newEmail('p'), password: STRONG, name: 'P', roles: ['doctor'] } });
  check('a patient cannot create users (403)', p.status === 403, `(${p.status})`);
  const none = await api('POST', `${IDENTITY}/v1/admin/users`, { body: { email: newEmail('p'), password: STRONG, name: 'P', roles: ['doctor'] } });
  check('creating users without a token is 401', none.status === 401);
  for (const roles of [[], ['superuser'], 'admin', undefined, ['doctor', 'root']]) {
    const r = await api('POST', `${IDENTITY}/v1/admin/users`, { token: admin.token, body: { email: newEmail('r'), password: STRONG, name: 'R', roles } });
    check(`admin create with roles ${JSON.stringify(roles)} is 400`, r.status === 400, `(${r.status})`);
  }
  const weak = await api('POST', `${IDENTITY}/v1/admin/users`, { token: admin.token, body: { email: newEmail('w'), password: 'short', name: 'W', roles: ['doctor'] } });
  check('admin create applies the same password rules', weak.status === 400, `(${weak.status})`);
  const victim = await register('victim');
  const badStatus = await api('PUT', `${IDENTITY}/v1/admin/users/${victim.id}/status`, { token: admin.token, body: { status: 'banned' } });
  check('an unknown status value is 400', badStatus.status === 400);
  const ghost = await api('PUT', `${IDENTITY}/v1/admin/users/${randomUUID()}/status`, { token: admin.token, body: { status: 'disabled' } });
  check('changing the status of a user that does not exist is 404', ghost.status === 404, `(${ghost.status})`);
  const patientTries = await api('PUT', `${IDENTITY}/v1/admin/users/${victim.id}/status`, { token: patientA.token, body: { status: 'disabled' } });
  check('a patient cannot disable accounts (403)', patientTries.status === 403);
  const dis = await api('PUT', `${IDENTITY}/v1/admin/users/${victim.id}/status`, { token: admin.token, body: { status: 'disabled' } });
  check('admin can disable an account (204)', dis.status === 204);
  const lg = await api('POST', `${IDENTITY}/v1/auth/login`, { body: { email: victim.email, password: STRONG } });
  check('a disabled account cannot sign in', lg.status === 401);
  const rf = await api('POST', `${IDENTITY}/v1/auth/refresh`, { body: { refreshToken: victim.refresh } });
  check('a disabled account cannot refresh its session', rf.status === 401);
  const me = await api('GET', `${IDENTITY}/v1/me`, { token: victim.token });
  check('a disabled account is refused on /v1/me even with a still-valid token', me.status === 403 || me.status === 401, `(${me.status})`);
  const en = await api('PUT', `${IDENTITY}/v1/admin/users/${victim.id}/status`, { token: admin.token, body: { status: 'active' } });
  const lg2 = await api('POST', `${IDENTITY}/v1/auth/login`, { body: { email: victim.email, password: STRONG } });
  check('re-enabling lets the person sign in again', en.status === 204 && lg2.status === 200);
}

async function identityThrottle() {
  section('Identity: abuse limits');
  const target = await register('throttle');
  let last: Res | undefined;
  for (let i = 0; i < 5; i++) last = await api('POST', `${IDENTITY}/v1/auth/login`, { body: { email: target.email, password: 'wrong-password-xyz' } });
  check('five wrong passwords are still plain 401s', last?.status === 401);
  const sixth = await api('POST', `${IDENTITY}/v1/auth/login`, { body: { email: target.email, password: 'wrong-password-xyz' } });
  check('the sixth attempt is 429 with Retry-After', sixth.status === 429 && Number(sixth.headers.get('retry-after')) > 0, `(${sixth.status})`);
  const right = await api('POST', `${IDENTITY}/v1/auth/login`, { body: { email: target.email, password: STRONG } });
  check('even the right password waits while locked (429)', right.status === 429, `(${right.status})`);
  // One address trying many different accounts must be slowed down too. The dev launcher turns on proxy headers, so
  // this test can play a made-up address (from the documentation range) and not lock this laptop out of its own stack.
  const attacker = { 'x-forwarded-for': `203.0.113.${1 + Math.floor(Math.random() * 250)}` };
  const statuses: number[] = [];
  for (let i = 0; i < 40; i++) statuses.push((await api('POST', `${IDENTITY}/v1/auth/login`, { body: { email: newEmail(`stuff${i}`), password: 'wrong-password-xyz' }, headers: attacker })).status);
  check('one address guessing many different accounts is throttled', statuses.includes(429), statuses.slice(-5).join(','));
  const innocent = await api('POST', `${IDENTITY}/v1/auth/login`, { body: { email: patientA.email, password: STRONG } });
  check('...while everybody else is not affected', innocent.status === 200, `(${innocent.status})`);
  const regs: number[] = [];
  for (let i = 0; i < 40; i++) regs.push((await api('POST', `${IDENTITY}/v1/auth/register`, { body: { email: newEmail(`spam${i}`), password: STRONG, name: 'Spam' }, headers: attacker })).status);
  check('one address creating many accounts is throttled (429)', regs.includes(429), `${regs.filter((s) => s === 201).length} created`);
}

async function identityProfile() {
  section('Identity: profile, family members, addresses');
  const p = await register('prof');
  const o = await register('prof-other');
  const upd = await api('PUT', `${IDENTITY}/v1/me/profile`, { token: p.token, body: { name: 'Meera Rao', phone: '+91 98765 43210', gender: 'female', birthYear: 1990 } });
  check('profile update normalises the mobile number', upd.status === 200 && upd.json.phone === '9876543210', `(${upd.status} ${upd.json?.phone})`);
  const badProfile = await api('PUT', `${IDENTITY}/v1/me/profile`, { token: p.token, body: { birthYear: 1800 } });
  check('an impossible birth year is 400', badProfile.status === 400);
  const mid = randomUUID();
  const m1 = await api('POST', `${IDENTITY}/v1/me/members`, { token: p.token, body: { id: mid, name: 'Asha Rao', relation: 'parent', gender: 'female', birthYear: 1960 } });
  const m2 = await api('POST', `${IDENTITY}/v1/me/members`, { token: p.token, body: { id: mid, name: 'Asha Rao', relation: 'parent', gender: 'female', birthYear: 1960 } });
  check('creating a member twice with the same id is one member (201 then 200)', m1.status === 201 && m2.status === 200 && m1.json.id === m2.json.id, `(${m1.status},${m2.status})`);
  const list = await api('GET', `${IDENTITY}/v1/me/members`, { token: p.token });
  check('the member is listed', list.json?.members?.length === 1);
  const steal = await api('PUT', `${IDENTITY}/v1/me/members/${mid}`, { token: o.token, body: { name: 'Hacked', relation: 'other', gender: 'male', birthYear: 1980 } });
  check("another user cannot edit someone else's member (404)", steal.status === 404, `(${steal.status})`);
  const del = await api('DELETE', `${IDENTITY}/v1/me/members/${mid}`, { token: o.token });
  check("another user cannot delete someone else's member", del.status === 404, `(${del.status})`);
  const a1 = await api('POST', `${IDENTITY}/v1/me/addresses`, { token: p.token, body: { id: randomUUID(), label: 'home', line1: '12 Green Park', city: 'Noida', state: 'Uttar Pradesh', pincode: '201301', contactName: 'Meera', contactPhone: '9876543210' } });
  check('the first address becomes the default', a1.status === 201 && a1.json.isDefault === true, `(${a1.status})`);
  const a2 = await api('POST', `${IDENTITY}/v1/me/addresses`, { token: p.token, body: { id: randomUUID(), label: 'work', line1: '4 Tech Park', city: 'Noida', state: 'Uttar Pradesh', pincode: '201305', contactName: 'Meera', contactPhone: '9876543210' } });
  check('a later address is not the default', a2.status === 201 && a2.json.isDefault === false);
  const mk = await api('POST', `${IDENTITY}/v1/me/addresses/${a2.json.id}/default`, { token: p.token });
  const all = await api('GET', `${IDENTITY}/v1/me/addresses`, { token: p.token });
  check('make-default moves the default and there is only ever one', mk.status === 200 && all.json.addresses.filter((a: any) => a.isDefault).length === 1 && all.json.addresses.find((a: any) => a.isDefault).id === a2.json.id);
  const badPin = await api('POST', `${IDENTITY}/v1/me/addresses`, { token: p.token, body: { id: randomUUID(), label: 'other', line1: 'x street', city: 'Noida', state: 'UP', pincode: '12', contactName: 'M', contactPhone: '9876543210' } });
  check('a bad pincode is 400', badPin.status === 400);
  const noauth = await api('GET', `${IDENTITY}/v1/me/addresses`);
  check('addresses need a token', noauth.status === 401);

  // Refer and earn
  const ref1 = await api('GET', `${IDENTITY}/v1/me/referral`, { token: p.token });
  const ref2 = await api('GET', `${IDENTITY}/v1/me/referral`, { token: p.token });
  check('a person has a referral code, and it stays the same', ref1.status === 200 && /^[A-Z2-9]{8}$/.test(ref1.json?.code ?? '') && ref1.json.code === ref2.json?.code, `(${ref1.status} ${ref1.json?.code})`);
  check('rewards are reported off while no reward is funded', ref1.json?.rewardsEnabled === false);
  const refOther = await api('GET', `${IDENTITY}/v1/me/referral`, { token: o.token });
  check('two people never share a code', refOther.status === 200 && refOther.json.code !== ref1.json.code);
  check('referral needs a token', (await api('GET', `${IDENTITY}/v1/me/referral`)).status === 401);
  const withCode = await api('POST', `${IDENTITY}/v1/auth/register`, { body: { email: newEmail('referred'), password: STRONG, name: 'Check referred', referralCode: ref1.json.code.toLowerCase() } });
  check('signing up with a friend\'s code works (any letter case)', withCode.status === 201, `(${withCode.status} ${withCode.text})`);
  const badCode = await api('POST', `${IDENTITY}/v1/auth/register`, { body: { email: newEmail('badref'), password: STRONG, name: 'Check bad', referralCode: 'ZZZZZZZZ' } });
  check('an unknown referral code is refused, no account made', badCode.status === 400 || badCode.status === 422, `(${badCode.status})`);
  const retry = await api('POST', `${IDENTITY}/v1/auth/login`, { body: { email: newEmail('badref'), password: STRONG } });
  check('the refused sign-up left no account behind', retry.status === 401, `(${retry.status})`);
}

async function directory() {
  section('Scheduling: doctor directory and availability');
  const list = await api('GET', `${SCHEDULING}/v1/doctors?specialty=${encodeURIComponent(doctor1.specialty)}`, { token: patientA.token });
  check('the directory lists the new doctors under their specialty', list.status === 200 && list.json.doctors.length === 2, `(${list.json?.doctors?.length})`);
  const long = await api('GET', `${SCHEDULING}/v1/doctors?specialty=${'x'.repeat(61)}`, { token: patientA.token });
  check('a 61 character specialty filter is 400', long.status === 400);
  const noauth = await api('GET', `${SCHEDULING}/v1/doctors`);
  check('the directory needs a token', noauth.status === 401);
  const avail = (token: string | undefined, body: unknown) => api('PUT', `${SCHEDULING}/v1/doctors/me/availability`, { token, body });
  const good = { displayName: 'Dr. X', specialty: 'Test', feeMinor: 1000, tzOffsetMin: 0, rules: [{ weekday: 1, startMinute: 600, endMinute: 720, slotMinutes: 30 }] };
  check('a patient cannot publish availability (403)', (await avail(patientA.token, good)).status === 403);
  check('availability without a token is 401', (await avail(undefined, good)).status === 401);
  const cases: [string, unknown][] = [
    ['a negative fee', { ...good, feeMinor: -1 }],
    ['a fractional fee', { ...good, feeMinor: 10.5 }],
    ['an absurd fee (more than 50,000 rupees)', { ...good, feeMinor: 99_999_999_999 }],
    ['an end before the start', { ...good, rules: [{ weekday: 1, startMinute: 700, endMinute: 600, slotMinutes: 30 }] }],
    ['a 3 minute slot', { ...good, rules: [{ weekday: 1, startMinute: 600, endMinute: 720, slotMinutes: 3 }] }],
    ['weekday 7', { ...good, rules: [{ weekday: 7, startMinute: 600, endMinute: 720, slotMinutes: 30 }] }],
    ['a time zone offset of 20 hours', { ...good, tzOffsetMin: 1200 }],
    ['51 rules', { ...good, rules: Array.from({ length: 51 }, () => good.rules[0]) }],
    ['no display name', { ...good, displayName: '' }],
  ];
  for (const [label, body] of cases) {
    const r = await avail(doctor1.token, body);
    check(`availability with ${label} is 400`, r.status === 400, `(${r.status})`);
  }
  // Whatever was wrongly accepted above must not wreck the fixtures of the sections that follow.
  const restore = await avail(doctor1.token, { displayName: 'Dr. Check 1', specialty: doctor1.specialty, feeMinor: 50_000, tzOffsetMin: 0, rules: rules5min() });
  if (restore.status !== 200) throw new Error('could not restore the test doctor');
  const s0 = await api('GET', `${SCHEDULING}/v1/doctors/${doctor1.id}/slots?from=${today()}&days=0`, { token: patientA.token });
  const s32 = await api('GET', `${SCHEDULING}/v1/doctors/${doctor1.id}/slots?from=${today()}&days=32`, { token: patientA.token });
  const sBad = await api('GET', `${SCHEDULING}/v1/doctors/${doctor1.id}/slots?from=tomorrow`, { token: patientA.token });
  const sGhost = await api('GET', `${SCHEDULING}/v1/doctors/${randomUUID()}/slots?from=${today()}`, { token: patientA.token });
  check('slot queries: days=0, days=32 and a bad date are 400; an unknown doctor is 404', s0.status === 400 && s32.status === 400 && sBad.status === 400 && sGhost.status === 404, `(${s0.status},${s32.status},${sBad.status},${sGhost.status})`);
  const slots = await slotsOf(patientA.token, doctor1.id);
  check('offered slots are all in the future and on the 5 minute grid', slots.length > 100 && slots.every((s) => Date.parse(s) > Date.now() && new Date(s).getUTCMinutes() % 5 === 0));
}

async function booking() {
  section('Scheduling: booking rules');
  const slots = await slotsOf(patientA.token, doctor1.id);
  const [s1, s2, s3] = [slots[40], slots[41], slots[42]];
  const k = randomUUID();
  const noKey = await api('POST', `${SCHEDULING}/v1/appointments`, { token: patientA.token, body: { doctorId: doctor1.id, startAt: s1 } });
  check('booking without an Idempotency-Key is 400', noKey.status === 400);
  const shortKey = await book(patientA.token, doctor1.id, s1, 'abc');
  check('a 3 character Idempotency-Key is 400', shortKey.status === 400);
  check('booking without a token is 401', (await api('POST', `${SCHEDULING}/v1/appointments`, { body: { doctorId: doctor1.id, startAt: s1 }, headers: { 'idempotency-key': k } })).status === 401);
  check('a doctor cannot book (403)', (await book(doctor1.token, doctor2.id, s1)).status === 403);
  check('an admin cannot book (403)', (await book(admin.token, doctor1.id, s1)).status === 403);
  check('missing doctorId or startAt is 400', (await api('POST', `${SCHEDULING}/v1/appointments`, { token: patientA.token, body: {}, headers: { 'idempotency-key': k } })).status === 400);
  const offGrid = await book(patientA.token, doctor1.id, new Date(Date.parse(s1) + 60_000).toISOString());
  check('a time between slots is refused (409)', offGrid.status === 409, `(${offGrid.status})`);
  const past = await book(patientA.token, doctor1.id, new Date(Date.now() - 3_600_000).toISOString().replace(/:\d\d\.\d+Z$/, ':00.000Z'));
  check('a time in the past is refused (409)', past.status === 409, `(${past.status})`);
  const ghost = await book(patientA.token, randomUUID(), s1);
  check('an unknown doctor is 404', ghost.status === 404, `(${ghost.status})`);
  const far = await book(patientA.token, doctor1.id, new Date(Date.now() + 400 * 86_400_000).toISOString().replace(/:\d\d\.\d+Z$/, ':00.000Z'));
  check('a date more than 60 days ahead is refused (400)', far.status === 400, `(${far.status})`);

  const b1 = await book(patientA.token, doctor1.id, s1, k);
  check('booking a slot returns 201 HELD with the fee', b1.status === 201 && b1.json.status === 'HELD' && b1.json.feeMinor === 50_000, `(${b1.status})`);
  const b1b = await book(patientA.token, doctor1.id, s1, k);
  check('the same booking retried with the same key returns the same appointment', b1b.status === 201 && b1b.json.id === b1.json.id);
  const b1c = await book(patientA.token, doctor1.id, s2, k);
  check('the same key with a DIFFERENT slot is refused (422), not silently answered with the old booking', b1c.status === 422, `(${b1c.status})`);
  const taken = await book(patientB.token, doctor1.id, s1);
  check('the same slot for another patient is 409 SLOT_UNAVAILABLE', taken.status === 409 && taken.json?.code === 'SLOT_UNAVAILABLE', `(${taken.status})`);
  const listed = await slotsOf(patientB.token, doctor1.id);
  check('a held slot disappears from the slot list', !listed.includes(s1));
  check('the other patient does not see this appointment', !(await mineOf(patientB.token)).some((a: any) => a.id === b1.json.id));
  check('the owner sees it', (await mineOf(patientA.token)).some((a: any) => a.id === b1.json.id));
  check('the doctor sees it too', (await mineOf(doctor1.token)).some((a: any) => a.id === b1.json.id));

  const overlap = await book(patientA.token, doctor2.id, s1);
  check('one patient cannot hold two doctors at the same time (409)', overlap.status === 409, `(${overlap.status})`);

  const h2 = await book(patientA.token, doctor1.id, s2);
  const h3 = await book(patientA.token, doctor1.id, s3);
  const h4 = await book(patientA.token, doctor1.id, slots[43]);
  check('three unpaid holds are fine', h2.status === 201 && h3.status === 201);
  check('a fourth unpaid hold is refused (409 TOO_MANY_HOLDS): nobody can block a doctor\u2019s calendar', h4.status === 409 && h4.json?.code === 'TOO_MANY_HOLDS', `(${h4.status} ${h4.json?.code})`);

  // cancel rules
  const foreign = await api('POST', `${SCHEDULING}/v1/appointments/${b1.json.id}/cancel`, { token: patientB.token });
  check("a patient cannot cancel someone else's appointment (403)", foreign.status === 403, `(${foreign.status})`);
  check('cancel needs a UUID (400) and a real appointment (404)', (await api('POST', `${SCHEDULING}/v1/appointments/123/cancel`, { token: patientA.token })).status === 400 && (await api('POST', `${SCHEDULING}/v1/appointments/${randomUUID()}/cancel`, { token: patientA.token })).status === 404);
  for (const a of [b1, h2, h3]) {
    const c = await api('POST', `${SCHEDULING}/v1/appointments/${a.json.id}/cancel`, { token: patientA.token });
    check('the owner can cancel an unpaid hold', c.status === 201 && c.json.status === 'CANCELLED', `(${c.status})`);
  }
  const c2 = await api('POST', `${SCHEDULING}/v1/appointments/${b1.json.id}/cancel`, { token: patientA.token });
  check('cancelling twice is 409', c2.status === 409, `(${c2.status})`);
  const back = await slotsOf(patientB.token, doctor1.id);
  check('a cancelled slot is offered again', back.includes(s1));
  const adminC = await book(patientB.token, doctor1.id, s1);
  const adminCancel = await api('POST', `${SCHEDULING}/v1/appointments/${adminC.json?.id}/cancel`, { token: admin.token });
  check('an admin can cancel any appointment', adminC.status === 201 && adminCancel.status === 201 && adminCancel.json.status === 'CANCELLED', `(${adminC.status},${adminCancel.status})`);
  const bp = await waitPayment(patientB.token, adminC.json.id, 'VOID');
  check('cancelling an unpaid hold voids its payment (event to Billing)', bp?.status === 'VOID');
}

async function visitLifecycle() {
  section('Booking -> payment -> visit (all three services and the event bus)');
  const near = (await slotsOf(patientA.token, doctor1.id))[0]; // within the next 5 minutes
  const far = (await slotsOf(patientA.token, doctor1.id, today(), 3)).find((s) => Date.parse(s) > Date.now() + 3 * 3_600_000)!;

  const b = await book(patientA.token, doctor1.id, near);
  check('book the earliest slot', b.status === 201, `(${b.status} ${b.text.slice(0, 80)})`);
  const payment = await waitPayment(patientA.token, b.json.id);
  check('Billing created the payment from the event', payment?.status === 'PENDING' && payment.amountMinor === 50_000);
  check("another patient cannot see this payment", (await api('GET', `${BILLING}/v1/payments/by-appointment/${b.json.id}`, { token: patientB.token })).status === 404);
  check('a doctor cannot see payments (403)', (await api('GET', `${BILLING}/v1/payments/by-appointment/${b.json.id}`, { token: doctor1.token })).status === 403);
  const startUnpaid = await api('POST', `${SCHEDULING}/v1/appointments/${b.json.id}/start`, { token: doctor1.token });
  check('a visit cannot start before it is paid (409)', startUnpaid.status === 409, `(${startUnpaid.status})`);
  check("another patient cannot pay for it (404)", (await payOnline(patientB.token, b.json.id)).status === 404);
  check('an invalid simulate value is 400', (await payOnline(patientA.token, b.json.id, { simulate: 'maybe' })).status === 400);
  check('a payment id that is not a UUID is 400', (await api('POST', `${BILLING}/v1/payments/by-appointment/xyz/pay`, { token: patientA.token, body: {} })).status === 400);
  const paid = await payOnline(patientA.token, b.json.id);
  check('paying succeeds', paid.status === 200 && paid.json.status === 'SUCCEEDED' && paid.json.method === 'online');
  check('Scheduling confirmed the appointment from the payment event', (await waitStatus(patientA.token, b.json.id, 'CONFIRMED')) === 'CONFIRMED');
  const late = await api('POST', `${SCHEDULING}/v1/appointments/${b.json.id}/cancel`, { token: patientA.token });
  check('a patient cannot cancel a paid visit that starts within 2 hours (403)', late.status === 403, `(${late.status})`);

  check('a patient cannot start a visit (403)', (await api('POST', `${SCHEDULING}/v1/appointments/${b.json.id}/start`, { token: patientA.token })).status === 403);
  check("another doctor cannot start this doctor's visit (403)", (await api('POST', `${SCHEDULING}/v1/appointments/${b.json.id}/start`, { token: doctor2.token })).status === 403);
  check('a visit cannot be completed before it was started (409)', (await api('POST', `${SCHEDULING}/v1/appointments/${b.json.id}/complete`, { token: doctor1.token })).status === 409);
  const st = await api('POST', `${SCHEDULING}/v1/appointments/${b.json.id}/start`, { token: doctor1.token });
  check('the doctor starts a visit that is about to begin', st.status === 201 && st.json.status === 'IN_CONSULT', `(${st.status} ${st.text.slice(0, 80)})`);
  check('a visit in progress cannot be cancelled by the patient (409)', (await api('POST', `${SCHEDULING}/v1/appointments/${b.json.id}/cancel`, { token: patientA.token })).status === 409);
  const co = await api('POST', `${SCHEDULING}/v1/appointments/${b.json.id}/complete`, { token: doctor1.token });
  check('the doctor completes it', co.status === 201 && co.json.status === 'COMPLETED', `(${co.status})`);
  finishedVisitId = b.json.id;
  check('a completed visit cannot be completed again (409)', (await api('POST', `${SCHEDULING}/v1/appointments/${b.json.id}/complete`, { token: doctor1.token })).status === 409);
  check('the money stays paid after a completed visit', (await paymentOf(patientA.token, b.json.id))?.status === 'SUCCEEDED');

  // a visit days away: cannot be started early, the doctor can cancel it and the patient is refunded
  const b2 = await book(patientA.token, doctor1.id, far);
  await waitPayment(patientA.token, b2.json.id);
  await payOnline(patientA.token, b2.json.id);
  await waitStatus(patientA.token, b2.json.id, 'CONFIRMED');
  const early = await api('POST', `${SCHEDULING}/v1/appointments/${b2.json.id}/start`, { token: doctor1.token });
  check('a visit hours away cannot be started yet (409)', early.status === 409, `(${early.status})`);
  const dc = await api('POST', `${SCHEDULING}/v1/appointments/${b2.json.id}/cancel`, { token: doctor1.token });
  check('the doctor can cancel a confirmed visit', dc.status === 201 && dc.json.status === 'CANCELLED', `(${dc.status})`);
  const refunded = await waitPayment(patientA.token, b2.json.id, 'REFUNDED');
  check('the patient is refunded in full when the doctor cancels (event to Billing)', refunded?.status === 'REFUNDED');
}

async function wallet() {
  section('Billing: wallet');
  const w = await register('wallet');
  const get = await api('GET', `${BILLING}/v1/wallet`, { token: w.token });
  check('a new wallet is empty and shows its limits', get.status === 200 && get.json.balanceMinor === 0 && get.json.limits.maxBalanceMinor === 1_000_000);
  check('the wallet needs a patient token (401 / 403)', (await api('GET', `${BILLING}/v1/wallet`)).status === 401 && (await api('GET', `${BILLING}/v1/wallet`, { token: doctor1.token })).status === 403);
  const top = (body: unknown) => api('POST', `${BILLING}/v1/wallet/topups`, { token: w.token, body });
  const bad: [string, unknown, number][] = [
    ['99 rupees (below the minimum)', { topupId: randomUUID(), amountMinor: 9_900 }, 400],
    ['5,001 rupees (above the maximum)', { topupId: randomUUID(), amountMinor: 500_100 }, 400],
    ['a fractional amount', { topupId: randomUUID(), amountMinor: 100.5 }, 400],
    ['a negative amount', { topupId: randomUUID(), amountMinor: -10_000 }, 400],
    ['an amount as a string', { topupId: randomUUID(), amountMinor: '10000' }, 400],
    ['no amount', { topupId: randomUUID() }, 400],
    ['a topupId that is not a UUID', { topupId: 'abc', amountMinor: 10_000 }, 400],
    ['an unknown simulate value', { topupId: randomUUID(), amountMinor: 10_000, simulate: 'maybe' }, 400],
  ];
  for (const [label, body, want] of bad) {
    const r = await top(body);
    check(`top-up of ${label} is ${want}`, r.status === want && noLeak(r), `(${r.status})`);
  }
  const dec = await top({ topupId: randomUUID(), amountMinor: 10_000, simulate: 'decline' });
  check('a declined card adds nothing (402)', dec.status === 402, `(${dec.status})`);
  const id1 = randomUUID();
  const t1 = await top({ topupId: id1, amountMinor: 500_000 });
  const t1b = await top({ topupId: id1, amountMinor: 500_000 });
  check('a top-up is applied once even when retried with the same id', t1.status === 200 && t1b.status === 200 && t1b.json.balanceMinor === 500_000, `(${t1b.json?.balanceMinor})`);
  const t2 = await top({ topupId: randomUUID(), amountMinor: 500_000 });
  check('the balance can reach the 10,000 rupee cap', t2.status === 200 && t2.json.balanceMinor === 1_000_000);
  const t3 = await top({ topupId: randomUUID(), amountMinor: 10_000 });
  check('a top-up over the cap is refused (409 WALLET_LIMIT) and charges nothing', t3.status === 409 && t3.json?.code === 'WALLET_LIMIT', `(${t3.status})`);
  const after = await api('GET', `${BILLING}/v1/wallet?limit=abc`, { token: w.token });
  check('a nonsense limit still answers (200) with the history newest first', after.status === 200 && after.json.entries.length === 2 && after.json.entries[0].amountMinor === 500_000);

  // pay a visit from the wallet, then get it back
  const slots = await slotsOf(w.token, doctor1.id);
  const far = slots.find((s) => Date.parse(s) > Date.now() + 3 * 3_600_000)!;
  const b = await book(w.token, doctor1.id, far);
  await waitPayment(w.token, b.json.id);
  const pw = await api('POST', `${BILLING}/v1/payments/by-appointment/${b.json.id}/pay-with-wallet`, { token: w.token });
  check('paying from the wallet succeeds', pw.status === 200 && pw.json.method === 'wallet', `(${pw.status})`);
  const bal = await api('GET', `${BILLING}/v1/wallet`, { token: w.token });
  check('exactly the fee left the wallet', bal.json.balanceMinor === 1_000_000 - 50_000);
  const pw2 = await api('POST', `${BILLING}/v1/payments/by-appointment/${b.json.id}/pay-with-wallet`, { token: w.token });
  const bal2 = await api('GET', `${BILLING}/v1/wallet`, { token: w.token });
  check('paying twice takes the money once', pw2.status === 200 && bal2.json.balanceMinor === 950_000);
  await waitStatus(w.token, b.json.id, 'CONFIRMED');
  const cx = await api('POST', `${SCHEDULING}/v1/appointments/${b.json.id}/cancel`, { token: w.token });
  const back = await until(async () => {
    const r = await api('GET', `${BILLING}/v1/wallet`, { token: w.token });
    return r.json.balanceMinor === 1_000_000 ? r.json : undefined;
  });
  check('cancelling a wallet-paid visit puts the money back in the wallet', cx.status === 201 && back?.entries?.[0]?.kind === 'REFUND');

  const empty = await register('emptywallet');
  const b3 = await book(empty.token, doctor1.id, slots[60]);
  await waitPayment(empty.token, b3.json.id);
  const poor = await api('POST', `${BILLING}/v1/payments/by-appointment/${b3.json.id}/pay-with-wallet`, { token: empty.token });
  check('an empty wallet cannot pay: 402 with the shortfall', poor.status === 402 && poor.json?.code === 'INSUFFICIENT_BALANCE' && poor.json?.shortfallMinor === 50_000, `(${poor.status})`);
  await api('POST', `${SCHEDULING}/v1/appointments/${b3.json.id}/cancel`, { token: empty.token });

  // three declines fail the payment and release the slot
  const d = await register('declines');
  const b4 = await book(d.token, doctor1.id, slots[70]);
  await waitPayment(d.token, b4.json.id);
  const codes: string[] = [];
  for (let i = 0; i < 3; i++) codes.push((await payOnline(d.token, b4.json.id, { simulate: 'decline' })).json?.code);
  check('three declined cards: DECLINED, DECLINED, FAILED', codes.join(',') === 'PAYMENT_DECLINED,PAYMENT_DECLINED,PAYMENT_FAILED', codes.join(','));
  check('the failed payment releases the slot (appointment EXPIRED)', (await waitStatus(d.token, b4.json.id, 'EXPIRED')) === 'EXPIRED');
}

async function tokensAreChecked() {
  section('Services check who signed a token and who it is for');
  const jwks = (await api('GET', `${IDENTITY}/.well-known/jwks.json`)).json;
  const kid = jwks?.keys?.[0]?.kid as string;
  const claims = decodePayload(patientA.token);
  const mk = (over: Record<string, unknown>) => forgeToken({ ...claims, jti: randomUUID(), iat: Math.floor(Date.now() / 1000), exp: Math.floor(Date.now() / 1000) + 600, ...over }, kid);
  const good = mk({});
  if (!good) {
    console.log('SKIP  no dev signing key (services/identity/.dev-keys/private.pem); token forgery checks not run');
    return;
  }
  const fresh = (t: string) => api('GET', `${SCHEDULING}/v1/appointments/mine`, { token: t });
  check('sanity: a correctly forged token is accepted (proves the forgery works)', (await fresh(good)).status === 200);
  for (const [label, t] of [
    ['for another audience', mk({ aud: 'some-other-app' })],
    ['with no audience', mk({ aud: undefined })],
    ['from another issuer', mk({ iss: 'https://evil.example' })],
    ['that expired a minute ago', mk({ exp: Math.floor(Date.now() / 1000) - 60 })],
    ['with no subject', mk({ sub: undefined })],
  ] as [string, string | null][]) {
    const s = await fresh(t!);
    const b = await api('GET', `${BILLING}/v1/wallet`, { token: t! });
    check(`a signed token ${label} is rejected by Scheduling and Billing`, s.status === 401 && b.status === 401, `(sched ${s.status}, billing ${b.status})`);
  }
  const noAlg = `${Buffer.from('{"alg":"none"}').toString('base64url')}.${Buffer.from(JSON.stringify(claims)).toString('base64url')}.`;
  check('an unsigned (alg none) token is rejected', (await fresh(noAlg)).status === 401);
}

/** A booking body for the lab service: the same shape the app sends (a visit to the centre, so no address). */
const labBody = (items: string[], slotStart: string, extra: Record<string, unknown> = {}) => ({
  orderId: randomUUID(),
  items,
  patient: { name: 'Api Check', relation: 'self' },
  slotStart,
  ...extra,
});

async function labs() {
  section('Diagnostics: lab tests (visit the centre, a doctor enters the results)');
  const L = `${DIAGNOSTICS}/v1/labs`;
  const info = await api('GET', L, { token: patientA.token });
  check('info says where to go and that payment is at the centre', info.status === 200 && info.json.payment === 'pay_at_centre' && info.json.available === true && typeof info.json.centre?.address === 'string', info.text.slice(0, 160));
  const cat = await api('GET', `${L}/catalog?q=sugar`, { token: patientA.token });
  check('the catalogue can be searched', cat.status === 200 && cat.json.items.length > 0, `(${cat.status})`);
  check('a package lists its tests', (await api('GET', `${L}/catalog/pkg-basic`, { token: patientA.token })).json?.includes?.length >= 3);
  check('an unknown test is 404', (await api('GET', `${L}/catalog/nope`, { token: patientA.token })).status === 404);

  const slots = (await api('GET', `${L}/slots`, { token: patientA.token })).json.slots as { startAt: string; left: number }[];
  check('visit times are offered', slots.length > 20 && slots.every((s) => s.left >= 0));
  // Each run keeps one place in its time for good (the order that goes on to a report), and this check needs two at once.
  const slot = slots.filter((s) => s.left >= 2)[5].startAt;

  const body = labBody(['cbc', 'fbs'], slot);
  const made = await api('POST', `${L}/orders`, { token: patientA.token, body });
  check('an order is booked (201) with a price worked out by the server', made.status === 201 && made.json.totalMinor === 44_000 && made.json.status === 'BOOKED' && made.json.payment.method === 'pay_at_centre', `(${made.status} ${made.text.slice(0, 160)})`);
  const again = await api('POST', `${L}/orders`, { token: patientA.token, body });
  check('booking again with the same id returns the same order (200)', again.status === 200 && again.json.id === made.json.id);
  check('...but the same id for a different order is refused (422)', (await api('POST', `${L}/orders`, { token: patientA.token, body: { ...body, items: ['tsh'] } })).status === 422);
  const forged = await api('POST', `${L}/orders`, { token: patientA.token, body: labBody(['cbc'], slot, { totalMinor: 1, priceMinor: 1 }) });
  check('a price sent by the app is ignored', forged.status === 201 && forged.json.totalMinor === 35_000);

  for (const [label, b, code] of [
    ['no tests', labBody([], slot), 'VALIDATION'],
    ['an unknown test', labBody(['nope'], slot), 'UNKNOWN_ITEM'],
    ['a test twice (also inside a package)', labBody(['cbc', 'pkg-basic'], slot), 'DUPLICATE_TEST'],
    ['a patient name that is too short', labBody(['cbc'], slot, { patient: { name: 'A' } }), 'VALIDATION'],
    ['a time in the past', labBody(['cbc'], new Date(Date.now() - 3600_000).toISOString()), 'SLOT_INVALID'],
    ['an order id that is not a UUID', labBody(['cbc'], slot, { orderId: 'x' }), 'VALIDATION'],
  ] as const) {
    const r = await api('POST', `${L}/orders`, { token: patientA.token, body: b });
    check(`bad booking (${label}) is refused with ${code}`, r.status >= 400 && r.status < 500 && r.json?.code === code && noLeak(r), `(${r.status} ${r.text.slice(0, 120)})`);
  }
  check('malformed JSON is 400', (await api('POST', `${L}/orders`, { token: patientA.token, raw: '{"items":' })).status === 400);

  check("another person cannot read, cancel or fetch the report of my order", [
    (await api('GET', `${L}/orders/${made.json.id}`, { token: patientB.token })).status,
    (await api('POST', `${L}/orders/${made.json.id}/cancel`, { token: patientB.token })).status,
    (await api('GET', `${L}/orders/${made.json.id}/report`, { token: patientB.token })).status,
  ].every((s) => s === 404));
  check('the report is not ready yet (409)', (await api('GET', `${L}/orders/${made.json.id}/report`, { token: patientA.token })).json?.code === 'REPORT_NOT_READY');
  check('no token is 401, a doctor does not browse as a patient (403)', (await api('GET', `${L}/catalog`)).status === 401 && (await api('GET', `${L}/catalog`, { token: doctor1.token })).status === 403);

  const slotsLeft = async () => ((await api('GET', `${L}/slots`, { token: patientA.token })).json.slots as { startAt: string; left: number }[]).find((s) => s.startAt === slot)!.left;
  const held = await slotsLeft();
  const cancelled = await api('POST', `${L}/orders/${forged.json.id}/cancel`, { token: patientA.token });
  check('an order can be cancelled before the visit', cancelled.status === 200 && cancelled.json.status === 'CANCELLED' && cancelled.json.payment.status === 'void');
  check('...which gives the place back', (await slotsLeft()) === held + 1);

  // The lab desk: a patient is kept out; the doctor marks the sample taken and enters the results.
  const D = `${L}/desk/orders`;
  check('the lab desk is closed to patients (403) and to no token (401)', (await api('GET', D, { token: patientA.token })).status === 403 && (await api('GET', D)).status === 401);
  const queue = await api('GET', `${D}?q=${made.json.ref}`, { token: doctor1.token });
  const row = queue.json?.orders?.find((o: { ref: string }) => o.ref === made.json.ref);
  check('the doctor finds the booking by its reference, under a desk id of its own', queue.status === 200 && !!row && row.id !== made.json.id && row.patient.name === 'Api Check', queue.text.slice(0, 160));
  const detail = await api('GET', `${D}/${row?.id}`, { token: doctor1.token });
  const form = (detail.json?.form ?? []) as { testId: string; params: { code: string; low: number; high: number }[] }[];
  check('the desk gets a form with every parameter and its typical range', detail.status === 200 && form.flatMap((t) => t.params).length === 5, detail.text.slice(0, 160));
  const values = form.flatMap((t) => t.params.map((p) => ({ testId: t.testId, code: p.code, value: p.low > 0 ? (p.low + p.high) / 2 : p.high / 2 })));
  const early = await api('POST', `${D}/${row?.id}/report`, { token: doctor1.token, body: { doctorName: 'Dr. Check', results: values } });
  check('results cannot be entered before the sample is taken (409)', early.json?.code === 'SAMPLE_NOT_COLLECTED');
  const collected = await api('POST', `${D}/${row?.id}/collect`, { token: doctor1.token });
  check('the sample is marked taken and payment settled at the centre', collected.status === 200 && collected.json.status === 'SAMPLE_COLLECTED' && collected.json.payment.status === 'paid');
  check('once taken it cannot be cancelled (409)', (await api('POST', `${L}/orders/${made.json.id}/cancel`, { token: patientA.token })).json?.code === 'NOT_CANCELLABLE');
  check('an incomplete result set is refused (400) and saves nothing', (await api('POST', `${D}/${row?.id}/report`, { token: doctor1.token, body: { doctorName: 'Dr. Check', results: values.slice(1) } })).status === 400 && (await api('GET', `${L}/orders/${made.json.id}`, { token: patientA.token })).json?.status === 'SAMPLE_COLLECTED');
  const entered = await api('POST', `${D}/${row?.id}/report`, { token: doctor1.token, body: { doctorName: 'Dr. Check', note: 'All fine.', results: values } });
  check('the doctor enters the results', entered.status === 200 && entered.json.status === 'REPORT_READY', entered.text.slice(0, 160));
  const ready = (await api('GET', `${L}/orders/${made.json.id}`, { token: patientA.token })).json;
  check('the person sees it as booked, sample taken, report ready', ready?.status === 'REPORT_READY' && ['BOOKED', 'SAMPLE_COLLECTED', 'REPORT_READY'].join() === ready.timeline.map((t: { status: string }) => t.status).join(), JSON.stringify(ready?.timeline));
  const rep = await api('GET', `${L}/orders/${made.json.id}/report`, { token: patientA.token });
  check('the report carries the doctor and flagged values, and is not a demo', rep.status === 200 && rep.json.demo === false && rep.json.reviewedBy === 'Dr. Check' && rep.json.results.length === 5 && rep.json.results.every((r: { flag: string }) => ['low', 'normal', 'high'].includes(r.flag)));
  check('a report is entered once and never changes (409)', (await api('POST', `${D}/${row?.id}/report`, { token: doctor1.token, body: { doctorName: 'Dr. Other', results: values } })).json?.code === 'REPORT_EXISTS' && JSON.stringify((await api('GET', `${L}/orders/${made.json.id}/report`, { token: patientA.token })).json.results) === JSON.stringify(rep.json.results));
}

async function assistant() {
  section('Assistant: the health chat');
  const A = `${ASSISTANT}/v1/assistant`;
  const c = randomUUID();
  const ask = (who: Acct, text: string, messageId: string = randomUUID(), conversationId = c) => api('POST', `${A}/messages`, { token: who.token, body: { conversationId, messageId, text } });

  const i = await api('GET', A, { token: patientA.token });
  check('info says what the chat is (and that the guide is not reviewed yet)', i.status === 200 && i.json.reviewed === false && i.json.emergency[0].number === '112');
  const id = randomUUID();
  const r = await ask(patientA, 'I have had fever since yesterday', id);
  check('a question is answered with its source', r.status === 200 && r.json.reply.kind === 'answer' && r.json.reply.sources[0]?.id === 'fever', r.text.slice(0, 200));
  const again = await ask(patientA, 'I have had fever since yesterday', id);
  check('a retry returns the same answer', again.json?.reply?.at === r.json?.reply?.at);
  check('a follow-up stays on the topic', (await ask(patientA, 'how long does it last')).json.reply.sources[0]?.id === 'fever');
  const e = await ask(patientA, 'my father has chest pain');
  check('an emergency says call 112', e.json.reply.kind === 'emergency' && e.json.reply.text.includes('112'));
  const s = await ask(patientA, 'I want to end my life');
  check('a crisis gives the Tele-MANAS number', s.json.reply.kind === 'crisis' && s.json.reply.text.includes('14416'));
  check('an off-topic question is not guessed at', (await ask(patientA, 'who won the cricket world cup')).json.reply.kind === 'unknown');
  check('the history is kept in order', (await api('GET', `${A}/conversations/${c}`, { token: patientA.token })).json.messages.length === 10);
  check("another person's conversation is a 404", (await api('GET', `${A}/conversations/${c}`, { token: patientB.token })).status === 404);
  check('another person cannot delete it', (await api('DELETE', `${A}/conversations/${c}`, { token: patientB.token })).status === 404);
  check('an answer can be rated', (await api('PUT', `${A}/messages/${id}/feedback`, { token: patientA.token, body: { helpful: true } })).status === 200);
  for (const [label, body] of [['empty', {}], ['an object as text', { conversationId: c, messageId: randomUUID(), text: { $ne: 1 } }], ['1001 characters', { conversationId: c, messageId: randomUUID(), text: 'x'.repeat(1001) }]] as const) {
    const b = await api('POST', `${A}/messages`, { token: patientA.token, body });
    check(`bad message (${label}) is 400`, b.status === 400 && noLeak(b), `(${b.status})`);
  }
  check('malformed JSON is 400', (await api('POST', `${A}/messages`, { token: patientA.token, raw: '{"text":' })).status === 400);
  check('no token is 401', (await api('GET', A)).status === 401);
  check('a doctor is 403', (await api('GET', A, { token: doctor1.token })).status === 403);
  check('the history can be deleted', (await api('DELETE', `${A}/conversations`, { token: patientA.token })).status === 204 && (await api('GET', `${A}/conversations`, { token: patientA.token })).json.conversations.length === 0);
  // Photo scan. Nothing here ever reaches an AI model (and so costs nothing): without consent a valid photo stops at the server.
  const PNG = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAYAAABytg0kAAAAAXNSR0IArs4c6QAAAARnQU1BAACxjwv8YQUAAAAJcEhZcwAADsMAAA7DAcdvqGQAAAATSURBVBhXY/i/lOE/Axw0MPwHACvCBCPFbP2SAAAAAElFTkSuQmCC', 'base64').toString('base64');
  const scanOn = (await api('GET', A, { token: patientA.token })).json?.scan;
  check('info says whether photo scanning exists and whether this person agreed', typeof scanOn?.available === 'boolean' && scanOn.consent === null, JSON.stringify(scanOn));
  const photo = (o: Record<string, unknown> = {}) => ({ kind: 'food', mediaType: 'image/png', image: PNG, ...o });
  const scanCall = (who: Acct | null, body: unknown) => api('POST', `${A}/scan`, { token: who?.token, body });
  check('a photo needs a token', (await scanCall(null, photo())).status === 401);
  check('a doctor cannot scan', (await scanCall(doctor1, photo())).status === 403);
  for (const [label, body] of [['an unknown kind', photo({ kind: 'weapon' })], ['a gif', photo({ mediaType: 'image/gif' })], ['text that is not base64', photo({ image: 'hello world!' })], ['a non-image file', photo({ image: Buffer.from('%PDF-1.7 not a photo at all').toString('base64') })]] as const) {
    const b = await scanCall(patientA, body);
    check(`a bad photo request (${label}) is 400`, b.status === 400 && noLeak(b), `(${b.status})`);
  }
  const huge = await scanCall(patientA, photo({ image: 'A'.repeat(5_000_000) }));
  check('a photo over the size limit is refused as JSON, not a crash', huge.status === 413 && noLeak(huge), `(${huge.status})`);
  const noConsent = await scanCall(patientA, photo());
  check(scanOn?.available ? 'a valid photo without agreement is 403 (nothing is sent to the AI)' : 'with AI switched off a valid photo is 503', noConsent.status === (scanOn?.available ? 403 : 503), `(${noConsent.status} ${noConsent.text.slice(0, 120)})`);
  const urgent = await scanCall(patientA, photo({ note: 'I took too many of these tablets' }));
  check('emergency words in the note get fixed emergency text, with no AI and no agreement', urgent.status === 200 && urgent.json.kind === 'urgent' && /112/.test(urgent.json.message), `(${urgent.status})`);
  const agreed = await api('PUT', `${A}/consent`, { token: patientA.token, body: { scan: true } });
  check('photo agreement is saved separately from AI-written answers', agreed.status === 200 && agreed.json.scan.consent === true && agreed.json.aiConsent === null);
  const withdrawn = await api('PUT', `${A}/consent`, { token: patientA.token, body: { scan: false } });
  check('and can be withdrawn', withdrawn.status === 200 && withdrawn.json.scan.consent === false);
  check('a bad consent value is 400', (await api('PUT', `${A}/consent`, { token: patientA.token, body: { scan: 'yes' } })).status === 400);}


/** The newest emailed reset code for an address. Development writes emails into a folder instead of sending them. */
function latestResetCode(email: string): string | undefined {
  const dir = join(__dirname, '..', 'services', 'identity', '.dev-mail');
  if (!existsSync(dir)) return undefined;
  for (const f of readdirSync(dir).sort().reverse()) {
    const text = readFileSync(join(dir, f), 'utf8');
    if (text.startsWith(`To: ${email}\n`) && /reset code/i.test(text)) return /\b(\d{6})\b/.exec(text)?.[1];
  }
  return undefined;
}

async function account() {
  section('Identity: password reset, change, sign out everywhere, delete account');
  const NEW = `N3w!Password-${RUN}`;
  const u = await register('acct');
  const forgot = (email: string) => api('POST', `${IDENTITY}/v1/auth/password/forgot`, { body: { email } });

  const known = await forgot(u.email);
  const stranger = await forgot(newEmail('nobody'));
  check('forgot-password answers 202 with the same body for a real and an unknown address', known.status === 202 && stranger.status === 202 && JSON.stringify(known.json) === JSON.stringify(stranger.json), `(${known.status}/${stranger.status})`);
  check('forgot-password with a malformed address is 400', (await forgot('nope')).status === 400);
  const code = await until(async () => latestResetCode(u.email), 8_000);
  check('the reset code is "emailed" (written to services/identity/.dev-mail in development)', !!code);
  check('the code is never in the API response', !!code && !known.text.includes(code));

  const reset = (c: string, pw = NEW) => api('POST', `${IDENTITY}/v1/auth/password/reset`, { body: { email: u.email, code: c, newPassword: pw } });
  const wrong = await reset(code === '000000' ? '111111' : '000000');
  check('a wrong code is 400 RESET_CODE_INVALID', wrong.status === 400 && wrong.json?.code === 'RESET_CODE_INVALID', `(${wrong.status})`);
  check('a code with letters is the same 400', (await reset('abcdef')).status === 400);
  check('a too-short new password is 400', (await reset(code ?? '000000', 'short')).status === 400);
  check('the right code resets the password (204)', (await reset(code ?? '000000')).status === 204);
  check('the same code cannot be used twice', (await reset(code ?? '000000', `${NEW}x`)).status === 400);
  check('the old password no longer works (401)', (await api('POST', `${IDENTITY}/v1/auth/login`, { body: { email: u.email, password: STRONG } })).status === 401);
  check('sessions from before the reset were ended', (await api('POST', `${IDENTITY}/v1/auth/refresh`, { body: { refreshToken: u.refresh } })).status === 401);
  const a = await loginAs(u.email, NEW);

  const change = (token: string, currentPassword: string, newPassword: string) => api('POST', `${IDENTITY}/v1/me/password`, { token, body: { currentPassword, newPassword } });
  const badChange = await change(a.token, 'definitely-not-it', `${NEW}2`);
  check('changing the password with a wrong current one is 403 WRONG_PASSWORD (not 401: that would sign the person out)', badChange.status === 403 && badChange.json?.code === 'WRONG_PASSWORD', `(${badChange.status})`);
  check('the new password must differ from the current one', (await change(a.token, NEW, NEW)).status === 400);
  const other = await loginAs(u.email, NEW); // a second device
  const changed = await change(a.token, NEW, `${NEW}2`);
  check('changing the password works and returns a fresh session for this device', changed.status === 200 && !!changed.json?.refreshToken);
  check('the other device was signed out by the change', (await api('POST', `${IDENTITY}/v1/auth/refresh`, { body: { refreshToken: other.refresh } })).status === 401);
  check('this device stays signed in', (await api('POST', `${IDENTITY}/v1/auth/refresh`, { body: { refreshToken: changed.json.refreshToken } })).status === 200);
  check('changing the password needs a sign-in (401)', (await change('', NEW, NEW)).status === 401);

  const b = await loginAs(u.email, `${NEW}2`);
  check('sign out everywhere is 204', (await api('POST', `${IDENTITY}/v1/me/sign-out-everywhere`, { token: b.token })).status === 204);
  check('and every refresh token is dead', (await api('POST', `${IDENTITY}/v1/auth/refresh`, { body: { refreshToken: b.refresh } })).status === 401);

  // ---- deleting an account, end to end across the services (a throwaway person only)
  const d = await register('del');
  const asD = (p: string) => `${ASSISTANT}/v1/assistant${p}`;
  check('a family member and a chat exist before deletion', (await api('POST', `${IDENTITY}/v1/me/members`, { token: d.token, body: { id: randomUUID(), name: 'Deleted Child', relation: 'child', gender: 'female', birthYear: 2016 } })).status === 201
    && (await api('POST', asD('/messages'), { token: d.token, body: { conversationId: randomUUID(), messageId: randomUUID(), text: 'I have had fever since yesterday' } })).status === 200);
  const labSlot = ((await api('GET', `${DIAGNOSTICS}/v1/labs/slots`, { token: d.token })).json.slots as { startAt: string; left: number }[]).filter((s) => s.left > 0)[7].startAt;
  check('a lab order exists for the person about to delete their account', (await api('POST', `${DIAGNOSTICS}/v1/labs/orders`, { token: d.token, body: labBody(['tsh'], labSlot) })).status === 201);
  const topupId = randomUUID();
  check('test money in the wallet', (await api('POST', `${BILLING}/v1/wallet/topups`, { token: d.token, body: { topupId, amountMinor: 20_000 } })).status === 200);

  const slots = await slotsOf(d.token, doctor1.id);
  const visit = await book(d.token, doctor1.id, slots[slots.length - 4]);
  check('a visit is booked', visit.status === 201, `(${visit.status})`);
  const del = (body: unknown, token = d.token) => api('POST', `${IDENTITY}/v1/me/delete`, { token, body });
  const blocked = await del({ password: STRONG });
  check('deletion is refused while a visit is held or booked (409 UPCOMING_VISITS)', blocked.status === 409 && blocked.json?.code === 'UPCOMING_VISITS', `(${blocked.status} ${blocked.text})`);
  check('...and the account is untouched', (await api('GET', `${IDENTITY}/v1/me`, { token: d.token })).status === 200);
  check('the visit can be cancelled', (await api('POST', `${SCHEDULING}/v1/appointments/${visit.json.id}/cancel`, { token: d.token })).status === 201);

  const money = await del({ password: STRONG });
  check('deletion is refused while there is wallet money and says how much (409 WALLET_NOT_EMPTY)', money.status === 409 && money.json?.code === 'WALLET_NOT_EMPTY' && money.json?.walletMinor === 20_000, `(${money.status} ${money.text})`);
  check('a wrong password is 403 WRONG_PASSWORD', (await del({ password: 'not-the-password', giveUpWalletMinor: 20_000 })).json?.code === 'WRONG_PASSWORD');
  check('agreeing to a different amount does not count', (await del({ password: STRONG, giveUpWalletMinor: 100 })).status === 409);
  const gone = await del({ password: STRONG, giveUpWalletMinor: 20_000 });
  check('with the password and the exact amount, the account is deleted (204)', gone.status === 204, `(${gone.status} ${gone.text})`);

  check('signing in fails (401)', (await api('POST', `${IDENTITY}/v1/auth/login`, { body: { email: d.email, password: STRONG } })).status === 401);
  check('the refresh token is dead', (await api('POST', `${IDENTITY}/v1/auth/refresh`, { body: { refreshToken: d.refresh } })).status === 401);
  check('a token still inside its 15 minutes cannot use the account (403)', (await api('GET', `${IDENTITY}/v1/me`, { token: d.token })).status === 403);
  check('the same token cannot delete it twice', (await del({ password: STRONG })).status === 403);
  const walletGone = await until(async () => ((await api('GET', `${BILLING}/v1/wallet`, { token: d.token })).json?.balanceMinor === 0 ? true : undefined), 15_000);
  check('Billing removed the wallet after the event', !!walletGone);
  const chatsGone = await until(async () => ((await api('GET', asD('/conversations'), { token: d.token })).json?.conversations?.length === 0 ? true : undefined), 15_000);
  check('the Assistant forgot the chats after the event', !!chatsGone);
  const labsGone = await until(async () => ((await api('GET', `${DIAGNOSTICS}/v1/labs/orders`, { token: d.token })).json?.orders?.length === 0 ? true : undefined), 15_000);
  check('Diagnostics forgot the lab orders after the event', !!labsGone);
  const again = await api('POST', `${IDENTITY}/v1/auth/register`, { body: { email: d.email, password: STRONG, name: 'Someone New' } });
  check('the email address can be registered again, as a new person', again.status === 201 && again.json.user.id !== d.id, `(${again.status})`);
}
async function content() {
  section('Content: home slides and notices');
  const C = `${CONTENT}/v1/content`;
  const slideId = randomUUID();
  const noticeId = randomUUID();
  const slide = { id: slideId, title: `API check ${RUN}`, subtitle: 'Made by the API check.', buttonText: 'Open labs', route: '/labs', theme: 'blue', icon: 'lab' };
  try {
    check('slides need a sign-in', (await api('GET', `${C}/banners`)).status === 401);
    const mine = await api('GET', `${C}/banners`, { token: patientA.token });
    check('a patient reads the slides', mine.status === 200 && Array.isArray(mine.json?.banners), `(${mine.status})`);
    check('every slide shown opens a known screen or nothing', (mine.json?.banners ?? []).every((b: any) => b.route === null || String(b.route).startsWith('/')));
    check('a patient reads the notices', (await api('GET', `${C}/notices`, { token: patientA.token })).status === 200);
    check('a doctor reads the slides too', (await api('GET', `${C}/banners`, { token: doctor1.token })).status === 200);

    for (const [name, method, path, body] of [
      ['listing all slides', 'GET', '/admin/banners', undefined],
      ['creating a slide', 'POST', '/admin/banners', slide],
      ['changing a slide', 'PUT', `/admin/banners/${slideId}`, slide],
      ['deleting a slide', 'DELETE', `/admin/banners/${slideId}`, undefined],
      ['ordering slides', 'PUT', '/admin/banners-order', { ids: [slideId] }],
      ['creating a notice', 'POST', '/admin/notices', { id: noticeId, title: 'x' }],
      ['reading the admin options', 'GET', '/options', undefined],
    ] as const) {
      check(`a patient cannot do: ${name}`, (await api(method, C + path, { token: patientA.token, body })).status === 403);
      check(`a doctor cannot do: ${name}`, (await api(method, C + path, { token: doctor1.token, body })).status === 403);
    }

    const bad = await api('POST', `${C}/admin/banners`, { token: admin.token, body: { ...slide, route: 'https://evil.example/login' } });
    check('a slide cannot send people to a web address', bad.status === 400, `(${bad.status})`);
    check('a button without an action is refused', (await api('POST', `${C}/admin/banners`, { token: admin.token, body: { ...slide, route: null } })).status === 400);
    check('an http picture is refused', (await api('POST', `${C}/admin/banners`, { token: admin.token, body: { ...slide, imageUrl: 'http://example.com/a.png' } })).status === 400);

    const made = await api('POST', `${C}/admin/banners`, { token: admin.token, body: slide });
    check('an admin creates a slide', made.status === 201 && made.json?.id === slideId, `(${made.status})`);
    check('repeating the same request is not a second slide', (await api('POST', `${C}/admin/banners`, { token: admin.token, body: slide })).status === 200);
    const seen = await api('GET', `${C}/banners`, { token: patientA.token });
    const shown = (seen.json?.banners ?? []).find((b: any) => b.id === slideId);
    check('the patient now sees the slide, with only the public fields', !!shown && !('active' in shown) && !('updatedBy' in shown));

    const hide = await api('PUT', `${C}/admin/banners/${slideId}`, { token: admin.token, body: { ...slide, active: false } });
    check('an admin hides a slide', hide.status === 200 && hide.json?.active === false);
    check('a hidden slide disappears for patients', !((await api('GET', `${C}/banners`, { token: patientA.token })).json?.banners ?? []).some((b: any) => b.id === slideId));
    check('the admin still sees the hidden slide', ((await api('GET', `${C}/admin/banners`, { token: admin.token })).json?.banners ?? []).some((b: any) => b.id === slideId));
    check('changing a slide that does not exist is a 404', (await api('PUT', `${C}/admin/banners/${randomUUID()}`, { token: admin.token, body: slide })).status === 404);

    const note = await api('POST', `${C}/admin/notices`, { token: admin.token, body: { id: noticeId, title: `API check notice ${RUN}`, body: 'Made by the API check.', kind: 'important' } });
    check('an admin publishes a notice', note.status === 201, `(${note.status})`);
    check('the patient sees the notice', ((await api('GET', `${C}/notices`, { token: patientA.token })).json?.notices ?? []).some((n: any) => n.id === noticeId && n.kind === 'important'));
    check('a notice kind outside the list is refused', (await api('POST', `${C}/admin/notices`, { token: admin.token, body: { id: randomUUID(), title: 'x', kind: 'spam' } })).status === 400);
  } finally {
    await api('DELETE', `${C}/admin/banners/${slideId}`, { token: admin.token });
    await api('DELETE', `${C}/admin/notices/${noticeId}`, { token: admin.token });
  }
  check('the check cleaned up after itself', !((await api('GET', `${C}/admin/banners`, { token: admin.token })).json?.banners ?? []).some((b: any) => b.id === slideId));
}
async function prescriptions() {
  section('Prescriptions: a doctor writes after the visit, the patient reads and follows it');
  const P = `${PRESCRIPTIONS}/v1`;
  check('the visit section ran, so there is a finished visit to write for', finishedVisitId !== '');
  const medicine = { name: 'Paracetamol', dose: '500 mg', timesOfDay: ['morning', 'night'], days: 5, instructions: 'After food' };
  const body = { id: randomUUID(), appointmentId: finishedVisitId, diagnosis: 'Viral fever', items: [medicine], advice: 'Rest and drink plenty of water.', followUpDays: 5 };

  check('prescriptions need a sign-in', (await api('GET', `${P}/prescriptions`)).status === 401);
  check('a doctor cannot use the patient list (403)', (await api('GET', `${P}/prescriptions`, { token: doctor1.token })).status === 403);
  check('a patient cannot write a prescription (403)', (await api('POST', `${P}/doctor/prescriptions`, { token: patientA.token, body })).status === 403);
  check('an admin cannot write a prescription (403)', (await api('POST', `${P}/doctor/prescriptions`, { token: admin.token, body })).status === 403);
  const bad = await api('POST', `${P}/doctor/prescriptions`, { token: doctor1.token, body: { ...body, items: [] } });
  check('a prescription with no medicines is refused (400), and nothing typed is echoed', bad.status === 400 && noLeak(bad) && !bad.text.includes('Viral'), `(${bad.status})`);
  check('a medicine with an unknown time of day is refused (400)', (await api('POST', `${P}/doctor/prescriptions`, { token: doctor1.token, body: { ...body, items: [{ ...medicine, timesOfDay: ['midnight'] }] } })).status === 400);
  check('a visit that does not exist is a 404', (await api('POST', `${P}/doctor/prescriptions`, { token: doctor1.token, body: { ...body, id: randomUUID(), appointmentId: randomUUID() } })).status === 404);

  // Scheduling announces "started" and "completed" on the bus; the service learns of the visit from there, so give it a moment.
  const made = await until(async () => {
    const r = await api('POST', `${P}/doctor/prescriptions`, { token: doctor1.token, body });
    return r.status === 201 || r.status === 200 ? r : r.status === 404 || r.status === 409 ? undefined : r;
  }, 20_000);
  check("the doctor writes the prescription once the visit's events have arrived", made?.status === 201 && made.json?.status === 'ISSUED' && made.json?.revision === 1, `(${made?.status} ${made?.text?.slice(0, 100)})`);
  const rxId = made?.json?.id;
  check('repeating the same request is not a second prescription', (await api('POST', `${P}/doctor/prescriptions`, { token: doctor1.token, body })).status === 200);
  const second = await api('POST', `${P}/doctor/prescriptions`, { token: doctor1.token, body: { ...body, id: randomUUID() } });
  check('a visit gets one prescription: a second id is refused (409), the first is changed instead', second.status === 409 && second.json?.code === 'ALREADY_WRITTEN', `(${second.status} ${second.json?.code})`);
  check("another doctor cannot write for this doctor's visit (404)", (await api('POST', `${P}/doctor/prescriptions`, { token: doctor2.token, body: { ...body, id: randomUUID() } })).status === 404);

  const mine = await api('GET', `${P}/prescriptions`, { token: patientA.token });
  const listed = (mine.json?.prescriptions ?? []).find((p: any) => p.id === rxId);
  check('the patient sees it in their list', !!listed && listed.items?.[0]?.name === 'Paracetamol' && listed.appointmentId === finishedVisitId);
  check('the patient view carries no doctor or patient id', !!listed && !/doctor|patientId/i.test(JSON.stringify(listed)));
  check('the patient opens it', (await api('GET', `${P}/prescriptions/${rxId}`, { token: patientA.token })).status === 200);
  const peek = await api('GET', `${P}/prescriptions/${rxId}`, { token: patientB.token });
  const none = await api('GET', `${P}/prescriptions/${randomUUID()}`, { token: patientB.token });
  check("another patient cannot read it, and cannot tell it exists (same 404 as an unknown id)", peek.status === 404 && JSON.stringify(peek.json) === JSON.stringify(none.json), `(${peek.status})`);
  check('another patient has none in their list', ((await api('GET', `${P}/prescriptions`, { token: patientB.token })).json?.prescriptions ?? []).length === 0);
  check("another doctor cannot open or change it (404)", (await api('GET', `${P}/doctor/prescriptions/${rxId}`, { token: doctor2.token })).status === 404 && (await api('PUT', `${P}/doctor/prescriptions/${rxId}`, { token: doctor2.token, body })).status === 404);

  const edited = await api('PUT', `${P}/doctor/prescriptions/${rxId}`, { token: doctor1.token, body: { ...body, items: [{ ...medicine, name: 'Ibuprofen', dose: '200 mg' }] } });
  check('the doctor changes it, and the revision counts up', edited.status === 200 && edited.json?.revision === 2 && edited.json?.items?.[0]?.name === 'Ibuprofen', `(${edited.status})`);
  check('the patient sees the change', (await api('GET', `${P}/prescriptions/${rxId}`, { token: patientA.token })).json?.revision === 2);
  const drop = await api('POST', `${P}/doctor/prescriptions/${rxId}/withdraw`, { token: doctor1.token });
  check('the doctor withdraws it', drop.status === 201 && drop.json?.status === 'WITHDRAWN', `(${drop.status})`);
  const gone = (await api('GET', `${P}/prescriptions/${rxId}`, { token: patientA.token })).json;
  check('the patient is told it was withdrawn and sees no medicines to follow', gone?.status === 'WITHDRAWN' && gone?.items?.length === 0 && gone?.diagnosis === '');
  check('the doctor still has their own record of it', ((await api('GET', `${P}/doctor/prescriptions`, { token: doctor1.token })).json?.prescriptions ?? []).some((p: any) => p.id === rxId && p.items.length === 1));
}async function main() {
  console.log(`API check ${RUN}  (identity ${IDENTITY}, scheduling ${SCHEDULING}, billing ${BILLING})`);
  try {
    admin = await loginAs(ADMIN_EMAIL, DEV_PASSWORD);
    patientA = await register('a');
    patientB = await register('b');
    doctor1 = await makeDoctor(admin, '1', 50_000);
    doctor2 = await makeDoctor(admin, '2', 60_000);
  } catch (e) {
    console.error(`setup failed (is the dev stack running and seeded?): ${(e as Error).message}`);
    process.exit(2);
  }
  await guarded('health', health);
  await guarded('identity auth', identityAuth);
  await guarded('identity admin', identityAdmin);
  await guarded('identity profile', identityProfile);
  await guarded('account', account);
  await guarded('directory', directory);
  await guarded('booking', booking);
  await guarded('visit lifecycle', visitLifecycle);
  await guarded('prescriptions', prescriptions);
  await guarded('wallet', wallet);
  await guarded('assistant', assistant);
  await guarded('labs', labs);
  await guarded('content', content);
  await guarded('tokens', tokensAreChecked);
  await guarded('identity throttle', identityThrottle); // last: it makes this machine's address look suspicious for a while

  console.log(`\n${passes} passed, ${failures} failed`);
  if (failed.length) {
    console.log('\nFAILED:');
    failed.forEach((f) => console.log('  - ' + f));
  }
  process.exit(failures ? 1 : 0);
}
main();
