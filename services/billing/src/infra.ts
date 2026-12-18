import { Collection, Db, MongoClient } from 'mongodb';
import { randomUUID } from 'node:crypto';
import type { Envelope, EventBus } from '@careconnect/eventbus';
import { PaymentStatus } from './domain/payment';

export const config = {
  port: Number(process.env.PORT ?? 3003),
  host: process.env.HOST ?? '0.0.0.0',
  mongoUrl: process.env.MONGO_URL ?? 'mongodb://127.0.0.1:27017/?directConnection=true',
  mongoDb: process.env.MONGO_DB ?? 'billing',
  jwksUrl: process.env.JWKS_URL ?? 'http://localhost:3002/.well-known/jwks.json',
};

/**
 * Same outbox-without-transactions pattern as Scheduling: the state change and its event are written to ONE
 * document in one atomic update; a relay publishes pending events afterwards (at-least-once).
 */
export interface PendingEvent {
  eventId: string;
  type: string;
  payload: Record<string, unknown>; // ids and amounts only, never card data
  occurredAt: Date;
}

export interface AttemptLogEntry {
  at: Date;
  outcome: 'success' | 'decline';
  code?: string;
}

export interface PaymentDoc {
  _id: string;
  appointmentId: string; // unique: one payment per appointment
  patientId: string;
  amountMinor: number;
  currency: string;
  status: PaymentStatus;
  attempts: number;
  maxAttempts: number;
  chargeLockUntil: Date | null; // blocks two simultaneous charges for the same payment
  expiresAt: Date; // when the slot hold ends
  providerRef?: string;
  refundRef?: string;
  paidAt?: Date;
  refundedAt?: Date;
  attemptLog: AttemptLogEntry[];
  createdAt: Date;
  updatedAt: Date;
  pendingEvents: PendingEvent[];
  hasPending: boolean;
  relayLockUntil: Date | null;
}

export const client = new MongoClient(config.mongoUrl);
let db: Db;

export const col = {
  payments: () => db.collection('payments') as unknown as Collection<PaymentDoc>,
};

export async function connectDb(): Promise<void> {
  await client.connect();
  db = client.db(config.mongoDb);
  await ensureIndexes();
}

export async function ensureIndexes(): Promise<void> {
  // The database guarantees at most one payment per appointment, so a duplicate AppointmentHeld can't double-bill.
  await col.payments().createIndex({ appointmentId: 1 }, { unique: true, name: 'one_payment_per_appointment' });
  await col.payments().createIndex({ patientId: 1, createdAt: -1 });
  await col.payments().createIndex({ updatedAt: 1 }, { partialFilterExpression: { hasPending: true }, name: 'pending_events' });
}

export const newEvent = (type: string, payload: Record<string, unknown>): PendingEvent => ({
  eventId: randomUUID(),
  type,
  payload,
  occurredAt: new Date(),
});

/** Publishes pending events one payment at a time (keeps per-payment order); claims with a lease. Returns events published. */
export async function relayOnce(publish: (e: Envelope) => Promise<void>, maxDocs = 50): Promise<number> {
  let published = 0;
  for (let i = 0; i < maxDocs; i++) {
    const now = new Date();
    const doc = await col.payments().findOneAndUpdate(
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
      await col.payments().updateOne(
        { _id: doc._id },
        { $pull: { pendingEvents: { eventId: { $in: done } } }, $set: { relayLockUntil: null } },
      );
      await col.payments().updateOne({ _id: doc._id, pendingEvents: { $size: 0 } }, { $set: { hasPending: false } });
    }
  }
  return published;
}

export function startOutboxRelay(bus: EventBus, intervalMs = 1000): () => void {
  let running = false;
  const timer = setInterval(async () => {
    if (running) return;
    running = true;
    try {
      await relayOnce((e) => bus.publish(e));
    } catch (e) {
      console.error('outbox relay error', e);
    } finally {
      running = false;
    }
  }, intervalMs);
  return () => clearInterval(timer);
}
