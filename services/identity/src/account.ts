import { randomInt, randomUUID } from 'node:crypto';
import { Collection, Db } from 'mongodb';
import { WindowLimiter, errorFields } from '@careconnect/platform';
import type { Envelope } from '@careconnect/eventbus';
import type { ClosingChecks } from './closing-checks';
import { CodedError, ForbiddenError, RateLimitError, ValidationError } from './errors';
import { log } from './log';
import type { Mailer } from './mailer';
import { burnVerifyTime, hashPassword, verifyPassword } from './passwords';
import { RateLimiter } from './rate-limiter';
import { ACCESS_TTL_SEC } from './tokens';
import { Session, UserDoc, UserService, validateEmail, validatePassword } from './users';

export const RESET_TTL_MS = 15 * 60_000;
export const RESET_MAX_ATTEMPTS = 5;

interface ResetDoc {
  _id: string; // user id: one live code per person, a new one replaces the old one
  codeHash: string; // scrypt, like a password: six digits behind a fast hash would be readable from a stolen database
  attempts: number;
  expiresAt: Date;
}

export interface AccountOptions {
  mailer: Mailer | null;
  closingChecks: ClosingChecks;
  /** Reset requests from one address. Answered with 429 when exceeded. */
  forgotPerIp?: WindowLimiter;
  /** Reset emails to one address. Exceeding it is SILENT: saying so would reveal that the account exists. */
  forgotPerEmail?: WindowLimiter;
  /** Wrong reset codes from one address, across all accounts. */
  resetFailuresPerIp?: WindowLimiter;
  /** Wrong current passwords while signed in (change password, delete account), per person. */
  passwordChecks?: RateLimiter;
}

/** Password change and reset, signing out everywhere, and deleting an account. */
export class AccountService {
  private readonly users: Collection<UserDoc>;
  private readonly resets: Collection<ResetDoc>;
  private readonly forgotPerIp: WindowLimiter;
  private readonly forgotPerEmail: WindowLimiter;
  private readonly resetFailuresPerIp: WindowLimiter;
  private readonly passwordChecks: RateLimiter;
  private readonly background = new Set<Promise<void>>();

  constructor(private readonly db: Db, private readonly userService: UserService, private readonly o: AccountOptions) {
    this.users = db.collection<UserDoc>('users');
    this.resets = db.collection<ResetDoc>('password_resets');
    this.forgotPerIp = o.forgotPerIp ?? new WindowLimiter(20, 60 * 60_000);
    this.forgotPerEmail = o.forgotPerEmail ?? new WindowLimiter(3, 60 * 60_000);
    this.resetFailuresPerIp = o.resetFailuresPerIp ?? new WindowLimiter(20, 15 * 60_000);
    this.passwordChecks = o.passwordChecks ?? new RateLimiter(5, 15 * 60_000);
  }

  async ensureIndexes(): Promise<void> {
    await this.resets.createIndex({ expiresAt: 1 }, { expireAfterSeconds: 0, name: 'ttl_expiry' });
    await this.users.createIndex({ updatedAt: 1 }, { partialFilterExpression: { hasPending: true }, name: 'pending_events' });
    await this.users.createIndex({ purgeUntil: 1 }, { sparse: true, name: 'to_purge' });
  }

  // ---------------------------------------------------------------- while signed in

  /** Every other device is signed out; this one gets a new session so the person is not thrown out of the app. */
  async changePassword(userId: string, current: unknown, next: unknown): Promise<Session> {
    const password = validatePassword(next);
    const user = await this.confirmPassword(userId, current);
    if (password === current) throw new ValidationError('The new password must be different from the current one');
    await this.setPassword(user._id, password);
    this.notify(user.email, 'Your CareConnect password was changed', PASSWORD_CHANGED);
    return this.userService.issueSession(user);
  }

  /** Every device, this one included, has to sign in again. (Access tokens already handed out run out within 15 minutes.) */
  async signOutEverywhere(userId: string): Promise<void> {
    await this.userService.revokeAllSessions(userId);
  }

  private async confirmPassword(userId: string, password: unknown): Promise<UserDoc> {
    this.passwordChecks.check(userId);
    const user = await this.users.findOne({ _id: userId, status: 'active' });
    if (!user) throw new ForbiddenError('Account unavailable');
    if (typeof password !== 'string' || password.length > 128 || !(await verifyPassword(password, user.passwordHash))) {
      this.passwordChecks.fail(userId);
      // Not a 401: the app reads that as "session over" and would sign the person out for a typing mistake.
      throw new CodedError(403, 'WRONG_PASSWORD', 'That is not your current password.');
    }
    this.passwordChecks.reset(userId);
    return user;
  }

