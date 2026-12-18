/**
 * Fixed-window counter per key, in memory. Right for ONE instance. With several instances each one allows its own
 * quota, so move the counters to Redis (or the gateway) before scaling out.
 */
export class WindowLimiter {
  private readonly hits = new Map<string, { count: number; resetAt: number }>();

  constructor(
    public readonly max: number,
    public readonly windowMs: number,
    private readonly now: () => number = Date.now,
  ) {}

  /** Counts one hit and says whether it is allowed. A refused hit is not counted again. */
  hit(key: string): { allowed: boolean; retryAfterSec: number } {
    const t = this.now();
    this.prune(t);
    const e = this.hits.get(key);
    if (!e || e.resetAt <= t) {
      this.hits.set(key, { count: 1, resetAt: t + this.windowMs });
      return { allowed: true, retryAfterSec: 0 };
    }
    if (e.count >= this.max) return { allowed: false, retryAfterSec: Math.max(1, Math.ceil((e.resetAt - t) / 1000)) };
    e.count++;
    return { allowed: true, retryAfterSec: 0 };
  }

  /** Looks without counting. */
  blocked(key: string): { blocked: boolean; retryAfterSec: number } {
    const t = this.now();
    const e = this.hits.get(key);
    if (e && e.resetAt > t && e.count >= this.max) return { blocked: true, retryAfterSec: Math.max(1, Math.ceil((e.resetAt - t) / 1000)) };
    return { blocked: false, retryAfterSec: 0 };
  }

  reset(key: string): void {
    this.hits.delete(key);
  }

  private prune(t: number): void {
    if (this.hits.size < 5000) return;
    for (const [k, v] of this.hits) if (v.resetAt <= t) this.hits.delete(k);
  }
}

interface Req {
  ip?: string;
  path?: string;
  method?: string;
}
interface Res {
  status(code: number): Res;
  set(name: string, value: string): unknown;
  json(body: unknown): unknown;
}

/** A coarse per-address flood guard for a whole service. Real limits (logins, sign-ups) are tighter and live with their routes. */
export function ipFloodGuard(max: number, windowMs: number, skip: (req: Req) => boolean = (r) => r.path === '/healthz' || r.path === '/readyz') {
  const limiter = new WindowLimiter(max, windowMs);
  return (req: Req, res: Res, next: () => void) => {
    if (skip(req)) return next();
    const r = limiter.hit(req.ip ?? 'unknown');
    if (r.allowed) return next();
    res.set('Retry-After', String(r.retryAfterSec));
    res.status(429).json({ code: 'RATE_LIMITED', message: 'Too many requests, slow down' });
  };
}
