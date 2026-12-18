import './load-env'; // first: this service's own .env, before anything reads its settings
import 'reflect-metadata';
import { Module } from '@nestjs/common';
import { NestFactory } from '@nestjs/core';
import { NonRetryableError, createBusFromEnv } from '@careconnect/eventbus';
import { corsOrigin, errorFields, hardenExpress, installShutdown, ipFloodGuard, mountHealth } from '@careconnect/platform';
import { DiagnosticsController, DiagnosticsErrorFilter } from './diagnostics.controller';
import { client, config, connectDb } from './infra';
import { log } from './log';
import { advanceDue, forgetPerson, labDemoOn } from './orders';

@Module({ controllers: [DiagnosticsController] })
class AppModule {}

async function bootstrap() {
  if (process.env.LAB_DEMO === '1' && process.env.NODE_ENV === 'production') {
    throw new Error('LAB_DEMO=1 is refused in production: real patients must never receive invented results');
  }
  await connectDb();
  log.info(labDemoOn() ? 'DEMO lab on: orders move along by themselves and reports hold made-up values' : 'no lab configured: booking is off');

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

  // The simulated lab: a stand-in for a partner laboratory's updates. Only runs in development.
  const timer = labDemoOn()
    ? setInterval(() => advanceDue().catch((e) => log.error('lab step failed', errorFields(e))), 5000)
    : undefined;
  timer?.unref();

  installShutdown(
    [
      { name: 'lab simulator', close: () => clearInterval(timer) },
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
