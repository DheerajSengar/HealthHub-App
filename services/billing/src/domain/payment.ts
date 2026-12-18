// Pure payment rules (no I/O), so they are trivial to test.

export type PaymentStatus = 'PENDING' | 'SUCCEEDED' | 'FAILED' | 'VOID' | 'REFUNDED';

/** A card can be declined this many times before the payment (and with it the slot hold) is given up. */
export const MAX_ATTEMPTS = 3;

const TRANSITIONS: Record<PaymentStatus, readonly PaymentStatus[]> = {
  PENDING: ['SUCCEEDED', 'FAILED', 'VOID'],
  SUCCEEDED: ['REFUNDED'],
  FAILED: [],
  VOID: [],
  REFUNDED: [],
};

export const canTransition = (from: PaymentStatus, to: PaymentStatus) => TRANSITIONS[from].includes(to);

export type PayCheck = { ok: true } | { ok: false; reason: 'NOT_PENDING' | 'HOLD_EXPIRED' | 'ATTEMPTS_EXHAUSTED' };

/** Can another charge be attempted right now? */
export function checkPayable(p: { status: PaymentStatus; attempts: number; maxAttempts: number; expiresAt: Date }, now: Date): PayCheck {
  if (p.status !== 'PENDING') return { ok: false, reason: 'NOT_PENDING' };
  if (p.expiresAt.getTime() <= now.getTime()) return { ok: false, reason: 'HOLD_EXPIRED' };
  if (p.attempts >= p.maxAttempts) return { ok: false, reason: 'ATTEMPTS_EXHAUSTED' };
  return { ok: true };
}

/**
 * What to do with a payment when its appointment is cancelled or expires.
 *  - nothing charged yet: void it so it can never be paid later
 *  - already paid: refund in full (a patient can only cancel a confirmed visit >= 2 h ahead; clinic cancellations and
 *    late payments on an expired hold are always the patient's money back)
 */
export function onAppointmentClosed(status: PaymentStatus): 'VOID' | 'REFUND' | 'NONE' {
  if (status === 'PENDING') return 'VOID';
  if (status === 'SUCCEEDED') return 'REFUND';
  return 'NONE';
}
