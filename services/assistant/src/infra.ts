import { Collection, Db, MongoClient } from 'mongodb';
import type { SectionKey } from './knowledge/articles';

export const config = {
  port: Number(process.env.PORT ?? 3004),
  host: process.env.HOST ?? '0.0.0.0',
  mongoUrl: process.env.MONGO_URL ?? 'mongodb://127.0.0.1:27017/?directConnection=true',
  mongoDb: process.env.MONGO_DB ?? 'careconnect_assistant', // this service's own database
};

export interface ConversationDoc {
  _id: string; // `${userId}:${id}`: the app picks the id, so it can never collide with (or reveal) someone else's
  id: string;
  userId: string;
  title: string;
  /** Running summary: the guide topics covered so far, newest last. Keeps the thread once old messages leave the window. */
  topics: { id: string; title: string }[];
  createdAt: Date;
  updatedAt: Date;
}
export type ReplyKind = 'answer' | 'unknown' | 'smalltalk' | 'emergency' | 'crisis';
export interface Source {
  id: string;
  title: string;
  sections: SectionKey[];
}
export interface MessageDoc {
  _id: string; // `${userId}:${messageId}:${role}`: sending the same message twice can only ever store it once
  id: string;
  conversationId: string;
  userId: string;
  role: 'user' | 'assistant';
  text: string;
  at: Date;
  kind?: ReplyKind;
  engine?: 'guide' | 'ai';
  sources?: Source[];
  related?: { id: string; title: string }[];
  rule?: string | null; // which safety rule matched
  helpful?: boolean;
}
export interface SettingsDoc {
  _id: string; // user id
  aiConsent?: boolean;
  /** Agreed to send photos of food or medicine to be analysed. */
  scanConsent?: boolean;
  at: Date;
}

export const client = new MongoClient(config.mongoUrl);
let db: Db;
export const col = {
  conversations: () => db.collection('conversations') as unknown as Collection<ConversationDoc>,
  messages: () => db.collection('messages') as unknown as Collection<MessageDoc>,
  settings: () => db.collection('assistant_settings') as unknown as Collection<SettingsDoc>,
};

export async function connectDb(): Promise<void> {
  await client.connect();
  db = client.db(config.mongoDb);
  await col.conversations().createIndex({ userId: 1, updatedAt: -1 });
  await col.messages().createIndex({ userId: 1, conversationId: 1, at: 1 });
}
