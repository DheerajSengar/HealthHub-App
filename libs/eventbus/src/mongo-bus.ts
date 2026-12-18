import { Collection, MongoClient } from 'mongodb';
import { Envelope, EventBus, Handler, NonRetryableError } from './types';

/**
 * Event bus on plain MongoDB (no replica set, no transactions, no extra software). Meant for local development
 * and small single-database deployments; production uses RabbitMQ through the same EventBus interface.
 *
 * How it works
 *  - A consumer registers a subscription (name + event types). The subscription outlives the process, so events
 *    published while a consumer is down are kept for it (this is what lets Billing or Notification crash safely).
 *  - publish() writes one "delivery" document per subscribed consumer. The write is keyed by consumer + eventId,
 *    so publishing the same event twice (an outbox relay retrying) never creates a second delivery.
 *  - Each consumer polls its own deliveries, claiming one at a time with a lease (findOneAndUpdate), so several
 *    instances of one service never process the same delivery concurrently, and a crashed instance's claim
 *    expires and is retried. A claim counts as an attempt, so a poison event cannot loop forever.
 *  - Failures retry with exponential backoff, then land in status "dead" for inspection and replay.
 *
 * Limits (by design): polling latency (~pollMs), one event at a time per consumer instance (keeps per-consumer order),
 * and a subscriber registered AFTER an event was published does not receive it.
 */
export interface MongoBusOptions {
  url: string;
  dbName: string;
  pollMs?: number;
  leaseMs?: number;
  maxAttempts?: number;
  backoffMs?: (attempt: number) => number;
  keepDoneDays?: number;
  onError?: (message: string, err: unknown) => void;
}

interface SubscriptionDoc {
  _id: string; // consumer name
  types: string[];
  updatedAt: Date;
}

export interface DeliveryDoc {
  _id: string; // `${consumer}|${eventId}`
  consumer: string;
  eventId: string;
  type: string;
  envelope: Envelope;
  status: 'pending' | 'done' | 'dead';
  attempts: number;
  nextAttemptAt: Date;
  lockUntil: Date | null;
  lastError?: string;
  createdAt: Date;
  doneAt?: Date;
  expireAt?: Date; // TTL: finished deliveries are cleaned up; dead ones are kept until someone looks
}

const defaultBackoff = (attempt: number) => Math.min(60_000, 1000 * 2 ** (attempt - 1));

export class MongoBus implements EventBus {
  private readonly pollMs: number;
  private readonly leaseMs: number;
  private readonly maxAttempts: number;
  private readonly backoffMs: (attempt: number) => number;
  private readonly keepDoneMs: number;
  private readonly onError: (message: string, err: unknown) => void;
  private readonly loops: Promise<void>[] = [];
  private stopped = false;
  private stopSignal!: () => void;
  private readonly stopPromise = new Promise<void>((r) => (this.stopSignal = r));

  private constructor(
    private readonly client: MongoClient,
    private readonly subs: Collection<SubscriptionDoc>,
    private readonly deliveries: Collection<DeliveryDoc>,
    opts: MongoBusOptions,
  ) {
    this.pollMs = opts.pollMs ?? 500;
    this.leaseMs = opts.leaseMs ?? 30_000;
    this.maxAttempts = opts.maxAttempts ?? 5;
    this.backoffMs = opts.backoffMs ?? defaultBackoff;
    this.keepDoneMs = (opts.keepDoneDays ?? 7) * 86_400_000;
    this.onError = opts.onError ?? ((m, e) => console.error(`[eventbus] ${m}`, e));
  }

  static async connect(opts: MongoBusOptions): Promise<MongoBus> {
    const client = new MongoClient(opts.url);
    await client.connect();
    const db = client.db(opts.dbName);
    const subs = db.collection<SubscriptionDoc>('bus_subscriptions');
    const deliveries = db.collection<DeliveryDoc>('bus_deliveries');
    await deliveries.createIndex({ consumer: 1, status: 1, nextAttemptAt: 1 }, { name: 'claim_next' });
    await deliveries.createIndex({ expireAt: 1 }, { expireAfterSeconds: 0, name: 'ttl_finished' });
    await subs.createIndex({ types: 1 }, { name: 'by_type' });
    return new MongoBus(client, subs, deliveries, opts);
  }

