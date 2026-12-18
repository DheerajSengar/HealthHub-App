import { randomBytes, randomUUID } from 'node:crypto';
import { Collection, Db, MongoServerError } from 'mongodb';
import { WindowLimiter } from '@careconnect/platform';
import { AuthError, ConflictError, ForbiddenError, NotFoundError, RateLimitError, ValidationError } from './errors';
import { burnVerifyTime, hashPassword, verifyPassword } from './passwords';
import { RateLimiter } from './rate-limiter';
import { ALL_ROLES, REFRESH_TTL_MS, Role, TokenService, hashRefreshToken, newRefreshToken, ACCESS_TTL_SEC } from './tokens';

export interface UserDoc {
  _id: string;
  email: string; // lower-cased
  name: string;
  passwordHash: string;
  roles: Role[];
  /** 'deleted' is an empty marker: the person is gone, only the id is left (other services' records refer to it). */
  status: 'active' | 'disabled' | 'deleted';
  /** Optional profile details, edited through ProfileService. */
  phone?: string;
  gender?: 'male' | 'female' | 'other';
  birthYear?: number;
  createdAt: Date;
  updatedAt: Date;
  /** Outbox: events waiting to be published (see AccountService). Only deletion writes one today. */
  pendingEvents?: { eventId: string; type: string; payload: Record<string, unknown>; occurredAt: Date }[];
  hasPending?: boolean;
  relayLockUntil?: Date;
  purgeUntil?: Date;
  /** Refer & earn. The code is made the first time the person opens Refer & earn; `referredBy` is the inviter's id. */
  referralCode?: string;
  referredBy?: string;
}
export interface RefreshDoc {
  _id: string; // SHA-256 of the token
  userId: string;
  familyId: string;
  expiresAt: Date;
  usedAt: Date | null;
  revokedAt: Date | null;
  createdAt: Date;
}

export interface PublicUser {
  id: string;
  email: string;
  name: string;
  roles: Role[];
}
export interface Session {
  accessToken: string;
  refreshToken: string;
  tokenType: 'Bearer';
  expiresIn: number;
  user: PublicUser;
}

const EMAIL_RE = /^[^\s@]+@[^\s@]+\.[^\s@]{2,}$/;

export function validateEmail(raw: unknown): string {
  if (typeof raw !== 'string') throw new ValidationError('email is required');
  const email = raw.trim().toLowerCase();
  if (email.length > 254 || !EMAIL_RE.test(email)) throw new ValidationError('email is invalid');
  return email;
}
export function validatePassword(raw: unknown): string {
  if (typeof raw !== 'string') throw new ValidationError('password is required');
  // Length matters more than composition rules. Upper bound stops hashing-cost abuse.
  if (raw.length < 10) throw new ValidationError('password must be at least 10 characters');
  if (raw.length > 128) throw new ValidationError('password must be at most 128 characters');
  return raw;
}
export function validateName(raw: unknown): string {
  if (typeof raw !== 'string') throw new ValidationError('name is required');
  const name = raw.trim();
  if (name.length < 1 || name.length > 100) throw new ValidationError('name must be 1-100 characters');
  return name;
}

// No 0/O or 1/I/L: a code read out or typed from a message should not be ambiguous.
const CODE_ALPHABET = 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';
export const newReferralCode = (): string => Array.from(randomBytes(8), (b) => CODE_ALPHABET[b % CODE_ALPHABET.length]).join('');
export const normalizeReferralCode = (raw: string): string => raw.trim().toUpperCase().replace(/[\s-]/g, '').slice(0, 20);

const toPublic = (u: UserDoc): PublicUser => ({ id: u._id, email: u.email, name: u.name, roles: u.roles });

export interface UserServiceOptions {
  /**
   * A refresh token shown again within this long of its first use is treated as a RETRY (the reply with the new token
   * was lost on a bad mobile connection), not as theft: it gets a fresh session and the person stays signed in.
   * 0 = strict: any reuse ends the whole session family. Production default is set in main.ts (REFRESH_REUSE_GRACE_SEC).
   */
  reuseGraceMs?: number;
  /** Wrong-password attempts from one network address across ALL accounts (slows down credential stuffing). */
  ipFailureLimiter?: WindowLimiter;
  /** Sign-ups from one network address (slows down bulk account creation; registration costs a memory-hard hash). */
  registerLimiter?: WindowLimiter;
}

export class UserService {
  private readonly users: Collection<UserDoc>;
  private readonly refresh: Collection<RefreshDoc>;
  private readonly graceMs: number;
  private readonly ipFailures: WindowLimiter;
  private readonly signUps: WindowLimiter;

