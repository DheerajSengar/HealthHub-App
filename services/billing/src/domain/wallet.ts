// Pure wallet rules (no I/O), so they are trivial to test. Money is always integer minor units (paise).

export const WALLET_CURRENCY = 'INR';

/** Limits are deliberately small: this is prepaid credit for visits and tests, not a bank account. */
export const MIN_TOPUP_MINOR = 10_000; // Rs 100
export const MAX_TOPUP_MINOR = 500_000; // Rs 5,000 in one go
export const MAX_BALANCE_MINOR = 1_000_000; // Rs 10,000 held at once

/** The wallet document keeps this many of the newest entries (history shown to the person, and the idempotency window). */
export const HISTORY_LIMIT = 200;

/**
 *  TOPUP   money added through the payment gateway (credit)
 *  PAYMENT paid for something from the wallet (debit)
 *  REFUND  money returned to the wallet after a cancelled visit or order that was paid from it (credit)
 *  REWARD  bonus credit, for example a referral reward (credit)
 */
export type EntryKind = 'TOPUP' | 'PAYMENT' | 'REFUND' | 'REWARD';

export const isCredit = (k: EntryKind) => k !== 'PAYMENT';

export type TopupCheck =
  | { ok: true; amountMinor: number }
  | { ok: false; status: number; code: 'INVALID_AMOUNT' | 'BELOW_MINIMUM' | 'ABOVE_MAXIMUM' | 'WALLET_LIMIT'; message: string };

const rupees = (minor: number) => `Rs ${minor / 100}`;

/** Can this much be added to a wallet that currently holds [balanceMinor]? */
export function checkTopup(amount: unknown, balanceMinor: number): TopupCheck {
  if (typeof amount !== 'number' || !Number.isInteger(amount)) {
    return { ok: false, status: 400, code: 'INVALID_AMOUNT', message: 'Enter a valid amount.' };
  }
  if (amount < MIN_TOPUP_MINOR) {
    return { ok: false, status: 400, code: 'BELOW_MINIMUM', message: `The smallest amount you can add is ${rupees(MIN_TOPUP_MINOR)}.` };
  }
  if (amount > MAX_TOPUP_MINOR) {
    return { ok: false, status: 400, code: 'ABOVE_MAXIMUM', message: `You can add at most ${rupees(MAX_TOPUP_MINOR)} at a time.` };
  }
  if (balanceMinor + amount > MAX_BALANCE_MINOR) {
    const room = Math.max(0, MAX_BALANCE_MINOR - balanceMinor);
    return {
      ok: false,
      status: 409,
      code: 'WALLET_LIMIT',
      message: `Your wallet can hold at most ${rupees(MAX_BALANCE_MINOR)}. You can add up to ${rupees(room)} now.`,
    };
  }
  return { ok: true, amountMinor: amount };
}
