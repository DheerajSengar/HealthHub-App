import { createHash, randomUUID } from 'node:crypto';
import * as catalog from './catalog';
import { OrderDoc, OrderStatus, PatientSnapshot, ResultRow, col } from './infra';

export class LabError extends Error {
  constructor(public readonly status: number, public readonly code: string, message: string) {
    super(message);
  }
}

// ---------------------------------------------------------------- settings
/** How the lab works: the person books a test and a time, comes to the centre and gives the sample, and a doctor enters the results,
 *  which then appear in the person's own app. Nothing is invented and nobody comes to the house. */
const LEAD_MS = 60 * 60_000; // a booking needs at least an hour's notice
const IST_MS = 330 * 60_000; // India has one time zone, UTC+5:30, no daylight saving
const SLOT_MINUTES = 30;
const FIRST_SLOT_MIN = 8 * 60; // the centre opens at 08:00 and the last visit starts at 17:30 (local time)
const LAST_SLOT_MIN = 17 * 60 + 30;
const DAYS_AHEAD = 7;
const MAX_ITEMS = 10;

export const SLOT_CAPACITY = Math.max(1, Number(process.env.LAB_SLOT_CAPACITY ?? 3));

/** Booking is on only when the lab is switched on. LAB_DEMO=1 is the older name for the same switch, development only. */
export const labsOn = () => process.env.LAB_ENABLED === '1' || (process.env.LAB_DEMO === '1' && process.env.NODE_ENV !== 'production');
export const centre = () => ({
  name: process.env.LAB_CENTRE_NAME?.trim() || 'Health Hub Lab',
  address: process.env.LAB_CENTRE_ADDRESS?.trim() || 'Lab centre address not set yet (LAB_CENTRE_ADDRESS)',
  hours: 'Open every day, 8:00 AM to 6:00 PM',
});
const openLimit = () => Number(process.env.OPEN_ORDERS_PER_PERSON ?? 5);
const hourLimit = () => Number(process.env.ORDERS_PER_HOUR ?? 10);

const OPEN: OrderStatus[] = ['BOOKED', 'COLLECTOR_ASSIGNED', 'SAMPLE_COLLECTED', 'PROCESSING'];
const NOT_YET_COLLECTED: OrderStatus[] = ['BOOKED', 'COLLECTOR_ASSIGNED'];
const COLLECTED: OrderStatus[] = ['SAMPLE_COLLECTED', 'PROCESSING'];

/** Orders made under the old home-collection design show as the nearest current step. */
const current = (s: OrderStatus): OrderStatus => (s === 'COLLECTOR_ASSIGNED' ? 'BOOKED' : s === 'PROCESSING' ? 'SAMPLE_COLLECTED' : s);

// ---------------------------------------------------------------- slots
export interface Slot {
  startAt: string;
  endAt: string;
  left: number;
}

function windows(now: number): { start: number; end: number }[] {
  const dayStart = Math.floor((now + IST_MS) / 86_400_000) * 86_400_000 - IST_MS;
  const out: { start: number; end: number }[] = [];
  for (let d = 0; d < DAYS_AHEAD; d++) {
    for (let m = FIRST_SLOT_MIN; m <= LAST_SLOT_MIN; m += SLOT_MINUTES) {
      const start = dayStart + d * 86_400_000 + m * 60_000;
      if (start >= now + LEAD_MS) out.push({ start, end: start + SLOT_MINUTES * 60_000 });
    }
  }
  return out;
}

export async function slots(now = Date.now()): Promise<Slot[]> {
  const ws = windows(now);
  const taken = new Map((await col.slots().find({ _id: { $in: ws.map((w) => new Date(w.start).toISOString()) } }).toArray()).map((s) => [s._id, s.taken]));
  return ws.map((w) => {
    const startAt = new Date(w.start).toISOString();
    return { startAt, endAt: new Date(w.end).toISOString(), left: Math.max(0, SLOT_CAPACITY - (taken.get(startAt) ?? 0)) };
  });
}

const isDuplicateKey = (e: unknown) => typeof e === 'object' && e !== null && (e as { code?: number }).code === 11000;

