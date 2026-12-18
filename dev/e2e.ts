// Live end-to-end check against the RUNNING dev stack (start it first: `npm start`).
// Walks the whole booking + payment saga through the real services and the real event bus:
//   book -> Billing creates a payment (event) -> decline -> pay -> appointment CONFIRMED (event) -> cancel -> REFUNDED (event)
//   book -> three declines -> PaymentFailed (event) -> appointment EXPIRED and the slot is bookable again.
// It leaves no active bookings behind (both appointments end cancelled/expired).
import { randomUUID } from 'node:crypto';
import { DEV_PASSWORD } from './seed';

const IDENTITY = 'http://127.0.0.1:3002';
const SCHEDULING = 'http://127.0.0.1:3001';
const BILLING = 'http://127.0.0.1:3003';

let failures = 0;
const step = (name: string, ok: boolean, detail = '') => {
  console.log(`${ok ? 'PASS' : 'FAIL'}  ${name}${detail ? '  ' + detail : ''}`);
  if (!ok) failures++;
};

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
  return { status: res.status, json };
}

async function until<T>(label: string, fn: () => Promise<T | undefined>, ms = 15_000): Promise<{ value: T; tookMs: number }> {
  const start = Date.now();
  while (Date.now() - start < ms) {
    const v = await fn();
    if (v !== undefined) return { value: v, tookMs: Date.now() - start };
    await new Promise((r) => setTimeout(r, 150));
  }
  throw new Error(`timed out waiting for: ${label}`);
}

async function main() {
  const login = await api('POST', `${IDENTITY}/v1/auth/login`, undefined, { email: 'patient@careconnect.test', password: DEV_PASSWORD });
  if (login.status !== 200) throw new Error(`login failed (${login.status}); is the dev stack running and seeded?`);
  const token: string = login.json.accessToken;

  const doctors = (await api('GET', `${SCHEDULING}/v1/doctors`, token)).json.doctors;
  const doctor = doctors.find((d: any) => d.displayName.includes('Rao')) ?? doctors[0];
  const from = new Date().toISOString().slice(0, 10);
  const slots: { startAt: string }[] = (await api('GET', `${SCHEDULING}/v1/doctors/${doctor.doctorId}/slots?from=${from}&days=14`, token)).json.slots;
  // 2+ days out (so a confirmed visit can still be cancelled by the patient) and from the end of the list (away from manual testing).
  const far = slots.filter((s) => Date.parse(s.startAt) > Date.now() + 48 * 3600_000);
  if (far.length < 2) throw new Error('not enough future slots; run the seed');
  const [slotA, slotB] = [far[far.length - 1], far[far.length - 2]];

  const book = (slot: { startAt: string }) =>
    api('POST', `${SCHEDULING}/v1/appointments`, token, { doctorId: doctor.doctorId, startAt: slot.startAt }, { 'idempotency-key': randomUUID() });
  const appointment = async (id: string) => (await api('GET', `${SCHEDULING}/v1/appointments/mine`, token)).json.appointments.find((a: any) => a.id === id);
  const payment = async (id: string) => {
    const r = await api('GET', `${BILLING}/v1/payments/by-appointment/${id}`, token);
    return r.status === 200 ? r.json : undefined;
  };
  const pay = (id: string, simulate: string) => api('POST', `${BILLING}/v1/payments/by-appointment/${id}/pay`, token, { simulate });

  // ---- Saga 1: happy path with a declined card first, then cancel + refund
  const b1 = await book(slotA);
  step('book a slot', b1.status === 201 && b1.json.status === 'HELD', `(${b1.status})`);
  const id1 = b1.json.id;

  const created = await until('payment created from AppointmentHeld event', async () => (await payment(id1)) ?? undefined);
  step('Billing created the payment from the event', created.value.status === 'PENDING' && created.value.amountMinor === doctor.feeMinor, `after ${created.tookMs} ms`);

  const declined = await pay(id1, 'decline');
  step('a declined card keeps the hold and reports attempts left', declined.status === 402 && declined.json.code === 'PAYMENT_DECLINED' && declined.json.attemptsLeft === 2);
  step('appointment is still HELD after a decline', (await appointment(id1)).status === 'HELD');

  const paid = await pay(id1, 'success');
  step('second attempt succeeds', paid.status === 200 && paid.json.status === 'SUCCEEDED');
  const again = await pay(id1, 'success');
  step('paying again is a harmless no-op', again.status === 200 && again.json.attempts === 2);

  const confirmed = await until('appointment CONFIRMED by PaymentReceived', async () => ((await appointment(id1)).status === 'CONFIRMED' ? true : undefined));
  step('Scheduling confirmed the appointment from the payment event', confirmed.value, `after ${confirmed.tookMs} ms`);

  const cancel = await api('POST', `${SCHEDULING}/v1/appointments/${id1}/cancel`, token);
  step('patient cancels the confirmed visit (>= 2 h ahead)', cancel.status === 201 && cancel.json.status === 'CANCELLED', `(${cancel.status})`);
  const refunded = await until('payment REFUNDED', async () => ((await payment(id1)).status === 'REFUNDED' ? true : undefined));
  step('Billing refunded in full from the cancellation event', refunded.value, `after ${refunded.tookMs} ms`);

  // ---- Saga 2: card keeps failing -> slot released
  const b2 = await book(slotB);
  step('book a second slot', b2.status === 201);
  const id2 = b2.json.id;
  await until('second payment created', async () => (await payment(id2)) ?? undefined);
  const codes: string[] = [];
  for (let i = 0; i < 3; i++) codes.push((await pay(id2, 'decline')).json.code);
  step('three declines: DECLINED, DECLINED, FAILED', codes.join(',') === 'PAYMENT_DECLINED,PAYMENT_DECLINED,PAYMENT_FAILED', codes.join(','));
  const expired = await until('appointment EXPIRED by PaymentFailed', async () => ((await appointment(id2)).status === 'EXPIRED' ? true : undefined));
  step('Scheduling released the hold from the PaymentFailed event', expired.value, `after ${expired.tookMs} ms`);
  const slotsAfter: { startAt: string }[] = (await api('GET', `${SCHEDULING}/v1/doctors/${doctor.doctorId}/slots?from=${from}&days=14`, token)).json.slots;
  step('the slot is offered again', slotsAfter.some((s) => s.startAt === slotB.startAt));
  step('a failed payment can never be paid later', (await pay(id2, 'success')).json.code === 'NOT_PAYABLE');

  console.log(failures === 0 ? '\nALL STEPS PASSED' : `\n${failures} STEP(S) FAILED`);
  process.exit(failures === 0 ? 0 : 1);
}

main().catch((e) => {
  console.error('E2E aborted:', e instanceof Error ? e.message : e);
  process.exit(1);
});
