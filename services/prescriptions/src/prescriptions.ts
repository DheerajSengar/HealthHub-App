// Prescriptions: what a doctor prescribed after a visit. A doctor can write one only for a visit they themselves had, once
// the consultation has started; a patient can read only their own. Everything a doctor types is checked here, and nothing
// is cut silently (a cut instruction could be a dangerous one).
import { MedicineDoc, PrescriptionDoc, VisitDoc, col, config } from './infra';

export class RxError extends Error {
  constructor(public readonly status: number, public readonly code: string, message: string) {
    super(message);
  }
}

export const TIMES_OF_DAY = ['morning', 'afternoon', 'evening', 'night'] as const;
export const MAX_ITEMS = 12;
const LIST_LIMIT = 100;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

const bad = (message: string) => new RxError(400, 'VALIDATION', message);
const notFound = () => new RxError(404, 'NOT_FOUND', 'Prescription not found');
const uuid = (v: unknown, name: string) => {
  if (typeof v !== 'string' || !UUID.test(v)) throw bad(`${name} must be a UUID`);
  return v.toLowerCase();
};

/** Text from a doctor: control characters out, spaces tidied, length checked. */
function text(v: unknown, name: string, max: number, { required = false, multiline = false } = {}): string {
  if (v === undefined || v === null) {
    if (required) throw bad(`${name} is required`);
    return '';
  }
  if (typeof v !== 'string') throw bad(`${name} must be text`);
  const cleaned = v.replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]/g, '');
  const t = (multiline ? cleaned.replace(/[ \t]+/g, ' ').replace(/\n{3,}/g, '\n\n') : cleaned.replace(/\s+/g, ' ')).trim();
  if (required && !t) throw bad(`${name} is required`);
  if (t.length > max) throw bad(`${name} must be at most ${max} characters`);
  return t;
}

function wholeDays(v: unknown, name: string): number | null {
  if (v === undefined || v === null) return null;
  if (typeof v !== 'number' || !Number.isInteger(v) || v < 1 || v > 365) throw bad(`${name} must be a whole number from 1 to 365`);
  return v;
}

function parseItem(v: unknown, i: number): MedicineDoc {
  const label = `medicine ${i + 1}`;
  if (!v || typeof v !== 'object' || Array.isArray(v)) throw bad(`${label} must be an object`);
  const m = v as Record<string, unknown>;
  const raw = m.timesOfDay ?? [];
  if (!Array.isArray(raw) || raw.length > TIMES_OF_DAY.length) throw bad(`${label}: timesOfDay must be a list of: ${TIMES_OF_DAY.join(', ')}`);
  const times: MedicineDoc['timesOfDay'] = [];
  for (const t of raw) {
    if (typeof t !== 'string' || !(TIMES_OF_DAY as readonly string[]).includes(t)) throw bad(`${label}: timesOfDay must be a list of: ${TIMES_OF_DAY.join(', ')}`);
    if (times.includes(t as MedicineDoc['timesOfDay'][number])) throw bad(`${label}: timesOfDay lists "${t}" twice`);
    times.push(t as MedicineDoc['timesOfDay'][number]);
  }
  // Keep them in the order of the day, whatever order they came in.
  times.sort((a, b) => TIMES_OF_DAY.indexOf(a) - TIMES_OF_DAY.indexOf(b));
  return {
    name: text(m.name, `${label} name`, 80, { required: true }),
    dose: text(m.dose, `${label} dose`, 40),
    timesOfDay: times,
    days: wholeDays(m.days, `${label} days`),
    instructions: text(m.instructions, `${label} instructions`, 120),
  };
}

export interface PrescriptionInput {
  diagnosis: string;
  items: MedicineDoc[];
  advice: string;
  followUpDays: number | null;
}

export function parsePrescription(body: unknown): PrescriptionInput {
  const b = (body && typeof body === 'object' && !Array.isArray(body) ? body : {}) as Record<string, unknown>;
  if (!Array.isArray(b.items) || b.items.length === 0) throw bad('Add at least one medicine');
  if (b.items.length > MAX_ITEMS) throw bad(`At most ${MAX_ITEMS} medicines on one prescription`);
  return {
    diagnosis: text(b.diagnosis, 'diagnosis', 200),
    items: b.items.map(parseItem),
    advice: text(b.advice, 'advice', 600, { multiline: true }),
    followUpDays: wholeDays(b.followUpDays, 'followUpDays'),
  };
}

