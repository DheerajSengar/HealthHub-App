import { Collection, Db, MongoClient } from 'mongodb';

export const config = {
  port: Number(process.env.PORT ?? 3006),
  host: process.env.HOST ?? '0.0.0.0',
  mongoUrl: process.env.MONGO_URL ?? 'mongodb://127.0.0.1:27017/?directConnection=true',
  mongoDb: process.env.MONGO_DB ?? 'careconnect_content', // this service's own database
};

export interface BannerDoc {
  _id: string; // the id the admin tool picked (a UUID)
  id: string;
  title: string;
  subtitle: string;
  /** Empty = no button (the whole slide can still be tapped when it has a route). */
  buttonText: string;
  /** An app screen from a fixed list (see ROUTES), or null. Never a web address: a stolen admin login must not be able to send people to a look-alike site. */
  route: string | null;
  theme: string;
  icon: string;
  /** Optional https picture shown on the right of the slide. */
  imageUrl: string | null;
  active: boolean;
  startsAt: Date | null;
  endsAt: Date | null;
  position: number;
  createdAt: Date;
  updatedAt: Date;
  updatedBy: string;
}

export interface NoticeDoc {
  _id: string;
  id: string;
  title: string;
  body: string;
  kind: string;
  active: boolean;
  expiresAt: Date | null;
  createdAt: Date;
  updatedAt: Date;
  updatedBy: string;
}

export const client = new MongoClient(config.mongoUrl);
let db: Db;
export const col = {
  banners: () => db.collection('banners') as unknown as Collection<BannerDoc>,
  notices: () => db.collection('notices') as unknown as Collection<NoticeDoc>,
};

export async function connectDb(): Promise<void> {
  await client.connect();
  db = client.db(config.mongoDb);
  await col.banners().createIndex({ active: 1, position: 1 });
  await col.notices().createIndex({ active: 1, createdAt: -1 });
}