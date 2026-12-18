import { randomUUID } from 'node:crypto';
import { Logger } from './log';

/** The few things we use from Express, so this library does not depend on it (a second copy of a framework causes subtle bugs). */
export interface ExpressLike {
  disable(setting: string): unknown;
  set(setting: string, value: unknown): unknown;
  use(handler: (req: any, res: any, next: () => void) => void): unknown;
  get(path: string, handler: (req: any, res: any) => void): unknown;
}

export interface HardenOptions {
  service: string;
  log: Logger;
  env?: NodeJS.ProcessEnv;
}

const REQUEST_ID = /^[A-Za-z0-9_-]{8,64}$/;

/**
 * Settings every service gets: no framework banner, the right idea of who the client is behind a proxy, safe default
 * headers, a request id on every response, and ONE access-log line per request (method, route, status, time:
 * never the query string, headers or body).
 */
export function hardenExpress(app: ExpressLike, o: HardenOptions): void {
  const env = o.env ?? process.env;
  const production = env.NODE_ENV === 'production';
  app.disable('x-powered-by');

  // How many proxies sit in front of us (0 = none: the socket address is the client). Never `true`: that trusts
  // whatever the client writes in X-Forwarded-For and would let anyone dodge a per-address limit.
  const hops = Number(env.TRUST_PROXY ?? 0);
  app.set('trust proxy', Number.isInteger(hops) && hops >= 0 ? hops : 0);

  app.use((req, res, next) => {
    const incoming = req.headers?.['x-request-id'];
    const id = typeof incoming === 'string' && REQUEST_ID.test(incoming) ? incoming : randomUUID();
    req.id = id;
    res.setHeader('X-Request-Id', id);
    res.setHeader('X-Content-Type-Options', 'nosniff');
    res.setHeader('Referrer-Policy', 'no-referrer');
    res.setHeader('X-Frame-Options', 'DENY');
    if (production) res.setHeader('Strict-Transport-Security', 'max-age=31536000; includeSubDomains');
    // Personal data must not sit in a shared cache. Routes that are meant to be cached (the public keys) say so themselves.
    if (typeof req.path === 'string' && req.path.startsWith('/v1/')) res.setHeader('Cache-Control', 'no-store');

    const started = process.hrtime.bigint();
    res.on('finish', () => {
      const ms = Number((process.hrtime.bigint() - started) / 1_000_000n);
      const route = req.route?.path ? `${req.baseUrl ?? ''}${req.route.path}` : '(unmatched)';
      const status: number = res.statusCode;
      const fields: Record<string, unknown> = { id, method: req.method, route, status, ms };
      if (status === 401 || status === 403 || status === 429) fields.ip = req.ip; // security events only
      (status >= 500 ? o.log.error : o.log.info)('http', fields);
    });
    next();
  });
}

/** CORS allow-list: CORS_ORIGINS in production; any localhost port in development (the Flutter web dev server picks random ports). */
export function corsOrigin(env: NodeJS.ProcessEnv = process.env) {
  const allowed = (env.CORS_ORIGINS ?? '').split(',').map((s) => s.trim()).filter(Boolean);
  const dev = env.NODE_ENV !== 'production';
  return (origin: string | undefined, cb: (err: Error | null, ok?: boolean) => void) =>
    cb(null, !origin || allowed.includes(origin) || (dev && /^http:\/\/localhost:\d+$/.test(origin)));
}

/**
 * Problems caused by the CLIENT that the HTTP layer reports with a status of its own (a body that is too large, JSON that
 * does not parse...). They are 4xx, not 500. Returns null for anything else. Messages are fixed text: a parser's own
 * message can quote part of the request.
 */
export function clientErrorOf(e: unknown): { status: number; code: string; message: string } | null {
  const x = e as { status?: unknown; statusCode?: unknown; expose?: unknown } | null;
  const status = typeof x?.status === 'number' ? x.status : typeof x?.statusCode === 'number' ? x.statusCode : 0;
  if (!Number.isInteger(status) || status < 400 || status > 499 || x?.expose === false) return null;
  if (status === 400) return { status, code: 'BAD_REQUEST', message: 'The request could not be read' };
  if (status === 413) return { status, code: 'PAYLOAD_TOO_LARGE', message: 'The request is too large' };
  if (status === 415) return { status, code: 'UNSUPPORTED_MEDIA_TYPE', message: 'Send JSON' };
  return { status, code: `HTTP_${status}`, message: 'The request was refused' };
}

/**
 * A request whose BODY could not be read. The body parser labels its errors with a `type` ('entity.parse.failed', 'entity.too.large'...)
 * and Nest 12 wraps them in its own exception with the original as `cause`. Filters ask this FIRST, so the answer is the same
 * however the error arrives, and the parser's own message (which can quote the request) is never used.
 */
export function bodyErrorOf(e: unknown): { status: number; code: string; message: string } | null {
  const cause = (e as { cause?: unknown } | null)?.cause;
  const source = [e, cause].find((x) => typeof (x as { type?: unknown } | null | undefined)?.type === 'string');
  if (!source) return null;
  if ((source as { type: string }).type === 'entity.parse.failed') return { status: 400, code: 'HTTP_400', message: 'The request body is not valid JSON' };
  return clientErrorOf(source);
}

/**
 * Nest turns a body-parser SyntaxError into a 400 whose message is the parser's own, and newer Node versions quote a piece
 * of the request in it (`Unexpected token '}', "{"password":"..."` is not valid JSON). A parser message is replaced by a
 * fixed one; deliberate messages written by our own code never mention JSON and pass through untouched.
 */
export function safeMessage(status: number, message: string): string {
  return status === 400 && /\bJSON\b/i.test(message) ? 'The request body is not valid JSON' : message;
}

/**
 * /healthz says the process is up. /readyz says it can actually serve: it asks the database. A load balancer or
 * orchestrator should send traffic only to instances that are ready.
 */
export function mountHealth(app: ExpressLike, ready: () => Promise<unknown>, timeoutMs = 2000): void {
  app.get('/healthz', (_req, res) => res.json({ ok: true }));
  app.get('/readyz', async (_req, res) => {
    try {
      await Promise.race([ready(), new Promise((_, reject) => setTimeout(() => reject(new Error('timeout')), timeoutMs).unref())]);
      res.json({ ok: true });
    } catch {
      res.status(503).json({ ok: false });
    }
  });
}
