// Home slides and notices that admins publish. Everything an admin types is checked here (lengths, fixed lists, https-only
// pictures); patients only ever receive the public fields of what is currently active.
import { col, BannerDoc, NoticeDoc } from './infra';

export class ContentError extends Error {
  constructor(public readonly status: number, public readonly code: string, message: string) {
    super(message);
  }
}

export const THEMES = ['teal', 'blue', 'rose', 'amber', 'violet', 'green'] as const;
export const ICONS = ['health', 'lab', 'scan', 'pill', 'heart', 'calendar', 'wallet', 'gift', 'doctor', 'chat'] as const;
/** App screens a slide may open. A fixed list: the app knows each one. */
export const ROUTES = ['/doctors', '/appointments', '/labs', '/scan', '/health', '/assistant', '/profile/reminders', '/profile/refer', '/profile/wallet'] as const;
export const NOTICE_KINDS = ['info', 'important', 'offer', 'maintenance'] as const;

export const MAX_BANNERS = 50;
export const MAX_NOTICES = 200;
const SHOWN_BANNERS = 10;
const SHOWN_NOTICES = 30;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

const bad = (message: string) => new ContentError(400, 'VALIDATION', message);
const uuid = (v: unknown, name: string) => {
  if (typeof v !== 'string' || !UUID.test(v)) throw bad(`${name} must be a UUID`);
  return v.toLowerCase();
};
/** Text from an admin: control characters out, spaces tidied, length checked (never silently cut: a cut sentence misleads). */
function text(v: unknown, name: string, max: number, { required = false, multiline = false } = {}): string {
  if (v === undefined || v === null) {
    if (required) throw bad(`${name} is required`);
    return '';
  }
  if (typeof v !== 'string') throw bad(`${name} must be text`);
  const cleaned = v.replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]/g, '');
  const t = (multiline ? cleaned.replace(/[ \t]+/g, ' ').replace(/\n{3,}/g, '\n\n') : cleaned.replace(/\s+/g, ' ')).trim();
  if (required && !t) throw bad(`${name} is required`);
  if (t.length > max) throw bad(`${name} must be at most ${max} characters`);
  return t;
}
function oneOf<T extends readonly string[]>(v: unknown, list: T, name: string): T[number] {
  if (typeof v !== 'string' || !list.includes(v)) throw bad(`${name} must be one of: ${list.join(', ')}`);
  return v;
}
function date(v: unknown, name: string): Date | null {
  if (v === undefined || v === null || v === '') return null;
  if (typeof v !== 'string') throw bad(`${name} must be a date`);
  const d = new Date(v);
  if (Number.isNaN(d.getTime())) throw bad(`${name} must be a date`);
  return d;
}
function httpsUrl(v: unknown, name: string): string | null {
  const s = text(v, name, 300);
  if (!s) return null;
  let u: URL;
  try {
    u = new URL(s);
  } catch {
    throw bad(`${name} must be a web address`);
  }
  if (u.protocol !== 'https:' || u.username || u.password || !u.hostname.includes('.')) throw bad(`${name} must be an https:// address`);
  return u.toString();
}

export interface BannerInput {
  title: string;
  subtitle: string;
  buttonText: string;
  route: string | null;
  theme: string;
  icon: string;
  imageUrl: string | null;
  active: boolean;
  startsAt: Date | null;
  endsAt: Date | null;
}

export function parseBanner(body: unknown): BannerInput {
  const b = (body && typeof body === 'object' ? body : {}) as Record<string, unknown>;
  const route = b.route === undefined || b.route === null || b.route === '' ? null : oneOf(b.route, ROUTES, 'route');
  const buttonText = text(b.buttonText, 'buttonText', 24);
  if (buttonText && !route) throw bad('A button needs an action: choose a screen for it to open');
  const startsAt = date(b.startsAt, 'startsAt');
  const endsAt = date(b.endsAt, 'endsAt');
  if (startsAt && endsAt && endsAt <= startsAt) throw bad('endsAt must be after startsAt');
  if (b.active !== undefined && typeof b.active !== 'boolean') throw bad('active must be true or false');
  return {
    title: text(b.title, 'title', 60, { required: true }),
    subtitle: text(b.subtitle, 'subtitle', 140),
    buttonText,
    route,
    theme: oneOf(b.theme ?? 'teal', THEMES, 'theme'),
    icon: oneOf(b.icon ?? 'health', ICONS, 'icon'),
    imageUrl: httpsUrl(b.imageUrl, 'imageUrl'),
    active: b.active ?? true,
    startsAt,
    endsAt,
  };
}

