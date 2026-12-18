import { RateLimitError } from './errors';

/**
 * Failed-attempt limiter (in memory). Fine for one instance; with several instances move this to Redis,
 * otherwise each instance allows its own quota.
 */
export class RateLimiter {
  private readonly hits = new Map<string, { count: number; resetAt: number }>();

  constructor(
    private readonly maxFailures = 5,
    private readonly windowMs = 15 * 60_000,
    private readonly now: () => number = Date.now,
  ) {}

  check(key: string): void {
    this.prune();
    const e = this.hits.get(key);
    if (e && e.count >= this.maxFailures && e.resetAt > this.now()) {
      throw new RateLimitError(Math.ceil((e.resetAt - this.now()) / 1000));
    }
  }

  fail(key: string): void {
    const t = this.now();
    const e = this.hits.get(key);
    if (!e || e.resetAt <= t) this.hits.set(key, { count: 1, resetAt: t + this.windowMs });
    else e.count++;
  }

  reset(key: string): void {
    this.hits.delete(key);
  }

  private prune(): void {
    if (this.hits.size < 5000) return;
    const t = this.now();
    for (const [k, v] of this.hits) if (v.resetAt <= t) this.hits.delete(k);
  }
}
