import './load-env'; // first: this service's own .env, before anything reads its settings
import 'reflect-metadata';
import { NestFactory } from '@nestjs/core';
import { Module } from '@nestjs/common';
import { createBusFromEnv } from '@careconnect/eventbus';
import { corsOrigin, errorFields, hardenExpress, installShutdown, ipFloodGuard, mountHealth } from '@careconnect/platform';
import { BILLING_EVENT_TYPES, handleAppointmentEvent } from './events';
import { client, config, connectDb, startOutboxRelay } from './infra';
import { log } from './log';
import { AccountController, PaymentErrorFilter, PaymentsController, WalletController, WebhookController } from './payments.controller';
import { getProvider } from './provider';

@Module({ controllers: [PaymentsController, WalletController, AccountController, WebhookController] })
class AppModule {}

async function bootstrap() {
  await connectDb();

  // Subscribe BEFORE serving traffic: events published while this service is down are kept for it, but only
  // once its subscription exists.
  const bus = await createBusFromEnv();
  let stopRelay = () => {};
  if (bus) {
    await bus.subscribe('billing', BILLING_EVENT_TYPES, handleAppointmentEvent);
    stopRelay = startOutboxRelay(bus);
  } else {
    log.warn('EVENT_BUS=none: no payments will be created from bookings');
  }
  const gateway = getProvider(); // stops the service here when the Razorpay settings are incomplete or unsafe
  log.info(gateway?.name === 'razorpay' ? 'Razorpay gateway enabled' : gateway ? 'SANDBOX payments enabled (no real money)' : 'no payment provider: pay endpoint returns 501');

  const app = await NestFactory.create(AppModule, { logger: ['error', 'warn'], rawBody: true }); // rawBody: the webhook signature covers the exact bytes
  const http = app.getHttpAdapter().getInstance();
  hardenExpress(http, { service: 'billing', log });
  // A coarse flood guard per address; real per-account limits live with their routes.
  http.use(ipFloodGuard(Number(process.env.IP_RATE_LIMIT_PER_MIN ?? 1200), 60_000));
  app.useGlobalFilters(new PaymentErrorFilter());
  app.enableCors({ origin: corsOrigin(), methods: ['GET', 'POST'], allowedHeaders: ['Content-Type', 'Authorization'] });
  mountHealth(http, () => client.db(config.mongoDb).command({ ping: 1 }));

  await app.listen(config.port, config.host);
  log.info('listening', { host: config.host, port: config.port, database: config.mongoDb });

  // Stop taking requests first, then the background work, then the connections (in that order).
  installShutdown(
    [
      { name: 'http', close: () => app.close() },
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
