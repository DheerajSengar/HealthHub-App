import { randomUUID } from 'node:crypto';
import { MongoServerError } from 'mongodb';
import { AppointmentDoc, col, newEvent } from './infra';
import {
  ACTIVE_STATUSES,
  AUTO_COMPLETE_AFTER_MS,
  AppointmentStatus,
  HOLD_TTL_MS,
  IllegalTransitionError,
  MAX_HELD_PER_PATIENT,
  NO_SHOW_GRACE_MS,
  assertTransition,
  patientCanCancel,
  startWindow,
} from './domain/appointment';
import { AvailabilityRule, SlotQuery, generateSlots } from './domain/slots';
import type { ForMember } from './domain/for-member';

export class NotFoundError extends Error {}
export class SlotUnavailableError extends Error {}
export class ForbiddenError extends Error {}
/** The same Idempotency-Key was used for a different booking. Almost certainly a client bug; never answer with the old booking. */
export class IdempotencyMismatchError extends Error {}
/** Too many unpaid holds at once. */
export class TooManyHoldsError extends Error {}
/** The patient already has a visit at that time. */
export class OverlapError extends Error {}
/** The doctor tried to open the consultation outside the allowed window. */
export class VisitWindowError extends Error {
  constructor(public readonly code: 'TOO_EARLY' | 'TOO_LATE', message: string) {
    super(message);
  }
}

export interface Appointment {
  id: string;
  doctorId: string;
  doctorName: string;
  specialty: string;
  patientId: string;
  /** Null when the visit is for the account holder. */
  forMember: ForMember | null;
  startAt: string;
  endAt: string;
  status: AppointmentStatus;
  feeMinor: number;
  currency: string;
  heldAt: string;
}

const toAppointment = (d: AppointmentDoc): Appointment => ({
  id: d._id,
  doctorId: d.doctorId,
  doctorName: d.doctorName ?? 'Doctor',
  specialty: d.specialty ?? '',
  patientId: d.patientId,
  forMember: d.forMember ?? null,
  startAt: d.startAt.toISOString(),
  endAt: d.endAt.toISOString(),
  status: d.status,
  feeMinor: d.feeMinor,
  currency: d.currency,
  heldAt: d.heldAt.toISOString(),
});

const eventPayload = (a: Appointment, extra: Record<string, unknown> = {}) => ({
  appointmentId: a.id,
  doctorId: a.doctorId,
  patientId: a.patientId,
  startAt: a.startAt,
  endAt: a.endAt,
  feeMinor: a.feeMinor,
  currency: a.currency,
  ...extra,
});

const isDuplicateKey = (e: unknown) => e instanceof MongoServerError && e.code === 11000;

async function loadSlotQuery(doctorId: string, fromLocalDate: string, days: number) {
  const doctor = await col.doctors().findOne({ _id: doctorId });
  if (!doctor) throw new NotFoundError('Doctor not found');
  const booked = await col
    .appointments()
    .find({ doctorId, status: { $in: [...ACTIVE_STATUSES] }, startAt: { $gte: new Date() } }, { projection: { startAt: 1 } })
    .toArray();
  const query: SlotQuery = {
    rules: doctor.rules,
    tzOffsetMin: doctor.tzOffsetMin,
    fromLocalDate,
    days,
    bookedStartsIso: new Set(booked.map((b) => b.startAt.toISOString())),
    now: new Date(),
  };
  return {
    query,
    fee: doctor.feeMinor,
    currency: doctor.currency,
    doctorName: doctor.displayName ?? 'Doctor',
    specialty: doctor.specialty ?? '',
  };
}

export interface DoctorListing {
  doctorId: string;
  displayName: string;
  specialty: string;
  feeMinor: number;
  currency: string;
}

/** Doctors who have published availability. Optional exact specialty filter. */
export async function listDoctors(specialty?: string): Promise<DoctorListing[]> {
  const filter: Record<string, unknown> = { 'rules.0': { $exists: true } };
  if (specialty) filter.specialty = specialty;
  const docs = await col.doctors().find(filter).sort({ displayName: 1 }).limit(200).toArray();
  return docs.map((d) => ({
    doctorId: d._id,
    displayName: d.displayName ?? 'Doctor',
    specialty: d.specialty ?? '',
    feeMinor: d.feeMinor,
    currency: d.currency,
  }));
}

