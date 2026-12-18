import './load-env'; // first: this service's own .env, before anything reads its settings
import 'reflect-metadata';
import { Module } from '@nestjs/common';
import { NestFactory } from '@nestjs/core';
import { corsOrigin, errorFields, hardenExpress, installShutdown, ipFloodGuard, mountHealth } from '@careconnect/platform';
import { ContentController, ContentErrorFilter } from './content.controller';
import { seedSample } from './content';
import { client, config, connectDb } from './infra';
import { log } from './log';

@Module({ controllers: [ContentController] })
class AppModule {}

async function bootstrap() {
  if (process.env.CONTENT_SEED === '1' && process.env.NODE_ENV === 'production') {
    throw new Error('CONTENT_SEED=1 is refused in production: real patients must not see invented announcements');
  }
  await connectDb();
  if (process.env.CONTENT_SEED === '1' && (await seedSample())) log.info('empty database: sample slides and a notice were added (development only)');

  const app = await NestFactory.create(AppModule, { logger: ['error', 'warn'] });
  const http = app.getHttpAdapter().getInstance();
  hardenExpress(http, { service: 'content', log });
  http.use(ipFloodGuard(Number(process.env.IP_RATE_LIMIT_PER_MIN ?? 1200), 60_000));
  app.useGlobalFilters(new ContentErrorFilter());
  app.enableCors({ origin: corsOrigin(), methods: ['GET', 'POST', 'PUT', 'DELETE'], allowedHeaders: ['Content-Type', 'Authorization'] });
  mountHealth(http, () => client.db(config.mongoDb).command({ ping: 1 }));

  await app.listen(config.port, config.host);
  log.info('listening', { host: config.host, port: config.port, database: config.mongoDb });
  installShutdown([{ name: 'http', close: () => app.close() }, { name: 'database', close: () => client.close() }], log);
}

bootstrap().catch((e) => {
  log.error('failed to start', errorFields(e));
  process.exit(1);
});