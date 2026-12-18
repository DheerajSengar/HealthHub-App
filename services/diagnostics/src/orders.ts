import { createHash } from 'node:crypto';
import * as catalog from './catalog';
import { Address, OrderDoc, OrderStatus, PatientSnapshot, ResultRow, col } from './infra';

export class LabError extends Error {
  constructor(public readonly status: number, public readonly code: string, message: string) {
    super(message);
  }
}

// ---------------------------------------------------------------- settings
export const SLOT_CAPACITY = 4;
const LEAD_MS = 3 * 3600_000; // a collector needs time to be arranged
const IST_MS = 330 * 60_000; // India has one time zone, UTC+5:30, no daylight saving
const WINDOW_HOURS = [6, 8, 10, 16]; // 2-hour collection windows, local time
export const FREE_COLLECTION_FROM = 50_000; // ₹500
export const COLLECTION_FEE = 5_000; // ₹50
const MAX_ITEMS = 10;

/** The simulated lab only runs on a developer's machine: real patients must never get invented results. */
export const labDemoOn = () => process.env.LAB_DEMO === '1' && process.env.NODE_ENV !== 'production';
const openLimit = () => Number(process.env.OPEN_ORDERS_PER_PERSON ?? 5);
const hourLimit = () => Number(process.env.ORDERS_PER_HOUR ?? 10);
const stepMs = () => Math.max(1, Number(process.env.LAB_STEP_SECONDS ?? 20)) * 1000;

const OPEN: OrderStatus[] = ['BOOKED', 'COLLECTOR_ASSIGNED', 'SAMPLE_COLLECTED', 'PROCESSING'];
const FLOW: OrderStatus[] = ['BOOKED', 'COLLECTOR_ASSIGNED', 'SAMPLE_COLLECTED', 'PROCESSING', 'REPORT_READY'];
const COLLECTORS = ['Ravi', 'Imran', 'Sunita', 'Joseph', 'Meena', 'Arjun']; // demo names, no phone numbers

// ---------------------------------------------------------------- slots
export interface Slot {
  startAt: string;
  endAt: string;
  left: number;
}