export async function listSlots(doctorId: string, fromLocalDate: string, days: number) {
  const { query } = await loadSlotQuery(doctorId, fromLocalDate, Math.min(days, 31));
  return generateSlots(query).map((s) => ({ startAt: s.startAt.toISOString(), endAt: s.endAt.toISOString() }));
}

export async function setAvailability(
  doctorId: string,
  profile: { displayName: string; specialty: string },
  feeMinor: number,
  tzOffsetMin: number,
  rules: AvailabilityRule[],
) {
  await col.doctors().updateOne(
    { _id: doctorId },
    {
      $set: { displayName: profile.displayName, specialty: profile.specialty, feeMinor, tzOffsetMin, rules },
      $setOnInsert: { currency: 'INR' },
    },
    { upsert: true },
  );
}

export async function book(
  patientId: string,
  doctorId: string,
  startAt: Date,
  idempotencyKey: string,
  forMember: ForMember | null = null,
) {
  // Idempotent retry: same patient + key returns the original booking, but only for the SAME request. A key reused for
  // a different doctor, time or person is a client mistake, and silently returning the old booking would hide it.
  const existing = await col.appointments().findOne({ patientId, idempotencyKey });
  if (existing) {
    if (!sameRequest(existing, doctorId, startAt, forMember)) throw new IdempotencyMismatchError('This Idempotency-Key was already used for a different booking');
    return toAppointment(existing);
  }

  // Start one day early and look 3 days ahead so any local calendar day (offsets up to +/-14h) is covered.
  const from = new Date(startAt.getTime() - 86_400_000).toISOString().slice(0, 10);
  const { query, fee, currency, doctorName, specialty } = await loadSlotQuery(doctorId, from, 3);
  const slot = generateSlots(query).find((s) => s.startAt.getTime() === startAt.getTime());
  if (!slot) throw new SlotUnavailableError('Slot is not offered or already taken');

  await assertPatientMayHold(patientId, forMember, slot.startAt, slot.endAt);

  const now = new Date();
  const base = {
    _id: randomUUID(),
    doctorId,
    doctorName,
    specialty,
    patientId,
    forMember,
    startAt: slot.startAt,
    endAt: slot.endAt,
    status: 'HELD' as const,
    feeMinor: fee,
    currency,
    idempotencyKey,
    heldAt: now,
    createdAt: now,
    updatedAt: now,
    relayLockUntil: null,
  };
  const appt = toAppointment({ ...base, pendingEvents: [], hasPending: false });
  const doc: AppointmentDoc = {
    ...base,
    pendingEvents: [newEvent('AppointmentHeld', eventPayload(appt, { holdTtlMs: HOLD_TTL_MS }))],
    hasPending: true,
  };
  try {
    // One document = one atomic write: the booking and its event cannot disagree.
    await col.appointments().insertOne(doc);
  } catch (e) {
    if (!isDuplicateKey(e)) throw e;
    // Either an identical retry that raced us (same patient + key) or someone else took the slot.
    const again = await col.appointments().findOne({ patientId, idempotencyKey });
    if (again) {
      if (!sameRequest(again, doctorId, startAt, forMember)) throw new IdempotencyMismatchError('This Idempotency-Key was already used for a different booking');
      return toAppointment(again);
    }
    throw new SlotUnavailableError('Slot already taken');
  }

  // The checks before the insert stop the ordinary case; this one settles parallel requests from the same person:
  // whoever is "older" (held first) keeps the booking, the others are released again.
  await enforcePatientRulesAfterInsert(doc);
  return appt;
}

const sameRequest = (d: AppointmentDoc, doctorId: string, startAt: Date, forMember: ForMember | null) =>
  d.doctorId === doctorId && d.startAt.getTime() === startAt.getTime() && JSON.stringify(d.forMember ?? null) === JSON.stringify(forMember ?? null);

