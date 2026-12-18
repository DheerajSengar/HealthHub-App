// Who owns which data. One source of truth for the dev launcher, the database report and the one-off split script.
//
// Microservice rule: every service has its OWN database (and its own .env) and nothing else touches it. The event
// bus stands in for a message broker (RabbitMQ in production), so it is shared infrastructure with its own database.
import { copyFileSync, existsSync, readFileSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { parseEnv } from 'node:util';

export const root = resolve(__dirname, '..');

/** The single database every service used before they were split. Never written to any more. */
export const LEGACY_DB = 'Careconnect';

export const SERVICE_NAMES = ['identity', 'scheduling', 'billing', 'assistant', 'diagnostics', 'content', 'prescriptions'] as const;
export type ServiceName = (typeof SERVICE_NAMES)[number];

export const SERVICES: Record<ServiceName, { port: number; collections: string[] }> = {
  identity: { port: 3002, collections: ['users', 'refresh_tokens', 'profile_members', 'profile_addresses', 'password_resets'] },
  scheduling: { port: 3001, collections: ['appointments', 'doctor_settings', 'processed_events'] },
  billing: { port: 3003, collections: ['payments', 'wallets', 'topups'] },
  assistant: { port: 3004, collections: ['conversations', 'messages', 'assistant_settings'] },
  diagnostics: { port: 3005, collections: ['lab_orders', 'lab_slots'] },
  content: { port: 3006, collections: ['banners', 'notices'] },
  prescriptions: { port: 3007, collections: ['visits', 'prescriptions'] },
};

export const BUS_COLLECTIONS = ['bus_subscriptions', 'bus_deliveries'];

export const serviceDir = (name: ServiceName) => join(root, 'services', name);

/** Creates services/<name>/.env from its committed .env.example when missing. Returns true when it created one. */
export function ensureEnvFile(name: ServiceName): boolean {
  const file = join(serviceDir(name), '.env');
  if (existsSync(file)) return false;
  copyFileSync(join(serviceDir(name), '.env.example'), file);
  return true;
}

export function readServiceEnv(name: ServiceName): Record<string, string> {
  const file = join(serviceDir(name), '.env');
  if (!existsSync(file)) throw new Error(`services/${name}/.env is missing (copy .env.example)`);
  return parseEnv(readFileSync(file, 'utf8')) as Record<string, string>;
}

export interface Target {
  /** A service name (see SERVICE_NAMES) or "bus" */
  owner: string;
  url: string;
  db: string;
  collections: string[];
}

const LOCAL_HOSTS = ['127.0.0.1', 'localhost', '::1'];
export const hostOf = (url: string) => new URL(url.replace(/^mongodb(\+srv)?:/, 'http:')).hostname;

/**
 * Reads each service's own .env (creating it from .env.example when missing) and returns where its data lives.
 * Throws when the layout is not microservice-shaped.
 */
export function resolveTargets(): Target[] {
  const targets: Target[] = [];
  let busUrl: string | undefined;
  let busDb: string | undefined;
  for (const name of SERVICE_NAMES) {
    ensureEnvFile(name);
    const env = readServiceEnv(name);
    if (!env.MONGO_URL || !env.MONGO_DB) throw new Error(`services/${name}/.env needs MONGO_URL and MONGO_DB`);
    targets.push({ owner: name, url: env.MONGO_URL, db: env.MONGO_DB, collections: SERVICES[name].collections });
    if (env.BUS_MONGO_DB) {
      busUrl ??= env.BUS_MONGO_URL ?? env.MONGO_URL;
      if (busDb && busDb !== env.BUS_MONGO_DB) throw new Error('Every service that uses the event bus must point at the SAME bus database');
      busDb = env.BUS_MONGO_DB;
    }
  }
  if (busUrl && busDb) targets.push({ owner: 'bus', url: busUrl, db: busDb, collections: BUS_COLLECTIONS });

  // Each owner needs its own database name on a given server.
  const seen = new Map<string, string>();
  for (const t of targets) {
    const key = `${t.url}|${t.db}`;
    const other = seen.get(key);
    if (other) throw new Error(`${other} and ${t.owner} both use database "${t.db}". Every service needs its own database.`);
    seen.set(key, t.owner);
    if (t.db === LEGACY_DB) throw new Error(`${t.owner} points at the old shared database "${LEGACY_DB}". Give it its own database.`);
  }
  return targets;
}

/** This dev tooling seeds accounts with a public password, so it only ever works against a local MongoDB. */
export function assertLocal(targets: Target[]) {
  for (const t of targets) {
    const host = hostOf(t.url);
    if (!LOCAL_HOSTS.includes(host)) throw new Error(`Refusing to work on a non-local MongoDB (${t.owner}: ${host})`);
  }
}
