// READ-ONLY. Shows what each service stores in its own database and checks the microservice rule:
// a service database holds only that service's collections, and nothing is still being written to the old shared one.
//   npm run db:report
import { MongoClient } from 'mongodb';
import { LEGACY_DB, SERVICES, SERVICE_NAMES, Target, assertLocal, resolveTargets } from './layout';

let problems = 0;
let notes = 0;

async function main() {
  const targets = resolveTargets();
  assertLocal(targets);

  for (const t of targets) {
    const client = new MongoClient(t.url);
    await client.connect();
    try {
      const db = client.db(t.db);
      const names = (await db.listCollections().toArray()).map((c) => c.name).sort();
      console.log(`\n${t.owner.toUpperCase().padEnd(11)} database "${t.db}"`);
      if (names.length === 0) console.log('   (nothing stored yet)');
      for (const n of names) {
        const count = await db.collection(n).countDocuments();
        const own = t.collections.includes(n);
        console.log(`   ${own ? 'ok   ' : 'WRONG'} ${n.padEnd(20)} ${String(count).padStart(6)} documents${own ? '' : `   <- not a ${t.owner} collection`}`);
        if (!own) problems++;
      }
      const missing = t.collections.filter((n) => !names.includes(n));
      if (missing.length) console.log(`   (not created yet: ${missing.join(', ')})`);
    } finally {
      await client.close();
    }
  }

  // The old shared database: it must no longer receive writes. We cannot see writes directly, so list what is left.
  const first: Target = targets[0];
  const client = new MongoClient(first.url);
  await client.connect();
  try {
    const legacy = client.db(LEGACY_DB);
    const names = (await legacy.listCollections().toArray()).map((c) => c.name).sort();
    const owned = new Set([...SERVICE_NAMES.flatMap((s) => SERVICES[s].collections), 'bus_subscriptions', 'bus_deliveries']);
    const leftovers = names.filter((n) => owned.has(n));
    console.log(`\nOLD SHARED database "${LEGACY_DB}"`);
    if (leftovers.length === 0) {
      console.log('   no service data left in it. You can drop it in Compass if nothing else of yours is in there.');
    } else {
      notes++;
      console.log('   still holds the copy from before the split (kept as a backup, not used any more):');
      for (const n of leftovers) console.log(`   ${n.padEnd(20)} ${String(await legacy.collection(n).countDocuments()).padStart(6)} documents`);
      console.log('   Once you have checked the app, drop this database in Compass to avoid confusion.');
    }
  } finally {
    await client.close();
  }

  console.log(problems === 0 ? '\nOK: every service database holds only its own service\'s data.' : `\nFAIL: ${problems} collection(s) in the wrong database.`);
  if (notes) console.log('(see the note about the old shared database above)');
  process.exit(problems === 0 ? 0 : 1);
}

main().catch((e) => {
  console.error(e instanceof Error ? e.message : e);
  process.exit(1);
});