/** Holds that still count: unpaid ones whose time has not run out, and paid visits that are not over. */
const liveFor = (patientId: string, now: Date) => ({
  patientId,
  $or: [
    { status: { $in: ['CONFIRMED', 'IN_CONSULT'] as AppointmentStatus[] } },
    { status: 'HELD' as const, heldAt: { $gt: new Date(now.getTime() - HOLD_TTL_MS) } },
  ],
});

/**
 * The overlap rule is about one PERSON, not one account: a parent may book two children (or themself and a child) at the
 * same time with different doctors. Only the same person cannot be in two consultations at once.
 */
const samePerson = (m: ForMember | null | undefined) => (m ? { 'forMember.id': m.id } : { forMember: null });
const personKey = (m: ForMember | null | undefined) => m?.id ?? null;

/** Before booking: not too many unpaid holds on the account, and the same person is not already booked at that time. */
async function assertPatientMayHold(patientId: string, forMember: ForMember | null, startAt: Date, endAt: Date): Promise<void> {
  const now = new Date();
  const held = await col.appointments().countDocuments({ patientId, status: 'HELD', heldAt: { $gt: new Date(now.getTime() - HOLD_TTL_MS) } });
  if (held >= MAX_HELD_PER_PATIENT) {
    throw new TooManyHoldsError(`You already have ${held} unpaid bookings. Pay for or cancel one first.`);
  }
  const clash = await col
    .appointments()
    .findOne({ ...liveFor(patientId, now), ...samePerson(forMember), startAt: { $lt: endAt }, endAt: { $gt: startAt } }, { projection: { _id: 1 } });
  if (clash) throw new OverlapError('There is already a visit booked for this person at that time');
}

/** After the insert: the same two rules, decided by a fixed order so that parallel requests cannot all win. */
async function enforcePatientRulesAfterInsert(created: AppointmentDoc): Promise<void> {
  const now = new Date();
  const others = await col
    .appointments()
    .find({ ...liveFor(created.patientId, now), _id: { $ne: created._id } }, { projection: { _id: 1, heldAt: 1, startAt: 1, endAt: 1, status: 1, forMember: 1 } })
    .toArray();
  const older = others.filter((o) => o.heldAt < created.heldAt || (o.heldAt.getTime() === created.heldAt.getTime() && o._id < created._id));
  const tooMany = older.filter((o) => o.status === 'HELD').length >= MAX_HELD_PER_PATIENT;
  const clash = older.some((o) => personKey(o.forMember) === personKey(created.forMember) && o.startAt < created.endAt && o.endAt > created.startAt);
  if (!tooMany && !clash) return;
  await transition(created._id, 'CANCELLED', { actorRole: 'system', reason: 'BOOKING_RULE' }).catch(() => undefined);
  if (tooMany) throw new TooManyHoldsError('You already have too many unpaid bookings. Pay for or cancel one first.');
  throw new OverlapError('There is already a visit booked for this person at that time');
}

const EVENT_FOR: Partial<Record<AppointmentStatus, string>> = {
  CONFIRMED: 'AppointmentConfirmed',
  CANCELLED: 'AppointmentCancelled',
  EXPIRED: 'AppointmentExpired',
  // The visit never took place: Billing refunds in full (a launch policy: we cannot tell whose fault it was).
  NO_SHOW: 'AppointmentNoShow',
  // The consultation began / ended. Prescriptions needs both: a doctor can write a prescription once it has begun.
  IN_CONSULT: 'AppointmentStarted',
  COMPLETED: 'AppointmentCompleted',
};

/**
 * Moves an appointment along the state machine. The update is conditional on the status we read, so two
 * concurrent writers cannot both win, and the event is appended in the same single-document update.
 */
