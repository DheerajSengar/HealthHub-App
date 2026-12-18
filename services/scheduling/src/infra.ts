import { Collection, Db, MongoClient } from 'mongodb';
import { randomUUID } from 'node:crypto';
import type { Envelope, EventBus } from '@careconnect/eventbus';
import { errorFields } from '@careconnect/platform';
import { ACTIVE_STATUSES, AppointmentStatus } from './domain/appointment';
import type { ForMember } from './domain/for-member';
import { log } from './log';

export const config = {
  port: Number(process.env.PORT ?? 3001),
  host: process.env.HOST ?? '0.0.0.0',
  // Works on a standalone MongoDB: no transactions are used (see "events on the document" below).
  mongoUrl: process.env.MONGO_URL ?? 'mongodb://127.0.0.1:27017/?directConnection=true',
  mongoDb: process.env.MONGO_DB ?? 'careconnect_scheduling', // this service's own database
  jwksUrl: process.env.JWKS_URL ?? 'http://localhost:3002/.well-known/jwks.json',
};

export interface DoctorSettingsDoc {
  _id: string; // doctorId
  displayName: string;
  specialty: string;
  feeMinor: number;
  currency: string;
  tzOffsetMin: number;
  rules: { weekday: number; startMinute: number; endMinute: number; slotMinutes: number }[];
}

/**
 * Transactional outbox WITHOUT transactions: events are written onto the same document as the state change.
 * A single-document write is atomic on every MongoDB (standalone included), so "state changed" and
 * "event recorded" can never disagree. A relay later publishes pending events and removes them.
 */
export interface PendingEvent {
  eventId: string;
  type: string;
  payload: Record<string, unknown>; // never contains PHI
  occurredAt: Date;
}

export interface AppointmentDoc {
  _id: string;
  doctorId: string;
  doctorName: string; // denormalised at booking time so lists don't need a second service call
  specialty: string;
  patientId: string;
  /** Set when the account holder booked for a family member; absent/null means the visit is for the account holder. */
  forMember?: ForMember | null;
  startAt: Date;
  endAt: Date;
  status: AppointmentStatus;
  feeMinor: number;
  currency: string;
  idempotencyKey: string;
  heldAt: Date;
  createdAt: Date;
  updatedAt: Date;
  pendingEvents: PendingEvent[];
  hasPending: boolean; // true while pendingEvents is non-empty (lets a partial index find work cheaply)
  relayLockUntil: Date | null; // lease so several relay instances never publish the same document
}

export interface ProcessedEventDoc {
  _id: string; // eventId
  processedAt: Date;
}

export const client = new MongoClient(config.mongoUrl);
let db: Db;

export const col = {
  doctors: () => db.collection('doctor_settings') as unknown as Collection<DoctorSettingsDoc>,
  appointments: () => db.collection('appointments') as unknown as Collection<AppointmentDoc>,
  processed: () => db.collection('processed_events') as unknown as Collection<ProcessedEventDoc>,
};

export async function connectDb(): Promise<void> {
  await client.connect();
  db = client.db(config.mongoDb);
  await ensureIndexes();
}

/** Indexes replace SQL migrations. Idempotent, so safe to run on every start. */
export async function ensureIndexes(): Promise<void> {
  // The database, not application code, guarantees one active booking per doctor slot.
  await col.appointments().createIndex(
    { doctorId: 1, startAt: 1 },
    { unique: true, partialFilterExpression: { status: { $in: [...ACTIVE_STATUSES] } }, name: 'one_active_booking_per_slot' },
  );
  await col.appointments().createIndex({ patientId: 1, idempotencyKey: 1 }, { unique: true, name: 'patient_idempotency' });
  await col.appointments().createIndex({ patientId: 1, startAt: -1 });
  await col.appointments().createIndex({ doctorId: 1, startAt: -1 });
  await col.appointments().createIndex({ heldAt: 1 }, { partialFilterExpression: { status: 'HELD' }, name: 'held_by_time' });
  await col.appointments().createIndex({ updatedAt: 1 }, { partialFilterExpression: { hasPending: true }, name: 'pending_events' });
}

export const newEvent = (type: string, payload: Record<string, unknown>): PendingEvent => ({
  eventId: randomUUID(),
  type,
  payload,
  occurredAt: new Date(),
});

/**
 * Publishes pending events, one appointment at a time (so events of one appointment stay in order).
 * Claims a document with a short lease, publishes its events, then removes exactly those events.
 * At-least-once: if we crash after publishing but before removing, consumers dedupe on eventId.
 * Returns how many events were published.
 */
export async function relayOnce(publish: (e: Envelope) => Promise<void>, maxDocs = 50): Promise<number> {
  let published = 0;
  for (let i = 0; i < maxDocs; i++) {
    const now = new Date();
    const doc = await col.appointments().findOneAndUpdate(
      { hasPending: true, $or: [{ relayLockUntil: null }, { relayLockUntil: { $lt: now } }] },
      { $set: { relayLockUntil: new Date(now.getTime() + 30_000) } },
      { sort: { updatedAt: 1 }, returnDocument: 'after', projection: { pendingEvents: 1 } },
    );
    if (!doc) break;

    const done: string[] = [];
    try {
      for (const e of doc.pendingEvents) {
        await publish({ eventId: e.eventId, type: e.type, version: 1, occurredAt: e.occurredAt.toISOString(), payload: e.payload });
        done.push(e.eventId);
        published++;
      }
    } finally {
      // Remove what was published (even on partial failure) and release the lease.
      await col.appointments().updateOne(
        { _id: doc._id },
        { $pull: { pendingEvents: { eventId: { $in: done } } }, $set: { relayLockUntil: null } },
      );
      // Only clear the flag if nothing new arrived meanwhile ($size 0 is checked atomically with the update).
      await col.appointments().updateOne({ _id: doc._id, pendingEvents: { $size: 0 } }, { $set: { hasPending: false } });
    }
  }
  return published;
}

/** Publishes pending outbox events through the event bus once a second. Returns a stop function. */
export function startOutboxRelay(bus: EventBus, intervalMs = 1000): () => void {
  const publish = (e: Envelope) => bus.publish(e);
  let running = false;
  const timer = setInterval(async () => {
    if (running) return;
    running = true;
    try {
      await relayOnce(publish);
    } catch (e) {
      log.error('outbox relay failed', errorFields(e));
    } finally {
      running = false;
    }
  }, intervalMs);
  return () => clearInterval(timer);
}
