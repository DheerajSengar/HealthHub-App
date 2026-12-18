export type AppointmentStatus =
  | 'HELD'
  | 'CONFIRMED'
  | 'IN_CONSULT'
  | 'COMPLETED'
  | 'CANCELLED'
  | 'NO_SHOW'
  | 'EXPIRED';

const TRANSITIONS: Record<AppointmentStatus, readonly AppointmentStatus[]> = {
  HELD: ['CONFIRMED', 'EXPIRED', 'CANCELLED'],
  CONFIRMED: ['IN_CONSULT', 'CANCELLED', 'NO_SHOW'],
  IN_CONSULT: ['COMPLETED'],
  COMPLETED: [],
  CANCELLED: [],
  NO_SHOW: [],
  EXPIRED: [],
};

/** Statuses that occupy a doctor's slot. Must match the partial unique index in the migration. */
export const ACTIVE_STATUSES: readonly AppointmentStatus[] = ['HELD', 'CONFIRMED', 'IN_CONSULT'];

export class IllegalTransitionError extends Error {
  constructor(public readonly from: AppointmentStatus, public readonly to: AppointmentStatus) {
    super(`Illegal appointment transition ${from} -> ${to}`);
  }
}

export function canTransition(from: AppointmentStatus, to: AppointmentStatus): boolean {
  return TRANSITIONS[from].includes(to);
}

export function assertTransition(from: AppointmentStatus, to: AppointmentStatus): void {
  if (!canTransition(from, to)) throw new IllegalTransitionError(from, to);
}

export const HOLD_TTL_MS = 10 * 60 * 1000;

export function isHoldExpired(heldAt: Date, now: Date, ttlMs: number = HOLD_TTL_MS): boolean {
  return now.getTime() - heldAt.getTime() >= ttlMs;
}

/** Patients may cancel until this long before the start; later cancellations need the doctor/admin. */
export const PATIENT_CANCEL_CUTOFF_MS = 2 * 60 * 60 * 1000;

export function patientCanCancel(startAt: Date, now: Date): boolean {
  return startAt.getTime() - now.getTime() >= PATIENT_CANCEL_CUTOFF_MS;
}

// ---- booking limits (stop one person from blocking a doctor's calendar, or booking nonsense)

/** Unpaid holds one patient may have at the same time. Paid (confirmed) visits are not limited. */
export const MAX_HELD_PER_PATIENT = 3;
/** Bookings open this far ahead. */
export const BOOKING_HORIZON_MS = 60 * 24 * 60 * 60 * 1000;
/** The most a doctor may charge for one visit: 50,000 rupees, in paise. Guards against a typo costing a patient dearly. */
export const MAX_FEE_MINOR = 5_000_000;

export function withinBookingHorizon(startAt: Date, now: Date): boolean {
  return startAt.getTime() - now.getTime() <= BOOKING_HORIZON_MS;
}

// ---- the visit itself

/** A doctor may open the consultation this long before the slot starts. */
export const START_EARLY_MS = 10 * 60 * 1000;
/** If a confirmed visit has not started this long after its slot ended, it is treated as missed. */
export const NO_SHOW_GRACE_MS = 15 * 60 * 1000;
/** A consultation left open this long after its slot ended is closed automatically (the doctor forgot). */
export const AUTO_COMPLETE_AFTER_MS = 6 * 60 * 60 * 1000;

export type VisitWindow = 'OK' | 'TOO_EARLY' | 'TOO_LATE';

/** When may the doctor start the consultation? From shortly before the slot until the missed-visit cutoff. */
export function startWindow(startAt: Date, endAt: Date, now: Date): VisitWindow {
  if (now.getTime() < startAt.getTime() - START_EARLY_MS) return 'TOO_EARLY';
  if (now.getTime() >= endAt.getTime() + NO_SHOW_GRACE_MS) return 'TOO_LATE';
  return 'OK';
}