export async function transition(
  id: string,
  to: AppointmentStatus,
  opts: { actorId?: string; actorRole?: 'patient' | 'doctor' | 'admin' | 'system'; reason?: string } = {},
) {
  const cur = await col.appointments().findOne({ _id: id });
  if (!cur) throw new NotFoundError('Appointment not found');

  if (opts.actorRole === 'patient' && cur.patientId !== opts.actorId) throw new ForbiddenError('Not your appointment');
  if (opts.actorRole === 'doctor' && cur.doctorId !== opts.actorId) throw new ForbiddenError('Not your appointment');
  if (to === 'CANCELLED' && opts.actorRole === 'patient' && cur.status === 'CONFIRMED' && !patientCanCancel(cur.startAt, new Date())) {
    throw new ForbiddenError('Too late to cancel; contact the clinic');
  }

  assertTransition(cur.status, to);
  const now = new Date();
  if (to === 'IN_CONSULT') {
    // A consultation is opened around its slot, not days ahead and not after the visit was written off as missed.
    const w = startWindow(cur.startAt, cur.endAt, now);
    if (w === 'TOO_EARLY') throw new VisitWindowError('TOO_EARLY', 'The consultation can be started 10 minutes before the visit begins');
    if (w === 'TOO_LATE') throw new VisitWindowError('TOO_LATE', 'This visit\u2019s time has passed');
  }
  const evtType = EVENT_FOR[to];
  const update: Record<string, unknown> = { $set: { status: to, updatedAt: now } };
  if (evtType) {
    const preview = toAppointment({ ...cur, status: to });
    (update as any).$push = { pendingEvents: newEvent(evtType, eventPayload(preview, opts.reason ? { reason: opts.reason } : {})) };
    (update.$set as any).hasPending = true;
  }
  const updated = await col.appointments().findOneAndUpdate({ _id: id, status: cur.status }, update, { returnDocument: 'after' });
  if (!updated) throw new IllegalTransitionError(cur.status, to); // someone changed it first
  return toAppointment(updated);
}
export async function listForUser(userId: string, role: 'patient' | 'doctor') {
  const filter = role === 'patient' ? { patientId: userId } : { doctorId: userId };
  const docs = await col.appointments().find(filter).sort({ startAt: -1 }).limit(100).toArray();
  return docs.map(toAppointment);
}

/** Releases holds nobody paid for. Run periodically. */
export async function expireStaleHolds(): Promise<number> {
  const stale = await col
    .appointments()
    .find({ status: 'HELD', heldAt: { $lt: new Date(Date.now() - HOLD_TTL_MS) } }, { projection: { _id: 1 } })
    .limit(100)
    .toArray();
  let n = 0;
  for (const s of stale) {
    try {
      await transition(s._id, 'EXPIRED', { actorRole: 'system', reason: 'HOLD_TIMEOUT' });
      n++;
    } catch {
      /* already moved by a concurrent payment; fine */
    }
  }
  return n;
}

/**
 * Closes visits that never happened. A paid visit nobody opened within the grace period after its slot becomes NO_SHOW
 * (Billing refunds it from the event); a consultation left open for hours after its slot is completed on the doctor's behalf.
 */
export async function closeStaleVisits(now: Date = new Date()): Promise<{ missed: number; completed: number }> {
  let missed = 0;
  let completed = 0;
  const unopened = await col
    .appointments()
    .find({ status: 'CONFIRMED', endAt: { $lt: new Date(now.getTime() - NO_SHOW_GRACE_MS) } }, { projection: { _id: 1 } })
    .limit(100)
    .toArray();
  for (const a of unopened) {
    try {
      await transition(a._id, 'NO_SHOW', { actorRole: 'system', reason: 'NOT_STARTED' });
      missed++;
    } catch {
      /* the doctor opened it at the last moment; fine */
    }
  }
  const forgotten = await col
    .appointments()
    .find({ status: 'IN_CONSULT', endAt: { $lt: new Date(now.getTime() - AUTO_COMPLETE_AFTER_MS) } }, { projection: { _id: 1 } })
    .limit(100)
    .toArray();
  for (const a of forgotten) {
    try {
      await transition(a._id, 'COMPLETED', { actorRole: 'system', reason: 'AUTO_COMPLETED' });
      completed++;
    } catch {
      /* completed meanwhile */
    }
  }
  return { missed, completed };
}
