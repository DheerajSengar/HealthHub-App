import './load-env'; // first: this service's own .env, before anything reads its settings
import 'reflect-metadata';
import { Module } from '@nestjs/common';
import { NestFactory } from '@nestjs/core';
import { NonRetryableError, createBusFromEnv } from '@careconnect/eventbus';
import { corsOrigin, errorFields, hardenExpress, installShutdown, ipFloodGuard, mountHealth } from '@careconnect/platform';
import { DiagnosticsController, DiagnosticsErrorFilter } from './diagnostics.controller';
import { client, config, connectDb } from './infra';
import { log } from './log';
import { forgetPerson, labsOn } from './orders';

@Module({ controllers: [DiagnosticsController] })
class AppModule {}

async function bootstrap() {
  if (process.env.NODE_ENV === 'production' && process.env.LAB_ENABLED === '1' && !(process.env.LAB_CENTRE_NAME && process.env.LAB_CENTRE_ADDRESS)) {
    throw new Error('LAB_ENABLED=1 in production needs LAB_CENTRE_NAME and LAB_CENTRE_ADDRESS: patients are told where to go');
  }
  await connectDb();
  log.info(labsOn() ? 'lab on: people book a visit, a doctor enters the results' : 'no lab configured: booking is off');

  // Identity announces deleted accounts; this service forgets that person's lab orders.
  const bus = await createBusFromEnv();
  if (bus) {
    await bus.subscribe('diagnostics', ['UserDeleted'], async (e) => {
      const id = e.payload?.userId;
      if (typeof id !== 'string') throw new NonRetryableError('malformed UserDeleted event');
      await forgetPerson(id);
    });
  } else log.warn('EVENT_BUS=none: lab orders of deleted accounts are not removed');

  const app = await NestFactory.create(AppModule, { logger: ['error', 'warn'] });
  const http = app.getHttpAdapter().getInstance();
  hardenExpress(http, { service: 'diagnostics', log });
  http.use(ipFloodGuard(Number(process.env.IP_RATE_LIMIT_PER_MIN ?? 1200), 60_000));
  app.useGlobalFilters(new DiagnosticsErrorFilter());
  app.enableCors({ origin: corsOrigin(), methods: ['GET', 'POST'], allowedHeaders: ['Content-Type', 'Authorization'] });
  mountHealth(http, () => client.db(config.mongoDb).command({ ping: 1 }));

  await app.listen(config.port, config.host);
  log.info('listening', { host: config.host, port: config.port, database: config.mongoDb });

  installShutdown(
    [
      { name: 'http', close: () => app.close() },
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
