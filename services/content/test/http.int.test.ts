// The Content service over HTTP, on an in-memory MongoDB (no network, no cost).
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { Server, createServer } from 'node:http';
import { after, before, test } from 'node:test';
import type { INestApplication } from '@nestjs/common';
import { SignJWT, exportJWK, generateKeyPair } from 'jose';
import { MongoMemoryServer } from 'mongodb-memory-server';

let mongo: MongoMemoryServer;
let jwks: Server;
let app: INestApplication;
let base = '';
let infra: typeof import('../src/infra');
let contentLib: typeof import('../src/content');
let privateKey: CryptoKey;
let admin: string;
let patient: string;
const ISSUER = 'http://identity.test';

const mint = (sub: string, role: string, aud = 'careconnect') =>
  new SignJWT({ realm_access: { roles: [role] } }).setProtectedHeader({ alg: 'RS256', kid: 'k1' }).setIssuedAt().setIssuer(ISSUER).setAudience(aud).setSubject(sub).setExpirationTime('10m').sign(privateKey);

async function call(method: string, path: string, token?: string, body?: unknown) {
  const r = await fetch(`${base}/v1/content${path}`, { method, headers: { 'content-type': 'application/json', ...(token ? { authorization: `Bearer ${token}` } : {}) }, body: body === undefined ? undefined : JSON.stringify(body) });
  const text = await r.text();
  return { status: r.status, json: text ? JSON.parse(text) : null };
}
const banner = (o: Record<string, unknown> = {}) => ({ id: randomUUID(), title: 'Know your numbers', subtitle: 'Log your readings.', buttonText: 'Open', route: '/health', theme: 'teal', icon: 'heart', ...o });

before(async () => {
  const pair = await generateKeyPair('RS256');
  privateKey = pair.privateKey;
  const jwk = { ...(await exportJWK(pair.publicKey)), kid: 'k1', alg: 'RS256', use: 'sig' };
  jwks = createServer((_q, res) => res.setHeader('content-type', 'application/json').end(JSON.stringify({ keys: [jwk] })));
  await new Promise<void>((r) => jwks.listen(0, '127.0.0.1', r));
  mongo = await MongoMemoryServer.create();
  Object.assign(process.env, { MONGO_URL: mongo.getUri(), MONGO_DB: 'content_test', JWT_ISSUER: ISSUER, JWKS_URL: `http://127.0.0.1:${(jwks.address() as { port: number }).port}/jwks.json` });
  infra = await import('../src/infra');
  contentLib = await import('../src/content');
  await infra.connectDb();
  const { NestFactory } = require('@nestjs/core');
  const { Module } = require('@nestjs/common');
  const { ContentController, ContentErrorFilter } = await import('../src/content.controller');
  class TestModule {}
  Module({ controllers: [ContentController] })(TestModule);
  app = await NestFactory.create(TestModule, { logger: ['error'] });
  app.useGlobalFilters(new ContentErrorFilter());
  await app.listen(0);
  base = `http://127.0.0.1:${(app.getHttpServer().address() as { port: number }).port}`;
  admin = await mint('admin-1', 'admin');
  patient = await mint('pat-1', 'patient');
});
after(async () => {
  await app?.close();
  await infra?.client.close();
  await mongo?.stop();
  await new Promise((r) => jwks?.close(r));
});

test('everyone signed in reads the slides and notices; only an admin can change them', async () => {
  assert.equal((await call('GET', '/banners')).status, 401);
  assert.equal((await call('GET', '/banners', patient)).status, 200);
  assert.equal((await call('GET', '/banners', await mint('d', 'doctor'))).status, 200);
  assert.equal((await call('GET', '/banners', await mint('p', 'patient', 'someone-else'))).status, 401, 'wrong audience');
  for (const [method, path, body] of [
    ['GET', '/admin/banners', undefined],
    ['POST', '/admin/banners', banner()],
    ['PUT', `/admin/banners/${randomUUID()}`, banner()],
    ['DELETE', `/admin/banners/${randomUUID()}`, undefined],
    ['PUT', '/admin/banners-order', { ids: [randomUUID()] }],
    ['GET', '/admin/notices', undefined],
    ['POST', '/admin/notices', { id: randomUUID(), title: 'x' }],
    ['GET', '/options', undefined],
  ] as const) {
    assert.equal((await call(method, path, patient, body)).status, 403, `${method} ${path} as a patient`);
    assert.equal((await call(method, path, undefined, body)).status, 401, `${method} ${path} with no token`);
  }
});

test('a slide is created once even if the request is repeated, and a patient then sees only its public fields', async () => {
  const b = banner({ title: 'Lab tests at home', route: '/labs', theme: 'blue', icon: 'lab' });
  const first = await call('POST', '/admin/banners', admin, b);
  const again = await call('POST', '/admin/banners', admin, b);
  assert.deepEqual([first.status, again.status], [201, 200]);
  assert.equal(first.json.id, again.json.id);
  const shown = (await call('GET', '/banners', patient)).json.banners.find((x: { id: string }) => x.id === b.id);
  assert.deepEqual(Object.keys(shown).sort(), ['buttonText', 'icon', 'id', 'imageUrl', 'route', 'subtitle', 'theme', 'title']);
  assert.equal(shown.title, 'Lab tests at home');
});

