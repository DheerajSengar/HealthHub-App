import './load-env'; // first: this service's own .env, before anything reads its settings
import 'reflect-metadata';
import { Module } from '@nestjs/common';
import { NestFactory } from '@nestjs/core';
import { createBusFromEnv } from '@careconnect/eventbus';
import { corsOrigin, errorFields, hardenExpress, installShutdown, ipFloodGuard, mountHealth } from '@careconnect/platform';
import { EVENT_TYPES, handleEvent } from './events';
import { client, config, connectDb } from './infra';
import { log } from './log';
import { DoctorPrescriptionsController, PatientPrescriptionsController, PrescriptionsErrorFilter } from './prescriptions.controller';

@Module({ controllers: [PatientPrescriptionsController, DoctorPrescriptionsController] })
class AppModule {}

async function bootstrap() {
  await connectDb();

  // Scheduling says who each visit is between and how far it got; Identity says which accounts were deleted.
  const bus = await createBusFromEnv();
  if (bus) await bus.subscribe('prescriptions', EVENT_TYPES, handleEvent);
  else log.warn('EVENT_BUS=none: no doctor can write a prescription (visits never arrive) and deleted accounts are not detached');

  const app = await NestFactory.create(AppModule, { logger: ['error', 'warn'] });
  const http = app.getHttpAdapter().getInstance();
  hardenExpress(http, { service: 'prescriptions', log });
  http.use(ipFloodGuard(Number(process.env.IP_RATE_LIMIT_PER_MIN ?? 1200), 60_000));
  app.useGlobalFilters(new PrescriptionsErrorFilter());
  app.enableCors({ origin: corsOrigin(), methods: ['GET', 'POST', 'PUT'], allowedHeaders: ['Content-Type', 'Authorization'] });
  mountHealth(http, () => client.db(config.mongoDb).command({ ping: 1 }));

  await app.listen(config.port, config.host);
  log.info('listening', { host: config.host, port: config.port, database: config.mongoDb });
  installShutdown(
    [{ name: 'http', close: () => app.close() }, { name: 'event bus', close: () => bus?.close() }, { name: 'database', close: () => client.close() }],
    log,
  );
}

bootstrap().catch((e) => {
  log.error('failed to start', errorFields(e));
  process.exit(1);
});