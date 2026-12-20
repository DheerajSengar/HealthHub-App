// DEV ONLY: starts Identity + Scheduling + Billing + Assistant against YOUR local MongoDB, then seeds demo data.
// No Docker, no replica set needed (the services use no transactions). Everything binds to 127.0.0.1.
//
// Microservice layout: every service has its OWN settings file (services/<name>/.env, created from .env.example
// the first time) and its OWN database; the event bus has a database of its own too. Other databases on the server
// are never touched. Browse them in Compass: careconnect_identity, careconnect_scheduling, careconnect_billing,
// careconnect_assistant, careconnect_diagnostics, careconnect_content, careconnect_prescriptions, careconnect_bus. `npm run db:report` checks that each one only holds its own service's data.
// From a phone use `adb reverse tcp:3001 tcp:3001` (and 3002 to 3007).
import { ChildProcess, spawn } from 'node:child_process';
import { ADMIN_EMAIL, DEV_PASSWORD, seed } from './seed';
import { SERVICE_NAMES, ServiceName, assertLocal, ensureEnvFile, readServiceEnv, resolveTargets, serviceDir } from './layout';

const children: ChildProcess[] = [];

function start(name: ServiceName, extra: Record<string, string> = {}) {
  // The service loads its own .env. A variable inherited from the shell would beat that file, so drop the ones the
  // file sets: what runs is exactly what services/<name>/.env says.
  const inherited: Record<string, string | undefined> = { ...process.env };
  for (const key of Object.keys(readServiceEnv(name))) delete inherited[key];

  const child = spawn(process.execPath, ['--import', 'tsx', 'src/main.ts'], {
    cwd: serviceDir(name),
    env: { ...inherited, NODE_ENV: 'development', HOST: '127.0.0.1', ...extra },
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
  for (const name of SERVICE_NAMES) {
    if (ensureEnvFile(name)) console.log(`[dev] created services/${name}/.env from .env.example`);
  }
  // Safety: this script writes demo accounts with a well-known password, so it only ever targets a local server,
  // and it refuses a layout where two services would share a database.
  const targets = resolveTargets();
  assertLocal(targets);
  console.log('[dev] databases (one per service, nothing else is touched):');
  for (const t of targets) console.log(`        ${t.owner.padEnd(11)} -> ${t.db}`);

  // Dev-only: the first admin account, created once by Identity from these two variables.
  // TRUST_PROXY=1: dev-only, so the API check can play different client addresses (X-Forwarded-For) and exercise the
  // per-address limits without locking this laptop out. A real deployment sets the hop count of ITS proxy (or leaves it unset).
  start('identity', { ADMIN_EMAIL, ADMIN_PASSWORD: DEV_PASSWORD, TRUST_PROXY: '1' });
  start('scheduling');
  start('billing');
  start('assistant');
  start('diagnostics', { LAB_ENABLED: '1' });
  start('content', { CONTENT_SEED: '1' });
  start('prescriptions');

  // /readyz asks each service's database, so "healthy" here means "can really serve".
  await waitFor('http://127.0.0.1:3002/readyz', 'identity');
  await waitFor('http://127.0.0.1:3001/readyz', 'scheduling');
  await waitFor('http://127.0.0.1:3003/readyz', 'billing');
  await waitFor('http://127.0.0.1:3004/readyz', 'assistant');
  await waitFor('http://127.0.0.1:3005/readyz', 'diagnostics');
  await waitFor('http://127.0.0.1:3006/readyz', 'content');
  await waitFor('http://127.0.0.1:3007/readyz', 'prescriptions');
  await seed();

  const db = (owner: string) => targets.find((t) => t.owner === owner)?.db ?? '?';
  console.log(`
==================== Health Hub dev stack is up ====================
 Identity    http://127.0.0.1:3002      Scheduling  http://127.0.0.1:3001
 Billing     http://127.0.0.1:3003      (sandbox gateway: no real money)
 Assistant   http://127.0.0.1:3004      (health guide; AI answers only with ASSISTANT_AI=anthropic)
 Diagnostics http://127.0.0.1:3005      (lab tests: book a visit, a doctor enters the results, pay at the centre)
 Content     http://127.0.0.1:3006      (home slides and notices; sample ones in an empty database; manage as the manager below)
 Prescriptions http://127.0.0.1:3007    (a doctor writes after a visit; the patient reads it and adds the medicines to reminders)

 MongoDB (one database per service, each with its own services/<name>/.env)
   ${db('identity').padEnd(24)} Identity    users, refresh_tokens, profile_members, profile_addresses
   ${db('scheduling').padEnd(24)} Scheduling  appointments, doctor_settings, processed_events
   ${db('billing').padEnd(24)} Billing     payments, wallets, topups
   ${db('assistant').padEnd(24)} Assistant   conversations, messages, assistant_settings
   ${db('diagnostics').padEnd(24)} Diagnostics lab_orders, lab_slots
   ${db('content').padEnd(24)} Content     banners, notices
   ${db('prescriptions').padEnd(24)} Prescriptions visits (from Scheduling's events), prescriptions
   ${db('bus').padEnd(24)} event bus   bus_subscriptions, bus_deliveries (stands in for RabbitMQ)

 DEV logins (password for all: ${DEV_PASSWORD})
   patient@careconnect.test   dr.rao@careconnect.test
   dr.shah@careconnect.test   dr.iyer@careconnect.test   ${ADMIN_EMAIL}
   manager@careconnect.test   (admin + patient: signs in to the app and sees Profile > Manage home content)
   labdoctor@careconnect.test (doctor + patient: signs in to the app and sees Profile > Lab desk: mark samples taken, enter results)

 Phone over USB:  adb reverse tcp:3001 tcp:3001 && adb reverse tcp:3002 tcp:3002 && adb reverse tcp:3003 tcp:3003 && adb reverse tcp:3004 tcp:3004 && adb reverse tcp:3005 tcp:3005 && adb reverse tcp:3006 tcp:3006 && adb reverse tcp:3007 tcp:3007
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
