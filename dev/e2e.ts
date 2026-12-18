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

  // ---- Saga 3: the wallet. Uses brand-new throwaway patients, so the seeded patient's wallet is never touched.
  const newPatient = async (label: string) => {
    const r = await api('POST', `${IDENTITY}/v1/auth/register`, undefined, {
      name: `Wallet E2E ${label}`,
      email: `wallet-e2e-${randomUUID().slice(0, 8)}@careconnect.test`,
      password: DEV_PASSWORD,
    });
    if (r.status !== 201 && r.status !== 200) throw new Error(`register failed (${r.status})`);
    return r.json.accessToken as string;
  };
  const wallet = async (t: string) => (await api('GET', `${BILLING}/v1/wallet`, t)).json;
  const topUp = (t: string, topupId: string, amountMinor: number, simulate?: string) =>
    api('POST', `${BILLING}/v1/wallet/topups`, t, { topupId, amountMinor, ...(simulate ? { simulate } : {}) });
  const bookFor = (t: string, slot: { startAt: string }) =>
    api('POST', `${SCHEDULING}/v1/appointments`, t, { doctorId: doctor.doctorId, startAt: slot.startAt }, { 'idempotency-key': randomUUID() });
  const paymentFor = async (t: string, id: string) => {
    const r = await api('GET', `${BILLING}/v1/payments/by-appointment/${id}`, t);
    return r.status === 200 ? r.json : undefined;
  };
  const apptFor = async (t: string, id: string) => (await api('GET', `${SCHEDULING}/v1/appointments/mine`, t)).json.appointments.find((a: any) => a.id === id);
  const fee: number = doctor.feeMinor;

  const w1 = await newPatient('A');
  const w0 = await wallet(w1);
  step('a new wallet is empty, in test mode, with its limits', w0.balanceMinor === 0 && w0.sandbox === true && w0.entries.length === 0 && w0.limits.minTopupMinor === 10_000);

  step('a top-up below the minimum is refused', (await topUp(w1, randomUUID(), 5_000)).status === 400);
  const tid = randomUUID();
  const t1 = await topUp(w1, tid, 100_000);
  step('top up ₹1,000', t1.status < 300 && t1.json.balanceMinor === 100_000, `(${t1.status})`);
  const t2 = await topUp(w1, tid, 100_000);
  step('the same top-up id again adds nothing (no double credit)', t2.status < 300 && t2.json.balanceMinor === 100_000 && t2.json.entries.length === 1);
  const t3 = await topUp(w1, randomUUID(), 20_000, 'decline');
  step('a declined test card adds nothing', t3.status === 402 && t3.json.code === 'PAYMENT_DECLINED' && (await wallet(w1)).balanceMinor === 100_000);

  const bw = await bookFor(w1, far[far.length - 3]);
  step('book a visit with the wallet user', bw.status === 201, `(${bw.status})`);
  const idw = bw.json.id;
  await until('wallet user payment created', async () => (await paymentFor(w1, idw)) ?? undefined);
  const wp = await api('POST', `${BILLING}/v1/payments/by-appointment/${idw}/pay-with-wallet`, w1);
  step('pay the visit from the wallet', wp.status === 200 && wp.json.status === 'SUCCEEDED' && wp.json.method === 'wallet', `(${wp.status})`);
  step('the fee left the wallet, once', (await wallet(w1)).balanceMinor === 100_000 - fee);
  const wp2 = await api('POST', `${BILLING}/v1/payments/by-appointment/${idw}/pay-with-wallet`, w1);
  step('paying again is a harmless no-op', wp2.status === 200 && (await wallet(w1)).balanceMinor === 100_000 - fee);
  const wc = await until('wallet-paid appointment CONFIRMED', async () => ((await apptFor(w1, idw)).status === 'CONFIRMED' ? true : undefined));
  step('Scheduling confirmed it from the payment event', wc.value, `after ${wc.tookMs} ms`);

  const wcancel = await api('POST', `${SCHEDULING}/v1/appointments/${idw}/cancel`, w1);
  step('cancel the wallet-paid visit', wcancel.status === 201 && wcancel.json.status === 'CANCELLED');
  await until('wallet payment REFUNDED', async () => ((await paymentFor(w1, idw)).status === 'REFUNDED' ? true : undefined));
  const afterRefund = await wallet(w1);
  step('the refund went back to the wallet, not to a card', afterRefund.balanceMinor === 100_000 && afterRefund.entries[0].kind === 'REFUND', `balance ${afterRefund.balanceMinor}`);
  step('history is newest first: refund, payment, top-up', afterRefund.entries.map((e: any) => e.kind).join(',') === 'REFUND,PAYMENT,TOPUP');

  const w2 = await newPatient('B');
  const bi = await bookFor(w2, far[far.length - 4]);
  step('book a visit for a user with an empty wallet', bi.status === 201, `(${bi.status})`);
  const idi = bi.json.id;
  await until('second wallet user payment created', async () => (await paymentFor(w2, idi)) ?? undefined);
  const wi = await api('POST', `${BILLING}/v1/payments/by-appointment/${idi}/pay-with-wallet`, w2);
  step('an empty wallet cannot pay: INSUFFICIENT_BALANCE with the shortfall', wi.status === 402 && wi.json.code === 'INSUFFICIENT_BALANCE' && wi.json.shortfallMinor === fee && wi.json.balanceMinor === 0);
  step('the visit is still held and unpaid', (await paymentFor(w2, idi)).status === 'PENDING' && (await apptFor(w2, idi)).status === 'HELD');
  const w1on2 = await api('GET', `${BILLING}/v1/wallet`, w2);
  step('wallets are private: the other user sees only their own', w1on2.json.balanceMinor === 0 && w1on2.json.entries.length === 0);
  await api('POST', `${SCHEDULING}/v1/appointments/${idi}/cancel`, w2);

  console.log(failures === 0 ? '\nALL STEPS PASSED' : `\n${failures} STEP(S) FAILED`);
  process.exit(failures === 0 ? 0 : 1);
}

main().catch((e) => {
  console.error('E2E aborted:', e instanceof Error ? e.message : e);
  process.exit(1);
});