export interface NoticeInput {
  title: string;
  body: string;
  kind: string;
  active: boolean;
  expiresAt: Date | null;
}
export function parseNotice(body: unknown): NoticeInput {
  const b = (body && typeof body === 'object' ? body : {}) as Record<string, unknown>;
  if (b.active !== undefined && typeof b.active !== 'boolean') throw bad('active must be true or false');
  return {
    title: text(b.title, 'title', 80, { required: true }),
    body: text(b.body, 'body', 500, { multiline: true }),
    kind: oneOf(b.kind ?? 'info', NOTICE_KINDS, 'kind'),
    active: b.active ?? true,
    expiresAt: date(b.expiresAt, 'expiresAt'),
  };
}

// ------------------------------------------------------------------ what patients see
const publicBanner = (b: BannerDoc) => ({ id: b.id, title: b.title, subtitle: b.subtitle, buttonText: b.buttonText, route: b.route, theme: b.theme, icon: b.icon, imageUrl: b.imageUrl });
const publicNotice = (n: NoticeDoc) => ({ id: n.id, title: n.title, body: n.body, kind: n.kind, createdAt: n.createdAt.toISOString() });

export async function shownBanners(now = new Date()) {
  const all = await col.banners().find({ active: true }).sort({ position: 1, createdAt: 1 }).toArray();
  return all.filter((b) => (!b.startsAt || b.startsAt <= now) && (!b.endsAt || b.endsAt > now)).slice(0, SHOWN_BANNERS).map(publicBanner);
}

export async function shownNotices(now = new Date()) {
  const all = await col.notices().find({ active: true }).sort({ createdAt: -1 }).limit(100).toArray();
  return all.filter((n) => !n.expiresAt || n.expiresAt > now).slice(0, SHOWN_NOTICES).map(publicNotice);
}

// ------------------------------------------------------------------ what admins see and do
const adminBanner = (b: BannerDoc) => ({ ...publicBanner(b), active: b.active, startsAt: b.startsAt?.toISOString() ?? null, endsAt: b.endsAt?.toISOString() ?? null, position: b.position, updatedAt: b.updatedAt.toISOString() });
const adminNotice = (n: NoticeDoc) => ({ ...publicNotice(n), active: n.active, expiresAt: n.expiresAt?.toISOString() ?? null, updatedAt: n.updatedAt.toISOString() });

export async function adminBanners() {
  return (await col.banners().find({}).sort({ position: 1, createdAt: 1 }).toArray()).map(adminBanner);
}
export async function adminNotices() {
  return (await col.notices().find({}).sort({ createdAt: -1 }).toArray()).map(adminNotice);
}

const isDuplicate = (e: unknown) => (e as { code?: unknown })?.code === 11000;

/** Creating twice with the same id (a retry) returns the first one instead of making a second. */
export async function createBanner(adminId: string, body: unknown) {
  const id = uuid((body as { id?: unknown } | null)?.id, 'id');
  const input = parseBanner(body);
  const existing = await col.banners().findOne({ _id: id });
  if (existing) return { banner: adminBanner(existing), created: false };
  if ((await col.banners().countDocuments({})) >= MAX_BANNERS) throw new ContentError(409, 'TOO_MANY', `At most ${MAX_BANNERS} slides: delete an old one first`);
  const last = await col.banners().find({}).sort({ position: -1 }).limit(1).toArray();
  const now = new Date();
  const doc: BannerDoc = { _id: id, id, ...input, position: (last[0]?.position ?? -1) + 1, createdAt: now, updatedAt: now, updatedBy: adminId };
  try {
    await col.banners().insertOne(doc);
  } catch (e) {
    if (!isDuplicate(e)) throw e;
    return { banner: adminBanner((await col.banners().findOne({ _id: id })) ?? doc), created: false };
  }
  return { banner: adminBanner(doc), created: true };
}

export async function updateBanner(adminId: string, rawId: string, body: unknown) {
  const id = uuid(rawId, 'id');
  const input = parseBanner(body);
  const r = await col.banners().findOneAndUpdate({ _id: id }, { $set: { ...input, updatedAt: new Date(), updatedBy: adminId } }, { returnDocument: 'after' });
  if (!r) throw new ContentError(404, 'NOT_FOUND', 'Slide not found');
  return adminBanner(r);
}

export async function deleteBanner(rawId: string) {
  const r = await col.banners().deleteOne({ _id: uuid(rawId, 'id') });
  if (!r.deletedCount) throw new ContentError(404, 'NOT_FOUND', 'Slide not found');
}

