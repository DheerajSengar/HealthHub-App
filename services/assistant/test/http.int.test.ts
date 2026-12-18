// The Assistant over HTTP, on an in-memory MongoDB and with a fake AI writer (no network, no cost).
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { Server, createServer } from 'node:http';
import { after, before, beforeEach, test } from 'node:test';
import type { INestApplication } from '@nestjs/common';
import { SignJWT, exportJWK, generateKeyPair } from 'jose';
import { MongoMemoryServer } from 'mongodb-memory-server';
import type { AiRequest } from '../src/llm';

let mongo: MongoMemoryServer;
let jwks: Server;
let app: INestApplication;
let base = '';
let infra: typeof import('../src/infra');
let llm: typeof import('../src/llm');
let privateKey: CryptoKey;
const ISSUER = 'http://identity.test';

const mint = (sub: string, o: { role?: string; aud?: string } = {}) =>
  new SignJWT({ realm_access: { roles: [o.role ?? 'patient'] } }).setProtectedHeader({ alg: 'RS256', kid: 'k1' }).setIssuedAt().setIssuer(ISSUER).setAudience(o.aud ?? 'careconnect').setSubject(sub).setExpirationTime('10m').sign(privateKey);

async function call(method: string, path: string, token?: string, body?: unknown) {
  const r = await fetch(`${base}/v1/assistant${path}`, { method, headers: { 'content-type': 'application/json', ...(token ? { authorization: `Bearer ${token}` } : {}) }, body: body === undefined ? undefined : JSON.stringify(body) });
  const text = await r.text();
  return { status: r.status, json: text ? JSON.parse(text) : null, headers: r.headers };
}
/** A fresh person per test keeps limits and history apart. */
async function person() {
  const id = `pat-${randomUUID()}`;
  const token = await mint(id);
  const ask = (conversationId: string, text: string, messageId: string = randomUUID()) => call('POST', '/messages', token, { conversationId, messageId, text });
  return { id, token, ask };
}

before(async () => {
  const pair = await generateKeyPair('RS256');
  privateKey = pair.privateKey;
  const jwk = { ...(await exportJWK(pair.publicKey)), kid: 'k1', alg: 'RS256', use: 'sig' };
  jwks = createServer((_q, res) => res.setHeader('content-type', 'application/json').end(JSON.stringify({ keys: [jwk] })));
  await new Promise<void>((r) => jwks.listen(0, '127.0.0.1', r));
  mongo = await MongoMemoryServer.create();
  Object.assign(process.env, { MONGO_URL: mongo.getUri(), MONGO_DB: 'assistant_test', JWT_ISSUER: ISSUER, JWKS_URL: `http://127.0.0.1:${(jwks.address() as { port: number }).port}/jwks.json`, AI_ANSWERS_PER_DAY: '3' });
  infra = await import('../src/infra');
  llm = await import('../src/llm');
  await infra.connectDb();
  const { NestFactory } = require('@nestjs/core');
  const { Module } = require('@nestjs/common');
  const { AssistantController, AssistantErrorFilter } = await import('../src/assistant.controller');
  class TestModule {}
  Module({ controllers: [AssistantController] })(TestModule);
  app = await NestFactory.create(TestModule, { logger: ['error'] });
  app.useGlobalFilters(new AssistantErrorFilter());
  await app.listen(0);
  base = `http://127.0.0.1:${(app.getHttpServer().address() as { port: number }).port}`;
});
beforeEach(() => llm.setAiWriterForTests(null));
after(async () => {
  await app?.close();
  await infra?.client.close();
  await mongo?.stop();
  await new Promise((r) => jwks?.close(r));
});

test('a question is answered from the guide with its source, and the conversation is kept', async () => {
  const p = await person();
  const c = randomUUID();
  const r = await p.ask(c, 'I have had fever since yesterday');
  assert.equal(r.status, 200);
  assert.equal(r.json.reply.kind, 'answer');
  assert.equal(r.json.reply.engine, 'guide');
  assert.equal(r.json.reply.sources[0].id, 'fever');
  assert.match(r.json.reply.text, /When to see a doctor/);

  await p.ask(c, 'how long does it last');
  const open = await call('GET', `/conversations/${c}`, p.token);
  assert.deepEqual(open.json.messages.map((m: any) => m.role), ['user', 'assistant', 'user', 'assistant']);
  assert.equal(open.json.messages[3].sources[0].id, 'fever', 'the follow-up stayed on the topic');
  assert.deepEqual(open.json.topics, ['Fever in adults']);
  const list = await call('GET', '/conversations', p.token);
  assert.equal(list.json.conversations[0].title, 'I have had fever since yesterday');
});