// ------------------------------------------------------------------ what Scheduling tells us about visits

const VISIT_EVENTS: Record<string, { status: VisitDoc['status']; rank: number }> = {
  AppointmentConfirmed: { status: 'CONFIRMED', rank: 1 },
  AppointmentStarted: { status: 'IN_CONSULT', rank: 2 },
  AppointmentCompleted: { status: 'COMPLETED', rank: 3 },
  AppointmentCancelled: { status: 'CANCELLED', rank: 9 },
  AppointmentNoShow: { status: 'NO_SHOW', rank: 9 },
};
export const VISIT_EVENT_TYPES = Object.keys(VISIT_EVENTS);

export class MalformedEvent extends Error {}

const isDuplicate = (e: unknown) => (e as { code?: unknown })?.code === 11000;
/** A date from an event: a Date (Mongo bus keeps BSON) or an ISO string (AMQP sends JSON). Anything else is malformed. */
const asDate = (v: unknown) => {
  if (!(v instanceof Date) && typeof v !== 'string') return null;
  const d = new Date(v);
  return Number.isNaN(d.getTime()) ? null : d;
};

/**
 * Keeps the little this service needs to know about a visit. A repeated, late or out-of-order event can never move a
 * visit backwards (a "confirmed" arriving after "completed" is ignored), so delivery order does not matter.
 */
export async function applyVisitEvent(type: string, payload: Record<string, unknown> | undefined): Promise<void> {
  const rule = VISIT_EVENTS[type];
  if (!rule) return;
  const id = payload?.appointmentId;
  const doctorId = payload?.doctorId;
  const patientId = payload?.patientId;
  const startAt = asDate(payload?.startAt);
  const endAt = asDate(payload?.endAt);
  if (typeof id !== 'string' || typeof doctorId !== 'string' || typeof patientId !== 'string' || !startAt || !endAt) {
    throw new MalformedEvent(`malformed ${type} event`);
  }
  try {
    await col.visits().updateOne(
      { _id: id, rank: { $lt: rule.rank } },
      { $set: { status: rule.status, rank: rule.rank, updatedAt: new Date() }, $setOnInsert: { patientId, doctorId, startAt, endAt } },
      { upsert: true },
    );
  } catch (e) {
    if (!isDuplicate(e)) throw e; // the visit is already at this point or further along: nothing to do
  }
}

/** UserDeleted: the person's prescriptions stay as the doctor's record, but point at nobody. Safe to run twice. */
export async function forgetPatient(userId: string): Promise<{ prescriptions: number; visits: number }> {
  const p = await col.prescriptions().updateMany({ patientId: userId }, { $set: { patientId: null } });
  const v = await col.visits().updateMany({ patientId: userId }, { $set: { patientId: null } });
  return { prescriptions: p.modifiedCount, visits: v.modifiedCount };
}

// ------------------------------------------------------------------ views

/** What a patient gets. A withdrawn prescription arrives with its medicines removed, so nothing in it can be followed by mistake. */
export function patientView(p: PrescriptionDoc) {
  const live = p.status === 'ISSUED';
  return {
    id: p.id,
    appointmentId: p.appointmentId,
    status: p.status,
    diagnosis: live ? p.diagnosis : '',
    items: live ? p.items : [],
    advice: live ? p.advice : '',
    followUpDays: live ? p.followUpDays : null,
    revision: p.revision,
    issuedAt: p.issuedAt.toISOString(),
    updatedAt: p.updatedAt.toISOString(),
  };
}

export function doctorView(p: PrescriptionDoc) {
  return {
    id: p.id,
    appointmentId: p.appointmentId,
    status: p.status,
    diagnosis: p.diagnosis,
    items: p.items,
    advice: p.advice,
    followUpDays: p.followUpDays,
    revision: p.revision,
    issuedAt: p.issuedAt.toISOString(),
    updatedAt: p.updatedAt.toISOString(),
  };
}

// ------------------------------------------------------------------ a patient reads

export async function patientList(patientId: string) {
  const docs = await col.prescriptions().find({ patientId }).sort({ issuedAt: -1 }).limit(LIST_LIMIT).toArray();
  return docs.map(patientView);
}

export async function patientGet(patientId: string, id: string) {
  const p = UUID.test(id) ? await col.prescriptions().findOne({ _id: id.toLowerCase(), patientId }) : null;
  if (!p) throw notFound(); // someone else's looks exactly like one that does not exist
  return patientView(p);
}

