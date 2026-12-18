import { Collection, Db, MongoServerError } from 'mongodb';
import { ConflictError, ForbiddenError, NotFoundError, ValidationError } from './errors';
import type { UserDoc } from './users';

// Everything here is scoped by the authenticated user's id. A request can only ever read or change its own
// records: another user's id is indistinguishable from an id that does not exist (404), so ids cannot be probed.

export const RELATIONS = ['spouse', 'parent', 'child', 'sibling', 'other'] as const;
export const GENDERS = ['male', 'female', 'other'] as const;
export const ADDRESS_LABELS = ['home', 'work', 'other'] as const;
export type Relation = (typeof RELATIONS)[number];
export type Gender = (typeof GENDERS)[number];
export type AddressLabel = (typeof ADDRESS_LABELS)[number];

export const MAX_MEMBERS = 10;
export const MAX_ADDRESSES = 10;

export interface MemberDoc {
  _id: string; // chosen by the client (a UUID), which makes "create" safe to retry
  userId: string;
  name: string;
  relation: Relation;
  gender: Gender;
  /** Year only, not a full date of birth: enough to show an age and pick reference ranges, nothing more. */
  birthYear: number;
  createdAt: Date;
  updatedAt: Date;
}

export interface AddressDoc {
  _id: string;
  userId: string;
  label: AddressLabel;
  contactName: string;
  contactPhone: string; // 10-digit Indian mobile, for the person who will meet the collector / courier
  line1: string;
  line2: string;
  landmark: string;
  city: string;
  state: string;
  pincode: string;
  location: { lat: number; lng: number } | null;
  isDefault: boolean;
  createdAt: Date;
  updatedAt: Date;
}

export interface Member {
  id: string;
  name: string;
  relation: Relation;
  gender: Gender;
  birthYear: number;
}
export interface Address {
  id: string;
  label: AddressLabel;
  contactName: string;
  contactPhone: string;
  line1: string;
  line2: string;
  landmark: string;
  city: string;
  state: string;
  pincode: string;
  location: { lat: number; lng: number } | null;
  isDefault: boolean;
}
export interface Profile {
  id: string;
  email: string;
  name: string;
  phone: string | null;
  gender: Gender | null;
  birthYear: number | null;
}

// ---------- validation (pure, unit-tested) ----------

const CONTROL_CHARS = /[\u0000-\u001F\u007F]/;
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const PIN_RE = /^[1-9]\d{5}$/;
const MOBILE_RE = /^[6-9]\d{9}$/;

type Body = Record<string, unknown> | null | undefined;
const asObject = (b: unknown): Record<string, unknown> => {
  if (typeof b !== 'object' || b === null || Array.isArray(b)) throw new ValidationError('A JSON object is required');
  return b as Record<string, unknown>;
};

function text(raw: unknown, field: string, min: number, max: number): string {
  if (typeof raw !== 'string') throw new ValidationError(`${field} is required`);
  const v = raw.trim().replace(/\s+/g, ' ');
  if (CONTROL_CHARS.test(v)) throw new ValidationError(`${field} contains invalid characters`);
  if (v.length < min || v.length > max) {
    throw new ValidationError(min === 0 ? `${field} must be at most ${max} characters` : `${field} must be ${min}-${max} characters`);
  }
  return v;
}
function optionalText(raw: unknown, field: string, max: number): string {
  if (raw === undefined || raw === null || raw === '') return '';
  return text(raw, field, 0, max);
}
function oneOf<T extends string>(raw: unknown, field: string, allowed: readonly T[]): T {
  if (typeof raw !== 'string' || !(allowed as readonly string[]).includes(raw)) {
    throw new ValidationError(`${field} must be one of: ${allowed.join(', ')}`);
  }
  return raw as T;
}

export function validateId(raw: unknown, field = 'id'): string {
  if (typeof raw !== 'string' || !UUID_RE.test(raw)) throw new ValidationError(`${field} must be a UUID`);
  return raw.toLowerCase();
}