  async publish(e: Envelope): Promise<void> {
    const targets = await this.subs.find({ types: e.type }).toArray();
    if (!targets.length) return; // nobody listens: same as an exchange with no bound queue
    const now = new Date();
    await this.deliveries.bulkWrite(
      targets.map((s) => ({
        updateOne: {
          filter: { _id: `${s._id}|${e.eventId}` },
          update: {
            $setOnInsert: {
              consumer: s._id,
              eventId: e.eventId,
              type: e.type,
              envelope: e,
              status: 'pending' as const,
              attempts: 0,
              nextAttemptAt: now,
              lockUntil: null,
              createdAt: now,
            },
          },
          upsert: true,
        },
      })),
      { ordered: false },
    );
  }

  async subscribe(consumer: string, types: string[], handler: Handler): Promise<void> {
    await this.subs.updateOne({ _id: consumer }, { $set: { types, updatedAt: new Date() } }, { upsert: true });
    this.loops.push(this.loop(consumer, handler));
  }

  async close(): Promise<void> {
    this.stopped = true;
    this.stopSignal();
    await Promise.allSettled(this.loops);
    await this.client.close();
  }

  // ---- operations (inspection and replay) ----
  deadLetters(consumer?: string): Promise<DeliveryDoc[]> {
    return this.deliveries.find({ status: 'dead', ...(consumer ? { consumer } : {}) }).sort({ createdAt: 1 }).limit(500).toArray();
  }

  /** Puts dead deliveries back in line (after fixing the cause). Returns how many were requeued. */
  async replayDead(consumer: string, eventId?: string): Promise<number> {
    const r = await this.deliveries.updateMany(
      { consumer, status: 'dead', ...(eventId ? { eventId } : {}) },
      { $set: { status: 'pending', attempts: 0, nextAttemptAt: new Date(), lockUntil: null } },
    );
    return r.modifiedCount;
  }

  pendingCount(consumer: string): Promise<number> {
    return this.deliveries.countDocuments({ consumer, status: 'pending' });
  }

  // ---- delivery loop ----
  private async loop(consumer: string, handler: Handler): Promise<void> {
    while (!this.stopped) {
      let worked = false;
      try {
        worked = await this.processOne(consumer, handler);
      } catch (err) {
        this.onError(`consumer ${consumer}: loop error`, err);
      }
      if (!worked && !this.stopped) await this.sleep(this.pollMs);
    }
  }

  private async sleep(ms: number): Promise<void> {
    let timer: NodeJS.Timeout | undefined;
    await Promise.race([new Promise<void>((r) => (timer = setTimeout(r, ms))), this.stopPromise]);
    clearTimeout(timer);
  }

  /** Claims and processes at most one delivery. Returns false when nothing was due. */
  private async processOne(consumer: string, handler: Handler): Promise<boolean> {
    const now = new Date();
    const d = await this.deliveries.findOneAndUpdate(
      { consumer, status: 'pending', nextAttemptAt: { $lte: now }, $or: [{ lockUntil: null }, { lockUntil: { $lt: now } }] },
      { $set: { lockUntil: new Date(now.getTime() + this.leaseMs) }, $inc: { attempts: 1 } },
      { sort: { nextAttemptAt: 1, createdAt: 1 }, returnDocument: 'after' },
    );
    if (!d) return false;

    try {
      await handler(d.envelope);
      const doneAt = new Date();
      await this.deliveries.updateOne(
        { _id: d._id, status: 'pending' },
        { $set: { status: 'done', doneAt, expireAt: new Date(doneAt.getTime() + this.keepDoneMs), lockUntil: null } },
      );
    } catch (err) {
      const message = err instanceof Error ? err.message : String(err);
      const fatal = err instanceof NonRetryableError || d.attempts >= this.maxAttempts;
      this.onError(`consumer ${consumer}: ${d.type} ${d.eventId} failed (attempt ${d.attempts}${fatal ? ', giving up' : ''})`, message);
      await this.deliveries.updateOne(
        { _id: d._id, status: 'pending' },
        fatal
          ? { $set: { status: 'dead', lockUntil: null, lastError: message } }
          : { $set: { nextAttemptAt: new Date(Date.now() + this.backoffMs(d.attempts)), lockUntil: null, lastError: message } },
      );
    }
    return true;
  }
}