  constructor(db: Db, private readonly tokens: TokenService, private readonly limiter: RateLimiter, opts: UserServiceOptions = {}) {
    this.users = db.collection<UserDoc>('users');
    this.refresh = db.collection<RefreshDoc>('refresh_tokens');
    this.graceMs = opts.reuseGraceMs ?? 0;
    this.ipFailures = opts.ipFailureLimiter ?? new WindowLimiter(30, 15 * 60_000);
    this.signUps = opts.registerLimiter ?? new WindowLimiter(30, 60 * 60_000);
  }

  async ensureIndexes(): Promise<void> {
    await this.users.createIndex({ email: 1 }, { unique: true, name: 'unique_email' });
    await this.users.createIndex({ referralCode: 1 }, { unique: true, partialFilterExpression: { referralCode: { $type: 'string' } }, name: 'unique_referral_code' });
    await this.users.createIndex({ referredBy: 1 }, { partialFilterExpression: { referredBy: { $type: 'string' } }, name: 'referred_by' });
    await this.refresh.createIndex({ expiresAt: 1 }, { expireAfterSeconds: 0, name: 'ttl_expiry' });
    await this.refresh.createIndex({ familyId: 1 });
    await this.refresh.createIndex({ userId: 1 });
  }

  /** Public sign-up. Always creates a PATIENT: doctor/admin accounts are created by an admin after verification. */
  async register(email: unknown, password: unknown, name: unknown, ip?: string, referralCode?: unknown): Promise<Session> {
    if (ip) {
      const r = this.signUps.hit(ip);
      if (!r.allowed) throw new RateLimitError(r.retryAfterSec);
    }
    const validEmail = validateEmail(email);
    const validPassword = validatePassword(password);
    const validName = validateName(name);
    // A code that matches nobody is refused, so a typo is fixed now instead of silently losing the friend's reward.
    let referredBy: string | undefined;
    if (referralCode !== undefined && referralCode !== null && referralCode !== '') {
      if (typeof referralCode !== 'string') throw new ValidationError('referralCode must be text');
      const inviter = await this.users.findOne({ referralCode: normalizeReferralCode(referralCode), status: 'active' }, { projection: { _id: 1 } });
      if (!inviter) throw new ValidationError('That referral code is not valid');
      referredBy = inviter._id;
    }
    const user = await this.create(validEmail, validPassword, validName, ['patient'], referredBy);
    return this.issueSession(user);
  }

  /**
   * The person's own code and how many friends joined with it. The code is made on first use. A reward is only paid
   * when REFERRAL_REWARD_MINOR is set above 0, and nothing pays it out yet (see README): the numbers here are counts.
   */
  async referral(userId: string): Promise<{ code: string; friendsJoined: number; rewardMinor: number; rewardsEnabled: boolean }> {
    let user = await this.users.findOne({ _id: userId, status: 'active' }, { projection: { referralCode: 1 } });
    if (!user) throw new ForbiddenError('Account unavailable');
    for (let attempt = 0; !user.referralCode && attempt < 8; attempt++) {
      try {
        await this.users.updateOne({ _id: userId, referralCode: { $exists: false } }, { $set: { referralCode: newReferralCode() } });
      } catch (e) {
        if (!(e instanceof MongoServerError && e.code === 11000)) throw e; // someone else has that code: try another
      }
      user = (await this.users.findOne({ _id: userId }, { projection: { referralCode: 1 } })) ?? user;
    }
    if (!user.referralCode) throw new Error('could not make a referral code');
    const rewardMinor = Math.max(0, Number(process.env.REFERRAL_REWARD_MINOR ?? 0) || 0);
    return {
      code: user.referralCode,
      friendsJoined: await this.users.countDocuments({ referredBy: userId, status: 'active' }),
      rewardMinor,
      rewardsEnabled: rewardMinor > 0,
    };
  }

  async adminCreate(email: unknown, password: unknown, name: unknown, roles: unknown): Promise<PublicUser> {
    if (!Array.isArray(roles) || roles.length === 0 || !roles.every((r) => (ALL_ROLES as readonly string[]).includes(r))) {
      throw new ValidationError('roles must be a non-empty subset of patient, doctor, admin');
    }
    const user = await this.create(validateEmail(email), validatePassword(password), validateName(name), [...new Set(roles)] as Role[]);
    return toPublic(user);
  }

  private async create(email: string, password: string, name: string, roles: Role[], referredBy?: string): Promise<UserDoc> {
    const now = new Date();
    const doc: UserDoc = {
      _id: randomUUID(),
      email,
      name,
      passwordHash: await hashPassword(password),
      roles,
      status: 'active',
      createdAt: now,
      updatedAt: now,
      ...(referredBy ? { referredBy } : {}),
    };
    try {
      await this.users.insertOne(doc);
    } catch (e) {
      if (e instanceof MongoServerError && e.code === 11000) throw new ConflictError('Email already registered');
      throw e;
    }
    return doc;
  }

