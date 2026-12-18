import { randomUUID } from 'node:crypto';
import { MongoServerError } from 'mongodb';
import { AppointmentDoc, col, newEvent } from './infra';
import {
  ACTIVE_STATUSES,
  AppointmentStatus,
  HOLD_TTL_MS,
  IllegalTransitionError,
  assertTransition,
  patientCanCancel,
} from './domain/appointment';
import { AvailabilityRule, SlotQuery, generateSlots } from './domain/slots';
import type { ForMember } from './domain/for-member';

export class NotFoundError extends Error {}
export class SlotUnavailableError extends Error {}
export class ForbiddenError extends Error {}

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
  // Idempotent retry: same patient + key returns the original booking.
  const existing = await col.appointments().findOne({ patientId, idempotencyKey });
  if (existing) return toAppointment(existing);

  // Start one day early and look 3 days ahead so any local calendar day (offsets up to +/-14h) is covered.
  const from = new Date(startAt.getTime() - 86_400_000).toISOString().slice(0, 10);
  const { query, fee, currency, doctorName, specialty } = await loadSlotQuery(doctorId, from, 3);
  const slot = generateSlots(query).find((s) => s.startAt.getTime() === startAt.getTime());
  if (!slot) throw new SlotUnavailableError('Slot is not offered or already taken');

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
    if (again) return toAppointment(again);
    throw new SlotUnavailableError('Slot already taken');
  }
  return appt;
}

const EVENT_FOR: Partial<Record<AppointmentStatus, string>> = {
  CONFIRMED: 'AppointmentConfirmed',
  CANCELLED: 'AppointmentCancelled',
  EXPIRED: 'AppointmentExpired',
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
