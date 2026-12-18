import './load-env'; // first: this service's own .env, before anything reads its settings
import 'reflect-metadata';
import { NestFactory } from '@nestjs/core';
import { Module } from '@nestjs/common';
import { createBusFromEnv } from '@careconnect/eventbus';
import { corsOrigin, errorFields, hardenExpress, installShutdown, ipFloodGuard, mountHealth } from '@careconnect/platform';
import { AppointmentsController, DomainErrorFilter } from './appointments.controller';
import { client, config, connectDb, startOutboxRelay } from './infra';
import { log } from './log';
import { PAYMENT_EVENT_TYPES, handlePaymentEvent } from './payment-events';
import { closeStaleVisits, expireStaleHolds } from './repository';
import { USER_EVENT_TYPES, onUserDeleted } from './user-events';

@Module({ controllers: [AppointmentsController] })
class AppModule {}

async function bootstrap() {
  await connectDb();
  // Event bus: MongoDB transport in dev (no broker needed), RabbitMQ in production. See libs/eventbus.
  const bus = await createBusFromEnv();
  let stopRelay = () => {};
  if (bus) {
    await bus.subscribe('scheduling', [...PAYMENT_EVENT_TYPES, ...USER_EVENT_TYPES], (e) => (e.type === 'UserDeleted' ? onUserDeleted(e) : handlePaymentEvent(e)));
    stopRelay = startOutboxRelay(bus);
  } else {
    log.warn('EVENT_BUS=none: events stay in the outbox and nothing is consumed');
  }

  // Housekeeping: release unpaid holds, and close visits that never happened (the missed ones are refunded by Billing).
  const sweep = setInterval(() => {
    expireStaleHolds().catch((e) => log.error('hold expiry failed', errorFields(e)));
    closeStaleVisits()
      .then((r) => r.missed + r.completed > 0 && log.info('closed stale visits', r))
      .catch((e) => log.error('visit sweep failed', errorFields(e)));
  }, 30_000);

  const app = await NestFactory.create(AppModule, { logger: ['error', 'warn'] });
  const http = app.getHttpAdapter().getInstance();
  hardenExpress(http, { service: 'scheduling', log });
  // A coarse flood guard per address; real per-account limits live with their routes.
  http.use(ipFloodGuard(Number(process.env.IP_RATE_LIMIT_PER_MIN ?? 1200), 60_000));
  app.useGlobalFilters(new DomainErrorFilter());
  app.enableCors({ origin: corsOrigin(), methods: ['GET', 'POST', 'PUT'], allowedHeaders: ['Content-Type', 'Authorization', 'Idempotency-Key'] });
  mountHealth(http, () => client.db(config.mongoDb).command({ ping: 1 }));

  await app.listen(config.port, config.host);
  log.info('listening', { host: config.host, port: config.port, database: config.mongoDb });

  // Stop taking requests first, then the background work, then the connections (in that order).
  installShutdown(
    [
      { name: 'http', close: () => app.close() },
      { name: 'sweep', close: () => clearInterval(sweep) },
      { name: 'outbox relay', close: () => stopRelay() },
      { name: 'event bus', close: () => bus?.close() },
      { name: 'database', close: () => client.close() },
    ],
    log,
  );
}

bootstrap().catch((e) => {
  log.error('failed to start', errorFields(e));
  process.exit(1);
});
