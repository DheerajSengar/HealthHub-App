// Adds demo doctors with working hours to a hosted deployment, so the app has someone to book.
//   node infra/seed-render.js
// Reads the admin and doctor passwords from infra/.env.render. Safe to run again.
// IDENTITY_URL and SCHEDULING_URL override the addresses in render.yaml.
const { readFileSync } = require('node:fs');
const { join } = require('node:path');

const secrets = Object.fromEntries(
  readFileSync(join(__dirname, '.env.render'), 'utf8')
    .split(/\r?\n/)
    .filter((l) => l && !l.startsWith('#'))
    .map((l) => [l.slice(0, l.indexOf('=')), l.slice(l.indexOf('=') + 1)]),
);
const IDENTITY = process.env.IDENTITY_URL ?? 'https://healthhub-identity-7k2q-jgr6.onrender.com';
const SCHEDULING = process.env.SCHEDULING_URL ?? 'https://healthhub-scheduling-7k2q-jgr6.onrender.com';

const DOCTORS = [
  { email: 'dr.rao@healthhub.demo', name: 'Dr. Asha Rao', specialty: 'General Medicine', feeMinor: 50000 },
  { email: 'dr.shah@healthhub.demo', name: 'Dr. Vikram Shah', specialty: 'Cardiology', feeMinor: 80000 },
  { email: 'dr.iyer@healthhub.demo', name: 'Dr. Meera Iyer', specialty: 'Dermatology', feeMinor: 60000 },
];
// Mon-Sat, 10:00-13:00 and 16:00-18:00 in 30 minute slots (IST).
const RULES = [1, 2, 3, 4, 5, 6].flatMap((weekday) => [
  { weekday, startMinute: 600, endMinute: 780, slotMinutes: 30 },
  { weekday, startMinute: 960, endMinute: 1080, slotMinutes: 30 },
]);

async function call(base, method, path, body, token) {
  const res = await fetch(base + path, {
    method,
    headers: { 'content-type': 'application/json', ...(token ? { authorization: `Bearer ${token}` } : {}) },
    body: body === undefined ? undefined : JSON.stringify(body),
    signal: AbortSignal.timeout(120_000), // a sleeping free service takes about a minute to wake
  });
  return { status: res.status, json: await res.json().catch(() => undefined) };
}

async function login(email, password) {
  const r = await call(IDENTITY, 'POST', '/v1/auth/login', { email, password });
  if (r.status !== 200) throw new Error(`sign-in failed for ${email}: ${r.status}`);
  return r.json.accessToken;
}

async function main() {
  for (const base of [IDENTITY, SCHEDULING]) {
    const r = await call(base, 'GET', '/readyz');
    if (r.status !== 200) throw new Error(`${base} is not ready: ${r.status}`);
  }
  const admin = await login(secrets.ADMIN_EMAIL, secrets.ADMIN_PASSWORD);
  for (const d of DOCTORS) {
    const created = await call(IDENTITY, 'POST', '/v1/admin/users', { email: d.email, password: secrets.DEMO_PASSWORD, name: d.name, roles: ['doctor'] }, admin);
    if (created.status !== 201 && created.status !== 409) throw new Error(`create ${d.email}: ${created.status}`);
    const token = await login(d.email, secrets.DEMO_PASSWORD);
    const set = await call(SCHEDULING, 'PUT', '/v1/doctors/me/availability', { displayName: d.name, specialty: d.specialty, feeMinor: d.feeMinor, tzOffsetMin: 330, rules: RULES }, token);
    if (set.status !== 200) throw new Error(`hours for ${d.email}: ${set.status}`);
    console.log(`ready: ${d.name}`);
  }
}

main().catch((e) => {
  console.error(e.message);
  process.exit(1);
});