test('sending the same message again (lost connection, double tap) stores and answers it once', async () => {
  const p = await person();
  const c = randomUUID();
  const m = randomUUID();
  const all = await Promise.all([p.ask(c, 'what is dengue', m), p.ask(c, 'what is dengue', m), p.ask(c, 'what is dengue', m)]);
  for (const r of all) {
    assert.equal(r.status, 200);
    assert.equal(r.json.reply.at, all[0].json.reply.at);
  }
  assert.equal(await infra.col.messages().countDocuments({ userId: p.id }), 2);
  assert.equal((await p.ask(c, 'something else', m)).status, 422);
});

test('another person can neither read, delete, rate nor add to my conversation', async () => {
  const [a, b] = [await person(), await person()];
  const c = randomUUID();
  const m = randomUUID();
  await a.ask(c, 'I have piles', m);
  assert.equal((await call('GET', `/conversations/${c}`, b.token)).status, 404);
  assert.equal((await call('DELETE', `/conversations/${c}`, b.token)).status, 404);
  assert.equal((await call('PUT', `/messages/${m}/feedback`, b.token, { helpful: true })).status, 404);
  await b.ask(c, 'what is migraine', m); // same ids, but B's own conversation
  assert.equal((await call('GET', `/conversations/${c}`, a.token)).json.messages.length, 2);
  assert.equal((await call('GET', `/conversations/${c}`, b.token)).json.messages[0].text, 'what is migraine');
});

test('delete really deletes: one conversation, then everything, for this person only', async () => {
  const [a, b] = [await person(), await person()];
  const [c1, c2, c3] = [randomUUID(), randomUUID(), randomUUID()];
  await a.ask(c1, 'what is dengue');
  await a.ask(c2, 'what is malaria');
  await b.ask(c3, 'what is asthma');
  assert.equal((await call('DELETE', `/conversations/${c1}`, a.token)).status, 204);
  assert.equal((await call('GET', `/conversations/${c1}`, a.token)).status, 404);
  assert.equal(await infra.col.messages().countDocuments({ userId: a.id }), 2);
  assert.equal((await call('DELETE', '/conversations', a.token)).status, 204);
  assert.equal(await infra.col.messages().countDocuments({ userId: a.id }), 0);
  assert.equal(await infra.col.messages().countDocuments({ userId: b.id }), 2);
});

test('a conversation deleted while its answer is being written does not come back', async () => {
  const p = await person();
  await call('PUT', '/consent', p.token, { ai: true });
  const c = randomUUID();
  llm.setAiWriterForTests({ write: async () => (await call('DELETE', `/conversations/${c}`, p.token), 'late answer') });
  assert.equal((await p.ask(c, 'what is dengue')).status, 404);
  assert.equal(await infra.col.messages().countDocuments({ userId: p.id }), 0);
});

test('the AI writer is used only after consent, gets only guide passages, and consent can be withdrawn', async () => {
  const p = await person();
  const seen: AiRequest[] = [];
  llm.setAiWriterForTests({ write: async (r) => (seen.push(r), 'A short AI answer.') });
  const c = randomUUID();

  const first = await call('GET', '', p.token);
  assert.deepEqual([first.json.aiAvailable, first.json.aiConsent, first.json.reviewed], [true, null, false]);
  assert.equal((await p.ask(c, 'what is dengue')).json.reply.engine, 'guide');
  await call('PUT', '/consent', p.token, { ai: false });
  await p.ask(c, 'what is malaria');
  assert.equal(seen.length, 0, 'nothing may leave the server without a yes');

  await call('PUT', '/consent', p.token, { ai: true });
  const r = await p.ask(c, 'what is typhoid');
  assert.equal(r.json.reply.engine, 'ai');
  assert.equal(r.json.reply.text, 'A short AI answer.');
  assert.ok(seen[0].passages.some((x) => x.title === 'Typhoid'));
  assert.doesNotMatch(JSON.stringify(seen), new RegExp(p.id), 'who is asking is never sent');

  await call('PUT', '/consent', p.token, { ai: false });
  assert.equal((await p.ask(c, 'what is asthma')).json.reply.engine, 'guide');
  assert.equal(seen.length, 1);
});

