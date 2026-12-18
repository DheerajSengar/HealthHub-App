import { CodedError } from './errors';

export interface ClosingState {
  /** Visits that are booked or held and not over yet. */
  openVisits: number;
  walletMinor: number;
  currency: string;
}

/** What other services still hold for a person who wants to delete their account. */
export type ClosingChecks = (accessToken: string) => Promise<ClosingState>;

/**
 * Deleting an account is the ONE place Identity asks other services something directly. It is rare, the answer must be
 * current (money and booked visits), and it uses the person's own token, so Identity gains no access it could misuse.
 * If either service cannot answer, nothing is deleted.
 */
export function httpClosingChecks(schedulingUrl: string, billingUrl: string, timeoutMs = 5000): ClosingChecks {
  const ask = async (url: string, token: string): Promise<Record<string, unknown>> => {
    const r = await fetch(url, { headers: { authorization: `Bearer ${token}` }, signal: AbortSignal.timeout(timeoutMs) });
    if (!r.ok) throw new Error(`closing check answered ${r.status}`);
    return (await r.json()) as Record<string, unknown>;
  };
  return async (token) => {
    let visits: Record<string, unknown>;
    let money: Record<string, unknown>;
    try {
      [visits, money] = await Promise.all([ask(`${schedulingUrl}/v1/account/closing`, token), ask(`${billingUrl}/v1/account/closing`, token)]);
      if (!Number.isInteger(visits.openVisits) || !Number.isInteger(money.walletMinor)) throw new Error('closing check: unexpected answer');
    } catch {
      throw new CodedError(503, 'TRY_AGAIN_LATER', 'We could not check your bookings and wallet just now. Nothing was deleted. Please try again in a few minutes.');
    }
    return { openVisits: visits.openVisits as number, walletMinor: money.walletMinor as number, currency: String(money.currency ?? 'INR') };
  };
}

export function closingChecksFromEnv(env: NodeJS.ProcessEnv = process.env): ClosingChecks {
  const url = (name: string, dev: string) => {
    const v = env[name];
    if (v) return v.replace(/\/+$/, '');
    if (env.NODE_ENV === 'production') throw new Error(`${name} is required in production (account deletion checks bookings and wallet there)`);
    return dev;
  };
  return httpClosingChecks(url('SCHEDULING_URL', 'http://127.0.0.1:3001'), url('BILLING_URL', 'http://127.0.0.1:3003'));
}
