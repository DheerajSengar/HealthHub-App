// DEV ONLY: plays one doctor's visit so there is a prescription to look at in the app.
//
// The patient app turns doctors away (it is for patients), so this script is the "doctor's side" for now:
//   a demo patient books the next free slot of a demo doctor, pays in the sandbox (no real money), the doctor starts the
//   visit, writes a prescription and completes the visit. Then open the app: Profile > My prescriptions.
//
// Run with the dev stack up (`npm start`):   npm run demo:prescription
//   or for another seeded patient:             npm run demo:prescription -- someone@careconnect.test
//
// The demo doctor "Dr. Demo Anytime" (dr.demo@careconnect.test) is created the first time and is available around the
// clock in 5-minute slots, so a visit can start right away. They also show up in the doctor list in the app.
import { randomUUID } from 'node:crypto';
import { ADMIN_EMAIL, DEV_PASSWORD } from './seed';

const IDENTITY = 'http://127.0.0.1:3002';
const SCHEDULING = 'http://127.0.0.1:3001';
const BILLING = 'http://127.0.0.1:3003';
const PRESCRIPTIONS = 'http://127.0.0.1:3007';
const DOCTOR_EMAIL = 'dr.demo@careconnect.test';

async function api(method: string, url: string, token?: string, body?: unknown, headers: Record<string, string> = {}) {
  const res = await fetch(url, {
    method,
    headers: { 'content-type': 'application/json', ...(token ? { authorization: `Bearer ${token}` } : {}), ...headers },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await res.text();
  let json: any = null;
  try {
    json = text ? JSON.parse(text) : null;
  } catch {
    /* not json */
  }
  return { status: res.status, json, text };
}

async function until<T>(label: string, fn: () => Promise<T | undefined>, ms = 20_000): Promise<T> {
  const start = Date.now();
  while (Date.now() - start < ms) {
    const v = await fn();
    if (v !== undefined) return v;
    await new Promise((r) => setTimeout(r, 200));
  }
  throw new Error(`timed out waiting for: ${label}`);
}

async function login(email: string) {
  const r = await api('POST', `${IDENTITY}/v1/auth/login`, undefined, { email, password: DEV_PASSWORD });
  if (r.status !== 200) throw new Error(`login ${email} failed (${r.status}); is the dev stack running and seeded?`);
  return { id: r.json.user.id as string, token: r.json.accessToken as string };
}

async function main() {
  const patientEmail = process.argv[2] ?? 'patient@careconnect.test';
  if (!patientEmail.endsWith('@careconnect.test')) throw new Error('Only @careconnect.test demo accounts are used here.');

  const admin = await login(ADMIN_EMAIL);
  const created = await api('POST', `${IDENTITY}/v1/admin/users`, admin.token, { email: DOCTOR_EMAIL, password: DEV_PASSWORD, name: 'Dr. Demo Anytime', roles: ['doctor'] });
  if (created.status !== 201 && created.status !== 409) throw new Error(`could not create the demo doctor (${created.status} ${created.text.slice(0, 120)})`);
  const doctor = await login(DOCTOR_EMAIL);
  const rules = [0, 1, 2, 3, 4, 5, 6].map((weekday) => ({ weekday, startMinute: 0, endMinute: 1440, slotMinutes: 5 }));
  const avail = await api('PUT', `${SCHEDULING}/v1/doctors/me/availability`, doctor.token, { displayName: 'Dr. Demo Anytime', specialty: 'General medicine', feeMinor: 30_000, tzOffsetMin: 0, rules });
  if (avail.status !== 200) throw new Error(`could not set the demo doctor's hours (${avail.status})`);

  const patient = await login(patientEmail);
  const from = new Date().toISOString().slice(0, 10);
  const slots: { startAt: string }[] = (await api('GET', `${SCHEDULING}/v1/doctors/${doctor.id}/slots?from=${from}&days=2`, patient.token)).json.slots;
  const slot = slots[0];
  if (!slot) throw new Error('the demo doctor has no free slot');
  console.log(`Booking ${patientEmail} with Dr. Demo Anytime at ${slot.startAt} ...`);
  const booked = await api('POST', `${SCHEDULING}/v1/appointments`, patient.token, { doctorId: doctor.id, startAt: slot.startAt }, { 'idempotency-key': randomUUID() });
  if (booked.status !== 201) throw new Error(`booking failed (${booked.status} ${booked.text.slice(0, 160)})`);
  const visit: string = booked.json.id;

  await until('Billing to create the payment', async () => ((await api('GET', `${BILLING}/v1/payments/by-appointment/${visit}`, patient.token)).status === 200 ? true : undefined));
  const paid = await api('POST', `${BILLING}/v1/payments/by-appointment/${visit}/pay`, patient.token, {});
  if (paid.status !== 200) throw new Error(`the sandbox payment failed (${paid.status})`);
  await until('the visit to be confirmed', async () => {
    const mine = (await api('GET', `${SCHEDULING}/v1/appointments/mine`, patient.token)).json.appointments as { id: string; status: string }[];
    return mine.find((a) => a.id === visit)?.status === 'CONFIRMED' ? true : undefined;
  });

  const started = await api('POST', `${SCHEDULING}/v1/appointments/${visit}/start`, doctor.token);
  if (started.status !== 201) throw new Error(`the doctor could not start the visit (${started.status} ${started.text.slice(0, 160)})`);

  // Scheduling announces the start on the bus; Prescriptions learns of the visit from there.
  const body = {
    id: randomUUID(),
    appointmentId: visit,
    diagnosis: 'Viral fever with a runny nose (a made-up demo prescription)',
    items: [
      { name: 'Paracetamol', dose: '500 mg', timesOfDay: ['morning', 'night'], days: 5, instructions: 'After food' },
      { name: 'Cetirizine', dose: '10 mg', timesOfDay: ['night'], days: 5, instructions: 'May cause drowsiness' },
      { name: 'Vitamin C', dose: '1 tablet', timesOfDay: ['morning'], days: 14, instructions: '' },
      { name: 'ORS sachet', dose: '1 sachet in a glass of water', timesOfDay: [], days: null, instructions: 'Only if you feel weak or have loose motions' },
    ],
    advice: 'Rest, drink plenty of water and eat light food. Come back if the fever lasts more than 3 days.',
    followUpDays: 5,
  };
  const written = await until('Prescriptions to learn about the visit', async () => {
    const r = await api('POST', `${PRESCRIPTIONS}/v1/doctor/prescriptions`, doctor.token, body);
    return r.status === 201 || r.status === 200 ? r : r.status === 404 || r.status === 409 ? undefined : r;
  });
  if (written.status !== 201 && written.status !== 200) throw new Error(`writing the prescription failed (${written.status} ${written.text.slice(0, 160)})`);

  const done = await api('POST', `${SCHEDULING}/v1/appointments/${visit}/complete`, doctor.token);
  if (done.status !== 201) throw new Error(`the doctor could not complete the visit (${done.status})`);

  console.log(`\nDone. ${patientEmail} now has a completed visit with a prescription of ${body.items.length} medicines.`);
  console.log('Open the app: Profile > My prescriptions (or the bell). Sign in with the dev password if this is the demo patient.');
}

main().catch((e) => {
  console.error('Demo aborted:', e instanceof Error ? e.message : e);
  process.exit(1);
});
