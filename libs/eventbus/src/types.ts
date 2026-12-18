/** Envelope shared by every event. Contains no PHI (see contracts/events). */
export interface Envelope {
  eventId: string;
  type: string;
  version: number;
  occurredAt: string; // ISO-8601
  traceId?: string;
  payload: Record<string, unknown>;
}

export type Handler = (event: Envelope) => Promise<void>;

/**
 * Delivery is AT-LEAST-ONCE: a handler can see the same event twice, so handlers must be idempotent
 * (dedupe on eventId or make the state change itself idempotent).
 */
export interface EventBus {
  /** Resolves once the event is durably accepted by the transport. */
  publish(event: Envelope): Promise<void>;
  /**
   * Registers a named consumer for the given event types and starts delivering. The consumer name is its identity:
   * events for a consumer wait for it while it is down, and several instances of one service share one name.
   */
  subscribe(consumer: string, types: string[], handler: Handler): Promise<void>;
  close(): Promise<void>;
}

/**
 * Throw this from a handler when retrying cannot help (unknown aggregate, malformed event).
 * The event goes straight to the dead-letter store instead of burning retries.
 */
export class NonRetryableError extends Error {
  constructor(message: string) {
    super(message);
    this.name = 'NonRetryableError';
  }
}
