import './load-env'; // first: this service's own .env, before anything reads its settings
import 'reflect-metadata';
import { NestFactory } from '@nestjs/core';
import { Module } from '@nestjs/common';
import { createBusFromEnv } from '@careconnect/eventbus';
import { BILLING_EVENT_TYPES, handleAppointmentEvent } from './events';
import { config, connectDb, startOutboxRelay } from './infra';
import { PaymentErrorFilter, PaymentsController, WalletController } from './payments.controller';
import { sandboxEnabled } from './provider';

@Module({ controllers: [PaymentsController, WalletController] })
class AppModule {}

async function bootstrap() {
  await connectDb();

  // Subscribe BEFORE serving traffic: events published while this service is down are kept for it, but only
  // once its subscription exists.
  const bus = await createBusFromEnv();
  if (bus) {
    await bus.subscribe('billing', BILLING_EVENT_TYPES, handleAppointmentEvent);
    startOutboxRelay(bus);
  } else {
    console.warn('[billing] EVENT_BUS=none: no payments will be created from bookings');
  }
  console.log(sandboxEnabled() ? '[billing] SANDBOX payments enabled (no real money)' : '[billing] no payment provider: pay endpoint returns 501');

  const app = await NestFactory.create(AppModule);
  app.useGlobalFilters(new PaymentErrorFilter());
  app.enableShutdownHooks();
  app.getHttpAdapter().getInstance().disable('x-powered-by');

  const allowed = (process.env.CORS_ORIGINS ?? '').split(',').map((s) => s.trim()).filter(Boolean);
  const dev = process.env.NODE_ENV !== 'production';
  app.enableCors({
    origin: (origin, cb) => cb(null, !origin || allowed.includes(origin) || (dev && /^http:\/\/localhost:\d+$/.test(origin))),
    methods: ['GET', 'POST'],
    allowedHeaders: ['Content-Type', 'Authorization'],
  });

  app.getHttpAdapter().get('/healthz', (_req: unknown, res: { json: (b: unknown) => void }) => res.json({ ok: true }));
  await app.listen(config.port, config.host);
  console.log(`billing listening on ${config.host}:${config.port}, database ${config.mongoDb}`);
}

bootstrap().catch((e) => {
  console.error(e);
  process.exit(1);
});
