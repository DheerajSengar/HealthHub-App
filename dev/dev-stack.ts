// DEV ONLY: starts Identity + Scheduling + Billing against YOUR local MongoDB, then seeds demo data.
// No Docker, no replica set needed (the services use no transactions). Everything binds to 127.0.0.1.
//
// Data goes ONLY into the database named by MONGO_DB (default "Careconnect"); other databases on the server
// are never touched. Browse it in Compass: connect to your local server and open the Careconnect database.
// From a phone use `adb reverse tcp:3001 tcp:3001` and `adb reverse tcp:3002 tcp:3002`.
import { ChildProcess, spawn } from 'node:child_process';
import { join, resolve } from 'node:path';
import { ADMIN_EMAIL, DEV_PASSWORD, seed } from './seed';

const root = resolve(__dirname, '..');
const children: ChildProcess[] = [];

const MONGO_URL = process.env.MONGO_URL ?? 'mongodb://127.0.0.1:27017/?directConnection=true';
const MONGO_DB = process.env.MONGO_DB ?? 'Careconnect';

function start(name: string, cwd: string, env: Record<string, string>) {
  const child = spawn(process.execPath, ['--import', 'tsx', 'src/main.ts'], {
    cwd,
    env: { ...process.env, NODE_ENV: 'development', HOST: '127.0.0.1', ...env },
    stdio: ['ignore', 'pipe', 'pipe'],
  });
  const tag = (d: Buffer) => d.toString().split(/\r?\n/).filter(Boolean).forEach((l) => console.log(`[${name}] ${l}`));
  child.stdout?.on('data', tag);
  child.stderr?.on('data', tag);
  child.on('exit', (code) => console.log(`[${name}] exited (${code})`));
  children.push(child);
}

async function waitFor(url: string, label: string, tries = 60) {
  for (let i = 0; i < tries; i++) {
    try {
      if ((await fetch(url)).ok) return;
    } catch {
      /* not up yet */
    }
    await new Promise((r) => setTimeout(r, 1000));
  }
  throw new Error(`${label} did not become healthy`);
}

async function main() {
  // Safety: this script writes demo accounts with a well-known password, so it only ever targets a local server.
  const host = new URL(MONGO_URL.replace(/^mongodb(\+srv)?:/, 'http:')).hostname;
  if (!['127.0.0.1', 'localhost', '::1'].includes(host)) throw new Error(`Refusing to seed a non-local MongoDB: ${host}`);
  console.log(`[dev] using MongoDB ${host}, database "${MONGO_DB}" (no other database is touched)`);

  const issuer = 'http://localhost:3002';
  start('identity', join(root, 'services', 'identity'), {
    PORT: '3002',
    MONGO_URL,
    MONGO_DB,
    JWT_ISSUER: issuer,
    ADMIN_EMAIL,
    ADMIN_PASSWORD: DEV_PASSWORD,
  });
  start('scheduling', join(root, 'services', 'scheduling'), {
    PORT: '3001',
    MONGO_URL,
    MONGO_DB,
    JWKS_URL: 'http://127.0.0.1:3002/.well-known/jwks.json',
    JWT_ISSUER: issuer,
    EVENT_BUS: 'mongo',
    BUS_MONGO_DB: MONGO_DB,
  });
  start('billing', join(root, 'services', 'billing'), {
    PORT: '3003',
    MONGO_URL,
    MONGO_DB,
    JWKS_URL: 'http://127.0.0.1:3002/.well-known/jwks.json',
    JWT_ISSUER: issuer,
    EVENT_BUS: 'mongo',
    BUS_MONGO_DB: MONGO_DB,
    PAYMENTS_SANDBOX: '1', // fake gateway: no real money, dev only
  });

  await waitFor('http://127.0.0.1:3002/healthz', 'identity');
  await waitFor('http://127.0.0.1:3001/healthz', 'scheduling');
  await waitFor('http://127.0.0.1:3003/healthz', 'billing');
  await seed();

  console.log(`
==================== CareConnect dev stack is up ====================
 Identity    http://127.0.0.1:3002      Scheduling  http://127.0.0.1:3001
 Billing     http://127.0.0.1:3003      (sandbox gateway: no real money)
 MongoDB     ${MONGO_URL}  ->  database "${MONGO_DB}"
             collections: users, refresh_tokens, profile_members, profile_addresses, doctor_settings,
                          appointments, processed_events, payments, bus_subscriptions, bus_deliveries

 DEV logins (password for all: ${DEV_PASSWORD})
   patient@careconnect.test   dr.rao@careconnect.test
   dr.shah@careconnect.test   dr.iyer@careconnect.test   ${ADMIN_EMAIL}

 Phone over USB:  adb reverse tcp:3001 tcp:3001 && adb reverse tcp:3002 tcp:3002 && adb reverse tcp:3003 tcp:3003
 Stop with Ctrl+C
=====================================================================`);

  const shutdown = () => {
    console.log('\nshutting down...');
    children.forEach((c) => c.kill());
    process.exit(0);
  };
  process.on('SIGINT', shutdown);
  process.on('SIGTERM', shutdown);
}

main().catch((e) => {
  console.error(e);
  children.forEach((c) => c.kill());
  process.exit(1);
});