test('what an admin types is checked: lengths, fixed lists, a button needs an action, only https pictures', async () => {
  const bads: [string, Record<string, unknown>][] = [
    ['no title', banner({ title: '  ' })],
    ['a 61 character title', banner({ title: 'x'.repeat(61) })],
    ['a 141 character subtitle', banner({ subtitle: 'x'.repeat(141) })],
    ['an unknown theme', banner({ theme: 'neon' })],
    ['an unknown icon', banner({ icon: 'skull' })],
    ['a screen that is not on the list', banner({ route: '/profile/settings/delete' })],
    ['a web address as the action', banner({ route: 'https://evil.example/login' })],
    ['a button with no action', banner({ route: null, buttonText: 'Go' })],
    ['an http picture', banner({ imageUrl: 'http://example.com/a.png' })],
    ['a picture address with a password', banner({ imageUrl: 'https://user:pw@example.com/a.png' })],
    ['a javascript: picture', banner({ imageUrl: 'javascript:alert(1)' })],
    ['an end before the start', banner({ startsAt: '2030-01-02T00:00:00Z', endsAt: '2030-01-01T00:00:00Z' })],
    ['a date that is not a date', banner({ startsAt: 'next week' })],
    ['active as text', banner({ active: 'yes' })],
    ['an id that is not a UUID', banner({ id: 'x' })],
    ['a title that is an object', banner({ title: { $ne: 1 } })],
  ];
  for (const [name, body] of bads) {
    const r = await call('POST', '/admin/banners', admin, body);
    assert.equal(r.status, 400, name);
    assert.equal(r.json.code, 'VALIDATION', name);
  }
  assert.equal((await call('POST', '/admin/banners', admin, banner({ route: null, buttonText: '', imageUrl: 'https://example.com/a.png' }))).status, 201, 'a slide with no button and a good picture');
});

test('hidden, not-yet-started and expired slides are not shown to patients; admins still see them', async () => {
  const hidden = banner({ title: 'Hidden one', active: false });
  const future = banner({ title: 'Future one', startsAt: new Date(Date.now() + 86_400_000).toISOString() });
  const past = banner({ title: 'Past one', startsAt: new Date(Date.now() - 2 * 86_400_000).toISOString(), endsAt: new Date(Date.now() - 86_400_000).toISOString() });
  const now = banner({ title: 'Running one', startsAt: new Date(Date.now() - 86_400_000).toISOString(), endsAt: new Date(Date.now() + 86_400_000).toISOString() });
  for (const b of [hidden, future, past, now]) assert.equal((await call('POST', '/admin/banners', admin, b)).status, 201);
  const titles = (await call('GET', '/banners', patient)).json.banners.map((x: { title: string }) => x.title);
  assert.ok(titles.includes('Running one'));
  for (const t of ['Hidden one', 'Future one', 'Past one']) assert.ok(!titles.includes(t), t);
  const all = (await call('GET', '/admin/banners', admin)).json.banners.map((x: { title: string }) => x.title);
  for (const t of ['Hidden one', 'Future one', 'Past one', 'Running one']) assert.ok(all.includes(t), t);
});

test('a slide can be edited, hidden, reordered and deleted', async () => {
  const a = banner({ title: 'Order A' });
  const b = banner({ title: 'Order B' });
  await call('POST', '/admin/banners', admin, a);
  await call('POST', '/admin/banners', admin, b);
  const edited = await call('PUT', `/admin/banners/${a.id}`, admin, { ...a, title: 'Order A (edited)', active: true });
  assert.equal(edited.status, 200);
  assert.equal(edited.json.title, 'Order A (edited)');
  assert.equal((await call('PUT', `/admin/banners/${randomUUID()}`, admin, banner())).status, 404);

  const all = (await call('GET', '/admin/banners', admin)).json.banners as { id: string }[];
  const reversed = [...all].reverse().map((x) => x.id);
  const ordered = await call('PUT', '/admin/banners-order', admin, { ids: reversed });
  assert.equal(ordered.status, 200);
  assert.deepEqual(ordered.json.banners.map((x: { id: string }) => x.id), reversed);
  assert.deepEqual((await call('GET', '/admin/banners', admin)).json.banners.map((x: { id: string }) => x.id), reversed, 'the order is kept');

  // Slides left out of the list keep their order after the listed ones.
  const partial = await call('PUT', '/admin/banners-order', admin, { ids: [b.id] });
  assert.equal(partial.json.banners[0].id, b.id);
  assert.equal(partial.json.banners.length, all.length);
  assert.equal((await call('PUT', '/admin/banners-order', admin, { ids: [b.id, b.id] })).status, 400, 'a repeated id');
  assert.equal((await call('PUT', '/admin/banners-order', admin, { ids: [] })).status, 400);
  assert.equal((await call('PUT', '/admin/banners-order', admin, { ids: ['x'] })).status, 400);

  assert.equal((await call('DELETE', `/admin/banners/${a.id}`, admin)).status, 204);
  assert.equal((await call('DELETE', `/admin/banners/${a.id}`, admin)).status, 404);
});

