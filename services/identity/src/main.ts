import './load-env'; // first: this service's own .env, before anything reads its settings
import { MongoClient } from 'mongodb';
import { loadSigningKey } from './keys';
import { RateLimiter } from './rate-limiter';
import { TokenService } from './tokens';
import { UserService } from './users';
import { ProfileService } from './profile';
import { createApp } from './http';

async function bootstrap() {
  const port = Number(process.env.PORT ?? 3002);
  const issuer = process.env.JWT_ISSUER ?? `http://localhost:${port}`;
  const client = new MongoClient(process.env.MONGO_URL ?? 'mongodb://localhost:27017/?directConnection=true');
  await client.connect();
  // Identity owns its own database; no other service reads or writes it. The prefix keeps it apart from other
  // projects that may share the same MongoDB server.
  const dbName = process.env.MONGO_DB ?? 'careconnect_identity';
  const db = client.db(dbName);

  const tokens = new TokenService(await loadSigningKey(), issuer);
  const users = new UserService(db, tokens, new RateLimiter());
  await users.ensureIndexes();
  const profile = new ProfileService(db);
  await profile.ensureIndexes();

  // First admin: created once from env. Never logged; remove the variables afterwards.
  const adminEmail = process.env.ADMIN_EMAIL;
  const adminPassword = process.env.ADMIN_PASSWORD;
  if (adminEmail && adminPassword && !(await users.hasUser(adminEmail))) {
    await users.adminCreate(adminEmail, adminPassword, 'Administrator', ['admin']);
    console.log('[identity] bootstrap admin created');
  }

  const app = await createApp({ users, tokens, profile });
  app.enableShutdownHooks();
  const host = process.env.HOST ?? '0.0.0.0';
  await app.listen(port, host);
  console.log(`identity listening on ${host}:${port}, issuer ${issuer}, database ${dbName}`);
}

bootstrap().catch((e) => {
  console.error(e);
  process.exit(1);
});
