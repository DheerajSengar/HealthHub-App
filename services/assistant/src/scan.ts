// POST /v1/assistant/scan: one photo in, one description out. Nothing is stored (no photo, no answer).
import { WindowLimiter, bodyErrorOf } from '@careconnect/platform';
import { ChatError } from './chat';
import { col } from './infra';
import { CRISIS_REPLY, EMERGENCY_NUMBERS, checkSafety, emergencyReply } from './safety';
import { log } from './log';
import { MediaType, ScanKind, normalise, visionAnalyser } from './vision';

export const MAX_IMAGE_BYTES = 3_000_000; // the app sends ~0.3-1 MB: it shrinks the photo first
export const SCAN_BODY_LIMIT = '4mb'; // base64 adds a third
export const MAX_NOTE = 200;

const KINDS: ScanKind[] = ['food', 'medicine', 'auto'];
const TYPES: MediaType[] = ['image/jpeg', 'image/png', 'image/webp'];
const perDay = new WindowLimiter(Number(process.env.SCANS_PER_DAY ?? 20), 86_400_000);
const running = new Set<string>();

/** The first bytes must really be the image type claimed: a renamed document is not sent to the model. */
export function looksLike(type: MediaType, b: Buffer): boolean {
  if (type === 'image/jpeg') return b.length > 3 && b[0] === 0xff && b[1] === 0xd8 && b[2] === 0xff;
  if (type === 'image/png') return b.length > 8 && b.subarray(0, 8).equals(Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]));
  return b.length > 12 && b.toString('ascii', 0, 4) === 'RIFF' && b.toString('ascii', 8, 12) === 'WEBP';
}

export function parseInput(body: unknown) {
  const b = (body && typeof body === 'object' ? body : {}) as Record<string, unknown>;
  const kind = b.kind === undefined ? 'auto' : b.kind;
  if (typeof kind !== 'string' || !KINDS.includes(kind as ScanKind)) throw new ChatError(400, 'INVALID_INPUT', 'kind must be food, medicine or auto');
  if (typeof b.mediaType !== 'string' || !TYPES.includes(b.mediaType as MediaType)) throw new ChatError(400, 'INVALID_INPUT', 'mediaType must be image/jpeg, image/png or image/webp');
  const mediaType = b.mediaType as MediaType;
  if (typeof b.image !== 'string' || b.image.length === 0) throw new ChatError(400, 'INVALID_INPUT', 'image is required');
  if (b.image.length > Math.ceil((MAX_IMAGE_BYTES * 4) / 3) + 4) throw new ChatError(413, 'TOO_LARGE', 'The photo is too large');
  if (b.image.length % 4 !== 0 || !/^[A-Za-z0-9+/]+={0,2}$/.test(b.image)) throw new ChatError(400, 'INVALID_INPUT', 'image must be base64');
  const bytes = Buffer.from(b.image, 'base64');
  if (bytes.length > MAX_IMAGE_BYTES) throw new ChatError(413, 'TOO_LARGE', 'The photo is too large');
  if (!looksLike(mediaType, bytes)) throw new ChatError(400, 'INVALID_INPUT', 'That file is not a valid photo');
  if (b.note !== undefined && typeof b.note !== 'string') throw new ChatError(400, 'INVALID_INPUT', 'note must be text');
  const note = ((b.note as string | undefined) ?? '').replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]/g, '').trim();
  if (note.length > MAX_NOTE) throw new ChatError(400, 'TOO_LONG', `Please keep the note under ${MAX_NOTE} characters`);
  return { kind: kind as ScanKind, mediaType, data: b.image, note, size: bytes.length };
}

export async function scan(userId: string, body: unknown) {
  const input = parseInput(body);

  // Emergency words in the note are answered first and with fixed text, even over a limit and even with scanning off.
  if (input.note) {
    const safety = checkSafety(input.note);
    if (safety.level !== 'none') {
      return { kind: 'urgent', message: safety.level === 'crisis' ? CRISIS_REPLY : emergencyReply(safety.rule), emergency: EMERGENCY_NUMBERS };
    }
  }

  const analyser = visionAnalyser();
  if (!analyser) throw new ChatError(503, 'SCAN_UNAVAILABLE', 'Photo scanning is not switched on yet');
  if (!(await col.settings().findOne({ _id: userId }))?.scanConsent) {
    throw new ChatError(403, 'CONSENT_REQUIRED', 'Please agree to send photos for analysis first');
  }
  const limit = perDay.hit(userId);
  if (!limit.allowed) throw new ChatError(429, 'RATE_LIMITED', 'You have used today\'s photo scans. Please try again tomorrow.', limit.retryAfterSec);
  if (running.has(userId)) throw new ChatError(429, 'BUSY', 'Another photo is still being looked at');

  running.add(userId);
  const started = Date.now();
  try {
    const raw = await analyser.analyse({ kind: input.kind, mediaType: input.mediaType, data: input.data, note: input.note });
    const result = raw === null ? null : normalise(raw);
    // Counts and outcome only: never the photo, the note or what was found.
    log.info('scan', { kind: input.kind, bytes: input.size, ms: Date.now() - started, outcome: result ? result.kind : 'failed' });
    if (!result) throw new ChatError(502, 'SCAN_FAILED', 'Could not look at this photo right now. Please try again.');
    return result;
  } finally {
    running.delete(userId);
  }
}

/**
 * The service's ordinary JSON limit is small (100 kB). Only this route, and only for a request that carries a token,
 * reads a larger body, so an anonymous caller cannot make the server buffer megabytes.
 */
export function scanBody() {
  // eslint-disable-next-line @typescript-eslint/no-require-imports
  const parse = require('express').json({ limit: SCAN_BODY_LIMIT }) as (req: unknown, res: unknown, next: (err?: unknown) => void) => void;
  return (req: any, res: any, next: () => void) => {
    if (req.method !== 'POST' || !/^Bearer \S+$/.test(String(req.headers?.authorization ?? ''))) return next();
    parse(req, res, (err?: unknown) => {
      if (!err) return next();
      const e = bodyErrorOf(err) ?? { status: 400, code: 'HTTP_400', message: 'The request could not be read' };
      res.status(e.status).json({ code: e.code, message: e.message });
    });
  };
}