test('notices: newest first, hidden and expired ones are not shown, and the same checks apply', async () => {
  const n1 = { id: randomUUID(), title: 'Clinic closed Sunday', body: 'Back on Monday.', kind: 'important' };
  assert.equal((await call('POST', '/admin/notices', admin, n1)).status, 201);
  assert.equal((await call('POST', '/admin/notices', admin, n1)).status, 200, 'repeat is not a second notice');
  await new Promise((r) => setTimeout(r, 15));
  const n2 = { id: randomUUID(), title: 'Flu shots', body: 'Available from Monday.\n\nAsk at reception.', kind: 'offer' };
  await call('POST', '/admin/notices', admin, n2);
  await call('POST', '/admin/notices', admin, { id: randomUUID(), title: 'Hidden notice', active: false });
  await call('POST', '/admin/notices', admin, { id: randomUUID(), title: 'Old notice', expiresAt: new Date(Date.now() - 1000).toISOString() });
  const shown = (await call('GET', '/notices', patient)).json.notices as { id: string; title: string; kind: string }[];
  const titles = shown.map((n) => n.title);
  assert.ok(titles.indexOf('Flu shots') < titles.indexOf('Clinic closed Sunday'), 'newest first');
  assert.ok(!titles.includes('Hidden notice') && !titles.includes('Old notice'));
  assert.equal(shown.find((n) => n.id === n1.id)!.kind, 'important');
  for (const body of [{ title: '' }, { title: 'x'.repeat(81) }, { title: 'ok', body: 'x'.repeat(501) }, { title: 'ok', kind: 'spam' }, { title: 'ok', expiresAt: 'soon' }, { title: 'ok', active: 1 }]) {
    assert.equal((await call('POST', '/admin/notices', admin, { id: randomUUID(), ...body })).status, 400, JSON.stringify(body).slice(0, 40));
  }
  const upd = await call('PUT', `/admin/notices/${n2.id}`, admin, { title: 'Flu shots (updated)', kind: 'info' });
  assert.equal(upd.json.title, 'Flu shots (updated)');
  assert.equal((await call('DELETE', `/admin/notices/${n2.id}`, admin)).status, 204);
  assert.equal((await call('DELETE', `/admin/notices/${n2.id}`, admin)).status, 404);
});

test('limits stop runaway content, and malformed requests are clean 4xx answers', async () => {
  const limit = contentLib.MAX_BANNERS;
  const have = await infra.col.banners().countDocuments({});
  const docs = Array.from({ length: limit - have }, (_, i) => {
    const id = randomUUID();
    return { _id: id, id, title: `Filler ${i}`, subtitle: '', buttonText: '', route: null, theme: 'teal', icon: 'health', imageUrl: null, active: false, startsAt: null, endsAt: null, position: 1000 + i, createdAt: new Date(), updatedAt: new Date(), updatedBy: 'test' };
  });
  if (docs.length) await infra.col.banners().insertMany(docs);
  const full = await call('POST', '/admin/banners', admin, banner());
  assert.equal(full.status, 409);
  assert.equal(full.json.code, 'TOO_MANY');

  const r = await fetch(`${base}/v1/content/admin/banners`, { method: 'POST', headers: { 'content-type': 'application/json', authorization: `Bearer ${admin}` }, body: '{"title":' });
  assert.equal(r.status, 400);
  assert.doesNotMatch(await r.text(), /Unexpected|position|JSON\.parse/i);
});

test('the options an admin tool offers are the same fixed lists the service enforces', async () => {
  const o = (await call('GET', '/options', admin)).json;
  assert.deepEqual(o.routes, [...contentLib.ROUTES]);
  assert.ok(o.themes.includes('teal') && o.icons.includes('pill') && o.noticeKinds.includes('important'));
});

test('sample content is added only to an EMPTY database, once', async () => {
  const before = await infra.col.banners().countDocuments({});
  assert.equal(await contentLib.seedSample(), false, 'not empty: nothing added');
  assert.equal(await infra.col.banners().countDocuments({}), before);
  await infra.col.banners().deleteMany({});
  await infra.col.notices().deleteMany({});
  assert.equal(await contentLib.seedSample(), true);
  const seeded = (await call('GET', '/banners', patient)).json.banners as { route: string | null; title: string }[];
  assert.ok(seeded.length >= 3);
  assert.ok(seeded.every((b) => b.route === null || (contentLib.ROUTES as readonly string[]).includes(b.route)));
  assert.equal(await contentLib.seedSample(), false, 'a second start adds nothing');
});
