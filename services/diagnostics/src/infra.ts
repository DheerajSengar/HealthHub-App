import { Collection, Db, MongoClient } from 'mongodb';

export const config = {
  port: Number(process.env.PORT ?? 3005),
  host: process.env.HOST ?? '0.0.0.0',
  mongoUrl: process.env.MONGO_URL ?? 'mongodb://127.0.0.1:27017/?directConnection=true',
  mongoDb: process.env.MONGO_DB ?? 'careconnect_diagnostics', // this service's own database
};

/** BOOKED -> SAMPLE_COLLECTED (the person came to the centre) -> REPORT_READY (a doctor entered the results), or CANCELLED. The two
 *  older values come from the earlier home-collection design; they are shown as the nearest current step. */
export type OrderStatus = 'BOOKED' | 'COLLECTOR_ASSIGNED' | 'SAMPLE_COLLECTED' | 'PROCESSING' | 'REPORT_READY' | 'CANCELLED';

export interface PatientSnapshot {
  memberId?: string;
  name: string;
  relation?: string;
  gender?: string;
  birthYear?: number;
}

export interface ResultRow {
  testId: string;
  testName: string;
  name: string;
  value: number;
  unit: string;
  low: number;
  high: number;
  decimals: number;
  flag: 'low' | 'normal' | 'high';
}

export interface OrderDoc {
  _id: string; // `${userId}:${orderId}`: the app picks the id, so it can never collide with (or reveal) someone else's
  id: string;
  /** What the lab desk calls this order, made by the server: the person's app picks `id`, so staff must never rely on it. */
  deskId?: string;
  userId: string;
  /** Hash of what was asked for: the same id with different contents is refused instead of silently returning another order. */
  fingerprint: string;
  items: { id: string; kind: 'test' | 'package'; name: string; priceMinor: number }[];
  subtotalMinor: number;
  /** Kept for orders made under the old home-collection design; always 0 now. */
  collectionFeeMinor: number;
  totalMinor: number;
  currency: 'INR';
  patient: PatientSnapshot;
  slotStart: Date;
  slotEnd: Date;
  status: OrderStatus;
  /** Pay at the centre: marked paid when the sample is taken. */
  paymentStatus: 'due' | 'paid' | 'void';
  history: { status: OrderStatus; at: Date }[];
  collectedBy?: string; // the staff member's user id
  report?: { generatedAt: Date; results: ResultRow[]; reviewedBy: { id: string; name: string }; note?: string };
  createdAt: Date;
  updatedAt: Date;
}
export interface SlotDoc {
  _id: string; // the window's start, ISO
  taken: number;
}

export const client = new MongoClient(config.mongoUrl);
let db: Db;
export const col = {
  orders: () => db.collection('lab_orders') as unknown as Collection<OrderDoc>,
  slots: () => db.collection('lab_slots') as unknown as Collection<SlotDoc>,
};

export async function connectDb(): Promise<void> {
  await client.connect();
  db = client.db(config.mongoDb);
  await col.orders().createIndex({ userId: 1, createdAt: -1 });
  await col.orders().createIndex({ status: 1, slotStart: 1 });
  await col.orders().createIndex({ deskId: 1 }, { unique: true, partialFilterExpression: { deskId: { $type: 'string' } } });
}