/** One atomic step: a time can never hold more than SLOT_CAPACITY visits, however many people book at once. */
async function reserve(startIso: string): Promise<boolean> {
  try {
    return !!(await col.slots().findOneAndUpdate({ _id: startIso, taken: { $lt: SLOT_CAPACITY } }, { $inc: { taken: 1 } }, { upsert: true, returnDocument: 'after' }));
  } catch (e) {
    if (isDuplicateKey(e)) return false; // the time exists and is full: the upsert tried to create it again
    throw e;
  }
}
const release = (startIso: string) => col.slots().updateOne({ _id: startIso, taken: { $gt: 0 } }, { $inc: { taken: -1 } });

// ---------------------------------------------------------------- validation
const bad = (message: string) => new LabError(400, 'VALIDATION', message);
const text = (v: unknown, field: string, min: number, max: number): string => {
  if (typeof v !== 'string') throw bad(`${field} is required`);
  const t = v.trim().replace(/\s+/g, ' ');
  if (t.length < min || t.length > max) throw bad(`${field} must be ${min} to ${max} characters`);
  return t;
};
const optionalText = (v: unknown, field: string, max: number): string | undefined => {
  if (v === undefined || v === null || v === '') return undefined;
  return text(v, field, 1, max);
};

function parsePatient(v: unknown): PatientSnapshot {
  if (typeof v !== 'object' || v === null) throw bad('patient is required');
  const o = v as Record<string, unknown>;
  const out: PatientSnapshot = { name: text(o.name, 'patient name', 2, 60) };
  const memberId = optionalText(o.memberId, 'memberId', 64);
  if (memberId) out.memberId = memberId;
  const relation = optionalText(o.relation, 'relation', 20);
  if (relation) out.relation = relation;
  if (o.gender !== undefined && o.gender !== null) {
    if (o.gender !== 'male' && o.gender !== 'female' && o.gender !== 'other') throw bad('gender must be male, female or other');
    out.gender = o.gender;
  }
  if (o.birthYear !== undefined && o.birthYear !== null) {
    if (!Number.isInteger(o.birthYear) || (o.birthYear as number) < 1900 || (o.birthYear as number) > new Date().getFullYear()) throw bad('birthYear is not valid');
    out.birthYear = o.birthYear as number;
  }
  return out;
}

function parseItems(v: unknown) {
  if (!Array.isArray(v) || v.length < 1 || v.length > MAX_ITEMS) throw bad(`choose 1 to ${MAX_ITEMS} tests or packages`);
  const items = v.map((id) => {
    const item = typeof id === 'string' ? catalog.find(id) : undefined;
    if (!item) throw new LabError(400, 'UNKNOWN_ITEM', 'One of the chosen tests is not available.');
    return item;
  });
  const seen = new Map<string, string>();
  for (const item of items) {
    for (const t of catalog.testsOf(item)) {
      if (seen.has(t.id)) throw new LabError(400, 'DUPLICATE_TEST', `${t.name} is chosen twice (it is part of ${seen.get(t.id)} and ${item.name}).`);
      seen.set(t.id, item.name);
    }
  }
  return items;
}

const isId = (v: unknown): v is string => typeof v === 'string' && /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(v);
const refOf = (o: OrderDoc) => o.id.slice(0, 8).toUpperCase(); // what the person shows at the desk

// ---------------------------------------------------------------- views
export function view(o: OrderDoc) {
  const c = centre();
  return {
    id: o.id,
    ref: refOf(o),
    status: current(o.status),
    items: o.items,
    totalMinor: o.totalMinor,
    currency: o.currency,
    patient: o.patient,
    slotStart: o.slotStart.toISOString(),
    slotEnd: o.slotEnd.toISOString(),
    centre: { name: c.name, address: c.address, hours: c.hours },
    payment: { method: 'pay_at_centre', status: o.paymentStatus },
    timeline: o.history.filter((h) => h.status === current(h.status)).map((h) => ({ status: h.status, at: h.at.toISOString() })),
    reportReady: o.status === 'REPORT_READY',
    createdAt: o.createdAt.toISOString(),
  };
}

