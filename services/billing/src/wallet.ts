import { randomUUID } from 'node:crypto';
import { errorFields } from '@careconnect/platform';
import { PaymentError } from './errors';
import { WalletDoc, col } from './infra';
import { log } from './log';
import { getProvider, isHosted } from './provider';
import {
  EntryKind,
  HISTORY_LIMIT,
  MAX_BALANCE_MINOR,
  MAX_TOPUP_MINOR,
  MIN_TOPUP_MINOR,
  WALLET_CURRENCY,
  checkTopup,
  isCredit,
} from './domain/wallet';

export type ApplyResult = 'APPLIED' | 'DUPLICATE' | 'INSUFFICIENT' | 'LIMIT';

interface NewEntry {
  /** Idempotency key: the same key is applied at most once (within the newest HISTORY_LIMIT entries). */
  key: string;
  kind: EntryKind;
  amountMinor: number; // always positive; the kind says which way it moves
  ref?: Record<string, string>;
  /** Only top-ups are held to the maximum balance. A refund or reward is never refused for being "too much". */
  enforceLimit?: boolean;
}

async function ensureWallet(userId: string): Promise<void> {
  const now = new Date();
  try {
    await col.wallets().updateOne(
      { _id: userId },
      {
        $setOnInsert: {
          currency: WALLET_CURRENCY,
          balanceMinor: 0,
          entries: [],
          createdAt: now,
          updatedAt: now,
          pendingEvents: [],
          hasPending: false,
          relayLockUntil: null,
        },
      },
      { upsert: true },
    );
  } catch (e) {
    if ((e as { code?: number }).code !== 11000) throw e; // two first requests raced: the other one created it
  }
}

/**
 * The one place money moves. A single atomic update (an aggregation-pipeline update, so the new balance is computed
 * from the balance the database actually holds at that instant) does ALL of:
 *   - checks the entry key was not applied before            (idempotent)
 *   - checks there is enough money / room                    (never overdrawn, never above the limit)
 *   - changes the balance, appends the history line, queues the event
 * so there is no moment where the balance and the history disagree, whatever crashes or races.
 */
export async function applyEntry(userId: string, e: NewEntry): Promise<{ result: ApplyResult; wallet: WalletDoc }> {
  if (!Number.isInteger(e.amountMinor) || e.amountMinor <= 0) throw new Error('wallet amount must be a positive integer');
  await ensureWallet(userId);

  const credit = isCredit(e.kind);
  const delta = credit ? e.amountMinor : -e.amountMinor;
  const now = new Date();

  const filter: Record<string, unknown> = { _id: userId, 'entries.key': { $ne: e.key } };
  if (!credit) filter.balanceMinor = { $gte: e.amountMinor };
  else if (e.enforceLimit) filter.balanceMinor = { $lte: MAX_BALANCE_MINOR - e.amountMinor };

  const balanceAfter = { $add: ['$balanceMinor', delta] };
  // $literal: ids and keys are data, never to be read as field paths or operators.
  const entry = {
    key: { $literal: e.key },
    kind: { $literal: e.kind },
    deltaMinor: { $literal: delta },
    balanceAfterMinor: balanceAfter,
    at: now,
    ref: { $literal: e.ref ?? {} },
  };
  const event = {
    eventId: { $literal: randomUUID() },
    type: { $literal: credit ? 'WalletCredited' : 'WalletDebited' },
    // Ids and amounts only. No names, no reasons, nothing about what was bought.
    payload: {
      userId: { $literal: userId },
      kind: { $literal: e.kind },
      amountMinor: { $literal: e.amountMinor },
      balanceMinor: balanceAfter,
    },
    occurredAt: now,
  };

  const updated = await col.wallets().findOneAndUpdate(
    filter as never,
    [
      {
        $set: {
          balanceMinor: balanceAfter,
          entries: { $slice: [{ $concatArrays: ['$entries', [entry]] }, -HISTORY_LIMIT] },
          pendingEvents: { $concatArrays: ['$pendingEvents', [event]] },
          hasPending: true,
          updatedAt: now,
        },
      },
    ] as never,
    { returnDocument: 'after' },
  );
  if (updated) return { result: 'APPLIED', wallet: updated };

  const cur = (await col.wallets().findOne({ _id: userId }))!;
  if (cur.entries.some((x) => x.key === e.key)) return { result: 'DUPLICATE', wallet: cur };
  return { result: credit ? 'LIMIT' : 'INSUFFICIENT', wallet: cur };
}

// ---------------------------------------------------------------- what the app sees

export interface WalletEntryView {
  id: string;
  kind: EntryKind;
  amountMinor: number; // signed: + added, - spent
  balanceAfterMinor: number;
  at: string;
}

export interface WalletView {
  balanceMinor: number;
  currency: string;
  /** Which gateway takes the money: 'razorpay' (real checkout in the app), 'sandbox' (test money) or null (none yet). */
  gateway: 'razorpay' | 'sandbox' | null;
  /** True when top-ups are made with the sandbox gateway: the app labels it "test money". */
  sandbox: boolean;
  canTopUp: boolean;
  limits: { minTopupMinor: number; maxTopupMinor: number; maxBalanceMinor: number };
  entries: WalletEntryView[]; // newest first
}