/** Accepts "98765 43210", "+91-98765-43210", "09876543210"; stores the bare 10 digits. */
export function validateMobile(raw: unknown, field = 'phone'): string {
  if (typeof raw !== 'string') throw new ValidationError(`${field} is required`);
  const digits = raw.replace(/[\s-]/g, '').replace(/^(\+91|91|0)(?=\d{10}$)/, '');
  if (!MOBILE_RE.test(digits)) throw new ValidationError(`${field} must be a 10-digit Indian mobile number`);
  return digits;
}

export function validateBirthYear(raw: unknown, now: Date): number {
  const year = now.getUTCFullYear();
  if (typeof raw !== 'number' || !Number.isInteger(raw) || raw < year - 120 || raw > year) {
    throw new ValidationError(`birthYear must be a year between ${year - 120} and ${year}`);
  }
  return raw;
}

export interface MemberInput {
  name: string;
  relation: Relation;
  gender: Gender;
  birthYear: number;
}
export function validateMember(body: Body, now: Date): MemberInput {
  const b = asObject(body);
  return {
    name: text(b.name, 'name', 1, 100),
    relation: oneOf(b.relation, 'relation', RELATIONS),
    gender: oneOf(b.gender, 'gender', GENDERS),
    birthYear: validateBirthYear(b.birthYear, now),
  };
}

export interface AddressInput {
  label: AddressLabel;
  contactName: string;
  contactPhone: string;
  line1: string;
  line2: string;
  landmark: string;
  city: string;
  state: string;
  pincode: string;
  location: { lat: number; lng: number } | null;
}
export function validateAddress(body: Body): AddressInput {
  const b = asObject(body);
  const pincode = typeof b.pincode === 'string' ? b.pincode.trim() : '';
  if (!PIN_RE.test(pincode)) throw new ValidationError('pincode must be a 6-digit PIN code');

  let location: AddressInput['location'] = null;
  if (b.location !== undefined && b.location !== null) {
    const l = asObject(b.location);
    const { lat, lng } = l;
    if (typeof lat !== 'number' || typeof lng !== 'number' || !Number.isFinite(lat) || !Number.isFinite(lng) || Math.abs(lat) > 90 || Math.abs(lng) > 180) {
      throw new ValidationError('location must have a valid lat and lng');
    }
    // 5 decimals is about a metre: plenty for a doorstep visit, and no more precise than it needs to be.
    location = { lat: Math.round(lat * 1e5) / 1e5, lng: Math.round(lng * 1e5) / 1e5 };
  }
  return {
    label: oneOf(b.label, 'label', ADDRESS_LABELS),
    contactName: text(b.contactName, 'contactName', 1, 100),
    contactPhone: validateMobile(b.contactPhone, 'contactPhone'),
    line1: text(b.line1, 'line1', 1, 120),
    line2: optionalText(b.line2, 'line2', 120),
    landmark: optionalText(b.landmark, 'landmark', 80),
    city: text(b.city, 'city', 1, 60),
    state: text(b.state, 'state', 1, 60),
    pincode,
    location,
  };
}

export interface ProfileInput {
  name?: string;
  phone?: string | null;
  gender?: Gender | null;
  birthYear?: number | null;
}
/** Only the fields present are changed. `null` clears an optional field. */
export function validateProfileUpdate(body: Body, now: Date): ProfileInput {
  const b = asObject(body);
  const out: ProfileInput = {};
  if (b.name !== undefined) out.name = text(b.name, 'name', 1, 100);
  if (b.phone !== undefined) out.phone = b.phone === null || b.phone === '' ? null : validateMobile(b.phone);
  if (b.gender !== undefined) out.gender = b.gender === null ? null : oneOf(b.gender, 'gender', GENDERS);
  if (b.birthYear !== undefined) out.birthYear = b.birthYear === null ? null : validateBirthYear(b.birthYear, now);
  if (Object.keys(out).length === 0) throw new ValidationError('Nothing to update');
  return out;
}

// ---------- persistence ----------

const toMember = (d: MemberDoc): Member => ({ id: d._id, name: d.name, relation: d.relation, gender: d.gender, birthYear: d.birthYear });
const toAddress = (d: AddressDoc, isDefault = d.isDefault): Address => ({
  id: d._id,
  label: d.label,
  contactName: d.contactName,
  contactPhone: d.contactPhone,
  line1: d.line1,
  line2: d.line2,
  landmark: d.landmark,
  city: d.city,
  state: d.state,
  pincode: d.pincode,
  location: d.location,
  isDefault,
});
const isDuplicateKey = (e: unknown) => e instanceof MongoServerError && e.code === 11000;