/** The new order of the slides. Slides not listed keep their relative order after the listed ones. */
export async function orderBanners(adminId: string, body: unknown) {
  const ids = (body as { ids?: unknown } | null)?.ids;
  if (!Array.isArray(ids) || ids.length === 0 || ids.length > MAX_BANNERS) throw bad(`ids must be a list of 1 to ${MAX_BANNERS} slide ids`);
  const list = ids.map((x) => uuid(x, 'ids'));
  if (new Set(list).size !== list.length) throw bad('ids must not repeat');
  const rest = (await col.banners().find({ _id: { $nin: list } }).sort({ position: 1, createdAt: 1 }).toArray()).map((b) => b.id);
  const full = [...list, ...rest];
  const now = new Date();
  await col.banners().bulkWrite(full.map((id, position) => ({ updateOne: { filter: { _id: id }, update: { $set: { position, updatedAt: now, updatedBy: adminId } } } })));
  return adminBanners();
}

export async function createNotice(adminId: string, body: unknown) {
  const id = uuid((body as { id?: unknown } | null)?.id, 'id');
  const input = parseNotice(body);
  const existing = await col.notices().findOne({ _id: id });
  if (existing) return { notice: adminNotice(existing), created: false };
  if ((await col.notices().countDocuments({})) >= MAX_NOTICES) throw new ContentError(409, 'TOO_MANY', `At most ${MAX_NOTICES} notices: delete an old one first`);
  const now = new Date();
  const doc: NoticeDoc = { _id: id, id, ...input, createdAt: now, updatedAt: now, updatedBy: adminId };
  try {
    await col.notices().insertOne(doc);
  } catch (e) {
    if (!isDuplicate(e)) throw e;
    return { notice: adminNotice((await col.notices().findOne({ _id: id })) ?? doc), created: false };
  }
  return { notice: adminNotice(doc), created: true };
}

export async function updateNotice(adminId: string, rawId: string, body: unknown) {
  const id = uuid(rawId, 'id');
  const input = parseNotice(body);
  const r = await col.notices().findOneAndUpdate({ _id: id }, { $set: { ...input, updatedAt: new Date(), updatedBy: adminId } }, { returnDocument: 'after' });
  if (!r) throw new ContentError(404, 'NOT_FOUND', 'Notice not found');
  return adminNotice(r);
}

export async function deleteNotice(rawId: string) {
  const r = await col.notices().deleteOne({ _id: uuid(rawId, 'id') });
  if (!r.deletedCount) throw new ContentError(404, 'NOT_FOUND', 'Notice not found');
}

// ------------------------------------------------------------------ development sample content
/** Sample slides for an EMPTY development database, so the app has something to show. Never runs in production. */
export async function seedSample(): Promise<boolean> {
  if ((await col.banners().countDocuments({})) > 0 || (await col.notices().countDocuments({})) > 0) return false;
  const now = new Date();
  const base = { active: true, startsAt: null, endsAt: null, imageUrl: null, createdAt: now, updatedAt: now, updatedBy: 'seed' };
  const samples: Omit<BannerDoc, '_id' | 'id' | 'position' | keyof typeof base>[] = [
    { title: 'Know your numbers', subtitle: 'Log blood sugar, blood pressure and weight, and watch the trend over time.', buttonText: 'Open My health', route: '/health', theme: 'teal', icon: 'heart' },
    { title: 'Lab tests at home', subtitle: 'Pick the tests and a time. A collector comes to you.', buttonText: 'Book a test', route: '/labs', theme: 'blue', icon: 'lab' },
    { title: 'Never miss a dose', subtitle: 'Medicine reminders that stay on your phone.', buttonText: 'Set a reminder', route: '/profile/reminders', theme: 'violet', icon: 'pill' },
    { title: 'Scan your meal', subtitle: 'Photograph food or a medicine pack for plain-language details.', buttonText: 'Open the camera', route: '/scan', theme: 'amber', icon: 'scan' },
  ];
  await col.banners().insertMany(samples.map((s, position) => ({ ...base, ...s, _id: crypto.randomUUID(), id: '', position }) as BannerDoc).map((d) => ({ ...d, id: d._id })));
  const id = crypto.randomUUID();
  await col.notices().insertOne({ _id: id, id, title: 'Welcome to CareConnect', body: 'This is a sample notice. Admins publish important updates here and they show up under the bell.', kind: 'info', active: true, expiresAt: null, createdAt: now, updatedAt: now, updatedBy: 'seed' });
  return true;
}