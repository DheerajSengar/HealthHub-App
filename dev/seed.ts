// DEV ONLY. Creates demo accounts with a well-known password; refuses to run against anything but localhost.
export const DEV_PASSWORD = 'DevOnly!Passw0rd';
export const ADMIN_EMAIL = 'admin@careconnect.test';
/** An account with BOTH roles: the patient app only lets patients in, so this is how to try Profile > Manage home content. */
export const MANAGER_EMAIL = 'manager@careconnect.test';
/** A doctor who can also sign in to the app (doctor + patient): Profile > Lab desk, to mark samples taken and enter lab results. */
export const LAB_DOCTOR_EMAIL = 'labdoctor@careconnect.test';

const IDENTITY = process.env.IDENTITY_URL ?? 'http://127.0.0.1:3002';
const SCHEDULING = process.env.SCHEDULING_URL ?? 'http://127.0.0.1:3001';

const DOCTORS = [
  { email: 'dr.rao@careconnect.test', name: 'Dr. Asha Rao', specialty: 'General Medicine', feeMinor: 50000 },
  { email: 'dr.shah@careconnect.test', name: 'Dr. Vikram Shah', specialty: 'Cardiology', feeMinor: 80000 },
  { email: 'dr.iyer@careconnect.test', name: 'Dr. Meera Iyer', specialty: 'Dermatology', feeMinor: 60000 },
];
const PATIENT = { email: 'patient@careconnect.test', name: 'Demo Patient' };

// Mon-Sat, 10:00-13:00 and 16:00-18:00 in 30 minute slots (IST, UTC+5:30).
const RULES = [1, 2, 3, 4, 5, 6].flatMap((weekday) => [
  { weekday, startMinute: 600, endMinute: 780, slotMinutes: 30 },
  { weekday, startMinute: 960, endMinute: 1080, slotMinutes: 30 },
]);

function assertLocal(url: string) {
  const host = new URL(url).hostname;
  if (!['127.0.0.1', 'localhost', '::1'].includes(host)) throw new Error(`Refusing to seed non-local host: ${host}`);
}

async function call(base: string, method: string, path: string, body?: unknown, token?: string) {
  const res = await fetch(base + path, {
    method,
    headers: { 'content-type': 'application/json', ...(token ? { authorization: `Bearer ${token}` } : {}) },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await res.text();
  return { status: res.status, json: text ? safeJson(text) : undefined };
}
const safeJson = (t: string) => {
  try {
    return JSON.parse(t);
  } catch {
    return t;
  }
};

async function login(email: string): Promise<string> {
  const r = await call(IDENTITY, 'POST', '/v1/auth/login', { email, password: DEV_PASSWORD });
  if (r.status !== 200) throw new Error(`login failed for ${email}: ${r.status}`);
  return r.json.accessToken;
}

export async function seed(): Promise<void> {
  assertLocal(IDENTITY);
  assertLocal(SCHEDULING);

  const admin = await login(ADMIN_EMAIL);
  for (const d of DOCTORS) {
    const created = await call(IDENTITY, 'POST', '/v1/admin/users', { email: d.email, password: DEV_PASSWORD, name: d.name, roles: ['doctor'] }, admin);
    if (created.status !== 201 && created.status !== 409) throw new Error(`create ${d.email}: ${created.status} ${JSON.stringify(created.json)}`);
    const token = await login(d.email);
    const set = await call(SCHEDULING, 'PUT', '/v1/doctors/me/availability', {
      displayName: d.name,
      specialty: d.specialty,
      feeMinor: d.feeMinor,
      tzOffsetMin: 330,
      rules: RULES,
    }, token);
    if (set.status !== 200) throw new Error(`availability ${d.email}: ${set.status} ${JSON.stringify(set.json)}`);
  }
  const mgr = await call(IDENTITY, 'POST', '/v1/admin/users', { email: MANAGER_EMAIL, password: DEV_PASSWORD, name: 'Clinic Manager', roles: ['admin', 'patient'] }, admin);
  if (mgr.status !== 201 && mgr.status !== 409) throw new Error(`create ${MANAGER_EMAIL}: ${mgr.status} ${JSON.stringify(mgr.json)}`);
  const lab = await call(IDENTITY, 'POST', '/v1/admin/users', { email: LAB_DOCTOR_EMAIL, password: DEV_PASSWORD, name: 'Dr. Kavita Menon', roles: ['doctor', 'patient'] }, admin);
  if (lab.status !== 201 && lab.status !== 409) throw new Error(`create ${LAB_DOCTOR_EMAIL}: ${lab.status} ${JSON.stringify(lab.json)}`);
  const reg = await call(IDENTITY, 'POST', '/v1/auth/register', { email: PATIENT.email, password: DEV_PASSWORD, name: PATIENT.name });
  if (reg.status !== 201 && reg.status !== 409) throw new Error(`register patient: ${reg.status}`);
  console.log(`[seed] ${DOCTORS.length} doctors with availability, 1 patient, 1 clinic manager (admin + patient) and 1 lab doctor (doctor + patient) ready`);
}

if (require.main === module) {
  seed().catch((e) => {
    console.error(e);
    process.exit(1);
  });
}
