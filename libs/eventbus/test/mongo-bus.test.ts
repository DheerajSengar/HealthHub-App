// MongoBus against a real in-memory MongoDB (standalone, like the user's server).
import { after, before, test } from 'node:test';
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { MongoMemoryServer } from 'mongodb-memory-server';
import { MongoBus, NonRetryableError } from '../src';
import type { Envelope } from '../src';

let mongo: MongoMemoryServer;
const buses: MongoBus[] = [];
const quiet = () => {};

const evt = (type: string, extra: Record<string, unknown> = {}, eventId = randomUUID()): Envelope => ({
  eventId,
  type,
  version: 1,
  occurredAt: new Date().toISOString(),
  payload: { ...extra },
});

async function newBus(dbName: string, opts: Partial<Parameters<typeof MongoBus.connect>[0]> = {}) {
  const bus = await MongoBus.connect({ url: mongo.getUri(), dbName, pollMs: 20, backoffMs: () => 30, onError: quiet, ...opts });
  buses.push(bus);
  return bus;
}

const until = async (cond: () => boolean | Promise<boolean>, ms = 4000) => {
  const end = Date.now() + ms;
  while (Date.now() < end) {
    if (await cond()) return;
    await new Promise((r) => setTimeout(r, 15));
  }
  assert.fail('condition not met in time');
};

before(async () => {
  mongo = await MongoMemoryServer.create();
});
after(async () => {
  await Promise.allSettled(buses.map((b) => b.close()));
  await mongo?.stop();
});

test('an event reaches every subscribed consumer, and only the types they asked for', async () => {
  const bus = await newBus('t_fanout');
  const a: string[] = [];
  const b: string[] = [];
  await bus.subscribe('a', ['Ping'], async (e) => void a.push(e.type));
  await bus.subscribe('b', ['Ping', 'Pong'], async (e) => void b.push(e.type));

  await bus.publish(evt('Ping'));
  await bus.publish(evt('Pong'));
  await bus.publish(evt('Other'));

  await until(() => a.length === 1 && b.length === 2);
  assert.deepEqual(a, ['Ping']);
  assert.deepEqual(b.sort(), ['Ping', 'Pong']);
});

test('publishing the same event twice delivers it once (an outbox relay may retry)', async () => {
  const bus = await newBus('t_dedupe');
  const seen: string[] = [];
  await bus.subscribe('c', ['X'], async (e) => void seen.push(e.eventId));
  const e = evt('X');
  await bus.publish(e);
  await bus.publish(e);
  await bus.publish(e);
  await until(() => seen.length >= 1);
  await new Promise((r) => setTimeout(r, 150));
  assert.equal(seen.length, 1);
});

test('events published while a consumer is down wait for it (the subscription outlives the process)', async () => {
  const producer = await newBus('t_down');
  const first = await newBus('t_down');
  await first.subscribe('notify', ['Held'], async () => {});
  await first.close(); // consumer goes down

  await producer.publish(evt('Held', { n: 1 }));
  await producer.publish(evt('Held', { n: 2 }));

  const got: unknown[] = [];
  const restarted = await newBus('t_down');
  await restarted.subscribe('notify', ['Held'], async (e) => void got.push(e.payload.n));
  await until(() => got.length === 2);
  assert.deepEqual(got, [1, 2], 'delivered in publish order');
});

test('a failing handler is retried with backoff and succeeds; the event is delivered successfully exactly once', async () => {
  const bus = await newBus('t_retry');
  let calls = 0;
  const ok: string[] = [];
  await bus.subscribe('flaky', ['Job'], async (e) => {
    calls++;
    if (calls < 3) throw new Error('database blip');
    ok.push(e.eventId);
  });
  await bus.publish(evt('Job'));
  await until(() => ok.length === 1);
  assert.equal(calls, 3);
  await new Promise((r) => setTimeout(r, 150));
  assert.equal(calls, 3, 'no further deliveries after success');
  assert.equal(await bus.pendingCount('flaky'), 0);
});

