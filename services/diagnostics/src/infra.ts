import { Collection, Db, MongoClient } from 'mongodb';

export const config = {
  port: Number(process.env.PORT ?? 3005),
  host: process.env.HOST ?? '0.0.0.0',
  mongoUrl: process.env.MONGO_URL ?? 'mongodb://127.0.0.1:27017/?directConnection=true',
  mongoDb: process.env.MONGO_DB ?? 'careconnect_diagnostics', // this service's own database
};

export type OrderStatus = 'BOOKED' | 'COLLECTOR_ASSIGNED' | 'SAMPLE_COLLECTED' | 'PROCESSING' | 'REPORT_READY' | 'CANCELLED';

export interface Address {
  contactName: string;
  contactPhone: string;
  line1: string;
  line2?: string;
  landmark?: string;
  city: string;
  state: string;
  pincode: string;
}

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
  userId: string;
  /** Hash of what was asked for: the same id with different contents is refused instead of silently returning another order. */
  fingerprint: string;
  items: { id: string; kind: 'test' | 'package'; name: string; priceMinor: number }[];
  subtotalMinor: number;
  collectionFeeMinor: number;
  totalMinor: number;
  currency: 'INR';
  patient: PatientSnapshot;
  address: Address;
  slotStart: Date;
  slotEnd: Date;
  status: OrderStatus;
  /** Pay at collection: the person pays the collector. Marked paid when the sample is collected. */
  paymentStatus: 'due' | 'paid' | 'void';
  collector?: { firstName: string };
  history: { status: OrderStatus; at: Date }[];
  nextStepAt: Date | null;
  report?: { generatedAt: Date; demo: true; results: ResultRow[] };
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
  await col.orders().createIndex({ nextStepAt: 1 }, { partialFilterExpression: { nextStepAt: { $type: 'date' } } });
}