function windows(now: number): { start: number; end: number }[] {
  const dayStart = Math.floor((now + IST_MS) / 86_400_000) * 86_400_000 - IST_MS;
  const out: { start: number; end: number }[] = [];
  for (let d = 0; d < 7; d++) {
    for (const h of WINDOW_HOURS) {
      const start = dayStart + d * 86_400_000 + h * 3600_000;
      if (start >= now + LEAD_MS) out.push({ start, end: start + 2 * 3600_000 });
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

/** One atomic step: a window can never hold more than SLOT_CAPACITY collections, however many people book at once. */
async function reserve(startIso: string): Promise<boolean> {
  try {
    return !!(await col.slots().findOneAndUpdate({ _id: startIso, taken: { $lt: SLOT_CAPACITY } }, { $inc: { taken: 1 } }, { upsert: true, returnDocument: 'after' }));
  } catch (e) {
    if (isDuplicateKey(e)) return false; // the window exists and is full: the upsert tried to create it again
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

function parseAddress(v: unknown): Address {
  if (typeof v !== 'object' || v === null) throw bad('address is required');
  const o = v as Record<string, unknown>;
  const phone = String(o.contactPhone ?? '').replace(/[\s-]/g, '').replace(/^(\+91|91|0)(?=\d{10}$)/, '');
  if (!/^[6-9]\d{9}$/.test(phone)) throw bad('contact phone must be a 10-digit Indian mobile number');
  const pincode = String(o.pincode ?? '').trim();
  if (!/^\d{6}$/.test(pincode)) throw bad('PIN code must be 6 digits');
  const a: Address = {
    contactName: text(o.contactName, 'contact name', 2, 60),
    contactPhone: phone,
    line1: text(o.line1, 'address line 1', 3, 120),
    city: text(o.city, 'city', 2, 60),
    state: text(o.state, 'state', 2, 60),
    pincode,
  };
  const line2 = optionalText(o.line2, 'address line 2', 120);
  if (line2) a.line2 = line2;
  const landmark = optionalText(o.landmark, 'landmark', 80);
  if (landmark) a.landmark = landmark;
  return a;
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

// ---------------------------------------------------------------- views
export function view(o: OrderDoc) {
  return {
    id: o.id,
    status: o.status,
    items: o.items,
    subtotalMinor: o.subtotalMinor,
    collectionFeeMinor: o.collectionFeeMinor,
    totalMinor: o.totalMinor,
    currency: o.currency,
    patient: o.patient,
    address: o.address,
    slotStart: o.slotStart.toISOString(),
    slotEnd: o.slotEnd.toISOString(),
    payment: { method: 'pay_at_collection', status: o.paymentStatus },
    collector: o.collector,
    timeline: o.history.map((h) => ({ status: h.status, at: h.at.toISOString() })),
    reportReady: o.status === 'REPORT_READY',
    demo: true,
    createdAt: o.createdAt.toISOString(),
  };
}

// ---------------------------------------------------------------- booking
export async function book(userId: string, body: Record<string, unknown>): Promise<{ order: ReturnType<typeof view>; created: boolean }> {
  if (!labDemoOn()) throw new LabError(501, 'LAB_NOT_CONFIGURED', 'Lab tests are not available yet.');
  if (!isId(body?.orderId)) throw bad('orderId must be a UUID');
  const items = parseItems(body.items);
  const patient = parsePatient(body.patient);
  const address = parseAddress(body.address);
  const slotIso = typeof body.slotStart === 'string' ? body.slotStart : '';
  const slotDate = new Date(slotIso);
  if (Number.isNaN(slotDate.getTime())) throw bad('slotStart is required');
  const slotKey = slotDate.toISOString();

  const _id = `${userId}:${body.orderId.toLowerCase()}`;
  const fingerprint = createHash('sha256')
    .update(JSON.stringify({ i: items.map((i) => i.id).sort(), patient, address, s: slotKey }))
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
  const fee = subtotal >= FREE_COLLECTION_FROM ? 0 : COLLECTION_FEE;

  if (!(await reserve(slotKey))) throw new LabError(409, 'SLOT_FULL', 'That time just filled up. Please pick another.');
  const at = new Date(now);
  const doc: OrderDoc = {
    _id,
    id: body.orderId.toLowerCase(),
    userId,
    fingerprint,
    items: items.map((i) => ({ id: i.id, kind: i.kind, name: i.name, priceMinor: i.priceMinor })),
    subtotalMinor: subtotal,
    collectionFeeMinor: fee,
    totalMinor: subtotal + fee,
    currency: 'INR',
    patient,
    address,
    slotStart: new Date(window.start),
    slotEnd: new Date(window.end),
    status: 'BOOKED',
    paymentStatus: 'due',
    history: [{ status: 'BOOKED', at }],
    nextStepAt: new Date(now + stepMs()),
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
  if (o.status !== 'BOOKED' && o.status !== 'COLLECTOR_ASSIGNED') {
    throw new LabError(409, 'NOT_CANCELLABLE', 'The sample has already been collected, so this booking cannot be cancelled.');
  }
  const at = new Date();
  const done = await col.orders().findOneAndUpdate(
    { _id: o._id, status: { $in: ['BOOKED', 'COLLECTOR_ASSIGNED'] } },
    { $set: { status: 'CANCELLED', paymentStatus: 'void', nextStepAt: null, updatedAt: at }, $push: { history: { status: 'CANCELLED', at } } },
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
    demo: true,
    notice: 'DEMO REPORT. These values were made up by the app for testing. They are not from a real laboratory and mean nothing about your health.',
    results: o.report.results,
  };
}

/** The person deleted their account: their lab data goes, and any places they were holding are given back. */
export async function forgetPerson(userId: string): Promise<void> {
  const open = await col.orders().find({ userId, status: { $in: ['BOOKED', 'COLLECTOR_ASSIGNED'] } }, { projection: { slotStart: 1 } }).toArray();
  for (const o of open) await release(o.slotStart.toISOString());
  await col.orders().deleteMany({ userId });
}

// ---------------------------------------------------------------- the simulated lab
function random(seed: string): () => number {
  let h = 2166136261;
  for (const c of seed) h = Math.imul(h ^ c.charCodeAt(0), 16777619);
  let a = h >>> 0;
  return () => {
    a = (a + 0x6d2b79f5) | 0;
    let t = Math.imul(a ^ (a >>> 15), 1 | a);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

export const flagOf = (value: number, low: number, high: number): ResultRow['flag'] => (low > 0 && value < low ? 'low' : value > high ? 'high' : 'normal');

/** Made-up values, the same every time for one order, about three in four inside the typical range. */
export function demoResults(orderId: string, itemIds: string[]): ResultRow[] {
  const rnd = random(orderId);
  const tests = new Map<string, catalog.LabTest>();
  for (const id of itemIds) for (const t of catalog.testsOf(catalog.find(id)!)) tests.set(t.id, t);
  const rows: ResultRow[] = [];
  for (const t of tests.values()) {
    for (const p of t.params) {
      const span = p.low > 0 ? p.high - p.low : p.high;
      let v: number;
      if (rnd() < 0.75) v = p.low > 0 ? p.low + rnd() * span : p.high * (0.3 + rnd() * 0.7);
      else if (p.low > 0 && rnd() < 0.5) v = p.low - rnd() * 0.15 * span;
      else v = p.high + (0.03 + rnd() * 0.2) * span;
      const f = 10 ** p.decimals;
      v = Math.max(0, Math.round(v * f) / f);
      rows.push({ testId: t.id, testName: t.name, name: p.name, value: v, unit: p.unit, low: p.low, high: p.high, decimals: p.decimals, flag: flagOf(v, p.low, p.high) });
    }
  }
  return rows;
}

async function advance(o: OrderDoc, now: Date): Promise<boolean> {
  const next = FLOW[FLOW.indexOf(o.status) + 1];
  if (!next) return false;
  const set: Record<string, unknown> = { status: next, updatedAt: now, nextStepAt: next === 'REPORT_READY' ? null : new Date(now.getTime() + stepMs()) };
  if (next === 'COLLECTOR_ASSIGNED') set.collector = { firstName: COLLECTORS[parseInt(createHash('md5').update(o.id).digest('hex').slice(0, 6), 16) % COLLECTORS.length] };
  if (next === 'SAMPLE_COLLECTED') set.paymentStatus = 'paid';
  if (next === 'REPORT_READY') set.report = { generatedAt: now, demo: true, results: demoResults(o.id, o.items.map((i) => i.id)) };
  const r = await col.orders().updateOne({ _id: o._id, status: o.status, nextStepAt: { $lte: now } }, { $set: set, $push: { history: { status: next, at: now } } });
  return r.modifiedCount === 1;
}

/** Moves every order whose next step is due one step along. Safe to run often and from more than one place. */
export async function advanceDue(now = new Date()): Promise<number> {
  if (!labDemoOn()) return 0;
  let moved = 0;
  for (const o of await col.orders().find({ nextStepAt: { $lte: now } }).limit(100).toArray()) {
    if (await advance(o, now)) moved++;
  }
  return moved;
}