  private async setPassword(userId: string, password: string): Promise<void> {
    const passwordHash = await hashPassword(password);
    const r = await this.users.updateOne({ _id: userId, status: 'active' }, { $set: { passwordHash, updatedAt: new Date() } });
    if (r.matchedCount === 0) throw new ForbiddenError('Account unavailable');
    await this.resets.deleteOne({ _id: userId });
    await this.userService.revokeAllSessions(userId);
  }

  // ---------------------------------------------------------------- forgotten password

  /**
   * Always the same answer, after the same time, whether or not the address has an account: looking it up, making the
   * code and sending the email all happen after the reply.
   */
  async forgotPassword(emailRaw: unknown, ip: string): Promise<void> {
    const email = validateEmail(emailRaw);
    const mailer = this.o.mailer;
    if (!mailer) throw new CodedError(503, 'RESET_UNAVAILABLE', 'Password reset by email is not available yet. Please contact support.');
    const r = this.forgotPerIp.hit(ip);
    if (!r.allowed) throw new RateLimitError(r.retryAfterSec);
    if (!this.forgotPerEmail.hit(email).allowed) return;

    this.inBackground(async () => {
      const user = await this.users.findOne({ email, status: 'active' });
      if (!user) return;
      const code = String(randomInt(0, 1_000_000)).padStart(6, '0');
      await this.resets.replaceOne(
        { _id: user._id },
        { codeHash: await hashPassword(code), attempts: 0, expiresAt: new Date(Date.now() + RESET_TTL_MS) },
        { upsert: true },
      );
      await mailer.send({ to: email, subject: 'Your CareConnect password reset code', text: resetText(code) });
    });
  }

  /** One answer for every reason a code does not work: wrong, expired, used, too many tries, or no such account. */
  async resetPassword(emailRaw: unknown, code: unknown, next: unknown, ip: string): Promise<void> {
    const email = validateEmail(emailRaw);
    const password = validatePassword(next); // first, so a too-short password does not use up a try
    const blocked = this.resetFailuresPerIp.blocked(ip);
    if (blocked.blocked) throw new RateLimitError(blocked.retryAfterSec);
    const refuse = (): never => {
      this.resetFailuresPerIp.hit(ip);
      throw new CodedError(400, 'RESET_CODE_INVALID', 'That code is wrong or has expired. Check it, or ask for a new one.');
    };
    if (typeof code !== 'string' || !/^\d{6}$/.test(code.trim())) return refuse();

    const user = await this.users.findOne({ email, status: 'active' });
    // The try is counted BEFORE the code is compared, so parallel guesses cannot get past the limit.
    const reset = user
      ? await this.resets.findOneAndUpdate({ _id: user._id, attempts: { $lt: RESET_MAX_ATTEMPTS }, expiresAt: { $gt: new Date() } }, { $inc: { attempts: 1 } })
      : null;
    if (!user || !reset) {
      await burnVerifyTime(code);
      return refuse();
    }
    if (!(await verifyPassword(code.trim(), reset.codeHash))) return refuse();
    const used = await this.resets.deleteOne({ _id: user._id, codeHash: reset.codeHash });
    if (used.deletedCount !== 1) return refuse(); // a parallel request used it first

    await this.setPassword(user._id, password);
    this.userService.clearLoginFailures(ip, email); // locked out while guessing the old one: that is over now
    this.notify(email, 'Your CareConnect password was changed', PASSWORD_CHANGED);
  }

  // ---------------------------------------------------------------- deleting the account

