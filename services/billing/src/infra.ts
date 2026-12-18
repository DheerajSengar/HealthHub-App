import { Collection, Db, MongoClient } from 'mongodb';
import { randomUUID } from 'node:crypto';
import type { Envelope, EventBus } from '@careconnect/eventbus';
import { errorFields } from '@careconnect/platform';
import { PaymentStatus } from './domain/payment';
import { log } from './log';
import type { EntryKind } from './domain/wallet';

export const config = {
  port: Number(process.env.PORT ?? 3003),
  host: process.env.HOST ?? '0.0.0.0',
  mongoUrl: process.env.MONGO_URL ?? 'mongodb://127.0.0.1:27017/?directConnection=true',
  mongoDb: process.env.MONGO_DB ?? 'careconnect_billing', // this service's own database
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
  /** Hosted gateway (Razorpay): the order the app pays against. Set once; the webhook finds the payment by it. */
  providerOrderId?: string;
  /** How it was paid. A refund goes back the same way: online payments to the gateway, wallet payments to the wallet. */
  paidVia?: 'online' | 'wallet' | 'free';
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

/** One line of wallet history. `key` makes an entry idempotent: the same key is never applied twice. */
export interface WalletEntryDoc {
  key: string;
  kind: EntryKind;
  deltaMinor: number; // + credit, - debit
  balanceAfterMinor: number;
  at: Date;
  ref?: Record<string, string>; // ids only (appointmentId, paymentId, providerRef)
}

/**
 * One wallet per person (_id = user id). The balance, the newest entries and the events to publish all live in this
 * one document, so a single atomic update changes all three together: money can never move without its history line
 * and its event, and (with no transactions available) there is nothing to get out of step.
 */
export interface WalletDoc {
  _id: string;
  currency: string;
  balanceMinor: number;
  entries: WalletEntryDoc[]; // oldest first, capped at HISTORY_LIMIT
  createdAt: Date;
  updatedAt: Date;
  pendingEvents: PendingEvent[];
  hasPending: boolean;
  relayLockUntil: Date | null;
}

/** A wallet top-up through a hosted gateway. _id is chosen by the app, so a retry finds the same one. */
export interface TopupDoc {
  _id: string;
  userId: string;
  amountMinor: number;
  orderId?: string;
  status: 'CREATED' | 'CREDITED' | 'REFUNDED';
  createdAt: Date;
  lockUntil: Date | null;
}

export const client = new MongoClient(config.mongoUrl);
let db: Db;

export const col = {
  payments: () => db.collection('payments') as unknown as Collection<PaymentDoc>,
  wallets: () => db.collection('wallets') as unknown as Collection<WalletDoc>,
  topups: () => db.collection('topups') as unknown as Collection<TopupDoc>,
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
  await col.payments().createIndex({ providerOrderId: 1 }, { sparse: true, name: 'by_gateway_order' });
  await col.topups().createIndex({ orderId: 1 }, { sparse: true, name: 'by_gateway_order' });
  await col.topups().createIndex({ userId: 1, createdAt: -1 });
  await col.payments().createIndex({ updatedAt: 1 }, { partialFilterExpression: { hasPending: true }, name: 'pending_events' });
  await col.wallets().createIndex({ updatedAt: 1 }, { partialFilterExpression: { hasPending: true }, name: 'pending_events' });
}

export const newEvent = (type: string, payload: Record<string, unknown>): PendingEvent => ({
  eventId: randomUUID(),
  type,
  payload,
  occurredAt: new Date(),
});

interface Outboxed {
  _id: string;
  pendingEvents: PendingEvent[];
  hasPending: boolean;
  relayLockUntil: Date | null;
  updatedAt: Date;
}

/** Publishes pending events one document at a time (keeps per-document order); claims with a lease. Returns events published. */
async function relayCollection<T extends Outboxed>(c: Collection<T>, publish: (e: Envelope) => Promise<void>, maxDocs: number): Promise<number> {
  let published = 0;
  for (let i = 0; i < maxDocs; i++) {
    const now = new Date();
    const doc = await c.findOneAndUpdate(
      { hasPending: true, $or: [{ relayLockUntil: null }, { relayLockUntil: { $lt: now } }] } as never,
      { $set: { relayLockUntil: new Date(now.getTime() + 30_000) } } as never,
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
      await c.updateOne(
        { _id: doc._id } as never,
        { $pull: { pendingEvents: { eventId: { $in: done } } }, $set: { relayLockUntil: null } } as never,
      );
      await c.updateOne({ _id: doc._id, pendingEvents: { $size: 0 } } as never, { $set: { hasPending: false } } as never);
    }
  }
  return published;
}

/** One relay pass over payments and wallets. Returns the number of events published. */
export async function relayOnce(publish: (e: Envelope) => Promise<void>, maxDocs = 50): Promise<number> {
  return (await relayCollection(col.payments(), publish, maxDocs)) + (await relayCollection(col.wallets(), publish, maxDocs));
}

export function startOutboxRelay(bus: EventBus, intervalMs = 1000): () => void {
  let running = false;
  const timer = setInterval(async () => {
    if (running) return;
    running = true;
    try {
      await relayOnce((e) => bus.publish(e));
    } catch (e) {
      log.error('outbox relay failed', errorFields(e));
    } finally {
      running = false;
    }
  }, intervalMs);
  return () => clearInterval(timer);
}