// ---------------------------------------------------------------- booking (the person)
export async function book(userId: string, body: Record<string, unknown>): Promise<{ order: ReturnType<typeof view>; created: boolean }> {
  if (!labsOn()) throw new LabError(501, 'LAB_NOT_CONFIGURED', 'Lab tests are not available yet.');
  if (!isId(body?.orderId)) throw bad('orderId must be a UUID');
  const items = parseItems(body.items);
  const patient = parsePatient(body.patient);
  const slotIso = typeof body.slotStart === 'string' ? body.slotStart : '';
  const slotDate = new Date(slotIso);
  if (Number.isNaN(slotDate.getTime())) throw bad('slotStart is required');
  const slotKey = slotDate.toISOString();

  const _id = `${userId}:${body.orderId.toLowerCase()}`;
  const fingerprint = createHash('sha256')
    .update(JSON.stringify({ i: items.map((i) => i.id).sort(), patient, s: slotKey }))
    .digest('hex');

  const existing = await col.orders().findOne({ _id });
  if (existing) {
    if (existing.fingerprint !== fingerprint) throw new LabError(422, 'IDEMPOTENCY_CONFLICT', 'That order id was already used for a different booking.');
    return { order: view(existing), created: false };
  }

  const now = Date.now();
  const window = windows(now).find((w) => new Date(w.start).toISOString() === slotKey);
  if (!window) throw new LabError(409, 'SLOT_INVALID', 'That time is not available. Please pick another.');

  if ((await col.orders().countDocuments({ userId, status: { $in: OPEN } })) >= openLimit()) {
    throw new LabError(409, 'TOO_MANY_OPEN', `You can have ${openLimit()} lab bookings in progress at a time.`);
  }
  if ((await col.orders().countDocuments({ userId, createdAt: { $gt: new Date(now - 3600_000) } })) >= hourLimit()) {
    throw new LabError(429, 'RATE_LIMITED', 'Too many bookings. Please wait a little and try again.');
  }

  // The price is worked out here, from the catalogue: nothing the app sends can change it.
  const subtotal = items.reduce((n, i) => n + i.priceMinor, 0);

  if (!(await reserve(slotKey))) throw new LabError(409, 'SLOT_FULL', 'That time just filled up. Please pick another.');
  const at = new Date(now);
  const doc: OrderDoc = {
    _id,
    id: body.orderId.toLowerCase(),
    deskId: randomUUID(),
    userId,
    fingerprint,
    items: items.map((i) => ({ id: i.id, kind: i.kind, name: i.name, priceMinor: i.priceMinor })),
    subtotalMinor: subtotal,
    collectionFeeMinor: 0,
    totalMinor: subtotal,
    currency: 'INR',
    patient,
    slotStart: new Date(window.start),
    slotEnd: new Date(window.end),
    status: 'BOOKED',
    paymentStatus: 'due',
    history: [{ status: 'BOOKED', at }],
    createdAt: at,
    updatedAt: at,
  };
  try {
    await col.orders().insertOne(doc);
  } catch (e) {
    await release(slotKey); // nothing was booked: give the place back
    if (isDuplicateKey(e)) {
      // The same booking arrived twice at once: the other one won.
      const won = await col.orders().findOne({ _id });
      if (won && won.fingerprint === fingerprint) return { order: view(won), created: false };
      throw new LabError(422, 'IDEMPOTENCY_CONFLICT', 'That order id was already used for a different booking.');
    }
    throw e;
  }
  return { order: view(doc), created: true };
}

export async function list(userId: string) {
  return (await col.orders().find({ userId }).sort({ createdAt: -1 }).limit(50).toArray()).map(view);
}

async function mine(userId: string, id: string): Promise<OrderDoc> {
  const o = isId(id) ? await col.orders().findOne({ _id: `${userId}:${id.toLowerCase()}` }) : null;
  if (!o) throw new LabError(404, 'NOT_FOUND', 'Order not found.');
  return o;
}

export async function get(userId: string, id: string) {
  return view(await mine(userId, id));
}

