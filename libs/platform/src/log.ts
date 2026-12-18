export type Level = 'debug' | 'info' | 'warn' | 'error';

export interface Logger {
  debug(msg: string, fields?: Record<string, unknown>): void;
  info(msg: string, fields?: Record<string, unknown>): void;
  warn(msg: string, fields?: Record<string, unknown>): void;
  error(msg: string, fields?: Record<string, unknown>): void;
}

/** Field names whose values must never reach a log line, whatever a caller passes. */
const SECRET_KEYS = /pass(word)?|secret|token|authorization|cookie|card|cvv|otp|pem|key/i;

function clean(fields: Record<string, unknown> | undefined): Record<string, unknown> {
  const out: Record<string, unknown> = {};
  for (const [k, v] of Object.entries(fields ?? {})) out[k] = SECRET_KEYS.test(k) ? '[redacted]' : v;
  return out;
}

/**
 * One JSON object per line in production (what log collectors expect), a readable line in development.
 * Logs carry ids and codes, never request bodies, tokens, health readings or names.
 */
export function createLogger(service: string, env: NodeJS.ProcessEnv = process.env, out: (line: string) => void = (l) => process.stdout.write(l + '\n')): Logger {
  const json = env.NODE_ENV === 'production' || env.LOG_FORMAT === 'json';
  const emit = (level: Level, msg: string, fields?: Record<string, unknown>) => {
    const f = clean(fields);
    if (json) out(JSON.stringify({ t: new Date().toISOString(), level, service, msg, ...f }));
    else {
      const rest = Object.entries(f).map(([k, v]) => `${k}=${typeof v === 'string' ? v : JSON.stringify(v)}`).join(' ');
      out(`[${service}] ${level === 'info' ? '' : level + ' '}${msg}${rest ? ' ' + rest : ''}`);
    }
  };
  return {
    debug: (m, f) => emit('debug', m, f),
    info: (m, f) => emit('info', m, f),
    warn: (m, f) => emit('warn', m, f),
    error: (m, f) => emit('error', m, f),
  };
}

/** A safe summary of an error for a log line: its message and stack, nothing attached to it. */
export function errorFields(e: unknown): Record<string, unknown> {
  if (e instanceof Error) return { err: e.message, stack: e.stack?.split('\n').slice(0, 6).join(' | ') };
  return { err: String(e) };
}