// ------------------------------------------------------------------ a doctor writes and reads

export async function doctorList(doctorId: string) {
  const docs = await col.prescriptions().find({ doctorId }).sort({ issuedAt: -1 }).limit(LIST_LIMIT).toArray();
  return docs.map(doctorView);
}

async function ownedByDoctor(doctorId: string, id: string): Promise<PrescriptionDoc> {
  const p = UUID.test(id) ? await col.prescriptions().findOne({ _id: id.toLowerCase(), doctorId }) : null;
  if (!p) throw notFound();
  return p;
}

export async function doctorGet(doctorId: string, id: string) {
  return doctorView(await ownedByDoctor(doctorId, id));
}

/** Writes the prescription for a visit. The same id twice (a retry) returns the first one instead of making a second. */
export async function create(doctorId: string, body: unknown, now = new Date()) {
  const id = uuid((body as { id?: unknown } | null)?.id, 'id');
  const appointmentId = uuid((body as { appointmentId?: unknown } | null)?.appointmentId, 'appointmentId');
  const input = parsePrescription(body);

  const again = await col.prescriptions().findOne({ _id: id });
  if (again) {
    if (again.doctorId !== doctorId) throw new RxError(409, 'ID_TAKEN', 'That id is already in use');
    return { prescription: doctorView(again), created: false };
  }

  const visit = await col.visits().findOne({ _id: appointmentId });
  if (!visit || visit.doctorId !== doctorId) throw new RxError(404, 'VISIT_NOT_FOUND', 'No such visit of yours');
  if (visit.rank >= 9) throw new RxError(409, 'VISIT_CLOSED', 'This visit was cancelled or missed, so it cannot have a prescription');
  if (visit.rank < 2) throw new RxError(409, 'VISIT_NOT_STARTED', 'A prescription can be written once the consultation has started');
  if (!visit.patientId) throw new RxError(409, 'PATIENT_GONE', 'This patient has closed their account');

  const today = await col.prescriptions().countDocuments({ doctorId, issuedAt: { $gt: new Date(now.getTime() - 86_400_000) } });
  if (today >= config.perDoctorPerDay) throw new RxError(429, 'TOO_MANY', 'You have written a lot of prescriptions today; try again tomorrow');

  const doc: PrescriptionDoc = {
    _id: id,
    id,
    appointmentId,
    patientId: visit.patientId,
    doctorId,
    status: 'ISSUED',
    ...input,
    revision: 1,
    issuedAt: now,
    updatedAt: now,
  };
  try {
    await col.prescriptions().insertOne(doc);
  } catch (e) {
    if (!isDuplicate(e)) throw e;
    const raced = await col.prescriptions().findOne({ _id: id });
    if (raced && raced.doctorId === doctorId) return { prescription: doctorView(raced), created: false };
    throw new RxError(409, 'ALREADY_WRITTEN', 'This visit already has a prescription. Change that one instead.');
  }
  return { prescription: doctorView(doc), created: true };
}

/** Changes what the prescription says (and re-issues one that was withdrawn). Each change is counted, so the patient sees "updated". */
export async function revise(doctorId: string, id: string, body: unknown, now = new Date()) {
  const input = parsePrescription(body);
  const cur = await ownedByDoctor(doctorId, id);
  const updated = await col.prescriptions().findOneAndUpdate(
    { _id: cur._id, doctorId },
    { $set: { ...input, status: 'ISSUED', updatedAt: now }, $inc: { revision: 1 } },
    { returnDocument: 'after' },
  );
  if (!updated) throw notFound();
  return doctorView(updated);
}

/** "Do not follow this": the patient keeps seeing that it existed and was withdrawn, but not what it said. */
export async function withdraw(doctorId: string, id: string, now = new Date()) {
  const cur = await ownedByDoctor(doctorId, id);
  if (cur.status === 'WITHDRAWN') return doctorView(cur);
  const updated = await col.prescriptions().findOneAndUpdate(
    { _id: cur._id, doctorId, status: 'ISSUED' },
    { $set: { status: 'WITHDRAWN', updatedAt: now }, $inc: { revision: 1 } },
    { returnDocument: 'after' },
  );
  return doctorView(updated ?? (await ownedByDoctor(doctorId, id)));
}
