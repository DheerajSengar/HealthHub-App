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