export async function cancel(userId: string, id: string) {
  const o = await mine(userId, id);
  if (o.status === 'CANCELLED') return view(o); // asking twice is harmless
  if (!NOT_YET_COLLECTED.includes(o.status)) {
    throw new LabError(409, 'NOT_CANCELLABLE', 'The sample has already been taken, so this booking cannot be cancelled.');
  }
  const at = new Date();
  const done = await col.orders().findOneAndUpdate(
    { _id: o._id, status: { $in: NOT_YET_COLLECTED } },
    { $set: { status: 'CANCELLED', paymentStatus: 'void', updatedAt: at }, $push: { history: { status: 'CANCELLED', at } } },
    { returnDocument: 'after' },
  );
  if (!done) return view(await mine(userId, id)); // it moved on at the same moment: report where it is now
  await release(o.slotStart.toISOString());
  return view(done);
}

export async function report(userId: string, id: string) {
  const o = await mine(userId, id);
  if (o.status !== 'REPORT_READY' || !o.report) throw new LabError(409, 'REPORT_NOT_READY', 'The report is not ready yet.');
  return {
    orderId: o.id,
    patient: o.patient,
    generatedAt: o.report.generatedAt.toISOString(),
    reviewedBy: o.report.reviewedBy.name,
    note: o.report.note ?? null,
    demo: false,
    notice: `Results entered by ${o.report.reviewedBy.name}.`,
    results: o.report.results,
  };
}

/** The person deleted their account: their lab data goes, and any places they were holding are given back. */
export async function forgetPerson(userId: string): Promise<void> {
  const open = await col.orders().find({ userId, status: { $in: NOT_YET_COLLECTED } }, { projection: { slotStart: 1 } }).toArray();
  for (const o of open) await release(o.slotStart.toISOString());
  await col.orders().deleteMany({ userId });
}

// ---------------------------------------------------------------- the lab desk (doctors and staff)
export const flagOf = (value: number, low: number, high: number): ResultRow['flag'] => (low > 0 && value < low ? 'low' : value > high ? 'high' : 'normal');

/** The desk addresses an order by its own server-made id, never by the id the person's app chose. */
async function withDeskId(o: OrderDoc): Promise<OrderDoc> {
  if (o.deskId) return o;
  const deskId = randomUUID(); // an order made before desk ids existed
  const r = await col.orders().findOneAndUpdate({ _id: o._id, deskId: { $exists: false } }, { $set: { deskId } }, { returnDocument: 'after' });
  return r ?? (await col.orders().findOne({ _id: o._id })) ?? { ...o, deskId };
}

function deskSummary(o: OrderDoc) {
  return {
    id: o.deskId as string,
    ref: refOf(o),
    status: current(o.status),
    patient: { name: o.patient.name, relation: o.patient.relation ?? null, gender: o.patient.gender ?? null, birthYear: o.patient.birthYear ?? null },
    items: o.items.map((i) => i.name),
    slotStart: o.slotStart.toISOString(),
    slotEnd: o.slotEnd.toISOString(),
    payment: { method: 'pay_at_centre', status: o.paymentStatus, totalMinor: o.totalMinor, currency: o.currency },
    createdAt: o.createdAt.toISOString(),
  };
}

/** The values a doctor fills in: every parameter of every test in the order, with its typical range. */
function formOf(o: OrderDoc) {
  const out: { testId: string; testName: string; params: { code: string; name: string; unit: string; low: number; high: number; decimals: number }[] }[] = [];
  for (const i of o.items) {
    for (const t of catalog.testsOf(catalog.find(i.id)!)) {
      out.push({ testId: t.id, testName: t.name, params: t.params.map((p) => ({ code: p.code, name: p.name, unit: p.unit, low: p.low, high: p.high, decimals: p.decimals })) });
    }
  }
  return out;
}

export async function deskList(which: string | undefined, q: string | undefined) {
  const ready = which === 'ready';
  const needle = (q ?? '').trim().toLowerCase();
  const found = await col.orders()
    .find(ready ? { status: 'REPORT_READY' } : { status: { $in: OPEN } })
    .sort(ready ? { updatedAt: -1 } : { slotStart: 1 })
    .limit(ready ? 30 : 100)
    .toArray();
  const rows: ReturnType<typeof deskSummary>[] = [];
  for (const o of found) {
    const s = deskSummary(await withDeskId(o));
    if (!needle || s.ref.toLowerCase().startsWith(needle) || s.patient.name.toLowerCase().includes(needle)) rows.push(s);
  }
  return { orders: rows };
}

