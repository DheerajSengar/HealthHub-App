// ONE-OFF: copies the data from the old shared database into one database per service.
//   npm run db:split          (the services must be stopped)
//
// Safe by design:
//  - it only READS the old database; nothing is deleted or changed there, so it stays as a backup;
//  - a collection that already has documents in its new home is never overwritten (re-running is harmless);
//  - it refuses to run while a service is up, so no write can slip in halfway through;
//  - it only works against a local MongoDB.
import { MongoClient } from 'mongodb';
import { connect } from 'node:net';
import { LEGACY_DB, SERVICES, SERVICE_NAMES, assertLocal, resolveTargets } from './layout';

const isListening = (port: number) =>
  new Promise<boolean>((resolve) => {
    const s = connect({ port, host: '127.0.0.1' });
    s.once('connect', () => (s.destroy(), resolve(true)));
    s.once('error', () => resolve(false));
  });

async function main() {
  const targets = resolveTargets();
  assertLocal(targets);

  for (const name of SERVICE_NAMES) {
    if (await isListening(SERVICES[name].port)) {
      throw new Error(`${name} is still running on port ${SERVICES[name].port}. Stop the dev stack first, so nothing changes during the copy.`);
    }
  }

  const sourceUrl = process.env.LEGACY_MONGO_URL ?? targets[0].url;
  const source = new MongoClient(sourceUrl);
  await source.connect();
  const sourceDb = source.db(LEGACY_DB);
  const sourceNames = new Set((await sourceDb.listCollections().toArray()).map((c) => c.name));
  console.log(`copying from "${LEGACY_DB}" (read-only) into one database per service\n`);

  let failed = 0;
  try {
    for (const t of targets) {
      const client = new MongoClient(t.url);
      await client.connect();
      try {
        const targetDb = client.db(t.db);
        console.log(`${t.owner} -> ${t.db}`);
        for (const name of t.collections) {
          if (!sourceNames.has(name)) {
            console.log(`   ${name.padEnd(20)} nothing to copy`);
            continue;
          }
          const expected = await sourceDb.collection(name).countDocuments();
          const existing = await targetDb.collection(name).countDocuments();
          if (existing > 0) {
            const same = existing === expected;
            console.log(`   ${name.padEnd(20)} already has ${existing} documents (${same ? 'same as the old one' : `the old one has ${expected}`}): left as it is`);
            continue;
          }
          let copied = 0;
          const cursor = sourceDb.collection(name).find({});
          let batch: Record<string, unknown>[] = [];
          for await (const doc of cursor) {
            batch.push(doc as Record<string, unknown>);
            if (batch.length === 500) {
              await targetDb.collection(name).insertMany(batch as never[], { ordered: true });
              copied += batch.length;
              batch = [];
            }
          }
          if (batch.length) {
            await targetDb.collection(name).insertMany(batch as never[], { ordered: true });
            copied += batch.length;
          }
          const now = await targetDb.collection(name).countDocuments();
          const ok = now === expected;
          if (!ok) failed++;
          console.log(`   ${name.padEnd(20)} ${copied} copied, ${now} now there, ${expected} in the old one  ${ok ? 'OK' : 'MISMATCH'}`);
        }
      } finally {
        await client.close();
      }
    }
  } finally {
    await source.close();
  }

  console.log(
    failed === 0
      ? `\nDone. "${LEGACY_DB}" was not changed. Start the stack (npm start), run npm run db:report, and drop "${LEGACY_DB}" in Compass when you are happy.`
      : `\n${failed} collection(s) did not match. Do not use the new databases yet.`,
  );
  process.exit(failed === 0 ? 0 : 1);
}

main().catch((e) => {
  console.error(e instanceof Error ? e.message : e);
  process.exit(1);
});