test('when the AI fails, or its daily quota is used up, the guide answers instead', async () => {
  const p = await person();
  await call('PUT', '/consent', p.token, { ai: true });
  const c = randomUUID();
  llm.setAiWriterForTests({ write: async () => null });
  assert.equal((await p.ask(c, 'what is dengue')).json.reply.engine, 'guide');
  llm.setAiWriterForTests({ write: async () => 'ai' });
  const engines: string[] = [];
  for (const q of ['what is malaria', 'what is asthma', 'what is typhoid']) engines.push((await p.ask(c, q)).json.reply.engine);
  assert.deepEqual(engines, ['ai', 'ai', 'guide']); // quota of 3 includes the failed one
});

test('emergencies and crises get fixed text and never reach the AI; unknown topics are not guessed', async () => {
  const p = await person();
  await call('PUT', '/consent', p.token, { ai: true });
  let calls = 0;
  llm.setAiWriterForTests({ write: async () => (calls++, 'ai') });
  const c = randomUUID();
  const e = await p.ask(c, 'I have chest pain and sweating');
  assert.equal(e.json.reply.kind, 'emergency');
  assert.match(e.json.reply.text, /112/);
  const s = await p.ask(c, 'I want to die');
  assert.equal(s.json.reply.kind, 'crisis');
  assert.match(s.json.reply.text, /14416/);
  assert.equal((await p.ask(c, 'who won the cricket world cup')).json.reply.kind, 'unknown');
  assert.equal((await p.ask(c, 'hello')).json.reply.kind, 'smalltalk');
  assert.equal(calls, 0);
});

test('over the message limit: 429 for ordinary questions, but an emergency is still answered', async () => {
  const p = await person();
  const c = randomUUID();
  for (let i = 0; i < 30; i++) assert.equal((await p.ask(c, 'hello')).status, 200);
  const r = await p.ask(c, 'what is dengue');
  assert.equal(r.status, 429);
  assert.ok(Number(r.headers.get('retry-after')) > 0);
  assert.equal((await p.ask(c, "I can't breathe")).json.reply.kind, 'emergency');
});

test('bad input is a clear 4xx; no token, wrong audience and doctors are refused', async () => {
  const p = await person();
  const c = randomUUID();
  for (const body of [{}, { conversationId: 'x', messageId: randomUUID(), text: 'hi' }, { conversationId: c, messageId: { $ne: 1 }, text: 'hi' }, { conversationId: c, messageId: randomUUID(), text: { $gt: '' } }, { conversationId: c, messageId: randomUUID(), text: ' \n ' }, { conversationId: c, messageId: randomUUID(), text: 'x'.repeat(1001) }]) {
    assert.equal((await call('POST', '/messages', p.token, body)).status, 400, JSON.stringify(body).slice(0, 80));
  }
  assert.equal((await call('PUT', '/consent', p.token, { ai: 'yes' })).status, 400);
  assert.equal((await call('GET', '/conversations/not-a-uuid', p.token)).status, 400);
  assert.equal((await call('GET', '')).status, 401);
  assert.equal((await call('GET', '', await mint('x', { aud: 'other' }))).status, 401);
  assert.equal((await call('GET', '', await mint('d', { role: 'doctor' }))).status, 403);
});

test('feedback is stored on the answer', async () => {
  const p = await person();
  const c = randomUUID();
  const m = randomUUID();
  await p.ask(c, 'what is dengue', m);
  assert.equal((await call('PUT', `/messages/${m}/feedback`, p.token, { helpful: false })).status, 200);
  assert.equal((await call('GET', `/conversations/${c}`, p.token)).json.messages[1].helpful, false);
});

test('when an account is deleted the assistant forgets that person\u2019s chats and settings, and only theirs', async () => {
  const chat = await import('../src/chat');
  const gone = await person();
  const stays = await person();
  await gone.ask(randomUUID(), 'I have had fever since yesterday');
  await stays.ask(randomUUID(), 'I have had fever since yesterday');
  await infra.col.settings().insertOne({ _id: gone.id, aiConsent: true, at: new Date() });

  await chat.forgetPerson(gone.id);
  await chat.forgetPerson(gone.id); // twice: harmless
  assert.equal(await infra.col.conversations().countDocuments({ userId: gone.id }), 0);
  assert.equal(await infra.col.messages().countDocuments({ userId: gone.id }), 0);
  assert.equal(await infra.col.settings().countDocuments({ _id: gone.id as never }), 0);
  assert.equal((await call('GET', '/conversations', stays.token)).json.conversations.length, 1, 'someone else\u2019s chats stay');
});
