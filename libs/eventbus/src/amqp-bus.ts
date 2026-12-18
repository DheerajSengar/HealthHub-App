import * as amqp from 'amqplib';
import { Envelope, EventBus, Handler } from './types';

export interface AmqpBusOptions {
  url: string;
  exchange?: string;
}

/**
 * Production transport: RabbitMQ topic exchange, one durable queue per consumer, dead-letter exchange for failures.
 *
 * NOT yet exercised against a live broker (Docker is not available on the dev machine); the MongoBus is the
 * transport the tests cover. Known gap: a failing handler is dead-lettered on the first failure. Transient errors
 * should get delayed retries (a TTL retry queue) before this is used for real traffic.
 */
export async function createAmqpBus(opts: AmqpBusOptions): Promise<EventBus> {
  const exchange = opts.exchange ?? 'careconnect.events';
  const dlx = `${exchange}.dlx`;
  const conn = await amqp.connect(opts.url);
  const pub = await conn.createConfirmChannel();
  await pub.assertExchange(exchange, 'topic', { durable: true });
  await pub.assertExchange(dlx, 'fanout', { durable: true });

  return {
    publish: (e: Envelope) =>
      new Promise<void>((resolve, reject) =>
        pub.publish(exchange, e.type, Buffer.from(JSON.stringify(e)), { persistent: true }, (err) => (err ? reject(err) : resolve())),
      ),

    async subscribe(consumer: string, types: string[], handler: Handler) {
      const q = `${consumer}.events`;
      const ch = await conn.createChannel();
      await ch.assertExchange(exchange, 'topic', { durable: true });
      await ch.assertQueue(q, { durable: true, deadLetterExchange: dlx });
      await ch.assertQueue(`${q}.dead`, { durable: true });
      await ch.bindQueue(`${q}.dead`, dlx, '');
      for (const t of types) await ch.bindQueue(q, exchange, t);
      await ch.prefetch(10);
      await ch.consume(q, async (msg) => {
        if (!msg) return;
        try {
          await handler(JSON.parse(msg.content.toString()) as Envelope);
          ch.ack(msg);
        } catch (err) {
          console.error(`[eventbus] ${consumer}: handler failed, dead-lettering`, err instanceof Error ? err.message : err);
          ch.nack(msg, false, false);
        }
      });
    },

    async close() {
      await conn.close();
    },
  };
}