async function byDeskId(id: string): Promise<OrderDoc> {
  const o = isId(id) ? await col.orders().findOne({ deskId: id.toLowerCase() }) : null;
  if (!o) throw new LabError(404, 'NOT_FOUND', 'Order not found.');
  return o;
}

export async function deskGet(id: string) {
  const o = await byDeskId(id);
  return {
    ...deskSummary(o),
    form: formOf(o),
    report: o.status === 'REPORT_READY' && o.report ? { generatedAt: o.report.generatedAt.toISOString(), reviewedBy: o.report.reviewedBy.name, note: o.report.note ?? null, results: o.report.results } : null,
  };
}

/** The person has arrived and the sample is taken. Asking twice is harmless. */
export async function deskCollect(id: string, staffId: string) {
  const o = await byDeskId(id);
  if (o.status === 'CANCELLED') throw new LabError(409, 'CANCELLED', 'This booking was cancelled.');
  if (o.status !== 'REPORT_READY' && !COLLECTED.includes(o.status)) {
    const at = new Date();
    await col.orders().updateOne(
      { _id: o._id, status: { $in: NOT_YET_COLLECTED } },
      { $set: { status: 'SAMPLE_COLLECTED', paymentStatus: 'paid', collectedBy: staffId, updatedAt: at }, $push: { history: { status: 'SAMPLE_COLLECTED', at } } },
    );
  }
  return deskSummary(await byDeskId(id));
}

/** Checks the doctor's values against the order: every parameter exactly once, numbers only. The flags are worked out here. */
function parseResults(o: OrderDoc, v: unknown): ResultRow[] {
  if (!Array.isArray(v)) throw bad('results are required');
  const given = new Map<string, number>();
  for (const r of v) {
    if (typeof r !== 'object' || r === null) throw bad('each result needs a test, a parameter and a value');
    const x = r as Record<string, unknown>;
    const key = `${String(x.testId)}/${String(x.code)}`;
    if (given.has(key)) throw bad(`${String(x.code)} was entered twice`);
    if (typeof x.value !== 'number' || !Number.isFinite(x.value) || x.value < 0 || x.value > 10_000_000) throw bad(`the value for ${String(x.code)} must be a number from 0 up`);
    given.set(key, x.value);
  }
  const rows: ResultRow[] = [];
  for (const t of formOf(o)) {
    for (const p of t.params) {
      const key = `${t.testId}/${p.code}`;
      const raw = given.get(key);
      if (raw === undefined) throw bad(`${p.name} (${t.testName}) is missing`);
      given.delete(key);
      const f = 10 ** p.decimals;
      const value = Math.round(raw * f) / f;
      rows.push({ testId: t.testId, testName: t.testName, name: p.name, value, unit: p.unit, low: p.low, high: p.high, decimals: p.decimals, flag: flagOf(value, p.low, p.high) });
    }
  }
  if (given.size > 0) throw bad(`${[...given.keys()][0]} is not part of this order`);
  return rows;
}

/** The doctor enters the results. Once. The person's app shows them from that moment. */
export async function deskReport(id: string, staffId: string, body: Record<string, unknown>) {
  const o = await byDeskId(id);
  const doctorName = text(body.doctorName, 'doctor name', 2, 60);
  const note = optionalText(body.note, 'note', 500);
  const results = parseResults(o, body.results);
  const at = new Date();
  const done = await col.orders().findOneAndUpdate(
    { _id: o._id, status: { $in: COLLECTED } },
    {
      $set: { status: 'REPORT_READY', updatedAt: at, report: { generatedAt: at, results, reviewedBy: { id: staffId, name: doctorName }, ...(note ? { note } : {}) } },
      $push: { history: { status: 'REPORT_READY', at } },
    },
    { returnDocument: 'after' },
  );
  if (!done) {
    const now = await byDeskId(id);
    if (now.status === 'REPORT_READY') throw new LabError(409, 'REPORT_EXISTS', 'A report was already entered for this order. It cannot be changed.');
    if (now.status === 'CANCELLED') throw new LabError(409, 'CANCELLED', 'This booking was cancelled.');
    throw new LabError(409, 'SAMPLE_NOT_COLLECTED', 'Mark the sample as taken first.');
  }
  return deskSummary(done);
}
