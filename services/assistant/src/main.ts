import './load-env'; // first: this service's own .env, before anything reads its settings
import 'reflect-metadata';
import { Module } from '@nestjs/common';
import { NestFactory } from '@nestjs/core';
import { NonRetryableError, createBusFromEnv } from '@careconnect/eventbus';
import { forgetPerson } from './chat';
import { corsOrigin, errorFields, hardenExpress, installShutdown, ipFloodGuard, mountHealth } from '@careconnect/platform';
import { AssistantController, AssistantErrorFilter } from './assistant.controller';
import { client, config, connectDb } from './infra';
import { KNOWLEDGE } from './knowledge/articles';
import { aiWriter } from './llm';
import { visionAnalyser } from './vision';
import { log } from './log';
import { scanBody } from './scan';

@Module({ controllers: [AssistantController] })
class AppModule {}

async function bootstrap() {
  await connectDb();
  log.info(aiWriter() ? 'AI answers on (only for people who agreed)' : 'AI answers off: replies come straight from the health guide');
  log.info(visionAnalyser() ? 'photo scan on (only for people who agreed)' : 'photo scan off');
  if (!KNOWLEDGE.reviewed) log.warn('the health guide has NOT been reviewed by a doctor: not ready for real patients');

  // Identity announces deleted accounts; this service forgets that person's chats and settings.
  const bus = await createBusFromEnv();
  if (bus) {
    await bus.subscribe('assistant', ['UserDeleted'], async (e) => {
      const id = e.payload?.userId;
      if (typeof id !== 'string') throw new NonRetryableError('malformed UserDeleted event');
      await forgetPerson(id);
    });
  } else log.warn('EVENT_BUS=none: chats of deleted accounts are not removed');

  const app = await NestFactory.create(AppModule, { logger: ['error', 'warn'] });
  const http = app.getHttpAdapter().getInstance();
  hardenExpress(http, { service: 'assistant', log });
  http.use(ipFloodGuard(Number(process.env.IP_RATE_LIMIT_PER_MIN ?? 1200), 60_000));
  http.use('/v1/assistant/scan', scanBody()); // photos are bigger than the service's ordinary JSON limit
  app.useGlobalFilters(new AssistantErrorFilter());
  app.enableCors({ origin: corsOrigin(), methods: ['GET', 'POST', 'PUT', 'DELETE'], allowedHeaders: ['Content-Type', 'Authorization'] });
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
