import { Collection, Db, MongoClient } from 'mongodb';

export const config = {
  port: Number(process.env.PORT ?? 3007),
  host: process.env.HOST ?? '0.0.0.0',
  mongoUrl: process.env.MONGO_URL ?? 'mongodb://127.0.0.1:27017/?directConnection=true',
  mongoDb: process.env.MONGO_DB ?? 'careconnect_prescriptions', // this service's own database
  perDoctorPerDay: Number(process.env.PRESCRIPTIONS_PER_DOCTOR_PER_DAY ?? 200),
};

/** What this service knows about a visit: only who it is between and how far it got. Built from Scheduling's events. */
export interface VisitDoc {
  _id: string; // the appointment id
  patientId: string | null; // null once that person deleted their account
  doctorId: string;
  status: 'CONFIRMED' | 'IN_CONSULT' | 'COMPLETED' | 'CANCELLED' | 'NO_SHOW';
  /** How far along the status is, so a late or repeated event can never move a visit backwards. */
  rank: number;
  startAt: Date;
  endAt: Date;
  updatedAt: Date;
}

export interface MedicineDoc {
  name: string;
  /** "500 mg", "1 tablet", "5 ml". Free text. */
  dose: string;
  /** Which parts of the day: empty means "only when needed" (no reminder is made for it). */
  timesOfDay: ('morning' | 'afternoon' | 'evening' | 'night')[];
  /** For how many days, or null for "until your doctor says". */
  days: number | null;
  /** "After food", "With water". */
  instructions: string;
}

export interface PrescriptionDoc {
  _id: string; // chosen by the doctor's tool (a UUID), so a repeated request cannot make two
  id: string;
  appointmentId: string;
  patientId: string | null; // null once that person deleted their account (the doctor's record stays)
  doctorId: string;
  status: 'ISSUED' | 'WITHDRAWN';
  diagnosis: string;
  items: MedicineDoc[];
  advice: string;
  followUpDays: number | null;
  revision: number;
  issuedAt: Date;
  updatedAt: Date;
}

export const client = new MongoClient(config.mongoUrl);
let db: Db;
export const col = {
  visits: () => db.collection('visits') as unknown as Collection<VisitDoc>,
  prescriptions: () => db.collection('prescriptions') as unknown as Collection<PrescriptionDoc>,
};

export async function connectDb(): Promise<void> {
  await client.connect();
  db = client.db(config.mongoDb);
  await col.visits().createIndex({ patientId: 1 });
  // One prescription per visit: the doctor revises it instead of writing a second.
  await col.prescriptions().createIndex({ appointmentId: 1 }, { unique: true, name: 'one_per_visit' });
  await col.prescriptions().createIndex({ patientId: 1, issuedAt: -1 });
  await col.prescriptions().createIndex({ doctorId: 1, issuedAt: -1 });
}