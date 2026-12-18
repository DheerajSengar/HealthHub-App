import { errorFields, Logger } from './log';

export interface Closer {
  name: string;
  close: () => Promise<unknown> | unknown;
}

/**
 * On SIGTERM/SIGINT (a deploy, a restart): stop taking requests, let in-flight ones finish, then close the bus and the
 * database, in the order given, and exit. A hard timeout makes sure a stuck closer cannot keep the process alive.
 * Also reports a crash in a log line before exiting, instead of dying silently.
 */
export function installShutdown(
  closers: Closer[],
  log: Logger,
  opts: { timeoutMs?: number; exit?: (code: number) => void; process?: Pick<NodeJS.Process, 'once' | 'on'> } = {},
) {
  const exit = opts.exit ?? ((code: number) => process.exit(code));
  const proc = opts.process ?? process; // tests pass a stand-in so they never touch the real process
  let closing = false;

  const run = async (signal: string, code: number) => {
    if (closing) return;
    closing = true;
    log.info('shutting down', { signal });
    const timer = setTimeout(() => {
      log.error('shutdown timed out, exiting anyway');
      exit(1);
    }, opts.timeoutMs ?? 10_000);
    timer.unref();
    for (const c of closers) {
      try {
        await c.close();
      } catch (e) {
        log.error('close failed', { closer: c.name, ...errorFields(e) });
      }
    }
    clearTimeout(timer);
    exit(code);
  };

  proc.once('SIGTERM', () => void run('SIGTERM', 0));
  proc.once('SIGINT', () => void run('SIGINT', 0));
  proc.on('unhandledRejection', (e: unknown) => {
    log.error('unhandled rejection', errorFields(e));
    void run('unhandledRejection', 1);
  });
  proc.on('uncaughtException', (e: unknown) => {
    log.error('uncaught exception', errorFields(e));
    void run('uncaughtException', 1);
  });
  return { shutdown: (code = 0) => run('manual', code) };
}