function toView(w: WalletDoc | null, limit: number): WalletView {
  const provider = getProvider();
  return {
    balanceMinor: w?.balanceMinor ?? 0,
    currency: w?.currency ?? WALLET_CURRENCY,
    gateway: provider ? (provider.name as 'razorpay' | 'sandbox') : null,
    sandbox: provider?.name === 'sandbox',
    canTopUp: provider !== null,
    limits: { minTopupMinor: MIN_TOPUP_MINOR, maxTopupMinor: MAX_TOPUP_MINOR, maxBalanceMinor: MAX_BALANCE_MINOR },
    entries: (w?.entries ?? [])
      .slice(-limit)
      .reverse()
      .map((x) => ({ id: x.key, kind: x.kind, amountMinor: x.deltaMinor, balanceAfterMinor: x.balanceAfterMinor, at: x.at.toISOString() })),
  };
}

/** Reading never creates a wallet: a person who never used it simply has an empty one. */
export async function getWallet(userId: string, limit = 100): Promise<WalletView> {
  const w = await col.wallets().findOne({ _id: userId });
  return toView(w, Math.min(Math.max(1, Math.trunc(limit) || 100), HISTORY_LIMIT));
}

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/**
 * Adds money through the payment gateway.
 *  - `topupId` is chosen by the app and sent again on every retry: the gateway is asked per topupId and the credit is
 *    keyed by it, so a lost connection followed by a retry adds the money once, never twice
 *  - the card is charged first, then the wallet is credited. If the app dies in between, the retry finishes the job.
 */
export async function topUp(userId: string, body: { topupId?: unknown; amountMinor?: unknown; simulate?: unknown }): Promise<WalletView> {
  const provider = getProvider();
  if (!provider) throw new PaymentError(501, 'PAYMENTS_NOT_CONFIGURED', 'Adding money is not available yet.');
  if (isHosted(provider)) throw new PaymentError(409, 'USE_CHECKOUT', 'Add money through checkout.');

  const { topupId, amountMinor, simulate } = body ?? {};
  if (typeof topupId !== 'string' || !UUID.test(topupId)) throw new PaymentError(400, 'VALIDATION', 'topupId must be a UUID');
  if (simulate !== undefined && simulate !== 'success' && simulate !== 'decline') {
    throw new PaymentError(400, 'VALIDATION', "simulate must be 'success' or 'decline'");
  }

  await ensureWallet(userId);
  const key = `topup:${topupId}`;
  const cur = (await col.wallets().findOne({ _id: userId }))!;
  if (cur.entries.some((x) => x.key === key)) return toView(cur, 100); // this top-up already went through

  const check = checkTopup(amountMinor, cur.balanceMinor);
  if (!check.ok) throw new PaymentError(check.status, check.code, check.message);

  let charge;
  try {
    charge = await provider.charge({ paymentId: key, attempt: 1, amountMinor: check.amountMinor, currency: WALLET_CURRENCY, simulate });
  } catch (e) {
    log.error('payment provider error', errorFields(e));
    throw new PaymentError(502, 'PROVIDER_ERROR', 'The payment service is unavailable. You were not charged; please try again.');
  }
  if (!charge.ok) throw new PaymentError(402, 'PAYMENT_DECLINED', 'Payment declined. No money was added.');

  const r = await applyEntry(userId, {
    key,
    kind: 'TOPUP',
    amountMinor: check.amountMinor,
    ref: { providerRef: charge.providerRef },
    enforceLimit: true,
  });
  if (r.result === 'LIMIT') {
    // Another top-up filled the wallet between the check and now: give the charge straight back.
    await provider.refund(charge.providerRef, check.amountMinor, `topup-limit:${topupId}`);
    throw new PaymentError(409, 'WALLET_LIMIT', 'Your wallet is full. You were not charged.');
  }
  return toView(r.wallet, 100);
}

// ---------------------------------------------------------------- used by payments

/** Takes the payment's amount out of the wallet. Idempotent per payment (a retry after a crash finds it already taken). */
export async function debitForPayment(userId: string, p: { _id: string; appointmentId: string; amountMinor: number }): Promise<'APPLIED' | 'DUPLICATE' | 'INSUFFICIENT'> {
  const r = await applyEntry(userId, { key: `pay:${p._id}`, kind: 'PAYMENT', amountMinor: p.amountMinor, ref: { paymentId: p._id, appointmentId: p.appointmentId } });
  return r.result === 'LIMIT' ? 'INSUFFICIENT' : r.result;
}

/** Puts a wallet payment's money back. Idempotent per payment: asked twice, refunds once. */
export async function creditRefund(userId: string, p: { _id: string; appointmentId: string; amountMinor: number }): Promise<void> {
  await applyEntry(userId, { key: `refund:${p._id}`, kind: 'REFUND', amountMinor: p.amountMinor, ref: { paymentId: p._id, appointmentId: p.appointmentId } });
}

/**
 * Safety net for a payment that will never complete: if its money was already taken from the wallet (a crash between
 * taking the money and marking the payment paid) give it back. A no-op when nothing was taken or it was already returned.
 */
export async function releaseDebit(userId: string, paymentId: string): Promise<boolean> {
  const w = await col.wallets().findOne({ _id: userId });
  const taken = w?.entries.find((x) => x.key === `pay:${paymentId}`);
  if (!w || !taken) return false;
  if (w.entries.some((x) => x.key === `refund:${paymentId}`)) return false;
  await applyEntry(userId, { key: `refund:${paymentId}`, kind: 'REFUND', amountMinor: -taken.deltaMinor, ref: { paymentId } });
  return true;
}
