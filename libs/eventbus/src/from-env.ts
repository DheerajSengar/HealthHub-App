import { createAmqpBus } from './amqp-bus';
import { MongoBus } from './mongo-bus';
import { EventBus } from './types';

/**
 * Picks the transport from the environment:
 *   EVENT_BUS=mongo | amqp | none   (default: amqp when AMQP_URL is set, otherwise mongo)
 *   mongo: BUS_MONGO_URL (default MONGO_URL), BUS_MONGO_DB (default "careconnect_bus").
 *          Every service must point at the SAME bus database for events to reach each other.
 *   amqp:  AMQP_URL
 * Returns null for "none" (events then stay in each service's outbox).
 */
export async function createBusFromEnv(env: NodeJS.ProcessEnv = process.env): Promise<EventBus | null> {
  const kind = (env.EVENT_BUS ?? (env.AMQP_URL ? 'amqp' : 'mongo')).toLowerCase();
  if (kind === 'none') return null;
  if (kind === 'amqp') {
    if (!env.AMQP_URL) throw new Error('EVENT_BUS=amqp needs AMQP_URL');
    return createAmqpBus({ url: env.AMQP_URL });
  }
  if (kind === 'mongo') {
    return MongoBus.connect({
      url: env.BUS_MONGO_URL ?? env.MONGO_URL ?? 'mongodb://127.0.0.1:27017/?directConnection=true',
      dbName: env.BUS_MONGO_DB ?? 'careconnect_bus',
    });
  }
  throw new Error(`Unknown EVENT_BUS "${kind}" (use mongo, amqp or none)`);
}