export class ProfileService {
  private readonly users: Collection<UserDoc>;
  private readonly members: Collection<MemberDoc>;
  private readonly addresses: Collection<AddressDoc>;

  constructor(db: Db, private readonly clock: () => Date = () => new Date()) {
    this.users = db.collection<UserDoc>('users');
    this.members = db.collection<MemberDoc>('profile_members');
    this.addresses = db.collection<AddressDoc>('profile_addresses');
  }

  async ensureIndexes(): Promise<void> {
    await this.members.createIndex({ userId: 1, createdAt: 1 });
    await this.addresses.createIndex({ userId: 1, createdAt: 1 });
    // At most one default address per user, enforced by the database rather than by hoping callers behave.
    await this.addresses.createIndex(
      { userId: 1 },
      { unique: true, partialFilterExpression: { isDefault: true }, name: 'one_default_per_user' },
    );
  }

  // ----- account profile -----

  async getProfile(userId: string): Promise<Profile> {
    const u = await this.users.findOne({ _id: userId });
    if (!u || u.status !== 'active') throw new ForbiddenError('Account unavailable');
    return { id: u._id, email: u.email, name: u.name, phone: u.phone ?? null, gender: u.gender ?? null, birthYear: u.birthYear ?? null };
  }

  async updateProfile(userId: string, body: Body): Promise<Profile> {
    const input = validateProfileUpdate(body, this.clock());
    const set: Record<string, unknown> = { updatedAt: this.clock() };
    const unset: Record<string, ''> = {};
    for (const [k, v] of Object.entries(input)) {
      if (v === null) unset[k] = '';
      else set[k] = v;
    }
    const update: Record<string, unknown> = { $set: set };
    if (Object.keys(unset).length) update.$unset = unset;
    const res = await this.users.updateOne({ _id: userId, status: 'active' }, update);
    if (res.matchedCount === 0) throw new ForbiddenError('Account unavailable');
    return this.getProfile(userId);
  }

  // ----- family members -----

  async listMembers(userId: string): Promise<Member[]> {
    const docs = await this.members.find({ userId }).sort({ createdAt: 1 }).limit(MAX_MEMBERS + 5).toArray();
    return docs.map(toMember);
  }

  /** `id` comes from the client, so a retried request (timeout, double tap) returns the same member instead of a duplicate. */
  async createMember(userId: string, body: Body): Promise<{ member: Member; created: boolean }> {
    const b = asObject(body);
    const id = validateId(b.id);
    const input = validateMember(b, this.clock());

    const existing = await this.members.findOne({ _id: id });
    if (existing) {
      if (existing.userId !== userId) throw new ConflictError('That id is already in use');
      return { member: toMember(existing), created: false };
    }
    if ((await this.members.countDocuments({ userId })) >= MAX_MEMBERS) {
      throw new ValidationError(`You can add up to ${MAX_MEMBERS} family members`);
    }
    const now = this.clock();
    const doc: MemberDoc = { _id: id, userId, ...input, createdAt: now, updatedAt: now };
    try {
      await this.members.insertOne(doc);
    } catch (e) {
      if (!isDuplicateKey(e)) throw e;
      const again = await this.members.findOne({ _id: id, userId });
      if (!again) throw new ConflictError('That id is already in use');
      return { member: toMember(again), created: false };
    }
    return { member: toMember(doc), created: true };
  }

  async updateMember(userId: string, rawId: unknown, body: Body): Promise<Member> {
    const id = this.idOrNotFound(rawId, 'Family member');
    const input = validateMember(body, this.clock());
    const doc = await this.members.findOneAndUpdate(
      { _id: id, userId },
      { $set: { ...input, updatedAt: this.clock() } },
      { returnDocument: 'after' },
    );
    if (!doc) throw new NotFoundError('Family member not found');
    return toMember(doc);
  }