  async login(emailRaw: unknown, password: unknown, ip: string): Promise<Session> {
    if (typeof emailRaw !== 'string' || typeof password !== 'string' || password.length > 128) throw new AuthError();
    const email = emailRaw.trim().toLowerCase();
    const key = `${ip}|${email}`;
    this.limiter.check(key); // this address against this account
    const blocked = this.ipFailures.blocked(ip); // this address against ALL accounts: checked before any expensive hashing
    if (blocked.blocked) throw new RateLimitError(blocked.retryAfterSec);

    const user = await this.users.findOne({ email });
    let ok = false;
    if (user) ok = await verifyPassword(password, user.passwordHash);
    else await burnVerifyTime(password);

    if (!user || !ok || user.status !== 'active') {
      this.limiter.fail(key);
      this.ipFailures.hit(ip);
      throw new AuthError();
    }
    this.limiter.reset(key);
    return this.issueSession(user);
  }

  /** Rotation: each refresh token is single-use. Presenting a used one means theft or a bug, so the whole family dies. */
  async refreshSession(token: unknown): Promise<Session> {
    if (typeof token !== 'string' || token.length < 20 || token.length > 200) throw new AuthError();
    const hash = hashRefreshToken(token);
    const doc = await this.refresh.findOne({ _id: hash });
    if (!doc || doc.revokedAt || doc.expiresAt <= new Date()) throw new AuthError();

    const claimed = await this.refresh.findOneAndUpdate(
      { _id: hash, usedAt: null, revokedAt: null },
      { $set: { usedAt: new Date() } },
    );
    if (!claimed) {
      // Already used. Read it again (it may have been claimed a moment ago by an identical, concurrent request) and decide:
      // a retry right after the first use is normal on a flaky connection; a reuse long after is theft or a bug.
      const fresh = await this.refresh.findOne({ _id: hash });
      const justUsed = !!fresh && !fresh.revokedAt && !!fresh.usedAt && Date.now() - fresh.usedAt.getTime() <= this.graceMs;
      if (!justUsed) {
        await this.revokeFamily(doc.familyId); // reuse detected
        throw new AuthError();
      }
    }
    const user = await this.users.findOne({ _id: doc.userId });
    if (!user || user.status !== 'active') {
      await this.revokeFamily(doc.familyId);
      throw new AuthError();
    }
    return this.issueSession(user, doc.familyId);
  }

  async logout(token: unknown): Promise<void> {
    if (typeof token !== 'string') return;
    const doc = await this.refresh.findOne({ _id: hashRefreshToken(token) });
    if (doc) await this.revokeFamily(doc.familyId);
  }

  async me(userId: string): Promise<PublicUser> {
    const user = await this.users.findOne({ _id: userId });
    if (!user || user.status !== 'active') throw new ForbiddenError('Account unavailable');
    return toPublic(user);
  }

  async setStatus(userId: string, status: 'active' | 'disabled'): Promise<void> {
    const r = await this.users.updateOne({ _id: userId, status: { $ne: 'deleted' } }, { $set: { status, updatedAt: new Date() } });
    if (r.matchedCount === 0) throw new NotFoundError('User not found');
    if (status === 'disabled') await this.revokeAllSessions(userId);
  }

  async revokeAllSessions(userId: string): Promise<void> {
    await this.refresh.updateMany({ userId, revokedAt: null }, { $set: { revokedAt: new Date() } });
  }

  /** Forgets wrong-password attempts from this address for this account (after a successful reset). */
  clearLoginFailures(ip: string, email: string): void {
    this.limiter.reset(`${ip}|${email}`);
  }

  async hasUser(email: string): Promise<boolean> {
    return (await this.users.countDocuments({ email: email.toLowerCase() }, { limit: 1 })) > 0;
  }

  private async revokeFamily(familyId: string): Promise<void> {
    await this.refresh.updateMany({ familyId, revokedAt: null }, { $set: { revokedAt: new Date() } });
  }

  /** Callers must have proved who the person is first (password, sign-up or refresh token). */
  async issueSession(user: UserDoc, familyId: string = randomUUID()): Promise<Session> {
    const { token, hash } = newRefreshToken();
    const now = new Date();
    await this.refresh.insertOne({
      _id: hash,
      userId: user._id,
      familyId,
      expiresAt: new Date(now.getTime() + REFRESH_TTL_MS),
      usedAt: null,
      revokedAt: null,
      createdAt: now,
    });
    return {
      accessToken: await this.tokens.signAccess(user._id, user.roles),
      refreshToken: token,
      tokenType: 'Bearer',
      expiresIn: ACCESS_TTL_SEC,
      user: toPublic(user),
    };
  }
}