test('after maxAttempts the event is dead-lettered, and can be replayed once fixed', async () => {
  const bus = await newBus('t_dead', { maxAttempts: 3 });
  let broken = true;
  let calls = 0;
  const ok: string[] = [];
  await bus.subscribe('strict', ['Job'], async (e) => {
    calls++;
    if (broken) throw new Error('still broken');
    ok.push(e.eventId);
  });
  const e = evt('Job');
  await bus.publish(e);
  await until(async () => (await bus.deadLetters('strict')).length === 1);
  assert.equal(calls, 3);
  const [dead] = await bus.deadLetters('strict');
  assert.equal(dead.eventId, e.eventId);
  assert.match(dead.lastError ?? '', /still broken/);

  broken = false;
  assert.equal(await bus.replayDead('strict'), 1);
  await until(() => ok.length === 1);
  assert.equal((await bus.deadLetters('strict')).length, 0);
});

test('NonRetryableError skips the retries and goes straight to the dead-letter store', async () => {
  const bus = await newBus('t_fatal');
  let calls = 0;
  await bus.subscribe('picky', ['Bad'], async () => {
    calls++;
    throw new NonRetryableError('unknown appointment');
  });
  await bus.publish(evt('Bad'));
  await until(async () => (await bus.deadLetters('picky')).length === 1);
  assert.equal(calls, 1);
});

test('one slow or failing event does not lose or reorder the events behind it for other consumers', async () => {
  const bus = await newBus('t_isolation');
  const good: number[] = [];
  await bus.subscribe('bad', ['N'], async () => {
    throw new NonRetryableError('nope');
  });
  await bus.subscribe('good', ['N'], async (e) => void good.push(e.payload.n as number));
  for (let n = 1; n <= 5; n++) await bus.publish(evt('N', { n }));
  await until(() => good.length === 5);
  assert.deepEqual(good, [1, 2, 3, 4, 5]);
});

test('two instances of one consumer share the work: every event is handled by exactly one of them', async () => {
  const x = await newBus('t_scale');
  const y = await newBus('t_scale');
  const handled: string[] = [];
  const handler = (who: string) => async (e: Envelope) => {
    await new Promise((r) => setTimeout(r, 5));
    handled.push(`${e.eventId}`);
    void who;
  };
  await x.subscribe('worker', ['W'], handler('x'));
  await y.subscribe('worker', ['W'], handler('y'));
  const ids: string[] = [];
  for (let i = 0; i < 20; i++) {
    const e = evt('W');
    ids.push(e.eventId);
    await x.publish(e);
  }
  await until(() => handled.length >= 20);
  await new Promise((r) => setTimeout(r, 150));
  assert.equal(handled.length, 20);
  assert.deepEqual([...new Set(handled)].sort(), [...ids].sort());
});

test('a claim whose lease expired (crashed instance) is picked up again', async () => {
  const bus = await newBus('t_lease', { leaseMs: 60, maxAttempts: 5 });
  let first = true;
  const done: string[] = [];
  await bus.subscribe('crashy', ['L'], async (e) => {
    if (first) {
      first = false;
      await new Promise((r) => setTimeout(r, 400)); // "hangs": longer than the lease
    }
    done.push(e.eventId);
  });
  await bus.publish(evt('L'));
  // The hung attempt keeps this instance busy, so start a second instance that can take over after the lease.
  const helper = await newBus('t_lease', { leaseMs: 60 });
  await helper.subscribe('crashy', ['L'], async (e) => void done.push(e.eventId));
  await until(() => done.length >= 1);
});

test('events nobody subscribed to are dropped, not stored forever', async () => {
  const bus = await newBus('t_none');
  await bus.publish(evt('Nobody'));
  const late: string[] = [];
  await bus.subscribe('late', ['Nobody'], async (e) => void late.push(e.eventId));
  await new Promise((r) => setTimeout(r, 150));
  assert.equal(late.length, 0);
});
