import './load-env'; // first: this service's own .env, before anything reads its settings
import { MongoClient } from 'mongodb';
import { WindowLimiter, errorFields, installShutdown } from '@careconnect/platform';
import { loadSigningKey } from './keys';
import { RateLimiter } from './rate-limiter';
import { TokenService } from './tokens';
import { UserService } from './users';
import { ProfileService } from './profile';
import { createApp, log } from './http';

/** A number setting that must be a non-negative integer; anything else stops the service at start-up instead of misbehaving later. */
function intSetting(name: string, fallback: number): number {
  const raw = process.env[name];
  if (raw === undefined || raw === '') return fallback;
  const n = Number(raw);
  if (!Number.isInteger(n) || n < 0) throw new Error(`${name} must be a whole number, got "${raw}"`);
  return n;
}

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
  const users = new UserService(db, tokens, new RateLimiter(), {
    reuseGraceMs: intSetting('REFRESH_REUSE_GRACE_SEC', 20) * 1000,
    ipFailureLimiter: new WindowLimiter(intSetting('LOGIN_FAILURES_PER_IP_15MIN', 30), 15 * 60_000),
    registerLimiter: new WindowLimiter(intSetting('REGISTER_LIMIT_PER_IP_HOUR', 30), 60 * 60_000),
  });
  await users.ensureIndexes();
  const profile = new ProfileService(db);
  await profile.ensureIndexes();

  // First admin: created once from env. Never logged; remove the variables afterwards.
  const adminEmail = process.env.ADMIN_EMAIL;
  const adminPassword = process.env.ADMIN_PASSWORD;
  if (adminEmail && adminPassword && !(await users.hasUser(adminEmail))) {
    await users.adminCreate(adminEmail, adminPassword, 'Administrator', ['admin']);
    log.info('bootstrap admin created');
  }

  const app = await createApp({ users, tokens, profile }, { ready: () => db.command({ ping: 1 }) });
  const host = process.env.HOST ?? '0.0.0.0';
  await app.listen(port, host);
  log.info('listening', { host, port, issuer, database: dbName });

  // Stop taking requests first, then close the database.
  installShutdown(
    [
      { name: 'http', close: () => app.close() },
      { name: 'database', close: () => client.close() },
    ],
    log,
  );
}

bootstrap().catch((e) => {
  log.error('failed to start', errorFields(e));
  process.exit(1);
});