  /**
   * Deletes the account for good. In this order, so that a crash at any point still ends in a deleted account:
   *  1. check the password, booked visits and wallet (nothing is changed if any of them stops it)
   *  2. ONE atomic update turns the user record into an empty marker (no name, email, phone, password) that carries the
   *     UserDeleted event for the other services. From here the person cannot sign in, and the email is free again.
   *  3. family members, addresses and sessions are removed. The sweep repeats this if it was interrupted.
   */
  async deleteAccount(userId: string, accessToken: string, body: { password?: unknown; giveUpWalletMinor?: unknown }): Promise<void> {
    const user = await this.confirmPassword(userId, body?.password);
    if (user.roles.some((r) => r !== 'patient')) throw new CodedError(403, 'STAFF_ACCOUNT', 'Doctor and staff accounts are closed by the clinic.');

    const state = await this.o.closingChecks(accessToken);
    if (state.openVisits > 0) {
      throw new CodedError(409, 'UPCOMING_VISITS', 'You still have an upcoming visit. Cancel it or attend it first, then delete your account.', { openVisits: state.openVisits });
    }
    // Money is never given up silently: the person must have agreed to exactly the amount that is there now.
    if (state.walletMinor > 0 && body?.giveUpWalletMinor !== state.walletMinor) {
      throw new CodedError(409, 'WALLET_NOT_EMPTY', 'You still have money in your wallet.', { walletMinor: state.walletMinor, currency: state.currency });
    }

    const now = new Date();
    const r = await this.users.updateOne(
      { _id: userId, status: 'active' },
      {
        $set: {
          email: `deleted:${userId}`,
          name: '',
          passwordHash: '',
          roles: [],
          status: 'deleted',
          updatedAt: now,
          // Cleaned once now and once more after the last access token has run out (it could still have added something).
          purgeUntil: new Date(now.getTime() + (ACCESS_TTL_SEC + 60) * 1000),
          hasPending: true,
          pendingEvents: [{ eventId: randomUUID(), type: 'UserDeleted', payload: { userId, walletGivenUpMinor: state.walletMinor }, occurredAt: now }],
        },
        $unset: { phone: '', gender: '', birthYear: '', referralCode: '', referredBy: '' },
      },
    );
    if (r.matchedCount === 0) throw new ForbiddenError('Account unavailable');
    await this.purge(userId);
    this.notify(user.email, 'Your CareConnect account was deleted', ACCOUNT_DELETED);
  }

  private async purge(userId: string): Promise<void> {
    for (const name of ['refresh_tokens', 'profile_members', 'profile_addresses']) await this.db.collection(name).deleteMany({ userId });
    await this.resets.deleteOne({ _id: userId });
  }

  /** Run periodically: finishes clean-ups that were interrupted, and the second pass after the last token has expired. */
  async sweepDeleted(now: Date = new Date()): Promise<number> {
    const docs = await this.users.find({ purgeUntil: { $exists: true } }, { projection: { purgeUntil: 1 } }).limit(100).toArray();
    for (const d of docs) {
      await this.purge(d._id);
      if (d.purgeUntil && d.purgeUntil <= now) await this.users.updateOne({ _id: d._id }, { $unset: { purgeUntil: '' } });
    }
    return docs.length;
  }

  /** The outbox: publishes the events stored on user records, then removes them. At-least-once. */
  async relayOnce(publish: (e: Envelope) => Promise<void>): Promise<number> {
    let published = 0;
    for (let i = 0; i < 50; i++) {
      const now = new Date();
      const doc = await this.users.findOneAndUpdate(
        { hasPending: true, $or: [{ relayLockUntil: { $exists: false } }, { relayLockUntil: { $lt: now } }] },
        { $set: { relayLockUntil: new Date(now.getTime() + 30_000) } },
        { returnDocument: 'after', projection: { pendingEvents: 1 } },
      );
      if (!doc) break;
      for (const e of doc.pendingEvents ?? []) {
        await publish({ eventId: e.eventId, type: e.type, version: 1, occurredAt: e.occurredAt.toISOString(), payload: e.payload });
        published++;
      }
      await this.users.updateOne({ _id: doc._id }, { $unset: { pendingEvents: '', hasPending: '', relayLockUntil: '' } });
    }
    return published;
  }

  // ---------------------------------------------------------------- helpers

  private notify(to: string, subject: string, text: string): void {
    const mailer = this.o.mailer;
    if (mailer) this.inBackground(() => mailer.send({ to, subject, text }));
  }

  private inBackground(work: () => Promise<void>): void {
    const p: Promise<void> = work()
      .catch((e) => log.error('account email failed', errorFields(e)))
      .finally(() => this.background.delete(p));
    this.background.add(p);
  }

  /** Resolves when the emails being sent are out (shutdown, tests). */
  async idle(): Promise<void> {
    while (this.background.size) await Promise.all(this.background);
  }
}

const resetText = (code: string) => `Your CareConnect password reset code is:

    ${code}

It works once and expires in 15 minutes.

If you did not ask for this, you can ignore this email: your password has not changed.
CareConnect will never ask you for this code by phone or message.`;

const PASSWORD_CHANGED = `The password of your CareConnect account was just changed, and all other devices were signed out.

If this was not you, open the app, choose "Forgot password?" and set a new one straight away.`;

const ACCOUNT_DELETED = `Your CareConnect account has been deleted, as you asked.

Your name, email address, phone number, family members, addresses and chats are removed. Records of past visits and
payments are kept without your name, because clinics and payment companies have to keep them.`;