  async deleteMember(userId: string, rawId: unknown): Promise<void> {
    const id = this.idOrNotFound(rawId, 'Family member');
    const res = await this.members.deleteOne({ _id: id, userId });
    if (res.deletedCount === 0) throw new NotFoundError('Family member not found');
  }

  // ----- addresses -----

  /** If a crash ever leaves no default, the oldest address is reported as the default so the app always has one. */
  async listAddresses(userId: string): Promise<Address[]> {
    const docs = await this.addresses.find({ userId }).sort({ createdAt: 1 }).limit(MAX_ADDRESSES + 5).toArray();
    const hasDefault = docs.some((d) => d.isDefault);
    return docs.map((d, i) => toAddress(d, hasDefault ? d.isDefault : i === 0));
  }

  async createAddress(userId: string, body: Body): Promise<{ address: Address; created: boolean }> {
    const b = asObject(body);
    const id = validateId(b.id);
    const input = validateAddress(b);
    const makeDefault = b.makeDefault === true;

    const existing = await this.addresses.findOne({ _id: id });
    if (existing) {
      if (existing.userId !== userId) throw new ConflictError('That id is already in use');
      return { address: toAddress(existing), created: false };
    }
    const count = await this.addresses.countDocuments({ userId });
    if (count >= MAX_ADDRESSES) throw new ValidationError(`You can save up to ${MAX_ADDRESSES} addresses`);

    const now = this.clock();
    const isDefault = count === 0 || makeDefault;
    if (isDefault) await this.addresses.updateMany({ userId, isDefault: true }, { $set: { isDefault: false } });
    const doc: AddressDoc = { _id: id, userId, ...input, isDefault, createdAt: now, updatedAt: now };
    try {
      await this.addresses.insertOne(doc);
    } catch (e) {
      if (!isDuplicateKey(e)) throw e;
      // Either the same request raced us, or two "make default" writes collided. Retrying the read settles both.
      const again = await this.addresses.findOne({ _id: id, userId });
      if (again) return { address: toAddress(again), created: false };
      doc.isDefault = false;
      await this.addresses.insertOne(doc);
    }
    return { address: toAddress(doc), created: true };
  }

  async updateAddress(userId: string, rawId: unknown, body: Body): Promise<Address> {
    const id = this.idOrNotFound(rawId, 'Address');
    const input = validateAddress(body);
    const doc = await this.addresses.findOneAndUpdate(
      { _id: id, userId },
      { $set: { ...input, updatedAt: this.clock() } },
      { returnDocument: 'after' },
    );
    if (!doc) throw new NotFoundError('Address not found');
    return toAddress(doc);
  }

  async setDefaultAddress(userId: string, rawId: unknown): Promise<Address> {
    const id = this.idOrNotFound(rawId, 'Address');
    const target = await this.addresses.findOne({ _id: id, userId });
    if (!target) throw new NotFoundError('Address not found');
    if (!target.isDefault) {
      // Clear first, then set: the unique index forbids two defaults, and a crash in between just leaves "no default",
      // which listAddresses() reports as the oldest address.
      await this.addresses.updateMany({ userId, isDefault: true }, { $set: { isDefault: false } });
      await this.addresses.updateOne({ _id: id, userId }, { $set: { isDefault: true, updatedAt: this.clock() } });
    }
    const fresh = await this.addresses.findOne({ _id: id, userId });
    return toAddress(fresh ?? target, true);
  }

  async deleteAddress(userId: string, rawId: unknown): Promise<void> {
    const id = this.idOrNotFound(rawId, 'Address');
    const doc = await this.addresses.findOneAndDelete({ _id: id, userId });
    if (!doc) throw new NotFoundError('Address not found');
    if (doc.isDefault) {
      // Best effort: promote the newest remaining address so the user keeps a default.
      const next = await this.addresses.find({ userId }).sort({ createdAt: -1 }).limit(1).next();
      if (next) await this.addresses.updateOne({ _id: next._id, userId }, { $set: { isDefault: true } });
    }
  }

  private idOrNotFound(raw: unknown, what: string): string {
    if (typeof raw !== 'string' || !UUID_RE.test(raw)) throw new NotFoundError(`${what} not found`);
    return raw.toLowerCase();
  }
}
