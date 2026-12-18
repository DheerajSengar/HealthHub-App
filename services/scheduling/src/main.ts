import './load-env'; // first: this service's own .env, before anything reads its settings
import 'reflect-metadata';
import { NestFactory } from '@nestjs/core';
import { Module } from '@nestjs/common';
import { createBusFromEnv } from '@careconnect/eventbus';
import { AppointmentsController, DomainErrorFilter } from './appointments.controller';
import { config, connectDb, startOutboxRelay } from './infra';
import { PAYMENT_EVENT_TYPES, handlePaymentEvent } from './payment-events';
import { expireStaleHolds } from './repository';

@Module({ controllers: [AppointmentsController] })
class AppModule {}

async function bootstrap() {
  await connectDb();
  // Event bus: MongoDB transport in dev (no broker needed), RabbitMQ in production. See libs/eventbus.
  const bus = await createBusFromEnv();
  if (bus) {
    await bus.subscribe('scheduling', PAYMENT_EVENT_TYPES, handlePaymentEvent);
    startOutboxRelay(bus);
  } else {
    console.warn('[scheduling] EVENT_BUS=none: events stay in the outbox and nothing is consumed');
  }
  setInterval(() => expireStaleHolds().catch((e) => console.error('expiry error', e)), 30_000);

  const app = await NestFactory.create(AppModule);
  app.useGlobalFilters(new DomainErrorFilter());
  app.enableShutdownHooks();
  app.getHttpAdapter().getInstance().disable('x-powered-by');

  // CORS: explicit allow-list; in non-production any localhost port (Flutter web dev server uses random ports).
  const allowed = (process.env.CORS_ORIGINS ?? '').split(',').map((s) => s.trim()).filter(Boolean);
  const dev = process.env.NODE_ENV !== 'production';
  app.enableCors({
    origin: (origin, cb) => cb(null, !origin || allowed.includes(origin) || (dev && /^http:\/\/localhost:\d+$/.test(origin))),
    methods: ['GET', 'POST', 'PUT'],
    allowedHeaders: ['Content-Type', 'Authorization', 'Idempotency-Key'],
  });

  app.getHttpAdapter().get('/healthz', (_req: unknown, res: { json: (b: unknown) => void }) => res.json({ ok: true }));
  await app.listen(config.port, config.host);
  console.log(`scheduling listening on ${config.host}:${config.port}, database ${config.mongoDb}`);
}

bootstrap().catch((e) => {
  console.error(e);
  process.exit(1);
});
